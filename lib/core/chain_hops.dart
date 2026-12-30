/// Shared chain-hop logic for the rule editor and the node
/// upstream editor: candidate eligibility, stale-hop cleanup,
/// default-hop preselection and save validation. One truth for
/// both surfaces, mirroring the compiler's rules (a pool fronts
/// only with a real dial path; WireGuard cannot front; the same
/// node/pool twice or the exit pool itself would loop).
library;

import 'models.dart';

/// UI cap on hops per chain. The compiler itself accepts more
/// (stored data is never truncated), but each pool hop clones
/// its members, so the editor stops at a sane depth.
const int kMaxChainHops = 5;

/// Nodes that can be picked as a node hop: every *compilable* node
/// except WireGuard (an endpoint cannot take a detour) and
/// [excludeNodeId] (a node's own upstream cannot be itself).
/// Credential-broken / unsupported-transport nodes are excluded:
/// a broken front is a hard compile error, not an isolated pool
/// member, so offering one would let the user save a chain that
/// stops the whole kernel from starting. Duplicate ids keep the
/// first copy (the compiler's hop lookup is id-based and also
/// resolves to the first), so a good second copy cannot mask a
/// broken first one.
List<ProxyNode> chainNodeCandidates(
  List<ProxyNode> nodes, {
  String? excludeNodeId,
}) {
  final Set<String> seen = <String>{};
  return <ProxyNode>[
    for (final ProxyNode node in nodes)
      if (seen.add(node.id) &&
          node.isCompilableExit &&
          node.protocol != ProxyProtocol.wireguard &&
          node.id != excludeNodeId)
        node,
  ];
}

/// Why [pool] cannot be a hop, or null when it can. The reason
/// is shown on the disabled dropdown row instead of hiding the
/// pool. [exitPoolId] is the rule's exit pool (null for a node
/// upstream, where no pool is the exit); [usedPoolIds] are pools
/// already chosen by other hops.
String? chainPoolBlockReason(
  ExitPool pool, {
  required String? exitPoolId,
  required List<ProxyNode> members,
  required ProxyNode? Function(String? id) nodeById,
  Set<String> usedPoolIds = const <String>{},
}) {
  if (pool.id == exitPoolId) return '当前出口池，不能同时当前置';
  if (usedPoolIds.contains(pool.id)) return '已在其他跳使用，不能重复成环';
  if (!pool.isChain &&
      pool.selectorType == SelectorType.manual &&
      pool.selectedNodeId == kRejectMemberId) {
    return '当前固定为拦截（REJECT），不能当前置';
  }
  if (pool.isChain) {
    // A chain is usable only as a whole: any missing /
    // duplicate / WireGuard hop breaks it, so it cannot front
    // even when other hops remain.
    final Set<String> seen = <String>{};
    final bool chainValid = pool.chainNodeIds.every((String id) {
      final ProxyNode? hop = nodeById(id);
      return seen.add(id) &&
          hop != null &&
          hop.isUsableExit &&
          hop.protocol != ProxyProtocol.wireguard;
    });
    if (!chainValid) {
      return '代理链有失效跳（不存在、重复或 WireGuard），整条链不可用，不能当前置';
    }
  }
  // A chain pool's own hops and a manual pool's pin are kept by
  // the compiler as hard errors when broken (never isolated), so
  // either one poisons this pool as a front even when other
  // members are fine.
  final bool brokenChainHop = pool.chainNodeIds.any((String id) {
    final ProxyNode? hop = nodeById(id);
    return hop != null &&
        hop.isUsableExit &&
        hop.protocol != ProxyProtocol.wireguard &&
        !hop.isCompilableExit;
  });
  if (brokenChainHop) return '代理链里有参数不完整的跳，不能当前置';
  if (pool.selectorType == SelectorType.manual &&
      pool.selectedNodeId != null &&
      pool.selectedNodeId != kDirectMemberId &&
      pool.selectedNodeId != kRejectMemberId) {
    final ProxyNode? pin = nodeById(pool.selectedNodeId);
    if (pin != null && !pin.isCompilableExit) {
      return '当前固定节点参数不完整，不能当前置';
    }
  }
  final bool hasHops = pool.chainNodeIds.any((String id) {
    final ProxyNode? hop = nodeById(id);
    return hop != null &&
        hop.isCompilableExit &&
        hop.protocol != ProxyProtocol.wireguard;
  });
  if (hasHops || pool.includeDirect) return null;
  if (members.isEmpty) {
    return '无可用节点，不能当前置';
  }
  if (members.every((ProxyNode n) => n.protocol == ProxyProtocol.wireguard)) {
    return '只有 WireGuard 节点，不能当前置';
  }
  // Members exist but none can compile (broken credentials /
  // unsupported transport): the compiler isolates them all and
  // the front pool would be an empty selector rejecting traffic.
  if (!members.any((ProxyNode n) =>
      n.isCompilableExit && n.protocol != ProxyProtocol.wireguard)) {
    return '成员参数不完整或内核不支持，不能当前置';
  }
  return null;
}

/// First pool that can be a hop given the current selections.
ExitPool? firstUsableChainPool(
  List<ExitPool> pools, {
  required String? exitPoolId,
  required List<ProxyNode> Function(ExitPool pool) membersOf,
  required ProxyNode? Function(String? id) nodeById,
  Set<String> usedPoolIds = const <String>{},
}) {
  for (final ExitPool pool in pools) {
    if (chainPoolBlockReason(
          pool,
          exitPoolId: exitPoolId,
          members: membersOf(pool),
          nodeById: nodeById,
          usedPoolIds: usedPoolIds,
        ) ==
        null) {
      return pool;
    }
  }
  return null;
}

/// Default hop when the chain is switched on / a hop is added:
/// preselect the first usable candidate instead of landing on
/// an empty picker. The first hop prefers a pool (the legacy
/// 二跳 shape); added hops prefer a node (pools cannot repeat,
/// nodes are the flexible filler). Falls back across kinds,
/// then to none when nothing can front.
ChainHop defaultChainHop({
  required bool first,
  required List<ExitPool> pools,
  required String? exitPoolId,
  required List<ProxyNode> Function(ExitPool pool) membersOf,
  required ProxyNode? Function(String? id) nodeById,
  required List<ProxyNode> nodeCandidates,
  Set<String> usedPoolIds = const <String>{},
  Set<String> usedNodeIds = const <String>{},
}) {
  ChainHop? poolHop() {
    final ExitPool? pool = firstUsableChainPool(
      pools,
      exitPoolId: exitPoolId,
      membersOf: membersOf,
      nodeById: nodeById,
      usedPoolIds: usedPoolIds,
    );
    return pool == null ? null : ChainHop.pool(pool.id);
  }

  ChainHop? nodeHop() {
    for (final ProxyNode node in nodeCandidates) {
      if (!usedNodeIds.contains(node.id)) return ChainHop.node(node.id);
    }
    return null;
  }

  return (first ? poolHop() ?? nodeHop() : nodeHop() ?? poolHop()) ??
      const ChainHop.none();
}

/// Checks stored hops for editing WITHOUT rewriting them: a
/// hop whose pool/node is gone, unusable, duplicated, or
/// colliding with the exit pool stays exactly as stored and is
/// reported in the notice, so opening the editor (or changing
/// the exit pool) never silently reselects a different front
/// or degrades the hop to none. Save validation
/// ([chainHopsError]) blocks saving until the user fixes it;
/// cancelling keeps the stored chain untouched.
({List<ChainHop> hops, String? notice}) sanitizeChainHops(
  List<ChainHop> stored, {
  required List<ExitPool> pools,
  required String? exitPoolId,
  required List<ProxyNode> Function(ExitPool pool) membersOf,
  required ProxyNode? Function(String? id) nodeById,
  required List<ProxyNode> nodeCandidates,
  String? excludeNodeId,
}) {
  final Set<String> usedPools = <String>{};
  final Set<String> usedNodes = <String>{};
  bool invalid = false;
  for (final ChainHop hop in stored) {
    switch (hop.mode) {
      case ChainFrontMode.none:
      case ChainFrontMode.inherit:
        break;
      case ChainFrontMode.pool:
        ExitPool? pool;
        for (final ExitPool p in pools) {
          if (p.id == hop.poolId) pool = p;
        }
        if (pool == null ||
            chainPoolBlockReason(
                  pool,
                  exitPoolId: exitPoolId,
                  members: membersOf(pool),
                  nodeById: nodeById,
                  usedPoolIds: usedPools,
                ) !=
                null) {
          invalid = true;
        } else {
          usedPools.add(pool.id);
        }
      case ChainFrontMode.node:
        if (hop.nodeId == excludeNodeId ||
            usedNodes.contains(hop.nodeId) ||
            !nodeCandidates.any((ProxyNode n) => n.id == hop.nodeId)) {
          invalid = true;
        } else {
          usedNodes.add(hop.nodeId!);
        }
    }
  }
  return (
    hops: List<ChainHop>.of(stored),
    notice: invalid
        ? '原来的链式跳里有失效的选择（被删、为空、重复或与出口冲突），'
            '已原样保留、没有自动改选或改为不用；保存前请逐跳改好，'
            '不改保存会被拦下，取消则保持原样。'
        : null,
  );
}

/// Save-time validation for a hop list; null when it can save.
/// The editor already disables invalid candidates, so this
/// mostly catches "chain on but nothing usable selected" and
/// duplicates introduced by reordering around a stale pick.
String? chainHopsError(
  List<ChainHop> hops, {
  required List<ExitPool> pools,
  required String? exitPoolId,
  required List<ProxyNode> Function(ExitPool pool) membersOf,
  required ProxyNode? Function(String? id) nodeById,
  required List<ProxyNode> nodeCandidates,
  String? excludeNodeId,
}) {
  if (hops.isEmpty) return '链式代理已开启，请至少添加一跳，或关闭开关';
  final Set<String> usedPools = <String>{};
  final Set<String> usedNodes = <String>{};
  for (int i = 0; i < hops.length; i++) {
    final ChainHop hop = hops[i];
    switch (hop.mode) {
      case ChainFrontMode.none:
      case ChainFrontMode.inherit:
        break;
      case ChainFrontMode.pool:
        ExitPool? pool;
        for (final ExitPool p in pools) {
          if (p.id == hop.poolId) pool = p;
        }
        if (pool == null ||
            chainPoolBlockReason(
                  pool,
                  exitPoolId: exitPoolId,
                  members: membersOf(pool),
                  nodeById: nodeById,
                  usedPoolIds: usedPools,
                ) !=
                null) {
          return '第 ${i + 1} 跳的前置池不可用：请选择可用的前置池，'
              '或新建一个出口池当前置，或改选单个节点 / 不用';
        }
        usedPools.add(pool.id);
      case ChainFrontMode.node:
        if (hop.nodeId == excludeNodeId ||
            usedNodes.contains(hop.nodeId) ||
            !nodeCandidates.any((ProxyNode n) => n.id == hop.nodeId)) {
          return '第 ${i + 1} 跳请选择一个可用的前置节点（不能与自己或'
              '其他跳重复），或改选不用 / 前置池';
        }
        usedNodes.add(hop.nodeId!);
    }
  }
  return null;
}

/// Short label for one hop in path diagrams and list rows.
String chainHopLabel(
  ChainHop hop, {
  required String? Function(String? id) nodeNameOf,
  required String? Function(String? id) poolNameOf,
}) =>
    switch (hop.mode) {
      ChainFrontMode.none => '不用',
      ChainFrontMode.inherit => '跟随自带',
      ChainFrontMode.node => nodeNameOf(hop.nodeId) ?? '失效节点',
      ChainFrontMode.pool => poolNameOf(hop.poolId) ?? '失效池',
    };
