import 'package:flutter/material.dart';

class AppTheme {
  // Dark theme colors
  static const Color darkBgDarkest = Color(0xFF040B16);
  static const Color darkBgLighter = Color(0xFF0F203C);
  static const Color darkAccentCyan = Color(0xFF00D4FF);
  static const Color darkTextPrimary = Colors.white;
  static const Color darkTextSecondary = Color(0xFF8E9EBB);
  static Color darkCardBackground = const Color(0xFF132A4A).withOpacity(0.5);
  static const Color darkCardBorder = Color(0xFF1E3D6B);

  // Light theme colors
  static const Color lightBgDarkest = Color(0xFFFAFAFA);
  static const Color lightBgLighter = Color(0xFFF0F2F5);
  static const Color lightAccentCyan = Color(0xFF0084D4);
  static const Color lightTextPrimary = Color(0xFF1A1A1A);
  static const Color lightTextSecondary = Color(0xFF666666);
  static Color lightCardBackground = const Color(0xFFFFFFFF).withOpacity(0.95);
  static const Color lightCardBorder = Color(0xFFE0E0E0);

  // Dark ThemeData
  static ThemeData getDarkTheme() {
    return ThemeData(
      brightness: Brightness.dark,
      primaryColor: darkAccentCyan,
      scaffoldBackgroundColor: darkBgDarkest,
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        elevation: 0,
        iconTheme: IconThemeData(color: darkTextPrimary),
        titleTextStyle: TextStyle(
          color: darkTextPrimary,
          fontSize: 18,
          fontWeight: FontWeight.w600,
        ),
      ),
      bottomNavigationBarTheme: const BottomNavigationBarThemeData(
        backgroundColor: darkBgDarkest,
        selectedItemColor: darkAccentCyan,
        unselectedItemColor: darkTextSecondary,
        elevation: 0,
      ),
      dialogBackgroundColor: darkBgLighter,
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: darkBgDarkest,
        labelStyle: const TextStyle(color: darkTextSecondary),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: darkCardBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: darkCardBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: darkAccentCyan, width: 2),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: darkAccentCyan,
          foregroundColor: darkBgDarkest,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
    );
  }

  // Light ThemeData
  static ThemeData getLightTheme() {
    return ThemeData(
      brightness: Brightness.light,
      primaryColor: lightAccentCyan,
      scaffoldBackgroundColor: lightBgDarkest,
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.white,
        elevation: 0,
        iconTheme: IconThemeData(color: lightTextPrimary),
        titleTextStyle: TextStyle(
          color: lightTextPrimary,
          fontSize: 18,
          fontWeight: FontWeight.w600,
        ),
      ),
      bottomNavigationBarTheme: const BottomNavigationBarThemeData(
        backgroundColor: Colors.white,
        selectedItemColor: lightAccentCyan,
        unselectedItemColor: lightTextSecondary,
        elevation: 1,
      ),
      dialogBackgroundColor: lightBgLighter,
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: Colors.white,
        labelStyle: const TextStyle(color: lightTextSecondary),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: lightCardBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: lightCardBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: lightAccentCyan, width: 2),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: lightAccentCyan,
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
    );
  }
}