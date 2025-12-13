import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'media_repository.dart';

class MediaThumbnailProvider extends ImageProvider<MediaThumbnailProvider> {
  const MediaThumbnailProvider({
    required this.repository,
    required this.id,
    required this.sizePx,
    this.scale = 1.0,
  });

  final MediaRepository repository;
  final String id;
  final int sizePx;
  final double scale;

  @override
  Future<MediaThumbnailProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<MediaThumbnailProvider>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    MediaThumbnailProvider key,
    ImageDecoderCallback decode,
  ) {
    return MultiFrameImageStreamCompleter(
      codec: _loadCodec(key, decode),
      scale: key.scale,
      informationCollector: () sync* {
        yield ErrorDescription('Media id: ${key.id}');
        yield ErrorDescription('Thumbnail sizePx: ${key.sizePx}');
      },
    );
  }

  Future<ui.Codec> _loadCodec(
    MediaThumbnailProvider key,
    ImageDecoderCallback decode,
  ) async {
    final bytes = await key.repository.getThumbnailBytes(
      key.id,
      sizePx: key.sizePx,
    );
    if (bytes == null || bytes.isEmpty) {
      throw StateError('No thumbnail bytes available');
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    return decode(buffer);
  }

  @override
  bool operator ==(Object other) {
    return other is MediaThumbnailProvider &&
        other.id == id &&
        other.sizePx == sizePx &&
        other.scale == scale &&
        identical(other.repository, repository);
  }

  @override
  int get hashCode =>
      Object.hash(id, sizePx, scale, identityHashCode(repository));
}
