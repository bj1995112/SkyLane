/// Subscription update merge vs the 「自动加入新节点」 switch:
/// turning it off on an imported pool saves the checked set
/// with every dynamic condition cleared and includeAll false,
/// and the next update must not revive the provider's dynamic
/// membership — neither includeAll nor the incoming snapshot
/// nodeIds (every current node) may come back. Conditions kept
/// with the switch on survive the same way, a plain explicit
/// group still refreshes its member list, and a preset pool
/// with the switch off stays faithful through stash / clone.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/parsers.dart';
import 'package:skylane/core/presets.dart';

String _yaml({bool extraNode = false}) => '''
proxies:
  - name: HK 01
    type: trojan
    server: hk.example.com
    port: 443
    password: pw
  - name: JP 01
    type: trojan
    server: jp.example.com
    port: 443
    password: pw
${extraNode ? '''
  - name: US 01
    type: trojan
    server: us.example.com
    port: 443
    password: pw
''' : ''}
proxy-groups:
  - name: AutoAll
    type: url-test
    include-all: true
  - name: Explicit
    type: select
    proxies: [HK 01, JP 01]
rules:
  - MATCH,AutoAll
''';

ImportOutcome _import(RoutingProfile? base, {bool extraNode = false}) =>
    applyImportMode(
      parseSubscription(_yaml(extraNode: extraNode)),
      ImportMode.nodesAndPools,
      presetProfile:
          base ?? RoutingProfile(id: 'p1', name: 'local', pools: <ExitPool>[]),
      sourceSubscriptionId: 'sub1',
    );

ExitPool _pool(ImportOutcome outcome, String name) =>
    outcome.profile.pools.firstWhere((ExitPool p) => p.name == name);

String _nodeId(ImportOutcome outcome, String name) =>
    outcome.nodes.firstWhere((ProxyNode n) => n.name == name).id;

/// The stored profile after the user edits [pool] in the pool
/// editor: same profile, that one pool replaced by [edited].
RoutingProfile _withEdited(
    ImportOutcome outcome, ExitPool pool, ExitPool edited) {
  final RoutingProfile profile = outcome.profile.clone();
  final int i = profile.pools.indexWhere((ExitPool p) => p.id == pool.id);
  profile.pools[i] = edited;
  return profile;
}

void main() {
  test('first import: include-all group lands dynamic', () {
    final ImportOutcome outcome = _import(null);
    final ExitPool pool = _pool(outcome, 'AutoAll');
    expect(pool.includeAll, isTrue);
    expect(pool.hasDynamicMembership, isTrue);
    expect(pool.sourceSubscriptionId, 'sub1');
  });

  test(
      'switch off: update revives neither includeAll nor the '
      'full snapshot; checked set and no-auto-join survive', () {
    final ImportOutcome first = _import(null);
    final ExitPool imported = _pool(first, 'AutoAll');
    final String hk = _nodeId(first, 'HK 01');
    // Editor save with 「自动加入新节点」 off: checked set
    // only, conditions cleared, includeAll false.
    final ExitPool edited = imported.copyWith(
      nodeIds: <String>[hk],
      regionFilter: const <String>[],
      excludedNodeIds: const <String>[],
      sourceSubscriptionIds: const <String>[],
      protocolFilter: const <String>[],
      nameKeywords: const <String>[],
      nameExcludeKeywords: const <String>[],
      clearExcludeMultiplierAbove: true,
      includeAll: false,
    );
    // Update: provider still sends include-all, plus a new node.
    final ImportOutcome updated =
        _import(_withEdited(first, imported, edited), extraNode: true);
    final ExitPool pool = _pool(updated, 'AutoAll');
    expect(pool.id, imported.id);
    expect(pool.includeAll, isFalse);
    expect(pool.hasDynamicMembership, isFalse);
    expect(pool.nodeIds, <String>[hk]);
    final ProxyNode us =
        updated.nodes.firstWhere((ProxyNode n) => n.name == 'US 01');
    expect(pool.nodeIds, isNot(contains(us.id)));
    expect(poolDynamicMatches(pool, us), isFalse);
  });

  test(
      'switch on with conditions: update keeps the conditions '
      'and writes no snapshot over them', () {
    final ImportOutcome first = _import(null);
    final ExitPool imported = _pool(first, 'AutoAll');
    // Dynamic save: conditions only, no explicit picks.
    final ExitPool edited = imported.copyWith(
      nodeIds: const <String>[],
      nameKeywords: const <String>['HK'],
      includeAll: false,
    );
    final ImportOutcome updated =
        _import(_withEdited(first, imported, edited), extraNode: true);
    final ExitPool pool = _pool(updated, 'AutoAll');
    expect(pool.includeAll, isFalse);
    expect(pool.nameKeywords, <String>['HK']);
    expect(pool.nodeIds, isEmpty);
    ProxyNode byName(String name) =>
        updated.nodes.firstWhere((ProxyNode n) => n.name == name);
    expect(poolDynamicMatches(pool, byName('HK 01')), isTrue);
    expect(poolDynamicMatches(pool, byName('JP 01')), isFalse);
    expect(poolDynamicMatches(pool, byName('US 01')), isFalse);
  });

  test(
      'region-only condition: incoming includeAll does not '
      'widen it back to every node', () {
    final ImportOutcome first = _import(null);
    final ExitPool imported = _pool(first, 'AutoAll');
    final ExitPool edited = imported.copyWith(
      nodeIds: const <String>[],
      regionFilter: const <String>['HK'],
      includeAll: false,
    );
    final ImportOutcome updated =
        _import(_withEdited(first, imported, edited), extraNode: true);
    final ExitPool pool = _pool(updated, 'AutoAll');
    expect(pool.includeAll, isFalse);
    expect(pool.regionFilter, <String>['HK']);
    expect(pool.nodeIds, isEmpty);
  });

  test('untouched include-all pool stays dynamic across update', () {
    final ImportOutcome first = _import(null);
    final ImportOutcome updated = _import(first.profile, extraNode: true);
    final ExitPool pool = _pool(updated, 'AutoAll');
    expect(pool.includeAll, isTrue);
    expect(pool.hasDynamicMembership, isTrue);
  });

  test(
      'explicit group: provider member list still refreshes '
      'a manual pool', () {
    final ImportOutcome first = _import(null);
    final ExitPool imported = _pool(first, 'Explicit');
    final String hk = _nodeId(first, 'HK 01');
    final String jp = _nodeId(first, 'JP 01');
    expect(imported.nodeIds, containsAll(<String>[hk, jp]));
    // Manual checked subset of a plain explicit group: the
    // group carries no dynamic definition to revive, so the
    // update refreshes membership from the provider as before.
    final ExitPool edited = imported.copyWith(nodeIds: <String>[hk]);
    final ImportOutcome updated =
        _import(_withEdited(first, imported, edited), extraNode: true);
    final ExitPool pool = _pool(updated, 'Explicit');
    expect(pool.includeAll, isFalse);
    expect(pool.hasDynamicMembership, isFalse);
    expect(pool.nodeIds, containsAll(<String>[hk, jp]));
  });

  group('preset pool with the switch off: stash / clone fidelity', () {
    // AI池 preset is includeAll; the user turned 自动加入 off
    // and kept one checked node, conditions cleared.
    final ExitPool preset = ExitPool(
      id: kAiPoolId,
      name: 'AI池',
      nodeIds: const <String>['n1'],
      includeAll: false,
    );

    test('counts as customized, so scene switches stash it', () {
      expect(isCustomizedBuiltinPool(preset), isTrue);
      // Even with nothing checked, includeAll off alone is an
      // edit versus the pristine preset.
      expect(
        isCustomizedBuiltinPool(
            ExitPool(id: kAiPoolId, name: 'AI池', includeAll: false)),
        isTrue,
      );
    });

    test('stash keeps the off state verbatim', () {
      final RoutingProfile profile = RoutingProfile(
        id: 'p1',
        name: 'local',
        pools: <ExitPool>[preset],
      );
      final RoutingProfile stashed = stashUnreferencedTemplatePools(profile);
      final ExitPool? kept = stashed.preservedBuiltinPools[kAiPoolId];
      expect(kept, isNotNull);
      expect(kept!.includeAll, isFalse);
      expect(kept.hasDynamicMembership, isFalse);
      expect(kept.nodeIds, <String>['n1']);
    });

    test('clone paths keep the off state verbatim', () {
      final ExitPool inherited =
          inheritPoolMembership(preset, id: kGamePoolId, name: '游戏池');
      expect(inherited.includeAll, isFalse);
      expect(inherited.hasDynamicMembership, isFalse);
      expect(inherited.nodeIds, <String>['n1']);

      final ExitPool renamed = preset.copyWithIdentity(name: 'AI池改');
      expect(renamed.includeAll, isFalse);
      expect(renamed.nodeIds, <String>['n1']);

      // Clone round-trips through JSON; load-time convergence
      // stashes the unreferenced template, off state intact.
      final RoutingProfile cloned = RoutingProfile(
        id: 'p1',
        name: 'local',
        pools: <ExitPool>[preset],
      ).clone();
      final ExitPool roundTripped = cloned.poolOrPreservedById(kAiPoolId)!;
      expect(roundTripped.includeAll, isFalse);
      expect(roundTripped.hasDynamicMembership, isFalse);
      expect(roundTripped.nodeIds, <String>['n1']);
    });
  });
}
