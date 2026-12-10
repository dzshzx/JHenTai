import 'dart:typed_data';

import 'archive_entry.dart';
import 'fast_zip_reader.dart';
import 'native_archive_reader.dart';

/// Unified dual-engine comic archive session.
/// - Uses FastZipArchiveReader (O(1) Central Directory) for standard ZIP/CBZ.
/// - Falls back to NativeArchiveReader (libarchive FFI) for 7Z/CB7, RAR/CBR,
///   TAR/CBT, encrypted ZIP, or non-Deflate ZIP entries.
class ComicArchiveSession {
  final String path;
  final String? passphrase;
  FastZipArchiveReader? _fastZip;
  NativeArchiveReader? _native;
  late List<ComicArchiveEntry> imageEntries;

  ComicArchiveSession._({
    required this.path,
    required this.passphrase,
    FastZipArchiveReader? fastZip,
    NativeArchiveReader? native,
    required this.imageEntries,
  })  : _fastZip = fastZip,
        _native = native;

  static ComicArchiveSession open(
    String path, {
    String? passphrase,
    int nativeWindowCacheBytes = NativeArchiveReader.defaultWindowCacheBytes,
  }) {
    final hasPass = passphrase != null && passphrase.isNotEmpty;
    if (ComicArchivePathUtil.isZipPath(path) && !hasPass) {
      try {
        final fast = FastZipArchiveReader.open(path);
        final hasEncrypted = fast.imageEntries.any((e) => e.isEncrypted);
        if (!hasEncrypted) {
          return ComicArchiveSession._(
            path: path,
            passphrase: passphrase,
            fastZip: fast,
            imageEntries: fast.imageEntries,
          );
        }
        // Encrypted ZIP detected -> require passphrase or open via native
        fast.close();
        throw const ComicArchiveException(
          ComicArchiveErrorCode.passwordRequired,
          'Archive is password protected',
        );
      } on ComicArchiveException catch (e) {
        if (e.code == ComicArchiveErrorCode.passwordRequired ||
            e.code == ComicArchiveErrorCode.ioError) {
          rethrow;
        }
        // Fall through to native libarchive (e.g., mismatched extension like .cbz containing RAR)
      }
    }

    final native = NativeArchiveReader.open(
      path: path,
      passphrase: passphrase,
      maxCacheBytes: nativeWindowCacheBytes,
    );
    return ComicArchiveSession._(
      path: path,
      passphrase: passphrase,
      native: native,
      imageEntries: native.imageEntries,
    );
  }

  Uint8List readPageBytes(
    int pageIndex, {
    int maxBytes = FastZipArchiveReader.defaultMaxEntryBytes,
  }) {
    if (pageIndex < 0 || pageIndex >= imageEntries.length) {
      throw RangeError.index(pageIndex, imageEntries, 'pageIndex');
    }
    final entry = imageEntries[pageIndex];
    final fast = _fastZip;
    if (fast != null) {
      try {
        return fast.readByRawIndex(entry.rawIndex, maxBytes: maxBytes);
      } on ComicArchiveException catch (e) {
        if (e.code != ComicArchiveErrorCode.unsupportedCompression) {
          rethrow;
        }
        // Seamless fallback to native libarchive for non-Deflate ZIP methods
        fast.close();
        _fastZip = null;
        final native = NativeArchiveReader.open(
          path: path,
          passphrase: passphrase,
        );
        _native = native;
        imageEntries = native.imageEntries;
        final matched = imageEntries.where((e) => e.name == entry.name);
        final target = matched.isNotEmpty
            ? matched.first
            : (pageIndex < imageEntries.length
                ? imageEntries[pageIndex]
                : throw ComicArchiveException(
                    ComicArchiveErrorCode.corrupted,
                    'Entry ${entry.name} missing after native fallback',
                  ));
        return native.readByRawIndex(
          target.rawIndex,
          maxBytes: maxBytes,
          hasPassphrase: passphrase != null && passphrase!.isNotEmpty,
        );
      }
    }

    final native = _native;
    if (native == null) {
      throw const ComicArchiveException(
        ComicArchiveErrorCode.ioError,
        'Archive session is closed',
      );
    }
    return native.readByRawIndex(
      entry.rawIndex,
      maxBytes: maxBytes,
      hasPassphrase: passphrase != null && passphrase!.isNotEmpty,
    );
  }

  void close() {
    _fastZip?.close();
    _fastZip = null;
    _native?.close();
    _native = null;
  }
}
