import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:share_plus/share_plus.dart';

import '../../media/media_item.dart';
import '../../media/media_repository.dart';
import '../../perf/perf_stats.dart';
import '../permissions/permissions_screen.dart';
import '../viewer/viewer_screen.dart';
import '../../local_settings.dart';
import 'grid_scale_controller.dart';
import 'selection_action_bar.dart';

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
  late final ValueNotifier<GalleryViewMode> _viewModeNotifier;
  final ValueNotifier<Set<String>> _selectedIdsNotifier = ValueNotifier(
    const <String>{},
  );
  final GlobalKey _shareButtonKey = GlobalKey();
  bool _selectionActionInProgress = false;

  double? _scaleStartExtent;
  int? _thumbSizePxLockedWhileScaling;
  int? _lastThumbSizePx;
  bool _isScaling = false;
  int _activePointerCount = 0;
  bool _scrollLockedForPinch = false;
  ScrollHoldController? _scrollHoldController;
  bool _showQuickGridControls = false;
  Timer? _quickGridControlsTimer;

  @override
  void initState() {
    super.initState();
    _scaleController = GridScaleController();
    _viewModeNotifier = ValueNotifier(widget.settings.galleryViewMode)
      ..addListener(_onViewModeChanged);

    final savedTileExtent = widget.settings.galleryTileExtent;
    if (savedTileExtent != null) {
      _scaleController.setTileExtent(savedTileExtent);
    }

    final savedSpacing = widget.settings.gallerySpacing;
    if (savedSpacing != null) {
      _scaleController.setSpacing(savedSpacing);
    }

    widget.repository.albumSelectionNotifier.addListener(
      _onAlbumSelectionChanged,
    );
  }

  @override
  void dispose() {
    _quickGridControlsTimer?.cancel();
    _scrollHoldController?.cancel();
    _scrollController.dispose();
    _viewModeNotifier.removeListener(_onViewModeChanged);
    _viewModeNotifier.dispose();
    _selectedIdsNotifier.dispose();
    widget.repository.albumSelectionNotifier.removeListener(
      _onAlbumSelectionChanged,
    );
    _scaleController.tileExtent.dispose();
    _scaleController.spacing.dispose();
    super.dispose();
  }

  void _onAlbumSelectionChanged() {
    _clearSelection();
    final selection = widget.repository.albumSelectionNotifier.value;
    if (selection == null) {
      unawaited(widget.settings.clearGalleryAlbumSelection());
      return;
    }

    if (selection.contains(LocalSettings.galleryAlbumAll)) {
      unawaited(widget.settings.setGalleryAlbumAll());
    } else {
      unawaited(widget.settings.setGalleryAlbumIds(selection));
    }

    if (_scrollController.hasClients) {
      unawaited(
        _scrollController.animateTo(
          0,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  void _onViewModeChanged() {
    _clearSelection();
    unawaited(widget.settings.setGalleryViewMode(_viewModeNotifier.value));
    if (_scrollController.hasClients) {
      unawaited(
        _scrollController.animateTo(
          0,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        ),
      );
    }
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

  bool get _hasSelection => _selectedIdsNotifier.value.isNotEmpty;

  void _toggleSelection(String id) {
    HapticFeedback.selectionClick();
    final current = _selectedIdsNotifier.value;
    final next = current.contains(id)
        ? (current.toSet()..remove(id))
        : (current.toSet()..add(id));
    _selectedIdsNotifier.value = Set.unmodifiable(next);
  }

  void _clearSelection() {
    if (!_hasSelection) return;
    _selectedIdsNotifier.value = const <String>{};
  }

  Rect? _sharePositionOrigin() {
    final shareContext = _shareButtonKey.currentContext;
    final renderObject = shareContext?.findRenderObject();
    if (renderObject is! RenderBox) return null;
    final origin = renderObject.localToGlobal(Offset.zero);
    return origin & renderObject.size;
  }

  Future<void> _shareSelected(BuildContext context) async {
    if (_selectionActionInProgress) return;

    final ids = _selectedIdsNotifier.value.toList(growable: false);
    if (ids.isEmpty) return;

    _selectionActionInProgress = true;
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context, rootNavigator: true);
    var dialogPushed = false;
    try {
      if (!context.mounted) return;
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (context) {
          return const Center(child: CircularProgressIndicator());
        },
      );
      dialogPushed = true;

      final shareFiles = <XFile>[];
      var missing = 0;
      for (final id in ids) {
        final file = await widget.repository.getFileForId(id);
        if (file == null) {
          missing++;
          continue;
        }
        shareFiles.add(XFile(file.path));
      }

      if (dialogPushed && navigator.canPop()) navigator.pop();
      dialogPushed = false;

      if (!context.mounted) return;
      if (shareFiles.isEmpty) {
        messenger.showSnackBar(
          const SnackBar(content: Text('Unable to access selected files.')),
        );
        return;
      }

      final origin = _sharePositionOrigin();
      await SharePlus.instance.share(
        ShareParams(files: shareFiles, sharePositionOrigin: origin),
      );

      if (missing > 0 && context.mounted) {
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              'Shared ${shareFiles.length} file(s). Skipped $missing.',
            ),
          ),
        );
      }
    } catch (e) {
      if (!context.mounted) return;
      messenger.showSnackBar(SnackBar(content: Text('Share failed: $e')));
    } finally {
      if (dialogPushed && navigator.canPop()) navigator.pop();
      _selectionActionInProgress = false;
    }
  }

  Future<void> _confirmAndDeleteSelected(BuildContext context) async {
    if (_selectionActionInProgress) return;

    final ids = _selectedIdsNotifier.value.toList(growable: false);
    if (ids.isEmpty) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) {
        final count = ids.length;
        return AlertDialog(
          title: const Text('Delete'),
          content: Text(
            count == 1
                ? 'Delete this item from your library?'
                : 'Delete $count items from your library?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(true),
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.error,
              ),
              child: const Text('Delete'),
            ),
          ],
        );
      },
    );
    if (confirmed != true) return;
    if (!context.mounted) return;

    _selectionActionInProgress = true;
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context, rootNavigator: true);
    var dialogPushed = false;
    try {
      if (!context.mounted) return;
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (context) {
          return const Center(child: CircularProgressIndicator());
        },
      );
      dialogPushed = true;

      final deleted = await widget.repository.deleteByIds(ids);

      if (dialogPushed && navigator.canPop()) navigator.pop();
      dialogPushed = false;

      if (!context.mounted) return;
      if (deleted.isEmpty) return;

      final nextSelected = _selectedIdsNotifier.value.toSet()
        ..removeAll(deleted);
      _selectedIdsNotifier.value = Set.unmodifiable(nextSelected);

      messenger.showSnackBar(
        SnackBar(
          content: Text(
            deleted.length == 1
                ? 'Deleted 1 item.'
                : 'Deleted ${deleted.length} items.',
          ),
        ),
      );
      unawaited(widget.repository.refresh());
    } catch (e) {
      if (!context.mounted) return;
      messenger.showSnackBar(SnackBar(content: Text('Delete failed: $e')));
    } finally {
      if (dialogPushed && navigator.canPop()) navigator.pop();
      _selectionActionInProgress = false;
    }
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

            return ValueListenableBuilder<Set<String>>(
              valueListenable: _selectedIdsNotifier,
              builder: (context, selectedIds, child) {
                return PopScope(
                  canPop: selectedIds.isEmpty,
                  onPopInvokedWithResult: (didPop, _) {
                    if (didPop) return;
                    if (selectedIds.isNotEmpty) _clearSelection();
                  },
                  child: child!,
                );
              },
              child: Scaffold(
                appBar: AppBar(
                  centerTitle: true,
                  title: _AlbumPickerAppBarTitle(
                    repository: widget.repository,
                    perfStats: widget.perfStats,
                    onPickAlbum: () => _showAlbumPicker(context),
                  ),
                ),
                body: Stack(
                  children: [
                    _buildGrid(),
                    _buildScaleOverlay(),
                    ValueListenableBuilder<Set<String>>(
                      valueListenable: _selectedIdsNotifier,
                      builder: (context, selectedIds, _) {
                        if (selectedIds.isNotEmpty) {
                          return const SizedBox.shrink();
                        }
                        return _buildQuickGridControlsPrompt();
                      },
                    ),
                  ],
                ),
                bottomNavigationBar: ValueListenableBuilder<Set<String>>(
                  valueListenable: _selectedIdsNotifier,
                  builder: (context, selectedIds, _) {
                    return AnimatedSwitcher(
                      duration: const Duration(milliseconds: 220),
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeInCubic,
                      transitionBuilder: (child, animation) {
                        final slide =
                            Tween<Offset>(
                              begin: const Offset(0, 0.2),
                              end: Offset.zero,
                            ).animate(
                              CurvedAnimation(
                                parent: animation,
                                curve: Curves.easeOutCubic,
                              ),
                            );
                        return SlideTransition(
                          position: slide,
                          child: FadeTransition(
                            opacity: animation,
                            child: child,
                          ),
                        );
                      },
                      child: selectedIds.isEmpty
                          ? const SizedBox.shrink(key: ValueKey('empty'))
                          : GallerySelectionActionBar(
                              key: const ValueKey('bar'),
                              selectedCount: selectedIds.length,
                              shareButtonKey: _shareButtonKey,
                              onCancel: _clearSelection,
                              onShare: () => _shareSelected(context),
                              onDelete: () =>
                                  _confirmAndDeleteSelected(context),
                            ),
                    );
                  },
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _showAlbumPicker(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) {
        final theme = Theme.of(context);
        final selectedColor = theme.colorScheme.primary;
        final surface = theme.colorScheme.surfaceContainerHigh;

        return SafeArea(
          child: ValueListenableBuilder<Set<String>?>(
            valueListenable: widget.repository.albumSelectionNotifier,
            builder: (context, selection, _) {
              final selectionSet = selection ?? {LocalSettings.galleryAlbumAll};
              final isAllSelected = selectionSet.contains(
                LocalSettings.galleryAlbumAll,
              );
              final albums = widget.repository.albumsNotifier.value;

              void applySelection(Set<String> next) {
                if (next.isEmpty ||
                    next.contains(LocalSettings.galleryAlbumAll)) {
                  unawaited(widget.repository.selectAlbumAll());
                } else {
                  unawaited(widget.repository.setAlbumSelection(next));
                }
              }

              void toggleAlbum(String id) {
                final next =
                    selectionSet.contains(LocalSettings.galleryAlbumAll)
                    ? <String>{}
                    : selectionSet.toSet();
                if (next.contains(id)) {
                  next.remove(id);
                } else {
                  next.add(id);
                }
                applySelection(
                  next.isEmpty ? {LocalSettings.galleryAlbumAll} : next,
                );
              }

              return Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 18),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Choose albums',
                                style: theme.textTheme.titleLarge,
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'Pick multiple albums or show everything.',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurface.withValues(
                                    alpha: 0.7,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (!isAllSelected)
                          TextButton(
                            onPressed: () =>
                                applySelection({LocalSettings.galleryAlbumAll}),
                            style: TextButton.styleFrom(
                              foregroundColor: theme.colorScheme.onSurface
                                  .withValues(alpha: 0.55),
                            ),
                            child: const Text('Clear'),
                          ),
                        IconButton(
                          onPressed: () => Navigator.of(context).pop(),
                          icon: Icon(Icons.check_rounded, color: selectedColor),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    ValueListenableBuilder<GalleryViewMode>(
                      valueListenable: _viewModeNotifier,
                      builder: (context, viewMode, _) {
                        return _GalleryViewModePicker(
                          viewMode: viewMode,
                          surface: surface,
                          selectedColor: selectedColor,
                          onChanged: (next) => _viewModeNotifier.value = next,
                        );
                      },
                    ),
                    const SizedBox(height: 12),
                    _AlbumPickerListTile(
                      label: 'All photos',
                      selected: isAllSelected,
                      surface: surface,
                      selectedColor: selectedColor,
                      onTap: () =>
                          applySelection({LocalSettings.galleryAlbumAll}),
                    ),
                    const SizedBox(height: 8),
                    if (albums.isNotEmpty)
                      Flexible(
                        child: SingleChildScrollView(
                          child: Builder(
                            builder: (context) {
                              final selectedAlbums = <GalleryAlbum>[];
                              final unselectedAlbums = <GalleryAlbum>[];
                              for (final album in albums) {
                                if (selectionSet.contains(album.id)) {
                                  selectedAlbums.add(album);
                                } else {
                                  unselectedAlbums.add(album);
                                }
                              }

                              unselectedAlbums.sort(
                                (a, b) => a.name.toLowerCase().compareTo(
                                  b.name.toLowerCase(),
                                ),
                              );

                              List<Widget> buildTiles(List<GalleryAlbum> list) {
                                return [
                                  for (final album in list)
                                    Padding(
                                      padding: const EdgeInsets.only(bottom: 8),
                                      child: _AlbumPickerListTile(
                                        label: album.name,
                                        selected: selectionSet.contains(
                                          album.id,
                                        ),
                                        surface: surface,
                                        selectedColor: selectedColor,
                                        onTap: () => toggleAlbum(album.id),
                                      ),
                                    ),
                                ];
                              }

                              return Column(
                                children: [
                                  if (selectedAlbums.isNotEmpty) ...[
                                    const SizedBox(height: 4),
                                    ...buildTiles(selectedAlbums),
                                    if (unselectedAlbums.isNotEmpty)
                                      const SizedBox(height: 4),
                                  ],
                                  ...buildTiles(unselectedAlbums),
                                ],
                              );
                            },
                          ),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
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

            return ValueListenableBuilder<GalleryViewMode>(
              valueListenable: _viewModeNotifier,
              builder: (context, viewMode, _) {
                final groups = viewMode == GalleryViewMode.continuous
                    ? const <_GalleryGroup>[]
                    : _buildGalleryGroups(items, viewMode, now: DateTime.now());
                final groupedLayoutCache =
                    viewMode == GalleryViewMode.continuous
                    ? null
                    : _GalleryGroupedLayoutCache(groups);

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
                              ((contentWidth + spacing) /
                                      (tileExtent + spacing))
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
                            final rowCount =
                                (items.length / clampedCrossAxisCount).ceil();
                            final groupedLayout =
                                viewMode == GalleryViewMode.continuous
                                ? null
                                : groupedLayoutCache!.layoutFor(
                                    clampedCrossAxisCount,
                                  );
                            final headerExtent =
                                viewMode == GalleryViewMode.continuous
                                ? 0.0
                                : _GalleryGroupHeader.extentFor(context);

                            final devicePixelRatio =
                                MediaQuery.devicePixelRatioOf(context);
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
                            final computedThumbSizePxClamped =
                                computedThumbSizePx.clamp(64, 512);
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
                                    final end =
                                        _scaleController.tileExtent.value;
                                    final didChange =
                                        start != null &&
                                        (end - start).abs() >= 1;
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
                                          math
                                              .pow(details.scale, 1.35)
                                              .toDouble(),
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
                                        sliver:
                                            viewMode ==
                                                GalleryViewMode.continuous
                                            ? SliverFixedExtentList(
                                                itemExtent: rowExtent,
                                                delegate: SliverChildBuilderDelegate(
                                                  (context, rowIndex) {
                                                    final startIndex =
                                                        rowIndex *
                                                        clampedCrossAxisCount;
                                                    final endIndex = math.min(
                                                      startIndex +
                                                          clampedCrossAxisCount,
                                                      items.length,
                                                    );
                                                    final count =
                                                        endIndex - startIndex;

                                                    return Padding(
                                                      padding: EdgeInsets.only(
                                                        bottom: spacing,
                                                      ),
                                                      child: SizedBox(
                                                        height:
                                                            fittedTileExtent,
                                                        child: _GridRow(
                                                          items: items,
                                                          startIndex:
                                                              startIndex,
                                                          count: count,
                                                          tileExtent:
                                                              fittedTileExtent,
                                                          spacing: spacing,
                                                          thumbSizePx:
                                                              thumbSizePx,
                                                          repository:
                                                              widget.repository,
                                                          selectedIdsListenable:
                                                              _selectedIdsNotifier,
                                                          onToggleSelection:
                                                              _toggleSelection,
                                                        ),
                                                      ),
                                                    );
                                                  },
                                                  childCount: rowCount,
                                                  addAutomaticKeepAlives: false,
                                                  addRepaintBoundaries: false,
                                                ),
                                              )
                                            : SliverVariedExtentList.builder(
                                                itemCount:
                                                    groupedLayout!.childCount,
                                                addAutomaticKeepAlives: false,
                                                addRepaintBoundaries: false,
                                                itemExtentBuilder: (index, _) {
                                                  if (index < 0 ||
                                                      index >=
                                                          groupedLayout
                                                              .childCount) {
                                                    return null;
                                                  }
                                                  return groupedLayout
                                                          .isHeaderElementIndex(
                                                            index,
                                                          )
                                                      ? headerExtent
                                                      : rowExtent;
                                                },
                                                itemBuilder: (context, elementIndex) {
                                                  final groupIndex =
                                                      groupedLayout
                                                          .groupIndexFor(
                                                            elementIndex,
                                                          );
                                                  final group =
                                                      groups[groupIndex];
                                                  final groupStartElement =
                                                      groupedLayout
                                                          .groupStartElementIndex[groupIndex];
                                                  final local =
                                                      elementIndex -
                                                      groupStartElement;
                                                  if (local == 0) {
                                                    return _GalleryGroupHeader(
                                                      title: group.header,
                                                    );
                                                  }

                                                  final rowIndexInGroup =
                                                      local - 1;
                                                  final startIndex =
                                                      group.startIndex +
                                                      rowIndexInGroup *
                                                          clampedCrossAxisCount;
                                                  final remaining =
                                                      group.count -
                                                      rowIndexInGroup *
                                                          clampedCrossAxisCount;
                                                  final count = math.min(
                                                    clampedCrossAxisCount,
                                                    remaining,
                                                  );

                                                  return Padding(
                                                    padding: EdgeInsets.only(
                                                      bottom: spacing,
                                                    ),
                                                    child: SizedBox(
                                                      height: fittedTileExtent,
                                                      child: _GridRow(
                                                        items: items,
                                                        startIndex: startIndex,
                                                        count: count,
                                                        tileExtent:
                                                            fittedTileExtent,
                                                        spacing: spacing,
                                                        thumbSizePx:
                                                            thumbSizePx,
                                                        repository:
                                                            widget.repository,
                                                        selectedIdsListenable:
                                                            _selectedIdsNotifier,
                                                        onToggleSelection:
                                                            _toggleSelection,
                                                      ),
                                                    ),
                                                  );
                                                },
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
                                                  child:
                                                      CircularProgressIndicator(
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

class _GalleryGroup {
  const _GalleryGroup({
    required this.startIndex,
    required this.count,
    required this.header,
  });

  final int startIndex;
  final int count;
  final String header;
}

class _GalleryGroupedLayoutCache {
  _GalleryGroupedLayoutCache(this.groups);

  final List<_GalleryGroup> groups;
  final _cache = <int, _GalleryGroupedLayout>{};

  _GalleryGroupedLayout layoutFor(int crossAxisCount) {
    return _cache.putIfAbsent(
      crossAxisCount,
      () =>
          _GalleryGroupedLayout(groups: groups, crossAxisCount: crossAxisCount),
    );
  }
}

class _GalleryGroupedLayout {
  _GalleryGroupedLayout({required this.groups, required this.crossAxisCount}) {
    final starts = <int>[];
    var cursor = 0;
    for (final group in groups) {
      starts.add(cursor);
      final rows = (group.count + crossAxisCount - 1) ~/ crossAxisCount;
      cursor += 1 + rows;
    }
    groupStartElementIndex = starts;
    childCount = cursor;
  }

  final List<_GalleryGroup> groups;
  final int crossAxisCount;
  late final List<int> groupStartElementIndex;
  late final int childCount;

  int groupIndexFor(int elementIndex) {
    final starts = groupStartElementIndex;
    var low = 0;
    var high = starts.length;
    while (low < high) {
      final mid = (low + high) >> 1;
      if (starts[mid] <= elementIndex) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return math.max(0, low - 1);
  }

  bool isHeaderElementIndex(int elementIndex) {
    final groupIndex = groupIndexFor(elementIndex);
    return groupStartElementIndex[groupIndex] == elementIndex;
  }
}

class _GalleryGroupHeader extends StatelessWidget {
  const _GalleryGroupHeader({required this.title});

  final String title;

  static const double _topPadding = 14;
  static const double _bottomPadding = 10;

  static double extentFor(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.labelLarge;
    final fontSize = style?.fontSize ?? 14;
    final height = style?.height ?? 1.2;
    final textScaler = MediaQuery.textScalerOf(context);
    final scaledFontSize = textScaler.scale(fontSize);
    final textHeight = scaledFontSize * height;
    final extent = textHeight + _topPadding + _bottomPadding;
    return extent.clamp(40.0, 84.0).ceilToDouble();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fg = theme.colorScheme.onSurface.withValues(alpha: 0.62);

    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(2, _topPadding, 2, _bottomPadding),
        child: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.labelLarge?.copyWith(
            color: fg,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.2,
          ),
        ),
      ),
    );
  }
}

List<_GalleryGroup> _buildGalleryGroups(
  List<MediaItem> items,
  GalleryViewMode viewMode, {
  required DateTime now,
}) {
  if (viewMode == GalleryViewMode.continuous) return const [];
  if (items.isEmpty) return const [];

  final today = DateTime(now.year, now.month, now.day);
  final yesterday = today.subtract(const Duration(days: 1));
  final thisWeekStart = _startOfWeek(today);
  final lastWeekStart = thisWeekStart.subtract(const Duration(days: 7));
  final thisMonthStart = DateTime(today.year, today.month, 1);

  final groups = <_GalleryGroup>[];

  int? currentKey;
  DateTime? currentAnchor;
  var groupStart = 0;

  for (var i = 0; i < items.length; i++) {
    final date = _dateOnly(items[i].creationDate);
    final anchor = switch (viewMode) {
      GalleryViewMode.day => date,
      GalleryViewMode.week => _startOfWeek(date),
      GalleryViewMode.month => DateTime(date.year, date.month, 1),
      GalleryViewMode.continuous => date,
    };
    final key = _groupKey(anchor, viewMode);

    if (currentKey == null) {
      currentKey = key;
      currentAnchor = anchor;
      groupStart = i;
      continue;
    }

    if (key != currentKey) {
      groups.add(
        _GalleryGroup(
          startIndex: groupStart,
          count: i - groupStart,
          header: _headerForAnchor(
            viewMode,
            currentAnchor!,
            today: today,
            yesterday: yesterday,
            thisWeekStart: thisWeekStart,
            lastWeekStart: lastWeekStart,
            thisMonthStart: thisMonthStart,
          ),
        ),
      );
      currentKey = key;
      currentAnchor = anchor;
      groupStart = i;
    }
  }

  final tailCount = items.length - groupStart;
  if (tailCount > 0) {
    groups.add(
      _GalleryGroup(
        startIndex: groupStart,
        count: tailCount,
        header: _headerForAnchor(
          viewMode,
          currentAnchor ?? _dateOnly(items[groupStart].creationDate),
          today: today,
          yesterday: yesterday,
          thisWeekStart: thisWeekStart,
          lastWeekStart: lastWeekStart,
          thisMonthStart: thisMonthStart,
        ),
      ),
    );
  }

  return groups;
}

int _groupKey(DateTime anchor, GalleryViewMode viewMode) {
  return switch (viewMode) {
    GalleryViewMode.day => _dayKey(anchor),
    GalleryViewMode.week => _dayKey(anchor),
    GalleryViewMode.month => _monthKey(anchor),
    GalleryViewMode.continuous => 0,
  };
}

int _dayKey(DateTime date) =>
    (date.year * 10000) + (date.month * 100) + date.day;

int _monthKey(DateTime date) => (date.year * 100) + date.month;

DateTime _dateOnly(DateTime dateTime) =>
    DateTime(dateTime.year, dateTime.month, dateTime.day);

DateTime _startOfWeek(DateTime date) {
  final day = _dateOnly(date);
  final diff = (day.weekday - DateTime.monday) % 7;
  return day.subtract(Duration(days: diff));
}

bool _sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

const _weekdayAbbrev = <String>[
  'Mon',
  'Tue',
  'Wed',
  'Thu',
  'Fri',
  'Sat',
  'Sun',
];

const _monthAbbrev = <String>[
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

String _weekday3(DateTime date) => _weekdayAbbrev[date.weekday - 1];

String _month3(DateTime date) => _monthAbbrev[date.month - 1];

String _headerForAnchor(
  GalleryViewMode viewMode,
  DateTime anchor, {
  required DateTime today,
  required DateTime yesterday,
  required DateTime thisWeekStart,
  required DateTime lastWeekStart,
  required DateTime thisMonthStart,
}) {
  switch (viewMode) {
    case GalleryViewMode.day:
      if (_sameDay(anchor, today)) return 'Today';
      if (_sameDay(anchor, yesterday)) return 'Yesterday';
      return _formatDayHeader(anchor, currentYear: today.year);
    case GalleryViewMode.week:
      if (_sameDay(anchor, thisWeekStart)) return 'This week';
      if (_sameDay(anchor, lastWeekStart)) return 'Last week';
      return _formatDayHeader(anchor, currentYear: today.year);
    case GalleryViewMode.month:
      if (anchor.year == thisMonthStart.year &&
          anchor.month == thisMonthStart.month) {
        return 'This month';
      }
      return _formatMonthHeader(anchor, currentYear: today.year);
    case GalleryViewMode.continuous:
      return '';
  }
}

String _formatDayHeader(DateTime date, {required int currentYear}) {
  final dow = _weekday3(date);
  final mon = _month3(date);
  if (date.year != currentYear) {
    return '$dow, ${date.day} $mon ${date.year}';
  }
  return '$dow, ${date.day} $mon';
}

String _formatMonthHeader(DateTime monthStart, {required int currentYear}) {
  final mon = _month3(monthStart);
  if (monthStart.year != currentYear) {
    return '$mon ${monthStart.year}';
  }
  return mon;
}

class _GridRow extends StatelessWidget {
  const _GridRow({
    required this.items,
    required this.startIndex,
    required this.count,
    required this.tileExtent,
    required this.spacing,
    required this.thumbSizePx,
    required this.repository,
    required this.selectedIdsListenable,
    required this.onToggleSelection,
  });

  final List<MediaItem> items;
  final int startIndex;
  final int count;
  final double tileExtent;
  final double spacing;
  final int thumbSizePx;
  final MediaRepository repository;
  final ValueListenable<Set<String>> selectedIdsListenable;
  final ValueChanged<String> onToggleSelection;

  @override
  Widget build(BuildContext context) {
    final children = <Widget>[];
    for (var i = 0; i < count; i++) {
      if (i != 0) children.add(SizedBox(width: spacing));
      final item = items[startIndex + i];
      children.add(
        SizedBox.square(
          dimension: tileExtent,
          child: _MediaTile(
            item: item,
            tileExtent: tileExtent,
            repository: repository,
            thumbSizePx: thumbSizePx,
            selectedIdsListenable: selectedIdsListenable,
            onToggleSelection: () => onToggleSelection(item.id),
            onOpen: () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => ViewerScreen(
                    repository: repository,
                    item: item,
                    heroThumbSizePx: thumbSizePx,
                  ),
                ),
              );
            },
          ),
        ),
      );
    }

    return Row(children: children);
  }
}

class _MediaTile extends StatelessWidget {
  const _MediaTile({
    required this.item,
    required this.tileExtent,
    required this.repository,
    required this.thumbSizePx,
    required this.selectedIdsListenable,
    required this.onToggleSelection,
    required this.onOpen,
  });

  final MediaItem item;
  final double tileExtent;
  final MediaRepository repository;
  final int thumbSizePx;
  final ValueListenable<Set<String>> selectedIdsListenable;
  final VoidCallback onToggleSelection;
  final VoidCallback onOpen;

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

    final content = Stack(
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
    );

    return ValueListenableBuilder<Set<String>>(
      valueListenable: selectedIdsListenable,
      builder: (context, selectedIds, _) {
        final inSelectionMode = selectedIds.isNotEmpty;
        final isSelected = selectedIds.contains(item.id);

        return ClipRRect(
          borderRadius: borderRadius,
          child: Material(
            color: Theme.of(
              context,
            ).colorScheme.surfaceContainerHighest.withValues(alpha: 0.25),
            child: InkWell(
              onTap: () {
                if (inSelectionMode) {
                  onToggleSelection();
                } else {
                  onOpen();
                }
              },
              onLongPress: () {
                if (inSelectionMode) {
                  onOpen();
                } else {
                  onToggleSelection();
                }
              },
              child: Stack(
                fit: StackFit.expand,
                children: [
                  content,
                  if (isSelected) ...[
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        color: Color.fromARGB(102, 0, 0, 0),
                      ),
                    ),
                    const Positioned(
                      right: 4,
                      top: 4,
                      child: Icon(
                        Icons.check_circle_rounded,
                        size: 20,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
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

class _AlbumPickerAppBarTitle extends StatelessWidget {
  const _AlbumPickerAppBarTitle({
    required this.repository,
    required this.perfStats,
    required this.onPickAlbum,
  });

  final MediaRepository repository;
  final PerfStats perfStats;
  final VoidCallback onPickAlbum;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Set<String>?>(
      valueListenable: repository.albumSelectionNotifier,
      builder: (context, selection, _) {
        return ValueListenableBuilder<List<GalleryAlbum>>(
          valueListenable: repository.albumsNotifier,
          builder: (context, albums, _) {
            final title = _titleForSelection(selection, albums);
            return _AppBarTitleButton(
              title: title,
              onTap: onPickAlbum,
              onLongPress: perfStats.toggleOverlay,
            );
          },
        );
      },
    );
  }

  String _titleForSelection(Set<String>? selection, List<GalleryAlbum> albums) {
    if (selection == null ||
        selection.contains(LocalSettings.galleryAlbumAll)) {
      return 'All photos';
    }

    if (selection.length == 1) {
      final only = selection.first;
      for (final album in albums) {
        if (album.id == only) return album.name;
      }
      return 'All photos';
    }

    return '${selection.length} albums';
  }
}

class _AppBarTitleButton extends StatelessWidget {
  const _AppBarTitleButton({
    required this.title,
    required this.onTap,
    required this.onLongPress,
  });

  final String title;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final iconColor = colorScheme.onSurface.withValues(alpha: 0.75);
    final titleStyle = theme.textTheme.titleLarge?.copyWith(
      fontWeight: FontWeight.w600,
    );

    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: titleStyle,
              ),
              const SizedBox(width: 4),
              Icon(Icons.expand_more_rounded, size: 20, color: iconColor),
            ],
          ),
        ),
      ),
    );
  }
}

class _AlbumPickerListTile extends StatelessWidget {
  const _AlbumPickerListTile({
    required this.label,
    required this.selected,
    required this.surface,
    required this.selectedColor,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final Color surface;
  final Color selectedColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final foreground = theme.colorScheme.onSurface;

    return Material(
      color: surface,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          child: Row(
            children: [
              Icon(
                selected
                    ? Icons.check_box_rounded
                    : Icons.check_box_outline_blank_rounded,
                color: selected
                    ? selectedColor
                    : foreground.withValues(alpha: 0.6),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                Icons.chevron_right_rounded,
                color: foreground.withValues(alpha: 0.35),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GalleryViewModePicker extends StatelessWidget {
  const _GalleryViewModePicker({
    required this.viewMode,
    required this.surface,
    required this.selectedColor,
    required this.onChanged,
  });

  final GalleryViewMode viewMode;
  final Color surface;
  final Color selectedColor;
  final ValueChanged<GalleryViewMode> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final labelColor = theme.colorScheme.onSurface.withValues(alpha: 0.7);

    return Material(
      color: surface,
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'View',
              style: theme.textTheme.labelLarge?.copyWith(
                color: labelColor,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _chip(context, GalleryViewMode.continuous, 'Continuous'),
                _chip(context, GalleryViewMode.day, 'Day'),
                _chip(context, GalleryViewMode.week, 'Week'),
                _chip(context, GalleryViewMode.month, 'Month'),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _chip(BuildContext context, GalleryViewMode mode, String label) {
    final theme = Theme.of(context);
    final isSelected = viewMode == mode;
    final fg = theme.colorScheme.onSurface.withValues(alpha: 0.85);
    final selectedBg = selectedColor.withValues(alpha: 0.14);
    final selectedFg = selectedColor;

    return ChoiceChip(
      label: Text(label),
      selected: isSelected,
      onSelected: (selected) {
        if (selected) onChanged(mode);
      },
      showCheckmark: false,
      visualDensity: VisualDensity.compact,
      selectedColor: selectedBg,
      labelStyle: theme.textTheme.labelMedium?.copyWith(
        color: isSelected ? selectedFg : fg,
        fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
      ),
    );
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
