import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/parsers.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/subscription_service.dart';

/// A sing-box subscription in the common template shape: the
/// clash_mode direct/global gates sit before the real rules.
/// Fake nodes only (example.com), no real subscription data.
const String _gateTemplateSubscription = '''
{"outbounds":[
 {"type":"selector","tag":"Proxy","outbounds":["HK 01"],"default":"HK 01"},
 {"type":"trojan","tag":"HK 01","server":"hk.example.com","server_port":443,"password":"pw","tls":{"enabled":true}},
 {"type":"direct","tag":"direct"}],
 "route":{"rules":[
   {"action":"sniff"},
   {"protocol":"dns","action":"hijack-dns"},
   {"clash_mode":"direct","outbound":"direct"},
   {"clash_mode":"global","outbound":"Proxy"},
   {"domain_suffix":["openai.com"],"outbound":"Proxy"},
   {"rule_set":["geosite-cn"],"outbound":"direct"},
   {"ip_is_private":true,"outbound":"direct"}],
  "rule_set":[{"type":"remote","tag":"geosite-cn","format":"binary","url":"https://example.com/geosite-cn.srs"}],
  "final":"Proxy"}}
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('hy2 server_ports only, WG endpoint peers, structural skipped', () {
    final r = parseSingBoxJson('''
{"outbounds":[
 {"type":"selector","tag":"Proxy","outbounds":["SG hy2"]},
 {"type":"hysteria2","tag":"SG hy2","server":"sg.example.com","server_ports":["20000:30000"],"password":"x","tls":{"enabled":true,"server_name":"sg.example.com"}},
 {"type":"reject","tag":"REJECT"}
],
"endpoints":[
 {"type":"wireguard","tag":"WG US","address":["10.0.0.2/32"],"private_key":"a","peers":[{"address":"us.example.com","port":51820,"public_key":"b"}]}
]}''');
    expect(r.errors, isEmpty);
    expect(r.nodes, hasLength(2));
    expect(r.nodes.first.port, 20000);
    expect(r.nodes.last.server, 'us.example.com');
    expect(r.nodes.last.port, 51820);
  });

  test('clash_mode ignored, rules kept, warned once; '
      'traffic-narrowing fields still skip', () {
    final r = parseSingBoxJson('''
{"outbounds":[
 {"type":"selector","tag":"Proxy","outbounds":["SG"]},
 {"type":"shadowsocks","tag":"SG","server":"sg.example.com","server_port":8388,"method":"aes-128-gcm","password":"x"},
 {"type":"direct","tag":"DIRECT"}
],
"route":{"rules":[
 {"clash_mode":"rule","domain_suffix":["a.example.com"],"outbound":"Proxy"},
 {"clash_mode":"global","domain_suffix":["b.example.com"],"outbound":"DIRECT"},
 {"network_type":["wifi"],"domain_suffix":["c.example.com"],"outbound":"Proxy"}
],"final":"Proxy"}}''');
    final outcome = applyImportMode(r, ImportMode.nodesAndPolicies);
    final List<String> domains = <String>[
      for (final policy in outcome.profile.policies)
        ...policy.flowClass.domainSuffixes,
    ];
    expect(domains, containsAll(<String>['a.example.com', 'b.example.com']));
    expect(domains, isNot(contains('c.example.com')));
    final List<String> clashWarnings = outcome.warnings
        .where((String w) => w.contains('clash_mode'))
        .toList();
    expect(clashWarnings, hasLength(1));
    expect(clashWarnings.single, contains('2 条'));
    expect(
      outcome.warnings.where((String w) => w.contains('network_type')),
      hasLength(1),
    );
  });

  test('clash_mode direct/global gates do not truncate real rules', () {
    final ParseResult parsed =
        parseSubscription(_gateTemplateSubscription);
    expect(parsed.hasRoutingInfo, isTrue);
    final ImportOutcome outcome =
        applyImportMode(parsed, ImportMode.nodesAndPolicies);
    final RoutingProfile profile = outcome.profile;
    // The real rules after the gates all land as policies.
    expect(
      profile.policies
          .expand((FlowPolicy p) => p.flowClass.domainSuffixes),
      contains('openai.com'),
    );
    expect(
      profile.policies.expand((FlowPolicy p) => p.flowClass.ruleSetTags),
      contains('geosite-cn'),
    );
    expect(
      profile.policies.any(
          (FlowPolicy p) => p.flowClass.ipIsPrivate == true),
      isTrue,
    );
    // The direct gate must not become the final exit; the
    // template's route.final (Proxy pool) stands.
    expect(profile.finalDirect, isFalse);
    expect(profile.finalPoolId, isNotNull);
    expect(profile.poolById(profile.finalPoolId!)?.name, 'Proxy');
    // Gates are reported once, and nothing is "unreachable".
    final List<String> clashWarnings = outcome.warnings
        .where((String w) => w.contains('clash_mode'))
        .toList();
    expect(clashWarnings, hasLength(1));
    expect(clashWarnings.single, contains('2 条'));
    expect(clashWarnings.single, contains('模式门控'));
    expect(
      outcome.warnings.where((String w) => w.contains('不可达')),
      isEmpty,
    );
  });

  test('clash_mode rule unconditional rule stays the final exit', () {
    final ParseResult parsed = parseSingBoxJson('''
{"outbounds":[
 {"type":"selector","tag":"Proxy","outbounds":["HK 01"]},
 {"type":"trojan","tag":"HK 01","server":"hk.example.com","server_port":443,"password":"pw","tls":{"enabled":true}},
 {"type":"direct","tag":"direct"}],
 "route":{"rules":[
   {"domain_suffix":["openai.com"],"outbound":"Proxy"},
   {"clash_mode":"rule","outbound":"direct"}]}}
''');
    final ImportOutcome outcome =
        applyImportMode(parsed, ImportMode.nodesAndPolicies);
    expect(outcome.profile.policies, hasLength(1));
    expect(outcome.profile.finalDirect, isTrue);
    expect(outcome.profile.finalPoolId, isNull);
  });

  test('节点+完整策略 import lands policies in the engine profile',
      () async {
    final Directory dir =
        await Directory.systemTemp.createTemp('skylane-gate-import-');
    addTearDown(() => dir.delete(recursive: true));
    final AppController controller =
        AppController(store: AppStore(directory: dir));
    await controller.load();
    final EngineController engine = EngineController(app: controller);
    addTearDown(() {
      engine.dispose();
      controller.dispose();
    });
    final ParseResult parsed =
        parseSubscription(_gateTemplateSubscription);
    final ImportReport report = await controller.commitUrlImportAsync(
      url: 'https://example.com/sub',
      name: 'S',
      scope: ImportScopeNames.nodesAndStrategy,
      fetched:
          const FetchedSubscription(body: _gateTemplateSubscription),
      parsed: parsed,
    );
    expect(report.containsStrategy, isTrue);
    // Applied profile (what the strategy page renders via the
    // engine) carries the imported rules, not an empty shell.
    final RoutingProfile active = controller.state.activeProfile!;
    expect(active.policies.length, greaterThanOrEqualTo(3));
    expect(engine.profile.id, active.id);
    expect(
      engine.profile.policies
          .expand((FlowPolicy p) => p.flowClass.domainSuffixes),
      contains('openai.com'),
    );
    expect(engine.profile.finalDirect, isFalse);
    expect(controller.subscriptionTemplates, hasLength(1));
    expect(
      controller.subscriptionTemplates.single.profile.policies.length,
      greaterThanOrEqualTo(3),
    );
  });
}
