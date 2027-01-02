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
  // The pool's own front chain （出口池链式代理） must itself
  // be dialable: a missing / WireGuard / duplicate / self hop
  // closes the whole pool in the compiler, so it cannot front
  // either. Pool hops of the front are checked for existence
  // and cross-pool cycles by the callers that hold the pool
  // list (sanitizeChainHops / chainHopsError); here only what
  // this pool alone proves is judged.
  if (pool.frontChainEnabled) {
    final Set<String> seenNodes = <String>{};
    final Set<String> seenPools = <String>{};
    for (final ChainHop hop in pool.frontChainHops) {
      switch (hop.mode) {
        case ChainFrontMode.none:
        case ChainFrontMode.inherit:
          break;
        case ChainFrontMode.node:
          final ProxyNode? front = nodeById(hop.nodeId);
          if (front == null ||
              !front.isUsableExit ||
              front.protocol == ProxyProtocol.wireguard ||
              !seenNodes.add(hop.nodeId!)) {
            return '该池的链式前置有失效跳（不存在、重复或 WireGuard），整池不可用，不能当前置';
          }
          if (!front.isCompilableExit) {
            return '该池的链式前置节点参数不完整，不能当前置';
          }
        case ChainFrontMode.pool:
          if (hop.poolId == pool.id || !seenPools.add(hop.poolId!)) {
            return '该池的链式前置自引用或重复成环，整池不可用，不能当前置';
          }
      }
    }
    if (pool.frontChainHasConcrete &&
        !pool.isChain &&
        pool.selectorType == SelectorType.manual &&
        pool.selectedNodeId == kDirectMemberId) {
      return '当前固定为直连，与该池的链式前置冲突（直连会绕过前置），不能当前置';
    }
    if (pool.frontChainEnabled &&
        !pool.frontChainAllNone &&
        !pool.isChain &&
        pool.selectorType == SelectorType.manual &&
        pool.selectedNodeId != null &&
        pool.selectedNodeId != kDirectMemberId &&
        pool.selectedNodeId != kRejectMemberId) {
      final ProxyNode? pin = nodeById(pool.selectedNodeId);
      if (pin != null && pin.protocol == ProxyProtocol.wireguard) {
        return '当前固定为 WireGuard 节点，无法经该池的链式前置拨号，不能当前置';
      }
    }
  }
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
    final bool chainValid = pool.chainHops.every((ChainHop hop) {
      if (!seen.add(hop.encode)) return false;
      return switch (hop.mode) {
        ChainFrontMode.node => nodeById(hop.nodeId) != null &&
            nodeById(hop.nodeId)!.isUsableExit &&
            nodeById(hop.nodeId)!.protocol != ProxyProtocol.wireguard,
        ChainFrontMode.pool => hop.poolId != pool.id,
        ChainFrontMode.none || ChainFrontMode.inherit => false,
      };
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
  final bool hasHops = pool.chainHops.any((ChainHop hop) {
    if (hop.mode == ChainFrontMode.pool) return hop.poolId != pool.id;
    final ProxyNode? node = nodeById(hop.nodeId);
    return node != null &&
        node.isCompilableExit &&
        node.protocol != ProxyProtocol.wireguard;
  });
  // A DIRECT member is a dial path only when no concrete
  // front hop stands before it; under one it would bypass
  // the pool's own chain.
  if (hasHops || (pool.includeDirect && !pool.frontChainHasConcrete)) {
    return null;
  }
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

/// Pool ids reachable through [pool]'s front chain,
/// transitively, or null when a front pool hop names a pool
/// that does not exist or the front graph cycles back to
/// [pool] itself. Callers holding the pool list use this to
/// keep UI validation aligned with the compiler: a hop pool
/// whose front leads to the exit pool, to a pool already used
/// by an earlier hop, or around a cross-pool cycle
/// (A → B → A) cannot front.
Set<String>? chainFrontReachablePoolIds(
  ExitPool pool,
  List<ExitPool> pools,
) {
  final Map<String, ExitPool> byId = <String, ExitPool>{
    for (final ExitPool p in pools) p.id: p,
  };
  final Set<String> reached = <String>{};
  final List<String> queue = pool.referencedHopPoolIds.toList();
  while (queue.isNotEmpty) {
    final String id = queue.removeLast();
    if (id == pool.id) return null;
    if (!reached.add(id)) continue;
    final ExitPool? front = byId[id];
    if (front == null) return null;
    queue.addAll(front.referencedHopPoolIds);
  }
  return reached;
}

/// Whether [pool] as a hop conflicts with the dial path so
/// far through its own front chain: a front pool that is
/// missing / cyclic, the exit pool, a pool an earlier hop
/// already used, or a front node an earlier hop already used
/// (or the node whose upstream is being edited).
bool _chainFrontConflicts(
  ExitPool pool, {
  required List<ExitPool> pools,
  required String? exitPoolId,
  required Set<String> usedPoolIds,
  required Set<String> usedNodeIds,
  String? excludeNodeId,
}) {
  if (!pool.frontChainEnabled) return false;
  final Set<String>? reached = chainFrontReachablePoolIds(pool, pools);
  if (reached == null) return true;
  if (exitPoolId != null && reached.contains(exitPoolId)) return true;
  if (reached.any(usedPoolIds.contains)) return true;
  return pool.frontHopNodeIds
      .any((String id) => id == excludeNodeId || usedNodeIds.contains(id));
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
/// then to none when nothing can front (the editor shows
/// that as chain-on with no hop, never as a per-hop choice).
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
                null ||
            _chainFrontConflicts(
              pool,
              pools: pools,
              exitPoolId: exitPoolId,
              usedPoolIds: usedPools,
              usedNodeIds: usedNodes,
              excludeNodeId: excludeNodeId,
            )) {
          invalid = true;
        } else {
          usedPools.add(pool.id);
          // The hop pool's front dials on this path too: its
          // pools / nodes count as used for later hops.
          usedPools.addAll(
              chainFrontReachablePoolIds(pool, pools) ?? const <String>{});
          usedNodes.addAll(pool.frontHopNodeIds);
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
            '已原样保留、没有自动改选；保存前请逐跳改好，'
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
  int concreteIndex = 0;
  for (final ChainHop hop in hops) {
    if (hop.isConcrete) concreteIndex++;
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
                null ||
            _chainFrontConflicts(
              pool,
              pools: pools,
              exitPoolId: exitPoolId,
              usedPoolIds: usedPools,
              usedNodeIds: usedNodes,
              excludeNodeId: excludeNodeId,
            )) {
          return '第 $concreteIndex 跳的池不可用：请选择可用的池，'
              '或新建一个出口池，或改指定节点，或删掉这一跳';
        }
        usedPools.add(pool.id);
        usedPools.addAll(
            chainFrontReachablePoolIds(pool, pools) ?? const <String>{});
        usedNodes.addAll(pool.frontHopNodeIds);
      case ChainFrontMode.node:
        if (hop.nodeId == excludeNodeId ||
            usedNodes.contains(hop.nodeId) ||
            !nodeCandidates.any((ProxyNode n) => n.id == hop.nodeId)) {
          return '第 $concreteIndex 跳请选择一个可用的节点（不能与自己或'
              '其他跳重复），或改经过池，或删掉这一跳';
        }
        usedNodes.add(hop.nodeId!);
    }
  }
  return null;
}

/// Concrete hops （经过池 / 指定节点） in dial order. Stored
/// none/inherit hops are not hop cards in the redesigned
/// editor and never count toward the hop total.
List<ChainHop> chainConcreteHops(List<ChainHop> hops) => <ChainHop>[
      for (final ChainHop hop in hops)
        if (hop.isConcrete) hop,
    ];

/// Whether the stored chain carries the exit's own front at
/// the tail （带上出口自带前置）: an inherit after the last
/// concrete hop, or inherit with no concrete hop at all.
bool chainTailInherit(List<ChainHop> hops) {
  bool tail = false;
  for (final ChainHop hop in hops) {
    if (hop.isConcrete) {
      tail = false;
    } else if (hop.mode == ChainFrontMode.inherit) {
      tail = true;
    }
  }
  return tail;
}

/// Whether stored inherit hops go beyond the tail switch
/// (middle of the chain or stacked layers) — a legacy shape
/// the redesigned editor shows but cannot rebuild.
bool chainHasLegacyInherit(List<ChainHop> hops) =>
    hops.where((ChainHop h) => h.mode == ChainFrontMode.inherit).length >
    (chainTailInherit(hops) ? 1 : 0);

/// Short label for one hop in path diagrams and list rows.
String chainHopLabel(
  ChainHop hop, {
  required String? Function(String? id) nodeNameOf,
  required String? Function(String? id) poolNameOf,
}) =>
    switch (hop.mode) {
      ChainFrontMode.none => '无前置（旧）',
      ChainFrontMode.inherit => '自带前置（旧）',
      ChainFrontMode.node => nodeNameOf(hop.nodeId) ?? '失效节点',
      ChainFrontMode.pool => poolNameOf(hop.poolId) ?? '失效池',
    };
