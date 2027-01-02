/// Card-style integration: AppSettings persistence, provider
/// layering (global < scope < single-card slot) on real list
/// rows, the single-card entry opening the same editor
/// template, flow-card editor first screen (retired rail-gap
/// slider / adaptive height / info-style controls absent),
/// and the settings-page entry + recommended reset (flow
/// sort/text diff items, frequency counts kept).
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/ui/mock_data.dart';
import 'package:skylane/ui/pages/settings_page.dart';
import 'package:skylane/ui/pages/strategy_page.dart';
import 'package:skylane/ui/widgets/card_style_picker.dart';
import 'package:skylane/ui/widgets/card_system.dart';
import 'package:skylane/ui/widgets/node_picker.dart';
import 'package:skylane/ui/widgets/pool_card.dart';

ExitNode _node(String id) => ExitNode(
      id: id,
      name: '节点 $id',
      regionCode: 'JP',
      regionName: '日本',
      city: '东京',
      protocol: 'VLESS',
      latencyMs: 42,
      latencyLabel: '42 ms',
      jitterMs: 2,
      lossPercent: 0,
      score: 90,
      loadPercent: 10,
      uptimePercent: 99,
      downloadMbps: 100,
      uploadMbps: 50,
      exitIp: '',
      sourceName: '订阅A',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('AppSettings round-trips card config + preset library', () {
    final AppSettings settings = AppSettings(
      cardStyleConfig: const CardStyleConfig(
        global: CardStylePatch(
          appearance: CardAppearance.mint,
          custom: CardCustomStyle(
            flowSort: FlowControlSort.byFrequency,
            flowTextLayout: FlowTextLayout.lines,
          ),
        ),
        scopes: <CardStyleScope, CardStylePatch>{
          CardStyleScope.rules:
              CardStylePatch(appearance: CardAppearance.sakura),
        },
        slots: <String, CardStylePatch>{
          'proxy.pool.p1': CardStylePatch(appearance: CardAppearance.sunset),
        },
        flowUsageCounts: <String, int>{'pool.speed': 7},
      ),
      cardPresetLibrary: const CardPresetLibrary().save(
        '我的薄荷',
        const CardStylePatch(appearance: CardAppearance.mint),
        id: 'preset-1',
        nowMs: 1,
      ),
    );
    final AppSettings restored = AppSettings.fromJson(settings.toJson());
    expect(restored.cardStyleConfig, settings.cardStyleConfig);
    expect(restored.cardPresetLibrary, settings.cardPresetLibrary);
    // Old state files without the keys load as factory/empty.
    final AppSettings legacy = AppSettings.fromJson(<String, dynamic>{});
    expect(legacy.cardStyleConfig, CardStyleConfig.factory);
    expect(legacy.cardPresetLibrary.presets, isEmpty);
    // 旧存档带退役键：读入迁移/忽略，保存后消失。
    final AppSettings oldFile = AppSettings.fromJson(<String, dynamic>{
      'cardStyleConfig': <String, dynamic>{
        'global': <String, dynamic>{
          'appearance': 'mint',
          'infoStyle': 'detailed',
          'fields': <String>['latency'],
          'custom': <String, dynamic>{
            'railGap': 28,
            'adaptiveHeight': false,
            'fixedHeight': 140,
          },
        },
      },
    });
    expect(oldFile.cardStyleConfig.resolve().flowTextLayout,
        FlowTextLayout.lines); // detailed -> 一行一项
    expect(oldFile.cardStyleConfig.resolve().railGap,
        CardCustomStyle.defaultRailGap);
    final String saved = oldFile.toJson().toString();
    for (final String retired in <String>[
      'infoStyle',
      'railGap',
      'adaptiveHeight',
      'fixedHeight',
    ]) {
      expect(saved, isNot(contains(retired)), reason: retired);
    }
  });

  testWidgets('node row: scope appearance applies, facts always show',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const CardStyleConfig config = CardStyleConfig(
      global: CardStylePatch(appearance: CardAppearance.creamGradient),
      scopes: <CardStyleScope, CardStylePatch>{
        CardStyleScope.proxy:
            CardStylePatch(appearance: CardAppearance.deepSeaNight),
      },
      slots: <String, CardStylePatch>{
        // 旧单卡信息样式覆盖已退役：不藏协议/延迟。
        'node.n1': CardStylePatch(infoStyle: CardInfoStyle.compact),
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: CardStyleScopeProvider(
          config: config,
          library: const CardPresetLibrary(),
          onPersist: (CardStyleConfig c, CardPresetLibrary l) {},
          child: Scaffold(
            body: Column(
              children: <Widget>[
                NodePickerRow(node: _node('n1'), selected: false, onTap: () {}),
                NodePickerRow(node: _node('n2'), selected: false, onTap: () {}),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    // Both rows are SkyCards in the proxy-scope appearance.
    final List<SkyCard> cards =
        tester.widgetList<SkyCard>(find.byType(SkyCard)).toList();
    expect(cards, hasLength(2));
    // 节点行高度随内容，与代理标准卡一致忽略固定高度。
    expect(cards.every((SkyCard c) => c.ignoreFixedHeight), isTrue);
    expect(
      cards.every(
          (SkyCard c) => c.style.appearance == CardAppearance.deepSeaNight),
      isTrue,
    );
    // 定版事实常显：两行协议与延迟胶囊都在，单卡旧
    // 覆盖藏不掉。
    expect(find.text('VLESS'), findsNWidgets(2));
    expect(find.text('42 ms'), findsNWidgets(2));
    expect(find.byType(CardInfoBadge), findsNothing);
    // Node rows collapse by default; chevron expands details
    // (region · city · source) without selecting.
    expect(find.textContaining('日本 · 东京'), findsNothing);
    await tester.tap(find.text('展开').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('日本 · 东京'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('legacy info-style migration matrix (audit)', () {
    // 旧四档只剩迁移口径：详细 -> 一行一项，其余 -> 流式。
    for (final (String, FlowTextLayout) pair in <(String, FlowTextLayout)>[
      ('detailed', FlowTextLayout.lines),
      ('compact', FlowTextLayout.flow),
      ('badge', FlowTextLayout.flow),
      ('custom', FlowTextLayout.flow),
    ]) {
      final CardStyleConfig config = CardStyleConfig.fromJson(<String, dynamic>{
        'scopes': <String, dynamic>{
          'proxy': <String, dynamic>{'infoStyle': pair.$1},
        },
      });
      expect(
          config.resolve(scope: CardStyleScope.proxy).flowTextLayout, pair.$2,
          reason: pair.$1);
    }
    // Appearance-only kinds expose no info fields at all.
    for (final CardKind kind in <CardKind>[
      CardKind.home,
      CardKind.homeConnection,
      CardKind.strategy,
      CardKind.strategyScene,
      CardKind.strategyFlow,
    ]) {
      expect(kind.fields, isEmpty, reason: kind.name);
    }
  });

  testWidgets('node facts show in flow and lines, legacy styles migrate',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Future<void> pumpConfig(CardStyleConfig config) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: CardStyleScopeProvider(
            config: config,
            library: const CardPresetLibrary(),
            onPersist: (CardStyleConfig c, CardPresetLibrary l) {},
            child: Scaffold(
              body: NodePickerRow(
                  node: _node('n1'), selected: false, onTap: () {}),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    // 流式排满（默认）：协议/延迟胶囊/来源常显同一行，
    // 无徽标芯片。
    await pumpConfig(CardStyleConfig.factory);
    expect(find.byType(CardInfoBadge), findsNothing);
    expect(find.text('VLESS'), findsOneWidget);
    expect(find.text('42 ms'), findsOneWidget);
    expect(find.textContaining('来源 订阅A'), findsOneWidget);
    expect(tester.getCenter(find.text('VLESS')).dy,
        closeTo(tester.getCenter(find.text('42 ms')).dy, 4));

    // 一行一项：事实一个不少，摘要字段逐行排。
    await pumpConfig(const CardStyleConfig(
      global: CardStylePatch(
          custom: CardCustomStyle(flowTextLayout: FlowTextLayout.lines)),
    ));
    expect(find.byType(CardInfoBadge), findsNothing);
    expect(find.text('VLESS'), findsOneWidget);
    expect(find.text('42 ms'), findsOneWidget);
    expect(find.textContaining('来源 订阅A'), findsOneWidget);
    expect(tester.getTopLeft(find.text('VLESS')).dy,
        lessThan(tester.getTopLeft(find.text('42 ms')).dy));
    expect(tester.getTopLeft(find.text('42 ms')).dy,
        lessThan(tester.getTopLeft(find.textContaining('来源 订阅A')).dy));

    // 旧徽标/简洁/自定义存档迁移为流式：不再藏协议、
    // 不再出芯片；旧详细迁移为一行一项，事实常显。
    for (final String legacy in <String>[
      'badge',
      'compact',
      'custom',
      'detailed',
    ]) {
      await pumpConfig(CardStyleConfig.fromJson(<String, dynamic>{
        'global': <String, dynamic>{'infoStyle': legacy},
      }));
      expect(find.byType(CardInfoBadge), findsNothing, reason: legacy);
      expect(find.textContaining('VLESS'), findsOneWidget, reason: legacy);
      expect(find.textContaining('42 ms'), findsOneWidget, reason: legacy);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('adaptive/fixed height retired: height always fits content',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    expect(
      CardStyleConfig.factory.resolve().custom.adaptiveHeight,
      isNull,
    );
    Widget card(bool adaptive) => MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SkyCard(
              key: const ValueKey<String>('adaptive-card'),
              style: CardStyleConfig(
                global: CardStylePatch(
                  custom: CardCustomStyle(
                    adaptiveHeight: adaptive,
                    fixedHeight: 140,
                  ),
                ),
              ).resolve(),
              title: '标题',
              subtitle: '副标题',
              items: const <CardInfoItem>[
                CardInfoItem(field: CardInfoField.status, value: '已连接'),
                CardInfoItem(field: CardInfoField.route, value: '代理'),
                CardInfoItem(field: CardInfoField.latency, value: '42 ms'),
                CardInfoItem(field: CardInfoField.traffic, value: '1.2 GB'),
                CardInfoItem(field: CardInfoField.node, value: '东京 01'),
                CardInfoItem(field: CardInfoField.protocol, value: 'VLESS'),
              ],
            ),
          ),
        );
    await tester.pumpWidget(card(true));
    await tester.pump();
    final double contentHeight = tester
        .getSize(find.byKey(const ValueKey<String>('adaptive-card')))
        .height;
    // 旧「关自适应定高 140」不生效：同高、不是 140、
    // 内容不进内部滚动。
    await tester.pumpWidget(card(false));
    await tester.pump();
    expect(
      tester
          .getSize(find.byKey(const ValueKey<String>('adaptive-card')))
          .height,
      contentHeight,
    );
    expect(contentHeight, isNot(140));
    expect(find.byType(SingleChildScrollView), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('pool header facts always show, legacy style cannot filter',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Widget header(CardStyleConfig config) => PoolCardHeader(
          name: '香港池',
          modeLabel: '自动',
          modeColor: AppColors.accentBlue,
          currentLabel: '当前 节点A',
          latencyText: '42 ms',
          latencyColor: AppColors.accentBlue,
          metaLine: '3节点 · 健康 3',
          timingLine: '08:00 已测 · 下次 08:15',
          style: config.resolve(scope: CardStyleScope.proxy),
        );
    for (final CardStyleConfig config in <CardStyleConfig>[
      CardStyleConfig.factory,
      // 旧简洁档曾藏更新时间；迁移后事实常显。
      CardStyleConfig.fromJson(<String, dynamic>{
        'global': <String, dynamic>{'infoStyle': 'compact'},
      }),
      const CardStyleConfig(
        global: CardStylePatch(
            custom: CardCustomStyle(flowTextLayout: FlowTextLayout.lines)),
      ),
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(body: header(config)),
        ),
      );
      await tester.pump();
      expect(find.textContaining('3节点 · 健康 3'), findsOneWidget);
      expect(find.textContaining('08:00 已测'), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('single-card entry opens the same picker template',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    CardStyleConfig persisted = CardStyleConfig.factory;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        // Provider above the navigator, exactly as main.dart
        // mounts it, so the editor sheet inherits it.
        builder: (BuildContext context, Widget? child) =>
            CardStyleScopeProvider(
          config: CardStyleConfig.factory,
          library: const CardPresetLibrary(),
          onPersist: (CardStyleConfig c, CardPresetLibrary l) => persisted = c,
          child: child ?? const SizedBox.shrink(),
        ),
        home: const Scaffold(
          body: CardStyleEntryButton(
            slotId: 'pool.p1',
            slotLabel: '香港池',
            scope: CardStyleScope.proxy,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester
        .tap(find.byKey(const ValueKey<String>('card-style-entry-pool.p1')));
    await tester.pumpAndSettle();
    // Same collapsible editor template as settings, slot-pinned.
    expect(find.byType(CardStylePicker), findsOneWidget);
    expect(find.textContaining('香港池'), findsWidgets);
    expect(find.textContaining('只改这一张卡'), findsOneWidget);
    // Picking a template is a draft: nothing persists until
    // 保存， which writes only this slot (debounced) and closes
    // the sheet.
    final Finder mint =
        find.byKey(const ValueKey<String>('card-appearance-mint'));
    await tester.ensureVisible(mint);
    await tester.pumpAndSettle();
    await tester.tap(mint);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(persisted.slots, isEmpty);
    await tester.tap(find.byKey(const ValueKey<String>('card-editor-save')));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(CardStylePicker), findsNothing);
    expect(
      persisted.slots['pool.p1']?.appearance,
      CardAppearance.mint,
    );
    expect(persisted.slots['pool.p1']!.toJson(),
        <String, dynamic>{'appearance': 'mint'});
    expect(persisted.global, CardStyleConfig.factoryGlobal);
    expect(persisted.scopes, isEmpty);
  });

  testWidgets('rule palette theme save restyles that rule card',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final AppController app = AppController();
    final EngineController engine = EngineController(app: app);
    CardStyleConfig persisted = CardStyleConfig.factory;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        builder: (BuildContext context, Widget? child) =>
            CardStyleScopeProvider(
          config: CardStyleConfig.factory,
          library: const CardPresetLibrary(),
          onPersist: (CardStyleConfig c, CardPresetLibrary l) => persisted = c,
          child: child ?? const SizedBox.shrink(),
        ),
        home: Scaffold(body: StrategyPage(engine: engine, controller: app)),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    final String firstName = engine.profile.policies.first.name;
    final String firstId = engine.profile.policies.first.id;
    await tester.scrollUntilVisible(find.text(firstName), 200,
        scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(find.text(firstName));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text(firstName));
    await tester.pump(const Duration(milliseconds: 400));
    final Finder palette =
        find.byKey(ValueKey<String>('card-style-entry-policy.$firstId'));
    expect(palette, findsOneWidget);
    await tester.ensureVisible(palette);
    await tester.tap(palette);
    await tester.pumpAndSettle();
    final Finder deepSea =
        find.byKey(const ValueKey<String>('card-appearance-deepSeaNight'));
    await tester.ensureVisible(deepSea);
    await tester.tap(deepSea);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const ValueKey<String>('card-editor-save')));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(CardStylePicker), findsNothing);
    expect(persisted.slots['policy.$firstId']?.appearance,
        CardAppearance.deepSeaNight);
    final List<SkyCard> cards =
        tester.widgetList<SkyCard>(find.byType(SkyCard)).toList();
    expect(
      cards.any(
          (SkyCard c) => c.style.appearance == CardAppearance.deepSeaNight),
      isTrue,
    );
  });

  testWidgets('picking a theme overrides inherited global custom colours',
      (WidgetTester tester) async {
    // Regression: global custom colours merge over the template
    // at render time, so a slot/scope theme pick that only
    // stored the appearance saved with no visible change.
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const Color red = Color(0xFFDC2626);
    const CardStyleConfig initial = CardStyleConfig(
      global: CardStylePatch(
        appearance: CardAppearance.creamGradient,
        infoStyle: CardInfoStyle.detailed,
        custom: CardCustomStyle(
          backgroundColor: red,
          gradientStart: red,
          gradientEnd: red,
          gradientEnabled: true,
        ),
      ),
    );
    CardStyleConfig persisted = initial;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        builder: (BuildContext context, Widget? child) =>
            CardStyleScopeProvider(
          config: initial,
          library: const CardPresetLibrary(),
          onPersist: (CardStyleConfig c, CardPresetLibrary l) => persisted = c,
          child: child ?? const SizedBox.shrink(),
        ),
        home: const Scaffold(
          body: CardStyleEntryButton(
            slotId: 'policy.policy-private',
            slotLabel: '局域网直连',
            scope: CardStyleScope.rules,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(
        const ValueKey<String>('card-style-entry-policy.policy-private')));
    await tester.pumpAndSettle();
    // Pick a different theme: deep sea must win over global red.
    final Finder deepSea =
        find.byKey(const ValueKey<String>('card-appearance-deepSeaNight'));
    await tester.ensureVisible(deepSea);
    await tester.tap(deepSea);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const ValueKey<String>('card-editor-save')));
    await tester.pump(const Duration(milliseconds: 800));
    ResolvedCardStyle resolved = persisted.resolve(
        scope: CardStyleScope.rules, slotId: 'policy.policy-private');
    expect(resolved.appearance, CardAppearance.deepSeaNight);
    expect(resolved.visual(SkyPalette.light).gradient?.colors,
        isNot(contains(red)));
    expect(resolved.visual(SkyPalette.light).backgroundColor, isNot(red));

    // Picking the inherited appearance itself also resets to
    // the template instead of keeping the global custom red.
    await tester.tap(find.byKey(
        const ValueKey<String>('card-style-entry-policy.policy-private')));
    await tester.pumpAndSettle();
    final Finder cream =
        find.byKey(const ValueKey<String>('card-appearance-creamGradient'));
    await tester.ensureVisible(cream);
    await tester.tap(cream);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const ValueKey<String>('card-editor-save')));
    await tester.pump(const Duration(milliseconds: 800));
    resolved = persisted.resolve(
        scope: CardStyleScope.rules, slotId: 'policy.policy-private');
    expect(resolved.appearance, CardAppearance.creamGradient);
    expect(resolved.visual(SkyPalette.light).gradient?.colors,
        isNot(contains(red)));
  });

  testWidgets('editor save works after the palette entry unmounts',
      (WidgetTester tester) async {
    // Same sheet backs every palette entry; the entry may
    // unmount while the sheet is open (list rebuild/scroll).
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    CardStyleConfig persisted = CardStyleConfig.factory;
    bool showEntry = true;
    late StateSetter setHarnessState;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        builder: (BuildContext context, Widget? child) =>
            CardStyleScopeProvider(
          config: CardStyleConfig.factory,
          library: const CardPresetLibrary(),
          onPersist: (CardStyleConfig c, CardPresetLibrary l) => persisted = c,
          child: child ?? const SizedBox.shrink(),
        ),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              setHarnessState = setState;
              return showEntry
                  ? const CardStyleEntryButton(
                      slotId: 'pool.p1',
                      slotLabel: '香港池',
                      scope: CardStyleScope.proxy,
                    )
                  : const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    await tester.pump();
    await tester
        .tap(find.byKey(const ValueKey<String>('card-style-entry-pool.p1')));
    await tester.pumpAndSettle();
    expect(find.byType(CardStylePicker), findsOneWidget);
    setHarnessState(() => showEntry = false);
    await tester.pump(const Duration(milliseconds: 400));
    final Finder mint =
        find.byKey(const ValueKey<String>('card-appearance-mint'));
    await tester.ensureVisible(mint);
    await tester.tap(mint);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const ValueKey<String>('card-editor-save')));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(CardStylePicker), findsNothing);
    expect(persisted.slots['pool.p1']?.appearance, CardAppearance.mint);
    expect(tester.takeException(), isNull);
  });

  testWidgets('editor save bar is visible and hittable on a short screen',
      (WidgetTester tester) async {
    // Regression: on short screens the sticky preview + fixed
    // controls height pushed the save bar out of the sheet /
    // under the preview, so 保存 could not be tapped.
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        builder: (BuildContext context, Widget? child) =>
            CardStyleScopeProvider(
          config: CardStyleConfig.factory,
          library: const CardPresetLibrary(),
          onPersist: (CardStyleConfig c, CardPresetLibrary l) {},
          child: child ?? const SizedBox.shrink(),
        ),
        home: const Scaffold(
          body: CardStyleEntryButton(
            slotId: 'policy.policy-private',
            slotLabel: '局域网直连',
            scope: CardStyleScope.rules,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(
        const ValueKey<String>('card-style-entry-policy.policy-private')));
    await tester.pumpAndSettle();
    expect(find.byType(CardStylePicker), findsOneWidget);
    final Finder save = find.byKey(const ValueKey<String>('card-editor-save'));
    final Finder preview =
        find.byKey(const ValueKey<String>('card-preview-sticky'));
    expect(save, findsOneWidget);
    final Rect saveRect = tester.getRect(save);
    final Rect previewRect = tester.getRect(preview);
    expect(saveRect.bottom, lessThanOrEqualTo(640));
    expect(saveRect.top, greaterThanOrEqualTo(previewRect.bottom));
    expect(tester.takeException(), isNull);
    // 流式预览在吸顶区；保存键直接可点（不先
    // ensureVisible 保存键本身），点后 sheet 关闭。
    // NOTE 真 bug（已回报、未改 lib）：360x640 下流式
    // 预览条未计入 previewMax 扣减，吸顶区高约 278、
    // 控件滚动区只剩约 6px，主题格实际点不到；本例
    // 只守保存条可见可点，控件区高度待 lib 修复后
    // 再加断言（应显著大于 6px 且主题可点选保存）。
    expect(find.byKey(const ValueKey<String>('card-flow-preview')),
        findsOneWidget);
    await tester.tap(save);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(CardStylePicker), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('settings: 卡片样式 entry in 显示与省电 + recommended reset',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 12000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final AppController controller = AppController();
    controller.settings.cardStyleConfig = const CardStyleConfig(
      global: CardStylePatch(
        appearance: CardAppearance.starrySky,
        custom: CardCustomStyle(
          flowSort: FlowControlSort.byFrequency,
          flowTextLayout: FlowTextLayout.lines,
        ),
      ),
      flowUsageCounts: <String, int>{'pool.speed': 9},
    );
    controller.settings.cardPresetLibrary = const CardPresetLibrary().save(
      '保留我',
      const CardStylePatch(appearance: CardAppearance.mint),
      id: 'keep',
      nowMs: 1,
    );
    final EngineController engine = EngineController(app: controller);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SettingsPage(engine: engine, controller: controller),
        ),
      ),
    );
    await tester.pump();
    // Expand 显示与省电, then the 卡片样式 fold.
    await tester.ensureVisible(find.text('显示与省电').first);
    await tester.tap(find.text('显示与省电').first);
    await tester.pumpAndSettle();
    final Finder row = find.byKey(const ValueKey<String>('probe-row-卡片样式'));
    expect(row, findsOneWidget);
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.byType(CardStylePicker), findsOneWidget);
    expect(find.textContaining('星空'), findsWidgets);

    // 恢复推荐差异项改流式口径：卡片样式 + 开关排序 +
    // 说明排版，推荐值默认顺序/流式排满，不再有左右间距。
    final Finder recommended =
        find.byKey(const ValueKey<String>('recommended-显示与省电'));
    await tester.ensureVisible(recommended);
    await tester.tap(recommended);
    await tester.pumpAndSettle();
    expect(find.textContaining('流式卡开关排序'), findsWidgets);
    expect(find.textContaining('流式卡说明排版'), findsWidgets);
    expect(find.textContaining('奶油渐变 · 默认顺序 · 流式排满'), findsWidgets);
    expect(find.textContaining('卡片左右间距'), findsNothing);
    await tester.tap(find.byKey(const ValueKey<String>('recommended-confirm')));
    await tester.pump();
    // 回出厂外观与流式默认，但频率记录与我的样式不删。
    expect(controller.settings.cardStyleConfig.global,
        CardStyleConfig.factoryGlobal);
    expect(controller.settings.cardStyleConfig.resolve().flowSort,
        FlowControlSort.defaultOrder);
    expect(controller.settings.cardStyleConfig.resolve().flowTextLayout,
        FlowTextLayout.flow);
    expect(
        controller.settings.cardStyleConfig
            .flowUseCount(CardKind.pool, FlowControlRole.speed),
        9);
    expect(controller.settings.cardPresetLibrary.presets, hasLength(1));
    await tester.pump(const Duration(seconds: 7));
    await tester.pumpAndSettle();
  });

  testWidgets('流式排序/说明排版第一屏常显，退役滑杆不存在', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: CardStylePicker(
            config: CardStyleConfig.factory,
            initiallyExpanded: true,
            onConfigChanged: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();
    Finder key(String k) => find.byKey(ValueKey<String>(k));
    // 未点「以模板为起点」、未展开任何分组：开关排序
    // 四档、说明排版两档与流式预览已在，且在自定义
    // 编辑入口上方（第一屏）。
    for (final FlowControlSort v in FlowControlSort.values) {
      expect(key('card-flow-sort-${v.name}'), findsOneWidget, reason: v.name);
    }
    for (final FlowTextLayout v in FlowTextLayout.values) {
      expect(key('card-flow-text-${v.name}'), findsOneWidget, reason: v.name);
    }
    expect(key('card-flow-preview'), findsOneWidget);
    expect(
      tester.getTopLeft(key('card-flow-sort-defaultOrder')).dy,
      lessThan(tester.getTopLeft(key('card-start-custom')).dy),
    );
    // 退役控件不存在：左右间距滑杆/自适应高度/信息样式。
    expect(key('card-rail-gap'), findsNothing);
    expect(key('card-rail-gap-preview'), findsNothing);
    expect(key('card-adaptive-height'), findsNothing);
    expect(key('card-info-custom'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('退役高度/间距无入口；流式只全局/分类，单卡只说明', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Future<void> pumpPicker({
      CardStyleScope scope = CardStyleScope.global,
      String? slotId,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: CardStylePicker(
              // Fresh state per layer: initialScope only
              // applies on first build.
              key: ValueKey<String>('${scope.name}-$slotId'),
              config: CardStyleConfig.factory,
              initiallyExpanded: true,
              initialScope: scope,
              slotId: slotId,
              slotLabel: slotId,
              onConfigChanged: (_) {},
            ),
          ),
        ),
      );
      await tester.pump();
    }

    Finder key(String k) => find.byKey(ValueKey<String>(k));
    // 全局/分类层：排序与说明排版可调，退役项无入口。
    for (final CardStyleScope scope in <CardStyleScope>[
      CardStyleScope.global,
      CardStyleScope.rules,
      CardStyleScope.proxy,
      CardStyleScope.subscription,
    ]) {
      await pumpPicker(scope: scope);
      expect(key('card-flow-sort-bySize'), findsOneWidget, reason: scope.name);
      expect(key('card-flow-text-lines'), findsOneWidget, reason: scope.name);
      expect(key('card-adaptive-height'), findsNothing, reason: scope.name);
      expect(key('card-rail-gap'), findsNothing, reason: scope.name);
    }
    // 单卡槽位：不单独排，只有说明去向。
    for (final String slotId in <String>['proxy.pool.p1', 'node.n1']) {
      await pumpPicker(scope: CardStyleScope.proxy, slotId: slotId);
      expect(key('card-flow-sort-bySize'), findsNothing, reason: slotId);
      expect(find.textContaining('单卡不单独排'), findsOneWidget, reason: slotId);
      expect(key('card-adaptive-height'), findsNothing, reason: slotId);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('预览高度随内容：旧固定高不生效，流式预览在吸顶区', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: CardStylePicker(
            config: const CardStyleConfig(
              global: CardStylePatch(
                custom: CardCustomStyle(
                  adaptiveHeight: false,
                  fixedHeight: 140,
                ),
              ),
            ),
            initiallyExpanded: true,
            onConfigChanged: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();
    SkyCard preview() => tester.widget<SkyCard>(
        find.byKey(const ValueKey<String>('card-style-preview')));
    // 全局默认预览池卡：高度随内容（忽略旧固定高）。
    expect(preview().ignoreFixedHeight, isTrue);
    expect(find.byKey(const ValueKey<String>('card-flow-preview')),
        findsOneWidget);
    await tester
        .tap(find.byKey(const ValueKey<String>('card-preview-kind-rule')));
    await tester.pump();
    // 规则预览同样不被旧固定高定死：视觉规格恒自适应。
    expect(preview().style.visual(SkyPalette.light).adaptiveHeight, isTrue);
    expect(tester.takeException(), isNull);
  });
}
