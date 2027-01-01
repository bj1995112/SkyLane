// Appearance contrast matrix: every built-in appearance in
// both app themes (plus the other shipped palettes) must keep
// every in-card text role — title / body / subtitle / latency /
// primary / status / accent — at WCAG AA (>= 4.5:1) against
// both card-background ends and the badge fill. This is the
// 深底深字 regression guard: a dark appearance in the light app
// theme (or a light appearance / custom dark fill in the dark
// theme) used to strand app-palette text colours on the card.
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/ui/widgets/card_system.dart';

double _luminance(Color color) {
  double channel(double value) => value <= 0.03928
      ? value / 12.92
      : math.pow((value + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * channel(color.r) +
      0.7152 * channel(color.g) +
      0.0722 * channel(color.b);
}

double _contrast(Color foreground, Color background) {
  final Color fg =
      foreground.a >= 1 ? foreground : Color.alphaBlend(foreground, background);
  final double a = _luminance(fg);
  final double b = _luminance(background);
  return (math.max(a, b) + 0.05) / (math.min(a, b) + 0.05);
}

ResolvedCardStyle _style({
  CardAppearance appearance = CardAppearance.creamGradient,
  CardCustomStyle custom = const CardCustomStyle(),
}) {
  return CardStyleConfig(
    global: CardStylePatch(appearance: appearance, custom: custom),
  ).resolve();
}

/// Card backgrounds as rendered, recomputed independently of
/// the spec: gradient ends (or solid fill) over the app canvas.
List<Color> _backgrounds(CardVisualSpec spec, SkyPalette palette) {
  final List<Color> ends =
      spec.gradient?.colors ?? <Color>[spec.backgroundColor];
  return <Color>[
    for (final Color end in ends) Color.alphaBlend(end, palette.background),
  ];
}

void _expectMatrix(
    CardAppearance appearance, SkyPalette palette, String paletteName) {
  final CardVisualSpec spec = _style(appearance: appearance).visual(palette);
  final List<Color> backgrounds = _backgrounds(spec, palette);
  // The spec's own background list must be the rendered ends.
  expect(spec.backgrounds, backgrounds,
      reason: '${appearance.name}/$paletteName backgrounds');
  final List<Color> badgeBackgrounds = <Color>[
    for (final Color bg in backgrounds)
      Color.alphaBlend(spec.badgeBackgroundColor, bg),
  ];
  expect(spec.badgeBackgrounds, badgeBackgrounds,
      reason: '${appearance.name}/$paletteName badge backgrounds');

  final Map<String, Color> roles = <String, Color>{
    'title': spec.titleColor,
    'body': spec.bodyColor,
    'subtitle': spec.subtitleColor,
    'latency': spec.latencyColor,
    'primary': spec.primaryColor,
    'success': spec.successColor,
    'warning': spec.warningColor,
    'danger': spec.dangerColor,
    'accentText': spec.accentTextColor,
  };
  for (final MapEntry<String, Color> role in roles.entries) {
    for (final Color bg in <Color>[...backgrounds, ...badgeBackgrounds]) {
      expect(_contrast(role.value, bg),
          greaterThanOrEqualTo(CardVisualSpec.minTextContrast),
          reason:
              '${appearance.name}/$paletteName ${role.key} ${role.value} on $bg');
    }
  }

  // Badge text on its own fill, and tone text on its tint fill.
  for (final Color bg in badgeBackgrounds) {
    expect(_contrast(spec.badgeForegroundColor, bg), greaterThanOrEqualTo(4.5),
        reason: '${appearance.name}/$paletteName badge foreground');
    expect(_contrast(spec.badgeLatencyColor, bg), greaterThanOrEqualTo(4.5),
        reason: '${appearance.name}/$paletteName badge latency');
  }
  for (final CardInfoTone tone in CardInfoTone.values) {
    final Color fg = spec.toneColor(tone);
    for (final Color bg in backgrounds) {
      final Color tint =
          Color.alphaBlend(fg.withValues(alpha: spec.badgeTintAlpha), bg);
      expect(_contrast(fg, tint), greaterThanOrEqualTo(4.5),
          reason: '${appearance.name}/$paletteName tone $tone on tint');
    }
  }
  for (final Color bg in backgrounds) {
    final Color tint = Color.alphaBlend(
        spec.latencyColor.withValues(alpha: spec.badgeTintAlpha), bg);
    expect(_contrast(spec.latencyColor, tint), greaterThanOrEqualTo(4.5),
        reason: '${appearance.name}/$paletteName latency on tint');
  }

  // Paired label colours on their fills.
  for (final Color fill in <Color>[
    spec.primaryColor,
    spec.primaryGradientStart,
    spec.primaryGradientMid,
    spec.primaryGradientEnd,
  ]) {
    expect(_contrast(spec.onPrimaryColor, fill), greaterThanOrEqualTo(4.5),
        reason: '${appearance.name}/$paletteName onPrimary on $fill');
  }
  expect(_contrast(spec.onAccentColor, spec.latencyColor),
      greaterThanOrEqualTo(4.5),
      reason: '${appearance.name}/$paletteName onAccent');
  expect(_contrast(spec.onDangerColor, spec.dangerColor),
      greaterThanOrEqualTo(4.5),
      reason: '${appearance.name}/$paletteName onDanger');
  expect(_contrast(spec.capsuleSelectedTextColor, spec.capsuleSelectedColor),
      greaterThanOrEqualTo(4.5),
      reason: '${appearance.name}/$paletteName capsule label');
  for (final Color bg in <Color>[...backgrounds, ...badgeBackgrounds]) {
    expect(_contrast(spec.capsuleSelectedColor, bg), greaterThanOrEqualTo(4.5),
        reason: '${appearance.name}/$paletteName capsule fill distinct');
  }

  // Nested-surface text (title/body/subtitle painted on it).
  for (final Color bg in backgrounds) {
    final Color surface = Color.alphaBlend(spec.surfaceColor, bg);
    for (final Color fg in <Color>[
      spec.titleColor,
      spec.bodyColor,
      spec.subtitleColor,
    ]) {
      expect(_contrast(fg, surface), greaterThanOrEqualTo(4.5),
          reason: '${appearance.name}/$paletteName nested surface text');
    }
  }
}

void main() {
  group('contrast matrix: 10 appearances x app light/dark', () {
    for (final (String, SkyPalette) palette in <(String, SkyPalette)>[
      ('light', SkyPalette.light),
      ('dark', SkyPalette.dark),
    ]) {
      test('every role AA on both ends + badge fill (${palette.$1})', () {
        for (final CardAppearance appearance in CardAppearance.values) {
          _expectMatrix(appearance, palette.$2, palette.$1);
        }
      });
    }

    test('other shipped palettes pass the same matrix', () {
      for (final (String, SkyPalette) palette in <(String, SkyPalette)>[
        ('indigoNight', SkyPalette.indigoNight),
        ('forest', SkyPalette.forest),
        ('customSeed', SkyPalette.fromSeed(const Color(0xFFDB2777))),
      ]) {
        for (final CardAppearance appearance in CardAppearance.values) {
          _expectMatrix(appearance, palette.$2, palette.$1);
        }
      }
    });
  });

  group('already-passing colours are kept exactly', () {
    test('matching appearance + theme keeps template/palette colours', () {
      final CardVisualSpec cream = _style().visual(SkyPalette.light);
      expect(cream.titleColor, const Color(0xFF33240F));
      expect(cream.subtitleColor, const Color(0xFF6E5636));
      expect(cream.latencyColor, const Color(0xFF92400E));
      expect(cream.primaryColor, SkyPalette.light.primarySolid);
      expect(cream.successColor, SkyPalette.light.success);
      // Danger is AA on the cream ends/badge but not on its own
      // badge tint, so it derives a step darker (hue kept).
      expect(cream.dangerColor, isNot(SkyPalette.light.danger));
      for (final Color bg in cream.backgrounds) {
        final Color tint = Color.alphaBlend(
            cream.dangerColor.withValues(alpha: cream.badgeTintAlpha), bg);
        expect(_contrast(cream.dangerColor, tint), greaterThanOrEqualTo(4.5));
      }
      expect(cream.badgeBackgroundColor, const Color(0xFFF1DFC0));

      final CardVisualSpec deepSea =
          _style(appearance: CardAppearance.deepSeaNight)
              .visual(SkyPalette.dark);
      expect(deepSea.titleColor, const Color(0xFFEDF7FF));
      // Subtitle/latency template inks are AA on the card ends
      // but not on their own badge tints, so they derive a step
      // lighter; the matrix above pins the resulting contrast.
      expect(deepSea.subtitleColor, isNot(const Color(0xFFA9CFE6)));
      expect(
          _contrast(deepSea.subtitleColor, deepSea.backgrounds.last),
          greaterThan(
              _contrast(const Color(0xFFA9CFE6), deepSea.backgrounds.last)));
    });

    test('mismatched theme derives, hue preserved', () {
      // Dark appearance in the light app theme: light-theme
      // status/primary seeds are far too dark for the card.
      final CardVisualSpec deepSea =
          _style(appearance: CardAppearance.deepSeaNight)
              .visual(SkyPalette.light);
      expect(deepSea.successColor, isNot(SkyPalette.light.success));
      expect(
        (HSLColor.fromColor(deepSea.successColor).hue -
                HSLColor.fromColor(SkyPalette.light.success).hue)
            .abs(),
        lessThan(2.5), // 8-bit rounding in HSL round-trip
      );
      // Light appearance in the dark app theme: dark-theme
      // status seeds are far too light for the card.
      final CardVisualSpec cream = _style().visual(SkyPalette.dark);
      expect(cream.successColor, isNot(SkyPalette.dark.success));
      expect(cream.titleColor, const Color(0xFF33240F)); // template ink kept
    });
  });

  group('custom background derives text by contrast', () {
    test('dark custom fill on a light template re-derives all text', () {
      final CardVisualSpec spec = _style(
        custom: const CardCustomStyle(backgroundColor: Color(0xFF101828)),
      ).visual(SkyPalette.light);
      for (final Color fg in <Color>[
        spec.titleColor,
        spec.bodyColor,
        spec.subtitleColor,
        spec.latencyColor,
        spec.primaryColor,
        spec.successColor,
        spec.warningColor,
        spec.dangerColor,
      ]) {
        expect(_contrast(fg, spec.backgroundColor), greaterThanOrEqualTo(4.5),
            reason: '$fg on custom dark fill');
      }
      // The light template badge chip follows the dark card
      // instead of stranding the derived light text.
      for (final Color bg in spec.badgeBackgrounds) {
        expect(_contrast(spec.titleColor, bg), greaterThanOrEqualTo(4.5));
        expect(_contrast(spec.badgeForegroundColor, bg),
            greaterThanOrEqualTo(4.5));
      }
    });

    test('explicit text colour kept when AA, derived when not', () {
      final CardVisualSpec kept = _style(
        custom: const CardCustomStyle(
          backgroundColor: Color(0xFF101828),
          titleColor: Color(0xFFFFD166),
        ),
      ).visual(SkyPalette.light);
      expect(kept.titleColor, const Color(0xFFFFD166));

      // A materialised template copy: stored dark title on a
      // recoloured dark background must not strand.
      final CardVisualSpec derived = _style(
        custom: const CardCustomStyle(
          backgroundColor: Color(0xFF101828),
          titleColor: Color(0xFF33240F),
          subtitleColor: Color(0xFF6E5636),
        ),
      ).visual(SkyPalette.light);
      expect(derived.titleColor, isNot(const Color(0xFF33240F)));
      expect(_contrast(derived.titleColor, derived.backgroundColor),
          greaterThanOrEqualTo(4.5));
      expect(_contrast(derived.subtitleColor, derived.backgroundColor),
          greaterThanOrEqualTo(4.5));
      expect(
        (HSLColor.fromColor(derived.titleColor).hue -
                HSLColor.fromColor(const Color(0xFF33240F)).hue)
            .abs(),
        lessThan(2.5), // 8-bit rounding in HSL round-trip
      );
    });

    test('light custom fill on a dark template re-derives dark text', () {
      final CardVisualSpec spec = _style(
        appearance: CardAppearance.deepSeaNight,
        custom: const CardCustomStyle(backgroundColor: Color(0xFFFFF6E5)),
      ).visual(SkyPalette.dark);
      expect(_contrast(spec.titleColor, spec.backgroundColor),
          greaterThanOrEqualTo(4.5));
      expect(_contrast(spec.subtitleColor, spec.backgroundColor),
          greaterThanOrEqualTo(4.5));
      expect(_contrast(spec.successColor, spec.backgroundColor),
          greaterThanOrEqualTo(4.5));
    });

    test('extreme custom gradient: text passes both ends', () {
      final CardVisualSpec spec = _style(
        custom: const CardCustomStyle(
          gradientStart: Color(0xFF000000),
          gradientEnd: Color(0xFFFFFFFF),
          gradientEnabled: true,
        ),
      ).visual(SkyPalette.light);
      for (final Color fg in <Color>[
        spec.titleColor,
        spec.subtitleColor,
        spec.latencyColor,
        spec.primaryColor,
        spec.successColor,
        spec.dangerColor,
      ]) {
        for (final Color bg in spec.backgrounds) {
          expect(_contrast(fg, bg), greaterThanOrEqualTo(4.5),
              reason: '$fg on gradient end $bg');
        }
      }
    });

    test('explicit badge fill kept; badge/surface text still AA', () {
      final CardVisualSpec spec = _style(
        custom: const CardCustomStyle(
          backgroundColor: Color(0xFF101828),
          badgeBackgroundColor: Color(0xFFFFFFFF),
        ),
      ).visual(SkyPalette.light);
      expect(spec.badgeBackgroundColor, const Color(0xFFFFFFFF));
      expect(spec.badgeBackgroundExplicit, isTrue);
      for (final Color bg in spec.badgeBackgrounds) {
        expect(_contrast(spec.badgeForegroundColor, bg),
            greaterThanOrEqualTo(4.5));
        expect(
            _contrast(spec.badgeLatencyColor, bg), greaterThanOrEqualTo(4.5));
        // Tone text on the explicit white badge fill gets its
        // own derivation; the card-facing success colour stays
        // AA on the dark card (no colour is AA on both).
        expect(_contrast(spec.badgeToneColor(CardInfoTone.success), bg),
            greaterThanOrEqualTo(4.5));
      }
      // Nested surface is adjusted so title text survives on it
      // even though the explicit badge fill is white.
      final Color surface =
          Color.alphaBlend(spec.surfaceColor, spec.backgroundColor);
      expect(_contrast(spec.titleColor, surface), greaterThanOrEqualTo(4.5));
    });

    test('ensureContrast: exact keep, hue keep, best effort', () {
      const Color passing = Color(0xFF166534);
      expect(
        CardVisualSpec.ensureContrast(
            passing, const <Color>[Color(0xFFFFFFFF)]),
        passing,
      );
      final Color derived = CardVisualSpec.ensureContrast(
          const Color(0xFF34D399), const <Color>[Color(0xFFFFF9EE)]);
      expect(_contrast(derived, const Color(0xFFFFF9EE)),
          greaterThanOrEqualTo(4.5));
      expect(
        (HSLColor.fromColor(derived).hue -
                HSLColor.fromColor(const Color(0xFF34D399)).hue)
            .abs(),
        lessThan(2.5), // 8-bit rounding in HSL round-trip
      );
      // No colour is AA on black + white + mid-grey at once;
      // the best worst-case ratio is returned, not an extreme.
      final Color bestEffort = CardVisualSpec.ensureContrast(
        const Color(0xFF808080),
        const <Color>[Color(0xFF000000), Color(0xFFFFFFFF), Color(0xFF808080)],
      );
      final double worst = <Color>[
        const Color(0xFF000000),
        const Color(0xFFFFFFFF),
        const Color(0xFF808080),
      ].map((Color bg) => _contrast(bestEffort, bg)).reduce(math.min);
      expect(worst, greaterThan(2.0));
    });
  });

  group('SkyCard hands resolved colours to the whole subtree', () {
    Future<Map<String, Object?>> capture(
      WidgetTester tester, {
      required CardAppearance appearance,
      required bool dark,
    }) async {
      final Map<String, Object?> seen = <String, Object?>{};
      Widget probe(String slot) => Builder(
            builder: (BuildContext context) {
              final SkyPalette palette = context.palette;
              final ThemeData theme = Theme.of(context);
              seen['$slot.palette'] = palette;
              seen['$slot.theme'] = theme;
              seen['$slot.defaultText'] =
                  DefaultTextStyle.of(context).style.color;
              seen['$slot.icon'] = IconTheme.of(context).color;
              return const SizedBox.shrink();
            },
          );
      await tester.pumpWidget(
        MaterialApp(
          theme: dark ? AppTheme.dark() : AppTheme.light(),
          home: Scaffold(
            body: SkyCard(
              style: _style(appearance: appearance),
              title: '标题',
              subtitle: '副标题',
              trailing: probe('trailing'),
              collapsible: true,
              collapsedSummary: probe('summary'),
              child: probe('child'),
              footer: probe('footer'),
            ),
          ),
        ),
      );
      await tester.pump();
      // Fold the card so the collapsed summary builds too.
      await tester.tap(find.text('标题'));
      await tester.pump(const Duration(milliseconds: 400));
      return seen;
    }

    testWidgets('dark appearance in light app theme',
        (WidgetTester tester) async {
      final Map<String, Object?> seen = await capture(
        tester,
        appearance: CardAppearance.deepSeaNight,
        dark: false,
      );
      final CardVisualSpec spec =
          _style(appearance: CardAppearance.deepSeaNight)
              .visual(SkyPalette.light);
      for (final String slot in <String>[
        'trailing',
        'summary',
        'child',
        'footer',
      ]) {
        final SkyPalette palette = seen['$slot.palette']! as SkyPalette;
        final ThemeData theme = seen['$slot.theme']! as ThemeData;
        // Every palette role is the card's, not the app's.
        expect(palette.textPrimary, spec.bodyColor, reason: slot);
        expect(palette.textSecondary, spec.subtitleColor, reason: slot);
        expect(palette.textMuted, spec.subtitleColor, reason: slot);
        expect(palette.primarySolid, spec.primaryColor, reason: slot);
        expect(palette.onPrimary, spec.onPrimaryColor, reason: slot);
        expect(palette.accentCyan, spec.latencyColor, reason: slot);
        expect(palette.success, spec.successColor, reason: slot);
        expect(palette.warning, spec.warningColor, reason: slot);
        expect(palette.danger, spec.dangerColor, reason: slot);
        expect(palette.capsuleSelected, spec.capsuleSelectedColor,
            reason: slot);
        expect(palette.capsuleSelectedText, spec.capsuleSelectedTextColor,
            reason: slot);
        expect(palette.surface, spec.surfaceColor, reason: slot);
        expect(palette.background, spec.surfaceColor, reason: slot);
        expect(palette.sheetBackground, spec.surfaceColor, reason: slot);
        expect(palette.primaryGradientStart, spec.primaryGradientStart,
            reason: slot);
        expect(palette.primaryGradientEnd, spec.primaryGradientEnd,
            reason: slot);
        // Material channels follow the card too.
        expect(theme.brightness, Brightness.dark, reason: slot);
        expect(theme.colorScheme.primary, spec.primaryColor, reason: slot);
        expect(theme.colorScheme.onPrimary, spec.onPrimaryColor, reason: slot);
        expect(theme.colorScheme.onSurface, spec.bodyColor, reason: slot);
        expect(theme.colorScheme.onSurfaceVariant, spec.subtitleColor,
            reason: slot);
        expect(theme.colorScheme.error, spec.dangerColor, reason: slot);
        expect(theme.colorScheme.onError, spec.onDangerColor, reason: slot);
        expect(theme.textTheme.bodyMedium?.color, spec.bodyColor, reason: slot);
        expect(theme.textTheme.titleLarge?.color, spec.titleColor,
            reason: slot);
        expect(theme.textTheme.labelSmall?.color, spec.subtitleColor,
            reason: slot);
        expect(theme.iconTheme.color, spec.subtitleColor, reason: slot);
        expect(seen['$slot.defaultText'], spec.bodyColor, reason: slot);
        expect(seen['$slot.icon'], spec.subtitleColor, reason: slot);
        // Stock Material button colours are card colours.
        final ButtonStyle filled = theme.filledButtonTheme.style!;
        expect(
            filled.backgroundColor?.resolve(<WidgetState>{}), spec.primaryColor,
            reason: slot);
        expect(filled.foregroundColor?.resolve(<WidgetState>{}),
            spec.onPrimaryColor,
            reason: slot);
        final ButtonStyle text = theme.textButtonTheme.style!;
        expect(
            text.foregroundColor?.resolve(<WidgetState>{}), spec.primaryColor,
            reason: slot);
      }
    });

    testWidgets('light appearance in dark app theme',
        (WidgetTester tester) async {
      final Map<String, Object?> seen = await capture(
        tester,
        appearance: CardAppearance.creamGradient,
        dark: true,
      );
      final CardVisualSpec spec = _style().visual(SkyPalette.dark);
      final SkyPalette palette = seen['child.palette']! as SkyPalette;
      final ThemeData theme = seen['child.theme']! as ThemeData;
      expect(theme.brightness, Brightness.light);
      expect(palette.textPrimary, spec.bodyColor);
      expect(palette.success, spec.successColor);
      expect(palette.success, isNot(SkyPalette.dark.success));
      expect(theme.colorScheme.onSurface, spec.bodyColor);
      expect(seen['child.defaultText'], spec.bodyColor);
    });
  });
}
