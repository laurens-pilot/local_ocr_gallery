import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:mobile_ocr/mobile_ocr.dart';
import 'package:motion_photos/motion_photos.dart';
import 'package:path_provider/path_provider.dart';
import 'package:photo_view/photo_view.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:video_player/video_player.dart';

import '../../media/media_item.dart';
import '../../media/media_repository.dart';
import 'file_info_sheet.dart';
import 'text_detection_page.dart';

class ViewerScreen extends StatelessWidget {
  const ViewerScreen({
    super.key,
    required this.repository,
    required this.item,
    required this.heroThumbSizePx,
  });

  final MediaRepository repository;
  final MediaItem item;
  final int heroThumbSizePx;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
      ),
      body: switch (item.type) {
        MediaItemType.photo => _PhotoPager(
          repository: repository,
          initialItem: item,
          heroThumbSizePx: heroThumbSizePx,
        ),
        MediaItemType.video => _VideoViewer(
          repository: repository,
          item: item,
          heroThumbSizePx: heroThumbSizePx,
        ),
      },
    );
  }
}

class _PhotoPager extends StatefulWidget {
  const _PhotoPager({
    required this.repository,
    required this.initialItem,
    required this.heroThumbSizePx,
  });

  final MediaRepository repository;
  final MediaItem initialItem;
  final int heroThumbSizePx;

  @override
  State<_PhotoPager> createState() => _PhotoPagerState();
}

class _PhotoPagerState extends State<_PhotoPager> {
  late final PageController _pageController;
  int _currentIndex = 0;

  @override
  void initState() {
    super.initState();
    final initialIndex = _initialIndexIn(
      widget.repository.itemsNotifier.value,
      widget.initialItem,
    );
    _currentIndex = initialIndex;
    _pageController = PageController(initialPage: initialIndex);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final photos = widget.repository.itemsNotifier.value
          .where((item) => item.type == MediaItemType.photo)
          .toList(growable: false);
      _prefetchThumbnailsAround(photos, _currentIndex);
      _maybeLoadMore(_currentIndex, photos.length);
    });
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  int _initialIndexIn(List<MediaItem> items, MediaItem initialItem) {
    final photos = items.where((item) => item.type == MediaItemType.photo);
    var index = 0;
    for (final photo in photos) {
      if (photo.id == initialItem.id) return index;
      index++;
    }
    return 0;
  }

  void _maybeLoadMore(int index, int itemCount) {
    if (index >= itemCount - 12) {
      unawaited(widget.repository.loadMore());
    }
  }

  void _prefetchThumbnailsAround(List<MediaItem> photos, int index) {
    if (!mounted) return;

    for (final neighborIndex in [index - 1, index + 1]) {
      if (neighborIndex < 0 || neighborIndex >= photos.length) continue;
      precacheImage(
        photos[neighborIndex].thumbnailProvider(
          widget.repository,
          sizePx: widget.heroThumbSizePx,
        ),
        context,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<List<MediaItem>>(
      valueListenable: widget.repository.itemsNotifier,
      builder: (context, items, _) {
        final photos = items
            .where((item) => item.type == MediaItemType.photo)
            .toList(growable: false);
        if (photos.isEmpty) {
          return _PhotoViewer(
            repository: widget.repository,
            item: widget.initialItem,
            heroThumbSizePx: widget.heroThumbSizePx,
          );
        }

        if (_currentIndex >= photos.length) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            final safeIndex = photos.isEmpty ? 0 : photos.length - 1;
            if (!_pageController.hasClients) return;
            if (_currentIndex == safeIndex) return;
            setState(() => _currentIndex = safeIndex);
            _pageController.jumpToPage(safeIndex);
          });
        }

        _maybeLoadMore(_currentIndex, photos.length);

        return PhotoViewGestureDetectorScope(
          axis: Axis.horizontal,
          child: PageView.builder(
            controller: _pageController,
            onPageChanged: (index) {
              setState(() => _currentIndex = index);
              _maybeLoadMore(index, photos.length);
              _prefetchThumbnailsAround(photos, index);
            },
            itemCount: photos.length,
            itemBuilder: (context, index) {
              return _PhotoViewer(
                repository: widget.repository,
                item: photos[index],
                heroThumbSizePx: widget.heroThumbSizePx,
              );
            },
          ),
        );
      },
    );
  }
}

class _PhotoViewer extends StatefulWidget {
  const _PhotoViewer({
    required this.repository,
    required this.item,
    required this.heroThumbSizePx,
  });

  final MediaRepository repository;
  final MediaItem item;
  final int heroThumbSizePx;

  @override
  State<_PhotoViewer> createState() => _PhotoViewerState();
}

class _PhotoViewerState extends State<_PhotoViewer> {
  static final Map<String, bool> _hasTextCache = <String, bool>{};

  final MobileOcr _ocrPlugin = MobileOcr();
  final PhotoViewController _photoViewController = PhotoViewController();
  ImageProvider? _fullImage;
  String? _unavailableMessage;
  bool _showBusyIndicator = false;
  bool _startedLoading = false;
  Future<void>? _loadFuture;
  Size? _displaySize;
  bool _motionAvailable = false;
  bool _isMotionPlaying = false;
  VideoPlayerController? _motionController;
  Future<void>? _motionInitFuture;
  ImageStream? _displayImageStream;
  ImageStreamListener? _displayImageStreamListener;
  int _ocrRequestId = 0;
  bool _ocrHasText = false;
  bool _ocrIsChecking = false;
  String? _ocrImagePath;

  late final ImageProvider _heroThumb = widget.item.thumbnailProvider(
    widget.repository,
    sizePx: widget.heroThumbSizePx,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_startedLoading) return;
    _startedLoading = true;
    _updateDisplaySizeFromProvider(_heroThumb);
    _loadFullQuality();
  }

  Future<void> _loadFullQuality() async {
    final existing = _loadFuture;
    if (existing != null) return existing;

    final future = _loadFullQualityInner();
    _loadFuture = future;
    try {
      await future;
    } finally {
      if (identical(_loadFuture, future)) {
        _loadFuture = null;
      }
    }
  }

  Future<void> _loadFullQualityInner() async {
    final busyIndicatorTimer = Timer(const Duration(milliseconds: 150), () {
      if (!mounted) return;
      setState(() => _showBusyIndicator = true);
    });

    AssetEntity? entity;
    try {
      entity = await widget.repository.getEntity(widget.item.id);
    } catch (_) {
      entity = null;
    }
    if (!mounted) return;

    if (entity == null) {
      busyIndicatorTimer.cancel();
      setState(() {
        _showBusyIndicator = false;
        _unavailableMessage = 'This item could not be loaded.';
      });
      return;
    }

    bool locallyAvailable = true;
    try {
      locallyAvailable = await entity.isLocallyAvailable().timeout(
        const Duration(seconds: 3),
      );
    } catch (_) {
      locallyAvailable = true;
    }

    File? file;
    try {
      file = await entity.file.timeout(const Duration(seconds: 20));
    } catch (_) {
      file = null;
    }

    if (file == null) {
      try {
        file = await entity.originFile.timeout(const Duration(seconds: 20));
      } catch (_) {
        file = null;
      }
    }
    if (!mounted) return;

    busyIndicatorTimer.cancel();

    if (file == null) {
      setState(() {
        _showBusyIndicator = false;
        _unavailableMessage = locallyAvailable
            ? 'This item is not available.'
            : 'This item is in iCloud and isn’t available offline.';
      });
      return;
    }

    final resolvedFile = file;
    setState(() {
      _showBusyIndicator = false;
      _fullImage = FileImage(resolvedFile);
      _ocrImagePath = resolvedFile.path;
    });
    _updateDisplaySizeFromProvider(_fullImage!);
    unawaited(_checkHasText(resolvedFile.path));
    await _maybeInitMotion(entity, resolvedFile);
  }

  void _retry() {
    setState(() {
      _unavailableMessage = null;
      _fullImage = null;
      _showBusyIndicator = false;
      _ocrHasText = false;
      _ocrIsChecking = false;
      _ocrImagePath = null;
    });
    _ocrRequestId++;
    _updateDisplaySizeFromProvider(_heroThumb);
    _loadFullQuality();
  }

  Future<void> _checkHasText(String imagePath) async {
    final cacheKey = widget.item.id;
    final cached = _hasTextCache[cacheKey];
    if (cached != null) {
      if (!mounted) return;
      setState(() {
        _ocrHasText = cached;
        _ocrIsChecking = false;
      });
      return;
    }

    final requestId = ++_ocrRequestId;
    if (mounted) {
      setState(() {
        _ocrIsChecking = true;
        _ocrHasText = false;
      });
    }

    bool hasText = false;
    try {
      hasText = await _ocrPlugin.hasText(imagePath: imagePath);
    } catch (_) {
      hasText = false;
    }

    if (!mounted || requestId != _ocrRequestId) return;

    _hasTextCache[cacheKey] = hasText;
    setState(() {
      _ocrHasText = hasText;
      _ocrIsChecking = false;
    });
  }

  Future<void> _openTextSelection() async {
    final path = _ocrImagePath;
    if (path == null) return;
    if (!mounted) return;

    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TextDetectionPage(imagePath: path),
      ),
    );
  }

  Future<void> _maybeInitMotion(AssetEntity entity, File resolvedFile) async {
    if (_motionController != null) return;
    final existing = _motionInitFuture;
    if (existing != null) {
      await existing;
      return;
    }

    final future = _initMotionController(entity, resolvedFile);
    _motionInitFuture = future;
    try {
      await future;
    } finally {
      if (identical(_motionInitFuture, future)) {
        _motionInitFuture = null;
      }
    }
  }

  Future<void> _initMotionController(
    AssetEntity entity,
    File resolvedFile,
  ) async {
    VideoPlayerController? controller;
    String? url;
    try {
      url = await entity.getMediaUrl();
    } catch (_) {
      url = null;
    }

    if (url != null) {
      final uri = Uri.parse(url);
      if (uri.scheme == 'content') {
        controller = VideoPlayerController.contentUri(uri);
      } else if (uri.scheme == 'file' || uri.scheme.isEmpty) {
        controller = VideoPlayerController.file(File.fromUri(uri));
      } else {
        controller = VideoPlayerController.networkUrl(uri);
      }
    } else if (_isLikelyVideoPath(resolvedFile.path)) {
      controller = VideoPlayerController.file(resolvedFile);
    } else {
      controller = await _extractMotionPhotoController(resolvedFile);
    }

    if (controller == null) return;

    try {
      await controller.initialize();
      await controller.setLooping(true);
    } catch (_) {
      controller.dispose();
      if (!mounted) return;
      return;
    }

    if (!mounted) {
      controller.dispose();
      return;
    }

    setState(() {
      _motionController = controller;
      _motionAvailable = true;
      _isMotionPlaying = true;
    });
    controller.play();
  }

  bool _isLikelyVideoPath(String path) {
    final lower = path.toLowerCase();
    return lower.endsWith('.mp4') || lower.endsWith('.mov');
  }

  Future<VideoPlayerController?> _extractMotionPhotoController(
    File resolvedFile,
  ) async {
    try {
      final motionPhoto = MotionPhotos(resolvedFile.path);
      final index = await motionPhoto.getMotionVideoIndex();
      if (index == null) return null;
      final tempDir = await getTemporaryDirectory();
      final motionFile = await motionPhoto.getMotionVideoFile(
        tempDir,
        index: index,
      );
      if (!motionFile.existsSync()) return null;
      return VideoPlayerController.file(motionFile);
    } catch (_) {
      return null;
    }
  }

  void _toggleMotionPlayback() {
    final controller = _motionController;
    if (controller == null) return;
    if (_isMotionPlaying) {
      controller.pause();
    } else {
      controller.play();
    }
    setState(() => _isMotionPlaying = controller.value.isPlaying);
  }

  void _handleTapUp(
    BuildContext context,
    TapUpDetails details,
    PhotoViewControllerValue value,
  ) {
    _toggleMotionPlayback();
  }

  void _updateDisplaySizeFromProvider(ImageProvider provider) {
    final existingListener = _displayImageStreamListener;
    if (_displayImageStream != null && existingListener != null) {
      _displayImageStream!.removeListener(existingListener);
    }
    final stream = provider.resolve(createLocalImageConfiguration(context));
    _displayImageStream = stream;
    _displayImageStreamListener = ImageStreamListener((image, _) {
      final size = Size(
        image.image.width.toDouble(),
        image.image.height.toDouble(),
      );
      if (!mounted) {
        _displaySize = size;
        return;
      }
      if (_displaySize != size) {
        setState(() => _displaySize = size);
      }
    });
    stream.addListener(_displayImageStreamListener!);
  }

  @override
  void dispose() {
    final existingListener = _displayImageStreamListener;
    if (_displayImageStream != null && existingListener != null) {
      _displayImageStream!.removeListener(existingListener);
    }
    _photoViewController.dispose();
    _motionController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final fullImage = _fullImage;
    final unavailableMessage = _unavailableMessage;
    final childSize = _displaySize ?? _effectiveChildSize(context);

    return Hero(
      tag: widget.item.id,
      child: ViewerFileInfoSwipeWrapper(
        controller: _photoViewController,
        repository: widget.repository,
        item: widget.item,
        thumbnail: _heroThumb,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(
              color: Colors.black,
              child: PhotoView.customChild(
                controller: _photoViewController,
                backgroundDecoration: const BoxDecoration(color: Colors.black),
                minScale: PhotoViewComputedScale.contained,
                maxScale: PhotoViewComputedScale.covered * 3,
                initialScale: PhotoViewComputedScale.contained,
                childSize: childSize,
                onTapUp: _motionAvailable ? _handleTapUp : null,
                child: SizedBox(
                  width: childSize.width,
                  height: childSize.height,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Image(
                        image: _heroThumb,
                        fit: BoxFit.contain,
                        filterQuality: FilterQuality.low,
                        gaplessPlayback: true,
                        errorBuilder: (context, _, __) =>
                            const SizedBox.shrink(),
                      ),
                      if (fullImage != null)
                        Image(
                          image: fullImage,
                          fit: BoxFit.contain,
                          filterQuality: FilterQuality.high,
                          gaplessPlayback: true,
                          frameBuilder: (context, child, frame, wasSyncLoaded) {
                            final opacity = wasSyncLoaded || frame != null
                                ? 1.0
                                : 0.0;
                            return AnimatedOpacity(
                              opacity: opacity,
                              duration: const Duration(milliseconds: 220),
                              curve: Curves.easeOutCubic,
                              child: child,
                            );
                          },
                          errorBuilder: (context, _, __) {
                            return const SizedBox.shrink();
                          },
                        ),
                      if (_motionAvailable && _motionController != null)
                        IgnorePointer(
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              Center(
                                child: AspectRatio(
                                  aspectRatio:
                                      _motionController!.value.aspectRatio == 0
                                      ? 1
                                      : _motionController!.value.aspectRatio,
                                  child: VideoPlayer(_motionController!),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            if (_showBusyIndicator &&
                fullImage == null &&
                unavailableMessage == null)
              const Center(
                child: SizedBox.square(
                  dimension: 28,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            if (unavailableMessage != null)
              _NotAvailableOverlay(
                message: unavailableMessage,
                onRetry: _retry,
              ),
            if (unavailableMessage == null &&
                !_ocrIsChecking &&
                _ocrHasText &&
                _ocrImagePath != null)
              Positioned(
                bottom: MediaQuery.paddingOf(context).bottom + 72.0,
                left: 0,
                right: 0,
                child: Center(
                  child: GestureDetector(
                    onTap: _openTextSelection,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withAlpha(160),
                        borderRadius: BorderRadius.circular(60),
                        border: Border.all(
                          color: Colors.white.withAlpha(60),
                          width: 0.5,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: Theme.of(context).colorScheme.primary,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'Select text',
                            style: Theme.of(context).textTheme.labelMedium
                                ?.copyWith(color: Colors.white),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Size _effectiveChildSize(BuildContext context) {
    final width = widget.item.width.toDouble();
    final height = widget.item.height.toDouble();
    if (width > 0 && height > 0) return Size(width, height);

    final viewport = MediaQuery.sizeOf(context);
    if (viewport.width > 0 && viewport.height > 0) return viewport;

    return const Size(1000, 1000);
  }
}

class _VideoViewer extends StatefulWidget {
  const _VideoViewer({
    required this.repository,
    required this.item,
    required this.heroThumbSizePx,
  });

  final MediaRepository repository;
  final MediaItem item;
  final int heroThumbSizePx;

  @override
  State<_VideoViewer> createState() => _VideoViewerState();
}

class _VideoViewerState extends State<_VideoViewer>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  VideoPlayerController? _controller;
  Future<void>? _initFuture;
  String? _unavailableMessage;
  bool _wasPlayingBeforePause = false;
  bool _isInitialized = false;
  late final AnimationController _fadeController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _init();
  }

  Future<void> _init() async {
    VideoPlayerController? controller;
    try {
      final entity = await widget.repository.getEntity(widget.item.id);
      if (entity != null) {
        final url = await entity.getMediaUrl();
        if (url != null) {
          final uri = Uri.parse(url);
          if (uri.scheme == 'content') {
            controller = VideoPlayerController.contentUri(uri);
          } else if (uri.scheme == 'file') {
            controller = VideoPlayerController.file(File.fromUri(uri));
          } else {
            controller = VideoPlayerController.networkUrl(uri);
          }
        }
      }
    } catch (_) {
      controller = null;
    }

    controller ??= await _fallbackFileController();

    if (!mounted) return;
    if (controller == null) {
      setState(() {
        _unavailableMessage = 'This item is not available offline.';
      });
      return;
    }

    final initializedController = controller;
    setState(() {
      _controller = initializedController;
      _initFuture = initializedController.initialize();
    });

    try {
      await _initFuture;
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _unavailableMessage = 'Unable to play this video.';
      });
      return;
    }

    if (!mounted) return;
    setState(() => _isInitialized = true);
    _fadeController.forward(from: 0);
    controller.play();
  }

  Future<VideoPlayerController?> _fallbackFileController() async {
    try {
      final file = await widget.repository.getFileForId(widget.item.id);
      if (file == null) return null;
      return VideoPlayerController.file(file);
    } catch (_) {
      return null;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final controller = _controller;
    if (controller == null) return;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      _wasPlayingBeforePause = controller.value.isPlaying;
      controller.pause();
    } else if (state == AppLifecycleState.resumed) {
      if (_wasPlayingBeforePause) {
        SchedulerBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _controller?.play();
        });
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _fadeController.dispose();
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final unavailableMessage = _unavailableMessage;
    if (unavailableMessage != null) {
      return _NotAvailable(message: unavailableMessage);
    }

    final controller = _controller;
    final initFuture = _initFuture;

    if (controller == null || initFuture == null) {
      return _HeroThumbScaffold(
        tag: widget.item.id,
        thumb: widget.item.thumbnailProvider(
          widget.repository,
          sizePx: widget.heroThumbSizePx,
        ),
        showBusyIndicator: true,
        child: const SizedBox.shrink(),
      );
    }

    if (!_isInitialized) {
      return _HeroThumbScaffold(
        tag: widget.item.id,
        thumb: widget.item.thumbnailProvider(
          widget.repository,
          sizePx: widget.heroThumbSizePx,
        ),
        showBusyIndicator: true,
        child: const SizedBox.shrink(),
      );
    }

    return _HeroThumbScaffold(
      tag: widget.item.id,
      thumb: widget.item.thumbnailProvider(
        widget.repository,
        sizePx: widget.heroThumbSizePx,
      ),
      showBusyIndicator: false,
      child: FadeTransition(
        opacity: CurvedAnimation(
          parent: _fadeController,
          curve: Curves.easeOutCubic,
        ),
        child: GestureDetector(
          onTap: () {
            setState(() {
              controller.value.isPlaying
                  ? controller.pause()
                  : controller.play();
            });
          },
          child: Stack(
            children: [
              Center(
                child: AspectRatio(
                  aspectRatio: controller.value.aspectRatio,
                  child: VideoPlayer(controller),
                ),
              ),
              Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 18),
                  child: SizedBox(
                    width: 280,
                    child: VideoProgressIndicator(
                      controller,
                      allowScrubbing: true,
                      colors: VideoProgressColors(
                        playedColor: Theme.of(context).colorScheme.primary,
                        bufferedColor: Colors.white24,
                        backgroundColor: Colors.white12,
                      ),
                    ),
                  ),
                ),
              ),
              if (!controller.value.isPlaying)
                const Center(
                  child: Icon(
                    Icons.play_circle_fill_rounded,
                    size: 72,
                    color: Colors.white70,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NotAvailable extends StatelessWidget {
  const _NotAvailable({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          message,
          textAlign: TextAlign.center,
          style: Theme.of(
            context,
          ).textTheme.bodyLarge?.copyWith(color: Colors.white70),
        ),
      ),
    );
  }
}

class _HeroThumbScaffold extends StatelessWidget {
  const _HeroThumbScaffold({
    required this.tag,
    required this.thumb,
    required this.child,
    required this.showBusyIndicator,
  });

  final String tag;
  final ImageProvider thumb;
  final Widget child;
  final bool showBusyIndicator;

  @override
  Widget build(BuildContext context) {
    return Hero(
      tag: tag,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(
            color: Colors.black,
            child: SizedBox.expand(
              child: Image(
                image: thumb,
                fit: BoxFit.contain,
                filterQuality: FilterQuality.low,
                gaplessPlayback: true,
                errorBuilder: (context, _, __) => const SizedBox.shrink(),
              ),
            ),
          ),
          child,
          if (showBusyIndicator)
            const Center(
              child: SizedBox.square(
                dimension: 28,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
        ],
      ),
    );
  }
}

class _NotAvailableOverlay extends StatelessWidget {
  const _NotAvailableOverlay({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final icon = message.contains('iCloud')
        ? Icons.cloud_off_rounded
        : Icons.broken_image_outlined;
    return Align(
      alignment: Alignment.center,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.55),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Colors.white12),
            ),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 36, color: Colors.white70),
                  const SizedBox(height: 10),
                  Text(
                    message,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyLarge?.copyWith(
                      color: Colors.white70,
                      height: 1.25,
                    ),
                  ),
                  const SizedBox(height: 14),
                  FilledButton(
                    onPressed: onRetry,
                    child: const Text('Try again'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
