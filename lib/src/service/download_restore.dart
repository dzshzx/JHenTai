import 'dart:io';

import '../setting/download_setting.dart';
import 'archive_download_service.dart';
import 'gallery_download/download_path_resolver.dart';
import 'gallery_download/gallery_download_service.dart';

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
    for (final info in archiveDownloadService.archiveDownloadInfos.values) archiveDownloadService.computeArchiveUnpackingPath(info.archive),
    for (final info in galleryDownloadService.galleryDownloadInfos.values)
      DownloadPathResolver.computeGalleryDownloadAbsolutePath(info.toGalleryDownloadedData()),
  };
  final entries = await _listEntries(Directory(root));
  return entries.where((entry) => entry is! Directory || !knownPaths.contains(entry.path)).toList();
}
