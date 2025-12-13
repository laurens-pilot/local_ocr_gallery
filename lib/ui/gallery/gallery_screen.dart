import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:photo_manager/photo_manager.dart';

import '../../media/media_item.dart';
import '../../media/media_repository.dart';
import '../../perf/perf_stats.dart';
import '../permissions/permissions_screen.dart';
import '../viewer/viewer_screen.dart';
import '../../local_settings.dart';
import 'grid_scale_controller.dart';

class GalleryScreen extends StatefulWidget {
  const GalleryScreen({
    super.key,
    required this.repository,
    required this.perfStats,
    required this.settings,
  });

  final MediaRepository repository;
  final PerfStats perfStats;
  final LocalSettings settings;

  @override
  State<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryScreenState extends State<GalleryScreen> {
  late final GridScaleController _scaleController;
  final _scrollController = ScrollController();

  double? _scaleStartExtent;
  int? _thumbSizePxLockedWhileScaling;
  int? _lastThumbSizePx;
  bool _isScaling = false;
  int _activePointerCount = 0;
  bool _scrollLockedForPinch = false;
  ScrollHoldController? _scrollHoldController;
  bool _showQuickGridControls = false;
  Timer? _quickGridControlsTimer;
  int _titleTapCount = 0;
  DateTime? _lastTitleTapAt;

  @override
  void initState() {
    super.initState();
    _scaleController = GridScaleController();

    final savedTileExtent = widget.settings.galleryTileExtent;
    if (savedTileExtent != null) {
      _scaleController.setTileExtent(savedTileExtent);
    }

    final savedSpacing = widget.settings.gallerySpacing;
    if (savedSpacing != null) {
      _scaleController.setSpacing(savedSpacing);
    }
  }

  @override
  void dispose() {
    _quickGridControlsTimer?.cancel();
    _scrollHoldController?.cancel();
    _scrollController.dispose();
    _scaleController.tileExtent.dispose();
    _scaleController.spacing.dispose();
    super.dispose();
  }

  void _showQuickGridControlsPrompt() {
    _quickGridControlsTimer?.cancel();
    if (!_showQuickGridControls) {
      setState(() => _showQuickGridControls = true);
    }
    _quickGridControlsTimer = Timer(const Duration(seconds: 4), () {
      if (!mounted) return;
      setState(() => _showQuickGridControls = false);
    });
  }

  void _handlePointerDown(PointerDownEvent event) {
    _activePointerCount++;
    if (_activePointerCount >= 2) _lockScrollForPinch();
  }

  void _handlePointerUpOrCancel(PointerEvent event) {
    _activePointerCount = math.max(0, _activePointerCount - 1);
    if (_activePointerCount < 2) _unlockScrollForPinch();
  }

  void _lockScrollForPinch() {
    if (_scrollLockedForPinch) return;
    _scrollLockedForPinch = true;
    if (_scrollController.hasClients) {
      _scrollHoldController ??= _scrollController.position.hold(() {});
    }
    setState(() {});
  }

  void _unlockScrollForPinch() {
    if (!_scrollLockedForPinch) return;
    _scrollLockedForPinch = false;
    _scrollHoldController?.cancel();
    _scrollHoldController = null;
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<PermissionState>(
      valueListenable: widget.repository.permissionState,
      builder: (context, permission, _) {
        if (permission != PermissionState.authorized &&
            permission != PermissionState.limited) {
          return PermissionsScreen(
            repository: widget.repository,
            permissionState: permission,
          );
        }

        return ValueListenableBuilder<String?>(
          valueListenable: widget.repository.errorNotifier,
          builder: (context, error, _) {
            if (error != null) {
              return _ErrorScreen(
                message: error,
                onRetry: widget.repository.requestPermissionAgain,
              );
            }

            return Scaffold(
              appBar: AppBar(
                centerTitle: true,
                title: ValueListenableBuilder<List<MediaItem>>(
                  valueListenable: widget.repository.itemsNotifier,
                  builder: (context, items, _) {
                    final total = widget.repository.totalAssetCount;
                    final subtitle = total > 0
                        ? '${items.length} / $total'
                        : '${items.length}';
                    return GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        final now = DateTime.now();
                        final last = _lastTitleTapAt;
                        _lastTitleTapAt = now;

                        if (last == null ||
                            now.difference(last) > const Duration(seconds: 2)) {
                          _titleTapCount = 1;
                        } else {
                          _titleTapCount++;
                        }

                        if (_titleTapCount >= 7) {
                          _titleTapCount = 0;
                          widget.perfStats.toggleOverlay();
                        }
                      },
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          const Text('Local Gallery'),
                          Text(
                            subtitle,
                            style: Theme.of(context).textTheme.labelSmall
                                ?.copyWith(
                                  color: Theme.of(context).colorScheme.onSurface
                                      .withValues(alpha: 0.7),
                                ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              body: Stack(
                children: [
                  _buildGrid(),
                  _buildScaleOverlay(),
                  _buildQuickGridControlsPrompt(),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildGrid() {
    return ValueListenableBuilder<bool>(
      valueListenable: widget.repository.isLoadingNotifier,
      builder: (context, isLoading, _) {
        return ValueListenableBuilder<List<MediaItem>>(
          valueListenable: widget.repository.itemsNotifier,
          builder: (context, items, _) {
            if (items.isEmpty && isLoading) {
              return const Center(child: CircularProgressIndicator());
            }

            if (items.isEmpty) {
              return _EmptyScreen(
                onRetry: widget.repository.requestPermissionAgain,
              );
            }

            return ValueListenableBuilder<double>(
              valueListenable: _scaleController.tileExtent,
              builder: (context, tileExtent, _) {
                return ValueListenableBuilder<double>(
                  valueListenable: _scaleController.spacing,
                  builder: (context, spacing, _) {
                    return LayoutBuilder(
                      builder: (context, constraints) {
                        const horizontalPadding = 2.0;
                        final contentWidth =
                            (constraints.maxWidth - horizontalPadding * 2)
                                .clamp(1.0, double.infinity);

                        final crossAxisCount = math.max(
                          1,
                          ((contentWidth + spacing) / (tileExtent + spacing))
                              .floor(),
                        );
                        final clampedCrossAxisCount = math.min(
                          8,
                          crossAxisCount,
                        );

                        final fittedTileExtent =
                            (contentWidth -
                                spacing * (clampedCrossAxisCount - 1)) /
                            clampedCrossAxisCount;

                        final rowExtent = fittedTileExtent + spacing;
                        final rowCount = (items.length / clampedCrossAxisCount)
                            .ceil();

                        final devicePixelRatio = MediaQuery.devicePixelRatioOf(
                          context,
                        );
                        const thumbSizeStepPx = 32;
                        final rawThumbSizePx =
                            (fittedTileExtent * devicePixelRatio).round();
                        final clampedThumbSizePx = rawThumbSizePx.clamp(
                          64,
                          512,
                        );
                        final computedThumbSizePx =
                            ((clampedThumbSizePx + thumbSizeStepPx ~/ 2) ~/
                                thumbSizeStepPx) *
                            thumbSizeStepPx;
                        final computedThumbSizePxClamped = computedThumbSizePx
                            .clamp(64, 512);
                        final thumbSizePx = _isScaling
                            ? (_thumbSizePxLockedWhileScaling ??
                                  computedThumbSizePxClamped)
                            : computedThumbSizePxClamped;
                        if (!_isScaling) _lastThumbSizePx = thumbSizePx;

                        return NotificationListener<ScrollNotification>(
                          onNotification: (notification) {
                            if (notification.metrics.extentAfter <
                                rowExtent * 12) {
                              widget.repository.loadMore();
                            }
                            return false;
                          },
                          child: Listener(
                            behavior: HitTestBehavior.translucent,
                            onPointerDown: _handlePointerDown,
                            onPointerUp: _handlePointerUpOrCancel,
                            onPointerCancel: _handlePointerUpOrCancel,
                            child: GestureDetector(
                              onScaleStart: (details) {
                                _scaleStartExtent =
                                    _scaleController.tileExtent.value;
                                _thumbSizePxLockedWhileScaling ??=
                                    _lastThumbSizePx;
                              },
                              onScaleEnd: (_) {
                                final start = _scaleStartExtent;
                                final end = _scaleController.tileExtent.value;
                                final didChange =
                                    start != null && (end - start).abs() >= 1;
                                final shouldPrompt =
                                    _isScaling && didChange && mounted;

                                _scaleStartExtent = null;
                                _thumbSizePxLockedWhileScaling = null;
                                unawaited(
                                  widget.settings.setGalleryTileExtent(
                                    _scaleController.tileExtent.value,
                                  ),
                                );
                                setState(() => _isScaling = false);
                                if (shouldPrompt) {
                                  _showQuickGridControlsPrompt();
                                }
                              },
                              onScaleUpdate: (details) {
                                final start = _scaleStartExtent;
                                if (start == null) return;
                                if (details.pointerCount < 2) return;
                                if (!_isScaling) {
                                  setState(() => _isScaling = true);
                                }
                                _scaleController.setTileExtent(
                                  start *
                                      math.pow(details.scale, 1.35).toDouble(),
                                );
                              },
                              child: CustomScrollView(
                                controller: _scrollController,
                                physics: _scrollLockedForPinch
                                    ? const NeverScrollableScrollPhysics()
                                    : null,
                                cacheExtent: rowExtent * 8,
                                slivers: [
                                  SliverPadding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: horizontalPadding,
                                    ),
                                    sliver: SliverFixedExtentList(
                                      itemExtent: rowExtent,
                                      delegate: SliverChildBuilderDelegate(
                                        (context, rowIndex) {
                                          final startIndex =
                                              rowIndex * clampedCrossAxisCount;
                                          final endIndex = math.min(
                                            startIndex + clampedCrossAxisCount,
                                            items.length,
                                          );
                                          final rowItems = items.sublist(
                                            startIndex,
                                            endIndex,
                                          );

                                          return Padding(
                                            padding: EdgeInsets.only(
                                              bottom: spacing,
                                            ),
                                            child: SizedBox(
                                              height: fittedTileExtent,
                                              child: _GridRow(
                                                items: rowItems,
                                                tileExtent: fittedTileExtent,
                                                spacing: spacing,
                                                thumbSizePx: thumbSizePx,
                                                repository: widget.repository,
                                              ),
                                            ),
                                          );
                                        },
                                        childCount: rowCount,
                                        addAutomaticKeepAlives: false,
                                        addRepaintBoundaries: false,
                                      ),
                                    ),
                                  ),
                                  SliverToBoxAdapter(
                                    child: ValueListenableBuilder<bool>(
                                      valueListenable: widget
                                          .repository
                                          .isLoadingMoreNotifier,
                                      builder: (context, isLoadingMore, _) {
                                        if (!isLoadingMore) {
                                          return SizedBox(
                                            height: MediaQuery.paddingOf(
                                              context,
                                            ).bottom,
                                          );
                                        }
                                        return Padding(
                                          padding: EdgeInsets.only(
                                            top: 12,
                                            bottom:
                                                12 +
                                                MediaQuery.paddingOf(
                                                  context,
                                                ).bottom,
                                          ),
                                          child: const Center(
                                            child: SizedBox(
                                              width: 18,
                                              height: 18,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                              ),
                                            ),
                                          ),
                                        );
                                      },
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    );
                  },
                );
              },
            );
          },
        );
      },
    );
  }

  Widget _buildScaleOverlay() {
    return AnimatedOpacity(
      opacity: _isScaling ? 1 : 0,
      duration: const Duration(milliseconds: 120),
      child: IgnorePointer(
        child: Align(
          alignment: Alignment.topCenter,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.only(top: 8),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: Colors.white24),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  child: ValueListenableBuilder<double>(
                    valueListenable: _scaleController.tileExtent,
                    builder: (context, tileExtent, _) {
                      return Text(
                        '${tileExtent.round()} px tiles',
                        style: Theme.of(
                          context,
                        ).textTheme.labelMedium?.copyWith(color: Colors.white),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildQuickGridControlsPrompt() {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final fg = colorScheme.onSurface.withValues(alpha: 0.75);

    return Align(
      alignment: Alignment.bottomCenter,
      child: SafeArea(
        minimum: const EdgeInsets.only(bottom: 14),
        child: AnimatedSlide(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          offset: _showQuickGridControls ? Offset.zero : const Offset(0, 0.25),
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 160),
            opacity: _showQuickGridControls ? 1 : 0,
            child: Material(
              color: Colors.transparent,
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  color: colorScheme.surfaceContainerHighest.withValues(
                    alpha: 0.7,
                  ),
                  shape: const StadiumBorder(
                    side: BorderSide(color: Colors.white12),
                  ),
                  shadows: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.18),
                      blurRadius: 14,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: InkWell(
                  onTap: _showQuickGridControls
                      ? () async {
                          setState(() => _showQuickGridControls = false);
                          await _showGridControls(context);
                        }
                      : null,
                  onLongPress: _showQuickGridControls
                      ? () {
                          _quickGridControlsTimer?.cancel();
                          setState(() => _showQuickGridControls = false);
                        }
                      : null,
                  customBorder: const StadiumBorder(),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    child: Icon(Icons.tune_rounded, size: 18, color: fg),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showGridControls(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Grid', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 12),
                ValueListenableBuilder<double>(
                  valueListenable: _scaleController.tileExtent,
                  builder: (context, tileExtent, _) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text('Tile size: ${tileExtent.round()}'),
                        Slider(
                          value: tileExtent,
                          min: GridScaleController.minTileExtent,
                          max: GridScaleController.maxTileExtent,
                          onChanged: _scaleController.setTileExtent,
                          onChangeEnd: (value) {
                            unawaited(
                              widget.settings.setGalleryTileExtent(value),
                            );
                          },
                        ),
                      ],
                    );
                  },
                ),
                ValueListenableBuilder<double>(
                  valueListenable: _scaleController.spacing,
                  builder: (context, spacing, _) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text('Spacing: ${spacing.toStringAsFixed(1)}'),
                        Slider(
                          value: spacing,
                          min: 0,
                          max: 12,
                          onChanged: _scaleController.setSpacing,
                          onChangeEnd: (value) {
                            unawaited(widget.settings.setGallerySpacing(value));
                          },
                        ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _GridRow extends StatelessWidget {
  const _GridRow({
    required this.items,
    required this.tileExtent,
    required this.spacing,
    required this.thumbSizePx,
    required this.repository,
  });

  final List<MediaItem> items;
  final double tileExtent;
  final double spacing;
  final int thumbSizePx;
  final MediaRepository repository;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        for (var i = 0; i < items.length; i++) ...[
          if (i != 0) SizedBox(width: spacing),
          SizedBox.square(
            dimension: tileExtent,
            child: _MediaTile(
              item: items[i],
              tileExtent: tileExtent,
              repository: repository,
              thumbSizePx: thumbSizePx,
              onTap: () {
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => ViewerScreen(
                      repository: repository,
                      item: items[i],
                      heroThumbSizePx: thumbSizePx,
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ],
    );
  }
}

class _MediaTile extends StatelessWidget {
  const _MediaTile({
    required this.item,
    required this.tileExtent,
    required this.repository,
    required this.thumbSizePx,
    required this.onTap,
  });

  final MediaItem item;
  final double tileExtent;
  final MediaRepository repository;
  final int thumbSizePx;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final borderRadius = BorderRadius.circular(6);
    final overlayScale = (tileExtent / 120).clamp(0.5, 1.15);
    final inset = (8.0 * overlayScale).clamp(2.0, 8.0);
    final padding = EdgeInsets.symmetric(
      horizontal: (10.0 * overlayScale).clamp(2.0, 10.0),
      vertical: (6.0 * overlayScale).clamp(1.0, 6.0),
    );
    final badgeRadius = BorderRadius.circular(
      (12.0 * overlayScale).clamp(4.0, 12.0),
    );
    final labelStyle = Theme.of(context).textTheme.labelSmall;
    final durationStyle = labelStyle?.copyWith(
      color: Colors.white,
      fontSize: (labelStyle.fontSize ?? 12) * overlayScale,
    );
    final image = Image(
      image: item.thumbnailProvider(repository, sizePx: thumbSizePx),
      fit: BoxFit.cover,
      filterQuality: FilterQuality.low,
      gaplessPlayback: true,
      errorBuilder: (context, _, __) => const SizedBox.shrink(),
    );

    return ClipRRect(
      borderRadius: borderRadius,
      child: Material(
        color: Theme.of(
          context,
        ).colorScheme.surfaceContainerHighest.withValues(alpha: 0.25),
        child: InkWell(
          onTap: onTap,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Hero(tag: item.id, child: image),
              if (item.type == MediaItemType.video && item.duration != null)
                Positioned(
                  right: inset,
                  bottom: inset,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: math.max(0, tileExtent - inset * 2),
                    ),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.3),
                        borderRadius: badgeRadius,
                      ),
                      child: Padding(
                        padding: padding,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerRight,
                          child: Text(
                            _formatDuration(item.duration!),
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.visible,
                            style: durationStyle,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  String _formatDuration(Duration duration) {
    String twoDigits(int n) => n.toString().padLeft(2, '0');
    final hours = duration.inHours;
    final minutes = duration.inMinutes.remainder(60);
    final seconds = duration.inSeconds.remainder(60);

    if (hours > 0) {
      return '$hours:${twoDigits(minutes)}:${twoDigits(seconds)}';
    }
    return '${duration.inMinutes}:${twoDigits(seconds)}';
  }
}

class _EmptyScreen extends StatelessWidget {
  const _EmptyScreen({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.photo_outlined,
              size: 72,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(height: 16),
            Text('No photos found', style: theme.textTheme.headlineSmall),
            const SizedBox(height: 10),
            Text(
              'If you just granted permission, your library may still be indexing.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.75),
              ),
            ),
            const SizedBox(height: 18),
            FilledButton(onPressed: onRetry, child: const Text('Try again')),
          ],
        ),
      ),
    );
  }
}

class _ErrorScreen extends StatelessWidget {
  const _ErrorScreen({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.error_outline_rounded,
                    size: 64,
                    color: theme.colorScheme.error,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Something went wrong',
                    style: theme.textTheme.headlineSmall,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    message,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurface.withValues(
                        alpha: 0.75,
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  FilledButton(onPressed: onRetry, child: const Text('Retry')),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
