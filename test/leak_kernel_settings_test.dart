/// Leak presets / IPv6 three-state / LAN fail-closed / Clash API
/// precheck regression tests (2026-12-29 settings review batch).
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/presets.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/webdav_sync.dart';

void main() {
  final List<ProxyNode> nodes = <ProxyNode>[
    ProxyNode(
      id: 'hk1',
      name: 'HK 01',
      protocol: ProxyProtocol.vless,
      server: 'hk1.example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
    ),
  ];

  Map<String, dynamic> compile(CompileOptions options) =>
      compileConfig(recommendedProfile(), nodes, options: options);

  List<Map<String, dynamic>> inbounds(Map<String, dynamic> c) =>
      (c['inbounds'] as List).cast<Map<String, dynamic>>();
  List<Map<String, dynamic>> rules(Map<String, dynamic> c) =>
      ((c['route'] as Map)['rules'] as List).cast<Map<String, dynamic>>();

  test('IPv6 block: TUN v6 address + reject ip_version 6 + ipv4_only', () {
    final Map<String, dynamic> config =
        compile(const CompileOptions(ipv6Mode: 'block'));
    final Map<String, dynamic> tun =
        inbounds(config).firstWhere((i) => i['tag'] == kTunInTag);
    expect(tun['address'], contains('fdfe:dcba:9876::1/126'));
    expect(
      rules(config).any(
        (r) => r['ip_version'] == 6 && r['action'] == 'reject',
      ),
      isTrue,
    );
    expect((config['dns'] as Map)['strategy'], 'ipv4_only');
  });

  test('IPv6 direct: no v6 TUN address, no reject; legacy bool derives', () {
    final Map<String, dynamic> config =
        compile(const CompileOptions(ipv6Mode: 'direct'));
    final Map<String, dynamic> tun =
        inbounds(config).firstWhere((i) => i['tag'] == kTunInTag);
    expect(tun['address'], isNot(contains('fdfe:dcba:9876::1/126')));
    expect(rules(config).any((r) => r['ip_version'] == 6), isFalse);
    expect(const CompileOptions(ipv6LeakProtection: false).effectiveIpv6Mode,
        'direct');
    expect(const CompileOptions().effectiveIpv6Mode, 'tunnel');
  });

  test('LAN auth with blank credentials fails closed (no LAN inbound)', () {
    final Map<String, dynamic> config = compile(
      const CompileOptions(
        lanShareEnabled: true,
        lanPort: 7891,
        lanAuthEnabled: true,
      ),
    );
    expect(inbounds(config).any((i) => i['tag'] == kLanInTag), isFalse);
    final Map<String, dynamic> ok = compile(
      const CompileOptions(
        lanShareEnabled: true,
        lanPort: 7891,
        lanAuthEnabled: true,
        lanUsername: 'u',
        lanPassword: 'p',
      ),
    );
    final Map<String, dynamic> lan =
        inbounds(ok).firstWhere((i) => i['tag'] == kLanInTag);
    expect((lan['users'] as List).length, 1);
  });

  test('Clash API precheck: secret required, port conflicts skipped', () {
    Map<String, dynamic> experimental(CompileOptions o) =>
        compile(o)['experimental'] as Map<String, dynamic>;
    expect(
      experimental(const CompileOptions(clashApiEnabled: true))
          .containsKey('clash_api'),
      isFalse,
    );
    expect(
      experimental(const CompileOptions(
        clashApiEnabled: true,
        clashApiSecret: 's',
        clashApiPort: 7890, // == default mixed port
      )).containsKey('clash_api'),
      isFalse,
    );
    final Map<String, dynamic> ok = experimental(const CompileOptions(
      clashApiEnabled: true,
      clashApiSecret: 's',
      clashApiPort: 9090,
    ));
    expect((ok['clash_api'] as Map)['secret'], 's');
  });

  test('store_dns only with cache file enabled', () {
    final Map<String, dynamic> off = compile(const CompileOptions(
      cacheFileEnabled: false,
      cacheStoreDns: true,
    ))['experimental'] as Map<String, dynamic>;
    expect((off['cache_file'] as Map).containsKey('store_dns'), isFalse);
  });

  test('leak presets derive and manual change becomes custom', () {
    final AppSettings s = AppSettings();
    // Out-of-box defaults + scene QUIC guard = balanced (recommended).
    expect(s.leakPresetName(true), 'balanced');
    expect(s.applyLeakPreset('balanced'), isTrue);
    expect(s.leakPresetName(true), 'balanced');
    expect(s.applyLeakPreset('strict'), isTrue);
    expect(s.leakPresetName(true), 'strict');
    expect(s.webrtcLeakProtection, isTrue);
    expect(s.applyLeakPreset('compat'), isFalse);
    expect(s.ipv6Mode, 'block');
    expect(s.leakPresetName(false), 'compat');
    s.dnsLeakProtection = false;
    expect(s.leakPresetName(false), 'custom');
  });

  test('ipv6Mode JSON migration from legacy bool', () {
    expect(AppSettings.fromJson(<String, dynamic>{}).ipv6Mode, 'tunnel');
    expect(
      AppSettings.fromJson(<String, dynamic>{'ipv6LeakProtection': false})
          .ipv6Mode,
      'direct',
    );
    final AppSettings round = AppSettings.fromJson(
      AppSettings(ipv6Mode: 'block').toJson(),
    );
    expect(round.ipv6Mode, 'block');
    expect(round.ipv6LeakProtection, isTrue);
  });

  test('backup strips clash secret and LAN password', () {
    final StoredState state = StoredState(
      settings: AppSettings(
        clashApiSecret: 'clash-secret',
        lanPassword: 'lan-pass',
        webdavPassword: 'dav-pass',
      ),
    );
    final String json = buildBackupJson(state);
    expect(json.contains('clash-secret'), isFalse);
    expect(json.contains('lan-pass'), isFalse);
    expect(json.contains('dav-pass'), isFalse);
    expect(jsonDecode(json), isA<Map<String, dynamic>>());
  });
}
