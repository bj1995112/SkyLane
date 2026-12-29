/// 参数设置 tests: power/kernel tuning settings persist with
/// recommended defaults, old state files load, and the compiler
/// actually consumes urltest interval/tolerance + failover check
/// interval.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/presets.dart';
import 'package:skylane/data/app_store.dart';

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

void main() {
  group('AppSettings 参数设置', () {
    test('recommended defaults', () {
      final s = AppSettings();
      expect(s.exitProbeTiming, 'onOpen');
      expect(s.allNodesProbeIntervalMinutes, 0);
      expect(s.failoverCheckIntervalSeconds, 120);
      expect(s.trafficRefreshSeconds, 2);
      expect(s.backgroundTrafficStatsSeconds, 60);
      expect(s.homeAnimation, 'always');
      expect(s.urltestIntervalMinutes, 15);
      expect(s.urltestToleranceMs, 50);
      expect(s.rulesetAutoUpdateIntervalHours, 168);
    });

    test('round-trips and old JSON falls back to defaults', () {
      final s = AppSettings(
        exitProbeTiming: '60',
        allNodesProbeIntervalMinutes: 30,
        failoverCheckIntervalSeconds: 30,
        trafficRefreshSeconds: 5,
        backgroundTrafficStatsSeconds: 0,
        homeAnimation: 'always',
        urltestIntervalMinutes: 5,
        urltestToleranceMs: 0,
      );
      final back = AppSettings.fromJson(s.toJson());
      expect(back.exitProbeTiming, '60');
      expect(back.allNodesProbeIntervalMinutes, 30);
      expect(back.failoverCheckIntervalSeconds, 30);
      expect(back.trafficRefreshSeconds, 5);
      expect(back.backgroundTrafficStatsSeconds, 0);
      expect(back.homeAnimation, 'always');
      expect(back.urltestIntervalMinutes, 5);
      expect(back.urltestToleranceMs, 0);

      // Stored old default migrates to always once; an explicit
      // stopAfter after migration is respected.
      final migrated =
          AppSettings.fromJson(<String, dynamic>{'homeAnimation': 'stopAfter'});
      expect(migrated.homeAnimation, 'always');
      final kept = AppSettings.fromJson(<String, dynamic>{
        'homeAnimation': 'stopAfter',
        'homeAnimationDefaultMigrated': true,
      });
      expect(kept.homeAnimation, 'stopAfter');

      final old = AppSettings.fromJson(<String, dynamic>{});
      expect(old.exitProbeTiming, 'onOpen');
      expect(old.urltestIntervalMinutes, 15);
      // Garbage values sanitize instead of crashing the UI chips.
      final bad = AppSettings.fromJson(<String, dynamic>{
        'exitProbeTiming': 'whenever',
        'homeAnimation': 'spin',
      });
      expect(bad.exitProbeTiming, 'onOpen');
      expect(bad.homeAnimation, 'always');
    });

    test('custom probe times and off round-trip, out-of-range clamps', () {
      final s = AppSettings(
        exitProbeTiming: 'off',
        allNodesProbeIntervalMinutes: 1440,
        failoverCheckIntervalSeconds: 45,
        trafficRefreshSeconds: 7,
        backgroundTrafficStatsSeconds: 90,
        urltestIntervalMinutes: 20,
        urltestToleranceMs: 80,
      );
      final back = AppSettings.fromJson(s.toJson());
      expect(back.exitProbeTiming, 'off');
      expect(back.allNodesProbeIntervalMinutes, 1440);
      expect(back.failoverCheckIntervalSeconds, 45);
      expect(back.trafficRefreshSeconds, 7);
      expect(back.backgroundTrafficStatsSeconds, 90);
      expect(back.urltestIntervalMinutes, 20);
      expect(back.urltestToleranceMs, 80);

      final custom =
          AppSettings.fromJson(<String, dynamic>{'exitProbeTiming': '90'});
      expect(custom.exitProbeTiming, '90');
      final clamped = AppSettings.fromJson(<String, dynamic>{
        'exitProbeTiming': '999999',
        'allNodesProbeIntervalMinutes': 99999,
        'failoverCheckIntervalSeconds': 1,
        'trafficRefreshSeconds': 999,
        'urltestIntervalMinutes': 999,
        'urltestToleranceMs': 99999,
      });
      expect(clamped.exitProbeTiming, '86400');
      expect(clamped.allNodesProbeIntervalMinutes, 1440);
      expect(clamped.failoverCheckIntervalSeconds, 10);
      expect(clamped.trafficRefreshSeconds, 60);
      expect(clamped.urltestIntervalMinutes, 60);
      expect(clamped.urltestToleranceMs, 1000);
    });
  });

  group('CompileOptions urltest tuning', () {
    test('auto pools use urltest interval + tolerance', () {
      final config = compileConfig(
        recommendedProfile(),
        <ProxyNode>[_node('hk1')],
        options: const CompileOptions(
          urltestIntervalMinutes: 5,
          urltestToleranceMs: 200,
        ),
      );
      final tests = _urltests(config);
      expect(tests, isNotEmpty);
      for (final t in tests) {
        expect(t['interval'], '5m');
        expect(t['tolerance'], 200);
      }
    });

    test('failover pools use failover check interval, tolerance 0', () {
      final profile = recommendedProfile();
      final failover = profile.copyWith(
        pools: profile.pools
            .map((p) => p.copyWith(selectorType: SelectorType.failover))
            .toList(),
      );
      final config = compileConfig(
        failover,
        <ProxyNode>[_node('hk1')],
        options: const CompileOptions(failoverCheckIntervalSeconds: 30),
      );
      final tests = _urltests(config);
      // Pool groups are failover (30s/0); per-policy selector clones
      // keep their own auto tuning, so assert the pool form exists.
      expect(
        tests.any((t) => t['interval'] == '30s' && t['tolerance'] == 0),
        isTrue,
      );
    });

    test('defaults are the recommended 15m / 50ms', () {
      final config =
          compileConfig(recommendedProfile(), <ProxyNode>[_node('hk1')]);
      for (final t in _urltests(config)) {
        expect(t['interval'], '15m');
        expect(t['tolerance'], 50);
      }
    });
  });
}
