/// Tailscale endpoint is explicitly unsupported (bundled libbox
/// has no Tailscale component): legacy stored nodes stay visible
/// but never compile as bogus WireGuard, and sing-box imports
/// name the skipped endpoint instead of swallowing it silently.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/parsers.dart';
import 'package:skylane/data/node_view.dart';
import 'package:skylane/ui/mock_data.dart' show ExitNode;
import 'package:skylane/data/subscription_service.dart';

void main() {
  final ProxyNode ts =
      tailscaleNode(name: 'TS 家里', authKey: 'tskey-auth-x', hostname: 'phone');

  test('legacy tailscale node is not a usable exit, error is explicit', () {
    expect(ts.isTailscaleEndpoint, isTrue);
    expect(ts.isUsableExit, isFalse);
    expect(nodeCredentialError(ts), contains('Tailscale'));
    expect(nodeCredentialError(ts), contains('暂不支持'));
    final ExitNode view = exitNodeOf(ts, sourceName: '手动');
    expect(view.protocol, 'Tailscale');
    expect(view.isUnsupported, isTrue);
    expect(view.latencyLabel, '不支持');
  });

  test('compiler excludes tailscale with warning, no WG endpoint emitted', () {
    final ProxyNode good = ProxyNode(
      id: 'n1',
      name: 'n1',
      protocol: ProxyProtocol.vless,
      server: 'n1.example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
      options: const <String, dynamic>{'tls': true},
    );
    final RoutingProfile profile = RoutingProfile(
      id: 'p',
      name: 'p',
      pools: <ExitPool>[
        ExitPool(
          id: 'pool-proxy',
          name: 'Proxy',
          nodeIds: <String>['n1', ts.id],
        ),
      ],
      policies: const <FlowPolicy>[],
      finalPoolId: 'pool-proxy',
    );
    final CompileResult result =
        compileConfigWithWarnings(profile, <ProxyNode>[good, ts]);
    expect(result.warnings.map((CompileIssue w) => w.code),
        contains('node_tailscale_unsupported'));
    final List<dynamic> endpoints =
        (result.config['endpoints'] as List?) ?? const <dynamic>[];
    expect(endpoints, isEmpty,
        reason: 'tailscale must not compile into a WireGuard endpoint');
    // Validation must not blame it for missing WG keys/server.
    final List<CompileIssue> issues =
        validateCompileInputs(profile, <ProxyNode>[good, ts]);
    expect(
      issues.where((CompileIssue i) => i.subjectId == ts.id),
      isEmpty,
    );
  });

  test('sing-box import names skipped tailscale endpoint, no silent swallow',
      () {
    final ParseResult r = parseSingBoxJson('''
{"outbounds":[
 {"type":"selector","tag":"Proxy","outbounds":["TS"]},
 {"type":"direct","tag":"direct"}
],
"endpoints":[
 {"type":"tailscale","tag":"TS 家里","auth_key":"tskey-auth-secret",
  "hostname":"phone"}
]}''');
    expect(r.nodes, isEmpty);
    expect(r.errors, hasLength(1));
    expect(r.errors.single, contains('tailscale'));
    expect(r.errors.single, contains('TS 家里'));
    expect(r.errors.single, contains('暂不支持'));
    expect(r.errors.single, isNot(contains('tskey-auth-secret')),
        reason: 'auth key must never be echoed into import errors');
  });
}
