/// Regression tests for "内置模板启用了却命中不了":
///
/// 1. Kernel connection events report the final node in `outbound`
///    and the chain final→outward in `chainList`; hits must be
///    attributed by the chain head (pool / policy exit), or every
///    proxied policy reads zero-hit.
/// 2. Switching scenes (极简→日常） while connected compiled without
///    the new scene's not-yet-cached rule-sets; the backfill must
///    adopt bundled/disk copies (and download while connected).
/// 3. Diagnosis must name rule-sets with no usable local copy
///    instead of reporting a plain zero.
/// 4. Brand/platform policies (games/Apple/Microsoft) must precede
///    the broad communication/entertainment/mail categories that
///    overlap them.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/bundled_rulesets.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/policy_diagnosis.dart';
import 'package:skylane/core/presets.dart';
import 'package:skylane/core/ruleset_sources.dart'
    show sanitizeRulesetTagForFile;
import 'package:skylane/platform/kernel_channel.dart';

import 'temp_dir_cleanup.dart';

/// Minimal valid .srs (zero rules) the cache checker accepts.
List<int> _emptySrs() => <int>[
      0x53,
      0x52,
      0x53,
      1,
      ...ZLibEncoder().convert(<int>[0])
    ];

RoutingProfile _daily() =>
    scenarioProfiles().firstWhere((p) => p.id == 'preset-daily');

KernelConnectionEvent _event({
  String outbound = '香港节点1',
  // Scene migration clones the AI rule onto its dedicated
  // pool named after the rule, so the chain head is that name.
  List<String> chain = const <String>['香港节点1', 'AI 服务'],
}) =>
    KernelConnectionEvent(
      type: 0,
      id: 'c1',
      uplinkDelta: 10,
      downlinkDelta: 990,
      outbound: outbound,
      outboundType: 'vless',
      rule: 'rule_set=geosite-openai',
      domain: 'api.openai.com',
      destination: 'api.openai.com:443',
      network: 'tcp',
      chain: chain,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('preset wiring', () {
    test('daily counts and every referenced set is declared+enabled', () {
      final RoutingProfile daily = _daily();
      expect(daily.policies.where((p) => p.enabled).length, 15);
      expect(daily.policies.length, 17);
      expect(daily.ruleSets.where((r) => r.enabled).length, 29);
      expect(daily.ruleSets.length, 31);
      final Set<String> declared = <String>{
        for (final RuleSetRef r in daily.ruleSets)
          if (r.enabled) r.logicalTag,
      };
      for (final FlowPolicy p in daily.policies) {
        if (!p.enabled) continue;
        for (final String tag in p.flowClass.ruleSetTags) {
          expect(declared, contains(tag),
              reason: '${p.id} references undeclared/disabled $tag');
        }
      }
      // The two disabled policies are crypto/amazon by design.
      expect(
        daily.policies.where((p) => !p.enabled).map((p) => p.id),
        containsAll(<String>['policy-crypto', 'policy-amazon']),
      );
    });

    test('brand/platform policies precede broad categories', () {
      final List<String> ids =
          _daily().policies.map((FlowPolicy p) => p.id).toList();
      for (final String brand in <String>[
        'policy-games',
        'policy-apple',
        'policy-microsoft',
      ]) {
        for (final String broad in <String>[
          'policy-communication',
          'policy-entertainment',
          'policy-mail',
        ]) {
          expect(ids.indexOf(brand), lessThan(ids.indexOf(broad)),
              reason: '$brand must claim before $broad');
        }
      }
      // AI explicit suffixes (copilot.microsoft.com) still win.
      expect(
          ids.indexOf('policy-ai'), lessThan(ids.indexOf('policy-microsoft')));
    });

    test('compiled daily rules point at purpose-pool heads', () {
      final ProxyNode node = ProxyNode(
        id: 'n1',
        name: '香港节点1',
        protocol: ProxyProtocol.vless,
        server: 'example.com',
        port: 443,
        uuid: '123e4567-e89b-12d3-a456-426614174000',
      );
      final Map<String, dynamic> cfg = compileConfig(_daily(), [node]);
      final Map<String, dynamic> route =
          (cfg['route'] as Map).cast<String, dynamic>();
      final List<Map<String, dynamic>> rules = (route['rules'] as List)
          .map((Object? r) => (r as Map).cast<String, dynamic>())
          .toList();
      Map<String, dynamic> ruleFor(String tag) =>
          rules.firstWhere((Map<String, dynamic> r) =>
              (r['rule_set'] as List?)?.contains(tag) ?? false);
      expect(ruleFor('geosite-openai')['outbound'], 'AI池');
      expect(ruleFor('geosite-youtube')['outbound'], '流媒体池');
      expect(ruleFor('geosite-category-games')['outbound'], '游戏池');
      expect(ruleFor('geosite-apple')['outbound'], 'direct');
      expect(ruleFor('geosite-microsoft')['outbound'], 'direct');
      expect(route['final'], 'Proxy');
      final Set<String> declared = <String>{
        for (final Object? r in route['rule_set'] as List)
          (r as Map)['tag'].toString(),
      };
      expect(declared.length, 29);
    });
  });

  group('chain-head hit attribution', () {
    test('node outbound + chain head attributes to the pool policy', () async {
      final EngineController engine =
          EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.selectPreset('preset-daily');
      engine.debugIngestKernelEvent(
          KernelConnectionsEvent(<KernelConnectionEvent>[_event()]));
      expect(engine.outboundHits, hasLength(1));
      expect(engine.outboundHits.single.outbound, 'AI 服务');
      expect(engine.outboundHits.single.finalOutbound, '香港节点1');
      final List<PolicyDiagnosis> diags =
          diagnosePolicies(engine.profile, engine.outboundHits);
      final PolicyDiagnosis ai =
          diags.firstWhere((d) => d.policy.id == 'policy-ai');
      expect(ai.kind, PolicyDiagnosisKind.hit);
      expect(ai.connections, 1);
    });

    test('记录命中 opt-out matches by chain head', () async {
      final EngineController engine =
          EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.selectPreset('preset-daily');
      engine.applyProfile(engine.profile.copyWith(policies: <FlowPolicy>[
        for (final FlowPolicy p in engine.profile.policies)
          if (p.id == 'policy-ai') p.copyWith(logHits: false) else p,
      ]));
      engine.debugIngestKernelEvent(
          KernelConnectionsEvent(<KernelConnectionEvent>[_event()]));
      expect(engine.outboundHits, isEmpty);
    });

    test('legacy smart rule migrates to a cloned pool head label', () {
      final RoutingProfile daily = _daily();
      // Simple group model: a legacy per-rule smart selector
      // over the auto AI pool migrates to a cloned smart pool
      // named after the rule; the head tag is that pool's name.
      final RoutingProfile cloned = migrateProfileSimpleGroups(
        daily.copyWith(policies: <FlowPolicy>[
          for (final FlowPolicy p in daily.policies)
            if (p.id == 'policy-ai')
              p.copyWith(selectorType: SelectorType.smart)
            else
              p,
        ]),
      );
      final FlowPolicy ai =
          cloned.policies.firstWhere((p) => p.id == 'policy-ai');
      expect(policyOutboundTagLabel(cloned, ai), 'AI 服务');
      final List<PolicyDiagnosis> diags = diagnosePolicies(
        cloned,
        const <OutboundHits>[
          OutboundHits(
            outbound: 'AI 服务',
            finalOutbound: '香港节点1',
            chain: <String>['香港节点1', 'AI 服务'],
            outboundType: 'vless',
            rule: '',
            connections: 2,
            uplinkBytes: 0,
            downlinkBytes: 100,
          ),
        ],
      );
      expect(diags.firstWhere((d) => d.policy.id == 'policy-ai').kind,
          PolicyDiagnosisKind.hit);
    });
  });

  group('ruleset-unavailable diagnosis', () {
    test('uncached sets are named instead of a plain zero', () {
      final List<PolicyDiagnosis> diags =
          diagnosePolicies(_daily(), const <OutboundHits>[]);
      final PolicyDiagnosis google =
          diags.firstWhere((d) => d.policy.id == 'policy-google');
      expect(google.kind, PolicyDiagnosisKind.rulesetUnavailable);
      expect(google.unavailableRuleSets, contains('geosite-google'));
      expect(google.reason, contains('无可用本地副本'));
      expect(google.needsAttention, isTrue);
      // AI still has domain suffixes: zero, but the missing sets
      // are named as a partial cause.
      final PolicyDiagnosis ai =
          diags.firstWhere((d) => d.policy.id == 'policy-ai');
      expect(ai.kind, PolicyDiagnosisKind.zero);
      expect(ai.unavailableRuleSets, contains('geosite-openai'));
      expect(ai.reason, contains('QUIC'));
    });

    test('cached sets diagnose as plain zero', () {
      final RoutingProfile daily = _daily();
      final RoutingProfile cached = daily.copyWith(
        ruleSets: daily.ruleSets
            .map((RuleSetRef r) => r.copyWith(path: '/cache/${r.tag}.srs'))
            .toList(),
      );
      final List<PolicyDiagnosis> diags =
          diagnosePolicies(cached, const <OutboundHits>[]);
      // Google shares 开发池 with dev: shared-zero, not unavailable.
      expect(diags.firstWhere((d) => d.policy.id == 'policy-google').kind,
          PolicyDiagnosisKind.sharedZero);
    });
  });

  group('scene-switch cache backfill', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('skylane-backfill-');
    });
    tearDown(() async {
      await dir.deleteTemp();
    });

    test('极简→日常 adopts on-disk copies without reconnecting', () async {
      // Cache dir already holds every daily set (bundled extraction
      // / earlier download), but the minimal profile only
      // references three of them.
      final Directory rulesets = Directory('${dir.path}/rulesets');
      await rulesets.create(recursive: true);
      for (final RuleSetRef ref in _daily().ruleSets) {
        await File('${rulesets.path}/${sanitizeRulesetTagForFile(ref.tag)}.srs')
            .writeAsBytes(_emptySrs());
      }
      final EngineController engine = EngineController(
        store: FileEngineStateStore(dir.path),
        bundledAssetLoader: (_) async => throw StateError('no assets'),
      );
      addTearDown(engine.dispose);
      expect(engine.profile.id, 'preset-minimal');
      engine.selectPreset('preset-daily');
      // Backfill is async; wait for adoption to land.
      for (int i = 0; i < 50; i++) {
        final bool allCached = engine.profile.ruleSets
            .where((RuleSetRef r) => r.enabled)
            .every((RuleSetRef r) => r.path != null && r.path!.isNotEmpty);
        if (allCached) break;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      final List<RuleSetRef> uncached = engine.profile.ruleSets
          .where((RuleSetRef r) =>
              r.enabled && (r.path == null || r.path!.isEmpty))
          .toList();
      expect(uncached, isEmpty,
          reason: 'still uncached: ${uncached.map((r) => r.tag)}');
    });

    test('bundled copy adopts by URL when the tag shape changed', () async {
      // Manifest entry is the DustinWin variant tag; the profile
      // ref carries the base tag with the DustinWin URL (the old
      // scene-switch shape). Adoption must not miss it.
      final List<int> bytes = _emptySrs();
      const String url =
          'https://raw.githubusercontent.com/DustinWin/ruleset_geodata/'
          'sing-box-ruleset/ai.srs';
      final BundledRulesetEntry entry = BundledRulesetEntry(
        tag: 'geosite-openai@dustinwin',
        file: bundledRulesetFileName('geosite-openai@dustinwin'),
        url: url,
        sizeBytes: bytes.length,
        sha256: sha256.convert(bytes).toString(),
      );
      final List<int> manifest = utf8.encode(jsonEncode(<String, dynamic>{
        'generatedAt': '2026-12-28T00:00:00Z',
        'source': 'default+dustinwin',
        'sets': <Map<String, dynamic>>[entry.toJson()],
      }));
      final EngineController engine = EngineController(
        store: FileEngineStateStore(dir.path),
        bundledAssetLoader: (String key) async {
          if (key.endsWith('manifest.json')) return manifest;
          if (key.endsWith(entry.file)) return bytes;
          throw StateError('no asset $key');
        },
      );
      addTearDown(engine.dispose);
      final RoutingProfile daily = _daily();
      engine.applyProfile(daily.copyWith(ruleSets: <RuleSetRef>[
        for (final RuleSetRef r in daily.ruleSets)
          if (r.tag == 'geosite-openai') r.copyWith(url: url) else r,
      ]));
      for (int i = 0; i < 50; i++) {
        final RuleSetRef ref = engine.profile.ruleSets
            .firstWhere((RuleSetRef r) => r.tag == 'geosite-openai');
        if (ref.path != null && ref.path!.isNotEmpty) break;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      final RuleSetRef ref = engine.profile.ruleSets
          .firstWhere((RuleSetRef r) => r.tag == 'geosite-openai');
      expect(ref.path, isNotEmpty);
    });

    test('enabling a policy via applyProfile pulls its sets on', () {
      final EngineController engine = EngineController(
        store: FileEngineStateStore(dir.path),
        bundledAssetLoader: (_) async => throw StateError('no assets'),
      );
      addTearDown(engine.dispose);
      // 隐私 ships the games policy (and its sets) disabled.
      engine.selectPreset('preset-privacy');
      // Diagnosis-fix path: flip enabled through applyProfile only.
      engine.applyProfile(engine.profile.copyWith(policies: <FlowPolicy>[
        for (final FlowPolicy p in engine.profile.policies)
          if (p.id == 'policy-games') p.copyWith(enabled: true) else p,
      ]));
      final Map<String, bool> enabledByTag = <String, bool>{
        for (final RuleSetRef r in engine.profile.ruleSets)
          r.logicalTag: r.enabled,
      };
      expect(enabledByTag['geosite-category-games'], isTrue);
      expect(enabledByTag['geosite-steam'], isTrue);
    });
  });
}
