import 'dart:async';
import 'dart:ui' as ui;

import 'package:extended_image/extended_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'comic_archive_image_ref.dart';

typedef ArchiveCodecWrapper = ui.Codec Function(ui.Codec codec);

/// Custom [ImageProvider] that reads a single page directly from a comic
/// archive via [ComicArchiveWorker] without extracting the archive to disk.
class ExtendedArchiveImageProvider extends ImageProvider<ExtendedArchiveImageProvider>
    with ExtendedImageProvider<ExtendedArchiveImageProvider> {
  const ExtendedArchiveImageProvider(
    this.ref, {
    this.scale = 1.0,
    this.codecWrapper,
    this.cacheKeyVariant = '',
  });

  final ComicArchiveImageRef ref;
  final double scale;
  final ArchiveCodecWrapper? codecWrapper;
  final String cacheKeyVariant;

  @override
  bool get cacheRawData => false;

  @override
  String? get imageCacheName => null;

  @override
  Future<ExtendedArchiveImageProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<ExtendedArchiveImageProvider>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    ExtendedArchiveImageProvider key,
    ImageDecoderCallback decode,
  ) {
    return MultiFrameImageStreamCompleter(
      codec: _loadAsync(key, decode),
      scale: key.scale,
      debugLabel: key.ref.cacheKey,
      informationCollector: () => <DiagnosticsNode>[
        ErrorDescription('Archive: ${key.ref.archivePath}'),
        ErrorDescription('Entry: ${key.ref.entryName} (page ${key.ref.pageIndex})'),
      ],
    );
  }

  Future<ui.Codec> _loadAsync(
    ExtendedArchiveImageProvider key,
    ImageDecoderCallback decode,
  ) async {
    assert(key == this);
    final Uint8List bytes = await key.ref.readBytes();
    if (bytes.isEmpty) {
      PaintingBinding.instance.imageCache.evict(key);
      throw StateError('${key.ref.cacheKey} is empty and cannot be loaded as an image.');
    }
    final ui.Codec codec = await instantiateImageCodec(bytes, decode);
    return codecWrapper != null ? codecWrapper!(codec) : codec;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is ExtendedArchiveImageProvider &&
        other.ref == ref &&
        other.scale == scale &&
        other.cacheKeyVariant == cacheKeyVariant;
  }

  @override
  int get hashCode => Object.hash(ref, scale, cacheKeyVariant);

  @override
  String toString() =>
      '${objectRuntimeType(this, 'ExtendedArchiveImageProvider')}("${ref.cacheKey}", scale: $scale)';
}
