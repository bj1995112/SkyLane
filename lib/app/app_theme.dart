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
/// Material 3 design-token layers (single source of truth):
/// * reference tokens: raw values in [AppColors] / [AppSpacing] /
///   [AppRadius] / [AppType] / [AppMotion] below;
/// * system tokens: semantic roles in [SkyPalette] (surface / onSurface
///   equivalents, primary, error, status) plus the M3 [ColorScheme]
///   built from it in [AppTheme];
/// * component tokens: card/sheet/nav/button radii, row height and
///   icon-tile size in [AppRadius] / [AppSpacing].
/// Pages and widgets must reference tokens, never raw hex colours,
/// font sizes, radii or animation durations, so a token change
/// restyles the whole app without touching layout code.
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
    required this.onPrimary,
    required this.accentCyan,
    required this.onAccent,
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

  /// Text/icon colour on [primarySolid] (M3 onPrimary). Dark theme
  /// uses near-black: white on the lifted dark primary is only
  /// 4.04:1, near-black is 4.95:1 (WCAG AA for normal text).
  final Color onPrimary;

  /// Cyan accent paired with the primary indigo.
  final Color accentCyan;

  /// Text/icon colour on [accentCyan] (M3 onSecondary).
  final Color onAccent;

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

  /// Status colour for a 0-100 health / quality score, tuned
  /// per theme (light values pass WCAG AA on white; the old
  /// shared AppColors.danger was 2.77:1 on light surfaces).
  Color scoreColor(int score) {
    if (score >= 90) return success;
    if (score >= 75) return accentCyan;
    if (score >= 55) return warning;
    return danger;
  }

  /// Status colour for a round-trip latency in milliseconds.
  Color latencyColor(int latencyMs) {
    if (latencyMs <= 0) return textMuted;
    if (latencyMs < 80) return success;
    if (latencyMs < 160) return accentCyan;
    if (latencyMs < 280) return warning;
    return danger;
  }

  /// Status colour for a packet-loss percentage.
  Color lossColor(double lossPercent) {
    if (lossPercent < 0.5) return success;
    if (lossPercent < 2) return warning;
    return danger;
  }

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
    // Darkened from #7A6B5C: bodySmall/caption on surfaceMuted
    // (#EFE8DC) was 4.22:1, below WCAG AA; #6E5F50 is 5.05:1
    // there and 5.51:1 on the cream canvas.
    textSecondary: Color(0xFF6E5F50),
    textMuted: Color(0xFF6B5D4F),
    capsuleSelected: Color(0xFF231B14),
    capsuleSelectedText: Color(0xFFF6F2EA),
    capsuleTrack: Color(0xFFEFE8DC),
    sheetBackground: Color(0xFFEFE8DC),
    primaryGradientStart: Color(0xFF7B79FF),
    primaryGradientMid: Color(0xFF4F46E5),
    primaryGradientEnd: Color(0xFF22D3EE),
    primarySolid: Color(0xFF4F46E5),
    onPrimary: Color(0xFFFFFFFF),
    // Darkened from #0891B2 (3.68:1 on white) to pass WCAG AA
    // for normal text on light surfaces (5.36:1).
    accentCyan: Color(0xFF0E7490),
    onAccent: Color(0xFFFFFFFF),
    glassBackground: Color(0xF0FFFDF9),
    frost: Color(0x80FFFDF9),
    // Status colours darkened to WCAG AA not just on white
    // cards but on the cream canvas and muted chips too
    // (green-800 / amber-800 / red-700: >=5.3:1 on surfaceMuted,
    // >=6.3:1 on canvas); hues kept.
    success: Color(0xFF166534),
    warning: Color(0xFF92400E),
    danger: Color(0xFFB91C1C),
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
    onPrimary: Color(0xFF07080F),
    accentCyan: Color(0xFF22D3EE),
    onAccent: Color(0xFF07080F),
    glassBackground: Color(0xEB0C0E18),
    frost: Color(0x6B1E2134),
    success: Color(0xFF34D399),
    warning: Color(0xFFFBBF24),
    danger: Color(0xFFF87171),
    shadowColor: Color(0xB3000000),
  );

  /// Indigo night: deep indigo canvas, lifted indigo primary.
  static const SkyPalette indigoNight = SkyPalette(
    background: Color(0xFF0B1026),
    backgroundRaised: Color(0xFF111736),
    surface: Color(0x1AFFFFFF),
    surfaceElevated: Color(0x26FFFFFF),
    surfaceMuted: Color(0xFF111736),
    border: Color(0x1AFFFFFF),
    borderStrong: Color(0x33FFFFFF),
    textPrimary: Color(0xFFEEF0FF),
    textSecondary: Color(0xFFA5ABD6),
    textMuted: Color(0xFF8B92BE),
    capsuleSelected: Color(0xFFEEF0FF),
    capsuleSelectedText: Color(0xFF0B1026),
    capsuleTrack: Color(0x26FFFFFF),
    sheetBackground: Color(0xFF111736),
    primaryGradientStart: Color(0xFFA5B4FC),
    primaryGradientMid: Color(0xFF6366F1),
    primaryGradientEnd: Color(0xFF22D3EE),
    primarySolid: Color(0xFFA5B4FC),
    onPrimary: Color(0xFF0B1026),
    accentCyan: Color(0xFF22D3EE),
    onAccent: Color(0xFF0B1026),
    glassBackground: Color(0xEB111736),
    frost: Color(0x6B232A52),
    success: Color(0xFF34D399),
    warning: Color(0xFFFBBF24),
    danger: Color(0xFFF87171),
    shadowColor: Color(0xB3000000),
  );

  /// Forest: pale green light canvas, emerald primary. Light like
  /// cream/custom so only deepSpace/indigoNight are dark themes
  /// (the old deep-green version made most themes read as black).
  static const SkyPalette forest = SkyPalette(
    background: Color(0xFFEEF5EC),
    backgroundRaised: Color(0xFFDFECDA),
    surface: Color(0xFFFFFFFF),
    surfaceElevated: Color(0xFFF7FBF5),
    surfaceMuted: Color(0xFFDFECDA),
    border: Color(0x14142A1A),
    borderStrong: Color(0x24142A1A),
    textPrimary: Color(0xFF14231A),
    textSecondary: Color(0xFF43584A),
    textMuted: Color(0xFF3E5245),
    capsuleSelected: Color(0xFF14231A),
    capsuleSelectedText: Color(0xFFEEF5EC),
    capsuleTrack: Color(0xFFDFECDA),
    sheetBackground: Color(0xFFDFECDA),
    primaryGradientStart: Color(0xFF059669),
    primaryGradientMid: Color(0xFF047857),
    primaryGradientEnd: Color(0xFF0D9488),
    primarySolid: Color(0xFF047857),
    onPrimary: Color(0xFFFFFFFF),
    accentCyan: Color(0xFF0F766E),
    onAccent: Color(0xFFFFFFFF),
    glassBackground: Color(0xF0F7FBF5),
    frost: Color(0x80F7FBF5),
    success: Color(0xFF166534),
    warning: Color(0xFF92400E),
    danger: Color(0xFFB91C1C),
    shadowColor: Color(0x59142A1A),
  );

  /// Generates a full light palette from a custom seed colour
  /// (Material 3 seed-colour idea, SkyLane token roles): the seed
  /// hue tints the canvas/text, the primary is darkened until it
  /// meets WCAG AA on white, and the accent is a hue-shifted twin.
  factory SkyPalette.fromSeed(Color seed) {
    final HSLColor hsl = HSLColor.fromColor(seed);
    final double hue = hsl.hue;
    final double sat = hsl.saturation.clamp(0.35, 0.85);
    Color tone(double h, double s, double l, [double a = 1]) =>
        HSLColor.fromAHSL(a, h % 360, s.clamp(0, 1), l.clamp(0, 1)).toColor();
    double luminance(Color c) => c.computeLuminance();
    final Color background = tone(hue, sat * 0.35, 0.965);
    // Darken a tone until AA (4.5:1) against the tinted canvas
    // (which also covers white card surfaces).
    Color aaOnCanvas(double h, double s, double startL) {
      double l = startL;
      Color c = tone(h, s, l);
      while (l > 0.08 &&
          ((luminance(background) + 0.05) / (luminance(c) + 0.05)) < 4.5) {
        l -= 0.02;
        c = tone(h, s, l);
      }
      return c;
    }

    final Color primary = aaOnCanvas(hue, sat, 0.42);
    final Color accent = aaOnCanvas(hue + 40, sat, 0.40);
    final Color textPrimary = tone(hue, 0.28, 0.13);
    return SkyPalette(
      background: background,
      backgroundRaised: tone(hue, sat * 0.35, 0.925),
      surface: const Color(0xFFFFFFFF),
      surfaceElevated: tone(hue, sat * 0.30, 0.98),
      surfaceMuted: tone(hue, sat * 0.35, 0.925),
      border: tone(hue, 0.30, 0.16, 0.08),
      borderStrong: tone(hue, 0.30, 0.16, 0.14),
      textPrimary: textPrimary,
      textSecondary: tone(hue, 0.20, 0.36),
      textMuted: tone(hue, 0.18, 0.33),
      capsuleSelected: textPrimary,
      capsuleSelectedText: background,
      capsuleTrack: tone(hue, sat * 0.35, 0.925),
      sheetBackground: tone(hue, sat * 0.35, 0.925),
      primaryGradientStart: tone(hue, sat, 0.62),
      primaryGradientMid: primary,
      primaryGradientEnd: accent,
      primarySolid: primary,
      onPrimary: const Color(0xFFFFFFFF),
      accentCyan: accent,
      onAccent: const Color(0xFFFFFFFF),
      glassBackground: tone(hue, sat * 0.25, 0.99, 0.94),
      frost: tone(hue, sat * 0.25, 0.99, 0.5),
      success: const Color(0xFF166534),
      warning: const Color(0xFF92400E),
      danger: const Color(0xFFB91C1C),
      shadowColor: tone(hue, 0.30, 0.16, 0.35),
    );
  }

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
    Color? onPrimary,
    Color? accentCyan,
    Color? onAccent,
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
      onPrimary: onPrimary ?? this.onPrimary,
      accentCyan: accentCyan ?? this.accentCyan,
      onAccent: onAccent ?? this.onAccent,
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
      onPrimary: mix(onPrimary, other.onPrimary),
      accentCyan: mix(accentCyan, other.accentCyan),
      onAccent: mix(onAccent, other.onAccent),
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

  /// Legacy shared status tones. Do NOT use for text/icons:
  /// danger is only 2.77:1 on light surfaces. Use
  /// `context.palette.success/warning/danger` (AA per theme).
  /// Kept only so categorical/brand painters have a reference.
  @Deprecated('Use context.palette status colours (AA per theme)')
  static const Color success = Color(0xFF16A34A);
  @Deprecated('Use context.palette status colours (AA per theme)')
  static const Color warning = Color(0xFFD97706);
  @Deprecated('Use context.palette status colours (AA per theme)')
  static const Color danger = Color(0xFFF87171);
  static const Color neutral = Color(0xFF7C8399);

  /// Pure white/black for overlays, QR/camera surfaces and text on
  /// saturated fills. Prefer [SkyPalette.onPrimary] on primary fills.
  static const Color white = Color(0xFFFFFFFF);
  static const Color black = Color(0xFF000000);
  static const Color transparent = Color(0x00000000);

  /// White at 85% (text on gradient / photo surfaces).
  static const Color white85 = Color(0xD9FFFFFF);
  static const Color white70 = Color(0xB3FFFFFF);
  static const Color black45 = Color(0x73000000);
  static const Color black54 = Color(0x8A000000);

  /// Categorical palette for icon tiles, flow actions, scene and
  /// chart series. Saturated glyph on a tint of itself; these are
  /// reference tokens, not text colours — body text uses the
  /// AA-checked [SkyPalette] status colours instead.
  static const Color catIndigo = Color(0xFF4F46E5);
  static const Color catCyan = Color(0xFF0891B2);
  static const Color catGreen = Color(0xFF3E9B4F);
  static const Color catGreenStrong = Color(0xFF16A34A);
  static const Color catAmber = Color(0xFFD97706);
  static const Color catAmberSoft = Color(0xFFE8A13A);
  static const Color catRed = Color(0xFFD64545);
  static const Color catBlue = Color(0xFF2563EB);
  static const Color catTeal = Color(0xFF0D9488);
  static const Color catOrange = Color(0xFFEA580C);
  static const Color catViolet = Color(0xFF7C3AED);
  static const Color catVioletSoft = Color(0xFF7C5CD6);
  static const Color catPink = Color(0xFFDB2777);
  static const Color catSlate = Color(0xFF64748B);

  /// Deep gradient stops for the floating navigation capsule.
  static const Color navGradientStart = Color(0xFF0E3A4A);
  static const Color navGradientEnd = Color(0xFF123E33);

  /// Legacy helpers without a BuildContext: delegate to the
  /// light palette (AA on light). Prefer
  /// `context.palette.scoreColor/latencyColor/lossColor` so
  /// dark themes get their lifted tones.
  static Color scoreColor(int score) => SkyPalette.light.scoreColor(score);
  static Color latencyColor(int latencyMs) =>
      SkyPalette.light.latencyColor(latencyMs);
  static Color lossColor(double lossPercent) =>
      SkyPalette.light.lossColor(lossPercent);
}

/// Spacing scale (logical pixels).
class AppSpacing {
  const AppSpacing._();

  /// 4dp-grid scale with the half-steps the measured layout uses.
  static const double xxs = 2;
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
  static const double xxl = 32;
  static const double page = 16;

  /// Half-step / measured values, named by size so existing layout
  /// measurements stay exact while remaining single-sourced.
  static const double s1 = 1;
  static const double s3 = 3;
  static const double s5 = 5;
  static const double s6 = 6;
  static const double s7 = 7;
  static const double s9 = 9;
  static const double s10 = 10;
  static const double s11 = 11;
  static const double s13 = 13;
  static const double s14 = 14;
  static const double s18 = 18;
  static const double s20 = 20;
  static const double s22 = 22;
  static const double s26 = 26;
  static const double s28 = 28;
  static const double s40 = 40;
  static const double s52 = 52;

  /// Bottom page padding clearing the floating navigation.
  static const double pageBottom = 110;

  /// Vertical gap between stacked cards (~3% of a 390-wide screen).
  static const double cardGap = 12;

  /// Inner padding of a full-width content card (measured).
  static const double cardPadding = 18;

  /// Coloured rounded-square icon tile in card/row headers
  /// (~8% of a 390-wide screen).
  static const double iconTile = 32;

  /// Standard list-row height inside a card (measured node row).
  static const double rowHeight = 64;

  /// Floating bottom navigation geometry, single-sourced here so
  /// the bar (app_shell) and anything floating above it cannot
  /// drift apart: 70 tall at 1x text, growing by up to 24 as the
  /// text scale goes to 2x, hovering [floatingNavBottomGap] above
  /// the bottom safe area.
  static const double floatingNavBaseHeight = 70;
  static const double floatingNavBottomGap = s10;

  static double floatingNavHeight(double textScale) =>
      floatingNavBaseHeight + (textScale - 1).clamp(0, 1) * 24;

  /// Bottom offset that clears the floating bottom navigation at
  /// 1x text (70 tall + 10 bottom gap, plus a 2px breathing
  /// margin). Toasts sit this far above the safe-area bottom
  /// edge. NOTE: this is the 1x value only — at larger text
  /// scales the bar is taller (see [floatingNavHeight]), so
  /// in-body floating elements should use
  /// `context.bottomAboveFloatingNav`, which reads the bar's
  /// real top edge from the Scaffold instead of recomputing it.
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

  /// Duration scale (M3 short/medium/long, measured values kept).
  static const Duration micro = Duration(milliseconds: 180);
  static const Duration quick = Duration(milliseconds: 200);
  static const Duration standard = Duration(milliseconds: 240);
  static const Duration emphasized = Duration(milliseconds: 280);
  static const Duration medium = Duration(milliseconds: 300);
  static const Duration slow = Duration(milliseconds: 400);
  static const Duration feedbackDelay = Duration(milliseconds: 900);

  /// Toast / snackbar dwell time.
  static const Duration toast = Duration(milliseconds: 2400);

  /// Per-item stagger steps for list/diagnostic entrances.
  static const int staggerStepMs = 90;
  static const int staggerStepLongMs = 260;

  /// Reduced-motion gate: returns [Duration.zero] when the
  /// system asks to disable animations, else [duration].
  /// Every Animated* use site should route through this (or
  /// check `context.reduceMotion` for repeating controllers).
  static Duration effective(BuildContext context, Duration duration) =>
      MediaQuery.disableAnimationsOf(context) ? Duration.zero : duration;

  /// Easing tokens.
  static const Curve easeOut = Curves.easeOutCubic;
  static const Curve easeIn = Curves.easeInCubic;
  static const Curve easeInOut = Curves.easeInOut;
}

/// Corner-radius scale.
class AppRadius {
  const AppRadius._();

  static const double micro = 2;
  static const double tiny = 3;
  static const double xxs = 4;
  static const double sm = 8;
  static const double chip = 9;
  static const double iconTile = 11;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 20;
  static const double xxl = 24;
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

/// Type scale (font sizes, logical pixels). Inline styles must use
/// these tokens; [AppText] bundles size+weight+colour per role.
class AppType {
  const AppType._();

  static const double micro = 10;
  static const double labelSmall = 10.5;
  static const double label = 11;
  static const double caption = 12;
  static const double labelLarge = 12;
  static const double bodySmall = 12.5;
  static const double bodyCompact = 13;
  static const double bodyRelaxed = 13.5;
  static const double body = 14;
  static const double title = 15;
  static const double bodyStrong = 16;
  static const double bodyLarge = 17;
  static const double subtitle = 18;
  static const double section = 19;
  static const double sectionLarge = 20;
  static const double metric = 21;
  static const double metricLarge = 22;
  static const double metricXLarge = 24;
  static const double pageTitle = 26;
  static const double heroSmall = 30;
  static const double hero = 32;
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
      fontSize: AppType.pageTitle,
      fontWeight: FontWeight.w700,
      height: 1.15,
      color: color ?? palette.textPrimary,
    );
  }

  TextStyle sectionTitle([Color? color]) {
    return TextStyle(
      fontFamily: AppFonts.ui,
      fontFamilyFallback: AppFonts.uiFallback,
      fontSize: AppType.title,
      fontWeight: FontWeight.w600,
      height: 1.25,
      color: color ?? palette.textPrimary,
    );
  }

  TextStyle body([Color? color]) {
    return TextStyle(
      fontFamily: AppFonts.ui,
      fontFamilyFallback: AppFonts.uiFallback,
      fontSize: AppType.body,
      fontWeight: FontWeight.w400,
      height: 1.45,
      color: color ?? palette.textPrimary,
    );
  }

  TextStyle bodySmall([Color? color]) {
    return TextStyle(
      fontFamily: AppFonts.ui,
      fontFamilyFallback: AppFonts.uiFallback,
      fontSize: AppType.bodySmall,
      fontWeight: FontWeight.w400,
      height: 1.4,
      color: color ?? palette.textSecondary,
    );
  }

  TextStyle caption([Color? color]) {
    return TextStyle(
      fontFamily: AppFonts.ui,
      fontFamilyFallback: AppFonts.uiFallback,
      fontSize: AppType.caption,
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
/// Selectable app themes. [cream] is the default light theme,
/// [deepSpace] the original dark theme; [custom] generates a whole
/// palette from a user-picked seed colour. [system] follows the OS
/// (cream in light mode, deep space in dark mode) and preserves the
/// pre-multi-theme behaviour for existing users.
enum SkyThemeId {
  cream,
  deepSpace,
  indigoNight,
  forest,
  custom,
  system;

  static SkyThemeId parse(String? name, {String legacyMode = 'light'}) {
    for (final SkyThemeId id in SkyThemeId.values) {
      if (id.name == name) return id;
    }
    // Migrate the old light/dark/system setting.
    return switch (legacyMode) {
      'dark' => SkyThemeId.deepSpace,
      'system' => SkyThemeId.system,
      _ => SkyThemeId.cream,
    };
  }

  String get label => switch (this) {
        SkyThemeId.cream => '奶油米',
        SkyThemeId.deepSpace => '深空黑',
        SkyThemeId.indigoNight => '靛蓝夜',
        SkyThemeId.forest => '森绿',
        SkyThemeId.custom => '自定义主色',
        SkyThemeId.system => '跟随系统',
      };

  Brightness get brightness => switch (this) {
        SkyThemeId.cream ||
        SkyThemeId.forest ||
        SkyThemeId.custom =>
          Brightness.light,
        SkyThemeId.deepSpace || SkyThemeId.indigoNight => Brightness.dark,
        SkyThemeId.system => Brightness.light,
      };

  SkyPalette palette(Color customSeed) => switch (this) {
        SkyThemeId.cream || SkyThemeId.system => SkyPalette.light,
        SkyThemeId.deepSpace => SkyPalette.dark,
        SkyThemeId.indigoNight => SkyPalette.indigoNight,
        SkyThemeId.forest => SkyPalette.forest,
        SkyThemeId.custom => SkyPalette.fromSeed(customSeed),
      };
}

class AppTheme {
  const AppTheme._();

  static ThemeData light() => _build(SkyPalette.light, Brightness.light);

  static ThemeData dark() => _build(SkyPalette.dark, Brightness.dark);

  /// Theme for a selected [SkyThemeId]; [customSeed] only affects
  /// [SkyThemeId.custom].
  static ThemeData of(SkyThemeId id, {required Color customSeed}) =>
      _build(id.palette(customSeed), id.brightness);

  static ThemeData _build(SkyPalette palette, Brightness brightness) {
    final bool isDark = brightness == Brightness.dark;
    // Full M3 system-token mapping from the palette, so stock
    // Material widgets and SkyLane widgets share one colour story.
    final ColorScheme scheme = ColorScheme(
      brightness: brightness,
      primary: palette.primarySolid,
      onPrimary: palette.onPrimary,
      primaryContainer: palette.surfaceMuted,
      onPrimaryContainer: palette.textPrimary,
      secondary: palette.accentCyan,
      onSecondary: palette.onAccent,
      secondaryContainer: palette.surfaceMuted,
      onSecondaryContainer: palette.textPrimary,
      tertiary: palette.primaryGradientStart,
      onTertiary: palette.onPrimary,
      tertiaryContainer: palette.surfaceMuted,
      onTertiaryContainer: palette.textPrimary,
      error: palette.danger,
      onError: isDark ? palette.background : AppColors.white,
      errorContainer: palette.surfaceMuted,
      onErrorContainer: palette.danger,
      surface: palette.surface,
      onSurface: palette.textPrimary,
      surfaceDim: palette.background,
      surfaceBright: palette.surfaceElevated,
      surfaceContainerLowest: palette.background,
      surfaceContainerLow: palette.surface,
      surfaceContainer: palette.surfaceElevated,
      surfaceContainerHigh: palette.surfaceMuted,
      surfaceContainerHighest: palette.backgroundRaised,
      onSurfaceVariant: palette.textSecondary,
      outline: palette.borderStrong,
      outlineVariant: palette.border,
      inverseSurface: palette.capsuleSelected,
      onInverseSurface: palette.capsuleSelectedText,
      inversePrimary: palette.primaryGradientStart,
      shadow: palette.shadowColor,
      scrim: AppColors.black,
    );

    final AppText text = AppText(palette);
    final TextTheme textTheme = TextTheme(
      displayLarge: text.numeric(size: AppType.hero),
      headlineLarge: text.pageTitle(),
      headlineMedium: text.pageTitle(),
      titleLarge: text.sectionTitle().copyWith(fontSize: AppType.subtitle),
      titleMedium: text.sectionTitle(),
      titleSmall: text.sectionTitle().copyWith(fontSize: AppType.body),
      bodyLarge: text.body().copyWith(fontSize: AppType.bodyStrong),
      bodyMedium: text.body(),
      bodySmall: text.bodySmall(),
      labelLarge: text.body().copyWith(
            fontSize: AppType.bodyCompact,
            fontWeight: FontWeight.w600,
          ),
      labelMedium: text.caption().copyWith(fontSize: AppType.labelLarge),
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
              ? AppColors.white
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
          foregroundColor: palette.onPrimary,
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
            fontSize: AppType.title,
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
          borderRadius: BorderRadius.circular(AppRadius.seg),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: palette.sheetBackground,
        surfaceTintColor: AppColors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(AppRadius.sheet),
          ),
        ),
      ),
    );
  }
}


/// `context.reduceMotion`: system reduced-motion setting.
extension SkyReduceMotionContext on BuildContext {
  bool get reduceMotion => MediaQuery.disableAnimationsOf(this);
}

/// `context.bottomAboveFloatingNav`: bottom offset (from the
/// screen's bottom edge) at which a floating element inside a
/// shell page sits fully above the floating bottom navigation,
/// with a 12px gap.
///
/// This reads `MediaQuery.padding.bottom`, NOT viewPadding: the
/// shell Scaffold uses `extendBody` with a bottomNavigationBar,
/// so Flutter strips the body's bottom viewPadding to zero and
/// instead reports padding.bottom as the bottom bar's full
/// height — safe-area inset + 10px hover gap + the bar's
/// text-scale-grown height (70 at 1x, 94 at 2x). That is the
/// bar's exact top edge at any text scale / safe area, which a
/// fixed clearance constant cannot reproduce (the old fixed
/// 82px offset slid under the grown bar at large text sizes,
/// leaving only a capsule's top half visible). On wide layouts
/// (left rail, no bottom bar) padding.bottom is just the safe
/// area, so the element rests 12px above it.
extension SkyFloatingNavContext on BuildContext {
  double get bottomAboveFloatingNav =>
      MediaQuery.paddingOf(this).bottom + AppSpacing.md;
}
