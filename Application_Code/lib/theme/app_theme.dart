import 'package:flutter/material.dart';

class SmartParkPalette extends ThemeExtension<SmartParkPalette> {
  final bool isDark;
  final Color canvas;
  final Color tray;
  final Color card;
  final Color ink;
  final Color mutedInk;
  final Color free;
  final Color occupied;
  final Color hairline;

  const SmartParkPalette({
    required this.isDark,
    required this.canvas,
    required this.tray,
    required this.card,
    required this.ink,
    required this.mutedInk,
    required this.free,
    required this.occupied,
    required this.hairline,
  });

  static const SmartParkPalette light = SmartParkPalette(
    isDark: false,
    canvas: Color(0xFFE5F2E5),
    tray: Color(0xFFF0F6F0),
    card: Color(0xFFFFFFFF),
    ink: Color(0xFF111613),
    mutedInk: Color(0xFF5A6B5E),
    free: Color(0xFFC1FF72),
    occupied: Color(0xFFFF5757),
    hairline: Color(0x00000000),
  );

  static const SmartParkPalette dark = SmartParkPalette(
    isDark: true,
    canvas: Color(0xFF0F1511),
    tray: Color(0xFF17201A),
    card: Color(0xFF1F2B23),
    ink: Color(0xFFE8F2EA),
    mutedInk: Color(0xFF93A898),
    free: Color(0xFFC1FF72),
    occupied: Color(0xFFFF5757),
    hairline: Color(0xFF2A382E),
  );

  List<BoxShadow> get cardShadow => isDark
      ? const []
      : const [
          BoxShadow(
            color: Color.fromRGBO(0, 0, 0, 0.06),
            blurRadius: 14,
            offset: Offset(0, 4),
          ),
        ];

  Border? get cardBorder =>
      isDark ? Border.all(color: hairline, width: 1) : null;

  @override
  SmartParkPalette copyWith({
    bool? isDark,
    Color? canvas,
    Color? tray,
    Color? card,
    Color? ink,
    Color? mutedInk,
    Color? free,
    Color? occupied,
    Color? hairline,
  }) =>
      SmartParkPalette(
        isDark: isDark ?? this.isDark,
        canvas: canvas ?? this.canvas,
        tray: tray ?? this.tray,
        card: card ?? this.card,
        ink: ink ?? this.ink,
        mutedInk: mutedInk ?? this.mutedInk,
        free: free ?? this.free,
        occupied: occupied ?? this.occupied,
        hairline: hairline ?? this.hairline,
      );

  @override
  SmartParkPalette lerp(ThemeExtension<SmartParkPalette>? other, double t) {
    if (other is! SmartParkPalette) return this;
    return SmartParkPalette(
      isDark: t < 0.5 ? isDark : other.isDark,
      canvas: Color.lerp(canvas, other.canvas, t)!,
      tray: Color.lerp(tray, other.tray, t)!,
      card: Color.lerp(card, other.card, t)!,
      ink: Color.lerp(ink, other.ink, t)!,
      mutedInk: Color.lerp(mutedInk, other.mutedInk, t)!,
      free: Color.lerp(free, other.free, t)!,
      occupied: Color.lerp(occupied, other.occupied, t)!,
      hairline: Color.lerp(hairline, other.hairline, t)!,
    );
  }
}

extension SmartParkPaletteContext on BuildContext {
  SmartParkPalette get sp =>
      Theme.of(this).extension<SmartParkPalette>() ?? SmartParkPalette.light;
}

ThemeData buildSmartParkTheme({required bool darkMode}) {
  final p = darkMode ? SmartParkPalette.dark : SmartParkPalette.light;
  final brightness = darkMode ? Brightness.dark : Brightness.light;

  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    scaffoldBackgroundColor: p.canvas,
    colorScheme: ColorScheme.fromSeed(
      seedColor: p.free,
      brightness: brightness,
      surface: p.card,
    ),
    extensions: [p],
    textTheme: ThemeData(brightness: brightness).textTheme.apply(
          bodyColor: p.ink,
          displayColor: p.ink,
        ),
  );
}
