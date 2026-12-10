import 'dart:async';

import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../log.dart';
import 'comic_archive_helper.dart';

/// Receives external comic archive open events from Android (ACTION_VIEW / SAF)
/// and iOS (Open In / Files app) over a dedicated MethodChannel.
class ExternalArchiveChannel {
  static final ExternalArchiveChannel instance = ExternalArchiveChannel._();

  static const MethodChannel _channel = MethodChannel('top.jtmonster.jhentai.external.archive');

  bool _initialized = false;

  ExternalArchiveChannel._();

  void init() {
    if (_initialized || (!GetPlatform.isAndroid && !GetPlatform.isIOS)) {
      return;
    }
    _initialized = true;

    _channel.setMethodCallHandler((MethodCall call) async {
      if (call.method == 'openArchive') {
        await _handlePayload(call.arguments);
      }
    });

    // Pull any archive passed during cold start
    _channel.invokeMethod<dynamic>('getInitialArchive').then((dynamic payload) {
      if (payload != null) {
        _handlePayload(payload);
      }
    }).catchError((Object e) {
      log.debug('ExternalArchiveChannel.getInitialArchive unavailable: $e');
    });
  }

  Future<void> _handlePayload(dynamic payload) async {
    if (payload is! Map) {
      return;
    }
    final String? path = payload['path'] as String?;
    final String? title = payload['title'] as String?;
    final String? sourceKey = payload['sourceKey'] as String?;
    if (path == null || path.isEmpty) {
      return;
    }
    await ComicArchiveHelper.openExternalArchiveFile(
      path,
      displayTitle: title,
      progressStorageKey: sourceKey != null && sourceKey.isNotEmpty ? 'archive_progress::$sourceKey' : null,
    );
  }
}
