import 'package:flutter/material.dart';

class GallerySelectionActionBar extends StatelessWidget {
  const GallerySelectionActionBar({
    super.key,
    required this.selectedCount,
    required this.shareButtonKey,
    required this.onCancel,
    required this.onShare,
    required this.onDelete,
  });

  final int selectedCount;
  final GlobalKey shareButtonKey;
  final VoidCallback onCancel;
  final VoidCallback onShare;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final background = colorScheme.surfaceContainerHigh;
    final dividerColor = colorScheme.onSurface.withValues(alpha: 0.12);
    final muted = colorScheme.onSurface.withValues(alpha: 0.72);

    return Material(
      color: Colors.transparent,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: background,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(12)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.25),
              blurRadius: 18,
              offset: const Offset(0, -6),
            ),
          ],
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 8),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    GallerySelectionActionButton(
                      label: 'Delete',
                      icon: Icons.delete_outline,
                      onTap: onDelete,
                    ),
                    const SizedBox(width: 8),
                    GallerySelectionActionButton(
                      key: shareButtonKey,
                      label: 'Share',
                      icon: Icons.adaptive.share_outlined,
                      onTap: onShare,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Divider(height: 1, thickness: 1, color: dividerColor),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Flexible(
                      child: Text(
                        _countLabel(selectedCount),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: muted,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    TextButton(
                      onPressed: onCancel,
                      style: TextButton.styleFrom(
                        foregroundColor: colorScheme.onSurface,
                      ),
                      child: const Text('Cancel'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String _countLabel(int count) {
    if (count == 1) return '1 selected';
    return '$count selected';
  }
}

class GallerySelectionActionButton extends StatefulWidget {
  const GallerySelectionActionButton({
    super.key,
    required this.label,
    required this.icon,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final VoidCallback onTap;

  @override
  State<GallerySelectionActionButton> createState() =>
      _GallerySelectionActionButtonState();
}

class _GallerySelectionActionButtonState
    extends State<GallerySelectionActionButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final fg = colorScheme.onSurface.withValues(alpha: 0.72);
    final pressedBg = colorScheme.onSurface.withValues(alpha: 0.06);

    return GestureDetector(
      onTap: widget.onTap,
      onTapDown: (_) => setState(() => _pressed = true),
      onTapCancel: () => setState(() => _pressed = false),
      onTapUp: (_) => setState(() => _pressed = false),
      behavior: HitTestBehavior.opaque,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOutCubic,
        decoration: BoxDecoration(
          color: _pressed ? pressedBg : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: SizedBox(
          width: 72,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(widget.icon, size: 24, color: fg),
              const SizedBox(height: 4),
              Text(
                widget.label,
                textAlign: TextAlign.center,
                style: theme.textTheme.labelSmall?.copyWith(color: fg),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
