import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/string_extension.dart';
import 'package:path/path.dart';

import '../../../../config/ui_config.dart';
import '../../../../routes/routes.dart';
import '../../../../service/comic_archive/comic_archive_helper.dart';
import '../../../../service/local_gallery_service.dart';
import '../../../../setting/read_setting.dart';
import '../../../../utils/process_util.dart';
import '../../../../utils/read_page_info_util.dart';
import '../../../../utils/route_util.dart' as route;
import '../../../../utils/toast_util.dart';
import '../../../../widget/eh_alert_dialog.dart';
import '../../../../widget/eh_context_menu.dart';
import '../../../../widget/loading_state_indicator.dart' show LoadingState;

mixin LocalGalleryDownloadPageLogicMixin on GetxController {
  final String bodyId = 'bodyId';

  String get currentPath;

  set currentPath(String value);

  bool get isAtRootPath => currentPath == LocalGalleryService.rootPath;

  /// 列表和网格共用索引顺序。根目录仅列出文件夹，进入后依次为返回项、子目录和漫画。
  ({int count, IndexedWidgetBuilder builder}) localItems({
    required WidgetBuilder parent,
    required Widget Function(BuildContext, String) directory,
    required Widget Function(BuildContext, LocalGallery) gallery,
  }) {
    final root = isAtRootPath;
    final dirs = root ? localGalleryService.rootDirectories : localGalleryService.path2SubDir[currentPath] ?? const <String>[];
    final galleries = root ? const <LocalGallery>[] : localGalleryService.path2GalleryDir[currentPath] ?? const <LocalGallery>[];
    final offset = root ? 0 : 1;
    return (
      count: offset + dirs.length + galleries.length,
      builder: (context, index) {
        if (index < offset) {
          return parent(context);
        }
        final child = index - offset;
        return child < dirs.length ? directory(context, dirs[child]) : gallery(context, galleries[child - dirs.length]);
      },
    );
  }

  Future<void> handleRemoveItem(LocalGallery gallery) async {
    bool? result = await Get.dialog(EHDialog(title: 'deleteLocalGalleryHint'.tr + '?'));
    if (result == true) {
      doRemoveItem(gallery);
    }
  }

  Future<void> doRemoveItem(LocalGallery gallery) async {
    update([bodyId]);
  }

  void pushRoute(String dirName) {
    currentPath = join(currentPath, dirName);
    update([bodyId]);
  }

  void backRoute() {
    if (isAtRootPath) {
      return;
    }

    if (localGalleryService.rootDirectories.contains(currentPath)) {
      currentPath = LocalGalleryService.rootPath;
    } else {
      currentPath = Directory(currentPath).parent.path;
    }

    update([bodyId]);
  }

  Future<void> goToReadPage(LocalGallery gallery) async {
    if (readSetting.useThirdPartyViewer.isTrue && readSetting.thirdPartyViewerPath.value != null) {
      openThirdPartyViewer(gallery.path);
    } else {
      final info = await buildLocalGalleryReadPageInfo(gallery);
      if (info != null) {
        route.toRoute(Routes.read, arguments: info);
      }
    }
  }

  Future<void> handleOpenExternalArchive() async {
    final FilePickerResult? result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['zip', 'cbz', 'rar', 'cbr', '7z', 'cb7', 'tar', 'cbt'],
    );
    final String? path = result?.files.single.path;
    if (path == null || path.isEmpty) {
      return;
    }
    await ComicArchiveHelper.openExternalArchiveFile(path);
  }

  Future<void> handleRefreshLocalGallery() async {
    if (localGalleryService.loadingState == LoadingState.loading) {
      return;
    }

    int preCount = localGalleryService.allGalleries.length;

    localGalleryService.refreshLocalGalleries().then((_) {
      currentPath = LocalGalleryService.rootPath;
      update([bodyId]);
      toast('${'newGalleryCount'.tr}: ${localGalleryService.allGalleries.length - preCount}');
    });
  }

  void showBottomSheet(LocalGallery gallery, BuildContext context, {Offset? position}) {
    showEHContextMenu(
      context,
      position: position,
      actions: [
        EHContextMenuAction(
          text: 'delete'.tr,
          color: UIConfig.alertColor(context),
          onTap: () => handleRemoveItem(gallery),
        ),
      ],
    );
  }

  String transformDisplayPath(String path) {
    List<String> parts = path.split(separator);
    if (parts.length > 2) {
      return '.../${parts[parts.length - 2]}/${parts[parts.length - 1]}'.breakWord;
    } else {
      return path.breakWord;
    }
  }
}
