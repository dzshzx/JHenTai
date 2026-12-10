import 'dart:io';

import 'package:comic_archive_ffi/comic_archive_ffi.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:path/path.dart' as p;

import '../../model/gallery_image.dart';
import '../../model/read_page_info.dart';
import '../../routes/routes.dart';
import '../../setting/download_setting.dart';
import '../../utils/route_util.dart';
import '../../utils/toast_util.dart';
import '../gallery_download/gallery_download_service.dart';
import '../local_config_service.dart';
import '../log.dart';
import '../../enum/config_enum.dart';
import 'comic_archive_image_ref.dart';

/// Coordinates archive inspection, password prompting, and building
/// [GalleryImage] / [ReadPageInfo] entries for direct archive reading.
class ComicArchiveHelper {
  ComicArchiveHelper._();

  static bool isSupportedArchivePath(String path) {
    return ComicArchivePathUtil.isSupportedArchivePath(path);
  }

  static Future<List<GalleryImage>> listArchiveGalleryImages(
    String archivePath, {
    String? passphrase,
  }) async {
    final List<ComicArchiveEntry> entries = await ComicArchiveWorker.instance.listImages(
      archivePath,
      passphrase: passphrase,
    );
    return List<GalleryImage>.generate(
      entries.length,
      (int i) {
        final ComicArchiveEntry entry = entries[i];
        final ComicArchiveImageRef ref = ComicArchiveImageRef(
          archivePath: archivePath,
          pageIndex: i,
          entryName: entry.name,
          passphrase: passphrase,
        );
        return GalleryImage(
          url: '',
          path: ref.cacheKey,
          downloadStatus: DownloadStatus.downloaded,
          archiveRef: ref,
        );
      },
      growable: false,
    );
  }

  /// Build a single cover [GalleryImage] (page 0) for a local archive without
  /// keeping the archive handle pinned open.
  static Future<GalleryImage?> loadArchiveCover(String archivePath) async {
    try {
      final List<ComicArchiveEntry> entries = await ComicArchiveWorker.instance.listImages(archivePath);
      if (entries.isEmpty) {
        return null;
      }
      final ComicArchiveEntry first = entries.first;
      final ComicArchiveImageRef ref = ComicArchiveImageRef(
        archivePath: archivePath,
        pageIndex: 0,
        entryName: first.name,
      );
      return GalleryImage(
        url: '',
        path: ref.cacheKey,
        downloadStatus: DownloadStatus.downloaded,
        archiveRef: ref,
      );
    } on ComicArchiveException catch (e) {
      if (e.code == ComicArchiveErrorCode.passwordRequired ||
          e.code == ComicArchiveErrorCode.unsupportedEncryption) {
        // Encrypted archive: still surface in local gallery list with placeholder cover
        return GalleryImage(
          url: '',
          path: 'archive://$archivePath#encrypted',
          downloadStatus: DownloadStatus.downloaded,
        );
      }
      log.warning('Failed to inspect archive cover: $archivePath ($e)');
      return null;
    } catch (e) {
      log.warning('Failed to inspect archive cover: $archivePath ($e)');
      return null;
    }
  }

  /// Inspect an archive and prompt for a password in-memory if encrypted.
  /// Returns `null` if cancelled or unreadable.
  static Future<List<GalleryImage>?> openArchiveImagesInteractive(
    String archivePath,
  ) async {
    String? passphrase;
    while (true) {
      try {
        final List<GalleryImage> images = await listArchiveGalleryImages(
          archivePath,
          passphrase: passphrase,
        );
        if (images.isEmpty) {
          toast('noImagesInArchive'.tr);
          return null;
        }
        // Probe page 0 for encrypted archives whose headers are unencrypted (e.g. ZIP/7z data encryption)
        if (passphrase != null && passphrase.isNotEmpty) {
          await images.first.archiveRef!.readBytes();
        }
        return images;
      } on ComicArchiveException catch (e) {
        if (e.code == ComicArchiveErrorCode.passwordRequired ||
            e.code == ComicArchiveErrorCode.wrongPassword) {
          final String? input = await _promptArchivePassword(
            isRetry: e.code == ComicArchiveErrorCode.wrongPassword,
          );
          if (input == null || input.isEmpty) {
            return null;
          }
          passphrase = input;
          continue;
        }
        if (e.code == ComicArchiveErrorCode.unsupportedEncryption) {
          toast('archiveEncryptedHeaderUnsupported'.tr);
          return null;
        }
        log.warning('Failed to open archive $archivePath: $e');
        toast('${'failedToOpenArchive'.tr}: ${e.message}');
        return null;
      } catch (e) {
        log.warning('Failed to open archive $archivePath: $e');
        toast('failedToOpenArchive'.tr);
        return null;
      }
    }
  }

  static Future<String?> _promptArchivePassword({required bool isRetry}) async {
    final TextEditingController controller = TextEditingController();
    final String? result = await Get.dialog<String>(
      AlertDialog(
        title: Text('archivePasswordTitle'.tr),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isRetry)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  'archiveWrongPassword'.tr,
                  style: TextStyle(color: Get.theme.colorScheme.error, fontSize: 13),
                ),
              ),
            TextField(
              controller: controller,
              obscureText: true,
              autofocus: true,
              decoration: InputDecoration(
                hintText: 'archivePasswordHint'.tr,
              ),
              onSubmitted: (value) => Get.back(result: value),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Get.back(result: null),
            child: Text('cancel'.tr),
          ),
          TextButton(
            onPressed: () => Get.back(result: controller.text),
            child: Text('OK'.tr),
          ),
        ],
      ),
    );
    controller.dispose();
    return result;
  }

  /// Open an external comic archive file directly in the built-in reader.
  static Future<void> openExternalArchiveFile(
    String filePath, {
    String? displayTitle,
    String? progressStorageKey,
  }) async {
    if (!File(filePath).existsSync()) {
      toast('failedToOpenArchive'.tr);
      return;
    }

    final List<GalleryImage>? images = await openArchiveImagesInteractive(filePath);
    if (images == null || images.isEmpty) {
      return;
    }

    final String title = displayTitle ?? p.basenameWithoutExtension(filePath);
    final String storageKey = progressStorageKey ?? 'archive_progress::$filePath';
    final String? savedIndex = await localConfigService.read(
      configKey: ConfigEnum.readIndexRecord,
      subConfigKey: storageKey,
    );
    final int initialIndex = int.tryParse(savedIndex ?? '') ?? 0;

    final ReadPageInfo readPageInfo = ReadPageInfo(
      mode: ReadMode.local,
      galleryTitle: title,
      initialIndex: initialIndex.clamp(0, images.length - 1),
      pageCount: images.length,
      readProgressRecordStorageKey: storageKey,
      images: images,
      useSuperResolution: false,
    );

    toRoute(Routes.read, arguments: readPageInfo);
  }

  static Future<void> closeArchive(String archivePath) {
    return ComicArchiveWorker.instance.closeArchive(archivePath);
  }

  /// Temporary directory for buffering non-seekable external content:// URIs.
  static Directory externalTempDir() {
    final Directory dir = Directory(p.join(downloadSetting.tempDownloadPath.value, 'external_archives'));
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    return dir;
  }
}
