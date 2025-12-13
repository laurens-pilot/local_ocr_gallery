import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:photo_view/photo_view.dart';

import '../../media/media_item.dart';
import '../../media/media_repository.dart';

Future<void> showViewerFileInfoSheet({
  required BuildContext context,
  required MediaRepository repository,
  required MediaItem item,
  required ImageProvider thumbnail,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.55),
    builder: (context) {
      return _ViewerFileInfoSheet(
        repository: repository,
        item: item,
        thumbnail: thumbnail,
      );
    },
  );
}

class ViewerFileInfoSwipeWrapper extends StatefulWidget {
  const ViewerFileInfoSwipeWrapper({
    super.key,
    required this.controller,
    required this.repository,
    required this.item,
    required this.thumbnail,
    required this.child,
  });

  final PhotoViewController controller;
  final MediaRepository repository;
  final MediaItem item;
  final ImageProvider thumbnail;
  final Widget child;

  @override
  State<ViewerFileInfoSwipeWrapper> createState() =>
      _ViewerFileInfoSwipeWrapperState();
}

class _ViewerFileInfoSwipeWrapperState
    extends State<ViewerFileInfoSwipeWrapper> {
  StreamSubscription<PhotoViewControllerValue>? _controllerSub;
  double? _baseScale;
  double? _currentScale;

  int? _activePointer;
  Offset? _downPosition;
  Offset? _lastPosition;
  Duration? _downTimestamp;
  bool _multiTouch = false;
  bool _sheetOpen = false;

  bool get _isZoomed {
    final base = _baseScale;
    final current = _currentScale;
    if (base == null || current == null) return false;
    return (current - base).abs() > 0.02;
  }

  @override
  void initState() {
    super.initState();
    _controllerSub = widget.controller.outputStateStream.listen((value) {
      final scale = value.scale;
      if (scale == null) return;
      _baseScale ??= scale;
      _currentScale = scale;
    });
  }

  @override
  void didUpdateWidget(covariant ViewerFileInfoSwipeWrapper oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller == widget.controller) return;
    _controllerSub?.cancel();
    _baseScale = null;
    _currentScale = null;
    _controllerSub = widget.controller.outputStateStream.listen((value) {
      final scale = value.scale;
      if (scale == null) return;
      _baseScale ??= scale;
      _currentScale = scale;
    });
  }

  @override
  void dispose() {
    unawaited(_controllerSub?.cancel());
    super.dispose();
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (_activePointer != null) {
      _multiTouch = true;
      return;
    }
    _multiTouch = false;
    _activePointer = event.pointer;
    _downPosition = event.position;
    _lastPosition = event.position;
    _downTimestamp = event.timeStamp;
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (_activePointer != event.pointer) return;
    _lastPosition = event.position;
  }

  void _handlePointerCancel(PointerCancelEvent event) {
    if (_activePointer != event.pointer) return;
    _resetPointerTracking();
  }

  void _handlePointerUp(PointerUpEvent event) {
    if (_activePointer != event.pointer) return;

    final start = _downPosition;
    final end = _lastPosition;
    final startStamp = _downTimestamp;
    _resetPointerTracking();

    if (_multiTouch) return;
    if (_sheetOpen) return;
    if (_isZoomed) return;
    if (start == null || end == null || startStamp == null) return;

    final delta = end - start;
    final elapsedMs = (event.timeStamp - startStamp).inMilliseconds;
    if (elapsedMs <= 0) return;

    final velocityY = delta.dy / (elapsedMs / 1000.0);
    final swipedUp = delta.dy < -72 && velocityY < -300;
    final mostlyVertical = delta.dx.abs() < 90;
    if (!swipedUp || !mostlyVertical) return;

    unawaited(_openSheet());
  }

  void _resetPointerTracking() {
    _activePointer = null;
    _downPosition = null;
    _lastPosition = null;
    _downTimestamp = null;
    _multiTouch = false;
  }

  Future<void> _openSheet() async {
    if (_sheetOpen) return;
    _sheetOpen = true;
    try {
      await showViewerFileInfoSheet(
        context: context,
        repository: widget.repository,
        item: widget.item,
        thumbnail: widget.thumbnail,
      );
    } finally {
      _sheetOpen = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _handlePointerDown,
      onPointerMove: _handlePointerMove,
      onPointerUp: _handlePointerUp,
      onPointerCancel: _handlePointerCancel,
      child: widget.child,
    );
  }
}

class _ViewerFileInfoSheet extends StatefulWidget {
  const _ViewerFileInfoSheet({
    required this.repository,
    required this.item,
    required this.thumbnail,
  });

  final MediaRepository repository;
  final MediaItem item;
  final ImageProvider thumbnail;

  @override
  State<_ViewerFileInfoSheet> createState() => _ViewerFileInfoSheetState();
}

class _ViewerFileInfoSheetState extends State<_ViewerFileInfoSheet> {
  late final Future<_FileInfoData> _future = _load();

  Future<_FileInfoData> _load() async {
    AssetEntity? entity;
    try {
      entity = await widget.repository.getEntity(widget.item.id);
    } catch (_) {
      entity = null;
    }

    String? title;
    if (entity != null) {
      try {
        title = entity.title ?? await entity.titleAsync;
      } catch (_) {
        title = entity.title;
      }
    }

    File? file;
    if (entity != null) {
      try {
        file = await entity.file.timeout(const Duration(seconds: 12));
      } catch (_) {
        file = null;
      }

      if (file == null) {
        try {
          file = await entity.originFile.timeout(const Duration(seconds: 12));
        } catch (_) {
          file = null;
        }
      }
    }

    int? fileSizeBytes;
    if (file != null) {
      try {
        fileSizeBytes = await file.length();
      } catch (_) {
        fileSizeBytes = null;
      }
    }

    final nameFromPath = file == null ? null : _basename(file.path);
    final displayName =
        _nullIfEmpty(title) ??
        _nullIfEmpty(nameFromPath) ??
        (widget.item.type == MediaItemType.photo ? 'Photo' : 'Video');

    final format = _inferFormat(
      fileName: displayName,
      mimeType: entity?.mimeType,
    );
    final dimensions = _formatDimensions(
      width: widget.item.width,
      height: widget.item.height,
    );

    final createdAt = entity?.createDateTime ?? widget.item.creationDate;
    final modifiedAt = entity?.modifiedDateTime;

    final details = <_InfoRowData>[
      _InfoRowData(icon: Icons.photo_outlined, label: 'Format', value: format),
      _InfoRowData(
        icon: Icons.straighten_outlined,
        label: 'Dimensions',
        value: dimensions,
      ),
      if (fileSizeBytes != null)
        _InfoRowData(
          icon: Icons.data_usage_outlined,
          label: 'File size',
          value: _formatBytes(fileSizeBytes),
        ),
      _InfoRowData(
        icon: Icons.calendar_today_outlined,
        label: 'Created',
        value: _formatDateTime(createdAt),
      ),
      if (modifiedAt != null)
        _InfoRowData(
          icon: Icons.update_outlined,
          label: 'Modified',
          value: _formatDateTime(modifiedAt),
        ),
      if (_nullIfEmpty(entity?.relativePath) != null)
        _InfoRowData(
          icon: Icons.folder_outlined,
          label: 'Album path',
          value: entity!.relativePath!,
        ),
      if (_nullIfEmpty(file?.path) != null)
        _InfoRowData(
          icon: Icons.near_me_outlined,
          label: 'Device path',
          value: file!.path,
        ),
    ];

    final tags = <String>[
      if (widget.item.isLivePhoto) 'Live',
      if (widget.item.hasMotionVideo && !widget.item.isLivePhoto) 'Motion',
    ];

    return _FileInfoData(
      title: displayName,
      subtitle: _formatDateTime(createdAt),
      details: details,
      tags: tags,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: DraggableScrollableSheet(
        expand: false,
        minChildSize: 0.35,
        initialChildSize: 0.56,
        maxChildSize: 0.9,
        shouldCloseOnMinExtent: true,
        builder: (context, scrollController) {
          return ClipRRect(
            borderRadius: BorderRadius.circular(28),
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      cs.surfaceContainerHigh.withValues(alpha: 0.92),
                      cs.surfaceContainer.withValues(alpha: 0.86),
                    ],
                  ),
                  borderRadius: BorderRadius.circular(28),
                  border: Border.all(
                    color: cs.outlineVariant.withValues(alpha: 0.55),
                    width: 1,
                  ),
                ),
                child: FutureBuilder<_FileInfoData>(
                  future: _future,
                  builder: (context, snapshot) {
                    final data = snapshot.data;
                    if (data == null) {
                      return const Center(
                        child: SizedBox.square(
                          dimension: 28,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      );
                    }

                    return CustomScrollView(
                      controller: scrollController,
                      slivers: [
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.only(top: 10, bottom: 4),
                            child: Center(
                              child: Container(
                                width: 44,
                                height: 5,
                                decoration: BoxDecoration(
                                  color: cs.onSurface.withValues(alpha: 0.18),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                              ),
                            ),
                          ),
                        ),
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
                            child: _SheetHeader(
                              thumbnail: widget.thumbnail,
                              title: data.title,
                              subtitle: data.subtitle,
                              tags: data.tags,
                            ),
                          ),
                        ),
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                            child: _DetailsCard(details: data.details),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _FileInfoData {
  const _FileInfoData({
    required this.title,
    required this.subtitle,
    required this.details,
    required this.tags,
  });

  final String title;
  final String subtitle;
  final List<_InfoRowData> details;
  final List<String> tags;
}

class _InfoRowData {
  const _InfoRowData({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;
}

class _SheetHeader extends StatelessWidget {
  const _SheetHeader({
    required this.thumbnail,
    required this.title,
    required this.subtitle,
    required this.tags,
  });

  final ImageProvider thumbnail;
  final String title;
  final String subtitle;
  final List<String> tags;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: SizedBox(
            width: 56,
            height: 56,
            child: Image(
              image: thumbnail,
              fit: BoxFit.cover,
              filterQuality: FilterQuality.low,
              errorBuilder: (context, _, __) {
                return ColoredBox(
                  color: cs.surfaceContainerHighest,
                  child: Icon(Icons.photo_outlined, color: cs.onSurfaceVariant),
                );
              },
            ),
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.2,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
              if (tags.isNotEmpty) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [for (final tag in tags) _TagPill(label: tag)],
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _TagPill extends StatelessWidget {
  const _TagPill({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.6)),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelMedium?.copyWith(
          color: cs.onSurface,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.1,
        ),
      ),
    );
  }
}

class _DetailsCard extends StatelessWidget {
  const _DetailsCard({required this.details});

  final List<_InfoRowData> details;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.55)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'File info',
              style: Theme.of(context).textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.w700,
                letterSpacing: 0.1,
              ),
            ),
            const SizedBox(height: 6),
            for (var i = 0; i < details.length; i++) ...[
              _InfoRow(row: details[i]),
              if (i != details.length - 1)
                Divider(
                  height: 1,
                  color: cs.outlineVariant.withValues(alpha: 0.35),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.row});

  final _InfoRowData row;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: cs.surface.withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: cs.outlineVariant.withValues(alpha: 0.5),
              ),
            ),
            child: Icon(row.icon, size: 18, color: cs.onSurfaceVariant),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  row.label,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  row.value,
                  style: theme.textTheme.bodyMedium?.copyWith(height: 1.25),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

String _formatDimensions({required int width, required int height}) {
  if (width <= 0 || height <= 0) return 'Unknown';
  return '$width×$height';
}

String _inferFormat({required String fileName, String? mimeType}) {
  final ext = _extension(fileName);
  if (ext.isNotEmpty) return ext.toUpperCase();
  final mime = _nullIfEmpty(mimeType);
  if (mime != null) return mime;
  return 'Unknown';
}

String _formatDateTime(DateTime dateTime) {
  String two(int value) => value.toString().padLeft(2, '0');
  return '${dateTime.year}-${two(dateTime.month)}-${two(dateTime.day)} '
      '${two(dateTime.hour)}:${two(dateTime.minute)}';
}

String _formatBytes(int bytes) {
  const kb = 1024;
  const mb = 1024 * kb;
  const gb = 1024 * mb;
  if (bytes >= gb) {
    return '${(bytes / gb).toStringAsFixed(2)} GB';
  }
  if (bytes >= mb) {
    return '${(bytes / mb).toStringAsFixed(1)} MB';
  }
  if (bytes >= kb) {
    return '${(bytes / kb).toStringAsFixed(0)} KB';
  }
  return '$bytes B';
}

String? _nullIfEmpty(String? value) {
  final trimmed = value?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;
  return trimmed;
}

String _basename(String path) {
  final separator = Platform.pathSeparator;
  final segments = path.split(separator);
  if (segments.isNotEmpty) return segments.last;
  return path;
}

String _extension(String fileName) {
  final name = fileName.trim();
  final dot = name.lastIndexOf('.');
  if (dot <= 0 || dot == name.length - 1) return '';
  return name.substring(dot + 1);
}
