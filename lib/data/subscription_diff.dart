/// Subscription update diff preview （订阅更新差异预览）.
///
/// Compares the nodes a subscription currently holds with the
/// nodes a fresh payload parsed to, using the same identity
/// rules the update commit uses to carry node ids over
/// ([nodeConfigIdentityKey] first, then name+protocol+endpoint):
///
///  * exact config match, same name — unchanged;
///  * exact config match, different name — renamed;
///  * same name+protocol+server+port, config differs — changed;
///  * unique same name+protocol (endpoint moved) — changed;
///  * anything else — added / removed.
///
/// Duplicates are matched one-to-one in order, mirroring the
/// no-de-dupe import rule: two identical nodes before and one
/// after is one unchanged + one removed, never a merge.
library;

import '../core/models.dart';
import 'subscription_service.dart' show nodeConfigIdentityKey;

/// One renamed / changed node pair for the preview list.
class SubscriptionNodeChange {
  const SubscriptionNodeChange({required this.before, required this.after});

  final ProxyNode before;
  final ProxyNode after;
}

class SubscriptionUpdateDiff {
  const SubscriptionUpdateDiff({
    required this.added,
    required this.removed,
    required this.renamed,
    required this.changed,
    required this.unchangedCount,
    required this.previousCount,
    required this.nextCount,
  });

  final List<ProxyNode> added;
  final List<ProxyNode> removed;
  final List<SubscriptionNodeChange> renamed;
  final List<SubscriptionNodeChange> changed;
  final int unchangedCount;
  final int previousCount;
  final int nextCount;

  bool get isEmpty =>
      added.isEmpty && removed.isEmpty && renamed.isEmpty && changed.isEmpty;

  /// One-line summary for dialogs / snackbars, e.g.
  /// `新增 3 · 移除 1 · 变更 2 · 重命名 1 · 不变 40`.
  String get summary {
    final List<String> parts = <String>[
      if (added.isNotEmpty) '新增 ${added.length}',
      if (removed.isNotEmpty) '移除 ${removed.length}',
      if (changed.isNotEmpty) '变更 ${changed.length}',
      if (renamed.isNotEmpty) '重命名 ${renamed.length}',
      '不变 $unchangedCount',
    ];
    return parts.join(' · ');
  }
}

SubscriptionUpdateDiff diffSubscriptionNodes(
  List<ProxyNode> previous,
  List<ProxyNode> next,
) {
  final List<ProxyNode> pool = List<ProxyNode>.of(previous);
  ProxyNode? take(bool Function(ProxyNode) test) {
    final int i = pool.indexWhere(test);
    return i < 0 ? null : pool.removeAt(i);
  }

  final List<ProxyNode> added = <ProxyNode>[];
  final List<SubscriptionNodeChange> renamed = <SubscriptionNodeChange>[];
  final List<SubscriptionNodeChange> changed = <SubscriptionNodeChange>[];
  int unchanged = 0;
  for (final ProxyNode node in next) {
    final String key = nodeConfigIdentityKey(node);
    final ProxyNode? exact =
        take((ProxyNode o) => nodeConfigIdentityKey(o) == key);
    if (exact != null) {
      if (exact.name == node.name) {
        unchanged++;
      } else {
        renamed.add(SubscriptionNodeChange(before: exact, after: node));
      }
      continue;
    }
    final ProxyNode? sameEndpoint = take(
          (ProxyNode o) =>
              o.name == node.name &&
              o.protocol == node.protocol &&
              o.server.toLowerCase() == node.server.toLowerCase() &&
              o.port == node.port,
        ) ??
        // Endpoint moved: a unique name+protocol match is the
        // same node with a new server, not a remove+add. The
        // id reconciliation on commit uses the same rule, so
        // pool membership survives the move.
        (pool
                    .where((ProxyNode o) =>
                        o.name == node.name && o.protocol == node.protocol)
                    .length ==
                1
            ? take((ProxyNode o) =>
                o.name == node.name && o.protocol == node.protocol)
            : null);
    if (sameEndpoint != null) {
      changed.add(SubscriptionNodeChange(before: sameEndpoint, after: node));
    } else {
      added.add(node);
    }
  }
  return SubscriptionUpdateDiff(
    added: added,
    removed: pool,
    renamed: renamed,
    changed: changed,
    unchangedCount: unchanged,
    previousCount: previous.length,
    nextCount: next.length,
  );
}
