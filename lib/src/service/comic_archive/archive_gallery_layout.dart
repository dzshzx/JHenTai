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

  /// 把下载目录根部已下载完成的压缩包挪进文件夹，返回之后应读取的压缩包路径。
  ///
  /// 两种情况不挪，压缩包留在原处照常读取：
  /// - 文件夹里还没有元数据：先挪的话，中途中断会留下一个只有压缩包的文件夹，
  ///   本地画廊会把它当成普通漫画重复显示，恢复下载记录时也找不到它；
  /// - 文件夹里已有解压出的图片：那是解压模式下用户选择保留压缩包的布局。
  ///
  /// 根部已没有压缩包时（已经挪过）返回文件夹里的路径。
  /// 调用方须先关闭该压缩包的读取会话；改名失败时抛出异常。重复调用结果相同。
  static Future<String> adoptDownloadedFile({
    required String downloadedPath,
    required String galleryDirPath,
    required String metadataFileName,
  }) async {
    final File source = File(downloadedPath);
    final String targetPath = packedPathIn(galleryDirPath);
    final File target = File(targetPath);

    if (!await source.exists()) {
      return targetPath;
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

  // ---- 旧布局兼容 ----
  // v8.0.18+2627 在免解压直读时把元数据写成压缩包旁的旁侧文件 `<压缩包>.<元数据文件名>`。
  // 删除条件：fork 跟随上游下一个正式版发布之后，删掉本节以及 ArchiveDownloadService
  // 里调用 legacySidecarPathFor / migrateLegacySidecar 的地方。

  static const String _downloadingPrefix = 'ArchiveV2 - ';
  static const String _galleryDirPrefix = 'Archive - ';

  static String legacySidecarPathFor(String downloadedPath, String metadataFileName) => '$downloadedPath.$metadataFileName';

  /// 由下载目录根部的压缩包文件名推出它所属的文件夹路径；文件名不符合下载命名时返回 null。
  static String? galleryDirForDownloadedFile(String downloadedPath) {
    final String name = p.basename(downloadedPath);
    if (!name.startsWith(_downloadingPrefix) || p.extension(name).toLowerCase() != '.zip') {
      return null;
    }
    final String rest = p.basenameWithoutExtension(name).substring(_downloadingPrefix.length);
    return p.join(p.dirname(downloadedPath), '$_galleryDirPrefix$rest');
  }

  /// 把一个旧布局旁侧文件整理成新布局：旁侧元数据挪成文件夹里的元数据，再把压缩包挪进文件夹。
  /// 返回整理后的文件夹路径；[sidecarPath] 不是旧布局旁侧文件时返回 null。
  ///
  /// 根部压缩包已不在的旁侧文件属于残留，删除后返回 null。文件夹里已有元数据时以文件夹里的为准。
  /// 压缩包挪不动时仍返回文件夹路径：元数据已在文件夹里，压缩包留在根部照常读取，读取时再挪。
  /// 处理元数据失败时抛出异常。重复调用结果相同。
  static Future<String?> migrateLegacySidecar({
    required String sidecarPath,
    required String metadataFileName,
  }) async {
    final String suffix = '.$metadataFileName';
    if (!sidecarPath.endsWith('.zip$suffix')) {
      return null;
    }
    final String downloadedPath = sidecarPath.substring(0, sidecarPath.length - suffix.length);
    final String? galleryDirPath = galleryDirForDownloadedFile(downloadedPath);
    if (galleryDirPath == null) {
      return null;
    }

    final File sidecar = File(sidecarPath);
    if (!await File(downloadedPath).exists()) {
      await sidecar.delete();
      return null;
    }

    await Directory(galleryDirPath).create(recursive: true);
    final File metadata = File(p.join(galleryDirPath, metadataFileName));
    if (await metadata.exists()) {
      await sidecar.delete();
    } else {
      await sidecar.rename(metadata.path);
    }

    try {
      await adoptDownloadedFile(downloadedPath: downloadedPath, galleryDirPath: galleryDirPath, metadataFileName: metadataFileName);
    } on FileSystemException {
      /// 见上方说明：压缩包留在根部。
    }
    return galleryDirPath;
  }
}
