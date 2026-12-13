import 'dart:async';
import 'dart:io';

import '../setting/download_setting.dart';
import 'archive_download_service.dart';
import 'gallery_download/gallery_download_service.dart';

typedef RestoreResult = ({int count, bool complete});

/// 每个下载服务独立排队。相同目录、相同模式的请求共用结果，手动核对不能被自动扫描替代。
class DownloadRestoreQueue {
  DownloadRestoreQueue(this._restore);

  final Future<RestoreResult> Function(String root, bool automatic) _restore;
  final _pending = <(String, bool), Future<RestoreResult>>{};
  Future<void> _idle = Future.value();

  Future<void> get idle => _idle;

  /// 首屏后才首次访问。扫描不完整时，不能据此判定超分辨率任务丢失了来源。
  late final Future<bool> startup = downloadSetting.restoreTasksAutomatically.value ? _enqueue(true).then((result) => result.complete) : Future.value(true);

  Future<int> run({required bool automatic}) => _enqueue(automatic).then((result) => result.count);

  Future<RestoreResult> _enqueue(bool automatic) {
    final root = downloadSetting.downloadPath.value;
    final key = (root, automatic);
    return _pending.putIfAbsent(key, () {
      final previous = _idle;
      final done = Completer<void>();
      _idle = done.future;
      return previous.then((_) async {
        if (downloadSetting.downloadPath.value != root) {
          return (count: 0, complete: false);
        }
        return _restore(root, automatic);
      }).whenComplete(() {
        _pending.remove(key);
        done.complete();
      });
    });
  }
}

final _scans = <String, Future<List<FileSystemEntity>>>{};

/// 两个下载服务在首屏后同时恢复，共用一次目录列举。手动恢复仍逐项核对元数据。
Future<List<FileSystemEntity>> listDownloadRestoreCandidates({required bool automatic}) {
  final root = downloadSetting.downloadPath.value;
  if (!automatic) {
    return _listEntries(Directory(root));
  }
  return _scans[root] ??= _unknownEntries(root).whenComplete(() {
    _scans.remove(root);
  });
}

Future<List<FileSystemEntity>> _listEntries(Directory dir) async {
  if (!await dir.exists()) {
    return [];
  }
  return dir.list().toList();
}

Future<List<FileSystemEntity>> _unknownEntries(String root) async {
  // 只跳过与数据库路径完全相同的目录。同一编号下改过名的目录仍需检查，才能修复旧路径。
  final knownPaths = <String>{
    ...archiveDownloadService.knownDownloadDirectories,
    ...galleryDownloadService.knownDownloadDirectories,
  };
  final entries = await _listEntries(Directory(root));
  return entries.where((entry) => entry is! Directory || !knownPaths.contains(entry.path)).toList();
}
