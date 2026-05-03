import 'package:flutter/material.dart';

ThemeData buildScaleTheme() {
  return ThemeData(
    colorSchemeSeed: const Color(0xFF1D9E75),
    useMaterial3: true,
    brightness: Brightness.light,
    scaffoldBackgroundColor: const Color(0xFFF7FAF9),
  );
}
