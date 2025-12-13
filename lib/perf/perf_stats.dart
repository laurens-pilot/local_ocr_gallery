import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

enum ThumbRequestResult { memoryHit, diskHit, miss, joined }

@immutable
class PerfSnapshot {
  const PerfSnapshot({
    required this.thumbRequests,
    required this.thumbMemoryHits,
    required this.thumbDiskHits,
    required this.thumbMisses,
    required this.thumbJoins,
    required this.thumbInFlight,
    required this.thumbMemoryBytes,
    required this.avgBuildMs,
    required this.avgRasterMs,
  });

  final int thumbRequests;
  final int thumbMemoryHits;
  final int thumbDiskHits;
  final int thumbMisses;
  final int thumbJoins;
  final int thumbInFlight;
  final int thumbMemoryBytes;
  final double avgBuildMs;
  final double avgRasterMs;

  PerfSnapshot copyWith({
    int? thumbRequests,
    int? thumbMemoryHits,
    int? thumbDiskHits,
    int? thumbMisses,
    int? thumbJoins,
    int? thumbInFlight,
    int? thumbMemoryBytes,
    double? avgBuildMs,
    double? avgRasterMs,
  }) {
    return PerfSnapshot(
      thumbRequests: thumbRequests ?? this.thumbRequests,
      thumbMemoryHits: thumbMemoryHits ?? this.thumbMemoryHits,
      thumbDiskHits: thumbDiskHits ?? this.thumbDiskHits,
      thumbMisses: thumbMisses ?? this.thumbMisses,
      thumbJoins: thumbJoins ?? this.thumbJoins,
      thumbInFlight: thumbInFlight ?? this.thumbInFlight,
      thumbMemoryBytes: thumbMemoryBytes ?? this.thumbMemoryBytes,
      avgBuildMs: avgBuildMs ?? this.avgBuildMs,
      avgRasterMs: avgRasterMs ?? this.avgRasterMs,
    );
  }
}

class PerfStats {
  final overlayEnabled = ValueNotifier<bool>(false);
  final snapshot = ValueNotifier<PerfSnapshot>(
    const PerfSnapshot(
      thumbRequests: 0,
      thumbMemoryHits: 0,
      thumbDiskHits: 0,
      thumbMisses: 0,
      thumbJoins: 0,
      thumbInFlight: 0,
      thumbMemoryBytes: 0,
      avgBuildMs: 0,
      avgRasterMs: 0,
    ),
  );

  final _buildTimesMs = ListQueue<double>();
  final _rasterTimesMs = ListQueue<double>();

  static const _maxTimingSamples = 120;

  bool _started = false;

  void start() {
    if (_started) return;
    _started = true;
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
  }

  void toggleOverlay() {
    overlayEnabled.value = !overlayEnabled.value;
  }

  void thumbRequestStarted() {
    final current = snapshot.value;
    snapshot.value = current.copyWith(
      thumbRequests: current.thumbRequests + 1,
      thumbInFlight: current.thumbInFlight + 1,
    );
  }

  void thumbRequestFinished({
    required ThumbRequestResult result,
    required int memoryBytes,
  }) {
    final current = snapshot.value;
    snapshot.value = current.copyWith(
      thumbMemoryHits:
          current.thumbMemoryHits +
          (result == ThumbRequestResult.memoryHit ? 1 : 0),
      thumbDiskHits:
          current.thumbDiskHits +
          (result == ThumbRequestResult.diskHit ? 1 : 0),
      thumbMisses:
          current.thumbMisses + (result == ThumbRequestResult.miss ? 1 : 0),
      thumbJoins:
          current.thumbJoins + (result == ThumbRequestResult.joined ? 1 : 0),
      thumbMemoryBytes: memoryBytes,
    );
  }

  void thumbRequestCompleted() {
    final current = snapshot.value;
    snapshot.value = current.copyWith(
      thumbInFlight: current.thumbInFlight > 0 ? current.thumbInFlight - 1 : 0,
    );
  }

  void _onTimings(List<FrameTiming> timings) {
    for (final timing in timings) {
      _addTimingSample(
        buildMs: timing.buildDuration.inMicroseconds / 1000.0,
        rasterMs: timing.rasterDuration.inMicroseconds / 1000.0,
      );
    }
  }

  void _addTimingSample({required double buildMs, required double rasterMs}) {
    _buildTimesMs.addLast(buildMs);
    _rasterTimesMs.addLast(rasterMs);

    while (_buildTimesMs.length > _maxTimingSamples) {
      _buildTimesMs.removeFirst();
    }
    while (_rasterTimesMs.length > _maxTimingSamples) {
      _rasterTimesMs.removeFirst();
    }

    final avgBuild = _buildTimesMs.isEmpty
        ? 0.0
        : _buildTimesMs.reduce((a, b) => a + b) / _buildTimesMs.length;
    final avgRaster = _rasterTimesMs.isEmpty
        ? 0.0
        : _rasterTimesMs.reduce((a, b) => a + b) / _rasterTimesMs.length;

    final current = snapshot.value;
    snapshot.value = current.copyWith(
      avgBuildMs: avgBuild,
      avgRasterMs: avgRaster,
    );
  }
}
