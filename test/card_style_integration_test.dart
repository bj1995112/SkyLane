/// Card-style integration: AppSettings persistence, provider
/// layering (global < scope < single-card slot) on real list
/// rows, the single-card entry opening the same editor
/// template, and the settings-page entry + recommended reset.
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
          infoStyle: CardInfoStyle.badge,
        ),
        scopes: <CardStyleScope, CardStylePatch>{
          CardStyleScope.rules:
              CardStylePatch(appearance: CardAppearance.sakura),
        },
        slots: <String, CardStylePatch>{
          'proxy.pool.p1': CardStylePatch(infoStyle: CardInfoStyle.compact),
        },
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
  });

  testWidgets('node row: scope appearance + slot info style apply',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const CardStyleConfig config = CardStyleConfig(
      global: CardStylePatch(
        appearance: CardAppearance.creamGradient,
        infoStyle: CardInfoStyle.detailed,
      ),
      scopes: <CardStyleScope, CardStylePatch>{
        CardStyleScope.proxy:
            CardStylePatch(appearance: CardAppearance.deepSeaNight),
      },
      slots: <String, CardStylePatch>{
        // Single-card override: compact hides protocol/region.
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
    // Slot-compact row hides protocol; detailed row shows it.
    expect(find.text('VLESS'), findsOneWidget);
    // Detailed row keeps the bare latency pill; compact row
    // renders label+value inline （延迟 42 ms).
    expect(find.text('42 ms'), findsOneWidget);
    expect(find.textContaining('延迟 42 ms'), findsOneWidget);
    // Node rows collapse by default; chevron expands details
    // (region · city · source) without selecting.
    expect(find.textContaining('日本 · 东京'), findsNothing);
    await tester.tap(find.text('展开').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('日本 · 东京'), findsOneWidget);
  });

  test('info-style field matrix per card kind (audit)', () {
    List<String> fields(CardInfoStyle style, CardKind kind) =>
        CardInfoField.defaultsFor(style, kind)
            .map((CardInfoField f) => f.name)
            .toList();
    // Node: badge and detailed share fields; the row layout
    // (chips vs protocol text + latency pill) is the difference,
    // covered by the widget test below.
    expect(fields(CardInfoStyle.badge, CardKind.node),
        fields(CardInfoStyle.detailed, CardKind.node));
    expect(fields(CardInfoStyle.compact, CardKind.node), <String>['latency']);
    // Subscription: compact and badge share the traffic field;
    // bar vs chip layout differs.
    expect(fields(CardInfoStyle.compact, CardKind.subscription),
        fields(CardInfoStyle.badge, CardKind.subscription));
    expect(fields(CardInfoStyle.detailed, CardKind.subscription),
        <String>['traffic', 'node', 'updatedAt']);
    // Pool/rule: badge drops the last detailed field and renders
    // chips instead of rows.
    expect(fields(CardInfoStyle.badge, CardKind.pool),
        <String>['status', 'route', 'latency']);
    expect(fields(CardInfoStyle.detailed, CardKind.pool),
        <String>['status', 'route', 'latency', 'updatedAt']);
    expect(fields(CardInfoStyle.badge, CardKind.rule),
        <String>['status', 'route']);
    // Appearance-only kinds expose no info fields at all, so the
    // picker hides the info-style row for them.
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

  testWidgets('node info layouts really differ per style (badge != detailed)',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Future<void> pumpStyle(CardInfoStyle infoStyle) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: CardStyleScopeProvider(
            config: CardStyleConfig(
              global: CardStylePatch(infoStyle: infoStyle),
            ),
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

    // 详细：标准版式，协议纯文字 + 延迟胶囊，无字段芯片。
    await pumpStyle(CardInfoStyle.detailed);
    expect(find.byType(CardInfoBadge), findsNothing);
    expect(find.text('VLESS'), findsOneWidget);
    expect(find.text('42 ms'), findsOneWidget);
    // 徽标：字段相同，但协议/延迟变成带标签的芯片。
    await pumpStyle(CardInfoStyle.badge);
    expect(find.byType(CardInfoBadge), findsNWidgets(2));
    expect(find.text('协议 VLESS'), findsOneWidget);
    expect(find.text('延迟 42 ms'), findsOneWidget);
    // 简洁：一行文字，只留延迟（协议字段被简洁隐藏）。
    await pumpStyle(CardInfoStyle.compact);
    expect(find.byType(CardInfoBadge), findsNothing);
    expect(find.text('VLESS'), findsNothing);
    expect(find.textContaining('延迟 42 ms'), findsOneWidget);
    // 自定义：两列小格，标签在值上方。
    await pumpStyle(CardInfoStyle.custom);
    expect(find.byType(CardInfoBadge), findsNothing);
    expect(find.text('延迟'), findsOneWidget);
    expect(find.text('42 ms'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('adaptive height: default on, off fixes SkyCard height',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // Unset = adaptive on (recommended default).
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
    final double adaptiveHeight = tester
        .getSize(find.byKey(const ValueKey<String>('adaptive-card')))
        .height;
    expect(adaptiveHeight, greaterThan(140));
    await tester.pumpWidget(card(false));
    await tester.pump();
    expect(
      tester
          .getSize(find.byKey(const ValueKey<String>('adaptive-card')))
          .height,
      140,
    );
    // Fixed-height content scrolls instead of being clipped.
    expect(find.byType(SingleChildScrollView), findsOneWidget);
  });

  testWidgets('pool header info style filters meta/timing fields',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Widget header(CardInfoStyle info) => PoolCardHeader(
          name: '香港池',
          modeLabel: '自动',
          modeColor: AppColors.accentBlue,
          currentLabel: '当前 节点A',
          latencyText: '42 ms',
          latencyColor: AppColors.accentBlue,
          metaLine: '3节点 · 健康 3',
          timingLine: '08:00 已测 · 下次 08:15',
          style: CardStyleConfig(
            global: CardStylePatch(infoStyle: info),
          ).resolve(scope: CardStyleScope.proxy),
        );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(body: header(CardInfoStyle.detailed)),
      ),
    );
    await tester.pump();
    expect(find.textContaining('3节点 · 健康 3'), findsOneWidget);
    expect(find.textContaining('08:00 已测'), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(body: header(CardInfoStyle.compact)),
      ),
    );
    await tester.pump();
    // Compact keeps 状态 (meta), drops 更新时间 (timing).
    expect(find.textContaining('3节点 · 健康 3'), findsOneWidget);
    expect(find.textContaining('08:00 已测'), findsNothing);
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
    // Pick a theme inside the scrolling controls, then tap
    // 保存 directly — no ensureVisible on the save bar itself.
    final Finder mint =
        find.byKey(const ValueKey<String>('card-appearance-mint'));
    await tester.ensureVisible(mint);
    await tester.pumpAndSettle();
    await tester.tap(mint);
    await tester.pump(const Duration(milliseconds: 400));
    final Rect saveRect2 = tester.getRect(save);
    expect(saveRect2.bottom, lessThanOrEqualTo(640));
    await tester.tap(save);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(CardStylePicker), findsNothing);
    expect(persisted.slots['policy.policy-private']?.appearance,
        CardAppearance.mint);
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
        infoStyle: CardInfoStyle.compact,
      ),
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

    // 恢复推荐 for the group lists 卡片样式 in the diff and
    // resets the config to factory without deleting presets.
    final Finder recommended =
        find.byKey(const ValueKey<String>('recommended-显示与省电'));
    await tester.ensureVisible(recommended);
    await tester.tap(recommended);
    await tester.pumpAndSettle();
    expect(find.textContaining('卡片样式'), findsWidgets);
    expect(find.textContaining('奶油渐变 · 详细'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey<String>('recommended-confirm')));
    await tester.pump();
    expect(controller.settings.cardStyleConfig, CardStyleConfig.factory);
    expect(controller.settings.cardPresetLibrary.presets, hasLength(1));
    await tester.pump(const Duration(seconds: 7));
    await tester.pumpAndSettle();
  });

  testWidgets('左右间距滑杆第一屏常显，不用先点以模板为起点', (WidgetTester tester) async {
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
    // 未点「以模板为起点」、未展开任何分组，滑杆与间距
    // 预览条已在，且滑杆在自定义编辑入口上方（第一屏）。
    final Finder slider = find.byKey(const ValueKey<String>('card-rail-gap'));
    expect(slider, findsOneWidget);
    expect(find.byKey(const ValueKey<String>('card-rail-gap-preview')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('card-rail-gap-reset')),
        findsOneWidget);
    expect(
      tester.getTopLeft(slider).dy,
      lessThan(tester
          .getTopLeft(find.byKey(const ValueKey<String>('card-start-custom')))
          .dy),
    );
    expect(tester.getRect(slider).bottom, lessThanOrEqualTo(1200));
    expect(tester.takeException(), isNull);
  });

  testWidgets('自适应高度只在全局/规则层显示，代理/订阅层不放死设置', (WidgetTester tester) async {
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

    final Finder adaptive =
        find.byKey(const ValueKey<String>('card-adaptive-height'));
    // 全局/规则能改到规则卡固定高度：显示。
    await pumpPicker();
    expect(adaptive, findsOneWidget);
    await pumpPicker(scope: CardStyleScope.rules);
    expect(adaptive, findsOneWidget);
    // 代理/订阅真卡忽略固定高度：不显示，给说明去向。
    await pumpPicker(scope: CardStyleScope.proxy);
    expect(adaptive, findsNothing);
    expect(find.textContaining('固定高度只对规则卡生效'), findsOneWidget);
    await pumpPicker(scope: CardStyleScope.subscription);
    expect(adaptive, findsNothing);
    // 单卡槽位（池/节点）同样不显示。
    await pumpPicker(scope: CardStyleScope.proxy, slotId: 'proxy.pool.p1');
    expect(adaptive, findsNothing);
    await pumpPicker(scope: CardStyleScope.proxy, slotId: 'node.n1');
    expect(adaptive, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('预览与真卡一致：池预览忽略固定高，规则预览定高', (WidgetTester tester) async {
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
    // 全局默认预览池卡：真池卡忽略固定高，预览也忽略。
    expect(preview().ignoreFixedHeight, isTrue);
    await tester
        .tap(find.byKey(const ValueKey<String>('card-preview-kind-rule')));
    await tester.pump();
    // 规则真卡定高，预览才定高。
    expect(preview().ignoreFixedHeight, isFalse);
    expect(tester.takeException(), isNull);
  });
}
