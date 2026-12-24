import 'package:flutter/material.dart';

/// Locked Blasto Inc product UI: 06 Iridescent Horizon and 03 Dusk Atelier.
class BlastoTokens {
  const BlastoTokens._(this.dark);

  factory BlastoTokens.of(BuildContext context) =>
      BlastoTokens._(Theme.of(context).brightness == Brightness.dark);

  factory BlastoTokens.brightness(bool dark) => BlastoTokens._(dark);

  final bool dark;

  Color get canvas => Color(dark ? 0xFF141318 : 0xFFF8F7FC);
  Color get sunken => Color(dark ? 0xFF1B1A22 : 0xFFF0EEF9);
  Color get surface => Color(dark ? 0xFF1E1D24 : 0xFFFFFFFF);
  Color get raised => Color(dark ? 0xFF262530 : 0xFFFFFFFF);
  Color get alt => Color(dark ? 0xFF262530 : 0xFFF6F5FC);
  Color get ink => Color(dark ? 0xFFF6F5FA : 0xFF161529);
  Color get muted => Color(dark ? 0xFFA4A1B5 : 0xFF5B587A);
  Color get line => Color(dark ? 0xFF2E2C3A : 0xFFE3E0F2);
  Color get lineStrong => Color(dark ? 0xFF3F3C50 : 0xFFCDC8E8);
  Color get accent => Color(dark ? 0xFFFF785A : 0xFF7C3AED);
  Color get accentHover => Color(dark ? 0xFFFF896E : 0xFF6C23EB);
  Color get accentSoft =>
      dark ? const Color(0x29FF785A) : const Color(0xFFF3ECFF);
  Color get onAccent => Color(dark ? 0xFF141318 : 0xFFFFFFFF);
  Color get barrier => dark ? const Color(0x8F000000) : const Color(0x66161529);

  StatusColors status(StatusTone tone) => switch (tone) {
        StatusTone.success => dark
            ? const StatusColors(
                Color(0xFF34D399), Color(0x2634D399), Color(0xFF34D399))
            : const StatusColors(
                Color(0xFF0D9488), Color(0xFFE6FAF8), Color(0xFF0B7D72)),
        StatusTone.warning => dark
            ? const StatusColors(
                Color(0xFFFBBF24), Color(0x26FBBF24), Color(0xFFFBBF24))
            : const StatusColors(
                Color(0xFFEA580C), Color(0xFFFFF1E8), Color(0xFFBE480A)),
        StatusTone.danger => dark
            ? const StatusColors(
                Color(0xFFFB7185), Color(0x29FB7185), Color(0xFFFB7185))
            : const StatusColors(
                Color(0xFFE11D48), Color(0xFFFFEBEF), Color(0xFFD11B43)),
        StatusTone.info => dark
            ? const StatusColors(
                Color(0xFF60A5FA), Color(0x2960A5FA), Color(0xFF60A5FA))
            : const StatusColors(
                Color(0xFF38BDF8), Color(0xFFEBF9FF), Color(0xFF0676A8)),
        StatusTone.queued => dark
            ? const StatusColors(
                Color(0xFFC084FC), Color(0x29C084FC), Color(0xFFC084FC))
            : const StatusColors(
                Color(0xFF8B5CF6), Color(0xFFF3EDFF), Color(0xFF7A44F5)),
        StatusTone.neutral => dark
            ? const StatusColors(
                Color(0xFFA4A1B5), Color(0xFF33323B), Color(0xFFC9C6D8))
            : const StatusColors(
                Color(0xFF8B88A6), Color(0xFFEBEAF2), Color(0xFF5B587A)),
      };
}

class StatusColors {
  const StatusColors(this.base, this.background, this.text);
  final Color base, background, text;
}

enum StatusTone { success, warning, danger, info, queued, neutral }

const buttonRadius = 11.0;
const inputRadius = 10.0;
const cardRadius = 16.0;
const sheetRadius = 20.0;
const pillRadius = 999.0;
const minTouchTarget = 44.0;

StatusTone toneFor(String value) => switch (value) {
      'passed' ||
      'success' ||
      'succeeded' ||
      'completed' ||
      'merged' ||
      'complete' ||
      'active' =>
        StatusTone.success,
      'paused' || 'needs_human' || 'review' => StatusTone.warning,
      'failed' ||
      'blocked' ||
      'cancelled' ||
      'canceled' ||
      'stopped' =>
        StatusTone.danger,
      'running' ||
      'pending' ||
      'submitted' ||
      'open' ||
      'checking' =>
        StatusTone.info,
      'queued' || 'waiting' || 'draft' || 'scheduled' => StatusTone.queued,
      _ => StatusTone.neutral,
    };

ThemeData palette(bool dark) {
  final tokens = BlastoTokens.brightness(dark);
  final radius = BorderRadius.circular(buttonRadius);
  final shape = RoundedRectangleBorder(borderRadius: radius);
  final touch = const Size(minTouchTarget, minTouchTarget);
  final colors = ColorScheme.fromSeed(
          seedColor: tokens.accent,
          brightness: dark ? Brightness.dark : Brightness.light)
      .copyWith(
          primary: tokens.accent,
          onPrimary: tokens.onAccent,
          secondary: tokens.accent,
          onSecondary: tokens.onAccent,
          surface: tokens.canvas,
          onSurface: tokens.ink,
          onSurfaceVariant: tokens.muted,
          surfaceContainer: tokens.surface,
          surfaceContainerLow: tokens.sunken,
          surfaceContainerHigh: tokens.raised,
          surfaceContainerHighest: tokens.alt,
          outline: tokens.lineStrong,
          outlineVariant: tokens.line,
          error: tokens.status(StatusTone.danger).base,
          onError: tokens.onAccent);
  return ThemeData(
      colorScheme: colors,
      scaffoldBackgroundColor: tokens.canvas,
      canvasColor: tokens.canvas,
      dividerColor: tokens.line,
      cardColor: tokens.surface,
      fontFamily: 'Inter',
      appBarTheme: AppBarTheme(
          backgroundColor: tokens.surface,
          foregroundColor: tokens.ink,
          elevation: 0,
          scrolledUnderElevation: 0,
          surfaceTintColor: Colors.transparent),
      cardTheme: CardThemeData(
          color: tokens.surface,
          elevation: 0,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(cardRadius),
              side: BorderSide(color: tokens.line))),
      dialogTheme: DialogThemeData(
          backgroundColor: tokens.raised,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(sheetRadius))),
      bottomSheetTheme: BottomSheetThemeData(
          backgroundColor: tokens.surface,
          modalBackgroundColor: tokens.surface,
          shape: const RoundedRectangleBorder(
              borderRadius:
                  BorderRadius.vertical(top: Radius.circular(sheetRadius)))),
      inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: tokens.surface,
          border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(inputRadius),
              borderSide: BorderSide(color: tokens.lineStrong)),
          enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(inputRadius),
              borderSide: BorderSide(color: tokens.lineStrong)),
          focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(inputRadius),
              borderSide: BorderSide(color: tokens.accent, width: 2))),
      filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
              minimumSize: touch,
              backgroundColor: tokens.accent,
              foregroundColor: tokens.onAccent,
              disabledBackgroundColor: tokens.line,
              shape: shape)),
      outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
              minimumSize: touch,
              foregroundColor: tokens.ink,
              side: BorderSide(color: tokens.lineStrong),
              shape: shape)),
      textButtonTheme: TextButtonThemeData(
          style: TextButton.styleFrom(
              minimumSize: touch,
              foregroundColor: tokens.accent,
              shape: shape)),
      iconButtonTheme: IconButtonThemeData(
          style: IconButton.styleFrom(minimumSize: touch)),
      chipTheme: ChipThemeData(
          backgroundColor: tokens.alt,
          selectedColor: tokens.accentSoft,
          labelStyle: TextStyle(color: tokens.ink),
          side: BorderSide(color: tokens.line),
          shape: const StadiumBorder(),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4)),
      navigationBarTheme: NavigationBarThemeData(
          backgroundColor: tokens.surface,
          indicatorColor: tokens.accentSoft,
          elevation: 0,
          surfaceTintColor: Colors.transparent),
      drawerTheme: DrawerThemeData(backgroundColor: tokens.surface),
      snackBarTheme: SnackBarThemeData(
          backgroundColor: tokens.raised,
          contentTextStyle: TextStyle(color: tokens.ink),
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(cardRadius))),
      progressIndicatorTheme:
          ProgressIndicatorThemeData(color: tokens.accent),
      dividerTheme: DividerThemeData(color: tokens.line),
      listTileTheme: ListTileThemeData(
          iconColor: tokens.muted,
          textColor: tokens.ink,
          selectedColor: tokens.accent,
          selectedTileColor: tokens.accentSoft,
          minVerticalPadding: 12),
      popupMenuTheme: PopupMenuThemeData(
          color: tokens.raised,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(cardRadius))),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
          backgroundColor: tokens.accent, foregroundColor: tokens.onAccent));
}

class StatusPill extends StatelessWidget {
  const StatusPill(this.label, {super.key, this.tone, this.value});
  final String label;
  final StatusTone? tone;
  final String? value;

  @override
  Widget build(BuildContext context) {
    final colors =
        BlastoTokens.of(context).status(tone ?? toneFor(value ?? label));
    return Semantics(
      label: label,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
            color: colors.background,
            borderRadius: BorderRadius.circular(pillRadius),
            border: Border.all(color: colors.base.withAlpha(90))),
        child: Text(label,
            style: TextStyle(
                color: colors.text,
                fontSize: 12,
                fontWeight: FontWeight.w600)),
      ),
    );
  }
}
