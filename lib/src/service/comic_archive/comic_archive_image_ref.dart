import 'dart:typed_data';

import 'package:comic_archive_ffi/comic_archive_ffi.dart';

/// Immutable locator for a single page stored inside a comic archive.
/// [passphrase] is kept strictly in memory for the active session and never
/// serialized to disk.
class ComicArchiveImageRef {
  final String archivePath;
  final int pageIndex;
  final String entryName;
  final String? passphrase;

  const ComicArchiveImageRef({
    required this.archivePath,
    required this.pageIndex,
    required this.entryName,
    this.passphrase,
  });

  String get lowerEntryName => entryName.toLowerCase();

  String get cacheKey => 'archive://$archivePath#$pageIndex:$entryName';

  Future<Uint8List> readBytes() {
    return ComicArchiveWorker.instance.readPage(
      archivePath,
      pageIndex,
      passphrase: passphrase,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is ComicArchiveImageRef &&
        other.archivePath == archivePath &&
        other.pageIndex == pageIndex &&
        other.entryName == entryName &&
        other.passphrase == passphrase;
  }

  @override
  int get hashCode => Object.hash(archivePath, pageIndex, entryName, passphrase);
}
