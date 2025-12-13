import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mobile_ocr/mobile_ocr.dart';

import 'app/app.dart';
import 'local_settings.dart';
import 'media/media_repository.dart';
import 'perf/perf_stats.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  unawaited(
    MobileOcr().prepareModels().then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {
        debugPrint('mobile_ocr prepareModels failed: $error');
      },
    ),
  );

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
