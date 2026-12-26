import 'dart:io';

import 'package:archive/archive.dart';
import 'package:comic_archive_ffi/comic_archive_ffi.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/pages/download/grid/local/local_gallery_grid_page_logic.dart';
import 'package:jhentai/src/pages/download/list/local/local_gallery_list_page.dart';
import 'package:jhentai/src/pages/download/list/local/local_gallery_list_page_logic.dart';
import 'package:jhentai/src/pages/download/mixin/local/local_gallery_download_page_logic_mixin.dart';
import 'package:jhentai/src/service/local_gallery_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';
import 'package:path/path.dart' as p;

class _LocalGalleryService extends LocalGalleryService {
  final removed = <(String, String)>[];

  @override
  void deleteGallery(LocalGallery gallery, String parentPath) {
    removed.add((gallery.path, parentPath));
  }
}

void main() {
  testWidgets('本地漫画删除后切换标签或销毁列表，按原父目录只删除一次', (tester) async {
    final service = _LocalGalleryService();
    localGalleryService = service;
    addTearDown(Get.reset);
    advancedSetting.inNoImageMode.value = true;
    final page = LocalGalleryListPage();
    final book = LocalGallery(title: 'book', path: 'old/book', cover: GalleryImage(url: ''));
    final muted = ValueNotifier(false);
    addTearDown(muted.dispose);
    page.logic.currentPath = 'old';
    await tester.pumpWidget(GetMaterialApp(
      home: ValueListenableBuilder<bool>(
        valueListenable: muted,
        builder: (_, value, child) => TickerMode(
          enabled: !value,
          child: GetBuilder<LocalGalleryListPageLogic>(
            id: page.logic.bodyId,
            builder: (_) => Builder(builder: (context) => page.galleryItemBuilder(context, book)),
          ),
        ),
      ),
    ));
    final deletion = page.logic.doRemoveItem(book);
    await page.logic.doRemoveItem(book);
    await tester.pump();
    expect(service.removed, isEmpty);
    page.logic.currentPath = 'new';
    muted.value = true;
    await tester.pumpAndSettle();
    expect(service.removed, [('old/book', 'old')]);
    await deletion;
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    expect(service.removed, hasLength(1));
  });

  testWidgets('本地漫画的列表与网格按需构建，根目录与子目录共用索引规则', (tester) async {
    localGalleryService = LocalGalleryService();
    localGalleryService.path2SubDir[LocalGalleryService.rootPath] = ['books'];
    localGalleryService.path2SubDir['books'] = ['books/sub'];
    localGalleryService.path2GalleryDir['books'] = [
      LocalGallery(title: 'item', path: 'books/item', cover: GalleryImage(url: '')),
    ];

    await tester.pumpWidget(const SizedBox());
    final context = tester.element(find.byType(SizedBox));
    for (final logic in <LocalGalleryDownloadPageLogicMixin>[LocalGalleryListPageLogic(), LocalGalleryGridPageLogic()]) {
      final built = <String>[];
      Widget record(String name) {
        built.add(name);
        return const SizedBox();
      }

      ({int count, IndexedWidgetBuilder builder}) items() => logic.localItems(
            parent: (_) => record('..'),
            directory: (_, path) => record(path),
            gallery: (_, gallery) => record(gallery.title),
          );

      final root = items();
      expect(root.count, 1);
      expect(built, isEmpty);
      root.builder(context, 0);
      expect(built, ['books']);

      logic.currentPath = 'books';
      final children = items();
      expect(children.count, 3);
      children.builder(context, 2);
      expect(built, ['books', 'item']);
      children.builder(context, 0);
      children.builder(context, 1);
      expect(built, ['books', 'item', '..', 'books/sub']);

      logic.currentPath = 'books/sub';
      expect(items().count, 1);
    }
  });

  test('本地漫画扫描兼容有效压缩包、跳过损坏压缩包与 ArchiveV2 前缀包', () async {
    final Directory tempRoot = Directory.systemTemp.createTempSync('jhentai_local_archive_scan_');
    final Directory scanRoot = Directory(p.join(tempRoot.path, 'scan'))..createSync();
    final Directory folderGallery = Directory(p.join(scanRoot.path, 'folder_book'))..createSync();
    Directory(p.join(tempRoot.path, 'logs')).createSync();

    pathService.appSupportDir = tempRoot;
    pathService.appDocDir = tempRoot;
    log.logDirPath = null;

    addTearDown(() async {
      downloadSetting.extraGalleryScanPath = <String>[].obs;
      await ComicArchiveWorker.instance.disposeAll();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await log.clear();
      log.logDirPath = null;
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    final List<int> validZipBytes = ZipEncoder().encode(
      Archive()..addFile(ArchiveFile('01.jpg', 3, <int>[0xFF, 0xD8, 0xFF])),
    )!;
    File(p.join(scanRoot.path, 'valid_book.zip')).writeAsBytesSync(validZipBytes);
    File(p.join(scanRoot.path, 'corrupt_book.zip')).writeAsBytesSync(<int>[0x50, 0x4B, 0x00, 0x00, 0xFF]);
    File(p.join(scanRoot.path, 'ArchiveV2 - skip_me.zip')).writeAsBytesSync(validZipBytes);
    File(p.join(folderGallery.path, '01.jpg')).writeAsBytesSync(<int>[0xFF, 0xD8, 0xFF]);

    downloadSetting.extraGalleryScanPath = <String>[scanRoot.path].obs;

    final LocalGalleryService service = LocalGalleryService();
    await service.refreshLocalGalleries().timeout(const Duration(seconds: 5));

    expect(service.loadingState, LoadingState.success);
    expect(service.allGalleries.map((g) => g.title), <String>['folder_book', 'valid_book']);
    expect(service.allGalleries.singleWhere((g) => g.title == 'valid_book').isArchive, isTrue);
    expect(service.path2SubDir[LocalGalleryService.rootPath], <String>[scanRoot.path]);
    expect(
      service.path2GalleryDir[scanRoot.path]?.map((g) => g.title),
      <String>['folder_book', 'valid_book'],
    );
  });
}
