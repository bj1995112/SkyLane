import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/data/app_store.dart';

double _luminance(Color color) {
  double channel(double value) => value <= 0.03928
      ? value / 12.92
      : math.pow((value + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * channel(color.r) +
      0.7152 * channel(color.g) +
      0.0722 * channel(color.b);
}

double contrast(Color foreground, Color background) {
  final double a = _luminance(foreground);
  final double b = _luminance(background);
  return (math.max(a, b) + 0.05) / (math.min(a, b) + 0.05);
}

void main() {
  group('Material 3 design tokens', () {
    test('light palette text and status colours meet WCAG AA', () {
      const SkyPalette palette = SkyPalette.light;
      for (final Color surface in <Color>[
        palette.background,
        palette.surface,
      ]) {
        expect(contrast(palette.textPrimary, surface), greaterThan(4.5));
        expect(contrast(palette.textSecondary, surface), greaterThan(4.5));
        expect(contrast(palette.textMuted, surface), greaterThan(4.5));
      }
      for (final Color status in <Color>[
        palette.accentCyan,
        palette.success,
        palette.warning,
        palette.danger,
        palette.primarySolid,
      ]) {
        expect(contrast(status, palette.surface), greaterThan(4.5),
            reason: '$status on light surface');
      }
      expect(
          contrast(palette.onPrimary, palette.primarySolid), greaterThan(4.5));
      expect(contrast(palette.onAccent, palette.accentCyan), greaterThan(4.5));
      expect(
        contrast(palette.capsuleSelectedText, palette.capsuleSelected),
        greaterThan(4.5),
      );
    });

    test('dark palette text and status colours meet WCAG AA', () {
      const SkyPalette palette = SkyPalette.dark;
      for (final Color foreground in <Color>[
        palette.textPrimary,
        palette.textSecondary,
        palette.textMuted,
        palette.accentCyan,
        palette.success,
        palette.warning,
        palette.danger,
        palette.primarySolid,
      ]) {
        expect(contrast(foreground, palette.background), greaterThan(4.5),
            reason: '$foreground on dark background');
      }
      expect(
          contrast(palette.onPrimary, palette.primarySolid), greaterThan(4.5));
      expect(contrast(palette.onAccent, palette.accentCyan), greaterThan(4.5));
      expect(
        contrast(palette.capsuleSelectedText, palette.capsuleSelected),
        greaterThan(4.5),
      );
    });

    test('ColorScheme maps the full M3 system roles from the palette', () {
      final ThemeData light = AppTheme.light();
      final ThemeData dark = AppTheme.dark();
      expect(light.useMaterial3, isTrue);
      expect(dark.useMaterial3, isTrue);
      expect(light.colorScheme.primary, SkyPalette.light.primarySolid);
      expect(light.colorScheme.onPrimary, SkyPalette.light.onPrimary);
      expect(light.colorScheme.secondary, SkyPalette.light.accentCyan);
      expect(light.colorScheme.onSecondary, SkyPalette.light.onAccent);
      expect(light.colorScheme.error, SkyPalette.light.danger);
      expect(light.colorScheme.onSurface, SkyPalette.light.textPrimary);
      expect(
          light.colorScheme.onSurfaceVariant, SkyPalette.light.textSecondary);
      expect(dark.colorScheme.onPrimary, SkyPalette.dark.onPrimary);
      expect(
          dark.colorScheme.surfaceContainerLowest, SkyPalette.dark.background);
      expect(dark.extension<SkyPalette>(), SkyPalette.dark);
    });

    test('scales are ordered and component tokens keep measured values', () {
      expect(AppSpacing.xxs < AppSpacing.xs, isTrue);
      expect(AppSpacing.xs < AppSpacing.sm, isTrue);
      expect(AppSpacing.sm < AppSpacing.md, isTrue);
      expect(AppSpacing.md < AppSpacing.lg, isTrue);
      expect(AppSpacing.lg < AppSpacing.xl, isTrue);
      expect(AppRadius.card, 20);
      expect(AppRadius.sheet, 30);
      expect(AppRadius.nav, 26);
      expect(AppSpacing.cardPadding, 18);
      expect(AppSpacing.rowHeight, 64);
      expect(AppType.bodyCompact, 13);
      expect(AppMotion.toast, const Duration(milliseconds: 2400));
      expect(AppMotion.pageSwitch, const Duration(milliseconds: 350));
    });

    test('every preset theme meets WCAG AA for text roles', () {
      for (final SkyThemeId id in SkyThemeId.values) {
        if (id == SkyThemeId.custom || id == SkyThemeId.system) continue;
        final SkyPalette palette = id.palette(AppColors.catIndigo);
        final Color surface = id.brightness == Brightness.light
            ? palette.surface
            : palette.background;
        for (final Color foreground in <Color>[
          palette.textPrimary,
          palette.textSecondary,
          palette.textMuted,
          palette.primarySolid,
          palette.accentCyan,
          palette.success,
          palette.warning,
          palette.danger,
        ]) {
          expect(contrast(foreground, surface), greaterThan(4.5),
              reason: '${id.name} $foreground');
        }
        expect(
            contrast(palette.onPrimary, palette.primarySolid), greaterThan(4.5),
            reason: '${id.name} onPrimary');
        expect(contrast(palette.onAccent, palette.accentCyan), greaterThan(4.5),
            reason: '${id.name} onAccent');
        expect(
          contrast(palette.capsuleSelectedText, palette.capsuleSelected),
          greaterThan(4.5),
          reason: '${id.name} capsule',
        );
        final ThemeData theme =
            AppTheme.of(id, customSeed: AppColors.catIndigo);
        expect(theme.brightness, id.brightness);
        expect(theme.extension<SkyPalette>(), palette);
      }
    });

    test('only deepSpace/indigoNight are dark; forest/custom light', () {
      expect(SkyThemeId.cream.brightness, Brightness.light);
      expect(SkyThemeId.forest.brightness, Brightness.light);
      expect(SkyThemeId.custom.brightness, Brightness.light);
      expect(SkyThemeId.deepSpace.brightness, Brightness.dark);
      expect(SkyThemeId.indigoNight.brightness, Brightness.dark);
      // Forest canvas/surface are genuinely pale, not near-black.
      expect(SkyPalette.forest.background.computeLuminance(), greaterThan(0.7));
      expect(SkyPalette.forest.textPrimary.computeLuminance(), lessThan(0.05));
      expect(
          SkyPalette.fromSeed(AppColors.catIndigo)
              .background
              .computeLuminance(),
          greaterThan(0.7));
    });

    test('custom seed generates an AA palette for any hue', () {
      for (final Color seed in <Color>[
        const Color(0xFFFFEB3B), // yellow: hardest on white
        const Color(0xFF00E676),
        const Color(0xFFFF1744),
        const Color(0xFF2979FF),
        const Color(0xFF000000),
        const Color(0xFFFFFFFF),
        AppColors.catPink,
      ]) {
        final SkyPalette palette = SkyPalette.fromSeed(seed);
        for (final Color foreground in <Color>[
          palette.textPrimary,
          palette.textSecondary,
          palette.textMuted,
          palette.primarySolid,
          palette.accentCyan,
        ]) {
          expect(contrast(foreground, palette.surface), greaterThan(4.5),
              reason: 'seed $seed foreground $foreground');
          expect(contrast(foreground, palette.background), greaterThan(4.5),
              reason: 'seed $seed on background $foreground');
        }
        expect(contrast(palette.onPrimary, palette.primarySolid),
            greaterThan(4.5));
      }
    });

    test('theme selection persists and legacy mode migrates', () {
      expect(SkyThemeId.parse('', legacyMode: 'light'), SkyThemeId.cream);
      expect(SkyThemeId.parse('', legacyMode: 'dark'), SkyThemeId.deepSpace);
      expect(SkyThemeId.parse('', legacyMode: 'system'), SkyThemeId.system);
      expect(SkyThemeId.parse('forest'), SkyThemeId.forest);
      expect(SkyThemeId.parse('bogus'), SkyThemeId.cream);

      final AppSettings settings = AppSettings(
        themeId: 'custom',
        customThemeSeed: 0xFFDB2777,
      );
      final AppSettings restored = AppSettings.fromJson(settings.toJson());
      expect(restored.themeId, 'custom');
      expect(restored.customThemeSeed, 0xFFDB2777);

      // Old state files without the new keys still load.
      final AppSettings legacy =
          AppSettings.fromJson(<String, dynamic>{'themeMode': 'dark'});
      expect(legacy.themeId, '');
      expect(
        SkyThemeId.parse(legacy.themeId, legacyMode: legacy.themeMode),
        SkyThemeId.deepSpace,
      );
    });
  });
}
