import 'package:flutter/foundation.dart';

class GridScaleController {
  GridScaleController({
    double initialTileExtent = 120,
    double initialSpacing = 2,
  }) : tileExtent = ValueNotifier<double>(initialTileExtent),
       spacing = ValueNotifier<double>(initialSpacing);

  static const minTileExtent = 40.0;
  static const maxTileExtent = 220.0;

  final ValueNotifier<double> tileExtent;
  final ValueNotifier<double> spacing;

  void setTileExtent(double value) {
    tileExtent.value = value.clamp(minTileExtent, maxTileExtent);
  }

  void setSpacing(double value) {
    spacing.value = value.clamp(0.0, 12.0);
  }
}
