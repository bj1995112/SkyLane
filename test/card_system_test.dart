// Card system: layered style model (global < scope < slot),
// built-in templates materialised as the custom-editing starting
// point, named preset library, info styles, animated border
// effects and the collapsible picker.
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/ui/widgets/card_style_picker.dart';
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
  final double a = _luminance(foreground);
  final double b = _luminance(background);
  return (math.max(a, b) + 0.05) / (math.min(a, b) + 0.05);
}

ResolvedCardStyle _style({
  CardAppearance appearance = CardAppearance.creamGradient,
  CardInfoStyle infoStyle = CardInfoStyle.detailed,
  Set<CardInfoField>? fields,
  CardCustomStyle custom = const CardCustomStyle(),
}) {
  return CardStyleConfig(
    global: CardStylePatch(
        appearance: appearance,
        infoStyle: infoStyle,
        fields: fields,
        custom: custom),
  ).resolve();
}

const List<CardInfoItem> _items = <CardInfoItem>[
  CardInfoItem(
      field: CardInfoField.status, value: '已连接', tone: CardInfoTone.success),
  CardInfoItem(field: CardInfoField.route, value: '代理'),
  CardInfoItem(field: CardInfoField.latency, value: '42 ms'),
  CardInfoItem(field: CardInfoField.protocol, value: 'VLESS'),
  CardInfoItem(field: CardInfoField.traffic, value: '1.2 GB'),
];

Future<void> _pump(WidgetTester tester, Widget child,
    {bool dark = false,
    bool reduceMotion = false,
    Size size = const Size(900, 3600)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: dark ? AppTheme.dark() : AppTheme.light(),
      home: Scaffold(
        body: MediaQuery(
          data: MediaQueryData(disableAnimations: reduceMotion),
          child: SingleChildScrollView(child: child),
        ),
      ),
    ),
  );
}

void main() {
  group('layered model: global < scope < slot', () {
    test('factory default is cream gradient + detailed', () {
      final ResolvedCardStyle style = CardStyleConfig.factory.resolve();
      expect(style.appearance, CardAppearance.creamGradient);
      expect(style.infoStyle, CardInfoStyle.detailed);
      expect(style.fields, CardInfoField.values);
      expect(style.custom.isEmpty, isTrue);
    });

    test('scope overrides global, slot overrides scope, sparse merges', () {
      CardStyleConfig config = const CardStyleConfig(
        global: CardStylePatch(
          appearance: CardAppearance.mint,
          infoStyle: CardInfoStyle.compact,
          custom: CardCustomStyle(cornerRadius: 24, fontScale: 1.1),
        ),
      );
      config = config.withPatch(
        const CardStylePatch(
          appearance: CardAppearance.sakura,
          custom: CardCustomStyle(cornerRadius: 8),
        ),
        scope: CardStyleScope.proxy,
      );
      config = config.withPatch(
        const CardStylePatch(infoStyle: CardInfoStyle.badge),
        slotId: 'home.exit',
      );

      final ResolvedCardStyle global = config.resolve();
      expect(global.appearance, CardAppearance.mint);
      expect(global.custom.cornerRadius, 24);

      final ResolvedCardStyle proxy =
          config.resolve(scope: CardStyleScope.proxy);
      expect(proxy.appearance, CardAppearance.sakura);
      expect(proxy.infoStyle, CardInfoStyle.compact); // follows global
      expect(proxy.custom.cornerRadius, 8); // scope wins
      expect(proxy.custom.fontScale, 1.1); // field-wise merge

      final ResolvedCardStyle slot =
          config.resolve(scope: CardStyleScope.proxy, slotId: 'home.exit');
      expect(slot.appearance, CardAppearance.sakura);
      expect(slot.infoStyle, CardInfoStyle.badge);

      // Other scopes still follow global.
      expect(config.resolve(scope: CardStyleScope.rules).appearance,
          CardAppearance.mint);
      expect(config.hasOverride(scope: CardStyleScope.proxy), isTrue);
      expect(config.hasOverride(scope: CardStyleScope.rules), isFalse);
      expect(config.hasOverride(slotId: 'home.exit'), isTrue);
    });

    test('reset layer restores follow-global / factory, keeps others', () {
      CardStyleConfig config = const CardStyleConfig(
        global: CardStylePatch(appearance: CardAppearance.sunset),
      );
      config = config.withPatch(
          const CardStylePatch(appearance: CardAppearance.mint),
          scope: CardStyleScope.rules);
      config = config.withPatch(
          const CardStylePatch(appearance: CardAppearance.sakura),
          slotId: 'a');

      final CardStyleConfig scopeReset =
          config.resetLayer(scope: CardStyleScope.rules);
      expect(scopeReset.resolve(scope: CardStyleScope.rules).appearance,
          CardAppearance.sunset);
      expect(scopeReset.hasOverride(slotId: 'a'), isTrue);

      final CardStyleConfig globalReset = config.resetLayer();
      expect(globalReset.resolve().appearance, CardAppearance.creamGradient);
      expect(globalReset.resolve(scope: CardStyleScope.rules).appearance,
          CardAppearance.mint);

      final CardStyleConfig slotReset = config.resetLayer(slotId: 'a');
      expect(slotReset.hasOverride(slotId: 'a'), isFalse);
    });

    test('reset custom keeps appearance and info style', () {
      final CardStyleConfig config = const CardStyleConfig(
        global: CardStylePatch(
          appearance: CardAppearance.mint,
          infoStyle: CardInfoStyle.badge,
          custom: CardCustomStyle(cornerRadius: 4),
        ),
      );
      final ResolvedCardStyle style = config.resetCustom().resolve();
      expect(style.appearance, CardAppearance.mint);
      expect(style.infoStyle, CardInfoStyle.badge);
      expect(style.custom.isEmpty, isTrue);
    });

    test('custom info style honours checked fields, empty included', () {
      final ResolvedCardStyle checked = _style(
        infoStyle: CardInfoStyle.custom,
        fields: <CardInfoField>{CardInfoField.latency, CardInfoField.route},
      );
      // Catalog order, not tick order.
      expect(checked.fields,
          <CardInfoField>[CardInfoField.route, CardInfoField.latency]);

      final ResolvedCardStyle empty =
          _style(infoStyle: CardInfoStyle.custom, fields: <CardInfoField>{});
      expect(empty.fields, isEmpty);

      final ResolvedCardStyle defaults =
          _style(infoStyle: CardInfoStyle.custom);
      expect(defaults.fields, CardInfoField.customDefaults);
      expect(defaults.checkedFields, CardInfoField.customDefaults.toSet());
    });
  });

  group('built-in templates', () {
    test('ten appearances, every template materialises complete', () {
      expect(CardAppearance.values, hasLength(10));
      for (final SkyPalette palette in <SkyPalette>[
        SkyPalette.light,
        SkyPalette.dark,
      ]) {
        for (final CardAppearance appearance in CardAppearance.values) {
          final CardStylePatch template = CardTemplates.of(appearance, palette);
          expect(template.appearance, appearance);
          expect(template.custom!.isComplete, isTrue,
              reason: '${appearance.name} template must not be blank');
        }
      }
    });

    test('template traits: rainbow border, frosted blur, stars, bars', () {
      CardVisualSpec specOf(CardAppearance a) =>
          _style(appearance: a).visual(SkyPalette.light);
      expect(specOf(CardAppearance.rainbowBorder).borderRainbow, isTrue);
      expect(specOf(CardAppearance.rainbowBorder).borderWidth, 2);
      expect(specOf(CardAppearance.frostedGlass).blurSigma, 18);
      expect(specOf(CardAppearance.starrySky).starField, isTrue);
      expect(specOf(CardAppearance.deepSeaNight).showAccentBar, isTrue);
      expect(specOf(CardAppearance.sunset).showAccentBar, isTrue);
      expect(specOf(CardAppearance.minimal).shadowStrength, 0);
      expect(specOf(CardAppearance.minimal).cornerRadius, 12);
      expect(specOf(CardAppearance.creamGradient).gradient, isNotNull);
      expect(specOf(CardAppearance.deepSeaNight).isDark, isTrue);
      expect(specOf(CardAppearance.creamGradient).isDark, isFalse);
    });

    test('title/subtitle/latency meet WCAG AA on every template', () {
      for (final SkyPalette palette in <SkyPalette>[
        SkyPalette.light,
        SkyPalette.dark,
      ]) {
        for (final CardAppearance appearance in CardAppearance.values) {
          final CardVisualSpec spec =
              _style(appearance: appearance).visual(palette);
          final List<Color> stops =
              spec.gradient?.colors ?? <Color>[spec.backgroundColor];
          for (final Color stop in stops) {
            final Color bg = Color.alphaBlend(stop, palette.background);
            for (final Color fg in <Color>[
              spec.titleColor,
              spec.subtitleColor,
              spec.latencyColor,
            ]) {
              expect(_contrast(fg, bg), greaterThan(4.5),
                  reason: '${appearance.name} $fg on $bg');
            }
          }
        }
      }
    });

    test('materialize copies the template, preserving sparse tweaks', () {
      const CardStylePatch sparse = CardStylePatch(
        appearance: CardAppearance.mint,
        custom: CardCustomStyle(cornerRadius: 6),
      );
      final CardStylePatch full =
          CardTemplates.materialize(sparse, SkyPalette.light);
      expect(full.custom!.isComplete, isTrue);
      expect(full.custom!.cornerRadius, 6); // tweak kept
      expect(
          full.custom!.gradientStart,
          CardTemplates.of(CardAppearance.mint, SkyPalette.light)
              .custom!
              .gradientStart);
      // The copy renders like the template apart from the tweak.
      final CardVisualSpec spec =
          CardStyleConfig(global: full).resolve().visual(SkyPalette.light);
      expect(spec.cornerRadius, 6);
      expect(
          spec.titleColor,
          _style(appearance: CardAppearance.mint)
              .visual(SkyPalette.light)
              .titleColor);
    });
  });

  group('custom values in the visual spec', () {
    test('solid background wins, gradient stops win over solid twin', () {
      final CardVisualSpec solid = _style(
        custom: const CardCustomStyle(backgroundColor: Color(0xFF123456)),
      ).visual(SkyPalette.light);
      expect(solid.gradient, isNull);
      expect(solid.backgroundColor, const Color(0xFF123456));

      final CardVisualSpec gradient = _style(
        custom: const CardCustomStyle(
          backgroundColor: Color(0xFF123456),
          gradientStart: Color(0xFF000000),
          gradientEnd: Color(0xFFFFFFFF),
          gradientDirection: CardGradientDirection.horizontal,
          backgroundOpacity: 0.5,
        ),
      ).visual(SkyPalette.light);
      expect(gradient.gradient, isNotNull);
      expect(gradient.gradient!.begin, Alignment.centerLeft);
      expect(gradient.gradient!.colors.first.a, closeTo(0.5, 0.01));
    });

    test('dark custom background re-derives readable text', () {
      final CardVisualSpec spec = _style(
        custom: const CardCustomStyle(backgroundColor: Color(0xFF101828)),
      ).visual(SkyPalette.light);
      expect(spec.isDark, isTrue);
      expect(
          _contrast(spec.titleColor, spec.backgroundColor), greaterThan(4.5));
      // Explicit title colour is respected as-is.
      final CardVisualSpec explicit = _style(
        custom: const CardCustomStyle(
          backgroundColor: Color(0xFF101828),
          titleColor: Color(0xFFFFD166),
        ),
      ).visual(SkyPalette.light);
      expect(explicit.titleColor, const Color(0xFFFFD166));
    });

    test('density scales padding, font scale scales role sizes', () {
      final CardVisualSpec spec = _style(
        custom: const CardCustomStyle(
          padding: 20,
          density: CardDensity.spacious,
          titleFontSize: 20,
          fontScale: 1.2,
          lineSpacing: 1.6,
        ),
      ).visual(SkyPalette.light);
      expect(spec.padding, closeTo(26, 0.01));
      expect(spec.titleFontSize, closeTo(24, 0.01));
      expect(spec.lineSpacing, 1.6);
      expect(spec.rowGap, greaterThan(8));
    });

    test('badge shape radii and explicit badge fill flag', () {
      expect(CardBadgeShape.pill.radiusFor(26), 13);
      expect(CardBadgeShape.rounded.radiusFor(26), 8);
      expect(CardBadgeShape.square.radiusFor(26), 2);
      final CardVisualSpec spec = _style(
        custom: const CardCustomStyle(
          badgeShape: CardBadgeShape.square,
          badgeBackgroundColor: Color(0xFF111111),
        ),
      ).visual(SkyPalette.light);
      expect(spec.badgeShape, CardBadgeShape.square);
      expect(spec.badgeBackgroundExplicit, isTrue);
      expect(
          _style().visual(SkyPalette.light).badgeBackgroundExplicit, isFalse);
    });
  });

  group('JSON persistence', () {
    test('config round-trips global, scopes and slots', () {
      CardStyleConfig config = const CardStyleConfig(
        global: CardStylePatch(
          appearance: CardAppearance.deepSeaNight,
          infoStyle: CardInfoStyle.custom,
          fields: <CardInfoField>{CardInfoField.route, CardInfoField.latency},
          custom: CardCustomStyle(
            gradientStart: Color(0xFF000000),
            gradientEnd: Color(0xFFFFFFFF),
            gradientDirection: CardGradientDirection.vertical,
            backgroundOpacity: 0.8,
            cornerRadius: 28,
            borderEffect: CardBorderEffect.shimmer,
            borderEffectSpeed: 1.5,
            badgeShape: CardBadgeShape.outline,
            density: CardDensity.compact,
          ),
        ),
      );
      config = config.withPatch(
          const CardStylePatch(appearance: CardAppearance.mint),
          scope: CardStyleScope.subscription);
      config = config.withPatch(
          const CardStylePatch(infoStyle: CardInfoStyle.badge),
          slotId: 'home.exit');
      expect(CardStyleConfig.fromJson(config.toJson()), config);
    });

    test('fromJson sanitises unknown values and clamps numbers', () {
      final CardStyleConfig config = CardStyleConfig.fromJson(<String, dynamic>{
        'global': <String, dynamic>{
          'appearance': 'bogus',
          'infoStyle': 'nope',
          'fields': <String>['latency', 'bogus', 'route'],
          'custom': <String, dynamic>{
            'cornerRadius': 999,
            'backgroundOpacity': 7,
            'fontScale': 0.1,
            'borderEffect': 'laser',
          },
        },
        'scopes': <String, dynamic>{
          'global': <String, dynamic>{'appearance': 'mint'},
          'proxy': <String, dynamic>{'appearance': 'sakura'},
          'bogus': <String, dynamic>{'appearance': 'mint'},
        },
        'slots': <String, dynamic>{
          '': <String, dynamic>{'appearance': 'mint'},
          'ok': <String, dynamic>{'appearance': 'sunset'},
        },
      });
      final ResolvedCardStyle style = config.resolve();
      expect(style.appearance, CardAppearance.creamGradient);
      expect(style.infoStyle, CardInfoStyle.detailed);
      expect(style.custom.cornerRadius, 40);
      expect(style.custom.backgroundOpacity, 1);
      expect(style.custom.fontScale, 0.8);
      expect(style.custom.borderEffect, isNull);
      expect(config.scopes.keys, <CardStyleScope>[CardStyleScope.proxy]);
      expect(config.slots.keys, <String>['ok']);
    });
  });

  group('named preset library', () {
    test('save, unique names, duplicate, rename, delete, apply', () {
      CardPresetLibrary library = const CardPresetLibrary();
      library = library.save(
          '我的薄荷', CardTemplates.of(CardAppearance.mint, SkyPalette.light),
          id: 'a', nowMs: 1);
      library = library.save(
          '我的薄荷', CardTemplates.of(CardAppearance.sakura, SkyPalette.light),
          id: 'b', nowMs: 2);
      expect(library.presets.map((CardStylePreset p) => p.name),
          <String>['我的薄荷', '我的薄荷 副本']);

      library = library.duplicate('a', newId: 'c', nowMs: 3);
      expect(library.presets.last.name, '我的薄荷 副本2');
      expect(library.presets.last.patch, library.byId('a')!.patch);

      library = library.rename('c', '  改名了  ');
      expect(library.byId('c')!.name, '改名了');
      library = library.rename('c', '   ');
      expect(library.byId('c')!.name, '未命名样式');

      final CardStyleConfig applied = library
          .apply(CardStyleConfig.factory, 'a', scope: CardStyleScope.rules);
      expect(applied.resolve(scope: CardStyleScope.rules).appearance,
          CardAppearance.mint);
      expect(applied.resolve().appearance, CardAppearance.creamGradient);

      library = library.delete('b');
      expect(library.byId('b'), isNull);
      expect(library.presets, hasLength(2));
    });

    test('copyBuiltin stores a complete editable template copy', () {
      final CardPresetLibrary library = const CardPresetLibrary().copyBuiltin(
        CardAppearance.starrySky,
        CardTemplates.of(CardAppearance.starrySky, SkyPalette.dark),
        id: 'star',
        nowMs: 5,
      );
      final CardStylePreset preset = library.byId('star')!;
      expect(preset.name, '星空 副本');
      expect(preset.builtinOrigin, CardAppearance.starrySky);
      expect(preset.patch.custom!.isComplete, isTrue);
      expect(preset.patch.custom!.starField, isTrue);
    });

    test('library JSON round-trips and drops junk', () {
      final CardPresetLibrary library = const CardPresetLibrary()
          .save('甲', CardTemplates.of(CardAppearance.mint, SkyPalette.light),
              id: 'a', nowMs: 1)
          .copyBuiltin(CardAppearance.sunset,
              CardTemplates.of(CardAppearance.sunset, SkyPalette.light),
              id: 'b', nowMs: 2);
      expect(CardPresetLibrary.fromJson(library.toJson()), library);

      final CardPresetLibrary junk =
          CardPresetLibrary.fromJson(<String, dynamic>{
        'presets': <dynamic>[
          <String, dynamic>{'name': '无 id'},
          <String, dynamic>{
            'id': 'x',
            'name': '乙',
            'patch': <String, dynamic>{}
          },
          <String, dynamic>{
            'id': 'x',
            'name': '重复',
            'patch': <String, dynamic>{}
          },
          'garbage',
        ],
      });
      expect(junk.presets, hasLength(1));
      expect(junk.presets.single.name, '乙');
    });
  });

  group('border effects', () {
    test('breathing alpha pulses with intensity, rainbow rotates', () {
      expect(
          CardBorderEffectPainter.breathingAlpha(0.25, 1), closeTo(1, 0.001));
      expect(CardBorderEffectPainter.breathingAlpha(0.75, 1),
          closeTo(0.25, 0.001));
      expect(CardBorderEffectPainter.breathingAlpha(0.75, 0), 1);
      final List<Color> stops = CardBorderEffectPainter.rainbowStops(0);
      expect(stops, hasLength(7));
      expect(stops.first, stops.last); // seamless wrap
      expect(
          CardBorderEffectPainter.rainbowStops(0.5).first, isNot(stops.first));
    });

    testWidgets('effect painter present only when an effect is on',
        (WidgetTester tester) async {
      await _pump(
          tester,
          SkyCard(
            style: _style(
                custom: const CardCustomStyle(
                    borderEffect: CardBorderEffect.shimmer)),
            title: '流光卡',
            items: _items,
          ));
      await tester.pump(const Duration(milliseconds: 300));
      final Finder painters = find.byWidgetPredicate((Widget w) =>
          w is CustomPaint && w.painter is CardBorderEffectPainter);
      expect(painters, findsOneWidget);
      final CardBorderEffectPainter painter = tester
          .widget<CustomPaint>(painters)
          .painter! as CardBorderEffectPainter;
      expect(painter.effect, CardBorderEffect.shimmer);
      expect(painter.animation, isNotNull); // repaint-only layer

      await _pump(
          tester, SkyCard(style: _style(), title: '静态卡', items: _items));
      await tester.pump();
      expect(painters, findsNothing);
    });

    testWidgets('reduced motion keeps the border static',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCard(
          style: _style(
              custom: const CardCustomStyle(
                  borderEffect: CardBorderEffect.breathing)),
          title: '呼吸卡',
          items: _items,
        ),
        reduceMotion: true,
      );
      await tester.pump(const Duration(seconds: 2));
      final CustomPaint paint = tester.widget<CustomPaint>(
          find.byWidgetPredicate((Widget w) =>
              w is CustomPaint && w.painter is CardBorderEffectPainter));
      final CardBorderEffectPainter painter =
          paint.painter! as CardBorderEffectPainter;
      expect(painter.phase, 0);
      expect(painter.animation, isNull);
    });
  });

  group('SkyCard rendering', () {
    testWidgets('info styles filter and lay out fields',
        (WidgetTester tester) async {
      await _pump(
          tester,
          SkyCard(
              style: _style(infoStyle: CardInfoStyle.compact),
              title: '简洁',
              items: _items));
      expect(find.textContaining('42 ms'), findsOneWidget);
      expect(find.textContaining('VLESS'), findsNothing); // not compact

      await _pump(
          tester,
          SkyCard(
              style: _style(infoStyle: CardInfoStyle.badge),
              title: '徽标',
              items: _items));
      expect(find.text('延迟 42 ms'), findsOneWidget);
      expect(find.text('协议 VLESS'), findsOneWidget);
      expect(find.byType(CardInfoBadge), findsNWidgets(4));

      await _pump(
          tester,
          SkyCard(
            style: _style(
                infoStyle: CardInfoStyle.custom,
                fields: <CardInfoField>{CardInfoField.latency}),
            title: '自定义',
            items: _items,
          ));
      expect(find.text('42 ms'), findsOneWidget);
      expect(find.text('代理'), findsNothing);
      expect(find.text('1.2 GB'), findsNothing);
    });

    testWidgets('collapsible card folds from the header',
        (WidgetTester tester) async {
      bool? lastExpansion;
      await _pump(
          tester,
          SkyCard(
            style: _style(),
            title: '可折叠',
            items: _items,
            collapsible: true,
            onExpansionChanged: (bool v) => lastExpansion = v,
          ));
      expect(find.text('42 ms'), findsOneWidget);
      await tester.tap(find.text('可折叠'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(lastExpansion, isFalse);
      expect(find.text('42 ms'), findsNothing);
      await tester.tap(find.text('可折叠'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(lastExpansion, isTrue);
      expect(find.text('42 ms'), findsOneWidget);
    });

    testWidgets('frosted glass adds a blur layer, others do not',
        (WidgetTester tester) async {
      await _pump(
          tester,
          SkyCard(
              style: _style(appearance: CardAppearance.frostedGlass),
              title: '毛玻璃',
              items: _items));
      expect(find.byType(BackdropFilter), findsOneWidget);
      await _pump(tester, SkyCard(style: _style(), title: '奶油', items: _items));
      expect(find.byType(BackdropFilter), findsNothing);
    });
  });

  group('phone width', () {
    testWidgets('every appearance and the picker fit 390dp',
        (WidgetTester tester) async {
      for (final CardAppearance appearance in CardAppearance.values) {
        await _pump(
          tester,
          SkyCard(
            style: _style(appearance: appearance),
            title: '当前出口',
            subtitle: '东京 01 · VLESS',
            items: _items,
            collapsible: true,
          ),
          size: const Size(390, 844),
        );
        await tester.pump();
        expect(tester.takeException(), isNull,
            reason: '${appearance.name} overflows at 390dp');
      }
      CardStyleConfig config = const CardStyleConfig(
        global: CardStylePatch(
            appearance: CardAppearance.sakura,
            custom:
                CardCustomStyle(borderEffect: CardBorderEffect.rainbowFlow)),
      );
      await _pump(
        tester,
        CardStylePicker(
          config: config,
          library: const CardPresetLibrary(),
          onConfigChanged: (CardStyleConfig next) => config = next,
          onLibraryChanged: (_) {},
          initiallyExpanded: true,
        ),
        size: const Size(390, 844),
      );
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
    });
  });

  group('collapsible picker', () {
    testWidgets('collapsed by default, expands to live preview',
        (WidgetTester tester) async {
      await _pump(
        tester,
        CardStylePicker(
          config: CardStyleConfig.factory,
          onConfigChanged: (_) {},
        ),
      );
      expect(find.byKey(const ValueKey<String>('card-style-preview')),
          findsNothing);
      await tester
          .tap(find.byKey(const ValueKey<String>('card-style-picker-header')));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const ValueKey<String>('card-style-preview')),
          findsOneWidget);
      expect(find.text('实时预览'), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('card-appearance-mint')),
          findsOneWidget);
    });

    testWidgets('scope switch edits only that scope',
        (WidgetTester tester) async {
      CardStyleConfig config = CardStyleConfig.factory;
      await _pump(
        tester,
        StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) {
            return CardStylePicker(
              config: config,
              initiallyExpanded: true,
              onConfigChanged: (CardStyleConfig next) =>
                  setState(() => config = next),
            );
          },
        ),
      );
      await tester.tap(find.byKey(const ValueKey<String>('card-scope-proxy')));
      await tester.pump();
      await tester.ensureVisible(
          find.byKey(const ValueKey<String>('card-appearance-mint')));
      await tester
          .tap(find.byKey(const ValueKey<String>('card-appearance-mint')));
      await tester.pump();
      expect(config.resolve(scope: CardStyleScope.proxy).appearance,
          CardAppearance.mint);
      expect(config.resolve().appearance, CardAppearance.creamGradient);
    });

    testWidgets('custom editing starts from the template copy',
        (WidgetTester tester) async {
      CardStyleConfig config = const CardStyleConfig(
        global: CardStylePatch(appearance: CardAppearance.sakura),
      );
      await _pump(
        tester,
        StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) {
            return CardStylePicker(
              config: config,
              initiallyExpanded: true,
              onConfigChanged: (CardStyleConfig next) =>
                  setState(() => config = next),
            );
          },
        ),
      );
      final Finder start =
          find.byKey(const ValueKey<String>('card-start-custom'));
      await tester.ensureVisible(start);
      await tester.tap(start);
      await tester.pump(const Duration(milliseconds: 400));
      // Complete copy of the sakura template, not blank.
      final CardCustomStyle custom = config.global.custom!;
      expect(custom.isComplete, isTrue);
      expect(custom.cornerRadius, AppRadius.card);
      expect(
          custom.gradientStart,
          CardTemplates.of(CardAppearance.sakura, SkyPalette.light)
              .custom!
              .gradientStart);
      // Editors are now visible with template values.
      // Slider label plus the 圆角 badge-shape chip.
      expect(find.text('圆角'), findsNWidgets(2));
      expect(find.text('左边条'), findsOneWidget);
      expect(find.text('徽标形状'), findsOneWidget);
      expect(find.text('边框动态效果'), findsOneWidget);

      // Turning on 流光 writes the effect into the copy.
      final Finder shimmer = find.byKey(const ValueKey<String>(
          'card-border-effect-CardBorderEffect.shimmer'));
      await tester.scrollUntilVisible(shimmer, 200,
          scrollable: find.byType(Scrollable).first);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(shimmer);
      await tester.pump(const Duration(milliseconds: 100));
      expect(config.global.custom!.borderEffect, CardBorderEffect.shimmer);
      // Let the AnimatedSize finish growing before scrolling on.
      await tester.pump(const Duration(milliseconds: 800));
      expect(find.text('效果速度'), findsOneWidget);

      // 恢复模板默认 clears the copy again.
      final Finder clear =
          find.byKey(const ValueKey<String>('card-clear-custom'));
      await tester.scrollUntilVisible(clear, 200,
          scrollable: find.byType(Scrollable).first);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(clear);
      await tester.pump(const Duration(milliseconds: 400));
      expect(config.global.custom, isNull);
      expect(config.global.appearance, CardAppearance.sakura);
    });

    testWidgets('custom info style field checkboxes drive the preview',
        (WidgetTester tester) async {
      CardStyleConfig config = CardStyleConfig.factory;
      await _pump(
        tester,
        StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) {
            return CardStylePicker(
              config: config,
              initiallyExpanded: true,
              onConfigChanged: (CardStyleConfig next) =>
                  setState(() => config = next),
            );
          },
        ),
      );
      final Finder customChip =
          find.byKey(const ValueKey<String>('card-info-custom'));
      await tester.ensureVisible(customChip);
      await tester.tap(customChip);
      await tester.pump();
      expect(config.resolve().infoStyle, CardInfoStyle.custom);
      expect(find.text('42 ms'), findsOneWidget);

      final Finder latencyChip =
          find.byKey(const ValueKey<String>('card-field-latency'));
      await tester.ensureVisible(latencyChip);
      await tester.tap(latencyChip);
      await tester.pump();
      expect(config.resolve().checkedFields,
          isNot(contains(CardInfoField.latency)));
      expect(find.text('42 ms'), findsNothing);
    });

    testWidgets('preset save / copy builtin / duplicate / delete / apply',
        (WidgetTester tester) async {
      CardStyleConfig config = CardStyleConfig.factory;
      CardPresetLibrary library = const CardPresetLibrary();
      await _pump(
        tester,
        StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) {
            return CardStylePicker(
              config: config,
              library: library,
              initiallyExpanded: true,
              onConfigChanged: (CardStyleConfig next) =>
                  setState(() => config = next),
              onLibraryChanged: (CardPresetLibrary next) =>
                  setState(() => library = next),
            );
          },
        ),
      );

      // Copy the built-in template into the library.
      final Finder copyBuiltin =
          find.byKey(const ValueKey<String>('card-copy-builtin'));
      await tester.ensureVisible(copyBuiltin);
      await tester.tap(copyBuiltin);
      await tester.pump();
      expect(library.presets, hasLength(1));
      expect(library.presets.single.name, '奶油渐变 副本');
      expect(library.presets.single.patch.custom!.isComplete, isTrue);

      // Save the current look under a chosen name.
      final Finder save =
          find.byKey(const ValueKey<String>('card-save-preset'));
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.enterText(
          find.byKey(const ValueKey<String>('card-preset-name')), '我的样式');
      await tester
          .tap(find.byKey(const ValueKey<String>('card-preset-save-confirm')));
      await tester.pump(const Duration(milliseconds: 400));
      expect(library.presets, hasLength(2));
      expect(library.presets.last.name, '我的样式');

      // Duplicate then delete the duplicate.
      final String savedId = library.presets.last.id;
      final Finder duplicate =
          find.byKey(ValueKey<String>('card-preset-copy-$savedId'));
      await tester.ensureVisible(duplicate);
      await tester.tap(duplicate);
      await tester.pump();
      expect(library.presets, hasLength(3));
      final String copyId = library.presets.last.id;
      final Finder delete =
          find.byKey(ValueKey<String>('card-preset-delete-$copyId'));
      await tester.ensureVisible(delete);
      await tester.tap(delete);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(
          find.byKey(const ValueKey<String>('card-preset-delete-confirm')));
      await tester.pump(const Duration(milliseconds: 400));
      expect(library.presets, hasLength(2));

      // Apply writes the preset into the global layer.
      config = const CardStyleConfig(
          global: CardStylePatch(appearance: CardAppearance.mint));
      final Finder apply =
          find.byKey(ValueKey<String>('card-preset-apply-$savedId'));
      await tester.ensureVisible(apply);
      await tester.tap(apply);
      await tester.pump();
      expect(config.resolve().appearance, CardAppearance.creamGradient);
    });

    testWidgets('slot picker edits only that slot and resets to follow',
        (WidgetTester tester) async {
      CardStyleConfig config = CardStyleConfig.factory;
      await _pump(
        tester,
        StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) {
            return CardStylePicker(
              config: config,
              slotId: 'home.exit',
              slotLabel: '首页当前出口',
              initiallyExpanded: true,
              onConfigChanged: (CardStyleConfig next) =>
                  setState(() => config = next),
            );
          },
        ),
      );
      expect(
          find.byKey(const ValueKey<String>('card-scope-proxy')), findsNothing);
      await tester.ensureVisible(
          find.byKey(const ValueKey<String>('card-appearance-starrySky')));
      await tester
          .tap(find.byKey(const ValueKey<String>('card-appearance-starrySky')));
      await tester.pump();
      expect(config.resolve(slotId: 'home.exit').appearance,
          CardAppearance.starrySky);
      expect(config.resolve().appearance, CardAppearance.creamGradient);

      final Finder reset =
          find.byKey(const ValueKey<String>('card-reset-layer'));
      await tester.ensureVisible(reset);
      await tester.tap(reset);
      await tester.pump();
      expect(config.hasOverride(slotId: 'home.exit'), isFalse);
    });
  });
}
