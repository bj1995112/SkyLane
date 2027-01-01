import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/parsers.dart';

void main() {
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
}
