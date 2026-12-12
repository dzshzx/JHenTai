import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart';

class FileUtil {
  static final RegExp _galleryPathPattern = RegExp(r'\d+ - .*');
  static final RegExp _archivePathPattern = RegExp(r'Archive - \d+ - .*');

  static bool isImageExtension(String path) {
    String s = path.toLowerCase();
    return s.endsWith('.jpg') || s.endsWith('.png') || s.endsWith('.gif') || s.endsWith('.jpeg') || s.endsWith('.webp');
  }

  static bool isJHenTaiGalleryDirectory(Directory directory) {
    return _galleryPathPattern.hasMatch(directory.path) || _archivePathPattern.hasMatch(directory.path);
  }

  static bool isJHenTaiFile(File file) {
    return basename(file.path) == '.nomedia' || _galleryPathPattern.hasMatch(file.parent.path) || _archivePathPattern.hasMatch(file.parent.path);
  }

  static int naturalCompareFile(File aFile, File bFile) {
    return naturalCompare(basenameWithoutExtension(aFile.path), basenameWithoutExtension(bFile.path));
  }

  /// 自然排序只用文件名，每页只拆一次数字和文字，避免在每次比较时反复拆路径。
  static List<String> sortedImageNames(Iterable<FileSystemEntity> entries) {
    final images = [
      for (final file in entries.whereType<File>())
        if (isImageExtension(file.path)) (name: basename(file.path), parts: _parts(basenameWithoutExtension(file.path))),
    ];
    images.sort((a, b) => _compareParts(a.parts, b.parts));
    return images.map((image) => image.name).toList(growable: false);
  }

  static final _partPattern = RegExp(r'(\d+|\D+)');

  static List<(String, int?)> _parts(String name) {
    return _partPattern.allMatches(name).map((match) {
      final text = match[0]!;
      return (text, int.tryParse(text));
    }).toList(growable: false);
  }

  static int naturalCompare(String a, String b) => _compareParts(_parts(a), _parts(b));

  static int _compareParts(List<(String, int?)> a, List<(String, int?)> b) {
    for (var i = 0; i < a.length && i < b.length; i++) {
      final (left, aNumber) = a[i];
      final (right, bNumber) = b[i];
      if (left == right) {
        continue;
      }
      if (aNumber != null && bNumber != null && aNumber != bNumber) {
        return aNumber.compareTo(bNumber);
      }
      return left.compareTo(right);
    }
    return a.length.compareTo(b.length);
  }

  static Future<String> computeSha1Hash(File file) {
    return file.readAsBytes().then((bytes) {
      return sha1.convert(bytes).toString();
    });
  }

  /// Truncates [title] so that its UTF-8 encoded length does not exceed
  /// [maxBytes], always cutting at a code-point boundary so the result is
  /// always valid UTF-8. [maxBytes] covers the title portion only; the caller
  /// is responsible for subtracting the byte length of any surrounding prefix
  /// or suffix before passing [maxBytes].
  static String truncateTitleToBytes(String title, int maxBytes) {
    List<int> bytes = utf8.encode(title);
    if (bytes.length <= maxBytes) {
      return title;
    }
    int end = maxBytes;
    while (end > 0 && (bytes[end] & 0xC0) == 0x80) {
      end--;
    }
    return utf8.decode(bytes.sublist(0, end)).trim();
  }
}
