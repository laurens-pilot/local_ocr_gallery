import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:mobile_ocr/mobile_ocr.dart';

import 'app/app.dart';
import 'local_settings.dart';
import 'media/media_repository.dart';
import 'ml/ml_service.dart';
import 'perf/perf_stats.dart';

const _kRunMlAtStartup = bool.fromEnvironment('LOCAL_GALLERY_RUN_ML');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await MLService.instance.init();
  if (kDebugMode) {
    _registerMlServiceExtensions();
  }
  if (kDebugMode && _kRunMlAtStartup) {
    unawaited(MLService.instance.runAllML(force: true));
  }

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

void _registerMlServiceExtensions() {
  developer.registerExtension('ext.local_gallery.runML', (
    String method,
    Map<String, String> parameters,
  ) async {
    final force = parameters['force'] == 'true';
    unawaited(MLService.instance.runAllML(force: force));
    return developer.ServiceExtensionResponse.result(
      jsonEncode(<String, Object?>{'started': true, 'force': force}),
    );
  });
}
