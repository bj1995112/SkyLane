import 'package:flutter/material.dart';

/// SkyLane design system: light + dark themes.
///
/// Light theme (default) follows the reference screenshot's direction:
/// warm cream canvas (#F6F2EA), white cards, black capsule for selected
/// segmented controls. Dark theme is a deep blue-grey canvas with the
/// same layout language. Both share accent/status colours, card
/// layering, tabular numbers and status dots. Every colour value here
/// is SkyLane's own clean-room redraw.
///
/// Neutral surfaces/text live in [SkyPalette] (a [ThemeExtension]) and
/// are read via `context.palette`; accent/status colours are shared
/// mid-tone constants in [AppColors] that stay legible on both themes.
///
/// Fonts: Space Grotesk for UI text and JetBrains Mono for numbers
/// are declared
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
    required this.primaryGradientMid,
    required this.primaryGradientEnd,
    required this.primarySolid,
    required this.accentCyan,
    required this.glassBackground,
    required this.frost,
    required this.success,
    required this.warning,
    required this.danger,
    required this.shadowColor,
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

  /// Primary action gradient stops (violet -> indigo -> cyan, 135deg)
  /// and its solid twin.
  final Color primaryGradientStart;
  final Color primaryGradientMid;
  final Color primaryGradientEnd;
  final Color primarySolid;

  /// Cyan accent paired with the primary indigo.
  final Color accentCyan;

  /// Frosted-glass fill for the floating bottom navigation.
  final Color glassBackground;

  /// Translucent overlay fill (menus, floating panels).
  final Color frost;

  /// Theme-tuned status colours.
  final Color success;
  final Color warning;
  final Color danger;

  /// Card shadow colour (alpha included).
  final Color shadowColor;

  /// 135deg primary gradient: start -> mid (45%) -> end.
  LinearGradient get primaryGradient => LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: <Color>[
          primaryGradientStart,
          primaryGradientMid,
          primaryGradientEnd,
        ],
        stops: const <double>[0, 0.45, 1],
      );

  /// Warm cream light theme (default, screenshot-aligned direction).
  static const SkyPalette light = SkyPalette(
    background: Color(0xFFF6F2EA),
    backgroundRaised: Color(0xFFEFE8DC),
    surface: Color(0xFFFFFFFF),
    surfaceElevated: Color(0xFFFBF7F0),
    surfaceMuted: Color(0xFFEFE8DC),
    border: Color(0x143C2814),
    borderStrong: Color(0x243C2814),
    textPrimary: Color(0xFF231B14),
    textSecondary: Color(0xFF7A6B5C),
    textMuted: Color(0xFF6B5D4F),
    capsuleSelected: Color(0xFF231B14),
    capsuleSelectedText: Color(0xFFF6F2EA),
    capsuleTrack: Color(0xFFEFE8DC),
    sheetBackground: Color(0xFFEFE8DC),
    primaryGradientStart: Color(0xFF7B79FF),
    primaryGradientMid: Color(0xFF4F46E5),
    primaryGradientEnd: Color(0xFF22D3EE),
    primarySolid: Color(0xFF4F46E5),
    accentCyan: Color(0xFF0891B2),
    glassBackground: Color(0xF0FFFDF9),
    frost: Color(0x80FFFDF9),
    success: Color(0xFF16A34A),
    warning: Color(0xFFD97706),
    danger: Color(0xFFF87171),
    shadowColor: Color(0x593C2814),
  );

  /// Deep blue-grey dark theme.
  static const SkyPalette dark = SkyPalette(
    background: Color(0xFF07080F),
    backgroundRaised: Color(0xFF0C0E18),
    surface: Color(0x16FFFFFF),
    surfaceElevated: Color(0x23FFFFFF),
    surfaceMuted: Color(0xFF0C0E18),
    border: Color(0x14FFFFFF),
    borderStrong: Color(0x24FFFFFF),
    textPrimary: Color(0xFFF2F3FA),
    textSecondary: Color(0xFF9399B2),
    textMuted: Color(0xFF7C8399),
    capsuleSelected: Color(0xFFF2F3FA),
    capsuleSelectedText: Color(0xFF07080F),
    capsuleTrack: Color(0x23FFFFFF),
    sheetBackground: Color(0xFF0C0E18),
    primaryGradientStart: Color(0xFF7B79FF),
    primaryGradientMid: Color(0xFF4F46E5),
    primaryGradientEnd: Color(0xFF22D3EE),
    primarySolid: Color(0xFF6D6BFF),
    accentCyan: Color(0xFF22D3EE),
    glassBackground: Color(0xEB0C0E18),
    frost: Color(0x6B1E2134),
    success: Color(0xFF34D399),
    warning: Color(0xFFFBBF24),
    danger: Color(0xFFF87171),
    shadowColor: Color(0xB3000000),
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
    Color? primaryGradientMid,
    Color? primaryGradientEnd,
    Color? primarySolid,
    Color? accentCyan,
    Color? glassBackground,
    Color? frost,
    Color? success,
    Color? warning,
    Color? danger,
    Color? shadowColor,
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
      primaryGradientMid: primaryGradientMid ?? this.primaryGradientMid,
      primaryGradientEnd: primaryGradientEnd ?? this.primaryGradientEnd,
      primarySolid: primarySolid ?? this.primarySolid,
      accentCyan: accentCyan ?? this.accentCyan,
      glassBackground: glassBackground ?? this.glassBackground,
      frost: frost ?? this.frost,
      success: success ?? this.success,
      warning: warning ?? this.warning,
      danger: danger ?? this.danger,
      shadowColor: shadowColor ?? this.shadowColor,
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
      primaryGradientMid: mix(primaryGradientMid, other.primaryGradientMid),
      primaryGradientEnd: mix(primaryGradientEnd, other.primaryGradientEnd),
      primarySolid: mix(primarySolid, other.primarySolid),
      accentCyan: mix(accentCyan, other.accentCyan),
      glassBackground: mix(glassBackground, other.glassBackground),
      frost: mix(frost, other.frost),
      success: mix(success, other.success),
      warning: mix(warning, other.warning),
      danger: mix(danger, other.danger),
      shadowColor: mix(shadowColor, other.shadowColor),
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
  static const Color accent = Color(0xFF0891B2);

  /// Secondary accent: mint, used for upload / healthy states.
  static const Color accentMint = Color(0xFF16A34A);

  /// Tertiary accent: soft blue for informational highlights.
  static const Color accentBlue = Color(0xFF4F46E5);

  /// Accent for strategy / policy surfaces.
  static const Color accentViolet = Color(0xFF6D6BFF);

  static const Color success = Color(0xFF16A34A);
  static const Color warning = Color(0xFFD97706);
  static const Color danger = Color(0xFFF87171);
  static const Color neutral = Color(0xFF7C8399);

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
  static const double page = 16;

  /// Vertical gap between stacked cards (~3% of a 390-wide screen).
  static const double cardGap = 12;

  /// Inner padding of a full-width content card (measured).
  static const double cardPadding = 18;

  /// Coloured rounded-square icon tile in card/row headers
  /// (~8% of a 390-wide screen).
  static const double iconTile = 32;

  /// Standard list-row height inside a card (measured node row).
  static const double rowHeight = 64;

  /// Bottom offset that clears the floating bottom navigation
  /// (70 tall + 10 bottom gap, plus a 2px breathing margin).
  /// Toasts sit this far above the safe-area bottom edge.
  static const double floatingNavClearance = 82;
}

/// Shared motion tokens. Widgets must still honour
/// `MediaQuery.disableAnimations` (reduced motion) at use sites.
class AppMotion {
  const AppMotion._();

  /// Tab/page switch: fade-in with a slight rise.
  static const Duration pageSwitch = Duration(milliseconds: 350);
  static const Curve pageSwitchCurve = Curves.easeOutCubic;

  /// Rise distance for the page-switch entrance, as a fraction of
  /// the page height (SlideTransition offset units).
  static const double pageSwitchRise = 0.025;
}

/// Corner-radius scale.
class AppRadius {
  const AppRadius._();

  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 20;
  static const double pill = 999;

  /// Content card corner (measured spec).
  static const double card = 20;

  /// Inner/nested card corner.
  static const double innerCard = 18;

  /// Bottom sheet top corner.
  static const double sheet = 30;

  /// Floating bottom navigation corner.
  static const double nav = 26;

  /// Strategy tile corner (measured).
  static const double tile = 20;

  /// Add-entry grid tile corner.
  static const double gridTile = 16;

  /// Segmented control container / button corners.
  static const double seg = 14;
  static const double segButton = 10;

  /// Primary button corner.
  static const double button = 13;
}

/// Font families with graceful system fallbacks.
class AppFonts {
  const AppFonts._();

  static const String ui = 'Space Grotesk';
  static const List<String> uiFallback = <String>[
    'Inter',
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
      primary: palette.primarySolid,
      onPrimary: Colors.white,
      secondary: palette.accentCyan,
      onSecondary: Colors.white,
      error: palette.danger,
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
              ? palette.primarySolid
              : palette.surfaceElevated,
        ),
        trackOutlineColor: WidgetStateProperty.resolveWith<Color>(
          (Set<WidgetState> states) => states.contains(WidgetState.selected)
              ? palette.primarySolid
              : palette.borderStrong,
        ),
      ),
      // Primary-button morphology for plain FilledButtons: solid twin
      // of the primary gradient, white label, 13px corner (the
      // gradient itself lives in SkyPrimaryButton, since ButtonStyle
      // backgrounds are flat colours). Explicit per-button styles
      // still win over this theme.
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: palette.primarySolid,
          foregroundColor: Colors.white,
          disabledBackgroundColor: palette.surfaceElevated,
          disabledForegroundColor: palette.textMuted,
          minimumSize: const Size(0, 50),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.xl,
            vertical: AppSpacing.md,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.button),
          ),
          textStyle: const TextStyle(
            fontFamily: AppFonts.ui,
            fontFamilyFallback: AppFonts.uiFallback,
            fontSize: 15,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor:
            isDark ? palette.surfaceElevated : palette.capsuleSelected,
        contentTextStyle: TextStyle(
          color: isDark ? palette.textPrimary : palette.capsuleSelectedText,
        ),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: palette.sheetBackground,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(AppRadius.sheet),
          ),
        ),
      ),
    );
  }
}
