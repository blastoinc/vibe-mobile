import 'package:flutter/material.dart';

/// Blasto Vibe appearance: Warm Light and Focused Dark.
class BlastoTokens {
  const BlastoTokens._(this.dark);

  factory BlastoTokens.of(BuildContext context) =>
      BlastoTokens._(Theme.of(context).brightness == Brightness.dark);

  factory BlastoTokens.brightness(bool dark) => BlastoTokens._(dark);

  final bool dark;

  Color get canvas => Color(dark ? 0xFF18191B : 0xFFFAF9F5);
  Color get sunken => Color(dark ? 0xFF1F2124 : 0xFFF3F1E9);
  Color get surface => Color(dark ? 0xFF1F2124 : 0xFFFFFEFB);
  Color get bubble => Color(dark ? 0xFF1F2124 : 0xFFEFECE2);
  Color get hover => Color(dark ? 0xFF2B2D31 : 0xFFE9E6DB);
  Color get ink => Color(dark ? 0xFFE8E8E6 : 0xFF1F1E1D);
  Color get soft => Color(dark ? 0xFFB4B7BB : 0xFF57544D);
  Color get muted => Color(dark ? 0xFF92969C : 0xFF6D6A61);
  Color get line => Color(dark ? 0xFF2B2D31 : 0xFFE5E1D5);
  Color get lineStrong => Color(dark ? 0xFF3A3D42 : 0xFFDAD5C6);
  Color get accent => Color(dark ? 0xFFF29A75 : 0xFFD9481C);

  /// Accent for text, and behind text. Meets 4.5:1 in both modes.
  Color get accentStrong => Color(dark ? 0xFFF29A75 : 0xFFC23F17);
  Color get accentSoft =>
      dark ? const Color(0x29F29A75) : const Color(0xFFF7EBE4);
  Color get onAccent => Color(dark ? 0xFF1C1512 : 0xFFFFFFFF);
  Color get barrier => dark ? const Color(0x8F000000) : const Color(0x521F1E1D);

  StatusColors status(StatusTone tone) => switch (tone) {
        StatusTone.success => dark
            ? const StatusColors(Color(0xFF86C795), Color(0x1F86C795))
            : const StatusColors(Color(0xFF2F6F43), Color(0xFFEAF3E6)),
        StatusTone.warning => dark
            ? const StatusColors(Color(0xFFE0B96A), Color(0x1FE0B96A))
            : const StatusColors(Color(0xFF85560C), Color(0xFFF8EEDA)),
        StatusTone.danger => dark
            ? const StatusColors(Color(0xFFEC8F7F), Color(0x1FEC8F7F))
            : const StatusColors(Color(0xFFB3341C), Color(0xFFFBEAE4)),
        StatusTone.info => dark
            ? const StatusColors(Color(0xFF8FB8DE), Color(0x1F8FB8DE))
            : const StatusColors(Color(0xFF2B5D8A), Color(0xFFE6EEF5)),
        StatusTone.queued => dark
            ? const StatusColors(Color(0xFFB9A8DB), Color(0x1FB9A8DB))
            : const StatusColors(Color(0xFF6A5495), Color(0xFFEFEAF6)),
        StatusTone.neutral => dark
            ? const StatusColors(Color(0xFFB4B7BB), Color(0xFF2B2D31))
            : const StatusColors(Color(0xFF57544D), Color(0xFFEFECE2)),
      };
}

class StatusColors {
  const StatusColors(this.text, this.background);
  final Color text, background;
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

const _font = 'Inter';
const _tight = TextStyle(letterSpacing: 0);

ThemeData palette(bool dark) {
  final tokens = BlastoTokens.brightness(dark);
  final radius = BorderRadius.circular(buttonRadius);
  final shape = RoundedRectangleBorder(borderRadius: radius);
  const touch = Size(minTouchTarget, minTouchTarget);
  final colors = ColorScheme.fromSeed(
          seedColor: tokens.accent,
          brightness: dark ? Brightness.dark : Brightness.light)
      .copyWith(
          primary: tokens.accent,
          onPrimary: tokens.onAccent,
          secondary: tokens.accent,
          onSecondary: tokens.onAccent,
          secondaryContainer: tokens.hover,
          onSecondaryContainer: tokens.ink,
          surfaceTint: Colors.transparent,
          surface: tokens.canvas,
          onSurface: tokens.ink,
          onSurfaceVariant: tokens.muted,
          surfaceContainer: tokens.surface,
          surfaceContainerLow: tokens.sunken,
          surfaceContainerHigh: tokens.surface,
          surfaceContainerHighest: tokens.hover,
          outline: tokens.lineStrong,
          outlineVariant: tokens.line,
          error: tokens.status(StatusTone.danger).text,
          onError: tokens.onAccent);
  return ThemeData(
      colorScheme: colors,
      scaffoldBackgroundColor: tokens.canvas,
      canvasColor: tokens.canvas,
      dividerColor: tokens.line,
      cardColor: tokens.surface,
      fontFamily: _font,
      textTheme: const TextTheme(
          titleMedium: _tight,
          titleSmall: _tight,
          bodyLarge: _tight,
          bodyMedium: _tight,
          bodySmall: _tight,
          labelLarge: _tight,
          labelMedium: _tight),
      expansionTileTheme: ExpansionTileThemeData(
          iconColor: tokens.muted,
          collapsedIconColor: tokens.muted,
          textColor: tokens.ink,
          collapsedTextColor: tokens.ink),
      appBarTheme: AppBarTheme(
          backgroundColor: tokens.canvas,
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
          backgroundColor: tokens.surface,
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
              backgroundColor: tokens.accentStrong,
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
              foregroundColor: tokens.accentStrong,
              shape: shape)),
      iconButtonTheme: IconButtonThemeData(
          style: IconButton.styleFrom(
              minimumSize: touch, foregroundColor: tokens.soft)),
      chipTheme: ChipThemeData(
          backgroundColor: tokens.surface,
          selectedColor: tokens.accentSoft,
          labelStyle:
              TextStyle(fontFamily: _font, fontSize: 14, color: tokens.ink),
          side: BorderSide(color: tokens.line),
          shape: const StadiumBorder(),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4)),
      navigationBarTheme: NavigationBarThemeData(
          backgroundColor: tokens.surface,
          indicatorColor: tokens.accentSoft,
          elevation: 0,
          surfaceTintColor: Colors.transparent),
      drawerTheme: DrawerThemeData(
          backgroundColor: tokens.sunken,
          scrimColor: tokens.barrier,
          elevation: 0,
          shape: const RoundedRectangleBorder()),
      snackBarTheme: SnackBarThemeData(
          backgroundColor: tokens.surface,
          contentTextStyle:
              TextStyle(fontFamily: _font, fontSize: 14, color: tokens.ink),
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(cardRadius))),
      progressIndicatorTheme:
          ProgressIndicatorThemeData(color: tokens.accent),
      dividerTheme: DividerThemeData(color: tokens.line),
      listTileTheme: ListTileThemeData(
          iconColor: tokens.muted,
          selectedColor: tokens.ink,
          selectedTileColor: tokens.hover,
          minVerticalPadding: 12),
      segmentedButtonTheme: SegmentedButtonThemeData(
          style: ButtonStyle(
              minimumSize: const WidgetStatePropertyAll(touch),
              side: WidgetStatePropertyAll(BorderSide(color: tokens.lineStrong)),
              shape: WidgetStatePropertyAll(shape))),
      popupMenuTheme: PopupMenuThemeData(
          color: tokens.surface,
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
            border: Border.all(color: colors.text.withAlpha(90))),
        child: Text(label,
            style: TextStyle(
                color: colors.text,
                fontSize: 12,
                fontWeight: FontWeight.w600)),
      ),
    );
  }
}
