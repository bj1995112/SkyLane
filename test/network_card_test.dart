import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/data/home_cards.dart';
import 'package:skylane/data/network_info.dart';
import 'package:skylane/ui/widgets/network_card.dart';

void main() {
  test('network card is in library and default layout after exit', () {
    expect(HomeCards.all, contains(HomeCards.network));
    final List<String> d = HomeCards.defaults;
    expect(d.indexOf(HomeCards.network), d.indexOf(HomeCards.exit) + 1);
    expect(HomeCards.all, isNot(contains('quickActions')));
    expect(HomeCards.sanitize(<String>['quickActions', HomeCards.network]),
        <String>[HomeCards.network]);
  });

  test('parseIpWho / parseIpInfo extract detail, reject garbage', () {
    final ExitIpDetail? who = parseIpWho(
        '{"success":true,"ip":"1.2.3.4","country":"Japan","region":"Tokyo",'
        '"city":"Tokyo","connection":{"asn":2516,"isp":"KDDI"},'
        '"timezone":{"id":"Asia/Tokyo"}}');
    expect(who?.ip, '1.2.3.4');
    expect(who?.asn, 'AS2516');
    expect(who?.isp, 'KDDI');
    expect(who?.locationLabel, 'Japan · Tokyo');

    final ExitIpDetail? info =
        parseIpInfo('{"ip":"5.6.7.8","city":"Frankfurt","region":"Hesse",'
            '"country":"DE","org":"AS3320 Deutsche Telekom AG",'
            '"timezone":"Europe/Berlin"}');
    expect(info?.asn, 'AS3320');
    expect(info?.isp, 'Deutsche Telekom AG');

    expect(parseIpWho('not json'), isNull);
    expect(parseIpWho('{"success":false}'), isNull);
    expect(parseIpInfo('{}'), isNull);
  });

  test('interface type labels', () {
    expect(
        const LocalInterfaceInfo(name: 'wlan0', addresses: <String>[])
            .typeLabel,
        'Wi-Fi');
    expect(
        const LocalInterfaceInfo(name: 'rmnet_data0', addresses: <String>[])
            .typeLabel,
        '移动数据');
    expect(
        const LocalInterfaceInfo(name: 'tun0', addresses: <String>[]).typeLabel,
        'VPN 隧道');
  });

  testWidgets('card renders compact dual-stack rows only', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: NetworkCard(
              connected: true,
              fetcher: (_) async => const NetworkSnapshot(
                exit: ExitIpDetail(
                  ip: '1.2.3.4',
                  country: 'Japan',
                  city: 'Tokyo',
                  isp: 'KDDI',
                  asn: 'AS2516',
                  timezone: 'Asia/Tokyo',
                  source: 'ipwho.is',
                ),
                dnsResolver: '8.8.8.8',
                interfaces: <LocalInterfaceInfo>[
                  LocalInterfaceInfo(
                      name: 'wlan0', addresses: <String>['192.168.1.5']),
                ],
                elapsedMs: 120,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('网络出口'), findsOneWidget);
    expect(find.text('IPv4'), findsOneWidget);
    expect(find.text('1.2.3.4'), findsOneWidget);
    expect(
        find.textContaining('Japan · Tokyo · KDDI · AS2516'), findsOneWidget);
    expect(find.text('IPv6'), findsOneWidget);
    expect(find.text('无 IPv6 出口'), findsOneWidget);
    // Diagnostics stay in Tools: no expanded detail, local IP,
    // EDNS resolver or source-status ledger on the home card.
    expect(find.text('展开详情'), findsNothing);
    expect(find.textContaining('192.168.1.5'), findsNothing);
    expect(find.textContaining('8.8.8.8'), findsNothing);
    expect(find.textContaining('节点解析器'), findsNothing);
  });

  testWidgets('refreshKey change re-measures (node switch)', (tester) async {
    int calls = 0;
    Future<NetworkSnapshot> fetcher() async {
      calls++;
      return NetworkSnapshot(
        exit: ExitIpDetail(ip: '10.0.0.$calls', source: 'test'),
      );
    }

    Widget card(String key) => MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: NetworkCard(
              connected: true,
              proxyPort: 7890,
              refreshKey: key,
              fetcher: (_) => fetcher(),
            ),
          ),
        );
    await tester.pumpWidget(card('node-a'));
    await tester.pump();
    await tester.pump();
    expect(find.text('10.0.0.1'), findsOneWidget);
    await tester.pumpWidget(card('node-b'));
    await tester.pump();
    await tester.pump();
    expect(find.text('10.0.0.2'), findsOneWidget);
    // Delayed retest after hot reload lands.
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    await tester.pump();
    expect(find.text('10.0.0.3'), findsOneWidget);
  });

  test('ipVersion labels v4 / v6, unparseable stays unlabelled', () {
    expect(const ExitIpDetail(ip: '1.2.3.4').ipVersion, 'IPv4');
    expect(const ExitIpDetail(ip: '2001:db8::1').ipVersion, 'IPv6');
    expect(const ExitIpDetail(ip: 'not-an-ip').ipVersion, isNull);
  });

  // Per-pool exits are listed once, on the 当前出口 card's route
  // list; the network card must not repeat that list (user
  // feedback: two 6-pool lists on one screen). It shows the
  // measured IP for the selected pool (selector chips only).
  testWidgets('measured IP only, no per-pool exit list', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: NetworkCard(
              connected: true,
              proxyPort: 7890,
              fetcher: (_) async => NetworkSnapshot(
                exit: const ExitIpDetail(ip: '2001:db8::9', source: 'test'),
                fetchedAt: DateTime(2026, 12, 29, 14, 41, 5),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('2001:db8::9'), findsOneWidget);
    expect(find.text('IPv6'), findsOneWidget);
    expect(find.textContaining('更新于 14:41:05'), findsOneWidget);
    // No baseline in this snapshot: honest unknown, not a pass.
    expect(find.textContaining('无法判定'), findsOneWidget);
    expect(find.text('各池当前出口'), findsNothing);
    expect(find.textContaining('在用出口'), findsNothing);
    expect(find.textContaining('展开全部'), findsNothing);
  });

  testWidgets('long IPv6 exit wraps instead of ellipsising', (tester) async {
    tester.view.physicalSize = const Size(640, 2400);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    const String ip = '2001:0db8:85a3:0000:0000:8a2e:0370:7334';
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: NetworkCard(
              connected: true,
              proxyPort: 7890,
              fetcher: (_) async => NetworkSnapshot(
                exit: const ExitIpDetail(ip: ip, source: 'test'),
                fetchedAt: DateTime(2026, 12, 29, 14, 41, 5),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(tester.takeException(), isNull);
    final Text ipText = tester.widget<Text>(find.text(ip));
    expect(ipText.maxLines, isNull);
    expect(ipText.overflow, isNot(TextOverflow.ellipsis));
    // Rendered taller than one 18pt line: it really wrapped.
    expect(tester.getSize(find.text(ip)).height, greaterThan(30));
  });

  testWidgets('geo failure offers one retry, source ledger stays off card',
      (tester) async {
    int calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: NetworkCard(
              connected: true,
              proxyPort: 7890,
              fetcher: (_) async {
                calls++;
                if (calls == 1) {
                  return const NetworkSnapshot(
                    exit: ExitIpDetail(
                      ip: '203.0.113.9',
                      source: 'api.ipify.org',
                      sourceStatuses: <GeoSourceStatus>[
                        GeoSourceStatus(
                            source: 'ipwho.is',
                            ok: false,
                            statusCode: 429,
                            errorKind: 'http'),
                        GeoSourceStatus(
                            source: 'freeipapi.com',
                            ok: false,
                            errorKind: 'timeout'),
                      ],
                    ),
                    baseline: DirectBaseline(
                      error: 'api.ipify.org：HTTP 429 请求过于频繁',
                    ),
                    geoSourceStatuses: <GeoSourceStatus>[
                      GeoSourceStatus(
                          source: 'ipwho.is',
                          ok: false,
                          statusCode: 429,
                          errorKind: 'http'),
                      GeoSourceStatus(
                          source: 'freeipapi.com',
                          ok: false,
                          errorKind: 'timeout'),
                    ],
                  );
                }
                return NetworkSnapshot(
                  exit: ExitIpDetail(
                    ip: '203.0.113.9',
                    country: 'Japan',
                    city: 'Tokyo',
                    source: 'ipwho.is',
                    geoFetchedAt: DateTime.now(),
                    geoFromCache: true,
                  ),
                  baseline: const DirectBaseline(ip: '198.51.100.7'),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    // Failure is explicit with one retry, not a bare 未知地区;
    // per-source 429/timeout ledger stays in Tools diagnostics.
    expect(find.textContaining('地区查询失败'), findsOneWidget);
    expect(find.text('未知地区'), findsNothing);
    expect(find.textContaining('无法判定'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.textContaining('ipwho.is：HTTP 429'), findsNothing);
    expect(find.textContaining('freeipapi.com：超时'), findsNothing);
    await tester.tap(find.text('重试'));
    await tester.pump();
    await tester.pump();
    expect(calls, 2);
    expect(find.textContaining('Japan · Tokyo'), findsOneWidget);
  });

  testWidgets('degraded refresh does not blank known geo for same IP',
      (tester) async {
    int calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: NetworkCard(
              connected: true,
              proxyPort: 7890,
              fetcher: (_) async {
                calls++;
                return NetworkSnapshot(
                  exit: calls == 1
                      ? const ExitIpDetail(
                          ip: '203.0.113.9',
                          country: 'Japan',
                          city: 'Tokyo',
                          source: 'ipwho.is',
                        )
                      : const ExitIpDetail(
                          ip: '203.0.113.9', source: 'api.ipify.org'),
                  baseline: const DirectBaseline(ip: '198.51.100.7'),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('Japan'), findsOneWidget);
    await tester.tap(find.byTooltip('刷新网络信息'));
    await tester.pump();
    await tester.pump();
    expect(calls, 2);
    expect(find.textContaining('Japan'), findsOneWidget);
    expect(find.text('地区查询失败，可重试'), findsNothing);
  });

  group('判定诚实性 + 双栈常驻', () {
    const List<NetworkProbeOption> pools = <NetworkProbeOption>[
      NetworkProbeOption(
        name: '默认出口 · Proxy',
        poolId: 'pool-proxy',
        nodeLabel: 'HK 01',
        basisLabel: '内核当前选择',
        isDefault: true,
      ),
      NetworkProbeOption(
        name: 'AI',
        poolId: 'pool-ai',
        nodeLabel: 'JP 01',
        basisLabel: '预计 · 延迟最低',
      ),
      NetworkProbeOption(
        name: '拦截池',
        poolId: 'pool-block',
        nodeLabel: '拦截（REJECT）',
        basisLabel: '手动固定',
        expectsBlock: true,
      ),
    ];

    Widget card({
      Key? key,
      required Future<NetworkSnapshot> Function(NetworkProbeOption?) fetcher,
      int proxyPort = 7890,
      bool connected = true,
      List<NetworkProbeOption> options = pools,
    }) =>
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: NetworkCard(
                key: key,
                connected: connected,
                proxyPort: proxyPort,
                pools: options,
                fetcher: fetcher,
              ),
            ),
          ),
        );

    NetworkSnapshot okSnap(String ip, {String? v6}) => NetworkSnapshot(
          exit: ExitIpDetail(ip: ip, country: 'Japan', city: 'Tokyo'),
          ipv6Exit: v6,
          dnsResolver: '8.8.8.8',
          dnsGeo: 'Tokyo, Japan',
          baseline: const DirectBaseline(
            ip: '198.51.100.7',
            ipv6: '2001:db8::7',
            dnsResolver: '192.168.1.1',
          ),
        );

    testWidgets('常驻双栈两行 + 地区，无展开详情', (tester) async {
      await tester.pumpWidget(card(
        fetcher: (_) async => okSnap('203.0.113.1', v6: '2001:db8::99'),
      ));
      await tester.pump();
      await tester.pump();
      expect(find.text('203.0.113.1'), findsOneWidget);
      expect(find.text('IPv4'), findsOneWidget);
      expect(find.textContaining('Japan · Tokyo'), findsOneWidget);
      expect(find.text('IPv6'), findsOneWidget);
      expect(find.textContaining('2001:db8::99'), findsOneWidget);
      expect(find.textContaining('地区未查询'), findsOneWidget);
      expect(find.text('展开详情'), findsNothing);
      expect(find.textContaining('未见泄漏迹象'), findsNothing);
      expect(find.text('所选池实测'), findsOneWidget);
    });

    testWidgets('双栈两行 320px + 2x 字号不溢出', (tester) async {
      tester.view.physicalSize = const Size(640, 4800);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: Scaffold(
              body: SingleChildScrollView(
                child: NetworkCard(
                  connected: true,
                  proxyPort: 7890,
                  pools: pools,
                  fetcher: (_) async =>
                      okSnap('203.0.113.1', v6: '2001:db8::99'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('IPv4'), findsOneWidget);
      expect(find.text('IPv6'), findsOneWidget);
    });

    testWidgets('IPv6 三态：无出口 / 探针失败 / 未测', (tester) async {
      // 无出口: round completed, IPv6 probe returned nothing.
      await tester
          .pumpWidget(card(fetcher: (_) async => okSnap('203.0.113.1')));
      await tester.pump();
      await tester.pump();
      expect(find.text('无 IPv6 出口'), findsOneWidget);
      expect(find.textContaining('本轮探针未返回'), findsOneWidget);

      // 探针失败: whole round failed.
      await tester.pumpWidget(card(
        key: const ValueKey<String>('v6-failed'),
        fetcher: (_) async => const NetworkSnapshot(
          error: '出口 IP 检测失败：api.ipify.org：超时',
        ),
      ));
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('探针失败，可刷新重试'), findsWidgets);

      // 未测: first round still in flight.
      final Completer<NetworkSnapshot> pending = Completer<NetworkSnapshot>();
      await tester.pumpWidget(card(
          key: const ValueKey<String>('v6-unmeasured'),
          fetcher: (_) => pending.future));
      await tester.pump();
      expect(find.text('检测中…'), findsWidgets);
      pending.complete(okSnap('203.0.113.1', v6: '2001:db8::99'));
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('2001:db8::99'), findsOneWidget);
    });

    testWidgets('跨池失败清空旧出口，同池失败保留上次结果', (tester) async {
      int proxyCalls = 0;
      await tester.pumpWidget(card(
        fetcher: (NetworkProbeOption? selected) async {
          if (selected?.poolId == 'pool-ai') {
            return const NetworkSnapshot(
              error: '出口 IP 检测失败：节点不通',
              baseline: DirectBaseline(ip: '198.51.100.7'),
            );
          }
          proxyCalls++;
          return proxyCalls == 1
              ? okSnap('203.0.113.1', v6: '2001:db8::99')
              : const NetworkSnapshot(error: '出口 IP 检测失败：超时');
        },
      ));
      await tester.pump();
      await tester.pump();
      expect(find.text('203.0.113.1'), findsOneWidget);

      // Same-pool refresh failure keeps the last result, labelled.
      await tester.tap(find.byTooltip('刷新网络信息'));
      await tester.pump();
      await tester.pump();
      expect(find.text('203.0.113.1'), findsOneWidget);
      expect(find.textContaining('显示上次结果'), findsWidgets);

      // Switching to a failing pool must not hang the old
      // pool's exit (or its badge) under the new pool's name.
      await tester
          .tap(find.byKey(const ValueKey<String>('network-pool-selector')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('AI'));
      await tester.pumpAndSettle();
      expect(find.text('203.0.113.1'), findsNothing);
      expect(find.text('未检测到'), findsWidgets);
      expect(find.text('AI'), findsOneWidget);
      expect(find.textContaining('未见泄漏迹象'), findsNothing);
      expect(find.textContaining('无法判定'), findsOneWidget);
    });

    testWidgets('混合端口关闭：禁用选池并明示直连实测', (tester) async {
      int calls = 0;
      await tester.pumpWidget(card(
        proxyPort: 0,
        fetcher: (_) async {
          calls++;
          return okSnap('198.51.100.7');
        },
      ));
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('混合端口已关闭，不可选池检测'), findsOneWidget);
      expect(find.textContaining('未按所选池实测'), findsOneWidget);
      expect(find.textContaining('混合端口关闭 · 直连实测，未作泄漏判定'), findsOneWidget);
      expect(find.text('所选池实测'), findsNothing);
      final InkWell selector = tester.widget<InkWell>(
          find.byKey(const ValueKey<String>('network-pool-selector')));
      expect(selector.onTap, isNull);
      await tester
          .tap(find.byKey(const ValueKey<String>('network-pool-selector')));
      await tester.pump();
      expect(find.text('AI'), findsNothing);
      expect(calls, 1);
    });

    testWidgets('拦截池：预计拦截 · 非泄漏，旧出口不残留', (tester) async {
      await tester.pumpWidget(card(
        fetcher: (NetworkProbeOption? selected) async =>
            selected?.poolId == 'pool-block'
                ? const NetworkSnapshot(
                    error: '出口 IP 检测失败：连接被拒绝',
                    baseline: DirectBaseline(ip: '198.51.100.7'),
                  )
                : okSnap('203.0.113.1', v6: '2001:db8::99'),
      ));
      await tester.pump();
      await tester.pump();
      expect(find.text('203.0.113.1'), findsOneWidget);
      await tester
          .tap(find.byKey(const ValueKey<String>('network-pool-selector')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('拦截池'));
      await tester.pumpAndSettle();
      expect(find.text('203.0.113.1'), findsNothing);
      expect(find.text('预计拦截 · 非泄漏'), findsOneWidget);
      expect(find.text('预计拦截'), findsNWidgets(2));
      expect(find.textContaining('无 IPv4 出口 · 非泄漏'), findsOneWidget);
      expect(find.textContaining('无 IPv6 出口 · 非泄漏'), findsOneWidget);
      expect(find.textContaining('疑似泄漏'), findsNothing);
    });
  });
}
