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

  testWidgets('card renders exit detail and expands', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: NetworkCard(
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
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('1.2.3.4'), findsOneWidget);
    expect(find.textContaining('Japan'), findsOneWidget);
    expect(find.text('KDDI'), findsOneWidget);
    expect(find.text('AS2516'), findsOneWidget);
    expect(find.textContaining('192.168.1.5'), findsNothing);
    await tester.tap(find.text('展开详情'));
    await tester.pump();
    expect(find.textContaining('192.168.1.5'), findsOneWidget);
    expect(find.textContaining('8.8.8.8'), findsOneWidget);
    expect(find.text('未检测到'), findsOneWidget); // IPv6 honest empty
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
    expect(find.textContaining('按所选出口池实测'), findsOneWidget);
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

  testWidgets(
      'geo failure row offers retry, expanded lists source '
      'statuses, cached geo labelled with query time', (tester) async {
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
    // Failure is explicit with a retry, not a bare 未知地区.
    expect(find.text('地区查询失败，可重试'), findsOneWidget);
    expect(find.text('未知地区'), findsNothing);
    // Leak badge unknown (no baseline) also carries a retry.
    expect(find.textContaining('无法判定'), findsOneWidget);
    expect(find.text('重试'), findsNWidgets(2));
    await tester.tap(find.text('展开详情'));
    await tester.pump();
    expect(find.textContaining('ipwho.is：HTTP 429'), findsOneWidget);
    expect(find.textContaining('freeipapi.com：超时'), findsOneWidget);
    expect(find.textContaining('基线失败原因'), findsOneWidget);
    expect(
        find.textContaining('直连基线未测到（api.ipify.org：HTTP 429'), findsOneWidget);
    // Retry from the region row re-measures; cached geo is
    // labelled with its original query time.
    await tester.tap(find.text('重试').first);
    await tester.pump();
    await tester.pump();
    expect(calls, 2);
    expect(find.textContaining('Japan'), findsOneWidget);
    expect(find.textContaining('缓存地区，查询于 '), findsOneWidget);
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
}
