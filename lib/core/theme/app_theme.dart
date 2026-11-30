import 'package:flutter/material.dart';

class AppTheme {
  static const Color background = Color(0xFF080910);
  static const Color surface = Color(0xFF141522);
  static const Color surfaceRaised = Color(0xFF1D2030);
  static const Color accent = Color(0xFFFF6B2C);
  static const Color violet = Color(0xFF8B5CF6);
  static const Color gold = Color(0xFFFFB454);
  static const Color aqua = Color(0xFFB8B8D0);
  static const Color textMuted = Color(0xFF9295AA);

  static ThemeData get dark => darkWithAccent(accent);

  static ThemeData darkWithAccent(Color selectedAccent) {
    final scheme = ColorScheme.fromSeed(
      seedColor: selectedAccent,
      brightness: Brightness.dark,
      surface: surface,
    ).copyWith(
      primary: selectedAccent,
      secondary: violet,
      tertiary: gold,
      surface: surface,
      onSurface: const Color(0xFFF5F5FA),
      onPrimary: Colors.white,
      outline: Colors.white.withValues(alpha: .12),
    );

    final roundedBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(16),
      borderSide: BorderSide(color: Colors.white.withValues(alpha: .08)),
    );

    return ThemeData(
      brightness: Brightness.dark,
      useMaterial3: true,
      scaffoldBackgroundColor: background,
      colorScheme: scheme,
      appBarTheme: const AppBarTheme(
        backgroundColor: background,
        foregroundColor: Colors.white,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: Colors.white,
          fontSize: 21,
          fontWeight: FontWeight.w800,
          letterSpacing: -.35,
        ),
      ),
      cardTheme: CardThemeData(
        color: surface,
        elevation: 0,
        shadowColor: Colors.black.withValues(alpha: .25),
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: Colors.white.withValues(alpha: .055)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surfaceRaised,
        hintStyle: const TextStyle(color: textMuted),
        labelStyle: const TextStyle(color: aqua),
        prefixIconColor: aqua,
        contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
        border: roundedBorder,
        enabledBorder: roundedBorder,
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: selectedAccent, width: 1.5),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: selectedAccent,
          foregroundColor: Colors.white,
          elevation: 0,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          textStyle: const TextStyle(fontWeight: FontWeight.w800),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: selectedAccent,
          foregroundColor: Colors.white,
          elevation: 0,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          textStyle: const TextStyle(fontWeight: FontWeight.w800),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: surfaceRaised,
        selectedColor: selectedAccent.withValues(alpha: .2),
        side: BorderSide(color: Colors.white.withValues(alpha: .08)),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        labelStyle: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: const Color(0xFF10111B),
        indicatorColor: selectedAccent.withValues(alpha: .2),
        labelTextStyle: WidgetStateProperty.resolveWith((states) => TextStyle(
          color: states.contains(WidgetState.selected) ? selectedAccent : textMuted,
          fontSize: 11,
          fontWeight: FontWeight.w700,
        )),
      ),
      dividerTheme: DividerThemeData(color: Colors.white.withValues(alpha: .075)),
      popupMenuTheme: PopupMenuThemeData(
        color: surfaceRaised,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(color: selectedAccent),
      sliderTheme: SliderThemeData(
        activeTrackColor: selectedAccent,
        thumbColor: selectedAccent,
        overlayColor: selectedAccent.withValues(alpha: .16),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) =>
          states.contains(WidgetState.selected) ? Colors.white : aqua),
        trackColor: WidgetStateProperty.resolveWith((states) =>
          states.contains(WidgetState.selected) ? selectedAccent : surfaceRaised),
      ),
    );
  }
}
