import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/comic_archive/archive_gallery_layout.dart';
import 'package:path/path.dart' as p;

const String _metadataFileName = 'ametadata';

void main() {
  late Directory downloadDir;
  late String downloadedPath;
  late String galleryDirPath;

  setUp(() {
    downloadDir = Directory.systemTemp.createTempSync('archive_gallery_layout_');
    downloadedPath = p.join(downloadDir.path, 'ArchiveV2 - 123 - 标题 A.zip');
    galleryDirPath = p.join(downloadDir.path, 'Archive - 123 - 标题 A');
  });

  tearDown(() {
    downloadDir.deleteSync(recursive: true);
  });

  void writeDownloadedFile([String content = 'zip-bytes']) => File(downloadedPath).writeAsStringSync(content);

  void writeFolderMetadata([String content = '{"gid":123}']) {
    Directory(galleryDirPath).createSync(recursive: true);
    File(p.join(galleryDirPath, _metadataFileName)).writeAsStringSync(content);
  }

  String sidecarPath() => ArchiveGalleryLayout.legacySidecarPathFor(downloadedPath, _metadataFileName);

  /// 下载目录根部剩下的条目名，用来断言「一本归档只占一个文件夹」。
  List<String> rootEntries() => downloadDir.listSync().map((e) => p.basename(e.path)).toList()..sort();

  Future<String> adopt() => ArchiveGalleryLayout.adoptDownloadedFile(
        downloadedPath: downloadedPath,
        galleryDirPath: galleryDirPath,
        metadataFileName: _metadataFileName,
      );

  group('galleryDirForDownloadedFile', () {
    test('由下载文件名推出所属文件夹', () {
      expect(ArchiveGalleryLayout.galleryDirForDownloadedFile(downloadedPath), galleryDirPath);
    });

    test('不是下载命名的文件返回 null', () {
      expect(ArchiveGalleryLayout.galleryDirForDownloadedFile(p.join(downloadDir.path, '别的漫画.zip')), isNull);
      expect(ArchiveGalleryLayout.galleryDirForDownloadedFile(p.join(downloadDir.path, 'ArchiveV2 - 123 - x.7z')), isNull);
    });
  });

  group('adoptDownloadedFile', () {
    test('元数据已写好时把压缩包挪进文件夹，下载目录只剩这个文件夹', () async {
      writeDownloadedFile();
      writeFolderMetadata();

      final String result = await adopt();

      final String packedPath = ArchiveGalleryLayout.packedPathIn(galleryDirPath);
      expect(result, packedPath);
      expect(File(packedPath).readAsStringSync(), 'zip-bytes');
      expect(rootEntries(), ['Archive - 123 - 标题 A']);
      expect(ArchiveGalleryLayout.hasReadablePages(galleryDirPath), isTrue);
    });

    test('文件夹里还没有元数据时不挪，避免留下只有压缩包的文件夹', () async {
      writeDownloadedFile();

      expect(await adopt(), downloadedPath);
      expect(File(downloadedPath).existsSync(), isTrue);
      expect(Directory(galleryDirPath).existsSync(), isFalse);
    });

    test('解压模式保留压缩包的布局不动', () async {
      writeDownloadedFile();
      writeFolderMetadata();
      File(p.join(galleryDirPath, '1.jpg')).writeAsStringSync('img');

      expect(await adopt(), downloadedPath);
      expect(File(downloadedPath).existsSync(), isTrue);
      expect(File(ArchiveGalleryLayout.packedPathIn(galleryDirPath)).existsSync(), isFalse);
    });

    test('文件夹里残留的旧压缩包被刚下载的覆盖', () async {
      writeDownloadedFile('new');
      writeFolderMetadata();
      File(ArchiveGalleryLayout.packedPathIn(galleryDirPath)).writeAsStringSync('stale');

      await adopt();

      expect(File(ArchiveGalleryLayout.packedPathIn(galleryDirPath)).readAsStringSync(), 'new');
      expect(File(downloadedPath).existsSync(), isFalse);
    });

    test('重复调用结果相同', () async {
      writeDownloadedFile();
      writeFolderMetadata();

      final String first = await adopt();
      expect(await adopt(), first);
      expect(File(first).readAsStringSync(), 'zip-bytes');
    });

    test('文件夹里有残留旧压缩包时并发调用，留下的是刚下载的', () async {
      writeDownloadedFile();
      writeFolderMetadata();
      File(ArchiveGalleryLayout.packedPathIn(galleryDirPath)).writeAsStringSync('stale');

      final List<String> results = await Future.wait([adopt(), adopt()]);

      final String packedPath = ArchiveGalleryLayout.packedPathIn(galleryDirPath);
      expect(results, [packedPath, packedPath]);
      expect(File(packedPath).readAsStringSync(), 'zip-bytes');
      expect(File(downloadedPath).existsSync(), isFalse);
    });

    test('改名失败时抛出异常，压缩包留在原处', () async {
      writeDownloadedFile();
      writeFolderMetadata();
      /// 目标位置被一个同名文件夹占着，改名必然失败。
      Directory(ArchiveGalleryLayout.packedPathIn(galleryDirPath)).createSync();

      await expectLater(adopt(), throwsA(isA<FileSystemException>()));
      expect(File(downloadedPath).readAsStringSync(), 'zip-bytes');
    });

    test('并发调用都拿到文件夹里的路径', () async {
      writeDownloadedFile();
      writeFolderMetadata();

      final List<String> results = await Future.wait([adopt(), adopt()]);

      final String packedPath = ArchiveGalleryLayout.packedPathIn(galleryDirPath);
      expect(results, [packedPath, packedPath]);
      expect(File(packedPath).readAsStringSync(), 'zip-bytes');
    });
  });

  group('migrateLegacySidecar', () {
    Future<String?> migrate([String? path]) => ArchiveGalleryLayout.migrateLegacySidecar(
          sidecarPath: path ?? sidecarPath(),
          metadataFileName: _metadataFileName,
        );

    test('旁侧文件与压缩包路径互相换算', () {
      expect(ArchiveGalleryLayout.downloadedPathForLegacySidecar(sidecarPath(), _metadataFileName), downloadedPath);
      expect(ArchiveGalleryLayout.downloadedPathForLegacySidecar(downloadedPath, _metadataFileName), isNull);
      expect(ArchiveGalleryLayout.downloadedPathForLegacySidecar(p.join(downloadDir.path, '别的漫画.zip.$_metadataFileName'), _metadataFileName), isNull);
    });

    test('旁侧元数据挪成文件夹里的元数据，再挪压缩包，下载目录只剩一个文件夹', () async {
      writeDownloadedFile();
      File(sidecarPath()).writeAsStringSync('{"gid":123,"groupName":"收藏"}');

      expect(await migrate(), galleryDirPath);
      expect(File(p.join(galleryDirPath, _metadataFileName)).readAsStringSync(), '{"gid":123,"groupName":"收藏"}');

      await adopt();
      expect(rootEntries(), ['Archive - 123 - 标题 A']);
      expect(File(ArchiveGalleryLayout.packedPathIn(galleryDirPath)).readAsStringSync(), 'zip-bytes');
    });

    test('不是旧布局旁侧文件的路径不处理', () async {
      writeDownloadedFile();

      expect(await migrate(downloadedPath), isNull);
      expect(rootEntries(), ['ArchiveV2 - 123 - 标题 A.zip']);
    });

    test('文件夹里已有元数据时以文件夹里的为准', () async {
      writeDownloadedFile();
      writeFolderMetadata('{"from":"folder"}');
      File(sidecarPath()).writeAsStringSync('{"from":"sidecar"}');

      expect(await migrate(), galleryDirPath);

      expect(File(sidecarPath()).existsSync(), isFalse);
      expect(File(p.join(galleryDirPath, _metadataFileName)).readAsStringSync(), '{"from":"folder"}');
    });

    test('压缩包暂时不在时旁侧文件原样保留', () async {
      File(sidecarPath()).writeAsStringSync('{}');

      expect(await migrate(), isNull);
      expect(File(sidecarPath()).readAsStringSync(), '{}');
    });

    test('上次中断留下的半完成状态能补完', () async {
      writeDownloadedFile();
      Directory(galleryDirPath).createSync();
      File(sidecarPath()).writeAsStringSync('{}');

      expect(await migrate(), galleryDirPath);
      await adopt();

      expect(rootEntries(), ['Archive - 123 - 标题 A']);
      expect(ArchiveGalleryLayout.hasReadablePages(galleryDirPath), isTrue);
    });
  });
}
