import 'package:flutter/material.dart';

import '../media/media_repository.dart';
import '../perf/perf_overlay.dart';
import '../perf/perf_stats.dart';
import '../ui/gallery/gallery_screen.dart';
import '../local_settings.dart';
import 'theme.dart';

class LocalGalleryApp extends StatefulWidget {
  const LocalGalleryApp({
    super.key,
    required this.repository,
    required this.perfStats,
    required this.settings,
    this.autoInit = true,
  });

  final MediaRepository repository;
  final PerfStats perfStats;
  final LocalSettings settings;
  final bool autoInit;

  @override
  State<LocalGalleryApp> createState() => _LocalGalleryAppState();
}

class _LocalGalleryAppState extends State<LocalGalleryApp> {
  @override
  void initState() {
    super.initState();

    PaintingBinding.instance.imageCache.maximumSizeBytes = 128 << 20;
    PaintingBinding.instance.imageCache.maximumSize = 2000;

    if (widget.autoInit) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        widget.repository.init(
          initialAlbumIdsOrAll: widget.settings.galleryAlbumIdsOrAll,
        );
      });
    }
  }

  @override
  void dispose() {
    widget.repository.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Local Gallery',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      home: GalleryScreen(
        repository: widget.repository,
        perfStats: widget.perfStats,
        settings: widget.settings,
      ),
      builder: (context, child) {
        return Stack(
          children: [
            if (child != null) child,
            PerfOverlay(perfStats: widget.perfStats),
          ],
        );
      },
    );
  }
}
