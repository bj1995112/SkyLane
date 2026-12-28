import 'package:flutter/material.dart';

/// SkyLane design system: light + dark themes.
///
/// Light theme (default) follows the reference screenshot's direction:
/// warm cream canvas, soft layered cards, black capsule for selected
/// segmented controls. Dark theme is a deep blue-grey canvas with the
/// same layout language. Both share accent/status colours, card
/// layering, tabular numbers and status dots. Every colour value here
/// is SkyLane's own clean-room redraw.
///
/// Neutral surfaces/text live in [SkyPalette] (a [ThemeExtension]) and
/// are read via `context.palette`; accent/status colours are shared
/// mid-tone constants in [AppColors] that stay legible on both themes.
///
/// Fonts: Inter for UI text and JetBrains Mono for numbers are declared
/// by family name with system fallbacks. No font binaries are bundled
/// yet (see the commented `fonts:` block in pubspec.yaml for how to add
/// them later); until then platform fonts are used and
/// [FontFeature.tabularFigures] keeps digits column-aligned.
class SkyPalette extends ThemeExtension<SkyPalette> {
  const SkyPalette({
    required this.background,
    required this.backgroundRaised,
    required this.surface,
    required this.surfaceElevated,
    required this.surfaceMuted,
    required this.border,
    required this.borderStrong,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.capsuleSelected,
    required this.capsuleSelectedText,
    required this.capsuleTrack,
    required this.sheetBackground,
    required this.primaryGradientStart,
    required this.primaryGradientEnd,
    required this.primarySolid,
  });

  /// App canvas behind all cards.
  final Color background;

  /// Slightly raised canvas tone (navigation rail, bottom bar).
  final Color backgroundRaised;

  /// Standard card surface.
  final Color surface;

  /// Card surface one step closer to the viewer (nested rows, inputs).
  final Color surfaceElevated;

  /// Recessed surface (wells, table headers, inactive chips).
  final Color surfaceMuted;

  /// Hairline card border.
  final Color border;

  /// Stronger border for selected / focused elements.
  final Color borderStrong;

  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;

  /// Selected segmented-control capsule (black on light, light on dark).
  final Color capsuleSelected;
  final Color capsuleSelectedText;

  /// Segmented-control track behind the capsule.
  final Color capsuleTrack;

  /// Bottom-sheet background.
  final Color sheetBackground;

  /// Primary action gradient (blue-violet -> cyan) and its solid twin.
  final Color primaryGradientStart;
  final Color primaryGradientEnd;
  final Color primarySolid;

  /// Warm cream light theme (default, screenshot-aligned direction).
  static const SkyPalette light = SkyPalette(
    background: Color(0xFFF4EEE1),
    backgroundRaised: Color(0xFFEEE5D3),
    surface: Color(0xFFFCF8EF),
    surfaceElevated: Color(0xFFF6EFE0),
    surfaceMuted: Color(0xFFF0E8D7),
    border: Color(0xFFE3D8C2),
    borderStrong: Color(0xFFC9B995),
    textPrimary: Color(0xFF211C12),
    textSecondary: Color(0xFF5F5747),
    textMuted: Color(0xFF8D8271),
    capsuleSelected: Color(0xFF171410),
    capsuleSelectedText: Color(0xFFF8F3E8),
    capsuleTrack: Color(0xFFEAE0CC),
    sheetBackground: Color(0xFFFBF6EA),
    primaryGradientStart: Color(0xFF5B5BD6),
    primaryGradientEnd: Color(0xFF35B6E8),
    primarySolid: Color(0xFF5457D6),
  );

  /// Deep blue-grey dark theme.
  static const SkyPalette dark = SkyPalette(
    background: Color(0xFF0A1119),
    backgroundRaised: Color(0xFF0D1621),
    surface: Color(0xFF121D2A),
    surfaceElevated: Color(0xFF182636),
    surfaceMuted: Color(0xFF0E1824),
    border: Color(0xFF22374D),
    borderStrong: Color(0xFF31506E),
    textPrimary: Color(0xFFE9F2F9),
    textSecondary: Color(0xFFA3B8C9),
    textMuted: Color(0xFF6E8699),
    capsuleSelected: Color(0xFFE9F2F9),
    capsuleSelectedText: Color(0xFF0D1621),
    capsuleTrack: Color(0xFF16232F),
    sheetBackground: Color(0xFF131F2C),
    primaryGradientStart: Color(0xFF5B5BD6),
    primaryGradientEnd: Color(0xFF35B6E8),
    primarySolid: Color(0xFF5457D6),
  );

  @override
  SkyPalette copyWith({
    Color? background,
    Color? backgroundRaised,
    Color? surface,
    Color? surfaceElevated,
    Color? surfaceMuted,
    Color? border,
    Color? borderStrong,
    Color? textPrimary,
    Color? textSecondary,
    Color? textMuted,
    Color? capsuleSelected,
    Color? capsuleSelectedText,
    Color? capsuleTrack,
    Color? sheetBackground,
    Color? primaryGradientStart,
    Color? primaryGradientEnd,
    Color? primarySolid,
  }) {
    return SkyPalette(
      background: background ?? this.background,
      backgroundRaised: backgroundRaised ?? this.backgroundRaised,
      surface: surface ?? this.surface,
      surfaceElevated: surfaceElevated ?? this.surfaceElevated,
      surfaceMuted: surfaceMuted ?? this.surfaceMuted,
      border: border ?? this.border,
      borderStrong: borderStrong ?? this.borderStrong,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textMuted: textMuted ?? this.textMuted,
      capsuleSelected: capsuleSelected ?? this.capsuleSelected,
      capsuleSelectedText: capsuleSelectedText ?? this.capsuleSelectedText,
      capsuleTrack: capsuleTrack ?? this.capsuleTrack,
      sheetBackground: sheetBackground ?? this.sheetBackground,
      primaryGradientStart: primaryGradientStart ?? this.primaryGradientStart,
      primaryGradientEnd: primaryGradientEnd ?? this.primaryGradientEnd,
      primarySolid: primarySolid ?? this.primarySolid,
    );
  }

  @override
  SkyPalette lerp(ThemeExtension<SkyPalette>? other, double t) {
    if (other is! SkyPalette) return this;
    Color mix(Color a, Color b) => Color.lerp(a, b, t) ?? a;
    return SkyPalette(
      background: mix(background, other.background),
      backgroundRaised: mix(backgroundRaised, other.backgroundRaised),
      surface: mix(surface, other.surface),
      surfaceElevated: mix(surfaceElevated, other.surfaceElevated),
      surfaceMuted: mix(surfaceMuted, other.surfaceMuted),
      border: mix(border, other.border),
      borderStrong: mix(borderStrong, other.borderStrong),
      textPrimary: mix(textPrimary, other.textPrimary),
      textSecondary: mix(textSecondary, other.textSecondary),
      textMuted: mix(textMuted, other.textMuted),
      capsuleSelected: mix(capsuleSelected, other.capsuleSelected),
      capsuleSelectedText: mix(capsuleSelectedText, other.capsuleSelectedText),
      capsuleTrack: mix(capsuleTrack, other.capsuleTrack),
      sheetBackground: mix(sheetBackground, other.sheetBackground),
      primaryGradientStart:
          mix(primaryGradientStart, other.primaryGradientStart),
      primaryGradientEnd: mix(primaryGradientEnd, other.primaryGradientEnd),
      primarySolid: mix(primarySolid, other.primarySolid),
    );
  }
}

/// `context.palette` shortcut for the active [SkyPalette].
extension SkyPaletteContext on BuildContext {
  SkyPalette get palette =>
      Theme.of(this).extension<SkyPalette>() ?? SkyPalette.light;
}

/// Shared accent / status colours. Mid-tone values chosen to stay
/// legible on both the cream light canvas and the dark canvas.
class AppColors {
  const AppColors._();

  /// Primary accent: sky cyan.
  static const Color accent = Color(0xFF0E9BB8);

  /// Secondary accent: mint, used for upload / healthy states.
  static const Color accentMint = Color(0xFF12A97B);

  /// Tertiary accent: soft blue for informational highlights.
  static const Color accentBlue = Color(0xFF3E7BFA);

  /// Accent for strategy / policy surfaces.
  static const Color accentViolet = Color(0xFF7A68E8);

  static const Color success = Color(0xFF12A97B);
  static const Color warning = Color(0xFFD98A1F);
  static const Color danger = Color(0xFFE0524D);
  static const Color neutral = Color(0xFF7E8B96);

  /// Colour for a 0-100 health / quality score.
  static Color scoreColor(int score) {
    if (score >= 90) return success;
    if (score >= 75) return accent;
    if (score >= 55) return warning;
    return danger;
  }

  /// Colour for a round-trip latency in milliseconds.
  static Color latencyColor(int latencyMs) {
    if (latencyMs <= 0) return neutral;
    if (latencyMs < 80) return success;
    if (latencyMs < 160) return accent;
    if (latencyMs < 280) return warning;
    return danger;
  }

  /// Colour for a packet-loss percentage.
  static Color lossColor(double lossPercent) {
    if (lossPercent < 0.5) return success;
    if (lossPercent < 2) return warning;
    return danger;
  }
}

/// Spacing scale (logical pixels).
class AppSpacing {
  const AppSpacing._();

  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
  static const double xxl = 32;
  static const double page = 20;
}

/// Corner-radius scale.
class AppRadius {
  const AppRadius._();

  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 20;
  static const double pill = 999;
}

/// Font families with graceful system fallbacks.
class AppFonts {
  const AppFonts._();

  static const String ui = 'Inter';
  static const List<String> uiFallback = <String>[
    'Roboto',
    'PingFang SC',
    'Microsoft YaHei',
    'sans-serif',
  ];

  static const String mono = 'JetBrains Mono';
  static const List<String> monoFallback = <String>[
    'Roboto Mono',
    'Menlo',
    'Consolas',
    'monospace',
  ];
}

/// Shared text styles, resolved against the active palette via
/// `AppText.of(context)`. Numeric styles always enable tabular figures
/// so columns of digits stay aligned even on fallback fonts.
class AppText {
  const AppText(this.palette);

  factory AppText.of(BuildContext context) => AppText(context.palette);

  final SkyPalette palette;

  static const List<FontFeature> _tabular = <FontFeature>[
    FontFeature.tabularFigures(),
  ];

  TextStyle pageTitle([Color? color]) {
    return TextStyle(
      fontFamily: AppFonts.ui,
      fontFamilyFallback: AppFonts.uiFallback,
      fontSize: 26,
      fontWeight: FontWeight.w700,
      height: 1.15,
      color: color ?? palette.textPrimary,
    );
  }

  TextStyle sectionTitle([Color? color]) {
    return TextStyle(
      fontFamily: AppFonts.ui,
      fontFamilyFallback: AppFonts.uiFallback,
      fontSize: 15,
      fontWeight: FontWeight.w600,
      height: 1.25,
      color: color ?? palette.textPrimary,
    );
  }

  TextStyle body([Color? color]) {
    return TextStyle(
      fontFamily: AppFonts.ui,
      fontFamilyFallback: AppFonts.uiFallback,
      fontSize: 14,
      fontWeight: FontWeight.w400,
      height: 1.45,
      color: color ?? palette.textPrimary,
    );
  }

  TextStyle bodySmall([Color? color]) {
    return TextStyle(
      fontFamily: AppFonts.ui,
      fontFamilyFallback: AppFonts.uiFallback,
      fontSize: 12.5,
      fontWeight: FontWeight.w400,
      height: 1.4,
      color: color ?? palette.textSecondary,
    );
  }

  TextStyle caption([Color? color]) {
    return TextStyle(
      fontFamily: AppFonts.ui,
      fontFamilyFallback: AppFonts.uiFallback,
      fontSize: 11.5,
      fontWeight: FontWeight.w500,
      height: 1.35,
      color: color ?? palette.textMuted,
    );
  }

  /// Monospaced numeric style (latency, throughput, IPs, ports).
  TextStyle mono({
    double size = 13,
    Color? color,
    FontWeight weight = FontWeight.w500,
  }) {
    return TextStyle(
      fontFamily: AppFonts.mono,
      fontFamilyFallback: AppFonts.monoFallback,
      fontSize: size,
      fontWeight: weight,
      height: 1.3,
      color: color ?? palette.textPrimary,
      fontFeatures: _tabular,
    );
  }

  /// UI-font numeric style with tabular figures (big metric values).
  TextStyle numeric({
    double size = 22,
    Color? color,
    FontWeight weight = FontWeight.w700,
  }) {
    return TextStyle(
      fontFamily: AppFonts.ui,
      fontFamilyFallback: AppFonts.uiFallback,
      fontSize: size,
      fontWeight: weight,
      height: 1.1,
      color: color ?? palette.textPrimary,
      fontFeatures: _tabular,
    );
  }
}

/// Builds the Material themes from the tokens above. Only long-stable
/// ThemeData slots are used; component styling is done by SkyLane's own
/// widgets so the theme stays resilient across Flutter versions.
class AppTheme {
  const AppTheme._();

  static ThemeData light() => _build(SkyPalette.light, Brightness.light);

  static ThemeData dark() => _build(SkyPalette.dark, Brightness.dark);

  static ThemeData _build(SkyPalette palette, Brightness brightness) {
    final bool isDark = brightness == Brightness.dark;
    final ColorScheme scheme = ColorScheme(
      brightness: brightness,
      primary: AppColors.accent,
      onPrimary: Colors.white,
      secondary: AppColors.accentMint,
      onSecondary: Colors.white,
      error: AppColors.danger,
      onError: Colors.white,
      surface: palette.surface,
      onSurface: palette.textPrimary,
      outline: palette.border,
    );

    final AppText text = AppText(palette);
    final TextTheme textTheme = TextTheme(
      headlineMedium: text.pageTitle(),
      titleMedium: text.sectionTitle(),
      bodyMedium: text.body(),
      bodySmall: text.bodySmall(),
      labelSmall: text.caption(),
    );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      extensions: <ThemeExtension<dynamic>>[palette],
      scaffoldBackgroundColor: palette.background,
      canvasColor: palette.background,
      dividerColor: palette.border,
      fontFamily: AppFonts.ui,
      fontFamilyFallback: AppFonts.uiFallback,
      textTheme: textTheme,
      iconTheme: IconThemeData(color: palette.textSecondary, size: 20),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith<Color>(
          (Set<WidgetState> states) => states.contains(WidgetState.selected)
              ? Colors.white
              : palette.textSecondary,
        ),
        trackColor: WidgetStateProperty.resolveWith<Color>(
          (Set<WidgetState> states) => states.contains(WidgetState.selected)
              ? AppColors.accentMint
              : palette.surfaceElevated,
        ),
        trackOutlineColor: WidgetStateProperty.resolveWith<Color>(
          (Set<WidgetState> states) => states.contains(WidgetState.selected)
              ? AppColors.accentMint
              : palette.borderStrong,
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: isDark
            ? palette.surfaceElevated
            : palette.capsuleSelected,
        contentTextStyle: TextStyle(
          color: isDark ? palette.textPrimary : palette.capsuleSelectedText,
        ),
        behavior: SnackBarBehavior.floating,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: palette.sheetBackground,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(24),
          ),
        ),
      ),
    );
  }
}
