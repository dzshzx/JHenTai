import 'dart:io';
import 'dart:typed_data';

import 'archive_entry.dart';

class _ZipRecord {
  final int rawIndex;
  final String normalizedName;
  final int method;
  final int compressedSize;
  final int uncompressedSize;
  final int localHeaderOffset;
  final int flags;

  const _ZipRecord({
    required this.rawIndex,
    required this.normalizedName,
    required this.method,
    required this.compressedSize,
    required this.uncompressedSize,
    required this.localHeaderOffset,
    required this.flags,
  });

  bool get isEncrypted => (flags & 0x0001) != 0;
}

/// O(1) random-access ZIP/CBZ reader using Central Directory offsets and
/// dart:io's native C zlib implementation.
class FastZipArchiveReader {
  static const int defaultMaxEntryBytes = 64 * 1024 * 1024;

  final RandomAccessFile _raf;
  final List<_ZipRecord> _recordsByRawIndex;
  final List<ComicArchiveEntry> imageEntries;

  FastZipArchiveReader._(
    this._raf,
    this._recordsByRawIndex,
    this.imageEntries,
  );

  static FastZipArchiveReader open(String path) {
    final RandomAccessFile raf;
    try {
      raf = File(path).openSync(mode: FileMode.read);
    } on FileSystemException catch (e) {
      throw ComicArchiveException(ComicArchiveErrorCode.ioError, e.message);
    }

    try {
      final fileLen = raf.lengthSync();
      if (fileLen < 22) {
        throw const ComicArchiveException(
          ComicArchiveErrorCode.corrupted,
          'ZIP file is too small or truncated',
        );
      }

      final searchLen = fileLen < 65557 ? fileLen : 65557;
      raf.setPositionSync(fileLen - searchLen);
      final tail = raf.readSync(searchLen);

      int eocdPos = -1;
      for (int i = tail.length - 22; i >= 0; i--) {
        if (tail[i] == 0x50 &&
            tail[i + 1] == 0x4b &&
            tail[i + 2] == 0x05 &&
            tail[i + 3] == 0x06) {
          final commentLen = tail[i + 20] | (tail[i + 21] << 8);
          if (i + 22 + commentLen == tail.length) {
            eocdPos = i;
            break;
          }
          if (eocdPos < 0) eocdPos = i;
        }
      }
      if (eocdPos < 0) {
        throw const ComicArchiveException(
          ComicArchiveErrorCode.corrupted,
          'ZIP End of Central Directory not found',
        );
      }

      final eocd = ByteData.sublistView(tail, eocdPos);
      int totalEntries = eocd.getUint16(10, Endian.little);
      int cdSize = eocd.getUint32(12, Endian.little);
      int cdOffset = eocd.getUint32(16, Endian.little);

      // Handle ZIP64 EOCD if needed
      if (totalEntries == 0xFFFF ||
          cdSize == 0xFFFFFFFF ||
          cdOffset == 0xFFFFFFFF) {
        final eocdAbsOffset = (fileLen - searchLen) + eocdPos;
        if (eocdAbsOffset >= 20) {
          raf.setPositionSync(eocdAbsOffset - 20);
          final loc = raf.readSync(20);
          final lbd = ByteData.sublistView(loc);
          if (lbd.getUint32(0, Endian.little) == 0x07064b50) {
            final zip64EocdOffset = lbd.getUint64(8, Endian.little);
            if (zip64EocdOffset >= 0 && zip64EocdOffset + 56 <= fileLen) {
              raf.setPositionSync(zip64EocdOffset);
              final z64 = raf.readSync(56);
              final zbd = ByteData.sublistView(z64);
              if (zbd.getUint32(0, Endian.little) == 0x06064b50) {
                totalEntries = zbd.getUint64(32, Endian.little);
                cdSize = zbd.getUint64(40, Endian.little);
                cdOffset = zbd.getUint64(48, Endian.little);
              }
            }
          }
        }
      }

      if (cdOffset < 0 || cdSize < 0 || cdOffset + cdSize > fileLen) {
        throw const ComicArchiveException(
          ComicArchiveErrorCode.corrupted,
          'ZIP Central Directory out of bounds',
        );
      }

      raf.setPositionSync(cdOffset);
      final cd = raf.readSync(cdSize);
      final cbd = ByteData.sublistView(cd);

      final records = <_ZipRecord>[];
      final images = <ComicArchiveEntry>[];
      int pos = 0;
      for (int i = 0; i < totalEntries && pos + 46 <= cd.length; i++) {
        if (cbd.getUint32(pos, Endian.little) != 0x02014b50) {
          throw const ComicArchiveException(
            ComicArchiveErrorCode.corrupted,
            'Invalid ZIP Central Directory entry signature',
          );
        }
        final flags = cbd.getUint16(pos + 8, Endian.little);
        final method = cbd.getUint16(pos + 10, Endian.little);
        int compSize = cbd.getUint32(pos + 20, Endian.little);
        int uncompSize = cbd.getUint32(pos + 24, Endian.little);
        final nameLen = cbd.getUint16(pos + 28, Endian.little);
        final extraLen = cbd.getUint16(pos + 30, Endian.little);
        final commentLen = cbd.getUint16(pos + 32, Endian.little);
        int localOffset = cbd.getUint32(pos + 42, Endian.little);

        if (pos + 46 + nameLen + extraLen + commentLen > cd.length) {
          throw const ComicArchiveException(
            ComicArchiveErrorCode.corrupted,
            'Truncated ZIP Central Directory entry',
          );
        }

        final rawName = Uint8List.sublistView(cd, pos + 46, pos + 46 + nameLen);
        final extraStart = pos + 46 + nameLen;
        if (uncompSize == 0xFFFFFFFF ||
            compSize == 0xFFFFFFFF ||
            localOffset == 0xFFFFFFFF) {
          final parsed = _parseZip64Extra(
            cd,
            extraStart,
            extraLen,
            uncompSize == 0xFFFFFFFF,
            compSize == 0xFFFFFFFF,
            localOffset == 0xFFFFFFFF,
          );
          if (parsed.uncomp != null) uncompSize = parsed.uncomp!;
          if (parsed.comp != null) compSize = parsed.comp!;
          if (parsed.offset != null) localOffset = parsed.offset!;
        }

        final decoded = ComicArchivePathUtil.decodeEntryName(rawName);
        final isDir = decoded.endsWith('/') || decoded.endsWith('\\');
        final normalized = ComicArchivePathUtil.normalizeEntryPath(decoded);

        final rec = _ZipRecord(
          rawIndex: i,
          normalizedName: normalized,
          method: method,
          compressedSize: compSize,
          uncompressedSize: uncompSize,
          localHeaderOffset: localOffset,
          flags: flags,
        );
        records.add(rec);

        if (!isDir &&
            ComicArchivePathUtil.isDisplayableImageEntry(normalized)) {
          images.add(
            ComicArchiveEntry(
              rawIndex: i,
              name: normalized,
              size: uncompSize,
              isEncrypted: rec.isEncrypted,
            ),
          );
        }

        pos += 46 + nameLen + extraLen + commentLen;
      }

      images.sort(
        (a, b) => ComicArchivePathUtil.naturalCompare(a.name, b.name),
      );
      return FastZipArchiveReader._(raf, records, images);
    } catch (_) {
      raf.closeSync();
      rethrow;
    }
  }

  static ({int? uncomp, int? comp, int? offset}) _parseZip64Extra(
    Uint8List cd,
    int start,
    int len,
    bool needUncomp,
    bool needComp,
    bool needOffset,
  ) {
    final bd = ByteData.sublistView(cd);
    int p = start;
    final end = start + len;
    while (p + 4 <= end) {
      final headerId = bd.getUint16(p, Endian.little);
      final dataSize = bd.getUint16(p + 2, Endian.little);
      p += 4;
      if (p + dataSize > end) break;
      if (headerId == 0x0001) {
        int q = p;
        int? uncomp;
        int? comp;
        int? offset;
        if (needUncomp && q + 8 <= p + dataSize) {
          uncomp = bd.getUint64(q, Endian.little);
          q += 8;
        }
        if (needComp && q + 8 <= p + dataSize) {
          comp = bd.getUint64(q, Endian.little);
          q += 8;
        }
        if (needOffset && q + 8 <= p + dataSize) {
          offset = bd.getUint64(q, Endian.little);
          q += 8;
        }
        return (uncomp: uncomp, comp: comp, offset: offset);
      }
      p += dataSize;
    }
    return (uncomp: null, comp: null, offset: null);
  }

  Uint8List readByRawIndex(
    int rawIndex, {
    int maxBytes = defaultMaxEntryBytes,
  }) {
    if (rawIndex < 0 || rawIndex >= _recordsByRawIndex.length) {
      throw const ComicArchiveException(
        ComicArchiveErrorCode.corrupted,
        'ZIP entry index out of range',
      );
    }
    final rec = _recordsByRawIndex[rawIndex];
    if (rec.isEncrypted) {
      throw const ComicArchiveException(
        ComicArchiveErrorCode.passwordRequired,
        'ZIP entry is encrypted',
      );
    }
    if (rec.uncompressedSize > maxBytes) {
      throw ComicArchiveException(
        ComicArchiveErrorCode.entryTooLarge,
        'Entry ${rec.normalizedName} exceeds $maxBytes bytes limit',
      );
    }
    if (rec.method != 0 && rec.method != 8) {
      throw ComicArchiveException(
        ComicArchiveErrorCode.unsupportedCompression,
        'Unsupported ZIP compression method ${rec.method}',
      );
    }

    _raf.setPositionSync(rec.localHeaderOffset);
    final lh = _raf.readSync(30);
    if (lh.length < 30) {
      throw const ComicArchiveException(
        ComicArchiveErrorCode.corrupted,
        'Truncated ZIP local file header',
      );
    }
    final lbd = ByteData.sublistView(lh);
    if (lbd.getUint32(0, Endian.little) != 0x04034b50) {
      throw const ComicArchiveException(
        ComicArchiveErrorCode.corrupted,
        'Invalid ZIP local file header signature',
      );
    }
    final nameLen = lbd.getUint16(26, Endian.little);
    final extraLen = lbd.getUint16(28, Endian.little);
    _raf.setPositionSync(rec.localHeaderOffset + 30 + nameLen + extraLen);
    final comp = _raf.readSync(rec.compressedSize);
    if (comp.length < rec.compressedSize) {
      throw const ComicArchiveException(
        ComicArchiveErrorCode.corrupted,
        'Truncated ZIP compressed data',
      );
    }

    if (rec.method == 0) {
      return comp;
    }

    try {
      final decoded = ZLibDecoder(raw: true).convert(comp);
      if (decoded.length > maxBytes) {
        throw ComicArchiveException(
          ComicArchiveErrorCode.entryTooLarge,
          'Decompressed entry exceeds $maxBytes bytes limit',
        );
      }
      return decoded is Uint8List ? decoded : Uint8List.fromList(decoded);
    } on ComicArchiveException {
      rethrow;
    } catch (e) {
      throw ComicArchiveException(
        ComicArchiveErrorCode.corrupted,
        'ZIP inflate failed: $e',
      );
    }
  }

  void close() {
    _raf.closeSync();
  }
}
