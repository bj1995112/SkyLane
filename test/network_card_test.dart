import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/l10n.dart';
import 'package:skylane/data/exit_detail_risk.dart';
import 'package:skylane/data/exit_probe_cache.dart';
import 'package:skylane/data/exit_risk.dart';
import 'package:skylane/data/home_cards.dart';
import 'package:skylane/data/network_info.dart';
import 'package:skylane/ui/widgets/network_card.dart';

/// 三源机房报告：纯净度 85（机房扣分 -15），VPN/代理/Tor 未检出。
ExitRiskReport fakeRiskReport(String ip) {
  ExitRiskSourceAnswer answer(String id, String label) => ExitRiskSourceAnswer(
        sourceId: id,
        sourceLabel: label,
        signals: const <ExitRiskSignal, bool?>{
          ExitRiskSignal.tor: false,
          ExitRiskSignal.vpn: false,
          ExitRiskSignal.proxy: false,
          ExitRiskSignal.relay: false,
          ExitRiskSignal.datacenter: true,
          ExitRiskSignal.mobile: false,
          ExitRiskSignal.abuser: false,
          ExitRiskSignal.crawler: false,
        },
        typeLabel: 'hosting',
        operatorName: 'Example Telecom',
        asnLabel: 'AS64500',
        countryLabel: 'Japan',
        providerScore: id == 'ipquery' ? 0 : null,
        providerScoreLabel: id == 'ipquery' ? 'ipquery 风险分' : null,
      );
  final List<ExitRiskSourceAnswer> sources = <ExitRiskSourceAnswer>[
    answer('ipquery', 'ipquery.io'),
    answer('iplocate', 'iplocate.io'),
    answer('proxycheck', 'proxycheck.io'),
  ];
  return ExitRiskReport(
    ip: ip,
    sources: sources,
    votes: voteSignals(sources),
    deductions: const <ExitRiskDeduction>[
      ExitRiskDeduction(label: '机房/托管', points: -15, detail: '3/3 家检出'),
    ],
    fetchedAt: DateTime(2026, 12, 31, 12, 0, 0),
    score: 85,
    configuredSourceIds: const <String>['ipquery', 'iplocate', 'proxycheck'],
  );
}

void main() {
  // 出口保留缓存是进程级的：每例清空，避免上一例快照串扰。
  setUp(ExitProbeSnapshotCache.clear);

  test('network card is in library and default layout after other routes', () {
    expect(HomeCards.all, contains(HomeCards.network));
    final List<String> d = HomeCards.defaults;
    expect(d.indexOf(HomeCards.network), d.indexOf(HomeCards.otherRoutes) + 1);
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

  testWidgets('gradient card: purity ring, tags, dual-stack rows',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: NetworkCard(
              connected: true,
              fetcher: (_) async => NetworkSnapshot(
                fetchedAt: DateTime(2026, 12, 31, 12, 0, 0),
                exit: const ExitIpDetail(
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
              riskReportFetcher: (String ip, {bool force = false}) async =>
                  fakeRiskReport(ip),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(find.text('网络出口'), findsOneWidget);
    // 定版 A+B hero：圆环分数、地区/ASN、机房扣分与 3源标签、
    // VPN/代理/Tor 命中、来源状态、更新+保留时长。
    expect(find.byKey(const ValueKey<String>('network-card-gradient')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('network-purity-ring')),
        findsOneWidget);
    expect(find.text('85'), findsOneWidget);
    expect(find.text('纯净度'), findsOneWidget);
    expect(find.textContaining('AS2516 · KDDI'), findsOneWidget);
    expect(find.textContaining('机房扣分 -15'), findsOneWidget);
    expect(find.textContaining('3源 · 3/3 查到'), findsOneWidget);
    expect(find.textContaining('VPN 未检出 0/3'), findsOneWidget);
    expect(find.textContaining('代理 未检出 0/3'), findsOneWidget);
    expect(find.textContaining('Tor 未检出 0/3'), findsOneWidget);
    expect(find.textContaining('ipquery.io ✓'), findsOneWidget);
    expect(find.textContaining('更新于 12:00:00 · 保留 1 小时'), findsOneWidget);
    expect(find.text('IPv4'), findsOneWidget);
    expect(find.text('1.2.3.4'), findsOneWidget);
    expect(find.textContaining('日本 · 东京 · KDDI · AS2516'), findsOneWidget);
    expect(find.text('IPv6'), findsOneWidget);
    expect(find.text('无 IPv6 出口'), findsOneWidget);
    // Local IP / EDNS resolver stay off the home card.
    expect(find.text('展开详情'), findsNothing);
    expect(find.textContaining('192.168.1.5'), findsNothing);
    expect(find.textContaining('8.8.8.8'), findsNothing);
    expect(find.textContaining('节点解析器'), findsNothing);
  });

  testWidgets('English UI keeps exit region in English', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: SkyL10n(
          language: SkyLanguage.english,
          child: Scaffold(
            body: SingleChildScrollView(
              child: NetworkCard(
                connected: true,
                fetcher: (_) async => const NetworkSnapshot(
                  exit: ExitIpDetail(
                    ip: '203.0.113.9',
                    country: 'Japan',
                    countryCode: 'JP',
                    region: 'Osaka',
                    city: 'Osaka',
                    isp: 'Example Telecom',
                    asn: 'AS64500',
                  ),
                  ipv6Exit: '2001:db8::9',
                  ipv6ExitDetail: ExitIpDetail(
                    ip: '2001:db8::9',
                    country: 'Netherlands',
                    countryCode: 'NL',
                    city: 'Amsterdam',
                    isp: 'Example Telecom',
                    asn: 'AS64500',
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('Japan · Osaka · Example Telecom · AS64500'),
        findsOneWidget);
    expect(find.textContaining('Netherlands · Amsterdam'), findsOneWidget);
    expect(find.textContaining('日本'), findsNothing);
    expect(find.textContaining('荷兰'), findsNothing);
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

  testWidgets(
      '设为默认出口 swaps the pool behind 默认出口: re-measures and '
      'never keeps the old pool exit under the new name', (tester) async {
    final List<String?> measuredPools = <String?>[];
    bool failNext = false;
    Widget card({required bool streamIsDefault}) => MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: NetworkCard(
              connected: true,
              proxyPort: 7890,
              refreshKey: streamIsDefault ? 'pool-stream' : 'pool-proxy',
              pools: <NetworkProbeOption>[
                NetworkProbeOption(
                  name: streamIsDefault ? '默认出口 · 流媒体池' : '默认出口 · Proxy',
                  poolId: streamIsDefault ? 'pool-stream' : 'pool-proxy',
                  isDefault: true,
                ),
                NetworkProbeOption(
                  name: streamIsDefault ? 'Proxy' : '流媒体池',
                  poolId: streamIsDefault ? 'pool-proxy' : 'pool-stream',
                ),
              ],
              fetcher: (NetworkProbeOption? selected) async {
                measuredPools.add(selected?.poolId);
                if (failNext) {
                  return const NetworkSnapshot(error: '探针失败');
                }
                return NetworkSnapshot(
                  exit: ExitIpDetail(
                    ip: selected?.poolId == 'pool-stream'
                        ? '10.0.0.2'
                        : '10.0.0.1',
                    source: 'test',
                  ),
                );
              },
            ),
          ),
        );
    await tester.pumpWidget(card(streamIsDefault: false));
    await tester.pump();
    await tester.pump();
    expect(find.text('默认出口 · Proxy'), findsOneWidget);
    expect(find.text('10.0.0.1'), findsOneWidget);

    // Default exit moves to 流媒体池 and that round fails: the
    // selector follows the new default pool, measurement is
    // re-issued for it, and Proxy's exit is cleared rather
    // than shown under 流媒体池's name.
    failNext = true;
    await tester.pumpWidget(card(streamIsDefault: true));
    await tester.pump();
    await tester.pump();
    expect(find.text('默认出口 · 流媒体池'), findsOneWidget);
    expect(measuredPools.last, 'pool-stream');
    expect(find.text('10.0.0.1'), findsNothing);
    // Flush the delayed hot-reload retest.
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    await tester.pump();
    expect(find.text('10.0.0.1'), findsNothing);
  });

  test('ipVersion labels v4 / v6, unparseable stays unlabelled', () {
    expect(const ExitIpDetail(ip: '1.2.3.4').ipVersion, 'IPv4');
    expect(const ExitIpDetail(ip: '2001:db8::1').ipVersion, 'IPv6');
    expect(const ExitIpDetail(ip: 'not-an-ip').ipVersion, isNull);
  });

  // Per-pool exits are listed once, on the 默认出口 card's route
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
    // No baseline in this snapshot: honest unknown, not a pass
    // (hero tag + footer line).
    expect(find.textContaining('无法判定'), findsWidgets);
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
    // Failure is explicit with one retry on the row (hero says
    // 未知地区）; geo per-source ledger stays in the detail sheet.
    expect(find.textContaining('地区查询失败'), findsOneWidget);
    expect(find.text('未知地区'), findsOneWidget);
    expect(find.textContaining('无法判定'), findsWidgets);
    expect(find.text('刷新'), findsOneWidget);
    expect(find.textContaining('ipwho.is：HTTP 429'), findsNothing);
    expect(find.textContaining('freeipapi.com：超时'), findsNothing);
    await tester.tap(find.text('刷新'));
    await tester.pump();
    await tester.pump();
    expect(calls, 2);
    expect(find.textContaining('日本 · 东京'), findsNWidgets(2));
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
    expect(find.textContaining('日本 · 东京'), findsNWidgets(2));
    await tester
        .tap(find.byKey(const ValueKey<String>('network-refresh-capsule')));
    await tester.pump();
    await tester.pump();
    expect(calls, 2);
    expect(find.textContaining('日本 · 东京'), findsNWidgets(2));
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
                riskReportFetcher: (String ip, {bool force = false}) async =>
                    fakeRiskReport(ip),
              ),
            ),
          ),
        );

    NetworkSnapshot okSnap(String ip, {String? v6}) => NetworkSnapshot(
          exit: ExitIpDetail(ip: ip, country: 'Japan', city: 'Tokyo'),
          ipv6Exit: v6,
          // IPv6 region queried for its own address: deliberately
          // different from the IPv4 Japan/Tokyo so a borrowed
          // region would fail these tests.
          ipv6ExitDetail: v6 == null
              ? null
              : ExitIpDetail(
                  ip: v6,
                  country: 'Netherlands',
                  city: 'Amsterdam',
                  isp: 'Example Telecom',
                  asn: 'AS64500',
                  source: 'geojs.io',
                ),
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
      // Hero 地区 + IPv4 行地区各一份。
      expect(find.textContaining('日本 · 东京'), findsNWidgets(2));
      expect(find.text('IPv6'), findsOneWidget);
      expect(find.textContaining('2001:db8::99'), findsOneWidget);
      // IPv6 row shows its own queried region, not 地区未查询
      // and not the IPv4 exit's Japan/Tokyo.
      expect(find.textContaining('地区未查询'), findsNothing);
      expect(
          find.textContaining('荷兰 · 阿姆斯特丹 · Example Telecom'), findsOneWidget);
      expect(find.text('展开详情'), findsNothing);
      // 定版标签：未见泄漏迹象 + 本池当前节点常驻 hero。
      expect(find.textContaining('未见泄漏迹象'), findsOneWidget);
      expect(find.textContaining('本池当前节点 HK 01（内核当前选择）'), findsOneWidget);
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
                  riskReportFetcher: (String ip, {bool force = false}) async =>
                      fakeRiskReport(ip),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey<String>('network-purity-ring')),
          findsOneWidget);
      expect(find.textContaining('机房扣分 -15'), findsOneWidget);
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

    testWidgets('IPv6 地区查询失败：诚实提示+重试，不借 IPv4 地区', (tester) async {
      await tester.pumpWidget(card(
        fetcher: (_) async => const NetworkSnapshot(
          exit:
              ExitIpDetail(ip: '203.0.113.1', country: 'Japan', city: 'Tokyo'),
          ipv6Exit: '2001:db8::99',
          ipv6ExitDetail:
              ExitIpDetail(ip: '2001:db8::99', source: 'api6.ipify.org'),
          baseline: DirectBaseline(
            ip: '198.51.100.7',
            ipv6: '2001:db8::7',
            dnsResolver: '192.168.1.1',
          ),
        ),
      ));
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('2001:db8::99'), findsOneWidget);
      expect(find.textContaining('地区查询失败，可刷新重试'), findsOneWidget);
      expect(find.textContaining('地区未查询'), findsNothing);
      // 日本/东京只在 hero + IPv4 行，不借给 IPv6 行。
      expect(find.textContaining('日本 · 东京'), findsNWidgets(2));
      expect(find.text('刷新'), findsOneWidget);
    });

    testWidgets('无 IPv6 detail 的旧快照仍诚实显示地区未查询', (tester) async {
      await tester.pumpWidget(card(
        fetcher: (_) async => const NetworkSnapshot(
          exit:
              ExitIpDetail(ip: '203.0.113.1', country: 'Japan', city: 'Tokyo'),
          ipv6Exit: '2001:db8::99',
          baseline: DirectBaseline(
            ip: '198.51.100.7',
            ipv6: '2001:db8::7',
            dnsResolver: '192.168.1.1',
          ),
        ),
      ));
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('地区未查询'), findsOneWidget);
      expect(find.textContaining('日本 · 东京'), findsNWidgets(2));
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
      await tester
          .tap(find.byKey(const ValueKey<String>('network-refresh-capsule')));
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
      // 旧池纯净度分数不挂到新池名下。
      expect(find.text('85'), findsNothing);
      expect(find.textContaining('机房扣分'), findsNothing);
      expect(find.textContaining('无法判定'), findsWidgets);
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
      expect(find.text('预计拦截 · 非泄漏'), findsNWidgets(2));
      expect(find.text('预计拦截'), findsNWidgets(2));
      expect(find.textContaining('无 IPv4 出口 · 非泄漏'), findsOneWidget);
      expect(find.textContaining('无 IPv6 出口 · 非泄漏'), findsOneWidget);
      expect(find.textContaining('疑似泄漏'), findsNothing);
    });
  });
  group('网络出口详情底部抽屉', () {
    const List<NetworkProbeOption> detailPools = <NetworkProbeOption>[
      NetworkProbeOption(
        name: '默认出口 · Proxy',
        poolId: 'pool-proxy',
        nodeLabel: 'HK 01',
        basisLabel: '内核当前选择',
        isDefault: true,
      ),
    ];

    NetworkSnapshot dualSnap() => NetworkSnapshot(
          exit: ExitIpDetail(
            ip: '203.0.113.1',
            country: 'Japan',
            countryCode: 'JP',
            region: 'Osaka',
            city: 'Osaka',
            isp: 'Example Telecom',
            asn: 'AS64500',
            timezone: 'Asia/Tokyo',
            source: 'geojs.io',
            geoFetchedAt: DateTime(2026, 12, 30, 1, 2, 3),
          ),
          ipv6Exit: '2001:db8::99',
          ipv6ExitDetail: const ExitIpDetail(
            ip: '2001:db8::99',
            country: 'Netherlands',
            countryCode: 'NL',
            region: 'North Holland',
            city: 'Amsterdam',
            isp: 'Example Telecom',
            asn: 'AS64500',
            timezone: 'Europe/Amsterdam',
            source: 'geojs.io',
          ),
          dnsResolver: '8.8.8.8',
          baseline: const DirectBaseline(
            ip: '198.51.100.7',
            ipv6: '2001:db8::7',
            dnsResolver: '192.168.1.1',
          ),
          fetchedAt: DateTime(2026, 12, 30, 1, 2, 3),
        );

    Widget detailCard({
      required List<String> riskCalls,
      required List<String> hostCalls,
      NetworkSnapshot? snap,
      ExitRiskReport Function(String ip)? risk,
      ExitHostnameDetail Function(String ip)? host,
    }) =>
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: NetworkCard(
                connected: true,
                proxyPort: 7890,
                pools: detailPools,
                fetcher: (_) async => snap ?? dualSnap(),
                riskReportFetcher: (String ip, {bool force = false}) async {
                  riskCalls.add(ip);
                  return risk?.call(ip) ?? fakeRiskReport(ip);
                },
                hostnameFetcher: (String ip) async {
                  hostCalls.add(ip);
                  return host?.call(ip) ??
                      ExitHostnameDetail(
                        ip: ip,
                        hostname: 'host.example.net',
                        fetchedAt: DateTime(2026, 12, 30, 1, 3),
                      );
                },
              ),
            ),
          ),
        );

    String? clipboard;
    void mockClipboard(WidgetTester tester) {
      clipboard = null;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (MethodCall call) async {
          if (call.method == 'Clipboard.setData') {
            clipboard = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null));
    }

    testWidgets('点行开抽屉、切栈才查另一栈、复制按钮不丢', (tester) async {
      mockClipboard(tester);
      final List<String> riskCalls = <String>[];
      final List<String> hostCalls = <String>[];
      await tester
          .pumpWidget(detailCard(riskCalls: riskCalls, hostCalls: hostCalls));
      await tester.pump();
      await tester.pump();
      await tester.pump();
      // Card hero queries the main-exit report once; hostname
      // stays manual-open only.
      expect(riskCalls, <String>['203.0.113.1']);
      expect(hostCalls, isEmpty);

      // Row copy button copies without opening the sheet.
      await tester
          .tap(find.byKey(const ValueKey<String>('network-exit-copy-ipv4')));
      await tester.pump();
      expect(clipboard, '203.0.113.1');
      expect(find.text('网络出口详情'), findsNothing);
      // Let the snackbar expire so it cannot cover later taps.
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();

      // Row body opens the sheet on the tapped (IPv4) stack.
      await tester
          .tap(find.byKey(const ValueKey<String>('network-exit-row-ipv4')));
      await tester.pumpAndSettle();
      expect(find.text('网络出口详情'), findsOneWidget);
      // Opening on the main stack reuses the card report.
      expect(riskCalls, <String>['203.0.113.1']);
      expect(hostCalls, <String>['203.0.113.1']);
      // 浅色三卡：出口信息 / 风险与纯净度 / 泄漏判定。
      expect(find.byKey(const ValueKey<String>('exit-detail-card-exit')),
          findsOneWidget);
      expect(find.byKey(const ValueKey<String>('exit-detail-card-risk')),
          findsOneWidget);
      expect(find.byKey(const ValueKey<String>('exit-detail-card-leak')),
          findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.textContaining('日本（JP）'), findsOneWidget);
      expect(find.textContaining('Osaka（大阪）'), findsWidgets);
      expect(find.text('AS64500'), findsWidgets);
      expect(find.text('Example Telecom'), findsOneWidget);
      expect(find.text('Asia/Tokyo'), findsOneWidget);
      expect(find.text('host.example.net'), findsOneWidget);
      expect(find.text('默认出口 · Proxy'), findsWidgets);
      expect(find.text('HK 01'), findsOneWidget);
      expect(find.text('内核当前选择'), findsOneWidget);
      expect(find.textContaining('未见泄漏迹象'), findsWidgets);
      expect(find.textContaining('geojs.io'), findsWidgets);
      expect(find.text('2026-12-30 01:02:03'), findsOneWidget);
      // Risk card: purity bar + all-field sections; false =
      // 未检出 (never 否）, no blacklist row invented, key
      // fields present as rows awaiting ipapi.
      expect(find.textContaining('风险较低 · 纯净度参考分'), findsOneWidget);
      expect(find.textContaining('类型：机房/托管'), findsOneWidget);
      expect(find.textContaining('未检出不等于干净/住宅'), findsOneWidget);
      expect(find.textContaining('匿名与代理'), findsOneWidget);
      expect(find.textContaining('VPN 服务商'), findsWidgets);
      expect(find.textContaining('滥用分'), findsWidgets);
      expect(find.textContaining('纯净度扣分明细'), findsOneWidget);
      expect(find.textContaining('填 ipapi.is 免费 key 后自动加入'), findsOneWidget);
      expect(find.textContaining('未检出'), findsWidgets);
      expect(find.text('否'), findsNothing);
      expect(find.textContaining('黑名单'), findsNothing);

      // Sheet IP copy.
      clipboard = null;
      await tester
          .tap(find.byKey(const ValueKey<String>('exit-detail-copy-ip')));
      await tester.pump();
      expect(clipboard, '203.0.113.1');
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();

      // Switching stack queries the other stack, with its own region.
      await tester
          .tap(find.byKey(const ValueKey<String>('exit-detail-switch-ipv6')));
      await tester.pumpAndSettle();
      expect(riskCalls, <String>['203.0.113.1', '2001:db8::99']);
      expect(hostCalls, <String>['203.0.113.1', '2001:db8::99']);
      expect(find.textContaining('荷兰（NL）'), findsOneWidget);
      expect(find.textContaining('Amsterdam（阿姆斯特丹）'), findsOneWidget);
      expect(find.textContaining('North Holland（北荷兰）'), findsOneWidget);

      // Switching back does not re-query.
      await tester
          .tap(find.byKey(const ValueKey<String>('exit-detail-switch-ipv4')));
      await tester.pumpAndSettle();
      expect(riskCalls, hasLength(2));
      expect(hostCalls, hasLength(2));
      expect(find.textContaining('日本（JP）'), findsOneWidget);
    });

    testWidgets('详情未知诚实：无地区/风险失败/无 PTR/无 IPv6 不编造', (tester) async {
      final List<String> riskCalls = <String>[];
      final List<String> hostCalls = <String>[];
      await tester.pumpWidget(detailCard(
        riskCalls: riskCalls,
        hostCalls: hostCalls,
        snap: const NetworkSnapshot(
          exit: ExitIpDetail(ip: '203.0.113.1', source: 'api.ipify.org'),
          baseline: DirectBaseline(ip: '198.51.100.7'),
        ),
        risk: (String ip) {
          final List<ExitRiskSourceAnswer> sources = <ExitRiskSourceAnswer>[
            for (final String id in kExitRiskDefaultSourceIds)
              ExitRiskSourceAnswer(
                sourceId: id,
                sourceLabel: id,
                errorKind: 'http',
                statusCode: 429,
              ),
          ];
          return ExitRiskReport(
            ip: ip,
            sources: sources,
            votes: voteSignals(sources),
            deductions: const <ExitRiskDeduction>[],
            fetchedAt: DateTime(2026, 12, 30, 1, 3),
            scoreBlockedReason: '证据不足：0/3 家查到',
            configuredSourceIds: kExitRiskDefaultSourceIds,
          );
        },
        host: (String ip) => ExitHostnameDetail(ip: ip, noRecord: true),
      ));
      await tester.pump();
      await tester.pump();
      await tester
          .tap(find.byKey(const ValueKey<String>('network-exit-row-ipv4')));
      await tester.pumpAndSettle();
      expect(find.text('未知'), findsWidgets);
      expect(find.textContaining('未知（无 PTR 记录）'), findsOneWidget);
      // 三家全失败：不给分 + 每家状态明示，不编造类型。
      expect(find.textContaining('证据不足，不给分'), findsOneWidget);
      expect(find.textContaining('暂时没查到（http 429）'), findsWidgets);
      expect(find.textContaining('黑名单'), findsNothing);
      expect(find.textContaining('类型：暂时没查到'), findsOneWidget);

      await tester
          .tap(find.byKey(const ValueKey<String>('exit-detail-switch-ipv6')));
      await tester.pumpAndSettle();
      expect(find.textContaining('无 IPv6 出口'), findsWidgets);
      expect(find.textContaining('未知（无 IPv6 出口，未查询）'), findsWidgets);
      // No IPv6 IP means no risk/hostname query for that stack.
      expect(riskCalls, <String>['203.0.113.1']);
      expect(hostCalls, <String>['203.0.113.1']);
    });

    testWidgets('English sheet: English country + code, not detected',
        (tester) async {
      final List<String> riskCalls = <String>[];
      final List<String> hostCalls = <String>[];
      await tester.pumpWidget(SkyL10n(
        language: SkyLanguage.english,
        child: detailCard(riskCalls: riskCalls, hostCalls: hostCalls),
      ));
      await tester.pump();
      await tester.pump();
      await tester
          .tap(find.byKey(const ValueKey<String>('network-exit-row-ipv4')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Japan（JP）'), findsOneWidget);
      expect(find.textContaining('日本'), findsNothing);
      expect(find.text('Osaka'), findsWidgets);
      expect(find.textContaining('not detected'), findsWidgets);
      expect(find.textContaining('does not mean clean'), findsOneWidget);
    });

    testWidgets('抽屉 320px + 2x 字号可滚动无溢出、触控≥44', (tester) async {
      tester.view.physicalSize = const Size(640, 1280);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.reset);
      final List<String> riskCalls = <String>[];
      final List<String> hostCalls = <String>[];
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
                  pools: detailPools,
                  fetcher: (_) async => dualSnap(),
                  riskReportFetcher: (String ip, {bool force = false}) async {
                    riskCalls.add(ip);
                    return fakeRiskReport(ip);
                  },
                  hostnameFetcher: (String ip) async {
                    hostCalls.add(ip);
                    return ExitHostnameDetail(
                        ip: ip, hostname: 'host.example.net');
                  },
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.ensureVisible(
          find.byKey(const ValueKey<String>('network-exit-row-ipv6')));
      await tester.pumpAndSettle();
      await tester
          .tap(find.byKey(const ValueKey<String>('network-exit-row-ipv6')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('网络出口详情'), findsOneWidget);
      expect(
        tester
            .getSize(
                find.byKey(const ValueKey<String>('exit-detail-switch-ipv4')))
            .height,
        greaterThanOrEqualTo(44),
      );
      expect(
        tester
            .getSize(find.byKey(const ValueKey<String>('exit-detail-copy-ip')))
            .height,
        greaterThanOrEqualTo(44),
      );
      await tester.scrollUntilVisible(
        find.textContaining('纯净度扣分明细'),
        300,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('纯净度扣分明细'), findsOneWidget);
      expect(find.textContaining('数据源'), findsWidgets);
    });
  });
}
