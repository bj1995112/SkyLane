import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/exit_probe_cache.dart';
import 'package:skylane/data/exit_risk.dart';
import 'package:skylane/data/exit_risk_keys.dart';
import 'package:skylane/data/network_info.dart';
import 'package:skylane/ui/widgets/exit_risk_panel.dart';
import 'package:skylane/ui/widgets/exit_risk_settings.dart';
import 'package:skylane/ui/widgets/network_card.dart';

const String _ip = '203.0.113.9';

Future<NetworkHttpResult> _fakeRiskGet(
  String url, {
  Duration timeout = const Duration(seconds: 8),
  Map<String, String>? headers,
}) async {
  if (url.contains('api.ipapi.is')) {
    return NetworkHttpResult(
      statusCode: 200,
      body: jsonEncode(<String, Object?>{
        'ip': _ip,
        'is_datacenter': true,
        'is_tor': false,
        'is_proxy': false,
        'is_vpn': true,
        'is_abuser': true,
        'is_mobile': false,
        'is_crawler': false,
        'vpn': <String, Object?>{'service': 'ExampleVPN'},
        'company': <String, Object?>{
          'name': 'Example Company',
          'type': 'hosting',
          'abuser_score': '0.0117 (Elevated)',
        },
        'asn': <String, Object?>{'asn': 'AS64500', 'org': 'Example Org'},
        'location': <String, Object?>{'country': 'Netherlands'},
        'hostname': 'exit.example.net',
      }),
    );
  }
  if (url.contains('proxycheck.io')) {
    return NetworkHttpResult(
      statusCode: 200,
      body: jsonEncode(<String, Object?>{
        'status': 'ok',
        _ip: <String, Object?>{
          'proxy': 'yes',
          'type': 'VPN',
          'risk': 66,
          'provider': 'Example Provider',
          'hostname': 'exit.example.net',
          'country': 'Netherlands',
          'asn': 'AS64500',
          'operator': <String, Object?>{'name': 'ExampleVPN'},
        },
      }),
    );
  }
  if (url.contains('api.ipquery.io')) {
    return NetworkHttpResult(
      statusCode: 200,
      body: jsonEncode(<String, Object?>{
        'ip': _ip,
        'isp': <String, Object?>{'asn': 'AS64500', 'isp': 'Example ISP'},
        'location': <String, Object?>{'country': 'Netherlands'},
        'risk': <String, Object?>{
          'is_mobile': false,
          'is_vpn': true,
          'is_tor': false,
          'is_proxy': false,
          'is_datacenter': true,
          'risk_score': 40,
        },
      }),
    );
  }
  if (url.contains('iplocate.io')) {
    return NetworkHttpResult(
      statusCode: 200,
      body: jsonEncode(<String, Object?>{
        'ip': _ip,
        'country': 'Netherlands',
        'asn': <String, Object?>{'asn': 'AS64500', 'type': 'hosting'},
        'privacy': <String, Object?>{
          'is_abuser': false,
          'is_hosting': true,
          'is_icloud_relay': false,
          'is_proxy': false,
          'is_tor': false,
          'is_vpn': true,
        },
        'company': <String, Object?>{'name': 'Example Company'},
      }),
    );
  }
  return const NetworkHttpResult(errorKind: 'network');
}

void main() {
  testWidgets('默认三家+ipapi 加入：全字段分区展示，不丢字段', (tester) async {
    final AppController controller = AppController();
    controller.settings.exitRiskSources.add('ipapi');
    final EngineController engine = EngineController(app: controller);
    addTearDown(() {
      engine.dispose();
      controller.dispose();
    });
    final MemoryExitRiskKeyStore store = MemoryExitRiskKeyStore();
    await store.write(ExitRiskKeyKind.ipapi, 'k1');
    tester.view.physicalSize = const Size(400, 3200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: ExitRiskPanel(
              engine: engine,
              controller: controller,
              resolver: ExitRiskResolver(useDiskCache: false),
              keyStore: store,
              snapshotFetcher: ({
                required int proxyPort,
                required String username,
                String? password,
              }) async =>
                  NetworkSnapshot(
                exit: const ExitIpDetail(ip: _ip),
                fetchedAt: DateTime(2026, 12, 31, 12),
              ),
              riskGet: _fakeRiskGet,
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('当前数据源：'), findsOneWidget);
    expect(find.textContaining('ipapi.is'), findsWidgets);

    await tester.tap(find.byKey(const ValueKey<String>('exit-risk-start')));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));

    // 分区与全字段。
    for (final String text in <String>[
      '匿名与代理',
      '网络类型',
      '滥用与声誉',
      '纯净度扣分明细',
      '数据源',
      'VPN 服务商',
      'ExampleVPN',
      '主机名',
      'exit.example.net',
      '运营商 / 组织',
      'Example Company',
      '滥用分',
      '0.0117 (Elevated)',
      '各家风险分',
      'proxycheck 风险分 66/100',
      '检出 4/4', // VPN 四家都检出
      '未检出 0/4', // Tor
      '置信度 高',
      '隐私中继',
      '移动网络',
      '纯净度参考分',
    ]) {
      expect(find.textContaining(text), findsWidgets, reason: text);
    }
    // 浅色三卡 + 纯净度进度条 + 泄漏卡（未连接=直连基线口径）。
    expect(find.byKey(const ValueKey<String>('exit-risk-card-exit')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('exit-risk-card-risk')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('exit-risk-card-leak')),
        findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.textContaining('泄漏判定'), findsOneWidget);
    expect(find.textContaining('ipapi.is 已加入'), findsOneWidget);
    expect(find.textContaining('干净'), findsWidgets, reason: '只应出现在「不等于干净」里');
    expect(find.textContaining('住宅 IP'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('设置组：预置勾选、保留时长、注册链接与额度、key 保存', (tester) async {
    final MemoryExitRiskKeyStore store = MemoryExitRiskKeyStore();
    List<String> sources = kExitRiskDefaultSourceIds;
    int retention = 60;
    tester.view.physicalSize = const Size(420, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: StatefulBuilder(
              builder: (BuildContext context, StateSetter setState) =>
                  ExitRiskSettingsGroup(
                enabledSourceIds: sources,
                retentionMinutes: retention,
                onSourcesChanged: (List<String> v) =>
                    setState(() => sources = v),
                onRetentionChanged: (int v) => setState(() => retention = v),
                keyStore: store,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('出口风险检测数据源'), findsOneWidget);
    expect(find.textContaining('默认勾选（推荐）'), findsWidgets);
    expect(find.textContaining('出口检测保留时长'), findsOneWidget);
    expect(find.textContaining('https://ipapi.is/app/signup'), findsWidgets);
    expect(find.textContaining('1000 次/天'), findsWidgets);
    expect(find.textContaining('安全存储不可用'), findsWidgets);

    await tester
        .tap(find.byKey(const ValueKey<String>('exit-risk-source-ipapi')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(sources, contains('ipapi'));
    await tester.enterText(
      find.byKey(const ValueKey<String>('exit-risk-key-ipapi')),
      'my-secret-key',
    );
    await tester.tap(find.byTooltip('保存 key').first);
    await tester.pump(const Duration(milliseconds: 100));
    expect(await store.read(ExitRiskKeyKind.ipapi), 'my-secret-key');
    expect(tester.takeException(), isNull);
  });

  testWidgets('出口卡保留：滑走滑回不重测，手动刷新才重测', (tester) async {
    ExitProbeSnapshotCache.clear();
    ExitProbeRetention.minutes = 60;
    addTearDown(() {
      ExitProbeSnapshotCache.clear();
      ExitProbeRetention.minutes = 60;
    });
    int fetches = 0;
    Future<NetworkSnapshot> fetcher(NetworkProbeOption? selected) async {
      fetches++;
      return NetworkSnapshot(
        exit: const ExitIpDetail(
          ip: '1.2.3.4',
          country: 'Japan',
          city: 'Tokyo',
          source: 'test',
        ),
        fetchedAt: DateTime.now(),
      );
    }

    Widget card() => MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: NetworkCard(connected: false, fetcher: fetcher),
            ),
          ),
        );

    await tester.pumpWidget(card());
    await tester.pump(const Duration(milliseconds: 100));
    expect(fetches, 1);
    expect(find.textContaining('更新于'), findsOneWidget);

    // 滑走（销毁）再滑回（重挂）：保留时长内用缓存。
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pumpWidget(card());
    await tester.pump(const Duration(milliseconds: 100));
    expect(fetches, 1, reason: '保留时长内滑回不应重复检测');
    expect(find.textContaining('1.2.3.4'), findsWidgets);

    // 手动刷新才重测。
    await tester
        .tap(find.byKey(const ValueKey<String>('network-refresh-capsule')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(fetches, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('双栈页签：切 IPv6 按该栈出口重查，窄屏大字号不溢出', (tester) async {
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    addTearDown(() {
      engine.dispose();
      controller.dispose();
    });
    tester.view.physicalSize = const Size(640, 6400);
    tester.view.devicePixelRatio = 2.0; // 320px 逻辑宽
    addTearDown(tester.view.reset);
    final List<String> queried = <String>[];
    Future<NetworkHttpResult> get(String url,
        {Duration timeout = const Duration(seconds: 8),
        Map<String, String>? headers}) async {
      final String ip = url.contains('2001') ? '2001:db8::99' : '203.0.113.9';
      queried.add(ip);
      if (url.contains('api.ipquery.io')) {
        return NetworkHttpResult(
          statusCode: 200,
          body: jsonEncode(<String, Object?>{
            'ip': ip,
            'risk': <String, Object?>{
              'is_mobile': false,
              'is_vpn': false,
              'is_tor': false,
              'is_proxy': false,
              'is_datacenter': true,
              'risk_score': 10,
            },
          }),
        );
      }
      if (url.contains('iplocate.io')) {
        return NetworkHttpResult(
          statusCode: 200,
          body: jsonEncode(<String, Object?>{
            'ip': ip,
            'privacy': <String, Object?>{
              'is_hosting': true,
              'is_proxy': false,
              'is_tor': false,
              'is_vpn': false,
            },
          }),
        );
      }
      return NetworkHttpResult(
        statusCode: 200,
        body: jsonEncode(<String, Object?>{
          'status': 'ok',
          ip: <String, Object?>{'proxy': 'no', 'type': 'Hosting', 'risk': 20},
        }),
      );
    }

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: Scaffold(
            body: SingleChildScrollView(
              child: ExitRiskPanel(
                engine: engine,
                controller: controller,
                resolver: ExitRiskResolver(useDiskCache: false),
                snapshotFetcher: ({
                  required int proxyPort,
                  required String username,
                  String? password,
                }) async =>
                    NetworkSnapshot(
                  exit: const ExitIpDetail(
                      ip: '203.0.113.9', country: 'Japan', city: 'Tokyo'),
                  ipv6Exit: '2001:db8::99',
                  ipv6ExitDetail: const ExitIpDetail(
                      ip: '2001:db8::99',
                      country: 'Netherlands',
                      city: 'Amsterdam'),
                  fetchedAt: DateTime(2026, 12, 31, 12),
                ),
                riskGet: get,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byKey(const ValueKey<String>('exit-risk-start')));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);
    expect(find.text('IPv4'), findsWidgets);
    expect(find.text('IPv6'), findsWidgets);
    expect(queried.toSet(), <String>{'203.0.113.9'});

    await tester.ensureVisible(
        find.byKey(const ValueKey<String>('exit-risk-ip-2001:db8::99')));
    await tester
        .tap(find.byKey(const ValueKey<String>('exit-risk-ip-2001:db8::99')));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);
    expect(queried.toSet(), <String>{'203.0.113.9', '2001:db8::99'});
    expect(find.textContaining('2001:db8::99'), findsWidgets);
    expect(find.textContaining('荷兰'), findsWidgets);
  });
}
