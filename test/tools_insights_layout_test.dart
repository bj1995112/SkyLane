/// 工具页三布局（A 分组列表默认 / B 等宽三页签 / C 入口
/// 宫格）+ 洞察页卡（标准模板 F 版标题行调色板+展开
/// 一钮不重复，默认折叠真实摘要，折叠持久化，外观跟随
/// 全局可单卡覆盖）+ 工具卡片样式分类（工具范围 + 每组
/// 单卡槽，注册表驱动、后续新分组自动加入）+
/// toolsLayout / 洞察 / 工具主题一键推荐登记。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/tools_layout.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'package:skylane/ui/pages/insights_page.dart';
import 'package:skylane/ui/pages/settings_page.dart';
import 'package:skylane/ui/pages/tools_page.dart';
import 'package:skylane/ui/widgets/card_style_picker.dart';
import 'package:skylane/ui/widgets/card_system.dart';

KernelConnectionEvent _ev(String id, String domain, String outbound) =>
    KernelConnectionEvent(
      type: 0,
      id: id,
      uplinkDelta: 0,
      downlinkDelta: 2048,
      outbound: outbound,
      outboundType: outbound == 'direct' ? 'direct' : 'selector',
      rule: '',
      domain: domain,
      destination: '$domain:443',
      network: 'tcp',
    );

void main() {
  test('toolsLayout 与洞察折叠默认、往返、未知回落', () {
    final StoredState fresh = StoredState();
    expect(fresh.toolsLayout, ToolsLayout.grouped);
    expect(fresh.insightsNowCollapsed, isTrue);
    expect(fresh.toJson().containsKey('toolsLayout'), isFalse);
    expect(fresh.toJson()['insightsNowCollapsed'], isTrue);

    final StoredState changed = StoredState(
      toolsLayout: ToolsLayout.grid,
      insightsNowCollapsed: false,
    );
    final StoredState restored = StoredState.fromJson(changed.toJson());
    expect(restored.toolsLayout, ToolsLayout.grid);
    expect(restored.insightsNowCollapsed, isFalse);

    expect(ToolsLayout.fromName('tabs'), ToolsLayout.tabs);
    expect(ToolsLayout.fromName('bogus'), ToolsLayout.grouped);
    expect(ToolsLayout.fromName(null), ToolsLayout.grouped);
    // Damaged-shape validation knows both new sections.
    expect(
      damagedStoredStateSections(<String, dynamic>{
        'toolsLayout': 42,
        'insightsNowCollapsed': 'yes',
      }),
      containsAll(<String>['toolsLayout', 'insightsNowCollapsed']),
    );
  });

  test('洞察外观范围：跟随全局、范围覆盖、单卡覆盖、重置', () {
    expect(CardKind.of(scope: CardStyleScope.insights), CardKind.insights);
    expect(
      CardKind.of(scope: CardStyleScope.insights, slotId: 'insights.now'),
      CardKind.insightsNow,
    );
    expect(CardKind.insights.previewKinds, <CardKind>[CardKind.insightsNow]);
    expect(CardKind.insightsNow.fields, isEmpty);

    CardStyleConfig config = CardStyleConfig.factory.withPatch(
      const CardStylePatch(appearance: CardAppearance.deepSeaNight),
      scope: CardStyleScope.insights,
    );
    config = config.withPatch(
      const CardStylePatch(appearance: CardAppearance.sakura),
      slotId: 'insights.now',
    );
    expect(
        config
            .resolve(scope: CardStyleScope.insights, slotId: 'insights.now')
            .appearance,
        CardAppearance.sakura);
    expect(config.resolve(scope: CardStyleScope.insights).appearance,
        CardAppearance.deepSeaNight);
    // Other scopes untouched.
    expect(config.resolve(scope: CardStyleScope.strategy).appearance,
        CardAppearance.creamGradient);

    final CardStyleConfig roundTrip = CardStyleConfig.fromJson(config.toJson());
    expect(roundTrip.scopes.keys, contains(CardStyleScope.insights));
    expect(
        roundTrip
            .resetLayer(scope: CardStyleScope.insights)
            .resetLayer(slotId: 'insights.now')
            .resolve(scope: CardStyleScope.insights, slotId: 'insights.now')
            .appearance,
        CardAppearance.creamGradient);
  });

  testWidgets('工具三布局切换持久化、入口可达不重复、滚动不丢', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    addTearDown(() {
      engine.dispose();
      controller.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(body: ToolsPage(engine: engine, controller: controller)),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    // A 分组列表 default: three group cards, palette in header.
    expect(controller.toolsLayout, ToolsLayout.grouped);
    expect(find.byKey(const ValueKey<String>('tools-palette-menu')),
        findsOneWidget);
    for (final String title in <String>['诊断与测速', '连接与系统', '应用与数据']) {
      expect(find.text(title), findsOneWidget, reason: title);
    }
    expect(find.text('链路追踪'), findsNothing);

    // Expand diag, scroll a little, switch to B via palette:
    // the scroll offset survives the layout switch.
    await tester.tap(find.byKey(const ValueKey<String>('tools-group-diag')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('链路追踪'), findsOneWidget);
    await tester.drag(find.byType(ListView).first, const Offset(0, -120));
    await tester.pump(const Duration(milliseconds: 300));
    final double offsetBefore = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position
        .pixels;
    expect(offsetBefore, greaterThan(0));
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey<String>('tools-palette-menu')),
      -200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump(const Duration(milliseconds: 300));
    final double offsetAtSwitch = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position
        .pixels;
    await tester.tap(find.byKey(const ValueKey<String>('tools-palette-menu')));
    await tester.pumpAndSettle();
    expect(find.text('布局'), findsOneWidget);
    expect(find.text('折叠'), findsOneWidget);
    expect(
        find.byKey(const ValueKey<String>('tools-fold-diag')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('tools-layout-tabs')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(controller.toolsLayout, ToolsLayout.tabs);
    expect(
      tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position
          .pixels,
      closeTo(offsetAtSwitch, 1),
      reason: 'layout switch keeps scroll offset',
    );

    // B 页签： equal-width tabs, only the selected group shows.
    final List<double> tabWidths = <double>[
      for (final String key in <String>['diag', 'system', 'prefs'])
        tester.getSize(find.byKey(ValueKey<String>('tools-tab-$key'))).width,
    ];
    for (final double w in tabWidths) {
      expect(w, closeTo(tabWidths.first, 0.5));
    }
    final List<double> tabHeights = <double>[
      for (final String key in <String>['diag', 'system', 'prefs'])
        tester.getSize(find.byKey(ValueKey<String>('tools-tab-$key'))).height,
    ];
    for (final double h in tabHeights) {
      expect(h, closeTo(tabHeights.first, 0.5));
    }
    expect(find.byKey(const ValueKey<String>('tools-group-shell-diag')),
        findsOneWidget);
    expect(find.text('链路追踪'), findsOneWidget);
    expect(find.text('自动化'), findsNothing);
    expect(find.text('语言'), findsNothing);

    await tester.tap(find.byKey(const ValueKey<String>('tools-tab-system')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('自动化'), findsOneWidget);
    expect(find.text('系统状态'), findsOneWidget);
    expect(find.text('链路追踪'), findsNothing);

    await tester.tap(find.byKey(const ValueKey<String>('tools-tab-prefs')));
    await tester.pump(const Duration(milliseconds: 300));
    // 检查更新置顶应用与数据，当前版本常显。
    expect(find.byKey(const ValueKey<String>('tools-check-update')),
        findsOneWidget);
    expect(find.text('检查更新'), findsOneWidget);
    expect(find.textContaining('当前'), findsWidgets);
    expect(
        tester
            .getCenter(find.byKey(const ValueKey<String>('tools-check-update')))
            .dy,
        lessThan(tester.getCenter(find.text('设置')).dy));
    expect(find.text('设置'), findsOneWidget);
    expect(find.text('语言'), findsOneWidget);
    expect(find.text('外观'), findsOneWidget);
    expect(find.text('账号与云备份'), findsOneWidget);
    expect(find.text('自动化'), findsNothing);

    // C 宫格： three entry tiles on top, current group below.
    await tester.tap(find.byKey(const ValueKey<String>('tools-palette-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('tools-layout-grid')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(controller.toolsLayout, ToolsLayout.grid);
    for (final String key in <String>['diag', 'system', 'prefs']) {
      expect(find.byKey(ValueKey<String>('tools-grid-$key')), findsOneWidget,
          reason: key);
    }
    // Prefs was selected in B and stays current in C.
    expect(find.text('语言'), findsOneWidget);
    expect(find.text('链路追踪'), findsNothing);

    // Every tile is tappable and swaps the list below.
    await tester.tap(find.byKey(const ValueKey<String>('tools-grid-diag')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('链路追踪'), findsOneWidget);
    expect(find.text('测速'), findsOneWidget);
    expect(find.text('语言'), findsNothing);
    await tester.tap(find.byKey(const ValueKey<String>('tools-grid-system')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('自动化'), findsOneWidget);
    expect(find.text('链路追踪'), findsNothing);

    // Back to A: group cards again, expanded state remembered.
    await tester.tap(find.byKey(const ValueKey<String>('tools-palette-menu')));
    await tester.pumpAndSettle();
    await tester
        .tap(find.byKey(const ValueKey<String>('tools-layout-grouped')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(controller.toolsLayout, ToolsLayout.grouped);
    expect(find.text('诊断与测速'), findsOneWidget);
    expect(find.text('链路追踪'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('洞察卡默认折叠真实摘要，展开原样，折叠持久化', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    addTearDown(() {
      engine.dispose();
      controller.dispose();
    });
    engine.debugIngestKernelEvent(KernelConnectionsEvent(
        <KernelConnectionEvent>[_ev('a', 'api.example.com', 'direct')]));
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: CardStyleScopeProvider(
          config: CardStyleConfig.factory,
          library: const CardPresetLibrary(),
          onPersist: (_, __) {},
          child: Scaffold(
            body: InsightsPage(engine: engine, controller: controller),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    // Default collapsed: title left, palette + fold capsule
    // right, scroll screen with four real fields (folded
    // shows the set 2 lines, rest rotate in), body hidden.
    expect(controller.insightsNowCollapsed, isTrue);
    expect(find.byKey(const ValueKey<String>('insights-now-card')),
        findsOneWidget);
    expect(find.text('现在'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('card-style-entry-insights.now')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('insights-now-fold')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('insights-now-summary')),
        findsWidgets);
    // 滚动屏行是「标签  值」富文本（双空格）：折叠先露
    // 状态/目的地两行，按应用/活跃连接轮换进来。
    expect(find.textContaining('目的地  1'), findsOneWidget);
    expect(find.textContaining('按应用  1'), findsNothing);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.textContaining('按应用  1'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.textContaining('活跃连接  1'), findsOneWidget);
    expect(find.text('api.example.com'), findsNothing);
    expect(find.textContaining('搜索域名'), findsNothing);

    // Expand: full original content below, summary stays in
    // the left info column (standard template), persisted.
    await tester.tap(find.byKey(const ValueKey<String>('insights-now-fold')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(controller.insightsNowCollapsed, isFalse);
    expect(find.byKey(const ValueKey<String>('insights-now-summary')),
        findsNothing);
    expect(find.text('api.example.com'), findsOneWidget);
    expect(find.textContaining('目的地 1'), findsWidgets);
    expect(find.byKey(const ValueKey<String>('insights-now-about')),
        findsOneWidget);

    // Collapse again persists.
    await tester.tap(find.byKey(const ValueKey<String>('insights-now-fold')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(controller.insightsNowCollapsed, isTrue);
    expect(find.text('api.example.com'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('洞察外观编辑器枚举洞察范围与现在卡单卡', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 3600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: CardStylePicker(
              config: CardStyleConfig.factory,
              initiallyExpanded: true,
              onConfigChanged: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    final Finder chip =
        find.byKey(const ValueKey<String>('card-scope-insights'));
    expect(chip, findsOneWidget);
    await tester.ensureVisible(chip);
    await tester.tap(chip);
    await tester.pump(const Duration(milliseconds: 300));
    expect(
        find.byKey(const ValueKey<String>('card-insights-slot-insights.now')),
        findsOneWidget);
    expect(find.textContaining('现在 · 示例'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  test('工具外观范围：注册表分组、范围覆盖、单组覆盖、未来分组自动加入', () {
    // Registry is the single source: unique keys/slots, and
    // every registered group resolves through its own slot.
    expect(ToolsCardGroups.keys.toSet().length, ToolsCardGroups.all.length);
    expect(
      ToolsCardGroups.all.map((ToolsCardGroup g) => g.slotId).toSet().length,
      ToolsCardGroups.all.length,
    );
    expect(CardKind.of(scope: CardStyleScope.tools), CardKind.tools);
    expect(CardKind.tools.previewKinds, <CardKind>[CardKind.toolsGroup]);
    expect(CardKind.toolsGroup.fields, isEmpty);
    for (final ToolsCardGroup group in ToolsCardGroups.all) {
      expect(CardKind.of(scope: CardStyleScope.tools, slotId: group.slotId),
          CardKind.toolsGroup,
          reason: group.key);
    }
    // A future group needs no new kind/scope wiring: any
    // tools.<key> slot already joins the 工具 category.
    expect(
        CardKind.of(scope: CardStyleScope.tools, slotId: 'tools.futureGroup'),
        CardKind.toolsGroup);

    CardStyleConfig config = CardStyleConfig.factory
        .withPatch(
          const CardStylePatch(appearance: CardAppearance.mint),
          scope: CardStyleScope.global,
        )
        .withPatch(
          const CardStylePatch(appearance: CardAppearance.sakura),
          scope: CardStyleScope.tools,
        )
        .withPatch(
          const CardStylePatch(appearance: CardAppearance.deepSeaNight),
          slotId: ToolsCardGroups.diag.slotId,
        );
    // Slot > 工具 scope > global; other scopes untouched.
    expect(
        config
            .resolve(
                scope: CardStyleScope.tools,
                slotId: ToolsCardGroups.diag.slotId)
            .appearance,
        CardAppearance.deepSeaNight);
    expect(
        config
            .resolve(
                scope: CardStyleScope.tools,
                slotId: ToolsCardGroups.system.slotId)
            .appearance,
        CardAppearance.sakura);
    expect(
        config
            .resolve(scope: CardStyleScope.tools, slotId: 'tools.futureGroup')
            .appearance,
        CardAppearance.sakura);
    expect(config.resolve().appearance, CardAppearance.mint);
    expect(config.resolve(scope: CardStyleScope.insights).appearance,
        CardAppearance.mint);

    final CardStyleConfig roundTrip = CardStyleConfig.fromJson(config.toJson());
    expect(roundTrip.scopes.keys, contains(CardStyleScope.tools));
    expect(roundTrip.slots.keys, contains(ToolsCardGroups.diag.slotId));
    // Resetting the scope keeps the single-group override;
    // resetting both falls back to global.
    expect(
        roundTrip
            .resetLayer(scope: CardStyleScope.tools)
            .resolve(
                scope: CardStyleScope.tools,
                slotId: ToolsCardGroups.system.slotId)
            .appearance,
        CardAppearance.mint);
    expect(
        roundTrip
            .resetLayer(scope: CardStyleScope.tools)
            .resetLayer(slotId: ToolsCardGroups.diag.slotId)
            .resolve(
                scope: CardStyleScope.tools,
                slotId: ToolsCardGroups.diag.slotId)
            .appearance,
        CardAppearance.mint);

    // Expanded-group persistence whitelist is registry-driven.
    final AppSettings restored = AppSettings.fromJson(<String, dynamic>{
      'toolsExpandedGroups': <String>[...ToolsCardGroups.keys, 'bogus'],
    });
    expect(restored.toolsExpandedGroups, ToolsCardGroups.keys);
  });

  testWidgets('工具分组卡跟随工具范围/单组槽，页眉调色板编辑工具范围', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    addTearDown(() {
      engine.dispose();
      controller.dispose();
    });
    final CardStyleConfig config = CardStyleConfig.factory
        .withPatch(
          const CardStylePatch(appearance: CardAppearance.mint),
          scope: CardStyleScope.global,
        )
        .withPatch(
          const CardStylePatch(appearance: CardAppearance.sakura),
          scope: CardStyleScope.tools,
        )
        .withPatch(
          const CardStylePatch(appearance: CardAppearance.deepSeaNight),
          slotId: ToolsCardGroups.diag.slotId,
        );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: CardStyleScopeProvider(
          config: config,
          library: const CardPresetLibrary(),
          onPersist: (_, __) {},
          child: Scaffold(
            body: ToolsPage(engine: engine, controller: controller),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    CardAppearance shellAppearance(String key) => tester
        .widget<SkyCard>(find.byKey(ValueKey<String>('tools-group-shell-$key')))
        .style
        .appearance;
    expect(shellAppearance('diag'), CardAppearance.deepSeaNight);
    expect(shellAppearance('system'), CardAppearance.sakura);
    expect(shellAppearance('prefs'), CardAppearance.sakura);

    // Header palette 外观 opens the shared editor on the
    // 工具 scope (not global), with one 单独设置 entry per
    // registered group.
    await tester.tap(find.byKey(const ValueKey<String>('tools-palette-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('tools-appearance')));
    await tester.pumpAndSettle();
    final Finder toolsChip =
        find.byKey(const ValueKey<String>('card-scope-tools'));
    expect(toolsChip, findsOneWidget);
    expect(tester.widget<ChoiceChip>(toolsChip).selected, isTrue);
    for (final ToolsCardGroup group in ToolsCardGroups.all) {
      expect(find.byKey(ValueKey<String>('card-tools-slot-${group.slotId}')),
          findsOneWidget,
          reason: group.key);
    }
    expect(find.textContaining('真实预览 · 工具分组卡'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('工具主题登记一键推荐：差异预览/应用/撤销', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 12000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final AppController controller = AppController();
    controller.settings.cardStyleConfig = CardStyleConfig.factory
        .withPatch(
          const CardStylePatch(appearance: CardAppearance.sakura),
          scope: CardStyleScope.tools,
        )
        .withPatch(
          const CardStylePatch(appearance: CardAppearance.deepSeaNight),
          slotId: ToolsCardGroups.diag.slotId,
        );
    final EngineController engine =
        EngineController(app: controller, store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsPage(engine: engine, controller: controller),
        ),
      ),
    );
    await tester.pump();

    final Finder button =
        find.byKey(const ValueKey<String>('recommended-显示与省电'));
    await tester.ensureVisible(button);
    await tester.pump();
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.textContaining('工具主题范围'), findsOneWidget);
    expect(
        controller.settings.cardStyleConfig
            .hasOverride(scope: CardStyleScope.tools),
        isTrue);

    await tester.tap(find.byKey(const ValueKey<String>('recommended-confirm')));
    await tester.pump();
    expect(
        controller.settings.cardStyleConfig
            .hasOverride(scope: CardStyleScope.tools),
        isFalse);
    expect(
        controller.settings.cardStyleConfig
            .hasOverride(slotId: ToolsCardGroups.diag.slotId),
        isFalse);

    await tester.pumpAndSettle();
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(
        controller.settings.cardStyleConfig
            .hasOverride(scope: CardStyleScope.tools),
        isTrue);
    expect(
        controller.settings.cardStyleConfig
            .hasOverride(slotId: ToolsCardGroups.diag.slotId),
        isTrue);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  });

  testWidgets('toolsLayout 与洞察主题登记一键推荐：差异预览/应用/撤销',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 12000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final AppController controller = AppController();
    controller.setToolsLayout(ToolsLayout.grid);
    controller.settings.cardStyleConfig = CardStyleConfig.factory.withPatch(
      const CardStylePatch(appearance: CardAppearance.sakura),
      slotId: 'insights.now',
    );
    final EngineController engine =
        EngineController(app: controller, store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsPage(engine: engine, controller: controller),
        ),
      ),
    );
    await tester.pump();

    final Finder button =
        find.byKey(const ValueKey<String>('recommended-显示与省电'));
    await tester.ensureVisible(button);
    await tester.pump();
    await tester.tap(button);
    await tester.pumpAndSettle();
    // Diff preview lists both new registrations.
    expect(find.textContaining('工具页布局'), findsOneWidget);
    expect(find.textContaining('洞察主题范围'), findsOneWidget);
    expect(controller.toolsLayout, ToolsLayout.grid);

    await tester.tap(find.byKey(const ValueKey<String>('recommended-confirm')));
    await tester.pump();
    expect(controller.toolsLayout, ToolsLayout.grouped);
    expect(
        controller.settings.cardStyleConfig.hasOverride(slotId: 'insights.now'),
        isFalse);

    await tester.pumpAndSettle();
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(controller.toolsLayout, ToolsLayout.grid);
    expect(
        controller.settings.cardStyleConfig.hasOverride(slotId: 'insights.now'),
        isTrue);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  });
}
