import 'package:flutter/material.dart';

import 'perf_stats.dart';

class PerfOverlay extends StatelessWidget {
  const PerfOverlay({super.key, required this.perfStats});

  final PerfStats perfStats;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: perfStats.overlayEnabled,
      builder: (context, enabled, _) {
        if (!enabled) return const SizedBox.shrink();
        return IgnorePointer(
          child: SafeArea(
            child: Align(
              alignment: Alignment.topLeft,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.white24),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    child: DefaultTextStyle(
                      style: Theme.of(context).textTheme.labelSmall!.copyWith(
                        fontFamily: 'monospace',
                        color: Colors.white,
                        height: 1.3,
                      ),
                      child: ValueListenableBuilder<PerfSnapshot>(
                        valueListenable: perfStats.snapshot,
                        builder: (context, s, _) {
                          final effective = (s.thumbRequests - s.thumbJoins)
                              .clamp(0, double.infinity)
                              .toInt();
                          final hitRate = effective == 0
                              ? 0.0
                              : (s.thumbMemoryHits + s.thumbDiskHits) /
                                    effective;

                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                'thumb req: ${s.thumbRequests} (inFlight ${s.thumbInFlight})',
                              ),
                              Text(
                                'mem ${s.thumbMemoryHits} • disk ${s.thumbDiskHits} • miss ${s.thumbMisses} • join ${s.thumbJoins} • hit ${(hitRate * 100).toStringAsFixed(0)}%',
                              ),
                              Text(
                                'thumb mem: ${(s.thumbMemoryBytes / (1024 * 1024)).toStringAsFixed(1)} MB',
                              ),
                              Text(
                                'frame avg: build ${s.avgBuildMs.toStringAsFixed(1)}ms • raster ${s.avgRasterMs.toStringAsFixed(1)}ms',
                              ),
                            ],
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
      },
    );
  }
}
