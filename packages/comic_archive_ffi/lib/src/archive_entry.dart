import 'dart:convert';
import 'dart:typed_data';

enum ComicArchiveErrorCode {
  corrupted,
  passwordRequired,
  wrongPassword,
  unsupportedEncryption,
  entryTooLarge,
  unsupportedFormat,
  unsupportedCompression,
  ioError,
}

class ComicArchiveException implements Exception {
  final ComicArchiveErrorCode code;
  final String message;

  const ComicArchiveException(this.code, this.message);

  @override
  String toString() => 'ComicArchiveException($code): $message';
}

class ComicArchiveEntry {
  final int rawIndex;
  final String name;
  final int size;
  final bool isEncrypted;

  const ComicArchiveEntry({
    required this.rawIndex,
    required this.name,
    required this.size,
    this.isEncrypted = false,
  });

  Map<String, Object?> toMap() => {
        'rawIndex': rawIndex,
        'name': name,
        'size': size,
        'isEncrypted': isEncrypted,
      };

  factory ComicArchiveEntry.fromMap(Map<Object?, Object?> map) {
    return ComicArchiveEntry(
      rawIndex: map['rawIndex'] as int,
      name: map['name'] as String,
      size: map['size'] as int,
      isEncrypted: (map['isEncrypted'] as bool?) ?? false,
    );
  }
}

class ComicArchivePathUtil {
  ComicArchivePathUtil._();

  static const Set<String> supportedArchiveExtensions = {
    '.zip',
    '.cbz',
    '.rar',
    '.cbr',
    '.7z',
    '.cb7',
    '.tar',
    '.cbt',
  };

  static const Set<String> zipExtensions = {
    '.zip',
    '.cbz',
  };

  static const Set<String> imageExtensions = {
    '.jpg',
    '.jpeg',
    '.png',
    '.gif',
    '.webp',
    '.bmp',
    '.avif',
  };

  static String extensionOf(String path) {
    final normalized = path.replaceAll('\\', '/');
    final slash = normalized.lastIndexOf('/');
    final base = slash >= 0 ? normalized.substring(slash + 1) : normalized;
    final dot = base.lastIndexOf('.');
    if (dot <= 0) return '';
    return base.substring(dot).toLowerCase();
  }

  static bool isSupportedArchivePath(String path) {
    return supportedArchiveExtensions.contains(extensionOf(path));
  }

  static bool isZipPath(String path) {
    return zipExtensions.contains(extensionOf(path));
  }

  /// Normalize an archive entry path and resolve traversal segments safely.
  static String normalizeEntryPath(String rawPath) {
    final replaced = rawPath.replaceAll('\\', '/');
    final parts = <String>[];
    for (final seg in replaced.split('/')) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') {
        if (parts.isNotEmpty) parts.removeLast();
        continue;
      }
      parts.add(seg);
    }
    return parts.join('/');
  }

  /// Filter out macOS AppleDouble / metadata junk and non-image entries.
  static bool isDisplayableImageEntry(String normalizedPath) {
    if (normalizedPath.isEmpty) return false;
    final lower = normalizedPath.toLowerCase();
    final parts = lower.split('/');
    for (final seg in parts) {
      if (seg == '__macosx') return false;
    }
    final fileName = parts.last;
    if (fileName.startsWith('._') ||
        fileName == '.ds_store' ||
        fileName == 'thumbs.db') {
      return false;
    }
    return imageExtensions.contains(extensionOf(fileName));
  }

  /// Decode raw entry name bytes with UTF-8 first, falling back to lossless
  /// representation that escapes double-byte Shift-JIS/GBK trail bytes (such
  /// as 0x5C in "表" / "十" / "ソ") so they are never mistaken for path
  /// separators.
  static String decodeEntryName(Uint8List rawBytes) {
    if (rawBytes.isEmpty) return '';
    try {
      return utf8.decode(rawBytes, allowMalformed: false);
    } catch (_) {
      final sb = StringBuffer();
      int i = 0;
      while (i < rawBytes.length) {
        final b = rawBytes[i];
        if (b >= 0x81 && i + 1 < rawBytes.length) {
          final b2 = rawBytes[i + 1];
          if (b2 >= 0x40 && b2 <= 0xfe && b2 != 0x7f) {
            sb.write('%');
            sb.write(b.toRadixString(16).padLeft(2, '0'));
            sb.write('%');
            sb.write(b2.toRadixString(16).padLeft(2, '0'));
            i += 2;
            continue;
          }
        }
        if (b >= 0x20 && b < 0x7f) {
          sb.writeCharCode(b);
        } else {
          sb.write('%');
          sb.write(b.toRadixString(16).padLeft(2, '0'));
        }
        i++;
      }
      return sb.toString();
    }
  }

  /// Natural order string comparison: "2.jpg" < "10.jpg", case-insensitive.
  static int naturalCompare(String a, String b) {
    final la = a.toLowerCase();
    final lb = b.toLowerCase();
    int ia = 0;
    int ib = 0;
    while (ia < la.length && ib < lb.length) {
      final ca = la.codeUnitAt(ia);
      final cb = lb.codeUnitAt(ib);
      final da = _isDigit(ca);
      final db = _isDigit(cb);
      if (da && db) {
        int za = ia;
        while (za < la.length && la.codeUnitAt(za) == 0x30) {
          za++;
        }
        int zb = ib;
        while (zb < lb.length && lb.codeUnitAt(zb) == 0x30) {
          zb++;
        }

        int ea = za;
        while (ea < la.length && _isDigit(la.codeUnitAt(ea))) {
          ea++;
        }
        int eb = zb;
        while (eb < lb.length && _isDigit(lb.codeUnitAt(eb))) {
          eb++;
        }

        final lenA = ea - za;
        final lenB = eb - zb;
        if (lenA != lenB) return lenA.compareTo(lenB);

        for (int k = 0; k < lenA; k++) {
          final diff = la.codeUnitAt(za + k) - lb.codeUnitAt(zb + k);
          if (diff != 0) return diff;
        }
        // Tie-break on leading zero count
        final totalA = ea - ia;
        final totalB = eb - ib;
        if (totalA != totalB) return totalA.compareTo(totalB);

        ia = ea;
        ib = eb;
      } else {
        if (ca != cb) return ca.compareTo(cb);
        ia++;
        ib++;
      }
    }
    return (la.length - ia).compareTo(lb.length - ib);
  }

  static bool _isDigit(int codeUnit) => codeUnit >= 0x30 && codeUnit <= 0x39;
}
