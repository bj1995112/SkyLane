import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/home_cards.dart';

ExitPool pool(String id, String name) => ExitPool(id: id, name: name);

FlowPolicy rule(String id, String? poolId) => FlowPolicy(
      id: id,
      name: id,
      flowClass: FlowClass(id: 'c-$id', name: id),
      poolId: poolId,
      sharedExit: poolId != null,
    );

void main() {
  test('otherRoutes defaults below exit, above network', () {
    final List<String> ids = HomeCards.defaults;
    expect(ids.indexOf(HomeCards.otherRoutes),
        greaterThan(ids.indexOf(HomeCards.exit)));
    expect(ids.indexOf(HomeCards.otherRoutes),
        lessThan(ids.indexOf(HomeCards.network)));
    expect(HomeCards.all, contains(HomeCards.otherRoutes));
  });

  test('connection E F G styles round trip', () {
    for (final HomeCardCollapsedStyle s in <HomeCardCollapsedStyle>[
      HomeCardCollapsedStyle.connectionE,
      HomeCardCollapsedStyle.connectionF,
      HomeCardCollapsedStyle.connectionG,
    ]) {
      expect(HomeCardCollapsedStyle.fromName(s.name), s);
      expect(s.isConnectionStyle, isTrue);
    }
    expect(
        HomeCardCollapsedStyle.fromName('tiles'), HomeCardCollapsedStyle.tiles);
    expect(
        HomeCardCollapsedStyle.fromName('bogus'), HomeCardCollapsedStyle.line);
  });

  group('shared pool residue', () {
    RoutingProfile profile({
      required List<ExitPool> pools,
      required List<FlowPolicy> policies,
      String? finalPoolId,
    }) =>
        RoutingProfile(
          id: 'p',
          name: 'p',
          pools: pools,
          policies: policies,
          finalPoolId: finalPoolId,
        );

    test('peeling the last rule auto-deletes the original shared pool', () {
      final RoutingProfile before = profile(
        pools: <ExitPool>[pool('shared', 'AI 服务')],
        policies: <FlowPolicy>[rule('r1', 'shared')],
      );
      final RoutingProfile after = profile(
        pools: <ExitPool>[pool('shared', 'AI 服务')],
        policies: <FlowPolicy>[rule('r1', 'dedicated-r1')],
      );
      expect(after.prunePoolsBecameUnused(before).pools, isEmpty);
    });

    test('shared pool stays while another rule still uses it', () {
      final RoutingProfile before = profile(
        pools: <ExitPool>[pool('shared', '共用池')],
        policies: <FlowPolicy>[rule('r1', 'shared'), rule('r2', 'shared')],
      );
      final RoutingProfile after = profile(
        pools: <ExitPool>[pool('shared', '共用池')],
        policies: <FlowPolicy>[
          rule('r1', 'dedicated-r1'),
          rule('r2', 'shared')
        ],
      );
      expect(after.prunePoolsBecameUnused(before).pools, hasLength(1));
      expect(after.isUnusedPool(after.pools.single), isFalse);
    });

    test('fallback pool is exempt even at zero references', () {
      final RoutingProfile p = profile(
        pools: <ExitPool>[pool(kReservedFallbackPoolId, '兜底池')],
        policies: const <FlowPolicy>[],
      );
      expect(p.unusedPools, isEmpty);
      expect(p.withoutUnusedPools().pools, hasLength(1));
      expect(p.isPoolNotCompiled(p.pools.single), isFalse);
    });

    test('stock unused pool is marked, inactive and deletable in bulk', () {
      final RoutingProfile p = profile(
        pools: <ExitPool>[
          pool(kReservedFallbackPoolId, '兜底池'),
          pool('orphan', 'AI 服务'),
        ],
        policies: const <FlowPolicy>[],
        finalPoolId: kReservedFallbackPoolId,
      );
      expect(p.unusedPools.map((ExitPool e) => e.id), <String>['orphan']);
      expect(p.isPoolNotCompiled(p.pools.last), isTrue);
      expect(p.withoutUnusedPools().pools.map((ExitPool e) => e.id),
          <String>[kReservedFallbackPoolId]);
      // Already-unused in `before` is stock: an unrelated edit
      // must not auto-delete it.
      expect(p.prunePoolsBecameUnused(p).pools, hasLength(2));
    });

    test('final exit reference keeps a shared pool used', () {
      final RoutingProfile p = profile(
        pools: <ExitPool>[pool('shared', '共用池')],
        policies: const <FlowPolicy>[],
        finalPoolId: 'shared',
      );
      expect(p.poolReferenceCount('shared'), 1);
      expect(p.unusedPools, isEmpty);
    });
  });
}
