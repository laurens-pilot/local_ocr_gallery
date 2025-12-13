import 'package:flutter/material.dart';

import 'app/app.dart';
import 'local_settings.dart';
import 'media/media_repository.dart';
import 'perf/perf_stats.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final perfStats = PerfStats()..start();
  final repository = MediaRepository(perfStats: perfStats);
  final settings = await LocalSettings.load();

  runApp(
    LocalGalleryApp(
      repository: repository,
      perfStats: perfStats,
      settings: settings,
    ),
  );
}
