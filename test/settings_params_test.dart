/// 参数设置 tests: power/kernel tuning settings persist with
/// recommended defaults, old state files migrate (connect probe,
/// smart / load-balance tuning, probe URL), and the compiler
/// actually consumes the per-mode urltest tuning.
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
      expect(s.connectProbeEnabled, isTrue);
      expect(s.failoverCheckIntervalSeconds, 120);
      expect(s.smartUrltestIntervalSeconds, 450);
      expect(s.smartUrltestToleranceMs, 100);
      expect(s.loadBalanceCheckIntervalSeconds, 120);
      expect(s.loadBalanceToleranceMs, 50);
      expect(s.probeUrl, 'https://www.gstatic.com/generate_204');
      expect(s.trafficRefreshSeconds, 2);
      expect(s.backgroundTrafficStatsSeconds, 60);
      expect(s.homeAnimation, 'always');
      expect(s.urltestIntervalMinutes, 15);
      expect(s.urltestToleranceMs, 50);
      expect(s.rulesetAutoUpdateIntervalHours, 168);
    });

    test('round-trips and old JSON falls back to defaults', () {
      final s = AppSettings(
        connectProbeEnabled: false,
        failoverCheckIntervalSeconds: 30,
        smartUrltestIntervalSeconds: 300,
        smartUrltestToleranceMs: 80,
        loadBalanceCheckIntervalSeconds: 90,
        loadBalanceToleranceMs: 20,
        probeUrl: 'https://example.com/generate_204',
        trafficRefreshSeconds: 5,
        backgroundTrafficStatsSeconds: 0,
        homeAnimation: 'always',
        urltestIntervalMinutes: 5,
        urltestToleranceMs: 0,
      );
      // toJson writes the new bool plus the legacy mirror.
      expect(s.toJson()['connectProbeEnabled'], isFalse);
      expect(s.toJson()['exitProbeTiming'], 'off');
      expect(s.toJson().containsKey('unifiedDelayEnabled'), isFalse);
      expect(s.toJson().containsKey('allNodesProbeIntervalMinutes'), isFalse);
      final back = AppSettings.fromJson(s.toJson());
      expect(back.connectProbeEnabled, isFalse);
      expect(back.failoverCheckIntervalSeconds, 30);
      expect(back.smartUrltestIntervalSeconds, 300);
      expect(back.smartUrltestToleranceMs, 80);
      expect(back.loadBalanceCheckIntervalSeconds, 90);
      expect(back.loadBalanceToleranceMs, 20);
      expect(back.probeUrl, 'https://example.com/generate_204');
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
      expect(old.connectProbeEnabled, isTrue);
      expect(old.urltestIntervalMinutes, 15);
      expect(old.smartUrltestIntervalSeconds, 450);
      expect(old.smartUrltestToleranceMs, 100);
      expect(old.loadBalanceCheckIntervalSeconds, 120);
      expect(old.loadBalanceToleranceMs, 50);
      // Garbage values sanitize instead of crashing the UI chips.
      final bad = AppSettings.fromJson(<String, dynamic>{
        'exitProbeTiming': 'whenever',
        'homeAnimation': 'spin',
        'probeUrl': '  ',
      });
      expect(bad.connectProbeEnabled, isTrue);
      expect(bad.homeAnimation, 'always');
      expect(bad.probeUrl, 'https://www.gstatic.com/generate_204');
    });

    test('legacy JSON migrates, new values clamp', () {
      // exitProbeTiming: onOpen / numeric -> true, off -> false;
      // an explicit new bool wins over the legacy key.
      expect(
          AppSettings.fromJson(<String, dynamic>{'exitProbeTiming': 'onOpen'})
              .connectProbeEnabled,
          isTrue);
      expect(
          AppSettings.fromJson(<String, dynamic>{'exitProbeTiming': '90'})
              .connectProbeEnabled,
          isTrue);
      expect(
          AppSettings.fromJson(<String, dynamic>{'exitProbeTiming': 'off'})
              .connectProbeEnabled,
          isFalse);
      expect(
          AppSettings.fromJson(<String, dynamic>{
            'connectProbeEnabled': true,
            'exitProbeTiming': 'off',
          }).connectProbeEnabled,
          isTrue);
      // Deleted legacy keys are ignored, not errors.
      final ignored = AppSettings.fromJson(<String, dynamic>{
        'unifiedDelayEnabled': true,
        'allNodesProbeIntervalMinutes': 30,
      });
      expect(ignored.connectProbeEnabled, isTrue);

      // Smart/load-balance derive from legacy fields when absent:
      // smart interval = urltestIntervalMinutes * 30 (clamp
      // 60..3600), smart tolerance = max(100, urltestTolerance),
      // load-balance interval = failover, tolerance = urltest.
      final derived = AppSettings.fromJson(<String, dynamic>{
        'urltestIntervalMinutes': 20,
        'urltestToleranceMs': 80,
        'failoverCheckIntervalSeconds': 45,
      });
      expect(derived.smartUrltestIntervalSeconds, 600);
      expect(derived.smartUrltestToleranceMs, 100);
      expect(derived.loadBalanceCheckIntervalSeconds, 45);
      expect(derived.loadBalanceToleranceMs, 80);
      final derivedHigh = AppSettings.fromJson(<String, dynamic>{
        'urltestIntervalMinutes': 1,
        'urltestToleranceMs': 200,
      });
      expect(derivedHigh.smartUrltestIntervalSeconds, 60);
      expect(derivedHigh.smartUrltestToleranceMs, 200);
      expect(derivedHigh.loadBalanceToleranceMs, 200);

      final clamped = AppSettings.fromJson(<String, dynamic>{
        'failoverCheckIntervalSeconds': 1,
        'trafficRefreshSeconds': 999,
        'urltestIntervalMinutes': 999,
        'urltestToleranceMs': 99999,
        'smartUrltestIntervalSeconds': 99999,
        'smartUrltestToleranceMs': 99999,
        'loadBalanceCheckIntervalSeconds': 1,
        'loadBalanceToleranceMs': -5,
      });
      expect(clamped.failoverCheckIntervalSeconds, 10);
      expect(clamped.trafficRefreshSeconds, 60);
      expect(clamped.urltestIntervalMinutes, 60);
      expect(clamped.urltestToleranceMs, 1000);
      expect(clamped.smartUrltestIntervalSeconds, 3600);
      expect(clamped.smartUrltestToleranceMs, 1000);
      expect(clamped.loadBalanceCheckIntervalSeconds, 10);
      expect(clamped.loadBalanceToleranceMs, 0);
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

    test('smart / load-balance pools use their own tuning + probeUrl', () {
      Map<String, dynamic> compileMode(SelectorType mode) {
        final profile = recommendedProfile();
        final tuned = profile.copyWith(
          pools:
              profile.pools.map((p) => p.copyWith(selectorType: mode)).toList(),
        );
        return compileConfig(
          tuned,
          <ProxyNode>[_node('hk1')],
          options: const CompileOptions(
            urltestIntervalMinutes: 5,
            urltestToleranceMs: 200,
            failoverCheckIntervalSeconds: 30,
            smartUrltestIntervalSeconds: 450,
            smartUrltestToleranceMs: 100,
            loadBalanceCheckIntervalSeconds: 90,
            loadBalanceToleranceMs: 20,
            probeUrl: 'https://example.com/generate_204',
          ),
        );
      }

      final smart = _urltests(compileMode(SelectorType.smart));
      expect(
        smart.any((t) =>
            t['interval'] == '7m30s' &&
            t['tolerance'] == 100 &&
            t['url'] == 'https://example.com/generate_204'),
        isTrue,
      );
      final balanced = _urltests(compileMode(SelectorType.loadBalance));
      expect(
        balanced.any((t) =>
            t['interval'] == '90s' &&
            t['tolerance'] == 20 &&
            t['url'] == 'https://example.com/generate_204'),
        isTrue,
      );
    });

    test('invalid probeUrl falls back to the default', () {
      for (final String bad in <String>['', 'not a url', 'ftp://x.test/']) {
        final config = compileConfig(
          recommendedProfile(),
          <ProxyNode>[_node('hk1')],
          options: CompileOptions(probeUrl: bad),
        );
        for (final t in _urltests(config)) {
          expect(t['url'], 'https://www.gstatic.com/generate_204');
        }
      }
      final issues = validateCompileInputs(
        recommendedProfile(),
        <ProxyNode>[_node('hk1')],
        options: const CompileOptions(probeUrl: 'not a url'),
      );
      expect(issues.any((i) => i.code == 'probe_url_invalid'), isTrue);
    });

    test('defaults are the recommended 15m / 50ms', () {
      final config =
          compileConfig(recommendedProfile(), <ProxyNode>[_node('hk1')]);
      for (final t in _urltests(config)) {
        expect(t['interval'], '15m');
        expect(t['tolerance'], 50);
        expect(t['url'], 'https://www.gstatic.com/generate_204');
      }
    });
  });
}
