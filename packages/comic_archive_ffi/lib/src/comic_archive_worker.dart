import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'archive_entry.dart';
import 'comic_archive_session.dart';
import 'fast_zip_reader.dart';

/// Long-lived background worker isolate managing open ComicArchiveSession
/// handles with bounded session count, idle eviction, and in-flight request
/// deduplication.
class ComicArchiveWorker {
  static final ComicArchiveWorker instance = ComicArchiveWorker._();

  ComicArchiveWorker._();

  Isolate? _isolate;
  SendPort? _workerPort;
  ReceivePort? _receivePort;
  Future<void>? _starting;
  int _nextId = 1;

  final Map<int, Completer<Object?>> _pending = {};
  final Map<String, Future<Uint8List>> _inflightReads = {};

  Future<void> _ensureStarted() async {
    if (_workerPort != null) return;
    if (_starting != null) return _starting;
    final completer = Completer<void>();
    _starting = completer.future;
    try {
      final recv = ReceivePort();
      _receivePort = recv;
      final readyCompleter = Completer<SendPort>();

      recv.listen((message) {
        if (message is SendPort) {
          if (!readyCompleter.isCompleted) {
            readyCompleter.complete(message);
          }
          return;
        }
        if (message is Map) {
          final id = message['id'] as int?;
          if (id == null) return;
          final c = _pending.remove(id);
          if (c == null || c.isCompleted) return;
          final errCode = message['errCode'] as int?;
          if (errCode != null) {
            final errMsg = (message['errMsg'] as String?) ?? 'unknown error';
            c.completeError(
              ComicArchiveException(
                ComicArchiveErrorCode.values[errCode],
                errMsg,
              ),
            );
          } else {
            c.complete(message['result']);
          }
        }
      });

      _isolate = await Isolate.spawn(_workerMain, recv.sendPort);
      _workerPort = await readyCompleter.future;
      completer.complete();
    } catch (e, st) {
      completer.completeError(e, st);
      _starting = null;
      rethrow;
    }
  }

  Future<Object?> _call(Map<String, Object?> req) async {
    await _ensureStarted();
    final id = _nextId++;
    final completer = Completer<Object?>();
    _pending[id] = completer;
    req['id'] = id;
    _workerPort!.send(req);
    return completer.future;
  }

  Future<List<ComicArchiveEntry>> listImages(
    String path, {
    String? passphrase,
  }) async {
    final res = await _call({
      'op': 'list',
      'path': path,
      'passphrase': passphrase,
    });
    final list = res as List<Object?>;
    return list
        .map((e) => ComicArchiveEntry.fromMap(e as Map<Object?, Object?>))
        .toList(growable: false);
  }

  Future<Uint8List> readPage(
    String path,
    int pageIndex, {
    String? passphrase,
    int maxBytes = FastZipArchiveReader.defaultMaxEntryBytes,
  }) {
    final dedupKey = '$path\x00${passphrase ?? ''}\x00$pageIndex\x00$maxBytes';
    final existing = _inflightReads[dedupKey];
    if (existing != null) return existing;

    final future = () async {
      try {
        final res = await _call({
          'op': 'read',
          'path': path,
          'passphrase': passphrase,
          'pageIndex': pageIndex,
          'maxBytes': maxBytes,
        });
        if (res is TransferableTypedData) {
          return res.materialize().asUint8List();
        }
        return res as Uint8List;
      } finally {
        _inflightReads.remove(dedupKey);
      }
    }();

    _inflightReads[dedupKey] = future;
    return future;
  }

  Future<void> closeArchive(String path) async {
    if (_workerPort == null) return;
    await _call({'op': 'close', 'path': path});
  }

  Future<void> disposeAll() async {
    if (_workerPort != null) {
      try {
        await _call({'op': 'closeAll'});
      } catch (_) {}
    }
    _receivePort?.close();
    _receivePort = null;
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _workerPort = null;
    _starting = null;
    for (final c in _pending.values) {
      if (!c.isCompleted) {
        c.completeError(
          const ComicArchiveException(
            ComicArchiveErrorCode.ioError,
            'Archive worker disposed',
          ),
        );
      }
    }
    _pending.clear();
    _inflightReads.clear();
  }
}

void _workerMain(SendPort mainPort) {
  final port = ReceivePort();
  mainPort.send(port.sendPort);

  const maxOpenSessions = 4;
  final sessions = <String, ComicArchiveSession>{};

  String sessionKey(String path, String? passphrase) =>
      '$path\x00${passphrase ?? ''}';

  ComicArchiveSession getOrOpen(String path, String? passphrase) {
    final key = sessionKey(path, passphrase);
    final existing = sessions.remove(key);
    if (existing != null) {
      sessions[key] = existing;
      return existing;
    }
    while (sessions.length >= maxOpenSessions) {
      final oldestKey = sessions.keys.first;
      sessions.remove(oldestKey)?.close();
    }
    final opened = ComicArchiveSession.open(path, passphrase: passphrase);
    sessions[key] = opened;
    return opened;
  }

  port.listen((message) {
    if (message is! Map) return;
    final id = message['id'] as int;
    final op = message['op'] as String;
    try {
      switch (op) {
        case 'list':
          final path = message['path'] as String;
          final passphrase = message['passphrase'] as String?;
          final session = getOrOpen(path, passphrase);
          mainPort.send({
            'id': id,
            'result': session.imageEntries.map((e) => e.toMap()).toList(),
          });
          break;
        case 'read':
          final path = message['path'] as String;
          final passphrase = message['passphrase'] as String?;
          final pageIndex = message['pageIndex'] as int;
          final maxBytes = message['maxBytes'] as int;
          final session = getOrOpen(path, passphrase);
          final bytes = session.readPageBytes(pageIndex, maxBytes: maxBytes);
          mainPort.send({
            'id': id,
            'result': TransferableTypedData.fromList([bytes]),
          });
          break;
        case 'close':
          final path = message['path'] as String;
          final prefix = '$path\x00';
          final keys =
              sessions.keys.where((k) => k.startsWith(prefix)).toList();
          for (final k in keys) {
            sessions.remove(k)?.close();
          }
          mainPort.send({'id': id, 'result': null});
          break;
        case 'closeAll':
          for (final s in sessions.values) {
            s.close();
          }
          sessions.clear();
          mainPort.send({'id': id, 'result': null});
          break;
      }
    } on ComicArchiveException catch (e) {
      mainPort.send({
        'id': id,
        'errCode': e.code.index,
        'errMsg': e.message,
      });
    } catch (e) {
      mainPort.send({
        'id': id,
        'errCode': ComicArchiveErrorCode.ioError.index,
        'errMsg': e.toString(),
      });
    }
  });
}
