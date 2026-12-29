/// 测速与省电预设 tests: three one-tap presets cover the ten
/// merged items （省电 7 + urltest 3), any single-item tweak reads
/// back as 自定义， persistence stays compatible (no new JSON key,
/// defaults = 均衡）, and 智能 urltest genuinely differs from 自动
/// (half interval floored at 1m, tolerance at least 100ms) in both
/// pool outbounds and per-policy selector clones.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/probe_preset.dart';
import 'package:skylane/ui/pages/settings_page.dart';

ProxyNode _node(String id) => ProxyNode(
      id: id,
      name: id,
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
      options: const <String, dynamic>{'tls': true},
    );

List<Map<String, dynamic>> _urltests(Map<String, dynamic> config) =>
    (config['outbounds'] as List)
        .cast<Map<String, dynamic>>()
        .where((o) => o['type'] == 'urltest')
        .toList();

RoutingProfile _profile(
  SelectorType poolSelector, {
  SelectorType? policySelector,
}) =>
    RoutingProfile(
      id: 'p',
      name: 'probe',
      pools: <ExitPool>[
        ExitPool(
          id: 'pool-proxy',
          name: 'Proxy',
          includeAll: true,
          selectorType: poolSelector,
        ),
      ],
      policies: <FlowPolicy>[
        if (policySelector != null)
          FlowPolicy(
            id: 'pol',
            name: 'all',
            flowClass: FlowClass(id: 'c', name: 'all'),
            poolId: 'pool-proxy',
            selectorType: policySelector,
          ),
      ],
      finalPoolId: 'pool-proxy',
    );

void main() {
  group('ProbePreset 派生与套用', () {
    test('defaults are the balanced preset', () {
      expect(AppSettings().probePreset, ProbePreset.balanced);
    });

    test('applying each preset reads back as that preset', () {
      for (final ProbePreset preset in <ProbePreset>[
        ProbePreset.powerSaver,
        ProbePreset.balanced,
        ProbePreset.sensitive,
      ]) {
        final AppSettings s = AppSettings()..applyProbePreset(preset);
        expect(s.probePreset, preset, reason: '$preset');
      }
    });

    test('power saver values', () {
      final AppSettings s = AppSettings()
        ..applyProbePreset(ProbePreset.powerSaver);
      expect(s.exitProbeTiming, 'onOpen');
      expect(s.allNodesProbeIntervalMinutes, 0);
      expect(s.failoverCheckIntervalSeconds, 300);
      expect(s.trafficRefreshSeconds, 10);
      expect(s.backgroundTrafficStatsSeconds, 0);
      expect(s.homeAnimation, 'stopAfter');
      expect(s.verboseCoreLogs, isFalse);
      expect(s.unifiedDelayEnabled, isFalse);
      expect(s.urltestIntervalMinutes, 30);
      expect(s.urltestToleranceMs, 100);
    });

    test('sensitive values', () {
      final AppSettings s = AppSettings()
        ..applyProbePreset(ProbePreset.sensitive);
      expect(s.exitProbeTiming, '30');
      expect(s.allNodesProbeIntervalMinutes, 15);
      expect(s.failoverCheckIntervalSeconds, 30);
      expect(s.trafficRefreshSeconds, 1);
      expect(s.backgroundTrafficStatsSeconds, 60);
      expect(s.homeAnimation, 'always');
      expect(s.verboseCoreLogs, isFalse);
      expect(s.unifiedDelayEnabled, isTrue);
      expect(s.urltestIntervalMinutes, 5);
      expect(s.urltestToleranceMs, 0);
    });

    test('balanced restores defaults over a tweaked state', () {
      final AppSettings s = AppSettings(
        exitProbeTiming: '30',
        urltestIntervalMinutes: 5,
        unifiedDelayEnabled: true,
        verboseCoreLogs: true,
      )..applyProbePreset(ProbePreset.balanced);
      expect(s.probePreset, ProbePreset.balanced);
      expect(s.exitProbeTiming, 'onOpen');
      expect(s.urltestIntervalMinutes, 15);
      expect(s.unifiedDelayEnabled, isFalse);
      expect(s.verboseCoreLogs, isFalse);
    });

    test('tweaking any single item becomes custom', () {
      final List<void Function(AppSettings)> tweaks =
          <void Function(AppSettings)>[
        (AppSettings s) => s.exitProbeTiming = '60',
        (AppSettings s) => s.allNodesProbeIntervalMinutes = 30,
        (AppSettings s) => s.failoverCheckIntervalSeconds = 60,
        (AppSettings s) => s.trafficRefreshSeconds = 5,
        (AppSettings s) => s.backgroundTrafficStatsSeconds = 300,
        (AppSettings s) => s.homeAnimation = 'stopAfter',
        (AppSettings s) => s.verboseCoreLogs = true,
        (AppSettings s) => s.unifiedDelayEnabled = true,
        (AppSettings s) => s.urltestIntervalMinutes = 16,
        (AppSettings s) => s.urltestToleranceMs = 100,
      ];
      for (final void Function(AppSettings) tweak in tweaks) {
        final AppSettings s = AppSettings();
        tweak(s);
        expect(s.probePreset, ProbePreset.custom);
      }
    });

    test('tweaking back to exact preset values restores the preset', () {
      final AppSettings s = AppSettings()
        ..applyProbePreset(ProbePreset.powerSaver)
        ..trafficRefreshSeconds = 5;
      expect(s.probePreset, ProbePreset.custom);
      s.trafficRefreshSeconds = 10;
      expect(s.probePreset, ProbePreset.powerSaver);
    });

    test('applying custom is a no-op', () {
      final AppSettings s = AppSettings(urltestIntervalMinutes: 7)
        ..applyProbePreset(ProbePreset.custom);
      expect(s.urltestIntervalMinutes, 7);
      expect(s.probePreset, ProbePreset.custom);
    });
  });

  group('ProbePreset 持久化兼容', () {
    test('presets round-trip through JSON with no new key', () {
      for (final ProbePreset preset in <ProbePreset>[
        ProbePreset.powerSaver,
        ProbePreset.balanced,
        ProbePreset.sensitive,
      ]) {
        final AppSettings s = AppSettings()..applyProbePreset(preset);
        final Map<String, dynamic> json = s.toJson();
        expect(json.containsKey('probePreset'), isFalse);
        expect(AppSettings.fromJson(json).probePreset, preset);
      }
    });

    test('old state files: empty JSON is balanced, tweaked is custom', () {
      expect(
        AppSettings.fromJson(<String, dynamic>{}).probePreset,
        ProbePreset.balanced,
      );
      // A pre-preset build where the user had only moved the
      // urltest interval: value preserved, reads as custom.
      final AppSettings old = AppSettings.fromJson(<String, dynamic>{
        'urltestIntervalMinutes': 5,
        'unifiedDelayEnabled': true,
      });
      expect(old.urltestIntervalMinutes, 5);
      expect(old.unifiedDelayEnabled, isTrue);
      expect(old.probePreset, ProbePreset.custom);
    });
  });

  group('智能 urltest 真差异化', () {
    test('smart pool: half interval, tolerance 100 (defaults)', () {
      final Map<String, dynamic> config = compileConfig(
        _profile(SelectorType.smart),
        <ProxyNode>[_node('hk1')],
      );
      final List<Map<String, dynamic>> tests = _urltests(config);
      expect(tests, hasLength(1));
      expect(tests.single['interval'], '7m30s');
      expect(tests.single['tolerance'], 100);
    });

    test('auto pool keeps the configured interval and tolerance', () {
      final Map<String, dynamic> config = compileConfig(
        _profile(SelectorType.auto),
        <ProxyNode>[_node('hk1')],
      );
      final List<Map<String, dynamic>> tests = _urltests(config);
      expect(tests, hasLength(1));
      expect(tests.single['interval'], '15m');
      expect(tests.single['tolerance'], 50);
    });

    test('smart interval floors at 1 minute', () {
      for (final int minutes in <int>[1, 2]) {
        final Map<String, dynamic> config = compileConfig(
          _profile(SelectorType.smart),
          <ProxyNode>[_node('hk1')],
          options: CompileOptions(urltestIntervalMinutes: minutes),
        );
        expect(_urltests(config).single['interval'], '1m',
            reason: 'auto ${minutes}m');
      }
      final Map<String, dynamic> config = compileConfig(
        _profile(SelectorType.smart),
        <ProxyNode>[_node('hk1')],
        options: const CompileOptions(urltestIntervalMinutes: 10),
      );
      expect(_urltests(config).single['interval'], '5m');
    });

    test('smart tolerance is at least 100, never lowers a higher one', () {
      final Map<String, dynamic> sensitive = compileConfig(
        _profile(SelectorType.smart),
        <ProxyNode>[_node('hk1')],
        options: const CompileOptions(urltestToleranceMs: 0),
      );
      expect(_urltests(sensitive).single['tolerance'], 100);

      final Map<String, dynamic> stable = compileConfig(
        _profile(SelectorType.smart),
        <ProxyNode>[_node('hk1')],
        options: const CompileOptions(urltestToleranceMs: 200),
      );
      expect(_urltests(stable).single['tolerance'], 200);
    });

    test('per-policy smart clone gets the same differentiation', () {
      final Map<String, dynamic> config = compileConfig(
        _profile(SelectorType.auto, policySelector: SelectorType.smart),
        <ProxyNode>[_node('hk1')],
      );
      final List<Map<String, dynamic>> tests = _urltests(config);
      // Shared pool stays auto; the policy clone is smart.
      expect(
        tests.any((t) => t['interval'] == '15m' && t['tolerance'] == 50),
        isTrue,
      );
      expect(
        tests.any((t) => t['interval'] == '7m30s' && t['tolerance'] == 100),
        isTrue,
      );
    });
  });

  testWidgets('测速与省电组：列表展开、预设套用、单项微调变自定义', (tester) async {
    tester.view.physicalSize = const Size(390, 8000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final AppController controller = AppController();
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
    // Groups start folded; expand 测速与省电 first.
    await tester.tap(find.text('测速与省电'));
    await tester.pump();

    // 预设 + 十项各一行折叠列表，当前值在行尾，不再平铺 chips。
    expect(find.text('测速预设'), findsOneWidget);
    expect(find.text('均衡 · 推荐'), findsWidgets);
    expect(find.text('高级（单项微调）'), findsNothing);
    expect(find.text('urltest 测试间隔'), findsOneWidget);
    expect(find.text('当前出口定时测速'), findsOneWidget);
    expect(find.text('15 分钟'), findsWidgets);
    expect(controller.settings.probePreset, ProbePreset.balanced);

    // 展开预设行，一键套用灵敏。
    await tester.tap(find.byKey(const ValueKey<String>('power-row-测速预设')));
    await tester.pump();
    await tester
        .tap(find.byKey(const ValueKey<String>('probe-preset-sensitive')));
    await tester.pump();
    expect(controller.settings.probePreset, ProbePreset.sensitive);
    expect(controller.settings.urltestIntervalMinutes, 5);
    expect(controller.settings.unifiedDelayEnabled, isTrue);
    // 折叠行值 + 展开选项标签都是「灵敏」，面板内恰一勾。
    expect(find.text('灵敏'), findsWidgets);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('power-panel-测速预设')),
        matching: find.byIcon(Icons.check),
      ),
      findsOneWidget,
    );

    // 展开容差行（手风琴收起预设行），点均衡预设值 50ms：
    // 单项微调变自定义。
    await tester
        .tap(find.byKey(const ValueKey<String>('power-row-urltest 切换容差')));
    await tester.pump();
    expect(
        find.byKey(const ValueKey<String>('power-panel-测速预设')), findsNothing);
    await tester.tap(
        find.byKey(const ValueKey<String>('power-preset-urltest 切换容差-50')));
    await tester.pump();
    expect(controller.settings.urltestToleranceMs, 50);
    expect(controller.settings.probePreset, ProbePreset.custom);
    // 折叠的预设行值显示「自定义」；50ms 是预设值，容差行
    // 自定义入口仍是次级的「自定义…」且编辑器未展开。
    expect(find.text('自定义'), findsOneWidget);
    expect(find.text('自定义…'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('power-custom-urltest 切换容差')),
        findsNothing);

    // 再套省电覆盖微调（先重新展开预设行）。
    await tester.tap(find.byKey(const ValueKey<String>('power-row-测速预设')));
    await tester.pump();
    await tester
        .tap(find.byKey(const ValueKey<String>('probe-preset-powerSaver')));
    await tester.pump();
    expect(controller.settings.probePreset, ProbePreset.powerSaver);
    expect(controller.settings.urltestIntervalMinutes, 30);
    expect(find.byKey(const ValueKey<String>('probe-preset-custom')),
        findsNothing);
  });

  testWidgets('测速与省电组：自定义次级入口、单位 chips、关闭开关', (tester) async {
    tester.view.physicalSize = const Size(390, 8000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final AppController controller = AppController();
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
    await tester.tap(find.text('测速与省电'));
    await tester.pump();

    // 当前出口：展开选「关闭」。
    await tester.tap(find.byKey(const ValueKey<String>('power-row-当前出口定时测速')));
    await tester.pump();
    await tester
        .tap(find.byKey(const ValueKey<String>('power-option-当前出口定时测速-off')));
    await tester.pump();
    expect(controller.settings.exitProbeTiming, 'off');
    expect(find.text('关闭'), findsWidgets);

    // 自定义是次级入口：点最后一行「自定义…」才出编辑器，
    // 单位用 chips 选秒，保存 90 秒后该行显示值并打勾。
    expect(find.byKey(const ValueKey<String>('power-custom-当前出口定时测速')),
        findsNothing);
    await tester
        .tap(find.byKey(const ValueKey<String>('power-custom-row-当前出口定时测速')));
    await tester.pump();
    final Finder exitCustom =
        find.byKey(const ValueKey<String>('power-custom-当前出口定时测速'));
    await tester.enterText(
        find.descendant(of: exitCustom, matching: find.byType(TextField)),
        '90');
    await tester.tap(find.descendant(
        of: exitCustom,
        matching: find.byKey(const ValueKey<String>('power-unit-秒'))));
    await tester.pump();
    await tester
        .tap(find.descendant(of: exitCustom, matching: find.text('保存')));
    await tester.pump();
    expect(controller.settings.exitProbeTiming, '90');
    expect(find.text('自定义·1 分 30 秒'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('power-panel-当前出口定时测速')),
        matching: find.byIcon(Icons.check),
      ),
      findsOneWidget,
    );

    // urltest 间隔自定义 20 分钟；越界输入不保存并提示。
    await tester
        .tap(find.byKey(const ValueKey<String>('power-row-urltest 测试间隔')));
    await tester.pump();
    await tester.tap(
        find.byKey(const ValueKey<String>('power-custom-row-urltest 测试间隔')));
    await tester.pump();
    final Finder intervalCustom =
        find.byKey(const ValueKey<String>('power-custom-urltest 测试间隔'));
    final Finder intervalField =
        find.descendant(of: intervalCustom, matching: find.byType(TextField));
    await tester.enterText(intervalField, '999');
    await tester
        .tap(find.descendant(of: intervalCustom, matching: find.text('保存')));
    await tester.pump();
    expect(controller.settings.urltestIntervalMinutes, 15);
    expect(find.textContaining('范围内'), findsOneWidget);
    await tester.enterText(intervalField, '20');
    await tester
        .tap(find.descendant(of: intervalCustom, matching: find.text('保存')));
    await tester.pump();
    expect(controller.settings.urltestIntervalMinutes, 20);
    expect(controller.settings.probePreset, ProbePreset.custom);
    expect(find.text('自定义·20 分钟'), findsOneWidget);
  });

  testWidgets('测速与省电展开层：逐项恰一勾、重复值只出一行、手风琴只开一行', (tester) async {
    tester.view.physicalSize = const Size(390, 8000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final AppController controller = AppController();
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
    await tester.tap(find.text('测速与省电'));
    await tester.pump();

    Finder panelOf(String title) =>
        find.byKey(ValueKey<String>('power-panel-$title'));
    Finder inPanel(String title, Finder matching) =>
        find.descendant(of: panelOf(title), matching: matching);
    int panelCount() => find
        .byWidgetPredicate((Widget w) =>
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith('power-panel-'))
        .evaluate()
        .length;

    // 预设行 + 十项逐个展开：任一时刻只有一个面板（手风琴），
    // 面板内恰一个勾（当前生效值）。
    const List<String> titles = <String>[
      '测速预设',
      '当前出口定时测速',
      '全部节点定时测速',
      '故障切换检查',
      'urltest 测试间隔',
      'urltest 切换容差',
      'Unified delay',
      '流量刷新',
      '后台流量统计',
      '首页动画',
      '内核日志',
    ];
    for (final String title in titles) {
      await tester.tap(find.byKey(ValueKey<String>('power-row-$title')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(panelOf(title), findsOneWidget, reason: title);
      expect(panelCount(), 1, reason: '手风琴同时只展开一行：$title');
      expect(inPanel(title, find.byIcon(Icons.check)), findsOneWidget,
          reason: '恰一勾：$title');
      expect(tester.takeException(), isNull, reason: title);

      // 曾经双勾/重复的三项 + 同形态项：重复文本在面板内只出现一次。
      switch (title) {
        case '当前出口定时测速':
          expect(inPanel(title, find.text('打开时')), findsOneWidget);
          expect(inPanel(title, find.text('关闭')), findsOneWidget);
          expect(inPanel(title, find.text('省电')), findsOneWidget);
          expect(inPanel(title, find.text('均衡')), findsOneWidget);
          expect(inPanel(title, find.text('推荐')), findsOneWidget);
          expect(inPanel(title, find.text('自定义…')), findsOneWidget);
        case '全部节点定时测速':
          expect(inPanel(title, find.text('手动（关闭定时）')), findsOneWidget);
          expect(inPanel(title, find.text('推荐')), findsOneWidget);
        case '后台流量统计':
          expect(inPanel(title, find.text('停止（关闭）')), findsOneWidget);
          expect(inPanel(title, find.text('1 分钟')), findsOneWidget);
          expect(inPanel(title, find.text('均衡')), findsOneWidget);
          expect(inPanel(title, find.text('灵敏')), findsOneWidget);
        case 'urltest 切换容差':
          expect(inPanel(title, find.text('0ms')), findsOneWidget);
          expect(inPanel(title, find.text('敏感')), findsNothing,
              reason: '0ms 不再叠「敏感」，档位徽标已说明');
          expect(inPanel(title, find.text('灵敏')), findsOneWidget);
        case '内核日志':
          expect(inPanel(title, find.text('仅警告')), findsOneWidget);
          expect(inPanel(title, find.text('三档')), findsOneWidget);
          expect(inPanel(title, find.text('推荐')), findsOneWidget);
          expect(inPanel(title, find.text('详细')), findsOneWidget);
          expect(inPanel(title, find.text('排查')), findsOneWidget);
          expect(inPanel(title, find.text('省电')), findsNothing);
          expect(
            tester
                .getSize(find
                    .byKey(const ValueKey<String>('power-option-内核日志-verbose')))
                .height,
            greaterThanOrEqualTo(44),
          );
      }
    }
  });

  testWidgets('测速与省电展开层：自定义次级、容差 ms 后缀、搜索定位展开', (tester) async {
    tester.view.physicalSize = const Size(390, 8000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final AppController controller = AppController();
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
    await tester.tap(find.text('测速与省电'));
    await tester.pump();

    // 流量刷新默认 2 秒（均衡）：自定义只是末行入口，编辑器未展开。
    await tester.tap(find.byKey(const ValueKey<String>('power-row-流量刷新')));
    await tester.pump();
    expect(find.text('自定义…'), findsOneWidget);
    expect(
        find.byKey(const ValueKey<String>('power-custom-流量刷新')), findsNothing);
    await tester
        .tap(find.byKey(const ValueKey<String>('power-custom-row-流量刷新')));
    await tester.pump();
    final Finder trafficCustom =
        find.byKey(const ValueKey<String>('power-custom-流量刷新'));
    expect(
      tester
          .getSize(find.descendant(
              of: trafficCustom,
              matching: find.byKey(const ValueKey<String>('power-unit-秒'))))
          .height,
      greaterThanOrEqualTo(44),
    );
    await tester.enterText(
        find.descendant(of: trafficCustom, matching: find.byType(TextField)),
        '7');
    await tester.tap(find.descendant(
        of: trafficCustom,
        matching: find.byKey(const ValueKey<String>('power-unit-秒'))));
    await tester.pump();
    await tester
        .tap(find.descendant(of: trafficCustom, matching: find.text('保存')));
    await tester.pump();
    expect(controller.settings.trafficRefreshSeconds, 7);
    expect(find.text('自定义·7 秒'), findsOneWidget);
    // 当前自定义：编辑器保持展开，面板内仍恰一勾。
    expect(trafficCustom, findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('power-panel-流量刷新')),
        matching: find.byIcon(Icons.check),
      ),
      findsOneWidget,
    );

    // 点回预设值 2 秒：勾回到选项行，编辑器收起，入口恢复「自定义…」。
    await tester.tap(find.byKey(const ValueKey<String>('power-preset-流量刷新-2')));
    await tester.pump();
    expect(controller.settings.trafficRefreshSeconds, 2);
    expect(find.text('自定义…'), findsOneWidget);
    expect(trafficCustom, findsNothing);

    // 容差编辑器：只有 ms 后缀，没有单位行 / 单位 chip。
    await tester
        .tap(find.byKey(const ValueKey<String>('power-row-urltest 切换容差')));
    await tester.pump();
    await tester.tap(
        find.byKey(const ValueKey<String>('power-custom-row-urltest 切换容差')));
    await tester.pump();
    final Finder toleranceCustom =
        find.byKey(const ValueKey<String>('power-custom-urltest 切换容差'));
    expect(find.descendant(of: toleranceCustom, matching: find.text('ms')),
        findsOneWidget);
    expect(
        find.descendant(
            of: toleranceCustom,
            matching: find.byKey(const ValueKey<String>('power-unit-ms'))),
        findsNothing);
    expect(find.descendant(of: toleranceCustom, matching: find.text('单位')),
        findsNothing);
    await tester.enterText(
        find.descendant(of: toleranceCustom, matching: find.byType(TextField)),
        '90');
    await tester
        .tap(find.descendant(of: toleranceCustom, matching: find.text('保存')));
    await tester.pump();
    expect(controller.settings.urltestToleranceMs, 90);
    expect(find.text('自定义·90ms'), findsOneWidget);

    // 搜索定位：先展开别的行，再搜容差定位，手风琴切到容差行。
    await tester.tap(find.byKey(const ValueKey<String>('power-row-流量刷新')));
    await tester.pump();
    expect(find.byKey(const ValueKey<String>('power-panel-urltest 切换容差')),
        findsNothing);
    await tester.enterText(find.byType(TextField).first, '容差');
    await tester.pump();
    await tester.tap(
        find.byKey(const ValueKey<String>('settings-locate-urltest 切换容差')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey<String>('power-panel-urltest 切换容差')),
        findsOneWidget);
    expect(
        find.byKey(const ValueKey<String>('power-panel-流量刷新')), findsNothing);
    expect(find.text('自定义·90ms'), findsOneWidget);
    // 定位高亮计时器走完，避免 pending timer。
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('测速与省电展开层：320px 大字号不溢出、触控 ≥44', (tester) async {
    tester.view.physicalSize = const Size(320, 8000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final AppController controller = AppController();
    final EngineController engine =
        EngineController(app: controller, store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    await tester.pumpWidget(
      MaterialApp(
        builder: (BuildContext context, Widget? child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.5)),
          child: child!,
        ),
        home: Scaffold(
          body: SettingsPage(engine: engine, controller: controller),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('测速与省电'));
    await tester.pump();
    // 徽标最多的一行（打开时 + 省电/均衡/推荐）+ 自定义编辑器。
    await tester.tap(find.byKey(const ValueKey<String>('power-row-当前出口定时测速')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    expect(
      tester
          .getSize(find
              .byKey(const ValueKey<String>('power-option-当前出口定时测速-onOpen')))
          .height,
      greaterThanOrEqualTo(44),
    );
    await tester
        .tap(find.byKey(const ValueKey<String>('power-custom-row-当前出口定时测速')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey<String>('power-custom-当前出口定时测速')),
        findsOneWidget);
  });

  group('urltest idle_timeout 跟随间隔', () {
    test('60m interval compiles idle_timeout >= interval', () {
      final Map<String, dynamic> config = compileConfig(
        _profile(SelectorType.auto),
        <ProxyNode>[_node('a'), _node('b')],
        options: const CompileOptions(urltestIntervalMinutes: 60),
      );
      final Map<String, dynamic> u = _urltests(config).first;
      expect(u['interval'], '60m');
      expect(u['idle_timeout'], '1h');
    });

    test('short interval keeps 30m idle floor', () {
      final Map<String, dynamic> config = compileConfig(
        _profile(SelectorType.auto),
        <ProxyNode>[_node('a'), _node('b')],
        options: const CompileOptions(urltestIntervalMinutes: 15),
      );
      expect(_urltests(config).first['idle_timeout'], '30m');
    });
  });
}
