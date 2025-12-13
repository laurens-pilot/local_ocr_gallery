import 'package:flutter_test/flutter_test.dart';

import 'package:local_gallery/app/app.dart';
import 'package:local_gallery/local_settings.dart';
import 'package:local_gallery/media/media_repository.dart';
import 'package:local_gallery/perf/perf_stats.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('Shows permissions screen by default', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final perfStats = PerfStats();
    final repository = MediaRepository(perfStats: perfStats);
    final settings = await LocalSettings.load();

    await tester.pumpWidget(
      LocalGalleryApp(
        repository: repository,
        perfStats: perfStats,
        settings: settings,
        autoInit: false,
      ),
    );

    expect(find.text('Allow access to your library'), findsOneWidget);
    expect(find.text('Grant permission'), findsOneWidget);
  });
}
