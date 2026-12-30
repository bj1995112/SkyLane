/// Scenario templates + template export codec, rule-set cache
/// matching for the simulator, and automation profile switching.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/automation_engine.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/presets.dart';
import 'package:skylane/core/ruleset_match.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/platform/device_state.dart';
import 'temp_dir_cleanup.dart';

ProxyNode _node() => ProxyNode(
      id: 'n1',
      name: 'HK 01',
      protocol: ProxyProtocol.vless,
      server: 'hk.example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
    );

AutomationRule _rule({
  String id = 'r1',
  String action = 'connect',
  String targetId = '',
  String targetName = '',
}) =>
    AutomationRule(
      id: id,
      name: id,
      kind: 'wifi',
      ssid: 'HomeWiFi',
      action: action,
      targetProfileId: targetId,
      targetProfileName: targetName,
    );

void main() {
  group('scenario templates', () {
    test('exactly five built-in templates, full lives outside them', () {
      final List<String> ids =
          presetProfiles().map((RoutingProfile p) => p.id).toList();
      expect(ids, <String>[
        'preset-minimal',
        'preset-daily',
        'preset-privacy',
        'preset-global',
        'preset-direct',
      ]);
      expect(
        presetProfiles().map((RoutingProfile p) => p.name).toList(),
        <String>['极简', '日常', '隐私', '全局代理', '全部直连'],
      );
      expect(scenarioProfiles().map((RoutingProfile p) => p.id).toList(),
          <String>['preset-minimal', 'preset-daily', 'preset-privacy']);
      // Removed templates and 全功能模板 are not built-ins…
      for (final String removed in <String>[
        'preset-recommended',
        'preset-streaming',
        'preset-work',
        'preset-game',
        'preset-full',
      ]) {
        expect(ids, isNot(contains(removed)), reason: removed);
      }
      // …but 全功能模板 is selectable, the removed ones are not.
      expect(selectablePresetById('preset-full')?.name, '全功能模板');
      expect(selectablePresetProfiles().length, 6);
      for (final String removed in <String>[
        'preset-recommended',
        'preset-streaming',
        'preset-work',
        'preset-game',
      ]) {
        expect(selectablePresetById(removed), isNull, reason: removed);
      }
    });

    test('scenarios differ in real routing, not just names', () {
      final Map<String, RoutingProfile> byId = <String, RoutingProfile>{
        for (final RoutingProfile p in presetProfiles()) p.id: p,
      };
      bool policyEnabled(String preset, String policy) => byId[preset]!
          .policies
          .firstWhere((FlowPolicy p) => p.id == policy)
          .enabled;
      // Daily turns games / P2P / Apple / Microsoft on, but not
      // crypto / amazon; 全功能模板 turns literally everything on.
      expect(policyEnabled('preset-daily', 'policy-games'), isTrue);
      expect(policyEnabled('preset-daily', 'policy-crypto'), isFalse);
      expect(policyEnabled('preset-daily', 'policy-amazon'), isFalse);
      final RoutingProfile full = fullProfile();
      expect(full.policies.every((FlowPolicy p) => p.enabled), isTrue);
      // Privacy has no CN-direct carve-out and still finals to proxy.
      expect(policyEnabled('preset-privacy', 'policy-cn'), isFalse);
      expect(byId['preset-privacy']!.finalDirect, isFalse);
      // 全部直连 finals direct with only the ads policy; 全局代理
      // finals to the proxy pool.
      expect(byId['preset-direct']!.finalDirect, isTrue);
      expect(
        byId['preset-direct']!.policies.map((FlowPolicy p) => p.id).toList(),
        <String>['policy-ads'],
      );
      expect(byId['preset-global']!.finalDirect, isFalse);
      expect(byId['preset-global']!.finalPoolId, kFallbackPoolId);
      // Rule-sets follow their policies (disabled = not downloaded).
      final RuleSetRef cnSet = byId['preset-privacy']!
          .ruleSets
          .firstWhere((RuleSetRef r) => r.tag == 'geosite-cn');
      expect(cnSet.enabled, isFalse);
    });
  });

  group('template export codec', () {
    test('template-only export carries no nodes and no cache paths', () {
      final RoutingProfile profile = fullProfile().copyWith(
        ruleSets: fullProfile()
            .ruleSets
            .map((RuleSetRef r) => r.copyWith(path: '/data/cache/${r.tag}.srs'))
            .toList(),
      );
      final String text = buildTemplateExport(
        profile,
        nodes: <ProxyNode>[_node()],
      );
      expect(text, isNot(contains('hk.example.com')));
      expect(text, isNot(contains('/data/cache')));
      final TemplateImport parsed = parseTemplateExport(text);
      expect(parsed.profile.id, 'preset-full');
      expect(parsed.nodes, isEmpty);
    });

    test('nodes included only on opt-in, round-trip intact', () {
      final String text = buildTemplateExport(
        scenarioProfiles().first,
        nodes: <ProxyNode>[_node()],
        includeNodes: true,
      );
      final TemplateImport parsed = parseTemplateExport(text);
      expect(parsed.profile.id, 'preset-minimal');
      expect(parsed.nodes.single.server, 'hk.example.com');
      expect(parsed.nodes.single.uuid, _node().uuid);
    });

    test('bare RoutingProfile JSON still imports; junk is rejected', () {
      final String bare = jsonEncode(globalProfile().toJson());
      expect(parseTemplateExport(bare).profile.id, 'preset-global');
      expect(
        () => parseTemplateExport('not json'),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => parseTemplateExport('{"id":"x","name":"空","policies":[]}'),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('rule-set cache matching', () {
    test('source JSON gives definite hit and miss', () {
      final Map<String, dynamic> decoded = <String, dynamic>{
        'version': 3,
        'rules': <Map<String, dynamic>>[
          <String, dynamic>{
            'domain_suffix': <String>['openai.com', 'chatgpt.com'],
            'domain_keyword': <String>['anthropic'],
          },
        ],
      };
      expect(
        matchDomainInSourceRuleset(decoded, 'api.openai.com', 'geosite-ai')
            .verdict,
        RulesetVerdict.hit,
      );
      expect(
        matchDomainInSourceRuleset(decoded, 'www.bilibili.com', 'geosite-ai')
            .verdict,
        RulesetVerdict.miss,
      );
    });

    test('logical nesting, invert and non-domain fields', () {
      final Map<String, dynamic> decoded = <String, dynamic>{
        'version': 3,
        'rules': <Map<String, dynamic>>[
          <String, dynamic>{
            'type': 'logical',
            'mode': 'and',
            'rules': <Map<String, dynamic>>[
              <String, dynamic>{
                'domain_suffix': <String>['example.com'],
              },
              <String, dynamic>{
                'port': <int>[443],
              },
            ],
          },
        ],
      };
      // Suffix matches but the port condition is undecidable.
      expect(
        matchDomainInSourceRuleset(decoded, 'www.example.com', 'x').verdict,
        RulesetVerdict.unknown,
      );
      // Suffix misses: AND is a definite miss regardless of port.
      expect(
        matchDomainInSourceRuleset(decoded, 'www.other.org', 'x').verdict,
        RulesetVerdict.miss,
      );
    });

    test('cached files: source decidable, .srs and missing unknown', () async {
      final Directory dir =
          await Directory.systemTemp.createTemp('skylane_sim_test');
      addTearDown(() => dir.deleteTemp());
      final File source = File('${dir.path}/geosite-ai.json');
      await source.writeAsString(jsonEncode(<String, dynamic>{
        'version': 3,
        'rules': <Map<String, dynamic>>[
          <String, dynamic>{
            'domain_suffix': <String>['openai.com'],
          },
        ],
      }));
      final File binary = File('${dir.path}/geosite-cn.srs');
      await binary.writeAsBytes(<int>[0x53, 0x52, 0x53, 0x02, 1, 2, 3]);

      final DomainVerdict hit = await matchDomainInCachedRuleset(
        RuleSetRef(tag: 'geosite-ai', path: source.path, format: 'source'),
        'api.openai.com',
      );
      expect(hit.verdict, RulesetVerdict.hit);
      final DomainVerdict miss = await matchDomainInCachedRuleset(
        RuleSetRef(tag: 'geosite-ai', path: source.path, format: 'source'),
        'www.bilibili.com',
      );
      expect(miss.verdict, RulesetVerdict.miss);
      final DomainVerdict srs = await matchDomainInCachedRuleset(
        RuleSetRef(tag: 'geosite-cn', path: binary.path),
        'www.bilibili.com',
      );
      expect(srs.verdict, RulesetVerdict.unknown);
      expect(srs.detail, contains('.srs'));
      final DomainVerdict noCache = await matchDomainInCachedRuleset(
        const RuleSetRef(tag: 'geosite-cn', url: 'https://x/y.srs'),
        'www.bilibili.com',
      );
      expect(noCache.verdict, RulesetVerdict.unknown);
    });

    test('flow class combines explicit rules with rule-sets', () async {
      final Directory dir =
          await Directory.systemTemp.createTemp('skylane_sim_test2');
      addTearDown(() => dir.deleteTemp());
      final File source = File('${dir.path}/custom.json');
      await source.writeAsString(jsonEncode(<String, dynamic>{
        'version': 3,
        'rules': <Map<String, dynamic>>[
          <String, dynamic>{
            'domain_suffix': <String>['netflix.com'],
          },
        ],
      }));
      final RoutingProfile profile = RoutingProfile(
        id: 'p',
        name: 'p',
        ruleSets: <RuleSetRef>[
          RuleSetRef(tag: 'custom', path: source.path, format: 'source'),
          const RuleSetRef(tag: 'geosite-cn', url: 'https://x/cn.srs'),
        ],
      );
      final FlowClass streaming = FlowClass(
        id: 'c1',
        name: '流媒体',
        ruleSetTags: const <String>['custom'],
      );
      expect(
        (await evaluateFlowClassDomain(streaming, profile, 'www.netflix.com'))
            .verdict,
        RulesetVerdict.hit,
      );
      expect(
        (await evaluateFlowClassDomain(streaming, profile, 'example.org'))
            .verdict,
        RulesetVerdict.miss,
      );
      // OR class: explicit suffix hit decides even with an
      // undecidable binary rule-set alongside.
      final FlowClass mixed = FlowClass(
        id: 'c2',
        name: '混合',
        domainSuffixes: const <String>['bilibili.com'],
        ruleSetTags: const <String>['geosite-cn'],
      );
      expect(
        (await evaluateFlowClassDomain(mixed, profile, 'www.bilibili.com'))
            .verdict,
        RulesetVerdict.hit,
      );
      expect(
        (await evaluateFlowClassDomain(mixed, profile, 'example.org')).verdict,
        RulesetVerdict.unknown,
      );
      // Disabled rule-set reference is dropped, like the compiler.
      final RoutingProfile disabled = profile.copyWith(
        ruleSets: profile.ruleSets
            .map((RuleSetRef r) => r.copyWith(enabled: false))
            .toList(),
      );
      expect(
        (await evaluateFlowClassDomain(streaming, disabled, 'www.netflix.com'))
            .verdict,
        RulesetVerdict.miss,
      );
    });
  });

  group('automation profile switching', () {
    const DeviceState home = DeviceState(ssid: 'HomeWiFi', wifiConnected: true);
    final DateTime noon = DateTime(2026, 12, 28, 12);

    test('decision: switch composes with connect, disconnect suppresses', () {
      final AutomationDecision both = evaluateAutomation(
        <AutomationRule>[
          _rule(id: 'a', action: 'connect'),
          _rule(
            id: 'b',
            action: 'switchProfile',
            targetId: 'preset-privacy',
            targetName: '隐私',
          ),
        ],
        noon,
        home,
      );
      expect(both.action, 'connect');
      expect(both.switchTargetId, 'preset-privacy');

      final AutomationDecision suppressed = evaluateAutomation(
        <AutomationRule>[
          _rule(id: 'a', action: 'disconnect'),
          _rule(
            id: 'b',
            action: 'switchProfile',
            targetId: 'preset-privacy',
            targetName: '隐私',
          ),
        ],
        noon,
        home,
      );
      expect(suppressed.action, 'disconnect');
      expect(suppressed.switchTargetId, isNull);

      // First switch rule in list order wins.
      final AutomationDecision first = evaluateAutomation(
        <AutomationRule>[
          _rule(id: 'a', action: 'switchProfile', targetId: 'preset-daily'),
          _rule(id: 'b', action: 'switchProfile', targetId: 'preset-privacy'),
        ],
        noon,
        home,
      );
      expect(first.action, isNull);
      expect(first.switchTargetId, 'preset-daily');
    });

    test('runner switches, connects, and records history', () async {
      var connected = false;
      var currentProfile = 'preset-daily';
      final List<AutomationHistoryEntry> recorded = <AutomationHistoryEntry>[];
      final AutomationEngine engine = AutomationEngine(
        rules: () => <AutomationRule>[
          _rule(id: 'a', action: 'connect'),
          _rule(
            id: 'b',
            action: 'switchProfile',
            targetId: 'preset-privacy',
            targetName: '隐私',
          ),
        ],
        isConnected: () => connected,
        isBusy: () => false,
        connect: () async {
          connected = true;
          return true;
        },
        disconnect: () async => connected = false,
        log: (_, __) {},
        switchProfile: (String id) async {
          currentProfile = id;
          return true;
        },
        currentProfileId: () => currentProfile,
        onHistory: recorded.add,
        deviceState: () async => home,
        clock: () => noon,
        cooldown: Duration.zero,
      );
      await engine.check();
      expect(currentProfile, 'preset-privacy');
      expect(connected, isTrue);
      expect(recorded.single.summary, contains('切换方案到「隐私」'));
      expect(recorded.single.summary, contains('自动连接'));
      expect(recorded.single.success, isTrue);
      expect(engine.history.length, 1);
      // Same matched set again: transition-only, no repeat.
      await engine.check();
      expect(recorded.length, 1);
    });

    test('runner records failed switch for a deleted template', () async {
      final List<AutomationHistoryEntry> recorded = <AutomationHistoryEntry>[];
      final AutomationEngine engine = AutomationEngine(
        rules: () => <AutomationRule>[
          _rule(
            action: 'switchProfile',
            targetId: 'sub-template-gone',
            targetName: '已删模板',
          ),
        ],
        isConnected: () => true,
        isBusy: () => false,
        connect: () async => true,
        disconnect: () async {},
        log: (_, __) {},
        switchProfile: (_) async => false,
        currentProfileId: () => 'preset-daily',
        onHistory: recorded.add,
        deviceState: () async => home,
        clock: () => noon,
        cooldown: Duration.zero,
      );
      await engine.check();
      expect(recorded.single.success, isFalse);
      expect(recorded.single.summary, contains('失败'));
    });

    test('rule + history JSON round-trip, old JSON still loads', () {
      final AutomationRule rule = _rule(
        action: 'switchProfile',
        targetId: 'preset-privacy',
        targetName: '隐私',
      );
      final AutomationRule restored = AutomationRule.fromJson(
        jsonDecode(jsonEncode(rule.toJson())) as Map<String, dynamic>,
      );
      expect(restored.action, 'switchProfile');
      expect(restored.targetProfileId, 'preset-privacy');
      expect(restored.targetProfileName, '隐私');
      final AutomationRule legacy = AutomationRule.fromJson(
        <String, dynamic>{'id': 'x', 'name': 'x', 'action': 'disconnect'},
      );
      expect(legacy.action, 'disconnect');
      expect(legacy.targetProfileId, isEmpty);

      final AppSettings settings = AppSettings.fromJson(
        jsonDecode(jsonEncode(AppSettings(
          automationHistory: <AutomationHistoryEntry>[
            AutomationHistoryEntry(
              at: noon,
              ruleNames: const <String>['到公司'],
              summary: '切换方案到「隐私」',
            ),
          ],
        ).toJson())) as Map<String, dynamic>,
      );
      expect(settings.automationHistory.single.summary, '切换方案到「隐私」');
      expect(
        AppSettings.fromJson(const <String, dynamic>{}).automationHistory,
        isEmpty,
      );
    });
  });
}
