import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:photo_manager/photo_manager.dart';

import '../../media/media_item.dart';
import '../../media/media_repository.dart';
import '../../perf/perf_stats.dart';
import '../permissions/permissions_screen.dart';
import '../viewer/viewer_screen.dart';
import 'grid_scale_controller.dart';

class GalleryScreen extends StatefulWidget {
  const GalleryScreen({
    super.key,
    required this.repository,
    required this.perfStats,
  });

  final MediaRepository repository;
  final PerfStats perfStats;

  @override
  State<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryScreenState extends State<GalleryScreen> {
  late final GridScaleController _scaleController;
  final _scrollController = ScrollController();

  double? _scaleStartExtent;
  bool _isScaling = false;

  @override
  void initState() {
    super.initState();
    _scaleController = GridScaleController();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _scaleController.tileExtent.dispose();
    _scaleController.spacing.dispose();
    super.dispose();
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
                title: ValueListenableBuilder<List<MediaItem>>(
                  valueListenable: widget.repository.itemsNotifier,
                  builder: (context, items, _) {
                    final total = widget.repository.totalAssetCount;
                    final subtitle = total > 0
                        ? '${items.length} / $total'
                        : '${items.length}';
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('Local Gallery'),
                        Text(
                          subtitle,
                          style: Theme.of(context).textTheme.labelSmall
                              ?.copyWith(
                                color: Theme.of(
                                  context,
                                ).colorScheme.onSurface.withValues(alpha: 0.7),
                              ),
                        ),
                      ],
                    );
                  },
                ),
                actions: [
                  IconButton(
                    tooltip: 'Grid size',
                    icon: const Icon(Icons.grid_view_rounded),
                    onPressed: () => _showGridControls(context),
                  ),
                  IconButton(
                    tooltip: 'Performance overlay',
                    icon: const Icon(Icons.speed_rounded),
                    onPressed: widget.perfStats.toggleOverlay,
                  ),
                  IconButton(
                    tooltip: 'Refresh',
                    icon: const Icon(Icons.refresh_rounded),
                    onPressed: widget.repository.requestPermissionAgain,
                  ),
                ],
              ),
              body: Stack(children: [_buildGrid(), _buildScaleOverlay()]),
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

                        final fittedTileExtent =
                            (contentWidth - spacing * (crossAxisCount - 1)) /
                            crossAxisCount;

                        final rowExtent = fittedTileExtent + spacing;
                        final rowCount = (items.length / crossAxisCount).ceil();

                        final devicePixelRatio = MediaQuery.devicePixelRatioOf(
                          context,
                        );
                        final thumbSizePx = (tileExtent * devicePixelRatio)
                            .round()
                            .clamp(64, 512);

                        return NotificationListener<ScrollNotification>(
                          onNotification: (notification) {
                            if (notification.metrics.extentAfter <
                                rowExtent * 12) {
                              widget.repository.loadMore();
                            }
                            return false;
                          },
                          child: GestureDetector(
                            onScaleStart: (details) {
                              if (details.pointerCount < 2) return;
                              _scaleStartExtent =
                                  _scaleController.tileExtent.value;
                              setState(() => _isScaling = true);
                            },
                            onScaleEnd: (_) {
                              _scaleStartExtent = null;
                              setState(() => _isScaling = false);
                            },
                            onScaleUpdate: (details) {
                              if (details.pointerCount < 2) return;
                              final start = _scaleStartExtent;
                              if (start == null) return;
                              _scaleController.setTileExtent(
                                start * details.scale,
                              );
                            },
                            child: CustomScrollView(
                              controller: _scrollController,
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
                                            rowIndex * crossAxisCount;
                                        final endIndex = math.min(
                                          startIndex + crossAxisCount,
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
                                    valueListenable:
                                        widget.repository.isLoadingMoreNotifier,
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
                    builder: (_) =>
                        ViewerScreen(repository: repository, item: items[i]),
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
    final inset = (tileExtent * 0.033).clamp(3.0, 8.0);
    final padding = EdgeInsets.symmetric(
      horizontal: (tileExtent * 0.05).clamp(4.0, 10.0),
      vertical: (tileExtent * 0.025).clamp(2.0, 6.0),
    );
    final badgeRadius = BorderRadius.circular(
      (tileExtent * 0.1).clamp(6.0, 12.0),
    );
    final labelStyle = Theme.of(context).textTheme.labelSmall;
    final durationStyle = labelStyle?.copyWith(
      color: Colors.white,
      fontSize:
          (labelStyle.fontSize ?? 12) * (tileExtent / 120).clamp(0.9, 1.15),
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
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.3),
                      borderRadius: badgeRadius,
                    ),
                    child: Padding(
                      padding: padding,
                      child: Text(
                        _formatDuration(item.duration!),
                        style: durationStyle,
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
