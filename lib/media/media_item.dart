import 'package:flutter/widgets.dart';

import 'media_repository.dart';
import 'thumbnail_provider.dart';

enum MediaItemType { photo, video }

class MediaItem {
  const MediaItem({
    required this.id,
    required this.type,
    required this.width,
    required this.height,
    required this.creationDate,
    required this.duration,
    required this.isLivePhoto,
    required this.hasMotionVideo,
  });

  final String id;
  final MediaItemType type;
  final int width;
  final int height;
  final DateTime creationDate;
  final Duration? duration;
  final bool isLivePhoto;
  final bool hasMotionVideo;

  ImageProvider thumbnailProvider(
    MediaRepository repository, {
    required int sizePx,
  }) {
    return MediaThumbnailProvider(
      repository: repository,
      id: id,
      sizePx: sizePx,
    );
  }
}
