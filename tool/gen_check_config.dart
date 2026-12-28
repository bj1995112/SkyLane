/// Generates a representative sing-box config for core validation.
///
/// Usage:
///   dart run tool/gen_check_config.dart > /tmp/config.json
///   sing-box check -c /tmp/config.json
///
/// Download the official binary matching the bundled core version
/// (see docs/kernel-integration.md) from SagerNet/sing-box releases.
/// The config exercises every outbound protocol, the WireGuard
/// endpoint, preset policies (incl. block -> reject) and remote
/// rule-set references. `sing-box check` does not fetch rule-sets.
library;

import 'dart:convert';
import 'dart:io';

import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/presets.dart';

void main() {
  const uuid = 'bf000d23-0752-40b4-affe-68f7707a9661';
  final nodes = <ProxyNode>[
    ProxyNode(
      id: 'ss',
      name: 'SS 01',
      protocol: ProxyProtocol.shadowsocks,
      server: 'ss.example.com',
      port: 8388,
      method: 'aes-256-gcm',
      password: 'secret',
      region: 'HK',
    ),
    ProxyNode(
      id: 'vmess',
      name: 'VMess 01',
      protocol: ProxyProtocol.vmess,
      server: 'vmess.example.com',
      port: 443,
      uuid: uuid,
      region: 'JP',
      options: const <String, dynamic>{
        'tls': true,
        'sni': 'vmess.example.com',
        'transportType': 'ws',
        'wsPath': '/ws',
        'wsHost': 'vmess.example.com',
      },
    ),
    ProxyNode(
      id: 'vless',
      name: 'VLESS 01',
      protocol: ProxyProtocol.vless,
      server: 'vless.example.com',
      port: 443,
      uuid: uuid,
      region: 'US',
      options: const <String, dynamic>{
        'tls': true,
        'sni': 'www.example.com',
        'flow': 'xtls-rprx-vision',
        'realityPublicKey': 'ICEiIyQlJicoKSorLC0uLzAxMjM0NTY3ODk6Ozw9Pj8',
        'realityShortId': 'abcd',
        'fingerprint': 'chrome',
      },
    ),
    ProxyNode(
      id: 'trojan',
      name: 'Trojan 01',
      protocol: ProxyProtocol.trojan,
      server: 'trojan.example.com',
      port: 443,
      password: 'secret',
      options: const <String, dynamic>{'sni': 'trojan.example.com'},
    ),
    ProxyNode(
      id: 'hy2',
      name: 'HY2 01',
      protocol: ProxyProtocol.hysteria2,
      server: 'hy2.example.com',
      port: 443,
      password: 'secret',
      options: const <String, dynamic>{
        'sni': 'hy2.example.com',
        'upMbps': 100,
        'downMbps': 100,
      },
    ),
    ProxyNode(
      id: 'tuic',
      name: 'TUIC 01',
      protocol: ProxyProtocol.tuic,
      server: 'tuic.example.com',
      port: 443,
      uuid: uuid,
      password: 'secret',
      options: const <String, dynamic>{'sni': 'tuic.example.com'},
    ),
    ProxyNode(
      id: 'wg',
      name: 'WG 01',
      protocol: ProxyProtocol.wireguard,
      server: 'wg.example.com',
      port: 51820,
      options: const <String, dynamic>{
        'privateKey': 'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=',
        'peerPublicKey': 'ICEiIyQlJicoKSorLC0uLzAxMjM0NTY3ODk6Ozw9Pj8=',
        'localAddress': <String>['172.16.0.2/32'],
      },
    ),
    ProxyNode(
      id: 'socks',
      name: 'SOCKS 01',
      protocol: ProxyProtocol.socks,
      server: 'socks.example.com',
      port: 1080,
      password: 'secret',
      options: const <String, dynamic>{'username': 'user'},
    ),
    ProxyNode(
      id: 'http',
      name: 'HTTP 01',
      protocol: ProxyProtocol.http,
      server: 'http.example.com',
      port: 8080,
    ),
  ];

  final base = recommendedProfile();
  final profile = base.copyWith(
    policies: <FlowPolicy>[
      FlowPolicy(
        id: 'block-test',
        name: 'Block test',
        flowClass: FlowClass(
          id: 'block-test-class',
          name: 'Block test',
          domainSuffixes: const <String>['blocked.example'],
        ),
        action: const FlowAction.block(),
      ),
      ...base.policies,
    ],
  );

  stdout.writeln(
    const JsonEncoder.withIndent('  ').convert(compileConfig(profile, nodes)),
  );
}
