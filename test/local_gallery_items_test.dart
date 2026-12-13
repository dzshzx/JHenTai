import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/pages/download/grid/local/local_gallery_grid_page_logic.dart';
import 'package:jhentai/src/pages/download/list/local/local_gallery_list_page.dart';
import 'package:jhentai/src/pages/download/list/local/local_gallery_list_page_logic.dart';
import 'package:jhentai/src/pages/download/mixin/local/local_gallery_download_page_logic_mixin.dart';
import 'package:jhentai/src/service/local_gallery_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';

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
}
