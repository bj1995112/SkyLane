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
          'pool.p1': CardStylePatch(infoStyle: CardInfoStyle.compact),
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
    expect(
      cards.every(
          (SkyCard c) => c.style.appearance == CardAppearance.deepSeaNight),
      isTrue,
    );
    // Slot-compact row hides protocol; detailed row shows it.
    expect(find.text('VLESS'), findsOneWidget);
    expect(find.text('42 ms'), findsNWidgets(2));
    // Node rows collapse by default; chevron expands details
    // (region · city · source) without selecting.
    expect(find.textContaining('日本 · 东京'), findsNothing);
    await tester.tap(find.byKey(const ValueKey<String>('node-expand-n2')));
    await tester.pumpAndSettle();
    expect(find.textContaining('日本 · 东京'), findsOneWidget);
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
}
