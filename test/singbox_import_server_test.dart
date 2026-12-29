import 'package:flutter_test/flutter_test.dart';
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
}
