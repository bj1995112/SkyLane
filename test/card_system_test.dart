// Card system: layered style model (global < scope < slot),
// sparse-diff writes, built-in templates + blank start, named
// preset library (appearance only, flow fields stripped),
// flow-card sort/text layout (info-style four档 + field
// visibility retired: facts always show, legacy detailed
// migrates to 一行一项， the rest to 流式排满）, animated border
// effects and the draft picker (sticky real preview, save /
// cancel / undo).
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
  FlowTextLayout flowTextLayout = FlowTextLayout.flow,
  CardCustomStyle custom = const CardCustomStyle(),
}) {
  return CardStyleConfig(
    global: CardStylePatch(
      appearance: appearance,
      custom: custom.copyWith(
        flowTextLayout: custom.flowTextLayout ?? flowTextLayout,
      ),
    ),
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
    test('factory default is cream gradient + flow defaults', () {
      final ResolvedCardStyle style = CardStyleConfig.factory.resolve();
      expect(style.appearance, CardAppearance.creamGradient);
      expect(style.flowSort, FlowControlSort.defaultOrder);
      expect(style.flowTextLayout, FlowTextLayout.flow);
      expect(style.flowOrder, FlowControlRole.defaultOrder);
      expect(style.custom.isEmpty, isTrue);
    });

    test('scope overrides global, slot overrides scope, sparse merges', () {
      CardStyleConfig config = const CardStyleConfig(
        global: CardStylePatch(
          appearance: CardAppearance.mint,
          custom: CardCustomStyle(
            cornerRadius: 24,
            fontScale: 1.1,
            flowSort: FlowControlSort.bySize,
            flowTextLayout: FlowTextLayout.lines,
          ),
        ),
      );
      config = config.withPatch(
        const CardStylePatch(
          appearance: CardAppearance.sakura,
          custom: CardCustomStyle(
              cornerRadius: 8, flowSort: FlowControlSort.byFrequency),
        ),
        scope: CardStyleScope.proxy,
      );
      config = config.withPatch(
        const CardStylePatch(
            custom: CardCustomStyle(flowTextLayout: FlowTextLayout.flow)),
        slotId: 'home.exit',
      );

      final ResolvedCardStyle global = config.resolve();
      expect(global.appearance, CardAppearance.mint);
      expect(global.custom.cornerRadius, 24);

      final ResolvedCardStyle proxy =
          config.resolve(scope: CardStyleScope.proxy);
      expect(proxy.appearance, CardAppearance.sakura);
      expect(proxy.flowTextLayout, FlowTextLayout.lines); // follows global
      expect(proxy.flowSort, FlowControlSort.byFrequency); // scope wins
      expect(proxy.custom.cornerRadius, 8); // scope wins
      expect(proxy.custom.fontScale, 1.1); // field-wise merge

      final ResolvedCardStyle slot =
          config.resolve(scope: CardStyleScope.proxy, slotId: 'home.exit');
      expect(slot.appearance, CardAppearance.sakura);
      expect(slot.flowTextLayout, FlowTextLayout.flow); // slot wins
      expect(slot.flowSort, FlowControlSort.byFrequency);

      // Other scopes still follow global.
      expect(config.resolve(scope: CardStyleScope.rules).appearance,
          CardAppearance.mint);
      expect(config.hasOverride(scope: CardStyleScope.proxy), isTrue);
      expect(config.hasOverride(scope: CardStyleScope.rules), isFalse);
      expect(config.hasOverride(slotId: 'home.exit'), isTrue);

      // 信息样式四档已退役：只写 infoStyle/fields 的 patch
      // 是空 patch，不存为覆盖、不写回 JSON。
      const CardStylePatch legacyOnly = CardStylePatch(
        infoStyle: CardInfoStyle.badge,
        fields: <CardInfoField>{CardInfoField.latency},
      );
      expect(legacyOnly.isEmpty, isTrue);
      expect(legacyOnly.toJson(), isEmpty);
      expect(config.withPatch(legacyOnly, slotId: 'x').hasOverride(slotId: 'x'),
          isFalse);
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

    test('reset custom keeps appearance, flow back to defaults', () {
      final CardStyleConfig config = const CardStyleConfig(
        global: CardStylePatch(
          appearance: CardAppearance.mint,
          custom: CardCustomStyle(
            cornerRadius: 4,
            flowSort: FlowControlSort.bySize,
            flowTextLayout: FlowTextLayout.lines,
          ),
        ),
      );
      final ResolvedCardStyle style = config.resetCustom().resolve();
      expect(style.appearance, CardAppearance.mint);
      expect(style.flowSort, FlowControlSort.defaultOrder);
      expect(style.flowTextLayout, FlowTextLayout.flow);
      expect(style.custom.isEmpty, isTrue);
    });

    test('legacy info style migrates to text layout, fields never hide', () {
      // 旧详细 -> 一行一项；简洁/徽标/自定义 -> 流式排满。
      for (final (CardInfoStyle, FlowTextLayout) pair
          in <(CardInfoStyle, FlowTextLayout)>[
        (CardInfoStyle.detailed, FlowTextLayout.lines),
        (CardInfoStyle.compact, FlowTextLayout.flow),
        (CardInfoStyle.badge, FlowTextLayout.flow),
        (CardInfoStyle.custom, FlowTextLayout.flow),
      ]) {
        final CardStyleConfig config =
            CardStyleConfig.fromJson(<String, dynamic>{
          'global': <String, dynamic>{'infoStyle': pair.$1.name},
        });
        expect(config.resolve().flowTextLayout, pair.$2, reason: pair.$1.name);
        // 迁移后保存不再写回旧键。
        final Map<String, dynamic> json = config.toJson();
        expect(json.toString(), isNot(contains('infoStyle')),
            reason: pair.$1.name);
        expect(json.toString(), isNot(contains('fields')),
            reason: pair.$1.name);
      }
      // 新键优先于旧迁移。
      final CardStyleConfig both = CardStyleConfig.fromJson(<String, dynamic>{
        'global': <String, dynamic>{
          'infoStyle': 'detailed',
          'custom': <String, dynamic>{'flowTextLayout': 'flow'},
        },
      });
      expect(both.resolve().flowTextLayout, FlowTextLayout.flow);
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
    test('config round-trips global, scopes, slots and flow usage', () {
      CardStyleConfig config = const CardStyleConfig(
        global: CardStylePatch(
          appearance: CardAppearance.deepSeaNight,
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
            flowSort: FlowControlSort.custom,
            flowTextLayout: FlowTextLayout.lines,
            flowOrder: <FlowControlRole>[
              FlowControlRole.speed,
              FlowControlRole.edit,
            ],
          ),
        ),
        flowUsageCounts: <String, int>{'pool.speed': 3, 'node.edit': 1},
      );
      config = config.withPatch(
          const CardStylePatch(appearance: CardAppearance.mint),
          scope: CardStyleScope.subscription);
      config = config.withPatch(
          const CardStylePatch(
              custom: CardCustomStyle(flowSort: FlowControlSort.bySize)),
          slotId: 'home.exit');
      expect(CardStyleConfig.fromJson(config.toJson()), config);
      // 退役键不写回：旧间距/高度/信息样式/字段显隐。
      final String json = config.toJson().toString();
      for (final String retired in <String>[
        'railGap',
        'adaptiveHeight',
        'fixedHeight',
        'infoStyle',
        'fields',
      ]) {
        expect(json, isNot(contains(retired)), reason: retired);
      }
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
            'railGap': 999,
            'adaptiveHeight': false,
            'fixedHeight': 140,
            'flowSort': 'nope',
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
        'flowUsageCounts': <String, dynamic>{
          'pool.speed': 999999,
          'node.edit': -5,
          'junk': 'x',
        },
      });
      final ResolvedCardStyle style = config.resolve();
      expect(style.appearance, CardAppearance.creamGradient);
      // 旧键未知/退役：流式回默认，间距与高度定死。
      expect(style.flowSort, FlowControlSort.defaultOrder);
      expect(style.flowTextLayout, FlowTextLayout.flow);
      expect(style.railGap, CardCustomStyle.defaultRailGap);
      expect(style.visual(SkyPalette.light).adaptiveHeight, isTrue);
      expect(style.custom.cornerRadius, 40);
      expect(style.custom.backgroundOpacity, 1);
      expect(style.custom.fontScale, 0.8);
      expect(style.custom.borderEffect, isNull);
      expect(config.scopes.keys, <CardStyleScope>[CardStyleScope.proxy]);
      expect(config.slots.keys, <String>['ok']);
      // 频率计数封顶/钳零，垃圾值丢弃。
      expect(config.flowUseCount(CardKind.pool, FlowControlRole.speed), 100000);
      expect(config.flowUseCount(CardKind.node, FlowControlRole.edit), 0);
      expect(config.flowUsageCounts.containsKey('junk'), isFalse);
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

    test('copyBuiltin stores appearance copy, flow fields stripped', () {
      final CardPresetLibrary library = const CardPresetLibrary().copyBuiltin(
        CardAppearance.starrySky,
        CardTemplates.of(CardAppearance.starrySky, SkyPalette.dark),
        id: 'star',
        nowMs: 5,
      );
      final CardStylePreset preset = library.byId('star')!;
      expect(preset.name, '星空 副本');
      expect(preset.builtinOrigin, CardAppearance.starrySky);
      // 我的样式只存外观：流式字段剥离（故不再 isComplete，
      // 完整性只差流式三项），外观数值完整保留。
      expect(preset.patch.custom!.flowSort, isNull);
      expect(preset.patch.custom!.flowTextLayout, isNull);
      expect(preset.patch.custom!.flowOrder, isNull);
      expect(preset.patch.custom!.isComplete, isFalse);
      expect(preset.patch.custom!.starField, isTrue);
      expect(preset.patch.custom!.cornerRadius, isNotNull);
      expect(preset.patch.custom!.backgroundColor, isNotNull);
      // 应用预设不顺带改开关顺序与说明排版。
      final CardStyleConfig before = const CardStyleConfig(
        global: CardStylePatch(
          custom: CardCustomStyle(
            flowSort: FlowControlSort.byFrequency,
            flowTextLayout: FlowTextLayout.lines,
          ),
        ),
      );
      final CardStyleConfig applied =
          library.apply(before, 'star', scope: CardStyleScope.rules);
      expect(applied.resolve(scope: CardStyleScope.rules).appearance,
          CardAppearance.starrySky);
      expect(applied.resolve(scope: CardStyleScope.rules).flowSort,
          FlowControlSort.byFrequency);
      expect(applied.resolve(scope: CardStyleScope.rules).flowTextLayout,
          FlowTextLayout.lines);
      // 全局层应用同样不顺带重置流式字段。
      final CardStyleConfig appliedGlobal = library.apply(before, 'star');
      expect(appliedGlobal.resolve().appearance, CardAppearance.starrySky);
      expect(appliedGlobal.resolve().flowSort, FlowControlSort.byFrequency);
      expect(appliedGlobal.resolve().flowTextLayout, FlowTextLayout.lines);
    });

    test('library JSON round-trips appearance, drops junk and flow', () {
      final CardPresetLibrary library = const CardPresetLibrary()
          .save('甲', CardTemplates.of(CardAppearance.mint, SkyPalette.light),
              id: 'a', nowMs: 1)
          .copyBuiltin(CardAppearance.sunset,
              CardTemplates.of(CardAppearance.sunset, SkyPalette.light),
              id: 'b', nowMs: 2);
      // 预设 JSON 不带流式/退役键；读回后外观一致且
      // 二次往返稳定（旧 infoStyle/fields 首次保存即消失）。
      final String json = library.toJson().toString();
      for (final String retired in <String>[
        'flowSort',
        'flowTextLayout',
        'flowOrder',
        'infoStyle',
        'fields',
        'railGap',
      ]) {
        expect(json, isNot(contains(retired)), reason: retired);
      }
      final CardPresetLibrary restored =
          CardPresetLibrary.fromJson(library.toJson());
      expect(restored.presets.map((CardStylePreset p) => p.name),
          <String>['甲', '落日 副本']);
      expect(restored.presets.first.patch.appearance, CardAppearance.mint);
      expect(restored.presets.first.patch.custom!.flowSort, isNull);
      expect(CardPresetLibrary.fromJson(restored.toJson()), restored);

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
    testWidgets('text layout flow/lines, facts always show, no badges',
        (WidgetTester tester) async {
      // 流式排满（默认）：给什么事实显示什么，协议不被
      // 旧简洁档藏掉，也没有徽标芯片。
      await _pump(tester, SkyCard(style: _style(), title: '流式', items: _items));
      expect(find.textContaining('42 ms'), findsOneWidget);
      expect(find.textContaining('VLESS'), findsOneWidget);
      expect(find.textContaining('1.2 GB'), findsOneWidget);
      expect(find.byType(CardInfoBadge), findsNothing);

      // 一行一项：标签与值分开成行，事实一个不少。
      await _pump(
          tester,
          SkyCard(
              style: _style(flowTextLayout: FlowTextLayout.lines),
              title: '一行一项',
              items: _items));
      expect(find.text('延迟'), findsOneWidget);
      expect(find.text('42 ms'), findsOneWidget);
      expect(find.text('协议'), findsOneWidget);
      expect(find.text('VLESS'), findsOneWidget);
      expect(find.text('1.2 GB'), findsOneWidget);
      expect(find.byType(CardInfoBadge), findsNothing);
      // 每项一行：延迟行在协议行上方，左缘对齐。
      expect(tester.getTopLeft(find.text('延迟')).dy,
          lessThan(tester.getTopLeft(find.text('协议')).dy));
      expect(tester.getTopLeft(find.text('延迟')).dx,
          closeTo(tester.getTopLeft(find.text('协议')).dx, 0.5));
      expect(tester.takeException(), isNull);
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
      expect(find.textContaining('42 ms'), findsOneWidget);
      await tester.tap(find.text('可折叠'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(lastExpansion, isFalse);
      expect(find.textContaining('42 ms'), findsNothing);
      await tester.tap(find.text('可折叠'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(lastExpansion, isTrue);
      expect(find.textContaining('42 ms'), findsOneWidget);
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

  group('lines text layout rows left-aligned', () {
    testWidgets(
        'label column fixed width, value follows left-aligned '
        'and wraps, never right-wall', (WidgetTester tester) async {
      await _pump(
        tester,
        SizedBox(
          width: 360,
          child: CardInfoView(
            style: _style(flowTextLayout: FlowTextLayout.lines),
            items: const <CardInfoItem>[
              CardInfoItem(
                  field: CardInfoField.route,
                  label: '匹配',
                  value: '后缀 a.example.com、b.example.com、c.example.com、'
                      'd.example.com、e.example.com'),
              CardInfoItem(
                  field: CardInfoField.node, label: '当前延迟', value: '42 ms'),
              CardInfoItem(
                  field: CardInfoField.protocol, label: '出口', value: '专属池'),
            ],
          ),
        ),
        size: const Size(390, 844),
      );
      // 标签左对齐同一列：短标签与长标签左缘一致。
      final double labelX = tester.getTopLeft(find.text('匹配')).dx;
      expect(tester.getTopLeft(find.text('当前延迟')).dx, closeTo(labelX, 0.5));
      expect(tester.getTopLeft(find.text('出口')).dx, closeTo(labelX, 0.5));
      // 值紧跟定宽标签列：每行值左缘一致，且紧贴最长标签
      // 右缘（小间距），不贴右墙。
      final double valueX = tester.getTopLeft(find.text('42 ms')).dx;
      expect(tester.getTopLeft(find.text('专属池')).dx, closeTo(valueX, 0.5));
      expect(valueX - tester.getTopRight(find.text('当前延迟')).dx,
          inInclusiveRange(4, 16));
      expect(valueX, lessThan(120),
          reason: 'value follows the label, not the right wall');
      // 长值在值列内换行：左缘与其它值一致、高于一行。
      final Finder longValue = find.textContaining('a.example.com');
      expect(tester.getTopLeft(longValue).dx, closeTo(valueX, 0.5));
      expect(tester.getSize(longValue).height, greaterThan(30));
      final Text longText = tester.widget<Text>(longValue);
      expect(longText.textAlign, TextAlign.start);
      expect(tester.takeException(), isNull);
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

  group('card kind fields + sparse diff', () {
    test('kind comes from slot prefix, else scope', () {
      expect(CardKind.of(slotId: 'policy.p1'), CardKind.rule);
      expect(CardKind.of(slotId: 'pool.p1'), CardKind.pool);
      expect(CardKind.of(slotId: 'single.p1'), CardKind.pool);
      expect(CardKind.of(slotId: 'node.n1'), CardKind.node);
      expect(CardKind.of(slotId: 'subscription.s1'), CardKind.subscription);
      expect(CardKind.of(scope: CardStyleScope.rules), CardKind.rule);
      expect(CardKind.of(scope: CardStyleScope.proxy), CardKind.proxy);
      expect(CardKind.of(), CardKind.all);
    });

    test('field visibility retired: kind catalog only, facts always show', () {
      // 每种卡的真实字段目录还在（预览/迁移用），但不再
      // 有信息样式档位按它过滤显隐。
      expect(CardKind.node.fields, contains(CardInfoField.protocol));
      expect(CardKind.subscription.fields, contains(CardInfoField.traffic));
      for (final CardKind kind in <CardKind>[
        CardKind.home,
        CardKind.strategy,
        CardKind.insights,
        CardKind.tools,
      ]) {
        expect(kind.fields, isEmpty, reason: kind.name);
      }
      // 只写旧信息样式的分类 patch 是空覆盖，解析回流式默认。
      const CardStyleConfig config = CardStyleConfig(
        scopes: <CardStyleScope, CardStylePatch>{
          CardStyleScope.subscription:
              CardStylePatch(infoStyle: CardInfoStyle.compact),
        },
      );
      expect(config.hasOverride(scope: CardStyleScope.subscription), isFalse);
      expect(config.resolve(scope: CardStyleScope.subscription).flowTextLayout,
          FlowTextLayout.flow);
      // Dead fields are gone from the catalog entirely.
      expect(CardInfoField.values.map((CardInfoField f) => f.name),
          isNot(contains('speed')));
    });

    test('diffAgainst keeps only what differs from below', () {
      const CardStylePatch inherited = CardStylePatch(
        appearance: CardAppearance.mint,
        custom: CardCustomStyle(
          cornerRadius: 24,
          fontScale: 1.1,
          flowSort: FlowControlSort.bySize,
          flowTextLayout: FlowTextLayout.lines,
        ),
      );
      const CardStylePatch patch = CardStylePatch(
        appearance: CardAppearance.mint, // same as below: dropped
        infoStyle: CardInfoStyle.badge, // retired: never written
        fields: <CardInfoField>{CardInfoField.latency}, // retired
        custom: CardCustomStyle(
          cornerRadius: 24, // same: dropped
          shadowStrength: 0,
          flowSort: FlowControlSort.bySize, // same: dropped
          flowTextLayout: FlowTextLayout.flow, // differs: kept
          railGap: 28, // retired: dropped
          adaptiveHeight: false, // retired: dropped
        ),
      );
      final CardStylePatch sparse = patch.diffAgainst(inherited);
      expect(sparse.appearance, isNull);
      expect(sparse.infoStyle, isNull);
      expect(sparse.fields, isNull);
      expect(sparse.custom!.toJson().keys,
          containsAll(<String>['shadowStrength', 'flowTextLayout']));
      expect(sparse.custom!.toJson().keys, hasLength(2));

      const CardStyleConfig config = CardStyleConfig(
        global: CardStylePatch(appearance: CardAppearance.mint),
        scopes: <CardStyleScope, CardStylePatch>{
          CardStyleScope.proxy: CardStylePatch(
              custom: CardCustomStyle(flowSort: FlowControlSort.byFrequency)),
        },
      );
      final CardStylePatch belowSlot = config.inheritedPatchFor(
          scope: CardStyleScope.proxy, slotId: 'pool.p1');
      expect(belowSlot.appearance, CardAppearance.mint);
      expect(belowSlot.custom!.flowSort, FlowControlSort.byFrequency);
      expect(
          config.inheritedPatchFor().appearance, CardAppearance.creamGradient);
    });

    test('blank start is a plain solid surface, gradient switch wins', () {
      final CardStylePatch blank = CardTemplates.blank(SkyPalette.light);
      expect(blank.custom!.isComplete, isTrue);
      expect(blank.custom!.gradientEnabled, isFalse);
      expect(blank.custom!.shadowStrength, 0);
      final CardVisualSpec blankSpec =
          CardStyleConfig(global: blank).resolve().visual(SkyPalette.light);
      expect(blankSpec.gradient, isNull);

      // Explicit solid beats inherited gradient stops; explicit
      // gradient beats a solid colour.
      final CardVisualSpec solid = _style(
        custom: const CardCustomStyle(
          backgroundColor: Color(0xFF123456),
          gradientStart: Color(0xFF000000),
          gradientEnd: Color(0xFFFFFFFF),
          gradientEnabled: false,
        ),
      ).visual(SkyPalette.light);
      expect(solid.gradient, isNull);
      final CardVisualSpec gradient = _style(
        custom: const CardCustomStyle(
          backgroundColor: Color(0xFF123456),
          gradientStart: Color(0xFF000000),
          gradientEnd: Color(0xFFFFFFFF),
          gradientEnabled: true,
        ),
      ).visual(SkyPalette.light);
      expect(gradient.gradient, isNotNull);
    });

    testWidgets('padding / density / font scale reach wrapped content',
        (WidgetTester tester) async {
      Future<Size> textSize(CardCustomStyle custom) async {
        await _pump(
          tester,
          SkyCard(
            style: _style(custom: custom),
            contentPadding: const EdgeInsets.all(AppSpacing.cardPadding),
            child: const Text('真实内容', style: TextStyle(fontSize: 14)),
          ),
          size: const Size(390, 844),
        );
        await tester.pump();
        return tester.getSize(find.text('真实内容'));
      }

      final Size base = await textSize(const CardCustomStyle());
      final Size scaled = await textSize(const CardCustomStyle(fontScale: 1.4));
      expect(scaled.height, greaterThan(base.height));

      Future<double> textLeft(CardCustomStyle custom) async {
        await _pump(
          tester,
          SkyCard(
            style: _style(custom: custom),
            contentPadding: const EdgeInsets.all(AppSpacing.cardPadding),
            child: const Text('真实内容'),
          ),
          size: const Size(390, 844),
        );
        await tester.pump();
        return tester.getTopLeft(find.text('真实内容')).dx;
      }

      expect(await textLeft(const CardCustomStyle(padding: 36)),
          greaterThan(await textLeft(const CardCustomStyle())));
      expect(
          await textLeft(const CardCustomStyle(density: CardDensity.spacious)),
          greaterThan(await textLeft(const CardCustomStyle())));
    });
  });

  group('draft picker: sticky preview, save / cancel / undo', () {
    Future<void> tapVisible(WidgetTester tester, Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(finder);
      await tester.pump(const Duration(milliseconds: 400));
    }

    Future<void> save(WidgetTester tester) => tapVisible(
        tester, find.byKey(const ValueKey<String>('card-editor-save')));

    testWidgets('collapsed by default, expands to sticky real preview',
        (WidgetTester tester) async {
      await _pump(
        tester,
        CardStylePicker(
          config: CardStyleConfig.factory,
          onConfigChanged: (_) {},
        ),
        size: const Size(390, 844),
      );
      expect(find.byKey(const ValueKey<String>('card-style-preview')),
          findsNothing);
      await tester
          .tap(find.byKey(const ValueKey<String>('card-style-picker-header')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey<String>('card-style-preview')),
          findsOneWidget);
      expect(find.textContaining('真实预览'), findsOneWidget);
      // Global layer previews a concrete card (pool first) and
      // can switch the preview kind.
      expect(find.textContaining('香港池 · 示例'), findsOneWidget);
      await tester
          .tap(find.byKey(const ValueKey<String>('card-preview-kind-node')));
      await tester.pumpAndSettle();
      expect(find.textContaining('东京 01 · 示例'), findsOneWidget);

      // Preview stays pinned while the controls scroll.
      final double previewTop = tester
          .getTopLeft(find.byKey(const ValueKey<String>('card-preview-sticky')))
          .dy;
      await tester.drag(
          find.byKey(const ValueKey<String>('card-editor-scroll')),
          const Offset(0, -320));
      await tester.pump(const Duration(milliseconds: 400));
      expect(
          tester
              .getTopLeft(
                  find.byKey(const ValueKey<String>('card-preview-sticky')))
              .dy,
          previewTop);
      expect(find.byKey(const ValueKey<String>('card-style-preview')),
          findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('scope edit is a draft until save, writes only the diff',
        (WidgetTester tester) async {
      CardStyleConfig config = CardStyleConfig.factory;
      int emits = 0;
      await _pump(
        tester,
        StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) {
            return CardStylePicker(
              config: config,
              initiallyExpanded: true,
              onConfigChanged: (CardStyleConfig next) {
                emits++;
                setState(() => config = next);
              },
            );
          },
        ),
      );
      await tapVisible(
          tester, find.byKey(const ValueKey<String>('card-scope-proxy')));
      await tapVisible(
          tester, find.byKey(const ValueKey<String>('card-appearance-mint')));
      // Draft only: nothing emitted yet.
      expect(emits, 0);
      expect(config.resolve(scope: CardStyleScope.proxy).appearance,
          CardAppearance.creamGradient);
      await save(tester);
      expect(emits, 1);
      expect(config.resolve(scope: CardStyleScope.proxy).appearance,
          CardAppearance.mint);
      expect(config.resolve().appearance, CardAppearance.creamGradient);
      // Only the changed field was written for that layer.
      expect(config.scopes[CardStyleScope.proxy]!.toJson(),
          <String, dynamic>{'appearance': 'mint'});
    });

    testWidgets('undo steps back, cancel discards',
        (WidgetTester tester) async {
      CardStyleConfig config = CardStyleConfig.factory;
      int emits = 0;
      await _pump(
        tester,
        StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) {
            return CardStylePicker(
              config: config,
              initiallyExpanded: true,
              onConfigChanged: (CardStyleConfig next) {
                emits++;
                setState(() => config = next);
              },
            );
          },
        ),
      );
      await tapVisible(
          tester, find.byKey(const ValueKey<String>('card-appearance-mint')));
      await tapVisible(
          tester, find.byKey(const ValueKey<String>('card-appearance-sakura')));
      await tapVisible(
          tester, find.byKey(const ValueKey<String>('card-editor-undo')));
      await save(tester);
      expect(config.resolve().appearance, CardAppearance.mint);

      await tapVisible(
          tester, find.byKey(const ValueKey<String>('card-appearance-sunset')));
      await tapVisible(
          tester, find.byKey(const ValueKey<String>('card-editor-cancel')));
      await save(tester);
      expect(config.resolve().appearance, CardAppearance.mint);
      expect(emits, 1); // the cancelled draft never emitted
    });

    testWidgets('custom from template writes one field, groups fold',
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
      await tapVisible(
          tester, find.byKey(const ValueKey<String>('card-start-custom')));
      // Groups are collapsible; only 背景 starts open.
      expect(find.byKey(const ValueKey<String>('card-custom-group-accent')),
          findsOneWidget);
      expect(find.text('显示左边条'), findsNothing);
      await tapVisible(tester,
          find.byKey(const ValueKey<String>('card-custom-group-accent')));
      expect(find.text('显示左边条'), findsOneWidget);

      await tapVisible(tester,
          find.byKey(const ValueKey<String>('card-custom-group-effect')));
      final Finder shimmer = find.byKey(const ValueKey<String>(
          'card-border-effect-CardBorderEffect.shimmer'));
      await tapVisible(tester, shimmer);
      expect(find.text('效果速度'), findsOneWidget);
      expect(config.global.custom, isNull); // still a draft
      await save(tester);
      // One slider/chip = one written field, no template copy.
      expect(config.global.custom!.toJson().keys, <String>['borderEffect']);
      expect(config.global.custom!.borderEffect, CardBorderEffect.shimmer);
      expect(config.global.appearance, CardAppearance.sakura);

      // 清除自定义 back to the template, again only on save.
      await tapVisible(
          tester, find.byKey(const ValueKey<String>('card-clear-custom')));
      await save(tester);
      expect(config.global.custom, isNull);
      expect(config.global.appearance, CardAppearance.sakura);
    });

    testWidgets('blank entry + colour point-select write only diffs',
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
      await tapVisible(
          tester, find.byKey(const ValueKey<String>('card-start-blank')));
      await save(tester);
      expect(config.resolve().appearance, CardAppearance.minimal);
      expect(config.global.custom!.isComplete, isFalse);
      expect(config.resolve().visual(SkyPalette.light).gradient, isNull);

      // Colour rows are tap-to-pick: open, tap a swatch, done.
      final Finder colour =
          find.byKey(const ValueKey<String>('card-color-background'));
      await tapVisible(tester, colour);
      await tester
          .tap(find.byKey(const ValueKey<String>('card-swatch-DB2777')));
      await tester.pump(const Duration(milliseconds: 400));
      await save(tester);
      expect(config.global.custom!.backgroundColor, const Color(0xFFDB2777));
      // gradientEnabled equals the minimal template's, so the
      // diff drops it; the render is still solid.
      expect(config.global.custom!.gradientEnabled, isNull);
      expect(config.resolve().visual(SkyPalette.light).gradient, isNull);
    });

    testWidgets('no field checkboxes; slot layer gets flow hint, facts show',
        (WidgetTester tester) async {
      CardStyleConfig config = CardStyleConfig.factory;
      await _pump(
        tester,
        StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) {
            return CardStylePicker(
              config: config,
              slotId: 'node.n1',
              slotLabel: '东京 01',
              initialScope: CardStyleScope.proxy,
              initiallyExpanded: true,
              onConfigChanged: (CardStyleConfig next) =>
                  setState(() => config = next),
            );
          },
        ),
      );
      // Node preview still shows the node's real facts.
      expect(find.textContaining('东京 01 · 示例'), findsOneWidget);
      expect(find.textContaining('42 ms'), findsWidgets);
      // 信息样式四档与字段勾选已退役：入口与勾选框都不在。
      expect(
          find.byKey(const ValueKey<String>('card-info-custom')), findsNothing);
      for (final String field in <String>[
        'region',
        'protocol',
        'latency',
        'traffic',
        'route',
        'status',
      ]) {
        expect(find.byKey(ValueKey<String>('card-field-$field')), findsNothing,
            reason: field);
      }
      // 单卡不单独排流式开关：只有说明，没有排序 chips。
      expect(find.textContaining('单卡不单独排'), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('card-flow-sort-bySize')),
          findsNothing);
      expect(find.byKey(const ValueKey<String>('card-flow-text-lines')),
          findsNothing);
      // 流式预览仍在吸顶区。
      expect(find.byKey(const ValueKey<String>('card-flow-preview')),
          findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('preset library is draft until save',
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

      await tapVisible(
          tester, find.byKey(const ValueKey<String>('card-copy-builtin')));
      expect(library.presets, isEmpty); // draft
      await save(tester);
      expect(library.presets, hasLength(1));
      expect(library.presets.single.name, '奶油渐变 副本');
      // 预设只存外观：流式字段剥离，外观数值完整。
      expect(library.presets.single.patch.custom!.flowSort, isNull);
      expect(library.presets.single.patch.custom!.flowTextLayout, isNull);
      expect(library.presets.single.patch.custom!.flowOrder, isNull);
      expect(library.presets.single.patch.custom!.cornerRadius, isNotNull);

      await tapVisible(
          tester, find.byKey(const ValueKey<String>('card-save-preset')));
      await tester.enterText(
          find.byKey(const ValueKey<String>('card-preset-name')), '我的样式');
      await tester
          .tap(find.byKey(const ValueKey<String>('card-preset-save-confirm')));
      await tester.pump(const Duration(milliseconds: 400));
      expect(library.presets, hasLength(1));
      await save(tester);
      expect(library.presets, hasLength(2));
      expect(library.presets.last.name, '我的样式');

      final String savedId = library.presets.last.id;
      await tapVisible(
          tester, find.byKey(ValueKey<String>('card-preset-copy-$savedId')));
      await save(tester);
      expect(library.presets, hasLength(3));
      final String copyId = library.presets.last.id;
      await tapVisible(
          tester, find.byKey(ValueKey<String>('card-preset-delete-$copyId')));
      await tester.tap(
          find.byKey(const ValueKey<String>('card-preset-delete-confirm')));
      await tester.pump(const Duration(milliseconds: 400));
      await save(tester);
      expect(library.presets, hasLength(2));

      // Apply writes only the diff against the layer below.
      await tapVisible(
          tester, find.byKey(const ValueKey<String>('card-appearance-mint')));
      await save(tester);
      expect(config.resolve().appearance, CardAppearance.mint);
      await tapVisible(
          tester, find.byKey(ValueKey<String>('card-preset-apply-$savedId')));
      await save(tester);
      expect(config.resolve().appearance, CardAppearance.creamGradient);
      expect(config.global, CardStyleConfig.factoryGlobal);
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
              slotId: 'pool.p1',
              slotLabel: '香港池',
              initialScope: CardStyleScope.proxy,
              initiallyExpanded: true,
              onConfigChanged: (CardStyleConfig next) =>
                  setState(() => config = next),
            );
          },
        ),
      );
      expect(
          find.byKey(const ValueKey<String>('card-scope-proxy')), findsNothing);
      await tapVisible(tester,
          find.byKey(const ValueKey<String>('card-appearance-starrySky')));
      expect(config.hasOverride(slotId: 'pool.p1'), isFalse);
      await save(tester);
      expect(config.resolve(slotId: 'pool.p1').appearance,
          CardAppearance.starrySky);
      expect(config.slots['pool.p1']!.toJson(),
          <String, dynamic>{'appearance': 'starrySky'});
      expect(config.resolve().appearance, CardAppearance.creamGradient);

      await tapVisible(
          tester, find.byKey(const ValueKey<String>('card-reset-layer')));
      await save(tester);
      expect(config.hasOverride(slotId: 'pool.p1'), isFalse);
    });
  });
}
