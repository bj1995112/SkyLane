import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';

ProxyNode _node(String id) => ProxyNode(
      id: id,
      name: id,
      protocol: ProxyProtocol.vless,
      server: 'example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
    );

FlowPolicy _policy(
  String id,
  String poolId, {
  SelectorType selector = SelectorType.auto,
  String? fallbackPoolId,
  bool fallbackDirect = false,
}) =>
    FlowPolicy(
      id: id,
      name: id,
      flowClass: FlowClass(
        id: 'c-$id',
        name: id,
        domainSuffixes: <String>['$id.example'],
      ),
      poolId: poolId,
      selectorType: selector,
      fallbackPoolId: fallbackPoolId,
      fallbackDirect: fallbackDirect,
    );

void main() {
  test('subscription auto-update due logic', () {
    final AppController c = AppController();
    final DateTime now = DateTime(2026, 12, 28, 12);
    Subscription sub(int hours, DateTime? last) => Subscription(
          id: 's$hours-$last',
          name: 's',
          url: 'https://example.com/sub',
          updateIntervalHours: hours,
          lastUpdatedAt: last,
        );
    expect(c.isAutoUpdateDue(sub(6, null), now: now), isTrue);
    expect(
        c.isAutoUpdateDue(sub(6, now.subtract(const Duration(hours: 7))),
            now: now),
        isTrue);
    expect(
        c.isAutoUpdateDue(sub(6, now.subtract(const Duration(hours: 1))),
            now: now),
        isFalse);
    expect(c.isAutoUpdateDue(sub(0, null), now: now), isFalse);
    c.dispose();
  });

  test('per-policy fallback when pool empty, global untouched', () {
    final RoutingProfile profile = RoutingProfile(
      id: 'p',
      name: 'p',
      pools: <ExitPool>[
        ExitPool(id: 'empty', name: 'EmptyPool'),
        ExitPool(id: 'good', name: 'GoodPool', nodeIds: <String>['n1']),
      ],
      policies: <FlowPolicy>[
        _policy('a', 'empty', fallbackDirect: true),
        _policy('b', 'empty', fallbackPoolId: 'good'),
      ],
      finalPoolId: 'good',
    );
    final Map<String, dynamic> config =
        compileConfig(profile, <ProxyNode>[_node('n1')]);
    final List<dynamic> rules =
        (config['route'] as Map<String, dynamic>)['rules'] as List<dynamic>;
    final Map<String, String> bySuffix = <String, String>{
      for (final dynamic r in rules)
        if (r is Map && r['domain_suffix'] is List)
          (r['domain_suffix'] as List).first.toString():
              r['outbound'].toString(),
    };
    expect(bySuffix['a.example'], 'direct');
    expect(bySuffix['b.example'], 'GoodPool');
    expect((config['route'] as Map)['final'], 'GoodPool');
  });

  test('policy selector isolation clones group, pool unchanged', () {
    final RoutingProfile profile = RoutingProfile(
      id: 'p',
      name: 'p',
      pools: <ExitPool>[
        ExitPool(
          id: 'pool',
          name: 'SharedPool',
          nodeIds: <String>['n1', 'n2'],
          selectorType: SelectorType.auto,
        ),
      ],
      policies: <FlowPolicy>[
        _policy('a', 'pool', selector: SelectorType.failover),
        _policy('b', 'pool'),
      ],
      finalPoolId: 'pool',
    );
    final Map<String, dynamic> config =
        compileConfig(profile, <ProxyNode>[_node('n1'), _node('n2')]);
    final List<dynamic> outbounds = config['outbounds'] as List<dynamic>;
    final List<dynamic> rules =
        (config['route'] as Map<String, dynamic>)['rules'] as List<dynamic>;
    String outboundOf(String suffix) => rules
        .whereType<Map>()
        .firstWhere((r) =>
            r['domain_suffix'] is List &&
            (r['domain_suffix'] as List).contains(suffix))['outbound']
        .toString();
    expect(outboundOf('b.example'), 'SharedPool');
    expect(outboundOf('a.example'), isNot('SharedPool'));
    final Map clone = outbounds
        .whereType<Map>()
        .firstWhere((o) => o['tag'] == outboundOf('a.example'));
    expect(clone['type'], 'urltest');
    expect(clone['interval'], '120s'); // failover check interval (recommended)
    expect(profile.pools.first.selectorType, SelectorType.auto);
  });
}
