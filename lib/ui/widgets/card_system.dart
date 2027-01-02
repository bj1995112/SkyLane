import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import 'card_style.dart';

export 'card_style.dart';
export 'sky_card_spec.dart';
export 'sky_card_template.dart';

/// Card system: built-in templates, visual resolution and the
/// [SkyCard] renderer. The data model (global default, scope and
/// slot overrides, named presets) lives in card_style.dart and is
/// re-exported here, so one import covers the whole system:
///
/// ```dart
/// final ResolvedCardStyle style =
///     config.resolve(scope: CardStyleScope.proxy, slotId: 'home.exit');
/// SkyCard(style: style, title: '当前出口', items: <CardInfoItem>[...])
/// ```
///
/// Custom editing has two entries: from a template
/// ([CardTemplates.of] materialises every custom field, and
/// [CardTemplates.materialize] fills a sparse patch from its
/// template so editors show real values) or from blank
/// ([CardTemplates.blank], a plain surface with no decoration).
/// Either way only the fields the user actually changes are
/// written, as a sparse diff — see card_style.dart.

/// Full template definitions for the ten built-in appearances.
abstract final class CardTemplates {
  /// The complete patch for [appearance]: every custom field is
  /// set, so copying this into the custom editor (or the preset
  /// library) starts from the template's exact look.
  ///
  /// Palette-dependent templates （云朵白 / 极简 / 毛玻璃 / 彩虹描边）
  /// read [palette] at copy time; the copy then keeps those
  /// colours even if the app theme changes later. Rendering an
  /// un-customised appearance always follows the live palette.
  static CardStylePatch of(CardAppearance appearance, SkyPalette palette) {
    final CardCustomStyle custom = switch (appearance) {
      CardAppearance.creamGradient => _base(
          gradientStart: const Color(0xFFFFF9EE),
          gradientEnd: const Color(0xFFF5E7CE),
          borderColor: const Color(0xFFE3CDA3),
          accentBarColor: const Color(0xFFD97706),
          titleColor: const Color(0xFF33240F),
          subtitleColor: const Color(0xFF6E5636),
          latencyColor: const Color(0xFF92400E),
          badgeBackgroundColor: const Color(0xFFF1DFC0),
          shadowStrength: 0.4,
        ),
      CardAppearance.cloudWhite => _base(
          backgroundColor: palette.surface,
          gradientStart: palette.surface,
          gradientEnd: palette.surfaceElevated,
          borderColor: palette.borderStrong,
          accentBarColor: palette.primarySolid,
          titleColor: palette.textPrimary,
          subtitleColor: palette.textSecondary,
          latencyColor: palette.accentCyan,
          badgeBackgroundColor: palette.surfaceMuted,
          shadowStrength: 0.45,
        ),
      CardAppearance.deepSeaNight => _base(
          gradientStart: const Color(0xFF07293F),
          gradientEnd: const Color(0xFF0D4A6B),
          borderColor: const Color(0xFF1E6A94),
          showAccentBar: true,
          accentBarColor: const Color(0xFF38BDF8),
          titleColor: const Color(0xFFEDF7FF),
          subtitleColor: const Color(0xFFA9CFE6),
          latencyColor: const Color(0xFF7DD3FC),
          badgeBackgroundColor: const Color(0xFF0E3D5C),
          shadowStrength: 0.7,
        ),
      CardAppearance.rainbowBorder => _base(
          backgroundColor: palette.surface,
          gradientStart: palette.surface,
          gradientEnd: palette.surface,
          gradientEnabled: false,
          borderColor: palette.primarySolid,
          borderWidth: 2,
          borderRainbow: true,
          accentBarColor: palette.primarySolid,
          titleColor: palette.textPrimary,
          subtitleColor: palette.textSecondary,
          latencyColor: palette.accentCyan,
          badgeBackgroundColor: palette.surfaceMuted,
          shadowStrength: 0.35,
        ),
      CardAppearance.mint => _base(
          gradientStart: const Color(0xFFEAF9F0),
          gradientEnd: const Color(0xFFCDEEDC),
          borderColor: const Color(0xFF9BD3B4),
          accentBarColor: const Color(0xFF10B981),
          titleColor: const Color(0xFF123B28),
          subtitleColor: const Color(0xFF38604A),
          latencyColor: const Color(0xFF0B6B4F),
          badgeBackgroundColor: const Color(0xFFD3F0DF),
          shadowStrength: 0.4,
        ),
      CardAppearance.sakura => _base(
          gradientStart: const Color(0xFFFFF1F5),
          gradientEnd: const Color(0xFFFBDCE6),
          borderColor: const Color(0xFFF0AEC4),
          accentBarColor: const Color(0xFFEC4899),
          titleColor: const Color(0xFF4A1F2E),
          subtitleColor: const Color(0xFF7E4A5E),
          latencyColor: const Color(0xFFA81C4F),
          badgeBackgroundColor: const Color(0xFFFADCE7),
          shadowStrength: 0.4,
        ),
      CardAppearance.sunset => _base(
          gradientStart: const Color(0xFFFFE7C7),
          gradientEnd: const Color(0xFFFFC9B8),
          borderColor: const Color(0xFFEDA273),
          showAccentBar: true,
          accentBarColor: const Color(0xFFF97316),
          titleColor: const Color(0xFF4A2410),
          subtitleColor: const Color(0xFF7E4E30),
          latencyColor: const Color(0xFF9A3F06),
          badgeBackgroundColor: const Color(0xFFFFDFC4),
          shadowStrength: 0.45,
        ),
      CardAppearance.minimal => _base(
          backgroundColor: palette.surface,
          gradientStart: palette.surface,
          gradientEnd: palette.surface,
          gradientEnabled: false,
          cornerRadius: 12,
          borderColor: palette.borderStrong,
          accentBarColor: palette.textMuted,
          titleColor: palette.textPrimary,
          subtitleColor: palette.textSecondary,
          latencyColor: palette.accentCyan,
          badgeBackgroundColor: palette.surfaceMuted,
          badgeShape: CardBadgeShape.rounded,
          shadowStrength: 0,
          padding: 16,
        ),
      CardAppearance.frostedGlass => _base(
          backgroundColor: palette.glassBackground,
          gradientStart: palette.glassBackground,
          gradientEnd: palette.frost,
          backgroundOpacity: 0.72,
          borderColor: palette.borderStrong,
          accentBarColor: palette.primarySolid,
          titleColor: palette.textPrimary,
          subtitleColor: palette.textSecondary,
          latencyColor: palette.accentCyan,
          badgeBackgroundColor: palette.surfaceMuted,
          shadowStrength: 0.3,
          blurSigma: 18,
        ),
      CardAppearance.starrySky => _base(
          gradientStart: const Color(0xFF0B1026),
          gradientEnd: const Color(0xFF232B5E),
          borderColor: const Color(0xFF3B478F),
          accentBarColor: const Color(0xFF818CF8),
          titleColor: const Color(0xFFEEF0FF),
          subtitleColor: const Color(0xFFAEB6E8),
          latencyColor: const Color(0xFF93C5FD),
          badgeBackgroundColor: const Color(0xFF1E2650),
          shadowStrength: 0.8,
          starField: true,
        ),
    };
    return CardStylePatch(
      appearance: appearance,
      infoStyle: CardInfoStyle.detailed,
      fields: CardInfoField.customDefaults.toSet(),
      custom: custom,
    );
  }

  static CardCustomStyle _base({
    Color? backgroundColor,
    double backgroundOpacity = 1,
    required Color gradientStart,
    required Color gradientEnd,
    double cornerRadius = AppRadius.card,
    required Color borderColor,
    double borderWidth = 1,
    bool borderRainbow = false,
    required double shadowStrength,
    double padding = AppSpacing.cardPadding,
    bool showAccentBar = false,
    required Color accentBarColor,
    required Color titleColor,
    required Color subtitleColor,
    required Color latencyColor,
    required Color badgeBackgroundColor,
    CardBadgeShape badgeShape = CardBadgeShape.pill,
    double blurSigma = 0,
    bool starField = false,
    bool gradientEnabled = true,
  }) {
    return CardCustomStyle(
      // Gradient templates still carry a solid twin (the gradient
      // midpoint) so the editor's 底色 swatch starts from a real
      // colour and clearing the gradient degrades gracefully.
      // Rounded to 8-bit channels so a saved copy round-trips
      // through JSON exactly.
      backgroundColor: backgroundColor ??
          Color(Color.lerp(gradientStart, gradientEnd, 0.5)!.toARGB32()),
      backgroundOpacity: backgroundOpacity,
      gradientStart: gradientStart,
      gradientEnd: gradientEnd,
      gradientDirection: CardGradientDirection.diagonalDown,
      gradientEnabled: gradientEnabled,
      cornerRadius: cornerRadius,
      borderColor: borderColor,
      borderWidth: borderWidth,
      borderRainbow: borderRainbow,
      shadowStrength: shadowStrength,
      padding: padding,
      showAccentBar: showAccentBar,
      accentBarColor: accentBarColor,
      accentBarWidth: 4,
      titleColor: titleColor,
      titleFontSize: AppType.title,
      subtitleColor: subtitleColor,
      subtitleFontSize: AppType.bodySmall,
      latencyColor: latencyColor,
      latencyFontSize: AppType.bodyCompact,
      badgeShape: badgeShape,
      badgeBackgroundColor: badgeBackgroundColor,
      density: CardDensity.standard,
      lineSpacing: 1.35,
      fontScale: 1,
      blurSigma: blurSigma,
      starField: starField,
      borderEffect: CardBorderEffect.none,
      borderEffectSpeed: 1,
      borderEffectIntensity: 0.7,
      adaptiveHeight: true,
      fixedHeight: 168,
      railGap: CardCustomStyle.defaultRailGap,
    );
  }

  /// Fills [patch]'s sparse custom values from its appearance
  /// template, producing the complete copy custom editing starts
  /// from. Appearance / info style / checked fields are decided
  /// too (falling back to the factory defaults), so the result
  /// can be saved as a named preset as-is.
  static CardStylePatch materialize(CardStylePatch patch, SkyPalette palette) {
    final CardAppearance appearance =
        patch.appearance ?? CardAppearance.creamGradient;
    final CardStylePatch template = of(appearance, palette);
    return CardStylePatch(
      appearance: appearance,
      infoStyle: patch.infoStyle ?? template.infoStyle,
      fields: patch.fields ?? template.fields,
      custom:
          (patch.custom ?? const CardCustomStyle()).mergeOver(template.custom!),
    );
  }

  /// Materialises a resolved style (the layered result) into a
  /// complete patch — what "保存当前样式" stores.
  static CardStylePatch materializeResolved(
      ResolvedCardStyle style, SkyPalette palette) {
    return materialize(
      CardStylePatch(
        appearance: style.appearance,
        infoStyle: style.infoStyle,
        fields: style.checkedFields,
        custom: style.custom,
      ),
      palette,
    );
  }

  /// The blank starting point （空白开始）: a plain palette surface,
  /// solid fill, hairline border, no shadow / accent bar / blur /
  /// stars / border effect. Complete like a template copy, so
  /// the editor binds to real values; saving still writes only
  /// the diff against the layer below.
  static CardStylePatch blank(SkyPalette palette) {
    return CardStylePatch(
      appearance: CardAppearance.minimal,
      infoStyle: CardInfoStyle.detailed,
      fields: CardInfoField.customDefaults.toSet(),
      custom: _base(
        backgroundColor: palette.surface,
        gradientStart: palette.surface,
        gradientEnd: palette.surface,
        gradientEnabled: false,
        cornerRadius: AppRadius.card,
        borderColor: palette.border,
        accentBarColor: palette.primarySolid,
        titleColor: palette.textPrimary,
        subtitleColor: palette.textSecondary,
        latencyColor: palette.accentCyan,
        badgeBackgroundColor: palette.surfaceMuted,
        shadowStrength: 0,
      ),
    );
  }
}

/// Concrete paint values for one resolved style against one
/// palette: template values with custom overrides applied.
///
/// Every foreground role the card content can read — title /
/// body / secondary text, latency, primary, status tones,
/// accent text, badge text, capsule text — is resolved here
/// against the card's own background (both gradient ends,
/// composited over the app canvas) and the badge fill, never
/// taken raw from the app palette: a dark appearance in the
/// light app theme (or a light appearance / custom dark fill
/// in the dark theme) must not strand dark text on a dark
/// card. A seed colour that already meets WCAG AA
/// ([minTextContrast]) against every background it sits on is
/// kept exactly as-is; a failing seed keeps its hue and
/// saturation and only its lightness moves, the smallest step
/// that passes (see [ensureContrast]). [SkyCard] then hands
/// these roles to the whole card subtree (palette extension,
/// Material colour scheme / text / icon / component themes),
/// so nothing inside a card reads app-palette text colours.
class CardVisualSpec {
  const CardVisualSpec({
    required this.backgroundColor,
    required this.gradient,
    required this.backgrounds,
    required this.cornerRadius,
    required this.borderColor,
    required this.borderWidth,
    required this.borderRainbow,
    required this.shadowStrength,
    required this.padding,
    required this.showAccentBar,
    required this.accentBarColor,
    required this.accentBarWidth,
    required this.titleColor,
    required this.titleFontSize,
    required this.bodyColor,
    required this.subtitleColor,
    required this.subtitleFontSize,
    required this.latencyColor,
    required this.latencyFontSize,
    required this.primaryColor,
    required this.onPrimaryColor,
    required this.primaryGradientStart,
    required this.primaryGradientMid,
    required this.primaryGradientEnd,
    required this.accentTextColor,
    required this.onAccentColor,
    required this.successColor,
    required this.warningColor,
    required this.dangerColor,
    required this.onDangerColor,
    required this.badgeShape,
    required this.badgeBackgroundColor,
    required this.badgeBackgrounds,
    required this.badgeBackgroundExplicit,
    required this.badgeForegroundColor,
    required this.badgeLatencyColor,
    required this.surfaceColor,
    required this.capsuleSelectedColor,
    required this.capsuleSelectedTextColor,
    required this.shadowColor,
    required this.density,
    required this.lineSpacing,
    required this.fontScale,
    required this.blurSigma,
    required this.starField,
    required this.borderEffect,
    required this.borderEffectSpeed,
    required this.borderEffectIntensity,
    required this.isDark,
    required this.adaptiveHeight,
    required this.fixedHeight,
    required this.railGap,
  });

  /// Solid fill under (or instead of) [gradient], opacity applied.
  final Color backgroundColor;

  /// Two-stop background gradient, or null for a solid fill.
  final LinearGradient? gradient;

  /// The effective card backgrounds text can sit on: both
  /// gradient ends (or the solid fill), composited over the
  /// app canvas so translucent fills （毛玻璃 / custom opacity)
  /// are judged as rendered. Every text role in this spec
  /// meets [minTextContrast] against each of these and, for a
  /// template badge fill, against [badgeBackgrounds] too (an
  /// explicit opposite-brightness badge fill gets its own
  /// badge-text derivations — see [badgeToneColor]).
  final List<Color> backgrounds;

  final double cornerRadius;
  final Color borderColor;
  final double borderWidth;
  final bool borderRainbow;

  /// 0..1; see [shadows].
  final double shadowStrength;

  /// Inner padding with the density factor already applied.
  final double padding;

  final bool showAccentBar;
  final Color accentBarColor;
  final double accentBarWidth;

  /// 标题 colour (header title, section titles).
  final Color titleColor;

  /// Effective sizes: per-role size × font scale.
  final double titleFontSize;

  /// 正文 colour: the card's primary body text. Unified with
  /// [titleColor] so header and body never split into two
  /// unrelated inks on a recoloured card.
  final Color bodyColor;

  /// 次要 colour (subtitle, captions, muted text, icons).
  final Color subtitleColor;
  final double subtitleFontSize;
  final Color latencyColor;
  final double latencyFontSize;

  /// 主色 as text/icon/fill inside this card: the app primary
  /// re-derived against the card background, so primary text
  /// on a dark appearance in the light theme (or vice versa)
  /// stays AA. [onPrimaryColor] is its paired label colour,
  /// AA against [primaryColor] and every gradient stop.
  final Color primaryColor;
  final Color onPrimaryColor;
  final Color primaryGradientStart;
  final Color primaryGradientMid;
  final Color primaryGradientEnd;

  /// Accent-bar colour made safe for text (the bar itself
  /// keeps [accentBarColor]); [onAccentColor] labels a fill of
  /// [latencyColor] (the palette accentCyan role in-card).
  final Color accentTextColor;
  final Color onAccentColor;

  /// 状态 colours re-derived against the card background.
  final Color successColor;
  final Color warningColor;
  final Color dangerColor;

  /// Label colour on a [dangerColor] fill (error badge/button).
  final Color onDangerColor;

  final CardBadgeShape badgeShape;
  final Color badgeBackgroundColor;

  /// [badgeBackgroundColor] composited over each card
  /// background — what badge / capsule text actually sits on.
  final List<Color> badgeBackgrounds;

  /// True when the user picked the badge fill themselves; badges
  /// then use it for every tone instead of per-tone tints.
  final bool badgeBackgroundExplicit;

  /// Neutral badge / fold-capsule text on the badge fill
  /// ([subtitleColor] itself whenever that already passes).
  final Color badgeForegroundColor;

  /// Latency text on the badge fill ([latencyColor] itself
  /// whenever that already passes).
  final Color badgeLatencyColor;

  /// Nested surface inside the card (wells, chips, tracks,
  /// sheets painted inline): the badge fill, adjusted only
  /// when an explicit badge fill would strand title/body text
  /// painted on it.
  final Color surfaceColor;

  /// Selected segmented capsule inside the card: title ink as
  /// the fill (AA-distinct from the card by construction) with
  /// its paired label colour.
  final Color capsuleSelectedColor;
  final Color capsuleSelectedTextColor;

  /// Shadow colour for nested surfaces on this card.
  final Color shadowColor;

  final CardDensity density;

  /// Text line-height multiplier.
  final double lineSpacing;
  final double fontScale;

  /// Backdrop blur sigma; 0 = no blur layer.
  final double blurSigma;
  final bool starField;

  final CardBorderEffect borderEffect;
  final double borderEffectSpeed;
  final double borderEffectIntensity;

  /// Whether the effective background reads as dark (drives
  /// derived text / shadow choices).
  final bool isDark;

  /// 自适应高度 (default on): height fits content. Off: the
  /// card is exactly [fixedHeight] tall, content scrolls.
  final bool adaptiveHeight;
  final double fixedHeight;

  /// 左右间距 (8–32, default 14): gap between the left
  /// information column and the right function rail of
  /// `SkyCardTemplate`, template-filled and clamped.
  final double railGap;

  /// Gap between information rows, density-scaled.
  double get rowGap => AppSpacing.sm * density.factor;

  List<BoxShadow> get shadows {
    if (shadowStrength <= 0) return const <BoxShadow>[];
    return <BoxShadow>[
      BoxShadow(
        color: (isDark ? AppColors.black : const Color(0xFF3C2814))
            .withValues(alpha: 0.35 * shadowStrength),
        blurRadius: 24 * shadowStrength,
        offset: Offset(0, 8 * shadowStrength),
        spreadRadius: -6 * shadowStrength,
      ),
    ];
  }

  /// WCAG AA contrast floor for normal text on the card.
  static const double minTextContrast = 4.5;

  /// Alpha of the per-tone badge tint over the card fill.
  double get badgeTintAlpha => isDark ? 0.22 : 0.14;

  /// Material brightness that matches the card fill (title ink
  /// lighter than the fill = a dark card), independent of the
  /// app theme around it.
  Brightness get brightness {
    final Color mid = Color.lerp(backgrounds.first, backgrounds.last, 0.5)!;
    return titleColor.computeLuminance() > mid.computeLuminance()
        ? Brightness.dark
        : Brightness.light;
  }

  /// The one tone → colour mapping for card content: info
  /// values, badges and status text all read it from the spec,
  /// never from the app palette.
  Color toneColor(CardInfoTone tone) => switch (tone) {
        CardInfoTone.neutral => subtitleColor,
        CardInfoTone.success => successColor,
        CardInfoTone.warning => warningColor,
        CardInfoTone.danger => dangerColor,
        CardInfoTone.accent => accentTextColor,
      };

  /// Tone text on the badge fill itself. Equals [toneColor]
  /// whenever that already passes on the fill (every built-in
  /// appearance); with an explicit opposite-brightness badge
  /// fill no single colour is AA on both card and badge, so
  /// the badge gets its own derivation instead of compromising
  /// the card-facing tone colour.
  Color badgeToneColor(CardInfoTone tone) => tone == CardInfoTone.neutral
      ? badgeForegroundColor
      : ensureContrast(toneColor(tone), badgeBackgrounds);

  /// WCAG contrast ratio of [foreground] on [background]
  /// (a translucent foreground is composited first).
  static double contrastRatio(Color foreground, Color background) {
    final Color fg = foreground.a >= 1
        ? foreground
        : Color.alphaBlend(
            foreground.withValues(alpha: foreground.a.clamp(0, 1)), background);
    final double a = fg.computeLuminance();
    final double b = background.computeLuminance();
    return (math.max(a, b) + 0.05) / (math.min(a, b) + 0.05);
  }

  static bool _passesAll(
          Color color, List<Color> backgrounds, double minRatio) =>
      backgrounds.every((Color bg) => contrastRatio(color, bg) >= minRatio);

  /// [color] made AA-readable on every one of [backgrounds]:
  /// returned exactly as-is when it already passes (template /
  /// user colours that work are never touched); otherwise its
  /// HSL lightness moves the smallest step that passes, hue
  /// and saturation kept, so a derived status green is still
  /// green. When no lightness can pass every background at
  /// once (e.g. black + white + mid-grey fills), the lightness
  /// with the best worst-case ratio wins instead of stranding
  /// the text at an arbitrary extreme.
  static Color ensureContrast(Color color, List<Color> backgrounds,
      {double minRatio = minTextContrast}) {
    if (backgrounds.isEmpty || _passesAll(color, backgrounds, minRatio)) {
      return color;
    }
    final HSLColor hsl = HSLColor.fromColor(color.withValues(alpha: 1));
    // Background luminances once; each candidate then costs a
    // single luminance (resolve runs per card build, in lists).
    final List<double> backgroundLuminances = <double>[
      for (final Color bg in backgrounds) bg.computeLuminance(),
    ];
    Color? best;
    double bestDelta = double.infinity;
    Color? bestEffort;
    double bestEffortRatio = -1;
    double bestEffortDelta = double.infinity;
    for (int i = 0; i <= 500; i++) {
      final double lightness = i / 500;
      final Color candidate = hsl.withLightness(lightness).toColor();
      final double delta = (lightness - hsl.lightness).abs();
      final double luminance = candidate.computeLuminance();
      double worst = double.infinity;
      for (final double bgLuminance in backgroundLuminances) {
        worst = math.min(
          worst,
          (math.max(luminance, bgLuminance) + 0.05) /
              (math.min(luminance, bgLuminance) + 0.05),
        );
      }
      if (worst >= minRatio && delta < bestDelta) {
        best = candidate;
        bestDelta = delta;
      }
      if (worst > bestEffortRatio ||
          (worst == bestEffortRatio && delta < bestEffortDelta)) {
        bestEffort = candidate;
        bestEffortRatio = worst;
        bestEffortDelta = delta;
      }
    }
    return best ?? bestEffort!;
  }

  /// Text colour that stays readable on [background] (AA).
  static Color readableOn(Color background) => ensureContrast(
        background.computeLuminance() > 0.179
            ? const Color(0xFF231B14)
            : const Color(0xFFF6F8FF),
        <Color>[background],
      );

  /// The card-local theme handed to the whole card subtree:
  /// every [SkyPalette] role, the Material colour scheme,
  /// text theme, icon theme and the component themes that
  /// bake colours in (buttons, switch, chips, inputs…) are
  /// remapped onto this spec's resolved roles, so a widget
  /// inside the card reads card colours through whichever
  /// channel it uses — `context.palette`, `Theme.of(context)`
  /// or a stock Material widget — and never the app palette's
  /// text colours. Morphology (sizes, shapes, paddings) is
  /// inherited from [base] untouched; only colours move.
  ThemeData cardTheme(ThemeData base) {
    final SkyPalette cardPalette = SkyPalette(
      background: surfaceColor,
      backgroundRaised: surfaceColor,
      surface: surfaceColor,
      surfaceElevated: surfaceColor,
      surfaceMuted: surfaceColor,
      border: borderColor,
      borderStrong: borderColor,
      textPrimary: bodyColor,
      textSecondary: subtitleColor,
      textMuted: subtitleColor,
      capsuleSelected: capsuleSelectedColor,
      capsuleSelectedText: capsuleSelectedTextColor,
      capsuleTrack: surfaceColor,
      sheetBackground: surfaceColor,
      primaryGradientStart: primaryGradientStart,
      primaryGradientMid: primaryGradientMid,
      primaryGradientEnd: primaryGradientEnd,
      primarySolid: primaryColor,
      onPrimary: onPrimaryColor,
      accentCyan: latencyColor,
      onAccent: onAccentColor,
      glassBackground: surfaceColor,
      frost: surfaceColor,
      success: successColor,
      warning: warningColor,
      danger: dangerColor,
      shadowColor: shadowColor,
    );
    final ColorScheme scheme = ColorScheme(
      brightness: brightness,
      primary: primaryColor,
      onPrimary: onPrimaryColor,
      primaryContainer: surfaceColor,
      onPrimaryContainer: bodyColor,
      secondary: latencyColor,
      onSecondary: onAccentColor,
      secondaryContainer: surfaceColor,
      onSecondaryContainer: bodyColor,
      tertiary: accentTextColor,
      onTertiary: ensureContrast(onPrimaryColor, <Color>[accentTextColor]),
      tertiaryContainer: surfaceColor,
      onTertiaryContainer: bodyColor,
      error: dangerColor,
      onError: onDangerColor,
      errorContainer: surfaceColor,
      onErrorContainer: dangerColor,
      surface: surfaceColor,
      onSurface: bodyColor,
      surfaceDim: surfaceColor,
      surfaceBright: surfaceColor,
      surfaceContainerLowest: surfaceColor,
      surfaceContainerLow: surfaceColor,
      surfaceContainer: surfaceColor,
      surfaceContainerHigh: surfaceColor,
      surfaceContainerHighest: surfaceColor,
      onSurfaceVariant: subtitleColor,
      outline: borderColor,
      outlineVariant: borderColor,
      inverseSurface: capsuleSelectedColor,
      onInverseSurface: capsuleSelectedTextColor,
      inversePrimary: primaryColor,
      shadow: shadowColor,
      scrim: AppColors.black,
      surfaceTint: AppColors.transparent,
    );
    final TextTheme textTheme = base.textTheme
        .apply(bodyColor: bodyColor, displayColor: titleColor)
        .copyWith(
          labelMedium:
              base.textTheme.labelMedium?.copyWith(color: subtitleColor),
          labelSmall: base.textTheme.labelSmall?.copyWith(color: subtitleColor),
        );
    ButtonStyle buttonStyle(ButtonStyle? style,
            {Color? background, Color? foreground}) =>
        (style ?? const ButtonStyle()).copyWith(
          backgroundColor: background == null
              ? null
              : WidgetStateProperty.resolveWith<Color>(
                  (Set<WidgetState> states) =>
                      states.contains(WidgetState.disabled)
                          ? surfaceColor
                          : background),
          foregroundColor: foreground == null
              ? null
              : WidgetStateProperty.resolveWith<Color>(
                  (Set<WidgetState> states) =>
                      states.contains(WidgetState.disabled)
                          ? subtitleColor
                          : foreground),
          iconColor: foreground == null
              ? null
              : WidgetStateProperty.resolveWith<Color>(
                  (Set<WidgetState> states) =>
                      states.contains(WidgetState.disabled)
                          ? subtitleColor
                          : foreground),
        );
    final List<ThemeExtension<dynamic>> extensions =
        List<ThemeExtension<dynamic>>.of(base.extensions.values.where(
            (ThemeExtension<dynamic> ext) => ext.runtimeType != SkyPalette))
          ..add(cardPalette);
    return base.copyWith(
      brightness: brightness,
      colorScheme: scheme,
      extensions: extensions,
      scaffoldBackgroundColor: surfaceColor,
      canvasColor: surfaceColor,
      dividerColor: borderColor,
      shadowColor: shadowColor,
      hintColor: subtitleColor,
      disabledColor: subtitleColor.withValues(alpha: 0.55),
      unselectedWidgetColor: subtitleColor,
      secondaryHeaderColor: surfaceColor,
      focusColor: primaryColor.withValues(alpha: 0.12),
      hoverColor: primaryColor.withValues(alpha: 0.08),
      highlightColor: primaryColor.withValues(alpha: 0.12),
      splashColor: primaryColor.withValues(alpha: 0.16),
      textTheme: textTheme,
      primaryTextTheme: textTheme,
      iconTheme: base.iconTheme.copyWith(color: subtitleColor),
      primaryIconTheme: base.primaryIconTheme.copyWith(color: bodyColor),
      filledButtonTheme: FilledButtonThemeData(
        style: buttonStyle(base.filledButtonTheme.style,
            background: primaryColor, foreground: onPrimaryColor),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: buttonStyle(base.elevatedButtonTheme.style,
            background: surfaceColor, foreground: bodyColor),
      ),
      textButtonTheme: TextButtonThemeData(
        style:
            buttonStyle(base.textButtonTheme.style, foreground: primaryColor),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: buttonStyle(base.outlinedButtonTheme.style,
                foreground: primaryColor)
            .copyWith(
          side: WidgetStatePropertyAll<BorderSide>(
              BorderSide(color: borderColor)),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style:
            buttonStyle(base.iconButtonTheme.style, foreground: subtitleColor),
      ),
      floatingActionButtonTheme: base.floatingActionButtonTheme.copyWith(
        backgroundColor: primaryColor,
        foregroundColor: onPrimaryColor,
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style:
            (base.segmentedButtonTheme.style ?? const ButtonStyle()).copyWith(
          backgroundColor: WidgetStateProperty.resolveWith<Color>(
            (Set<WidgetState> states) => states.contains(WidgetState.selected)
                ? capsuleSelectedColor
                : surfaceColor,
          ),
          foregroundColor: WidgetStateProperty.resolveWith<Color>(
            (Set<WidgetState> states) => states.contains(WidgetState.selected)
                ? capsuleSelectedTextColor
                : subtitleColor,
          ),
          iconColor: WidgetStateProperty.resolveWith<Color>(
            (Set<WidgetState> states) => states.contains(WidgetState.selected)
                ? capsuleSelectedTextColor
                : subtitleColor,
          ),
          side: WidgetStatePropertyAll<BorderSide>(
              BorderSide(color: borderColor)),
        ),
      ),
      switchTheme: base.switchTheme.copyWith(
        thumbColor: WidgetStateProperty.resolveWith<Color>(
          (Set<WidgetState> states) => states.contains(WidgetState.selected)
              ? onPrimaryColor
              : subtitleColor,
        ),
        trackColor: WidgetStateProperty.resolveWith<Color>(
          (Set<WidgetState> states) => states.contains(WidgetState.selected)
              ? primaryColor
              : surfaceColor,
        ),
        trackOutlineColor: WidgetStateProperty.resolveWith<Color>(
          (Set<WidgetState> states) => states.contains(WidgetState.selected)
              ? primaryColor
              : borderColor,
        ),
      ),
      checkboxTheme: base.checkboxTheme.copyWith(
        fillColor: WidgetStateProperty.resolveWith<Color>(
          (Set<WidgetState> states) => states.contains(WidgetState.selected)
              ? primaryColor
              : AppColors.transparent,
        ),
        checkColor: WidgetStatePropertyAll<Color>(onPrimaryColor),
      ),
      radioTheme: base.radioTheme.copyWith(
        fillColor: WidgetStateProperty.resolveWith<Color>(
          (Set<WidgetState> states) => states.contains(WidgetState.selected)
              ? primaryColor
              : subtitleColor,
        ),
      ),
      chipTheme: base.chipTheme.copyWith(
        backgroundColor: surfaceColor,
        selectedColor: primaryColor,
        disabledColor: surfaceColor,
        labelStyle: base.textTheme.labelLarge?.copyWith(color: bodyColor),
        secondaryLabelStyle:
            base.textTheme.labelLarge?.copyWith(color: onPrimaryColor),
        checkmarkColor: onPrimaryColor,
        side: BorderSide(color: borderColor),
        iconTheme: IconThemeData(color: subtitleColor),
      ),
      progressIndicatorTheme: base.progressIndicatorTheme.copyWith(
        color: primaryColor,
        linearTrackColor: surfaceColor,
        circularTrackColor: surfaceColor,
      ),
      sliderTheme: base.sliderTheme.copyWith(
        activeTrackColor: primaryColor,
        thumbColor: primaryColor,
        inactiveTrackColor: surfaceColor,
        overlayColor: primaryColor.withValues(alpha: 0.12),
        valueIndicatorColor: primaryColor,
        valueIndicatorTextStyle:
            base.textTheme.labelMedium?.copyWith(color: onPrimaryColor),
      ),
      dividerTheme: base.dividerTheme.copyWith(color: borderColor),
      cardTheme: base.cardTheme.copyWith(
        color: surfaceColor,
        shadowColor: shadowColor,
        surfaceTintColor: AppColors.transparent,
      ),
      dialogTheme: base.dialogTheme.copyWith(
        backgroundColor: surfaceColor,
        surfaceTintColor: AppColors.transparent,
        titleTextStyle:
            base.textTheme.headlineSmall?.copyWith(color: titleColor),
        contentTextStyle: base.textTheme.bodyMedium?.copyWith(color: bodyColor),
      ),
      bottomSheetTheme: base.bottomSheetTheme.copyWith(
        backgroundColor: surfaceColor,
        surfaceTintColor: AppColors.transparent,
      ),
      snackBarTheme: base.snackBarTheme.copyWith(
        backgroundColor: capsuleSelectedColor,
        contentTextStyle: base.textTheme.bodyMedium
            ?.copyWith(color: capsuleSelectedTextColor),
        actionTextColor: capsuleSelectedTextColor,
        closeIconColor: capsuleSelectedTextColor,
      ),
      popupMenuTheme: base.popupMenuTheme.copyWith(
        color: surfaceColor,
        surfaceTintColor: AppColors.transparent,
        textStyle: base.textTheme.labelLarge?.copyWith(color: bodyColor),
        iconColor: subtitleColor,
      ),
      listTileTheme: base.listTileTheme.copyWith(
        textColor: bodyColor,
        iconColor: subtitleColor,
        selectedColor: primaryColor,
        selectedTileColor: primaryColor.withValues(alpha: 0.12),
      ),
      inputDecorationTheme: base.inputDecorationTheme.copyWith(
        fillColor: surfaceColor,
        labelStyle: base.textTheme.bodyLarge?.copyWith(color: subtitleColor),
        hintStyle: base.textTheme.bodyLarge?.copyWith(color: subtitleColor),
        helperStyle: base.textTheme.bodySmall?.copyWith(color: subtitleColor),
        errorStyle: base.textTheme.bodySmall?.copyWith(color: dangerColor),
        iconColor: subtitleColor,
        prefixIconColor: subtitleColor,
        suffixIconColor: subtitleColor,
      ),
      tabBarTheme: base.tabBarTheme.copyWith(
        labelColor: primaryColor,
        unselectedLabelColor: subtitleColor,
        indicatorColor: primaryColor,
        dividerColor: borderColor,
      ),
      appBarTheme: base.appBarTheme.copyWith(
        backgroundColor: surfaceColor,
        foregroundColor: titleColor,
        surfaceTintColor: AppColors.transparent,
        iconTheme: IconThemeData(color: subtitleColor),
        titleTextStyle: base.textTheme.titleLarge?.copyWith(color: titleColor),
      ),
      badgeTheme: base.badgeTheme.copyWith(
        backgroundColor: dangerColor,
        textColor: onDangerColor,
      ),
      tooltipTheme: base.tooltipTheme.copyWith(
        decoration: BoxDecoration(
          color: capsuleSelectedColor,
          borderRadius: BorderRadius.circular(AppRadius.sm),
        ),
        textStyle:
            base.textTheme.bodySmall?.copyWith(color: capsuleSelectedTextColor),
      ),
      expansionTileTheme: base.expansionTileTheme.copyWith(
        textColor: bodyColor,
        collapsedTextColor: bodyColor,
        iconColor: subtitleColor,
        collapsedIconColor: subtitleColor,
      ),
      bannerTheme: base.bannerTheme.copyWith(
        backgroundColor: surfaceColor,
        contentTextStyle: base.textTheme.bodyMedium?.copyWith(color: bodyColor),
      ),
      drawerTheme: base.drawerTheme.copyWith(
        backgroundColor: surfaceColor,
        surfaceTintColor: AppColors.transparent,
      ),
    );
  }

  static CardVisualSpec resolve(ResolvedCardStyle style, SkyPalette palette) {
    final CardCustomStyle template =
        CardTemplates.of(style.appearance, palette).custom!;
    final CardCustomStyle explicit = style.custom.sanitized();
    final CardCustomStyle c = explicit.mergeOver(template);

    final bool gradientExplicit =
        explicit.gradientStart != null && explicit.gradientEnd != null;
    final bool backgroundExplicit =
        explicit.backgroundColor != null || gradientExplicit;
    // A materialised template copy carries both a solid twin and
    // the gradient; the gradient wins there. A sparse custom that
    // sets only the solid colour (no gradient stop) is a solid
    // card, and setting one gradient stop tints the template's
    // other stop.
    // The explicit switch wins. Without one: a written gradient
    // stop means gradient, a lone solid colour means solid, and
    // with neither written the template's own fill decides
    // (极简 / 彩虹描边 / 空白 are solid templates, so a sparse
    // patch that diffed their switch away still renders solid).
    final bool useGradient = explicit.gradientEnabled ??
        (explicit.gradientStart != null || explicit.gradientEnd != null
            ? true
            : explicit.backgroundColor != null
                ? false
                : template.gradientEnabled ?? true);
    final double opacity = c.backgroundOpacity ?? 1;
    Color fade(Color color) => color.withValues(alpha: color.a * opacity);
    final Color solid = fade(c.backgroundColor ?? template.backgroundColor!);
    final LinearGradient? gradient = useGradient
        ? LinearGradient(
            begin: (c.gradientDirection ?? CardGradientDirection.diagonalDown)
                .begin,
            end:
                (c.gradientDirection ?? CardGradientDirection.diagonalDown).end,
            colors: <Color>[fade(c.gradientStart!), fade(c.gradientEnd!)],
          )
        : null;
    // Composite translucent fills over the canvas before
    // judging contrast / darkness, so 毛玻璃 in a dark theme
    // still reads as dark. Text is judged against BOTH
    // gradient ends, not the midpoint: the ends are where it
    // can actually sit.
    Color composite(Color color, Color over) =>
        Color.alphaBlend(color.withValues(alpha: color.a.clamp(0, 1)), over);
    final List<Color> backgrounds = <Color>[
      for (final Color end in gradient?.colors ?? <Color>[solid])
        composite(end, palette.background),
    ];
    final Color compositedMid =
        Color.lerp(backgrounds.first, backgrounds.last, 0.5)!;
    final bool isDark = compositedMid.computeLuminance() <= 0.45;
    final double tintAlpha = isDark ? 0.22 : 0.14;

    // A colour that also sits on its own per-tone badge tint
    // (tint = the colour at [tintAlpha] over the card) must
    // pass against that tint too; deriving moves the tint, so
    // iterate to a fixed point (with a small margin, since
    // each step shifts the tint toward the text). The card
    // backgrounds in [bases] are hard requirements: when no
    // colour can pass bases and tint at once (black-to-white
    // custom gradient), the base-passing colour wins and the
    // tint is best-effort. A seed already passing everywhere
    // is returned untouched.
    Color ensureTinted(Color seed, List<Color> bases) {
      Color color = ensureContrast(seed, bases);
      for (int i = 0; i < 16; i++) {
        final List<Color> tints = <Color>[
          for (final Color bg in backgrounds)
            Color.alphaBlend(color.withValues(alpha: tintAlpha), bg),
        ];
        if (_passesAll(color, tints, minTextContrast)) break;
        final Color next = ensureContrast(
          color,
          <Color>[...bases, ...tints],
          minRatio: minTextContrast + 0.05,
        );
        if (next == color || !_passesAll(next, bases, minTextContrast)) {
          break;
        }
        color = next;
      }
      return color;
    }

    // 标题 / 次要 / 延迟： template or explicit seed, kept
    // exactly when AA on both ends, lightness-derived when a
    // custom （深）底色 would strand it — including a
    // materialised template copy whose stored text colour no
    // longer matches its recoloured background.
    final Color titleColor =
        ensureContrast(c.titleColor ?? template.titleColor!, backgrounds);
    final Color subtitleColor =
        ensureTinted(c.subtitleColor ?? template.subtitleColor!, backgrounds);
    Color latencyColor =
        ensureTinted(c.latencyColor ?? template.latencyColor!, backgrounds);

    // 徽标底： an explicit user fill is kept; a template fill
    // is kept while title / subtitle / latency all pass on it,
    // nudged in lightness when only just short (palette
    // templates' latency on the muted chip), and re-seeded
    // from the card fill when it belongs to the opposite
    // brightness (light template chip on a custom dark card),
    // so badge and nested-surface text never strand.
    final bool badgeExplicit = explicit.badgeBackgroundColor != null;
    Color badgeBackgroundColor =
        c.badgeBackgroundColor ?? template.badgeBackgroundColor!;
    List<Color> badgeBgsOf(Color badge) => <Color>[
          for (final Color bg in backgrounds) composite(badge, bg),
        ];
    if (!badgeExplicit) {
      final List<Color> inks = <Color>[titleColor, subtitleColor, latencyColor];
      final List<Color> seedBgs = badgeBgsOf(badgeBackgroundColor);
      final bool badgeOk = inks.every((Color ink) => seedBgs
          .every((Color bg) => contrastRatio(ink, bg) >= minTextContrast));
      if (!badgeOk) {
        final Color seedOpaque = composite(badgeBackgroundColor, compositedMid);
        final Color adjusted = ensureContrast(seedOpaque, inks);
        final double delta = (HSLColor.fromColor(adjusted).lightness -
                HSLColor.fromColor(seedOpaque).lightness)
            .abs();
        badgeBackgroundColor = delta <= 0.10
            ? adjusted
            : ensureContrast(
                Color.lerp(compositedMid, titleColor, 0.16)!, inks);
      }
    }
    final List<Color> badgeBackgrounds = badgeBgsOf(badgeBackgroundColor);

    // Nested surface: the badge fill, unless an explicit badge
    // fill would strand title/body text painted on it.
    final Color surfaceColor = <Color>[titleColor, subtitleColor].every(
            (Color ink) => badgeBackgrounds
                .every((Color bg) => contrastRatio(ink, bg) >= minTextContrast))
        ? badgeBackgroundColor
        : ensureContrast(composite(badgeBackgroundColor, compositedMid),
            <Color>[titleColor, subtitleColor]);
    final List<Color> surfaceBackgrounds = <Color>[
      for (final Color bg in backgrounds) composite(surfaceColor, bg),
    ];
    // Latency text also lands on nested surfaces; with a
    // template badge fill surface == badge and this is an
    // exact keep, with an explicit opposite-brightness badge
    // fill it re-derives against the adjusted surface.
    latencyColor = ensureTinted(
        latencyColor, <Color>[...backgrounds, ...surfaceBackgrounds]);

    // Backgrounds every remaining text role must pass: both
    // card ends and the nested surface, plus the badge fill
    // when it is the template's (derived compatible above).
    // An explicit badge fill can be opposite-brightness to the
    // card, where no single colour is AA on both; badge text
    // then uses the per-badge derivation (badgeToneColor)
    // instead of compromising the card-facing colour.
    final List<Color> textBackgrounds = <Color>[
      ...backgrounds,
      ...surfaceBackgrounds,
      if (!badgeExplicit) ...badgeBackgrounds,
    ];

    // 主色 / 状态色 / 强调文字： app-palette seeds re-derived
    // against this card (both ends + surface/badge + own badge
    // tint for the tone colours), kept exact when they already
    // pass — the common case for an appearance matching the
    // app theme.
    final Color primaryColor =
        ensureContrast(palette.primarySolid, textBackgrounds);
    final Color successColor = ensureTinted(palette.success, textBackgrounds);
    final Color warningColor = ensureTinted(palette.warning, textBackgrounds);
    final Color dangerColor = ensureTinted(palette.danger, textBackgrounds);
    final Color accentTextColor = ensureTinted(
        c.accentBarColor ?? template.accentBarColor!, textBackgrounds);

    // Primary gradient stops follow the same rule, and the
    // paired label colour must pass on the solid and every
    // stop; if the stops span too much luminance for one label
    // colour, they flatten to the solid primary.
    List<Color> gradientStops = <Color>[
      ensureContrast(palette.primaryGradientStart, textBackgrounds),
      ensureContrast(palette.primaryGradientMid, textBackgrounds),
      ensureContrast(palette.primaryGradientEnd, textBackgrounds),
    ];
    Color onPrimaryColor = ensureContrast(
        palette.onPrimary, <Color>[primaryColor, ...gradientStops]);
    if (<Color>[
      primaryColor,
      ...gradientStops
    ].any((Color bg) => contrastRatio(onPrimaryColor, bg) < minTextContrast)) {
      gradientStops = <Color>[primaryColor, primaryColor, primaryColor];
      onPrimaryColor = ensureContrast(palette.onPrimary, <Color>[primaryColor]);
    }

    final double fontScale = c.fontScale ?? 1;
    return CardVisualSpec(
      backgroundColor: solid,
      gradient: gradient,
      backgrounds: List<Color>.unmodifiable(backgrounds),
      cornerRadius: c.cornerRadius ?? AppRadius.card,
      borderColor: explicit.borderColor ??
          (backgroundExplicit
              ? titleColor.withValues(alpha: 0.18)
              : template.borderColor!),
      borderWidth: c.borderWidth ?? 1,
      borderRainbow: c.borderRainbow ?? false,
      shadowStrength: c.shadowStrength ?? 0.45,
      padding: (c.padding ?? AppSpacing.cardPadding) *
          (c.density ?? CardDensity.standard).factor,
      showAccentBar: c.showAccentBar ?? false,
      accentBarColor: c.accentBarColor ?? template.accentBarColor!,
      accentBarWidth: c.accentBarWidth ?? 4,
      titleColor: titleColor,
      titleFontSize: (c.titleFontSize ?? AppType.title) * fontScale,
      bodyColor: titleColor,
      subtitleColor: subtitleColor,
      subtitleFontSize: (c.subtitleFontSize ?? AppType.bodySmall) * fontScale,
      latencyColor: latencyColor,
      latencyFontSize: (c.latencyFontSize ?? AppType.bodyCompact) * fontScale,
      primaryColor: primaryColor,
      onPrimaryColor: onPrimaryColor,
      primaryGradientStart: gradientStops[0],
      primaryGradientMid: gradientStops[1],
      primaryGradientEnd: gradientStops[2],
      accentTextColor: accentTextColor,
      onAccentColor: ensureContrast(palette.onAccent, <Color>[latencyColor]),
      successColor: successColor,
      warningColor: warningColor,
      dangerColor: dangerColor,
      onDangerColor: ensureContrast(AppColors.white, <Color>[dangerColor]),
      badgeShape: c.badgeShape ?? CardBadgeShape.pill,
      badgeBackgroundColor: badgeBackgroundColor,
      badgeBackgrounds: List<Color>.unmodifiable(badgeBackgrounds),
      badgeBackgroundExplicit: badgeExplicit,
      badgeForegroundColor: ensureContrast(subtitleColor, badgeBackgrounds),
      badgeLatencyColor: ensureContrast(latencyColor, badgeBackgrounds),
      surfaceColor: surfaceColor,
      capsuleSelectedColor: titleColor,
      capsuleSelectedTextColor:
          ensureContrast(palette.capsuleSelectedText, <Color>[titleColor]),
      shadowColor: (isDark ? AppColors.black : const Color(0xFF3C2814))
          .withValues(alpha: 0.35),
      density: c.density ?? CardDensity.standard,
      lineSpacing: c.lineSpacing ?? 1.35,
      fontScale: fontScale,
      blurSigma: c.blurSigma ?? 0,
      starField: c.starField ?? false,
      borderEffect: c.borderEffect ?? CardBorderEffect.none,
      borderEffectSpeed: c.borderEffectSpeed ?? 1,
      borderEffectIntensity: c.borderEffectIntensity ?? 0.7,
      isDark: isDark,
      adaptiveHeight: c.adaptiveHeight ?? true,
      fixedHeight: c.fixedHeight ?? 168,
      railGap: (c.railGap ?? CardCustomStyle.defaultRailGap)
          .clamp(CardCustomStyle.minRailGap, CardCustomStyle.maxRailGap),
    );
  }
}

extension ResolvedCardStyleVisual on ResolvedCardStyle {
  /// Paint values for this style against [palette].
  CardVisualSpec visual(SkyPalette palette) =>
      CardVisualSpec.resolve(this, palette);
}

/// App-wide card-style state: the persisted [CardStyleConfig]
/// (global default + rules/proxy/subscription scopes + per-card
/// slots) and the user's saved-style library, provided once
/// above the navigator so every list, sheet and the settings
/// picker read the same truth. Edits apply to descendants
/// immediately; persistence is debounced (sliders emit per
/// tick) through [onPersist].
class CardStyleScopeProvider extends StatefulWidget {
  const CardStyleScopeProvider({
    super.key,
    required this.config,
    required this.library,
    required this.onPersist,
    required this.child,
  });

  final CardStyleConfig config;
  final CardPresetLibrary library;

  /// Persist both values (already debounced by the provider).
  final void Function(CardStyleConfig config, CardPresetLibrary library)
      onPersist;
  final Widget child;

  @override
  State<CardStyleScopeProvider> createState() => _CardStyleScopeProviderState();
}

class _CardStyleScopeProviderState extends State<CardStyleScopeProvider> {
  late CardStyleConfig _config;
  late CardPresetLibrary _library;
  Timer? _debounce;
  bool _dirty = false;

  @override
  void initState() {
    super.initState();
    _config = widget.config;
    _library = widget.library;
  }

  @override
  void didUpdateWidget(CardStyleScopeProvider oldWidget) {
    super.didUpdateWidget(oldWidget);
    // External replacement (backup restore, recommended reset
    // written straight to settings) wins when no local edit is
    // still waiting to persist; our own debounced echo is
    // identical and ignored.
    if (!_dirty && widget.config != _config) _config = widget.config;
    if (!_dirty && widget.library != _library) _library = widget.library;
  }

  @override
  void dispose() {
    _debounce?.cancel();
    if (_dirty) widget.onPersist(_config, _library);
    super.dispose();
  }

  void _schedulePersist() {
    _dirty = true;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      _dirty = false;
      widget.onPersist(_config, _library);
    });
  }

  void setConfig(CardStyleConfig config) {
    if (config == _config) return;
    setState(() => _config = config);
    _schedulePersist();
  }

  void setLibrary(CardPresetLibrary library) {
    if (library == _library) return;
    setState(() => _library = library);
    _schedulePersist();
  }

  @override
  Widget build(BuildContext context) {
    return _CardStyleScope(
      config: _config,
      library: _library,
      setConfig: setConfig,
      setLibrary: setLibrary,
      child: widget.child,
    );
  }
}

class _CardStyleScope extends InheritedWidget {
  const _CardStyleScope({
    required this.config,
    required this.library,
    required this.setConfig,
    required this.setLibrary,
    required super.child,
  });

  final CardStyleConfig config;
  final CardPresetLibrary library;
  final ValueChanged<CardStyleConfig> setConfig;
  final ValueChanged<CardPresetLibrary> setLibrary;

  @override
  bool updateShouldNotify(_CardStyleScope oldWidget) =>
      config != oldWidget.config || library != oldWidget.library;
}

/// Card-style access from any descendant. Without a provider
/// (isolated widget tests) the factory default applies and
/// edits are no-ops, so cards render exactly as shipped.
extension CardStyleContext on BuildContext {
  _CardStyleScope? get _cardStyleScope =>
      dependOnInheritedWidgetOfExactType<_CardStyleScope>();

  bool get hasCardStyleProvider => _cardStyleScope != null;

  CardStyleConfig get cardStyleConfig =>
      _cardStyleScope?.config ?? CardStyleConfig.factory;

  CardPresetLibrary get cardPresetLibrary =>
      _cardStyleScope?.library ?? const CardPresetLibrary();

  /// Global default, overridden by [scope], overridden by the
  /// per-card [slotId] — the one resolution every card uses.
  ResolvedCardStyle resolvedCardStyle({
    CardStyleScope scope = CardStyleScope.global,
    String? slotId,
  }) =>
      cardStyleConfig.resolve(scope: scope, slotId: slotId);

  void setCardStyleConfig(CardStyleConfig config) =>
      _cardStyleScope?.setConfig(config);

  void setCardPresetLibrary(CardPresetLibrary library) =>
      _cardStyleScope?.setLibrary(library);

  /// Provider setters captured for later callbacks (editor
  /// sheet save): the entry button that opened the sheet may
  /// unmount while the sheet is open (list rebuild / scroll),
  /// and looking the provider up through its stale context
  /// then would make 保存 silently do nothing. Capturing the
  /// setter functions at open time keeps save working for
  /// every palette entry (rule / pool / node / subscription /
  /// home / strategy blocks all share the one sheet).
  ValueChanged<CardStyleConfig>? get cardStyleConfigSetter =>
      getInheritedWidgetOfExactType<_CardStyleScope>()?.setConfig;

  ValueChanged<CardPresetLibrary>? get cardPresetLibrarySetter =>
      getInheritedWidgetOfExactType<_CardStyleScope>()?.setLibrary;
}

/// One information value a card can show. [field] decides whether
/// the active info style renders it; [label] overrides the field
/// name; [tone] colours the value / badge.
class CardInfoItem {
  const CardInfoItem({
    required this.field,
    required this.value,
    this.label,
    this.tone = CardInfoTone.neutral,
    this.icon,
  });

  final CardInfoField field;
  final String value;
  final String? label;
  final CardInfoTone tone;
  final IconData? icon;
}

/// Renders [items] in the style's info layout: 简洁 one wrapped
/// line, 详细 label/value rows, 徽标 chips, 自定义 checked fields
/// as a two-column tile grid. Items outside the effective field
/// set are dropped; latency always uses its own colour/size.
class CardInfoView extends StatelessWidget {
  const CardInfoView({
    super.key,
    required this.style,
    required this.items,
    this.spec,
  });

  final ResolvedCardStyle style;
  final List<CardInfoItem> items;

  /// Pre-resolved paint values; resolved from the theme palette
  /// when omitted ([SkyCard] passes its own to avoid re-resolving).
  final CardVisualSpec? spec;

  List<CardInfoItem> get _visible {
    final Set<CardInfoField> allowed = style.fields.toSet();
    final List<CardInfoItem> result = <CardInfoItem>[
      for (final CardInfoItem item in items)
        if (allowed.contains(item.field)) item,
    ];
    result.sort((CardInfoItem a, CardInfoItem b) =>
        a.field.index.compareTo(b.field.index));
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final List<CardInfoItem> visible = _visible;
    if (visible.isEmpty) return const SizedBox.shrink();
    final CardVisualSpec visual = spec ?? style.visual(context.palette);
    return switch (style.infoStyle) {
      CardInfoStyle.compact => _compact(context, visual, visible),
      CardInfoStyle.detailed => _rows(context, visual, visible),
      CardInfoStyle.badge => _badges(context, visual, visible),
      CardInfoStyle.custom => _tiles(context, visual, visible),
    };
  }

  String _label(BuildContext context, CardInfoItem item) =>
      item.label ?? context.pick(item.field.label, item.field.labelEn);

  // Tone colours come from the spec (derived against this
  // card's background), never the app palette: palette status
  // colours are tuned for the app canvas, not for a dark
  // appearance in the light theme or a light one in the dark.
  Color _toneColor(CardVisualSpec visual, CardInfoTone tone) =>
      visual.toneColor(tone);

  TextStyle _valueStyle(
      BuildContext context, CardVisualSpec visual, CardInfoItem item,
      {double? size}) {
    final bool isLatency = item.field == CardInfoField.latency;
    return TextStyle(
      fontFamily: AppFonts.ui,
      fontFamilyFallback: AppFonts.uiFallback,
      fontSize: size ??
          (isLatency
              ? visual.latencyFontSize
              : AppType.bodyCompact * visual.fontScale),
      fontWeight: FontWeight.w600,
      height: visual.lineSpacing,
      color: isLatency
          ? visual.latencyColor
          : (item.tone == CardInfoTone.neutral
              ? visual.bodyColor
              : _toneColor(visual, item.tone)),
      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
    );
  }

  TextStyle _labelStyle(CardVisualSpec visual) => TextStyle(
        fontFamily: AppFonts.ui,
        fontFamilyFallback: AppFonts.uiFallback,
        fontSize: AppType.caption * visual.fontScale,
        fontWeight: FontWeight.w500,
        height: visual.lineSpacing,
        color: visual.subtitleColor,
      );

  Widget _compact(
      BuildContext context, CardVisualSpec visual, List<CardInfoItem> visible) {
    return Wrap(
      spacing: AppSpacing.md * visual.density.factor,
      runSpacing: visual.rowGap / 2,
      children: <Widget>[
        for (final CardInfoItem item in visible)
          Text.rich(
            TextSpan(children: <InlineSpan>[
              TextSpan(
                  text: '${_label(context, item)} ',
                  style: _labelStyle(visual)),
              TextSpan(
                  text: item.value, style: _valueStyle(context, visual, item)),
            ]),
          ),
      ],
    );
  }

  /// 详细行（定版展开信息左对齐）：标签定宽一列——列宽取
  /// 本卡最长标签的实测宽（随样式字号与系统字号），每行
  /// 同宽；值紧跟标签左对齐、长值在值列内整宽换行。
  /// 不标签贴左值贴右成墙、不两端对齐。任一行有图标时
  /// 每行都留图标位，标签列不错位。
  Widget _rows(
      BuildContext context, CardVisualSpec visual, List<CardInfoItem> visible) {
    final TextStyle labelStyle = _labelStyle(visual);
    final TextScaler scaler = MediaQuery.textScalerOf(context);
    final TextDirection direction = Directionality.of(context);
    double labelWidth = 0;
    for (final CardInfoItem item in visible) {
      final TextPainter painter = TextPainter(
        text: TextSpan(text: _label(context, item), style: labelStyle),
        textDirection: direction,
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      if (painter.width > labelWidth) labelWidth = painter.width;
      painter.dispose();
    }
    // 异常长标签封顶并在列内换行，不把值挤没。
    final double columnWidth =
        labelWidth.clamp(0, 96 * visual.fontScale * scaler.scale(1));
    final bool hasIcon = visible.any((CardInfoItem i) => i.icon != null);
    final double iconSlot = 15 * visual.fontScale + AppSpacing.sm;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (int i = 0; i < visible.length; i++) ...<Widget>[
          if (i > 0) SizedBox(height: visual.rowGap),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              if (hasIcon)
                SizedBox(
                  width: iconSlot,
                  child: visible[i].icon == null
                      ? null
                      : Align(
                          alignment: Alignment.centerLeft,
                          child: Icon(visible[i].icon,
                              size: 15 * visual.fontScale,
                              color: visual.subtitleColor),
                        ),
                ),
              SizedBox(
                width: columnWidth,
                child: Text(
                  _label(context, visible[i]),
                  textAlign: TextAlign.start,
                  softWrap: true,
                  overflow: TextOverflow.visible,
                  style: labelStyle,
                ),
              ),
              SizedBox(width: AppSpacing.sm * visual.density.factor),
              Expanded(
                child: Text(
                  visible[i].value,
                  textAlign: TextAlign.start,
                  softWrap: true,
                  overflow: TextOverflow.visible,
                  style: _valueStyle(context, visual, visible[i]),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _badges(
      BuildContext context, CardVisualSpec visual, List<CardInfoItem> visible) {
    return Wrap(
      spacing: AppSpacing.sm * visual.density.factor,
      runSpacing: AppSpacing.sm * visual.density.factor,
      children: <Widget>[
        for (final CardInfoItem item in visible)
          CardInfoBadge(
            label: _label(context, item),
            value: item.value,
            icon: item.icon,
            tone: item.tone,
            isLatency: item.field == CardInfoField.latency,
            spec: visual,
          ),
      ],
    );
  }

  Widget _tiles(
      BuildContext context, CardVisualSpec visual, List<CardInfoItem> visible) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double gap = AppSpacing.sm * visual.density.factor;
        final int columns = constraints.maxWidth >= 300 ? 2 : 1;
        final double tileWidth =
            (constraints.maxWidth - gap * (columns - 1)) / columns;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: <Widget>[
            for (final CardInfoItem item in visible)
              SizedBox(
                width: tileWidth,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(_label(context, item), style: _labelStyle(visual)),
                    Text(item.value, style: _valueStyle(context, visual, item)),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

/// One field chip in 徽标 style: shape and fill come from the
/// spec; a user-picked badge fill wins over per-tone tints, and
/// the latency badge keeps the latency colour.
class CardInfoBadge extends StatelessWidget {
  const CardInfoBadge({
    super.key,
    required this.label,
    required this.value,
    required this.spec,
    this.icon,
    this.tone = CardInfoTone.neutral,
    this.isLatency = false,
  });

  final String label;
  final String value;
  final CardVisualSpec spec;
  final IconData? icon;
  final CardInfoTone tone;
  final bool isLatency;

  @override
  Widget build(BuildContext context) {
    // Spec colours only: every foreground below was derived
    // against the fill it lands on (card ends for outline,
    // badge fill for explicit, own tint otherwise).
    final Color toneColor = spec.toneColor(tone);
    final bool outline = spec.badgeShape == CardBadgeShape.outline;
    final Color fill = outline
        ? AppColors.transparent
        : (spec.badgeBackgroundExplicit
            ? spec.badgeBackgroundColor
            : toneColor.withValues(alpha: spec.badgeTintAlpha));
    final Color foreground = outline
        ? (isLatency ? spec.latencyColor : toneColor)
        : spec.badgeBackgroundExplicit
            ? (isLatency ? spec.badgeLatencyColor : spec.badgeToneColor(tone))
            : (isLatency ? spec.latencyColor : toneColor);
    final double height = 26 * spec.fontScale;
    return Container(
      constraints: BoxConstraints(minHeight: height),
      padding: EdgeInsets.symmetric(
        horizontal: AppSpacing.s10 * spec.density.factor,
        vertical: AppSpacing.xs * spec.density.factor,
      ),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(spec.badgeShape.radiusFor(height)),
        border: outline
            ? Border.all(
                color: spec.badgeBackgroundExplicit
                    ? spec.badgeBackgroundColor
                    : toneColor.withValues(alpha: 0.55))
            : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (icon != null) ...<Widget>[
            Icon(icon, size: 13 * spec.fontScale, color: foreground),
            const SizedBox(width: AppSpacing.xs),
          ],
          Flexible(
            child: Text(
              '$label $value',
              softWrap: true,
              overflow: TextOverflow.visible,
              style: TextStyle(
                fontFamily: AppFonts.ui,
                fontFamilyFallback: AppFonts.uiFallback,
                fontSize: (isLatency
                        ? spec.latencyFontSize
                        : AppType.caption * spec.fontScale)
                    .clamp(9, 20),
                fontWeight: FontWeight.w600,
                height: spec.lineSpacing,
                color: foreground,
                fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Border-effect painter: draws only the animated border ring.
/// It repaints from the animation listenable, so the card content
/// above it never rebuilds while the effect runs.
class CardBorderEffectPainter extends CustomPainter {
  CardBorderEffectPainter({
    required this.effect,
    required this.phase,
    required this.radius,
    required this.width,
    required this.baseColor,
    required this.intensity,
    this.animation,
  }) : super(repaint: animation);

  final CardBorderEffect effect;

  /// Animation phase; when [animation] is set, its live value is
  /// read in [paint] instead of this snapshot.
  final double phase;

  /// Drives repaints of this layer only.
  final Animation<double>? animation;
  final double radius;
  final double width;
  final Color baseColor;
  final double intensity;

  /// 呼吸 alpha at [phase] (0..1): a sine pulse whose depth is
  /// scaled by [intensity].
  static double breathingAlpha(double phase, double intensity) {
    final double wave = 0.5 + 0.5 * math.sin(phase * 2 * math.pi);
    return (1 - intensity * 0.75) + intensity * 0.75 * wave;
  }

  /// Rainbow stops rotated by [phase], for 彩虹流动 / 流光.
  static List<Color> rainbowStops(double phase, {double alpha = 1}) {
    return <Color>[
      for (int i = 0; i <= 6; i++)
        HSLColor.fromAHSL(alpha, ((i / 6 + phase) % 1) * 360, 0.85, 0.6)
            .toColor(),
    ];
  }

  double get _livePhase => animation?.value ?? phase;

  @override
  void paint(Canvas canvas, Size size) {
    if (effect == CardBorderEffect.none || width <= 0) return;
    final double t = _livePhase % 1;
    final Rect rect = Offset.zero & size;
    final RRect ring = RRect.fromRectAndRadius(
      rect.deflate(width / 2),
      Radius.circular(math.max(0, radius - width / 2)),
    );
    final Paint paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width;
    switch (effect) {
      case CardBorderEffect.none:
        return;
      case CardBorderEffect.breathing:
        paint.color = baseColor.withValues(
            alpha: (baseColor.a * breathingAlpha(t, intensity)).clamp(0, 1));
      case CardBorderEffect.rainbowFlow:
        paint.shader = SweepGradient(
          colors: rainbowStops(0, alpha: 0.35 + 0.65 * intensity),
          transform: GradientRotation(t * 2 * math.pi),
        ).createShader(rect);
      case CardBorderEffect.shimmer:
        // A bright segment sweeping around the ring over a faint
        // base ring: sweep gradient with one highlight stop.
        final Color highlight =
            Color.lerp(baseColor, AppColors.white, 0.35 + 0.65 * intensity)!;
        paint.shader = SweepGradient(
          colors: <Color>[
            baseColor.withValues(alpha: baseColor.a * 0.35),
            highlight,
            baseColor.withValues(alpha: baseColor.a * 0.35),
            baseColor.withValues(alpha: baseColor.a * 0.35),
          ],
          stops: const <double>[0, 0.12, 0.28, 1],
          transform: GradientRotation(t * 2 * math.pi),
        ).createShader(rect);
    }
    canvas.drawRRect(ring, paint);
  }

  @override
  bool shouldRepaint(CardBorderEffectPainter oldDelegate) =>
      oldDelegate.effect != effect ||
      oldDelegate.phase != phase ||
      oldDelegate.radius != radius ||
      oldDelegate.width != width ||
      oldDelegate.baseColor != baseColor ||
      oldDelegate.intensity != intensity;
}

/// Deterministic star particles for 星空 (seeded, so repaints are
/// stable and cheap: ~70 tiny circles, no per-frame work).
class _StarFieldPainter extends CustomPainter {
  const _StarFieldPainter();

  @override
  void paint(Canvas canvas, Size size) {
    int seed = 0x5EED;
    double next() {
      seed = (seed * 1103515245 + 12345) & 0x7FFFFFFF;
      return seed / 0x7FFFFFFF;
    }

    final Paint paint = Paint();
    for (int i = 0; i < 70; i++) {
      final double x = next() * size.width;
      final double y = next() * size.height;
      final double r = 0.6 + next() * 1.5;
      paint.color = AppColors.white.withValues(alpha: 0.25 + next() * 0.65);
      canvas.drawCircle(Offset(x, y), r, paint);
    }
  }

  @override
  bool shouldRepaint(_StarFieldPainter oldDelegate) => false;
}

/// A card rendered in a resolved style: template appearance plus
/// custom values, information fields in the chosen info style,
/// optional collapse, left accent bar, frosted blur, star field
/// and an animated border effect.
///
/// Performance: the border effect runs on its own repaint-only
/// layer driven by one [AnimationController]; content is never
/// rebuilt for it. The controller only exists while an effect is
/// on, stops under reduced motion / [TickerMode] (off-screen in
/// lists), and the blur layer only exists when blur is set.
class SkyCard extends StatefulWidget {
  const SkyCard({
    super.key,
    required this.style,
    this.title,
    this.subtitle,
    this.leading,
    this.trailing,
    this.items = const <CardInfoItem>[],
    this.child,
    this.footer,
    this.onTap,
    this.collapsible = false,
    this.initiallyExpanded = true,
    this.expanded,
    this.onExpansionChanged,
    this.collapsedSummary,
    this.foldKey,
    this.ignoreFixedHeight = false,
    this.margin,
    this.contentPadding,
    this.keepHeaderControlsInline = false,
  });

  final ResolvedCardStyle style;
  final String? title;
  final String? subtitle;
  final Widget? leading;
  final Widget? trailing;

  /// Information fields; filtered by the style's info layout.
  final List<CardInfoItem> items;

  /// Extra content under the information fields.
  final Widget? child;
  final Widget? footer;
  final VoidCallback? onTap;

  /// Header tap folds/unfolds the body (info + child + footer).
  final bool collapsible;
  final bool initiallyExpanded;

  /// Controlled expansion; null = manage internally.
  final bool? expanded;
  final ValueChanged<bool>? onExpansionChanged;

  /// Shown under the header while collapsed (the fold summary:
  /// key numbers stay visible, body folds away).
  final Widget? collapsedSummary;

  /// Key on the fold capsule, for tests / finders.
  final Key? foldKey;

  /// Home shells opt out of fixed-height internal scrolling
  /// (nested scroll on the home page is unusable); appearance
  /// still follows the style.
  final bool ignoreFixedHeight;
  final EdgeInsetsGeometry? margin;

  /// The wrapped content's own inner layout padding. The
  /// style's padding / density still apply on top of it (see
  /// [_SkyCardState._effectivePadding]), so those settings are
  /// never dead on real cards that pass their own padding.
  final EdgeInsetsGeometry? contentPadding;

  /// Keep trailing + fold capsule on the title row (top-right)
  /// even on narrow widths, instead of stacking them under the
  /// title. Home cards set this so the unified style button
  /// stays at the same top-right spot on a phone; the title /
  /// subtitle column shrinks and wraps instead.
  final bool keepHeaderControlsInline;

  @override
  State<SkyCard> createState() => _SkyCardState();
}

class _SkyCardState extends State<SkyCard> with SingleTickerProviderStateMixin {
  AnimationController? _effectController;
  late bool _expanded;

  bool get _isExpanded => widget.expanded ?? _expanded;

  @override
  void initState() {
    super.initState();
    _expanded = widget.initiallyExpanded;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncEffectController();
  }

  @override
  void didUpdateWidget(SkyCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.style != widget.style) _syncEffectController();
  }

  @override
  void dispose() {
    _effectController?.dispose();
    super.dispose();
  }

  /// Creates / retunes / stops the effect controller. Called on
  /// style or dependency changes only — never per frame.
  void _syncEffectController() {
    final CardVisualSpec spec = widget.style.visual(context.palette);
    final bool animate = spec.borderEffect != CardBorderEffect.none &&
        !context.reduceMotion &&
        TickerMode.of(context);
    if (!animate) {
      _effectController?.stop();
      return;
    }
    final Duration period =
        Duration(milliseconds: (2600 / spec.borderEffectSpeed).round());
    _effectController ??= AnimationController(vsync: this, duration: period);
    if (_effectController!.duration != period) {
      _effectController!.duration = period;
    }
    if (!_effectController!.isAnimating) {
      _effectController!.repeat();
    }
  }

  Widget _bodyOrSummary(
      BuildContext context, CardVisualSpec spec, bool hasHeader) {
    if (!widget.collapsible || _isExpanded) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (hasHeader) SizedBox(height: AppSpacing.md * spec.density.factor),
          if (widget.items.isNotEmpty)
            CardInfoView(style: widget.style, items: widget.items, spec: spec),
          if (widget.child != null) ...<Widget>[
            if (widget.items.isNotEmpty)
              SizedBox(height: AppSpacing.md * spec.density.factor),
            _scaledContent(context, spec, widget.child!),
          ],
          if (widget.footer != null) ...<Widget>[
            SizedBox(height: AppSpacing.md * spec.density.factor),
            _scaledContent(context, spec, widget.footer!),
          ],
        ],
      );
    }
    if (widget.collapsedSummary == null) {
      return const SizedBox(width: double.infinity);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (hasHeader) SizedBox(height: AppSpacing.sm * spec.density.factor),
        _scaledContent(context, spec, widget.collapsedSummary!),
      ],
    );
  }

  void _toggle() {
    final bool next = !_isExpanded;
    if (widget.expanded == null) setState(() => _expanded = next);
    widget.onExpansionChanged?.call(next);
  }

  @override
  Widget build(BuildContext context) {
    final CardVisualSpec spec = widget.style.visual(context.palette);
    final BorderRadius radius = BorderRadius.circular(spec.cornerRadius);
    final bool hasHeader = widget.title != null ||
        widget.leading != null ||
        widget.trailing != null;
    final bool hasBody = widget.items.isNotEmpty ||
        widget.child != null ||
        widget.footer != null;

    Widget content = Padding(
      padding: _effectivePadding(context, spec),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (hasHeader) _header(context, spec),
          if (hasBody)
            // Summary cards swap body/summary without AnimatedSize:
            // live summary content (duration tickers, LayoutBuilders)
            // mutating during AnimatedSize layout throws.
            (widget.collapsedSummary != null
                ? _bodyOrSummary(context, spec, hasHeader)
                : AnimatedSize(
                    duration: AppMotion.effective(context, AppMotion.standard),
                    curve: AppMotion.easeOut,
                    alignment: Alignment.topCenter,
                    child: _bodyOrSummary(context, spec, hasHeader),
                  )),
        ],
      ),
    );

    // The whole card subtree — header, summary, info items,
    // child, footer, trailing controls — inherits the card's
    // resolved colours: every palette role plus the Material
    // colour scheme / text / icon / component themes are
    // remapped onto the spec (see CardVisualSpec.cardTheme),
    // and the default text / icon styles carry body /
    // secondary ink. Nothing inside the card may read the app
    // palette's text colours, so a dark appearance in the
    // light app theme (or a light one in the dark theme, or a
    // custom dark fill) never strands dark-on-dark content.
    content = Theme(
      data: spec.cardTheme(Theme.of(context)),
      child: DefaultTextStyle.merge(
        style: TextStyle(
          fontFamily: AppFonts.ui,
          fontFamilyFallback: AppFonts.uiFallback,
          fontSize: AppType.body * spec.fontScale,
          height: spec.lineSpacing,
          color: spec.bodyColor,
        ),
        child: IconTheme.merge(
          data: IconThemeData(color: spec.subtitleColor),
          child: content,
        ),
      ),
    );

    final double effectWidth = spec.borderEffect == CardBorderEffect.none
        ? 0
        : math.max(spec.borderWidth, 1.5);
    Widget card = Stack(
      children: <Widget>[
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: spec.gradient == null ? spec.backgroundColor : null,
              gradient: spec.gradient,
              borderRadius: radius,
              border: !spec.borderRainbow && spec.borderWidth > 0
                  ? Border.all(color: spec.borderColor, width: spec.borderWidth)
                  : null,
            ),
          ),
        ),
        if (spec.starField)
          const Positioned.fill(
            child:
                IgnorePointer(child: CustomPaint(painter: _StarFieldPainter())),
          ),
        if (spec.showAccentBar && spec.accentBarWidth > 0)
          Positioned(
            left: 0,
            top: spec.cornerRadius * 0.6,
            bottom: spec.cornerRadius * 0.6,
            width: spec.accentBarWidth,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: spec.accentBarColor,
                borderRadius: BorderRadius.horizontal(
                    right: Radius.circular(spec.accentBarWidth / 2)),
              ),
            ),
          ),
        content,
        if (spec.borderEffect != CardBorderEffect.none)
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: CardBorderEffectPainter(
                  effect: spec.borderEffect,
                  phase: _effectController?.value ?? 0,
                  radius: spec.cornerRadius,
                  width: effectWidth,
                  baseColor: spec.borderRainbow
                      ? spec.accentBarColor
                      : spec.borderColor,
                  intensity: spec.borderEffectIntensity,
                  animation: _effectController,
                ),
              ),
            ),
          ),
        // Whole-card tap only for onTap; collapse is a header tap
        // (see _header) so interactive children stay tappable.
        if (widget.onTap != null)
          Positioned.fill(
            child: Material(
              color: AppColors.transparent,
              child: InkWell(borderRadius: radius, onTap: widget.onTap),
            ),
          ),
      ],
    );

    card = ClipRRect(borderRadius: radius, child: card);
    if (spec.blurSigma > 0) {
      card = ClipRRect(
        borderRadius: radius,
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(
              sigmaX: spec.blurSigma, sigmaY: spec.blurSigma),
          child: card,
        ),
      );
    }
    if (spec.borderRainbow && spec.borderWidth > 0) {
      // Gradient border: rainbow shell behind the clipped card.
      card = Container(
        padding: EdgeInsets.all(spec.borderWidth),
        decoration: BoxDecoration(
          gradient:
              SweepGradient(colors: CardBorderEffectPainter.rainbowStops(0)),
          borderRadius:
              BorderRadius.circular(spec.cornerRadius + spec.borderWidth),
          boxShadow: spec.shadows,
        ),
        child: card,
      );
    } else {
      card = DecoratedBox(
        decoration:
            BoxDecoration(borderRadius: radius, boxShadow: spec.shadows),
        child: card,
      );
    }
    if (!spec.adaptiveHeight && !widget.ignoreFixedHeight) {
      // Fixed-height layout: one height for every card in the
      // list; content taller than the card scrolls inside it
      // instead of being clipped away.
      card = SizedBox(
        height: spec.fixedHeight,
        child: SingleChildScrollView(child: card),
      );
    }
    if (widget.margin != null) {
      card = Padding(padding: widget.margin!, child: card);
    }
    return card;
  }

  /// 整体字号 applied to wrapped real-card content: explicit
  /// text styles ignore DefaultTextStyle, so the font scale
  /// rides the text scaler instead (multiplied with the system
  /// scaler, never replacing it). Header / info items already
  /// carry the scale in their spec sizes and are not wrapped,
  /// so nothing scales twice.
  Widget _scaledContent(
      BuildContext context, CardVisualSpec spec, Widget child) {
    if (spec.fontScale == 1) return child;
    final MediaQueryData media = MediaQuery.of(context);
    return MediaQuery(
      data: media.copyWith(
        textScaler:
            TextScaler.linear(media.textScaler.scale(1) * spec.fontScale),
      ),
      child: child,
    );
  }

  /// Style padding / density, truly applied: without
  /// [SkyCard.contentPadding] the style padding is the padding.
  /// With it, the content's own padding scales by
  /// style-padding / cardPadding (1 at the template default, so
  /// untouched cards keep their exact layout), and a zero
  /// content padding (node / rule rows) gains the excess over
  /// the default as inset. Shrinking below the default cannot
  /// eat into the content's own layout, which the preview shows
  /// honestly because it is the same widget.
  EdgeInsets _effectivePadding(BuildContext context, CardVisualSpec spec) {
    final EdgeInsetsGeometry? own = widget.contentPadding;
    if (own == null) return EdgeInsets.all(spec.padding);
    final EdgeInsets base = own.resolve(Directionality.of(context));
    if (base == EdgeInsets.zero) {
      final double excess = spec.padding - AppSpacing.cardPadding;
      return EdgeInsets.all(excess > 0 ? excess : 0);
    }
    final double factor = spec.padding / AppSpacing.cardPadding;
    return EdgeInsets.fromLTRB(base.left * factor, base.top * factor,
        base.right * factor, base.bottom * factor);
  }

  Widget _header(BuildContext context, CardVisualSpec spec) {
    final Widget titleColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (widget.title != null)
          Text(
            widget.title!,
            style: TextStyle(
              fontFamily: AppFonts.ui,
              fontFamilyFallback: AppFonts.uiFallback,
              fontSize: spec.titleFontSize,
              fontWeight: FontWeight.w700,
              height: spec.lineSpacing,
              color: spec.titleColor,
            ),
          ),
        if (widget.subtitle != null)
          Text(
            widget.subtitle!,
            style: TextStyle(
              fontFamily: AppFonts.ui,
              fontFamilyFallback: AppFonts.uiFallback,
              fontSize: spec.subtitleFontSize,
              fontWeight: FontWeight.w400,
              height: spec.lineSpacing,
              color: spec.subtitleColor,
            ),
          ),
      ],
    );
    final Widget? capsule = !widget.collapsible
        ? null
        : Container(
            key: widget.foldKey,
            constraints: const BoxConstraints(minHeight: 36),
            padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.s10, vertical: AppSpacing.xs),
            decoration: BoxDecoration(
              color: spec.badgeBackgroundColor,
              border: Border.all(color: spec.borderColor),
              borderRadius: BorderRadius.circular(AppRadius.pill),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (!(widget.keepHeaderControlsInline &&
                    MediaQuery.textScalerOf(context).scale(1) > 1.3))
                  Flexible(
                    child: Text(
                      _isExpanded
                          ? context.pick('收起', 'Collapse')
                          : context.pick('展开', 'Expand'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: AppFonts.ui,
                        fontFamilyFallback: AppFonts.uiFallback,
                        fontSize: AppType.caption * spec.fontScale,
                        fontWeight: FontWeight.w700,
                        color: spec.badgeForegroundColor,
                      ),
                    ),
                  ),
                AnimatedRotation(
                  turns: _isExpanded ? 0.5 : 0,
                  duration: AppMotion.effective(context, AppMotion.quick),
                  child: Icon(Icons.keyboard_arrow_down,
                      size: 18 * spec.fontScale,
                      color: spec.badgeForegroundColor),
                ),
              ],
            ),
          );
    final Widget header = LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool stack = !widget.keepHeaderControlsInline &&
            (constraints.maxWidth < 380 ||
                MediaQuery.textScalerOf(context).scale(1) > 1.3);
        final List<Widget> controls = <Widget>[
          if (widget.trailing != null) widget.trailing!,
          if (capsule != null) ...<Widget>[
            const SizedBox(width: AppSpacing.sm),
            capsule,
          ],
        ];
        if (stack && controls.isNotEmpty) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  if (widget.leading != null) ...<Widget>[
                    widget.leading!,
                    SizedBox(width: AppSpacing.md * spec.density.factor),
                  ],
                  Expanded(child: titleColumn),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.sm,
                children: controls,
              ),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (widget.leading != null) ...<Widget>[
              widget.leading!,
              SizedBox(width: AppSpacing.md * spec.density.factor),
            ],
            Expanded(child: titleColumn),
            if (widget.trailing != null)
              Flexible(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: widget.trailing!,
                ),
              ),
            if (capsule != null) ...<Widget>[
              const SizedBox(width: AppSpacing.sm),
              capsule,
            ],
          ],
        );
      },
    );
    if (!widget.collapsible) return header;
    return Semantics(
      button: true,
      expanded: _isExpanded,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _toggle,
        child: header,
      ),
    );
  }
}
