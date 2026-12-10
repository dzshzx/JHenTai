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

  String sidecarPath() => '$downloadedPath.$_metadataFileName';

  /// 下载目录根部剩下的条目名，用来断言「一本归档只占一个文件夹」。
  List<String> rootEntries() => downloadDir.listSync().map((e) => p.basename(e.path)).toList()..sort();

  Future<String?> adopt() => ArchiveGalleryLayout.adoptDownloadedFile(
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

      final String? result = await adopt();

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

    test('重复调用结果相同，两处都没有压缩包时返回 null', () async {
      writeDownloadedFile();
      writeFolderMetadata();

      final String? first = await adopt();
      final String? second = await adopt();
      expect(second, first);

      File(first!).deleteSync();
      expect(await adopt(), isNull);
    });

    test('并发调用都拿到文件夹里的路径', () async {
      writeDownloadedFile();
      writeFolderMetadata();

      final List<String?> results = await Future.wait([adopt(), adopt()]);

      final String packedPath = ArchiveGalleryLayout.packedPathIn(galleryDirPath);
      expect(results, [packedPath, packedPath]);
      expect(File(packedPath).readAsStringSync(), 'zip-bytes');
    });
  });

  group('migrateLegacySidecars', () {
    Future<int> migrate() => ArchiveGalleryLayout.migrateLegacySidecars(
          downloadDirPath: downloadDir.path,
          metadataFileName: _metadataFileName,
        );

    test('根部压缩包加旁侧元数据整理成一个文件夹，元数据内容不变', () async {
      writeDownloadedFile();
      File(sidecarPath()).writeAsStringSync('{"gid":123,"groupName":"收藏"}');

      expect(await migrate(), 1);

      expect(rootEntries(), ['Archive - 123 - 标题 A']);
      expect(File(p.join(galleryDirPath, _metadataFileName)).readAsStringSync(), '{"gid":123,"groupName":"收藏"}');
      expect(File(ArchiveGalleryLayout.packedPathIn(galleryDirPath)).readAsStringSync(), 'zip-bytes');
    });

    test('重复整理不再改动', () async {
      writeDownloadedFile();
      File(sidecarPath()).writeAsStringSync('{}');

      await migrate();
      expect(await migrate(), 0);
      expect(rootEntries(), ['Archive - 123 - 标题 A']);
    });

    test('文件夹里已有元数据时以文件夹里的为准', () async {
      writeDownloadedFile();
      writeFolderMetadata('{"from":"folder"}');
      File(sidecarPath()).writeAsStringSync('{"from":"sidecar"}');

      await migrate();

      expect(File(sidecarPath()).existsSync(), isFalse);
      expect(File(p.join(galleryDirPath, _metadataFileName)).readAsStringSync(), '{"from":"folder"}');
      expect(File(ArchiveGalleryLayout.packedPathIn(galleryDirPath)).existsSync(), isTrue);
    });

    test('压缩包已不在的旁侧文件作为残留删除', () async {
      File(sidecarPath()).writeAsStringSync('{}');

      expect(await migrate(), 0);
      expect(rootEntries(), isEmpty);
    });

    test('上次中断留下的半完成状态能补完', () async {
      writeDownloadedFile();
      Directory(galleryDirPath).createSync();
      File(sidecarPath()).writeAsStringSync('{}');

      await migrate();

      expect(rootEntries(), ['Archive - 123 - 标题 A']);
      expect(ArchiveGalleryLayout.hasReadablePages(galleryDirPath), isTrue);
    });

    test('下载目录不存在时什么也不做', () async {
      downloadDir.deleteSync(recursive: true);
      expect(await migrate(), 0);
      downloadDir.createSync();
    });
  });
}
