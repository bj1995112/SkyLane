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
            fetcher: () async => const NetworkSnapshot(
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
              fetcher: fetcher,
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

  testWidgets('multi-pool exits listed with mode, node and usage',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: NetworkCard(
              connected: true,
              proxyPort: 7890,
              poolExits: const <PoolExitInfo>[
                PoolExitInfo(
                  poolName: 'Proxy',
                  modeLabel: '自动',
                  nodeLabel: '日本高速01',
                  basisLabel: '内核当前选择 · 日本 · VLESS',
                  usageLabel: '默认出口（未匹配流量）',
                  isFinal: true,
                ),
                PoolExitInfo(
                  poolName: 'AI',
                  modeLabel: '手动',
                  nodeLabel: '美国高速02',
                  basisLabel: '手动固定 · 美国 · Trojan',
                  usageLabel: 'AI 服务 · 含 2 个应用规则',
                ),
                PoolExitInfo(
                  poolName: '直连',
                  modeLabel: '直连',
                  nodeLabel: '本机网络直接出站',
                  basisLabel: '不经代理',
                  usageLabel: '国内直连',
                  isDirect: true,
                ),
              ],
              fetcher: () async => NetworkSnapshot(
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
    expect(find.textContaining('共 3 个在用出口'), findsOneWidget);
    expect(find.textContaining('检测域名所走路线'), findsOneWidget);
    expect(find.text('2001:db8::9'), findsOneWidget);
    expect(find.text('IPv6'), findsOneWidget);
    expect(find.textContaining('更新于 14:41:05'), findsOneWidget);
    expect(find.text('各池当前出口'), findsOneWidget);
    expect(find.text('Proxy'), findsOneWidget);
    expect(find.text('日本高速01'), findsOneWidget);
    expect(find.textContaining('内核当前选择'), findsOneWidget);
    expect(find.text('AI'), findsOneWidget);
    expect(find.text('美国高速02'), findsOneWidget);
    expect(find.textContaining('含 2 个应用规则'), findsOneWidget);
    expect(find.text('直连'), findsWidgets);
    expect(find.textContaining('只代表检测域名命中的路线'), findsOneWidget);
  });

  testWidgets('pool rows capped at six until expanded', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: NetworkCard(
              connected: true,
              poolExits: <PoolExitInfo>[
                for (int i = 1; i <= 8; i++)
                  PoolExitInfo(
                    poolName: '池$i',
                    modeLabel: '自动',
                    nodeLabel: '节点$i',
                  ),
              ],
              fetcher: () async => const NetworkSnapshot(
                exit: ExitIpDetail(ip: '1.2.3.4', source: 'test'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('池6'), findsOneWidget);
    expect(find.text('池7'), findsNothing);
    await tester.tap(find.text('展开全部 8 个出口'));
    await tester.pump();
    expect(find.text('池8'), findsOneWidget);
    expect(find.text('IPv4'), findsOneWidget);
  });
}
