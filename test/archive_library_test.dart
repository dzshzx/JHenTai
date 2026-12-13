import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_draggable_gridview/flutter_draggable_gridview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:j_downloader/j_downloader.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/pages/download/grid/archive/archive_grid_download_page.dart';
import 'package:jhentai/src/pages/download/grid/mixin/grid_download_page_mixin.dart';
import 'package:jhentai/src/pages/download/list/archive/archive_list_download_page.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/download_restore.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/open.dart';

ArchiveDownloadedData archive(int gid, {String group = 'default', int order = 0, ArchiveStatus status = ArchiveStatus.completed}) {
  return ArchiveDownloadedData(
    gid: gid,
    token: '',
    title: 'book $gid',
    sanitizedTitle: 'book $gid',
    category: 'Manga',
    pageCount: 100,
    galleryUrl: '',
    coverUrl: '',
    size: 50000,
    publishTime: '2026-01-01 08:36',
    archiveStatusCode: status.code,
    archivePageUrl: '',
    downloadUrl: 'https://example.invalid/$gid.zip',
    isOriginal: false,
    insertTime: DateTime(2026, 1, 1, 0, gid).toString(),
    sortOrder: order,
    groupName: group,
    tags: '',
    parseSource: 0,
  );
}

class _ArchiveReader extends ArchiveDownloadService {
  final readPaths = <String>[];

  @override
  Future<List<GalleryImage>> getUnpackedImages(int gid, {bool computeHash = false}) async {
    readPaths.add(computeArchiveUnpackingPath(archiveByGid(gid)!));
    return super.getUnpackedImages(gid, computeHash: computeHash);
  }
}

class _TestConfig extends LocalConfigService {
  @override
  Future<String?> read({required ConfigEnum configKey, String subConfigKey = ''}) async => null;
}

class _TestLog extends LogService {
  @override
  void debug(Object msg, [bool withStack = false]) {}

  @override
  void info(Object msg, [bool withStack = false]) {}

  @override
  void download(Object msg) {}

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {}
}

void main() {
  log = _TestLog();
  networkSetting.proxyType.value = JProxyType.direct;
  TestWidgetsFlutterBinding.ensureInitialized();
  if (Platform.isLinux) {
    open.overrideFor(OperatingSystem.linux, () => DynamicLibrary.open('libsqlite3.so.0'));
  }
  late Directory root;
  late ArchiveDownloadService service;

  setUp(() {
    root = Directory.systemTemp.createTempSync('archive_library_');
    pathService.tempDir = root;
    pathService.appDocDir = root;
    pathService.appSupportDir = root;
    downloadSetting.downloadPath = (Directory(p.join(root.path, 'download'))..createSync()).path.obs;
    downloadSetting.restoreTasksAutomatically.value = true;
    appDb = AppDb();
    service = archiveDownloadService = ArchiveDownloadService();
    galleryDownloadService = GalleryDownloadService();
  });

  tearDown(() async {
    await appDb.close();
    Get.reset();
    root.deleteSync(recursive: true);
  });

  void writeMetadata(ArchiveDownloadedData row) {
    final dir = Directory(service.computeArchiveUnpackingPath(row))..createSync();
    File(p.join(dir.path, ArchiveDownloadService.metadataFileName)).writeAsStringSync(jsonEncode(row.toJson()));
  }

  test('两千多条记录按分组、手动顺序、时间排序，仅暂停任务需要还原下载器', () async {
    final rows = [
      for (int gid = 1; gid <= 2026; gid++) archive(gid),
      archive(2027, status: ArchiveStatus.paused),
      archive(2028, group: 'books', order: 1),
      archive(2029, group: 'books', order: 2),
    ];
    await appDb.batch((batch) => batch.insertAll(appDb.archiveDownloaded, rows));
    await service.doInitBean();
    expect(service.archives.map((row) => row.gid), [2028, 2029, for (int gid = 2027; gid >= 1; gid--) gid]);
    final books = service.archivesWithGroup('books');
    expect(books.map((row) => row.gid), [2028, 2029]);
    expect(service.archivesWithGroup('books'), same(books));
    expect(service.archiveDownloadInfos[2027]!.downloadTask, isNotNull);
    expect(service.archiveDownloadInfos.values.where((info) => info.downloadTask != null).length, 1);
  });

  test('重新解锁前暂停原下载器并保留断点', () async {
    final row = archive(1, status: ArchiveStatus.paused).copyWith(parseSource: ArchiveParseSource.bot.code);
    await appDb.into(appDb.archiveDownloaded).insert(row);
    await service.doInitBean();
    final info = service.archiveDownloadInfos[1]!;
    final task = info.downloadTask!;
    expect(task.status, TaskStatus.none);
    await service.cancelArchive(1);
    expect(task.status, TaskStatus.paused);
    expect(info.downloadTask, isNull);
    expect(info.downloadUrl, isNull);
  });

  test('自动恢复补回缺失记录并修复改名的目录，保留数据库里的分组', () async {
    final row = archive(1, group: 'books');
    await appDb.into(appDb.archiveDownloaded).insert(row);
    writeMetadata(archive(1));
    final dir = Directory(service.computeArchiveUnpackingPath(row)).renameSync(p.join(downloadSetting.downloadPath.value, 'Archive - 1 - moved'));
    File(p.join(dir.path, '001.jpg')).writeAsBytesSync([1]);
    writeMetadata(archive(2));
    await service.doInitBean();
    expect(service.archives, hasLength(1));
    await service.doAfterBeanReady();
    expect(service.archives, hasLength(2));
    expect(service.archives.first.sanitizedTitle, 'moved');
    expect(service.archivesWithGroup('books').single.sanitizedTitle, 'moved');
    expect(service.archiveDownloadInfos[1]!.group, 'books');
    expect(await service.restoreTasks(), 0);
    expect(await appDb.select(appDb.archiveDownloaded).get(), hasLength(2));
  });

  test('自动恢复共享目录快照，跳过完全匹配的目录，保留旧版旁侧文件和新记录', () async {
    final row = archive(1);
    await appDb.into(appDb.archiveDownloaded).insert(row);
    await service.doInitBean();
    writeMetadata(row);
    final sidecar = File(p.join(downloadSetting.downloadPath.value, 'ArchiveV2 - 2 - book 2.zip.ametadata'))..createSync();
    final scan = listDownloadRestoreCandidates(automatic: true);
    expect(listDownloadRestoreCandidates(automatic: true), same(scan));
    expect((await scan).map((entry) => entry.path), [sidecar.path]);
    expect(await listDownloadRestoreCandidates(automatic: false), hasLength(2));
    writeMetadata(archive(3));
    expect(await Future.wait([service.restoreTasks(automatic: true), service.restoreTasks(automatic: true)]), [1, 1]);
    expect(service.archives.map((row) => row.gid), [3, 1]);
    expect(service.archiveByGid(3), same(service.archives.first));
  });

  test('自动恢复关闭时不读新目录，手动恢复后重新排序，删除后索引同步更新', () async {
    downloadSetting.restoreTasksAutomatically.value = false;
    await service.doInitBean();
    writeMetadata(archive(1));
    writeMetadata(archive(2));
    await service.doAfterBeanReady();
    expect(service.archives, isEmpty);
    expect(await service.restoreTasks(), 2);
    expect(service.archives.map((row) => row.gid), [2, 1]);
    expect(service.archivesWithGroup('default'), hasLength(2));
    expect(await service.updateArchiveGroup(1, 'books'), isTrue);
    expect(service.archivesWithGroup('default').single.gid, 2);
    expect(service.archivesWithGroup('books').single.gid, 1);
    expect(service.archives.map((row) => row.gid), [1, 2]);
    await service.deleteArchive(2);
    expect(service.archiveByGid(2), isNull);
    expect(service.archivesWithGroup('default'), isEmpty);
    expect(service.archives.single.gid, 1);
  });

  test('手动恢复排在自动恢复之后，两个手动请求共用一次完整扫描', () async {
    await service.doInitBean();
    writeMetadata(archive(1));
    expect(
        await Future.wait([
          service.restoreTasks(automatic: true),
          service.restoreTasks(),
          service.restoreTasks(),
        ]),
        [1, 0, 0]);
    expect(service.archives.single.gid, 1);
  });

  test('切换目录后不复用旧扫描，旧扫描失败也能继续处理下一个目录', () async {
    final first = Completer<void>();
    final finish = Completer<void>();
    final scanned = <String>[];
    final queue = DownloadRestoreQueue((root, automatic) async {
      scanned.add(root);
      if (scanned.length == 1) {
        first.complete();
        await finish.future;
        throw const FileSystemException('读取目录失败');
      }
      return (count: 7, complete: true);
    });
    final original = downloadSetting.downloadPath.value;
    final failed = expectLater(queue.run(automatic: false), throwsA(isA<FileSystemException>()));
    await first.future;
    downloadSetting.downloadPath.value = p.join(root.path, 'other');
    final next = queue.run(automatic: false);
    final duplicate = queue.run(automatic: false);
    expect(scanned, [original]);
    finish.complete();
    await failed;
    expect(await Future.wait([next, duplicate]), [7, 7]);
    await queue.idle;
    expect(scanned, [original, downloadSetting.downloadPath.value]);
  });

  Future<SuperResolutionService> initSuperResolution({SuperResolutionStatus status = SuperResolutionStatus.paused}) async {
    await galleryDownloadService.doInitBean();
    await service.doInitBean();
    final sr = superResolutionService = SuperResolutionService();
    await appDb.into(appDb.superResolutionInfo).insert(SuperResolutionInfoData(
          gid: 1,
          type: SuperResolutionType.archive.index,
          status: status.index,
          imageStatuses: '0',
        ));
    await sr.doInitBean();
    return sr;
  }

  test('首屏读取超分辨率进度，等两个下载服务恢复完成后再核对来源', () async {
    writeMetadata(archive(1));
    final sr = await initSuperResolution();
    expect(sr.get(1, SuperResolutionType.archive), isNotNull);
    expect(service.archives, isEmpty);
    await Future.wait([sr.doAfterBeanReady(), service.doAfterBeanReady(), galleryDownloadService.doAfterBeanReady()]);
    expect(service.archives.single.gid, 1);
    expect(sr.get(1, SuperResolutionType.archive)?.status, SuperResolutionStatus.paused);
    expect(await appDb.select(appDb.superResolutionInfo).get(), hasLength(1));
  });

  test('运行中的超分辨率任务从修复后的目录读取原图', () async {
    final reader = _ArchiveReader();
    service = archiveDownloadService = reader;
    await appDb.into(appDb.archiveDownloaded).insert(archive(1));
    writeMetadata(archive(1));
    final renamed = Directory(service.computeArchiveUnpackingPath(archive(1))).renameSync(p.join(downloadSetting.downloadPath.value, 'Archive - 1 - moved'));
    File(p.join(renamed.path, '1.jpg')).writeAsBytesSync([1]);
    final sr = await initSuperResolution(status: SuperResolutionStatus.running);
    expect(reader.readPaths, isEmpty);
    await Future.wait([sr.doAfterBeanReady(), service.doAfterBeanReady(), galleryDownloadService.doAfterBeanReady()]);
    expect(reader.readPaths, [renamed.path]);
  });

  test('归档元数据损坏时仍恢复其他记录，保留暂时找不到来源的超分辨率进度', () async {
    final dir = Directory(service.computeArchiveUnpackingPath(archive(1)))..createSync();
    File(p.join(dir.path, ArchiveDownloadService.metadataFileName)).writeAsStringSync('{');
    writeMetadata(archive(2));
    final sr = await initSuperResolution();
    await Future.wait([sr.doAfterBeanReady(), service.doAfterBeanReady(), galleryDownloadService.doAfterBeanReady()]);
    expect(service.archives.single.gid, 2);
    expect(sr.get(1, SuperResolutionType.archive), isNotNull);
    expect(await appDb.select(appDb.superResolutionInfo).get(), hasLength(1));
  });

  test('完整扫描后才清理确实没有来源的超分辨率进度', () async {
    final sr = await initSuperResolution();
    await Future.wait([sr.doAfterBeanReady(), service.doAfterBeanReady(), galleryDownloadService.doAfterBeanReady()]);
    expect(sr.get(1, SuperResolutionType.archive), isNull);
    expect(await appDb.select(appDb.superResolutionInfo).get(), isEmpty);
  });

  test('普通下载与归档同时自动恢复时，各自只导入对应记录', () async {
    final dir = Directory(p.join(downloadSetting.downloadPath.value, '123 - gallery'))..createSync();
    final row = GalleryDownloadedData(
      gid: 123,
      token: '',
      title: 'gallery',
      category: 'Manga',
      pageCount: 1,
      galleryUrl: '',
      publishTime: '2026-01-01 08:36',
      downloadStatusIndex: DownloadStatus.downloaded.index,
      insertTime: '2026-01-01 08:36:00',
      downloadOriginalImage: false,
      priority: 4,
      sortOrder: 0,
      groupName: 'books',
      tags: '',
    );
    final image = GalleryImage(url: 'https://example.invalid/0.jpg', downloadStatus: DownloadStatus.downloaded);
    File(p.join(dir.path, GalleryDownloadService.metadataFileName)).writeAsStringSync(jsonEncode({
      'gallery': row.toJson(),
      'images': jsonEncode([image.toJson()]),
    }));
    writeMetadata(archive(456));
    await galleryDownloadService.doInitBean();
    await service.doInitBean();
    await Future.wait([galleryDownloadService.doAfterBeanReady(), service.doAfterBeanReady()]);
    expect(service.archives.single.gid, 456);
    final gallery = galleryDownloadService.galleries.single;
    expect(gallery.gid, 123);
    expect(gallery.coverImage?.path, p.join('download', '123 - gallery', '0.jpg'));
    expect(gallery.images, isNull);
    expect(await listDownloadRestoreCandidates(automatic: true), isEmpty);
  });

  testWidgets('归档列表按当前状态显示按钮和解析来源，暂停任务变更时只更新对应卡片', (tester) async {
    await tester.runAsync(() async {
      final rows = [for (int i = 1; i < 40; i++) archive(i), archive(40, status: ArchiveStatus.paused)];
      await appDb.batch((batch) => batch.insertAll(appDb.archiveDownloaded, rows));
      await service.doInitBean();
    });
    Get.put(superResolutionService, permanent: true);
    localConfigService = _TestConfig();
    addTearDown(() => localConfigService = LocalConfigService());
    advancedSetting.inNoImageMode.value = true;
    final page = ArchiveListDownloadPage();
    await tester.pumpWidget(GetMaterialApp(home: page));
    await tester.pumpAndSettle();
    expect(find.text('default(40)'), findsOneWidget);
    Finder onCard(IconData icon) => find.descendant(of: find.byKey(const Key('40')), matching: find.byIcon(icon));
    expect(onCard(Icons.play_arrow), findsOneWidget);
    expect(find.byIcon(Icons.done), findsWidgets);
    expect(onCard(Icons.smart_toy_outlined), findsNothing);
    final info = service.archiveDownloadInfos[40]!;
    info.parseSource = ArchiveParseSource.bot.code;
    info.archiveStatus = ArchiveStatus.downloading;
    service.update(['${ArchiveDownloadService.archiveStatusId}::40']);
    await tester.pump();
    expect(onCard(Icons.pause), findsOneWidget);
    expect(onCard(Icons.smart_toy_outlined), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    info.speedComputer.speed = '12.0 KB/s';
    info.speedComputer.downloadedBytes = info.size ~/ 2;
    info.speedComputer.updateCallback!();
    await tester.pump();
    expect(find.text('12.0 KB/s'), findsOneWidget);
    expect(tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value, 0.5);
    info.archiveStatus = ArchiveStatus.completed;
    service.update(['${ArchiveDownloadService.archiveStatusId}::40']);
    await tester.pump();
    expect(onCard(Icons.done), findsOneWidget);
    expect(onCard(Icons.pause), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('网格浏览按需创建卡片，拖拽排序保留返回项和全部漫画', (tester) async {
    final rows = List.generate(2027, archive);
    await tester.runAsync(() async {
      await appDb.batch((batch) => batch.insertAll(appDb.archiveDownloaded, rows));
      await service.doInitBean();
    });
    Get.put(superResolutionService, permanent: true);
    advancedSetting.inNoImageMode.value = true;
    final page = ArchiveGridDownloadPage();
    await tester.pumpWidget(GetMaterialApp(home: page));
    await tester.tap(find.byType(GridGroup));
    await tester.pumpAndSettle();
    expect(find.byType(DraggableGridViewBuilder), findsNothing);
    expect(find.byType(ReturnWidget), findsOneWidget);
    expect(find.byType(GridGallery).evaluate().length, inInclusiveRange(1, 50));
    page.state.inEditMode = true;
    page.logic.update([page.logic.bodyId]);
    await tester.pumpAndSettle();
    final grid = tester.widget<DraggableGridViewBuilder>(find.byType(DraggableGridViewBuilder));
    expect(grid.children.length, 2028);
    expect(grid.children.first.isDraggable, isFalse);
    expect(grid.children.last.isDraggable, isTrue);
    await tester.tap(find.byType(ReturnWidget));
    await tester.pumpAndSettle();
    expect(find.byType(GridGroup), findsOneWidget);
    expect(page.state.inEditMode, isFalse);
  });

  test('打开大本时按自然顺序返回相对路径，忽略非图片，重新打开看得到文件变化', () async {
    final row = archive(1);
    await appDb.into(appDb.archiveDownloaded).insert(row);
    await service.doInitBean();
    final dir = Directory(service.computeArchiveUnpackingPath(row))..createSync();
    for (int i = 1994; i > 0; i--) {
      File(p.join(dir.path, 'page-$i.JPG')).createSync();
    }
    File(p.join(dir.path, 'ComicInfo.xml')).createSync();
    final images = await service.getUnpackedImages(1);
    expect(images.map((image) => image.path), [
      for (int i = 1; i <= 1994; i++) p.join('download', 'Archive - 1 - book 1', 'page-$i.JPG'),
    ]);
    File(p.join(dir.path, 'page-1.JPG')).deleteSync();
    expect((await service.getUnpackedImages(1)).length, 1993);
  });
}
