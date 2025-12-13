import 'package:flutter_test/flutter_test.dart';

import 'package:local_gallery/app/app.dart';
import 'package:local_gallery/media/media_repository.dart';
import 'package:local_gallery/perf/perf_stats.dart';

void main() {
  testWidgets('Shows permissions screen by default', (tester) async {
    final perfStats = PerfStats();
    final repository = MediaRepository(perfStats: perfStats);

    await tester.pumpWidget(
      LocalGalleryApp(
        repository: repository,
        perfStats: perfStats,
        autoInit: false,
      ),
    );

    expect(find.text('Allow access to your library'), findsOneWidget);
    expect(find.text('Grant permission'), findsOneWidget);
  });
}
