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
    expect(find.textContaining('当前灵敏'), findsOneWidget);

    // 展开容差行，点均衡预设值 50ms：单项微调变自定义。
    await tester
        .tap(find.byKey(const ValueKey<String>('power-row-urltest 切换容差')));
    await tester.pump();
    await tester.tap(
        find.byKey(const ValueKey<String>('power-preset-urltest 切换容差-50')));
    await tester.pump();
    expect(controller.settings.urltestToleranceMs, 50);
    expect(controller.settings.probePreset, ProbePreset.custom);
    // 预设行值 + 自定义输入标题都叫「自定义」。
    expect(find.text('自定义'), findsWidgets);

    // 再套省电覆盖微调。
    await tester
        .tap(find.byKey(const ValueKey<String>('probe-preset-powerSaver')));
    await tester.pump();
    expect(controller.settings.probePreset, ProbePreset.powerSaver);
    expect(controller.settings.urltestIntervalMinutes, 30);
    expect(
        find.byKey(const ValueKey<String>('probe-preset-custom')),
        findsNothing);
  });

  testWidgets('测速与省电组：自定义输入、单位展开、关闭开关', (tester) async {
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

    // 同行自定义 90 秒（单位列表同款展开选秒）。
    final Finder exitCustom =
        find.byKey(const ValueKey<String>('power-custom-当前出口定时测速'));
    await tester.enterText(
        find.descendant(of: exitCustom, matching: find.byType(TextField)),
        '90');
    await tester
        .tap(find.descendant(of: exitCustom, matching: find.text('单位')));
    await tester.pump();
    await tester.tap(find.descendant(
        of: exitCustom,
        matching: find.byKey(const ValueKey<String>('power-unit-秒'))));
    await tester.pump();
    await tester
        .tap(find.descendant(of: exitCustom, matching: find.text('保存')));
    await tester.pump();
    expect(controller.settings.exitProbeTiming, '90');

    // urltest 间隔自定义 20 分钟；越界输入不保存并提示。
    await tester
        .tap(find.byKey(const ValueKey<String>('power-row-urltest 测试间隔')));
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
