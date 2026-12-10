import 'dart:io';

import 'package:path/path.dart' as p;

import '../../utils/file_util.dart';

/// 归档在下载目录里的磁盘布局：每本归档只占一个文件夹 `Archive - {gid} - {标题}`，
/// 元数据、ComicInfo.xml 以及免解压直读时的压缩包都放在这个文件夹里。
///
/// 下载过程中压缩包仍写在下载目录根部的 `ArchiveV2 - {gid} - {标题}.zip`，
/// 下载完成并校验通过后才由 [adoptDownloadedFile] 挪进文件夹。
class ArchiveGalleryLayout {
  ArchiveGalleryLayout._();

  /// 文件夹里压缩包的固定文件名，不随标题变化，也不会把标题在路径里重复一遍。
  static const String packedFileName = 'archive.zip';

  static const String _downloadingPrefix = 'ArchiveV2 - ';
  static const String _galleryDirPrefix = 'Archive - ';

  static String packedPathIn(String galleryDirPath) => p.join(galleryDirPath, packedFileName);

  /// 文件夹里有没有解压出来的图片（解压模式的布局）。
  static bool hasUnpackedImages(String galleryDirPath) {
    final Directory directory = Directory(galleryDirPath);
    if (!directory.existsSync()) {
      return false;
    }
    return directory.listSync().whereType<File>().any((file) => FileUtil.isImageExtension(file.path));
  }

  /// 文件夹里有没有可读的页面：解压出的图片，或挪进来的压缩包。
  static bool hasReadablePages(String galleryDirPath) {
    return hasUnpackedImages(galleryDirPath) || File(packedPathIn(galleryDirPath)).existsSync();
  }

  /// 由下载目录根部的压缩包文件名推出它所属的文件夹路径；文件名不符合下载命名时返回 null。
  static String? galleryDirForDownloadedFile(String downloadedPath) {
    final String name = p.basename(downloadedPath);
    if (!name.startsWith(_downloadingPrefix) || p.extension(name).toLowerCase() != '.zip') {
      return null;
    }
    final String rest = p.basenameWithoutExtension(name).substring(_downloadingPrefix.length);
    return p.join(p.dirname(downloadedPath), '$_galleryDirPrefix$rest');
  }

  /// 把下载目录根部已下载完成的压缩包挪进文件夹，返回之后应读取的压缩包路径。
  ///
  /// 两种情况不挪，压缩包留在原处照常读取：
  /// - 文件夹里还没有元数据：先挪的话，中途中断会留下一个只有压缩包的文件夹，
  ///   本地画廊会把它当成普通漫画重复显示，恢复下载记录时也找不到它；
  /// - 文件夹里已有解压出的图片：那是解压模式下用户选择保留压缩包的布局。
  ///
  /// 调用方须先关闭该压缩包的读取会话；改名失败时抛出异常。重复调用结果相同。
  static Future<String?> adoptDownloadedFile({
    required String downloadedPath,
    required String galleryDirPath,
    required String metadataFileName,
  }) async {
    final File source = File(downloadedPath);
    final String targetPath = packedPathIn(galleryDirPath);
    final File target = File(targetPath);

    if (!await source.exists()) {
      return await target.exists() ? targetPath : null;
    }
    if (!await File(p.join(galleryDirPath, metadataFileName)).exists() || hasUnpackedImages(galleryDirPath)) {
      return downloadedPath;
    }

    /// 刚下载并校验过的压缩包优先；文件夹里残留的旧压缩包（例如上次删除没删干净）作废。
    /// Windows 上改名遇到已存在的目标会失败，所以先删。
    if (await target.exists()) {
      await target.delete();
    }

    try {
      await source.rename(targetPath);
    } on FileSystemException {
      /// 并发调用时另一方可能已经挪完。
      if (!await source.exists() && await target.exists()) {
        return targetPath;
      }
      rethrow;
    }
    return targetPath;
  }

  /// 把旧布局（下载目录根部的压缩包，旁边一个 `<压缩包>.<metadataFileName>`）整理成新布局：
  /// 旁侧元数据挪成文件夹里的元数据，再把压缩包挪进文件夹。
  ///
  /// 只处理根部压缩包仍然存在的旁侧文件；压缩包已不在的旁侧文件属于残留，直接删除。
  /// 文件夹里已有元数据时以文件夹里的为准。任一步失败都保持可读，重复调用结果相同。
  /// 返回成功整理的个数。
  static Future<int> migrateLegacySidecars({
    required String downloadDirPath,
    required String metadataFileName,
  }) async {
    final Directory downloadDir = Directory(downloadDirPath);
    if (!await downloadDir.exists()) {
      return 0;
    }

    final String sidecarSuffix = '.zip.$metadataFileName';
    final List<File> sidecars = await downloadDir
        .list()
        .where((entity) => entity is File && entity.path.endsWith(sidecarSuffix))
        .cast<File>()
        .toList();

    int migrated = 0;
    for (final File sidecar in sidecars) {
      final String downloadedPath = sidecar.path.substring(0, sidecar.path.length - (metadataFileName.length + 1));
      final String? galleryDirPath = galleryDirForDownloadedFile(downloadedPath);
      if (galleryDirPath == null) {
        continue;
      }

      if (!await File(downloadedPath).exists()) {
        await sidecar.delete();
        continue;
      }

      await Directory(galleryDirPath).create(recursive: true);
      final File metadata = File(p.join(galleryDirPath, metadataFileName));
      if (await metadata.exists()) {
        await sidecar.delete();
      } else {
        await sidecar.rename(metadata.path);
      }

      await adoptDownloadedFile(downloadedPath: downloadedPath, galleryDirPath: galleryDirPath, metadataFileName: metadataFileName);
      migrated++;
    }
    return migrated;
  }
}
