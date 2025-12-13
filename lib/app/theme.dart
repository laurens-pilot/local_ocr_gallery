import 'package:flutter/material.dart';

ThemeData buildAppTheme() {
  const brandGreen = Color(0xFF08C225);
  final neutralScheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFF9E9E9E),
    brightness: Brightness.dark,
  );
  final accentScheme = ColorScheme.fromSeed(
    seedColor: brandGreen,
    brightness: Brightness.dark,
  );
  final colorScheme = neutralScheme.copyWith(
    primary: brandGreen,
    onPrimary: Colors.black,
    primaryContainer: accentScheme.primaryContainer,
    onPrimaryContainer: accentScheme.onPrimaryContainer,
  );

  return ThemeData(
    colorScheme: colorScheme,
    useMaterial3: true,
    fontFamily: 'Inter',
    scaffoldBackgroundColor: colorScheme.surface,
    appBarTheme: AppBarTheme(
      backgroundColor: colorScheme.surface,
      foregroundColor: colorScheme.onSurface,
      elevation: 0,
      scrolledUnderElevation: 0,
    ),
  );
}
