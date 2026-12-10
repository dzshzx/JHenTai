import 'dart:collection';
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'archive_entry.dart';

final class _CaEntryInfo extends ffi.Struct {
  @ffi.Int32()
  external int rawIndex;

  external ffi.Pointer<ffi.Uint8> rawName;

  @ffi.Int32()
  external int rawNameLen;

  @ffi.Int64()
  external int size;

  @ffi.Int32()
  external int isRegularFile;

  @ffi.Int32()
  external int isEncrypted;
}

typedef _CaOpenC = ffi.Pointer<ffi.Void> Function(
  ffi.Pointer<Utf8> path,
  ffi.Int32 fd,
  ffi.Pointer<Utf8> passphrase,
  ffi.Pointer<ffi.Uint8> errBuf,
  ffi.Int32 errLen,
);
typedef _CaOpenDart = ffi.Pointer<ffi.Void> Function(
  ffi.Pointer<Utf8> path,
  int fd,
  ffi.Pointer<Utf8> passphrase,
  ffi.Pointer<ffi.Uint8> errBuf,
  int errLen,
);

typedef _CaListEntriesC = ffi.Int32 Function(
  ffi.Pointer<ffi.Void> archive,
  ffi.Pointer<ffi.Pointer<_CaEntryInfo>> outEntries,
  ffi.Pointer<ffi.Uint8> errBuf,
  ffi.Int32 errLen,
);
typedef _CaListEntriesDart = int Function(
  ffi.Pointer<ffi.Void> archive,
  ffi.Pointer<ffi.Pointer<_CaEntryInfo>> outEntries,
  ffi.Pointer<ffi.Uint8> errBuf,
  int errLen,
);

typedef _CaFreeEntriesC = ffi.Void Function(
  ffi.Pointer<_CaEntryInfo> entries,
  ffi.Int32 count,
);
typedef _CaFreeEntriesDart = void Function(
  ffi.Pointer<_CaEntryInfo> entries,
  int count,
);

typedef _CaReadEntryC = ffi.Int32 Function(
  ffi.Pointer<ffi.Void> archive,
  ffi.Int32 targetRawIndex,
  ffi.Int64 maxBytes,
  ffi.Pointer<ffi.Pointer<ffi.Uint8>> outBuf,
  ffi.Pointer<ffi.Int64> outLen,
  ffi.Pointer<ffi.Uint8> errBuf,
  ffi.Int32 errLen,
);
typedef _CaReadEntryDart = int Function(
  ffi.Pointer<ffi.Void> archive,
  int targetRawIndex,
  int maxBytes,
  ffi.Pointer<ffi.Pointer<ffi.Uint8>> outBuf,
  ffi.Pointer<ffi.Int64> outLen,
  ffi.Pointer<ffi.Uint8> errBuf,
  int errLen,
);

typedef _CaFreeBufferC = ffi.Void Function(ffi.Pointer<ffi.Uint8> buf);
typedef _CaFreeBufferDart = void Function(ffi.Pointer<ffi.Uint8> buf);

typedef _CaCloseC = ffi.Void Function(ffi.Pointer<ffi.Void> archive);
typedef _CaCloseDart = void Function(ffi.Pointer<ffi.Void> archive);

class _NativeBindings {
  final _CaOpenDart caOpen;
  final _CaListEntriesDart caListEntries;
  final _CaFreeEntriesDart caFreeEntries;
  final _CaReadEntryDart caReadEntry;
  final _CaFreeBufferDart caFreeBuffer;
  final _CaCloseDart caClose;

  _NativeBindings(ffi.DynamicLibrary lib)
      : caOpen = lib.lookupFunction<_CaOpenC, _CaOpenDart>('ca_open'),
        caListEntries = lib.lookupFunction<_CaListEntriesC, _CaListEntriesDart>(
            'ca_list_entries'),
        caFreeEntries = lib.lookupFunction<_CaFreeEntriesC, _CaFreeEntriesDart>(
            'ca_free_entries'),
        caReadEntry = lib
            .lookupFunction<_CaReadEntryC, _CaReadEntryDart>('ca_read_entry'),
        caFreeBuffer = lib.lookupFunction<_CaFreeBufferC, _CaFreeBufferDart>(
            'ca_free_buffer'),
        caClose = lib.lookupFunction<_CaCloseC, _CaCloseDart>('ca_close');

  static _NativeBindings? _instance;

  static _NativeBindings get instance {
    final existing = _instance;
    if (existing != null) return existing;
    final lib = _loadDynamicLibrary();
    final created = _NativeBindings(lib);
    _instance = created;
    return created;
  }

  static ffi.DynamicLibrary _loadDynamicLibrary() {
    final overridePath = Platform.environment['COMIC_ARCHIVE_FFI_LIB_PATH'];
    if (overridePath != null && overridePath.isNotEmpty) {
      return ffi.DynamicLibrary.open(overridePath);
    }
    if (Platform.isIOS || Platform.isMacOS) {
      try {
        return ffi.DynamicLibrary.open(
          'comic_archive_ffi.framework/comic_archive_ffi',
        );
      } catch (_) {
        return ffi.DynamicLibrary.process();
      }
    }
    if (Platform.isAndroid || Platform.isLinux) {
      return ffi.DynamicLibrary.open('libcomic_archive_ffi.so');
    }
    throw const ComicArchiveException(
      ComicArchiveErrorCode.unsupportedFormat,
      'Native archive reader is only supported on Android, iOS, and Linux',
    );
  }
}

/// Native libarchive-backed streaming reader with bounded LRU window cache.
class NativeArchiveReader {
  static const int defaultMaxEntryBytes = 64 * 1024 * 1024;
  static const int defaultWindowCacheBytes = 48 * 1024 * 1024;

  final _NativeBindings _bindings;
  ffi.Pointer<ffi.Void> _handle;
  final List<ComicArchiveEntry> imageEntries;
  final int maxCacheBytes;
  final LinkedHashMap<int, Uint8List> _lruCache = LinkedHashMap();
  int _cachedBytes = 0;
  bool _closed = false;

  NativeArchiveReader._(
    this._bindings,
    this._handle,
    this.imageEntries,
    this.maxCacheBytes,
  );

  static NativeArchiveReader open({
    String? path,
    int fd = -1,
    String? passphrase,
    int maxCacheBytes = defaultWindowCacheBytes,
  }) {
    final bindings = _NativeBindings.instance;
    final errBuf = calloc<ffi.Uint8>(512);
    final pathPtr =
        (path != null && path.isNotEmpty) ? path.toNativeUtf8() : ffi.nullptr;
    final passPtr = (passphrase != null && passphrase.isNotEmpty)
        ? passphrase.toNativeUtf8()
        : ffi.nullptr;

    ffi.Pointer<ffi.Void> handle = ffi.nullptr;
    try {
      handle = bindings.caOpen(pathPtr, fd, passPtr, errBuf, 512);
      if (handle == ffi.nullptr) {
        final msg = _readCString(errBuf);
        throw _mapError(msg,
            hasPassphrase: passphrase != null && passphrase.isNotEmpty);
      }

      final outEntriesPtr = calloc<ffi.Pointer<_CaEntryInfo>>();
      try {
        final count =
            bindings.caListEntries(handle, outEntriesPtr, errBuf, 512);
        if (count < 0) {
          final msg = _readCString(errBuf);
          bindings.caClose(handle);
          handle = ffi.nullptr;
          throw _mapError(msg,
              hasPassphrase: passphrase != null && passphrase.isNotEmpty);
        }

        final entriesPtr = outEntriesPtr.value;
        final images = <ComicArchiveEntry>[];
        try {
          for (int i = 0; i < count; i++) {
            final item = (entriesPtr + i).ref;
            if (item.isRegularFile == 0) continue;
            final rawBytes = item.rawName == ffi.nullptr || item.rawNameLen <= 0
                ? Uint8List(0)
                : Uint8List.fromList(item.rawName.asTypedList(item.rawNameLen));
            final decoded = ComicArchivePathUtil.decodeEntryName(rawBytes);
            final normalized = ComicArchivePathUtil.normalizeEntryPath(decoded);
            if (!ComicArchivePathUtil.isDisplayableImageEntry(normalized)) {
              continue;
            }
            images.add(
              ComicArchiveEntry(
                rawIndex: item.rawIndex,
                name: normalized,
                size: item.size,
                isEncrypted: item.isEncrypted != 0,
              ),
            );
          }
        } finally {
          if (entriesPtr != ffi.nullptr) {
            bindings.caFreeEntries(entriesPtr, count);
          }
        }

        images.sort(
          (a, b) => ComicArchivePathUtil.naturalCompare(a.name, b.name),
        );
        return NativeArchiveReader._(bindings, handle, images, maxCacheBytes);
      } finally {
        calloc.free(outEntriesPtr);
      }
    } finally {
      if (pathPtr != ffi.nullptr) calloc.free(pathPtr);
      if (passPtr != ffi.nullptr) calloc.free(passPtr);
      calloc.free(errBuf);
    }
  }

  Uint8List readByRawIndex(
    int rawIndex, {
    int maxBytes = defaultMaxEntryBytes,
    bool hasPassphrase = false,
  }) {
    if (_closed) {
      throw const ComicArchiveException(
        ComicArchiveErrorCode.ioError,
        'Archive reader is already closed',
      );
    }

    final cached = _lruCache.remove(rawIndex);
    if (cached != null) {
      _lruCache[rawIndex] = cached;
      if (cached.length > maxBytes) {
        throw ComicArchiveException(
          ComicArchiveErrorCode.entryTooLarge,
          'Cached entry exceeds $maxBytes bytes limit',
        );
      }
      return cached;
    }

    final outBufPtr = calloc<ffi.Pointer<ffi.Uint8>>();
    final outLenPtr = calloc<ffi.Int64>();
    final errBuf = calloc<ffi.Uint8>(512);
    try {
      final rc = _bindings.caReadEntry(
        _handle,
        rawIndex,
        maxBytes,
        outBufPtr,
        outLenPtr,
        errBuf,
        512,
      );
      if (rc != 0) {
        final msg = _readCString(errBuf);
        if (rc == -5 || rc == -7) {
          throw ComicArchiveException(ComicArchiveErrorCode.entryTooLarge, msg);
        }
        throw _mapError(msg, hasPassphrase: hasPassphrase);
      }

      final buf = outBufPtr.value;
      final len = outLenPtr.value;
      final bytes = (buf != ffi.nullptr && len > 0)
          ? Uint8List.fromList(buf.asTypedList(len))
          : Uint8List(0);
      if (buf != ffi.nullptr) {
        _bindings.caFreeBuffer(buf);
      }

      _putCache(rawIndex, bytes);
      return bytes;
    } finally {
      calloc.free(outBufPtr);
      calloc.free(outLenPtr);
      calloc.free(errBuf);
    }
  }

  void _putCache(int rawIndex, Uint8List bytes) {
    if (bytes.length > maxCacheBytes) return;
    while (
        _cachedBytes + bytes.length > maxCacheBytes && _lruCache.isNotEmpty) {
      final oldestKey = _lruCache.keys.first;
      _cachedBytes -= _lruCache.remove(oldestKey)!.length;
    }
    _lruCache[rawIndex] = bytes;
    _cachedBytes += bytes.length;
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _lruCache.clear();
    _cachedBytes = 0;
    if (_handle != ffi.nullptr) {
      _bindings.caClose(_handle);
      _handle = ffi.nullptr;
    }
  }

  static String _readCString(ffi.Pointer<ffi.Uint8> ptr) {
    if (ptr == ffi.nullptr) return 'unknown error';
    int len = 0;
    while (len < 512 && ptr[len] != 0) {
      len++;
    }
    return utf8.decode(ptr.asTypedList(len), allowMalformed: true);
  }

  static ComicArchiveException _mapError(
    String msg, {
    required bool hasPassphrase,
  }) {
    final lower = msg.toLowerCase();
    if (lower.contains('failed to open') ||
        lower.contains('no such file') ||
        lower.contains('permission denied')) {
      return ComicArchiveException(ComicArchiveErrorCode.ioError, msg);
    }
    if (lower.contains('header is encrypted') ||
        lower.contains('encryption is not supported') ||
        lower.contains('encryption support unavailable') ||
        lower.contains('decryption is unsupported') ||
        lower.contains('file content is encrypted')) {
      return ComicArchiveException(
        ComicArchiveErrorCode.unsupportedEncryption,
        msg,
      );
    }
    if (lower.contains('passphrase') || lower.contains('password')) {
      return ComicArchiveException(
        hasPassphrase
            ? ComicArchiveErrorCode.wrongPassword
            : ComicArchiveErrorCode.passwordRequired,
        msg,
      );
    }
    if (hasPassphrase &&
        (lower.contains('incorrect') ||
            lower.contains('bad crc') ||
            lower.contains('decompression failed'))) {
      return ComicArchiveException(ComicArchiveErrorCode.wrongPassword, msg);
    }
    if (lower.contains('exceeds max')) {
      return ComicArchiveException(ComicArchiveErrorCode.entryTooLarge, msg);
    }
    return ComicArchiveException(ComicArchiveErrorCode.corrupted, msg);
  }
}
