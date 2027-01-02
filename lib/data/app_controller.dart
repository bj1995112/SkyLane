/// App-wide state controller (route A): owns [StoredState], persists
/// every mutation through [AppStore], and exposes real subscription /
/// node operations to the UI. Pages listen via [ChangeNotifier].
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/models.dart';
import '../core/parsers.dart';
import '../core/probe_auth.dart' show generateRandomPassword;
import '../core/presets.dart' show defaultProfile, mergeImportedProfile;
import '../core/ruleset_updater.dart' show sanitizeImportedRulesetRef;
import 'app_store.dart';
import 'exit_probe_cache.dart' show ExitProbeRetention;
import 'home_cards.dart';
import 'strategy_layout.dart';
import 'tools_layout.dart';
import 'node_probe.dart';
import 'subscription_diff.dart';
import 'subscription_service.dart';

export 'subscription_diff.dart';

/// UI import-scope names (kept as strings here to avoid a data->UI
/// import cycle; values mirror the page enum).
abstract final class ImportScopeNames {
  static const String nodesOnly = 'nodesOnly';
  static const String nodesAndPools = 'nodesAndPools';
  static const String nodesAndStrategy = 'nodesAndStrategy';
  static const String nodesAndTemplate = 'nodesAndTemplate';

  static bool isKnown(String scope) => switch (scope) {
        nodesOnly ||
        nodesAndPools ||
        nodesAndStrategy ||
        nodesAndTemplate =>
          true,
        _ => false,
      };

  /// Fail-closed: an unknown scope (corrupt / hand-edited /
  /// future-build value in persisted state, a typo at a call
  /// site) must never be read as the full strategy import —
  /// that would silently replace the local profile with the
  /// provider's. Unknown always degrades to nodes-only, which
  /// keeps the local strategy untouched.
  static String normalize(String? scope) =>
      scope != null && isKnown(scope) ? scope : nodesOnly;
}

/// Outcome surfaced to the UI after an import/update.
class ImportReport {
  const ImportReport({
    required this.nodeCount,
    required this.regionCount,
    required this.warnings,
    required this.formatLabel,
    required this.containsStrategy,
    this.parsedNodeCount = 0,
    this.skippedCount = 0,
    this.previousNodeCount = 0,
    this.staleReferencesCleaned = 0,
    this.updateDiff,
    this.cancelled = false,
  });

  final int nodeCount;
  final int regionCount;

  /// Nodes the payload parsed to. Import/update never de-dupe, so
  /// [nodeCount] equals this (manual text import counts only the
  /// nodes it added, which is also all of them).
  final int parsedNodeCount;

  /// Entries skipped while parsing (unsupported protocol type or
  /// malformed entry), each explained in [warnings].
  final int skippedCount;

  /// Nodes this subscription had before an update (0 on import),
  /// so the UI can show 原 X → 现 Y instead of a bare count.
  final int previousNodeCount;

  /// Stale node references removed after an update replaced this
  /// subscription's old nodes: exit-pool membership / chain hops /
  /// exclusions / manual picks (and favourite / detour / latency /
  /// selection entries) that pointed at nodes the new payload no
  /// longer contains. Nodes still present keep their old id via
  /// full-config reconciliation, so their references survive.
  final int staleReferencesCleaned;

  /// Node-level diff of a subscription update （新增/移除/变更/
  /// 重命名）, null for plain imports.
  final SubscriptionUpdateDiff? updateDiff;

  /// The user cancelled at the diff preview; nothing changed.
  final bool cancelled;
  final List<String> warnings;
  final String formatLabel;
  final bool containsStrategy;
}

/// Everything needed to undo one subscription deletion; see
/// [AppController.captureSubscriptionDeletion].
class DeletedSubscriptionSnapshot {
  const DeletedSubscriptionSnapshot({
    required this.subscription,
    required this.index,
    required this.meta,
    required this.scope,
    required this.template,
    required this.templateIndex,
    required this.activeProfileBefore,
    required this.userScenariosBefore,
    required this.favoriteNodeIds,
    required this.poolFavoriteNodeIds,
    required this.groupSelections,
    required this.nodeDetours,
    required this.nodeChainHops,
    required this.nodeLatencies,
    required this.selectedNodeId,
    required this.subscriptionOrder,
  });

  final Subscription subscription;
  final int index;
  final SubscriptionMeta? meta;
  final String? scope;
  final SubscriptionTemplate? template;
  final int templateIndex;
  final RoutingProfile? activeProfileBefore;
  final List<RoutingProfile> userScenariosBefore;
  final List<String> favoriteNodeIds;
  final Map<String, List<String>> poolFavoriteNodeIds;
  final Map<String, String> groupSelections;
  final Map<String, String> nodeDetours;
  final Map<String, List<ChainHop>> nodeChainHops;
  final Map<String, NodeLatency> nodeLatencies;
  final String? selectedNodeId;
  final List<String> subscriptionOrder;
}

/// What deleting a set of nodes would touch, shown verbatim in
/// the confirmation dialog before anything is removed.
class NodeDeletionImpact {
  const NodeDeletionImpact({
    required this.nodeIds,
    required this.manualCount,
    required this.subscriptionCount,
    required this.poolNames,
    required this.currentPoolNames,
    required this.ruleNames,
    required this.chainDescriptions,
    required this.referenceCount,
  });

  final Set<String> nodeIds;
  final int manualCount;
  final int subscriptionCount;

  /// Pools listing a deleted node as a member.
  final List<String> poolNames;

  /// Pools whose pinned/current node is being deleted.
  final List<String> currentPoolNames;

  /// Rules pinned directly to a deleted node （规则指定）.
  final List<String> ruleNames;

  /// Chain hops pointing at a deleted node, named by owner.
  final List<String> chainDescriptions;
  final int referenceCount;
}

/// Undo snapshot for one [AppController.deleteNodes] call.
class NodeDeletionSnapshot {
  const NodeDeletionSnapshot({
    required this.manualNodes,
    required this.nodeOverrides,
    required this.activeProfile,
    required this.userScenarios,
    required this.favoriteNodeIds,
    required this.poolFavoriteNodeIds,
    required this.groupSelections,
    required this.nodeDetours,
    required this.nodeChainHops,
    required this.nodeLatencies,
    required this.selectedNodeId,
  });

  final List<ProxyNode> manualNodes;
  final Map<String, NodeOverride> nodeOverrides;
  final RoutingProfile? activeProfile;
  final List<RoutingProfile> userScenarios;
  final List<String> favoriteNodeIds;
  final Map<String, List<String>> poolFavoriteNodeIds;
  final Map<String, String> groupSelections;
  final Map<String, String> nodeDetours;
  final Map<String, List<ChainHop>> nodeChainHops;
  final Map<String, NodeLatency> nodeLatencies;
  final String? selectedNodeId;
}

class NodeDeletionResult {
  const NodeDeletionResult({required this.impact, required this.snapshot});
  final NodeDeletionImpact impact;
  final NodeDeletionSnapshot snapshot;
}

/// Favorite scope of a node inside one pool: [global] pins it in
/// every pool + the 全部收藏 filter, [poolOnly] pins it in that
/// pool alone, [both] is the two combined.
enum FavoriteScope { none, global, poolOnly, both }

/// Staged import result; see AppController._stageScopeOutcome.
typedef _StagedImport = ({
  List<ProxyNode> nodes,
  List<String> warnings,
  int parsedCount,
  int skippedCount,
  RoutingProfile? incomingProfile,
});

class AppController extends ChangeNotifier {
  AppController({AppStore? store, SubscriptionFetcher? fetcher})
      : _store = store ?? AppStore(),
        _fetcher = fetcher ?? SubscriptionFetcher();

  final AppStore _store;
  final SubscriptionFetcher _fetcher;

  StoredState _state = StoredState();
  bool _loaded = false;
  Future<void> _saveChain = Future<void>.value();

  /// Optional log sink wired by the engine controller so data-layer
  /// failures (save errors, subscription auto-update crashes) land
  /// in the in-app log instead of being swallowed. Null in tests /
  /// standalone use.
  void Function(String level, String message)? onLog;

  void _log(String level, String message) => onLog?.call(level, message);

  /// Monotonic mutation counter, bumped on every [_persist].
  /// Listeners (the engine) compare revisions instead of encoding
  /// whole documents to JSON just to ask "did anything change".
  int _stateRevision = 0;
  int get stateRevision => _stateRevision;

  /// Bumped only when the active profile object is replaced (the
  /// identity check in [_persist] catches every assignment site,
  /// including import remaps and backup restores). In-place list
  /// mutation of a profile is not a supported edit path: editors
  /// always go through copyWith/clone + [setActiveProfile].
  int _profileRevision = 0;
  int get profileRevision => _profileRevision;

  /// Bumped whenever the per-node latency store changes, so UI
  /// signatures can notice latency updates without hashing
  /// every node's latency identity on every notification.
  int _latencyRevision = 0;
  int get latencyRevision => _latencyRevision;
  RoutingProfile? _lastPersistedProfile;

  StoredState get state => _state;
  bool get loaded => _loaded;

  /// Load-time notices (migration / salvage / backup restore /
  /// pre-heal archive / future-schema refusal) for the UI to
  /// surface once; empty on a clean load.
  List<String> get loadNotices => List<String>.unmodifiable(_state.loadNotices);
  AppSettings get settings => _state.settings;
  List<Subscription> get subscriptions => _state.subscriptions;

  /// Templates captured from subscription strategy imports
  /// （导入节点和策略）, newest first; shown in the strategy
  /// template list.
  List<SubscriptionTemplate> get subscriptionTemplates =>
      List<SubscriptionTemplate>.unmodifiable(_state.subscriptionTemplates);

  SubscriptionTemplate? templateOf(String subscriptionId) {
    for (final SubscriptionTemplate t in _state.subscriptionTemplates) {
      if (t.subscriptionId == subscriptionId) return t;
    }
    return null;
  }

  bool templateSourceDeleted(SubscriptionTemplate template) =>
      !_state.subscriptions.any((s) => s.id == template.subscriptionId);

  /// Remembered template-switch pick for subscription
  /// rules/groups (retain by default; no settings entry —
  /// the switch prompt itself is the only place it changes).
  SubscriptionAssetChoice get subscriptionAssetChoice =>
      SubscriptionAssetChoice.rememberedFromName(
        _state.subscriptionAssetChoice,
      );

  void setSubscriptionAssetChoice(SubscriptionAssetChoice choice) {
    if (choice == SubscriptionAssetChoice.clear) return;
    if (_state.subscriptionAssetChoice == choice.name) return;
    _state.subscriptionAssetChoice = choice.name;
    _persist();
  }

  /// Stock backfill of [FlowPolicy.sourceSubscriptionId]:
  /// a rule/group is stamped only when its source is
  /// provable — it sits in a subscription template as an
  /// `imported-policy-*` rule, its id is in that template's
  /// merge base (`baseProfile` / `importedProfileBases`), or
  /// the active profile is the applied subscription scheme
  /// (`sub-template-<id>`) carrying it. An id two
  /// subscriptions both claim is ambiguous and stays
  /// unstamped; everything unprovable counts as self-built.
  /// Returns whether anything was stamped.
  bool _backfillSubscriptionMarkers() {
    final Map<String, Set<String>> policyClaims = <String, Set<String>>{};
    final Map<String, Set<String>> poolClaims = <String, Set<String>>{};
    void claimPolicy(String id, String subId) =>
        policyClaims.putIfAbsent(id, () => <String>{}).add(subId);
    void claimPool(String id, String subId) =>
        poolClaims.putIfAbsent(id, () => <String>{}).add(subId);
    void claimBase(RoutingProfile base, String subId) {
      for (final FlowPolicy policy in base.policies) {
        claimPolicy(policy.id, subId);
      }
      for (final ExitPool pool in base.pools) {
        if (!pool.isDedicatedPool) claimPool(pool.id, subId);
      }
    }

    for (final SubscriptionTemplate template in _state.subscriptionTemplates) {
      for (final FlowPolicy policy in template.profile.policies) {
        if (policy.id.startsWith('imported-policy-')) {
          claimPolicy(policy.id, template.subscriptionId);
        }
      }
      final RoutingProfile? base = template.baseProfile;
      if (base != null) claimBase(base, template.subscriptionId);
    }
    for (final MapEntry<String, RoutingProfile> e
        in _state.importedProfileBases.entries) {
      claimBase(e.value, e.key);
    }
    final RoutingProfile? active = _state.activeProfile;
    if (active != null && active.id.startsWith('sub-template-')) {
      final String subId = active.id.substring('sub-template-'.length);
      for (final FlowPolicy policy in active.policies) {
        if (policy.id.startsWith('imported-policy-')) {
          claimPolicy(policy.id, subId);
        }
      }
    }
    Map<String, String> unique(Map<String, Set<String>> claims) =>
        <String, String>{
          for (final MapEntry<String, Set<String>> e in claims.entries)
            if (e.value.length == 1) e.key: e.value.single,
        };
    final Map<String, String> policyEvidence = unique(policyClaims);
    final Map<String, String> poolEvidence = unique(poolClaims);
    int markedCount(RoutingProfile? profile) => profile == null
        ? 0
        : profile.policies
                .where((FlowPolicy p) => p.isSubscriptionSourced)
                .length +
            profile.pools.where((ExitPool p) => p.isSubscriptionSourced).length;
    int totalMarked() =>
        markedCount(_state.activeProfile) +
        _state.userScenarios.fold<int>(
          0,
          (int sum, RoutingProfile p) => sum + markedCount(p),
        ) +
        _state.subscriptionTemplates.fold<int>(
          0,
          (int sum, SubscriptionTemplate t) =>
              sum + markedCount(t.profile) + markedCount(t.baseProfile),
        ) +
        _state.importedProfileBases.values.fold<int>(
          0,
          (int sum, RoutingProfile p) => sum + markedCount(p),
        );
    final int before = totalMarked();
    RoutingProfile stamp(RoutingProfile profile) => backfillSubscriptionMarkers(
          profile,
          policyEvidence: policyEvidence,
          poolEvidence: poolEvidence,
        );
    if (_state.activeProfile != null) {
      _state.activeProfile = stamp(_state.activeProfile!);
    }
    for (int i = 0; i < _state.userScenarios.length; i++) {
      _state.userScenarios[i] = stamp(_state.userScenarios[i]);
    }
    for (final SubscriptionTemplate template in _state.subscriptionTemplates) {
      template.profile = stampSubscriptionProfile(
        stamp(template.profile),
        template.subscriptionId,
        provenPolicyIds: <String>{
          for (final FlowPolicy p
              in template.baseProfile?.policies ?? const <FlowPolicy>[])
            p.id,
        },
        provenPoolIds: <String>{
          for (final ExitPool p
              in template.baseProfile?.pools ?? const <ExitPool>[])
            p.id,
        },
      );
      if (template.baseProfile != null) {
        template.baseProfile = stamp(template.baseProfile!);
      }
    }
    for (final String key in _state.importedProfileBases.keys.toList()) {
      _state.importedProfileBases[key] = stamp(
        _state.importedProfileBases[key]!,
      );
    }
    final int after = totalMarked();
    return after > before;
  }

  void deleteSubscriptionTemplate(String templateId) {
    _state.subscriptionTemplates.removeWhere((t) => t.id == templateId);
    _persist();
  }

  /// After the import probe-URL diff prompt overwrote pools in
  /// the active profile with the global probe URL, mirror that
  /// choice into the subscription template records: re-applying
  /// a template must not silently bring the provider URL back.
  /// The merge base (`baseProfile` / imported bases) is left
  /// untouched on purpose — it stays the provider payload, so
  /// the next update's three-way merge reads the overwrite as a
  /// user edit and keeps it. Returns pools rewritten.
  int syncProbeUrlOverwriteToTemplates(Set<String> poolIds) {
    if (poolIds.isEmpty) return 0;
    final String raw = settings.probeUrl.trim();
    final String global =
        ExitPool.isValidProbeUrl(raw) ? raw : kDefaultProbeUrl;
    int rewritten = 0;
    for (final SubscriptionTemplate template in _state.subscriptionTemplates) {
      bool changed = false;
      final List<ExitPool> pools = template.profile.pools.map((ExitPool p) {
        if (poolIds.contains(p.id) && p.urltestUrl != global) {
          changed = true;
          rewritten++;
          return p.copyWith(urltestUrl: global);
        }
        return p;
      }).toList();
      if (changed) {
        template.profile = template.profile.copyWith(pools: pools);
      }
    }
    if (rewritten > 0) _persist();
    return rewritten;
  }

  /// User-saved rule templates （规则模板）, newest first.
  List<RoutingProfile> get userScenarios =>
      List<RoutingProfile>.unmodifiable(_state.userScenarios);

  /// Saves [profile] as a user scene (replacing a same-id scene).
  /// The snapshot is a deep clone: later edits to the active
  /// profile never leak into the saved scene.
  void saveUserScenario(RoutingProfile profile) {
    _state.userScenarios.removeWhere((p) => p.id == profile.id);
    _state.userScenarios.insert(0, profile.clone());
    _persist();
    notifyListeners();
  }

  /// [saveUserScenario] that completes only once the snapshot
  /// is actually written to disk (the coalesced save queue has
  /// flushed), so "已保存场景" is never claimed for a snapshot
  /// that only exists in memory.
  Future<void> saveUserScenarioDurable(RoutingProfile profile) async {
    saveUserScenario(profile);
    await flushSaves();
  }

  /// Renames a saved user scene in place, preserving list order.
  bool renameUserScenario(String scenarioId, String name) {
    final int index =
        _state.userScenarios.indexWhere((p) => p.id == scenarioId);
    if (index < 0) return false;
    _state.userScenarios[index] =
        _state.userScenarios[index].clone().copyWith(name: name);
    _persist();
    notifyListeners();
    return true;
  }

  void deleteUserScenario(String scenarioId) {
    _state.userScenarios.removeWhere((p) => p.id == scenarioId);
    _persist();
    notifyListeners();
  }

  /// User-saved custom import templates, newest first.
  List<CustomImportTemplate> get customImportTemplates =>
      List<CustomImportTemplate>.unmodifiable(_state.customImportTemplates);

  void saveCustomImportTemplate(CustomImportTemplate template) {
    _state.customImportTemplates.removeWhere((t) => t.id == template.id);
    _state.customImportTemplates.insert(0, template);
    _persist();
  }

  void deleteCustomImportTemplate(String templateId) {
    _state.customImportTemplates.removeWhere((t) => t.id == templateId);
    _persist();
  }

  /// Home-screen cards in display order (default layout until the
  /// user customises; see HomeCards).
  List<String> get homeCardIds => HomeCards.sanitize(_state.homeCards);

  bool get homeCardsCustomised => _state.homeCards != null;

  void setHomeCards(List<String> ids) {
    _state.homeCards = HomeCards.sanitize(ids);
    _persist();
  }

  void resetHomeCards() {
    _state.homeCards = null;
    _persist();
  }

  /// 首页「其他路线」折叠状态（默认折叠，展开后持久记住；只在
  /// 首页标题行切换，不进设置页）。
  bool get homeOtherRoutesCollapsed => _state.homeOtherRoutesCollapsed;

  void setHomeOtherRoutesCollapsed(bool collapsed) {
    if (_state.homeOtherRoutesCollapsed == collapsed) return;
    _state.homeOtherRoutesCollapsed = collapsed;
    _persist();
  }

  /// 首页「流量与会话」卡折叠状态（默认收起，展开记住，持久记住；只在
  /// 卡片标题旁切换，不进设置页）。
  bool get homeTrafficCollapsed => _state.homeTrafficCollapsed;

  void setHomeTrafficCollapsed(bool collapsed) {
    if (_state.homeTrafficCollapsed == collapsed) return;
    _state.homeTrafficCollapsed = collapsed;
    _persist();
  }

  /// 首页连接 / 默认出口 / 网络出口卡折叠（默认折叠，持久记住）。
  bool get homeConnectionCollapsed => _state.homeConnectionCollapsed;
  void setHomeConnectionCollapsed(bool collapsed) {
    if (_state.homeConnectionCollapsed == collapsed) return;
    _state.homeConnectionCollapsed = collapsed;
    _persist();
  }

  bool get homeExitCollapsed => _state.homeExitCollapsed;
  void setHomeExitCollapsed(bool collapsed) {
    if (_state.homeExitCollapsed == collapsed) return;
    _state.homeExitCollapsed = collapsed;
    _persist();
  }

  bool get homeNetworkCollapsed => _state.homeNetworkCollapsed;
  void setHomeNetworkCollapsed(bool collapsed) {
    if (_state.homeNetworkCollapsed == collapsed) return;
    _state.homeNetworkCollapsed = collapsed;
    _persist();
  }

  /// 流量卡折叠样式（卡片右上角选择，持久记住，不进设置页）。
  HomeTrafficCollapsedStyle get homeTrafficCollapsedStyle =>
      _state.homeTrafficCollapsedStyle;

  void setHomeTrafficCollapsedStyle(HomeTrafficCollapsedStyle style) {
    if (_state.homeTrafficCollapsedStyle == style) return;
    _state.homeTrafficCollapsedStyle = style;
    _persist();
  }

  /// 首页每卡折叠摘要样式（流量卡除外，它有四种专用样式）。
  /// 缺省单行摘要，连接卡缺省 E 状态主行（旧通用选择迁移
  /// 为 E）；选择后持久记住。
  HomeCardCollapsedStyle homeCardCollapsedStyle(String cardId) {
    final HomeCardCollapsedStyle stored =
        HomeCardCollapsedStyle.fromName(_state.homeCardCollapsedStyles[cardId]);
    if (cardId == HomeCards.connection && !stored.isConnectionStyle) {
      return HomeCardCollapsedStyle.connectionE;
    }
    return stored;
  }

  void setHomeCardCollapsedStyle(String cardId, HomeCardCollapsedStyle style) {
    if (!HomeCards.all.contains(cardId)) return;
    if (homeCardCollapsedStyle(cardId) == style) return;
    final HomeCardCollapsedStyle fallback = cardId == HomeCards.connection
        ? HomeCardCollapsedStyle.connectionE
        : HomeCardCollapsedStyle.line;
    if (style == fallback) {
      _state.homeCardCollapsedStyles.remove(cardId);
    } else {
      _state.homeCardCollapsedStyles[cardId] = style.name;
    }
    _persist();
  }

  /// 首页每卡展开密度（五卡共用）。缺省标准；选择后持久记住。
  HomeCardExpandedStyle homeCardExpandedStyle(String cardId) =>
      HomeCardExpandedStyle.fromName(_state.homeCardExpandedStyles[cardId]);

  void setHomeCardExpandedStyle(String cardId, HomeCardExpandedStyle style) {
    if (!HomeCards.all.contains(cardId)) return;
    if (homeCardExpandedStyle(cardId) == style) return;
    if (style == HomeCardExpandedStyle.standard) {
      _state.homeCardExpandedStyles.remove(cardId);
    } else {
      _state.homeCardExpandedStyles[cardId] = style.name;
    }
    _persist();
  }

  /// Snapshot of every home-card fold/expand style, for the
  /// settings 一键推荐 undo (apply resets to the recommended
  /// defaults; undo restores this exact snapshot).
  ({
    HomeTrafficCollapsedStyle trafficCollapsed,
    Map<String, String> collapsed,
    Map<String, String> expanded,
  }) homeCardStyleSnapshot() => (
        trafficCollapsed: _state.homeTrafficCollapsedStyle,
        collapsed: Map<String, String>.of(_state.homeCardCollapsedStyles),
        expanded: Map<String, String>.of(_state.homeCardExpandedStyles),
      );

  /// Recommended home-card styles: traffic 四格小卡， connection
  /// 状态主行， every other card 单行摘要， all cards 标准密度.
  /// Fold state itself is
  /// not a style and is left alone.
  void resetHomeCardStylesToRecommended() {
    _state.homeTrafficCollapsedStyle = HomeTrafficCollapsedStyle.fiveTiles;
    _state.homeCardCollapsedStyles.clear();
    _state.homeCardExpandedStyles.clear();
    _persist();
  }

  void restoreHomeCardStyles(
    ({
      HomeTrafficCollapsedStyle trafficCollapsed,
      Map<String, String> collapsed,
      Map<String, String> expanded,
    }) snapshot,
  ) {
    _state.homeTrafficCollapsedStyle = snapshot.trafficCollapsed;
    _state.homeCardCollapsedStyles
      ..clear()
      ..addAll(snapshot.collapsed);
    _state.homeCardExpandedStyles
      ..clear()
      ..addAll(snapshot.expanded);
    _persist();
  }

  /// 策略页总览布局与场景条折叠状态（策略页选择，持久记住）。
  StrategyLayout get strategyLayout => _state.strategyLayout;

  void setStrategyLayout(StrategyLayout layout) {
    if (_state.strategyLayout == layout) return;
    _state.strategyLayout = layout;
    _persist();
  }

  bool get strategySceneCollapsed => _state.strategySceneCollapsed;

  void setStrategySceneCollapsed(bool collapsed) {
    if (_state.strategySceneCollapsed == collapsed) return;
    _state.strategySceneCollapsed = collapsed;
    _persist();
  }

  bool get strategyFlowCollapsed => _state.strategyFlowCollapsed;

  void setStrategyFlowCollapsed(bool collapsed) {
    if (_state.strategyFlowCollapsed == collapsed) return;
    _state.strategyFlowCollapsed = collapsed;
    _persist();
  }

  /// 工具页布局（页头调色板菜单选择，持久记住；恢复推荐
  /// 回到 A 分组列表）。
  ToolsLayout get toolsLayout => _state.toolsLayout;

  void setToolsLayout(ToolsLayout layout) {
    if (_state.toolsLayout == layout) return;
    _state.toolsLayout = layout;
    _persist();
  }

  /// 洞察页「现在」区块卡折叠状态（默认折叠，持久记住）。
  bool get insightsNowCollapsed => _state.insightsNowCollapsed;

  void setInsightsNowCollapsed(bool collapsed) {
    if (_state.insightsNowCollapsed == collapsed) return;
    _state.insightsNowCollapsed = collapsed;
    _persist();
  }

  List<ProxyNode> get manualNodes => _state.manualNodes;
  List<ProxyNode> get allNodes => _state.allNodes;

  /// Local overlay for [nodeId], null when none is set.
  NodeOverride? nodeOverrideOf(String nodeId) => _state.nodeOverrides[nodeId];

  /// [node] with its local overlay applied (alias / region /
  /// force-usable). Hidden is a list-level concern and is not
  /// applied here; see [visibleNodes].
  ProxyNode applyNodeOverride(ProxyNode node) =>
      _state.nodeOverrides[node.id]?.applyTo(node) ?? node;

  bool isNodeHidden(String nodeId) => isNodeDeleted(nodeId);

  /// 已删除名单 state: new [NodeOverride.deleted] plus legacy
  /// hidden data, which now reads as deleted (restorable).
  bool isNodeDeleted(String nodeId) =>
      _state.nodeOverrides[nodeId]?.isDeleted ?? false;

  /// Nodes on the 已删除名单 (subscription nodes deleted in
  /// 全部节点 plus legacy hidden ones), overlays applied.
  /// Manual nodes are truly deleted, so only legacy-hidden
  /// manual nodes can appear here.
  List<ProxyNode> get deletedNodes => <ProxyNode>[
        for (final Subscription s in _state.subscriptions)
          for (final ProxyNode n in s.nodes)
            if (isNodeDeleted(n.id)) applyNodeOverride(n),
        for (final ProxyNode n in _state.manualNodes)
          if (isNodeDeleted(n.id)) applyNodeOverride(n),
      ];

  /// Restore one node from the 已删除名单 back to the list.
  /// Other overlay fields (alias / region) are kept. Pool
  /// membership cleaned at deletion time is not revived;
  /// undo right after deleting restores that instead.
  void restoreDeletedNode(String nodeId) {
    final NodeOverride? existing = _state.nodeOverrides[nodeId];
    if (existing == null || !existing.isDeleted) return;
    setNodeOverride(
      nodeId,
      existing.copyWith(hidden: false, deleted: false),
    );
  }

  /// Saves (or clears, when empty/null) the local overlay for
  /// [nodeId]. Persisted beside the subscription, so updates
  /// never wipe it.
  void setNodeOverride(String nodeId, NodeOverride? override) {
    if (override == null || override.isEmpty) {
      _state.nodeOverrides.remove(nodeId);
    } else {
      _state.nodeOverrides[nodeId] = override;
    }
    _persist();
  }

  /// Nodes visible in the pool: enabled subscriptions + manual
  /// nodes, with local overlays applied, minus subscription
  /// info pseudo-nodes （剩余流量/到期/官网… — account notices,
  /// not exits, unless the overlay force-marks one usable) and
  /// minus 已删除名单 nodes. Deleted nodes remain in
  /// [subscriptions] so 全部节点 → 已删除 can restore them.
  List<ProxyNode> get visibleNodes => <ProxyNode>[
        for (final Subscription s in _state.subscriptions)
          if (metaOf(s.id).enabled)
            for (final ProxyNode n in s.nodes)
              if (!isNodeHidden(n.id) &&
                  (!n.isInfoNode ||
                      (_state.nodeOverrides[n.id]?.forceUsable ?? false)))
                applyNodeOverride(n),
        if (_state.manualEnabled)
          for (final ProxyNode n in _state.manualNodes)
            if (!isNodeHidden(n.id) &&
                (!n.isInfoNode ||
                    (_state.nodeOverrides[n.id]?.forceUsable ?? false)))
              applyNodeOverride(n),
      ];

  /// Whether 手动添加 nodes participate in selection (the manual
  /// pseudo-source's enable switch; real subscriptions use
  /// [SubscriptionMeta.enabled]).
  bool get manualEnabled => _state.manualEnabled;

  void setManualEnabled(bool enabled) {
    _state.manualEnabled = enabled;
    _persist();
  }

  /// Sanitised card display order for the 代理 page: stored ids
  /// that still exist (in stored order), then any source not yet
  /// in the order (new subscriptions, 手动添加） in natural order.
  /// Display only — [subscriptions] order (node/routing priority)
  /// is never touched by reordering.
  List<String> get subscriptionDisplayOrder {
    final List<String> natural = <String>[
      for (final Subscription s in _state.subscriptions) s.id,
      if (_state.manualNodes.isNotEmpty) 'manual',
    ];
    final Set<String> known = natural.toSet();
    final List<String> out = <String>[
      for (final String id in _state.subscriptionOrder)
        if (known.contains(id)) id,
    ];
    for (final String id in natural) {
      if (!out.contains(id)) out.add(id);
    }
    return out;
  }

  void setSubscriptionDisplayOrder(List<String> ids) {
    _state.subscriptionOrder
      ..clear()
      ..addAll(ids);
    _persist();
  }

  /// Persisted per-pool member sort mode （延迟 / 名称 / 地区）.
  String poolSortMode(String poolId) => _state.poolSortModes[poolId] ?? '延迟';

  void setPoolSortMode(String poolId, String mode) {
    if (_state.poolSortModes[poolId] == mode) return;
    _state.poolSortModes[poolId] = mode;
    _persist();
  }

  /// Last non-manual selector remembered for [poolId] (wire name),
  /// so a manual pin can offer 恢复原模式. Null = never pinned
  /// from an automatic mode; callers fall back to 自动.
  String? poolLastAutoSelector(String poolId) =>
      _state.poolLastAutoSelectors[poolId];

  void setPoolLastAutoSelector(String poolId, String selectorName) {
    if (selectorName == 'manual') return;
    if (_state.poolLastAutoSelectors[poolId] == selectorName) return;
    _state.poolLastAutoSelectors[poolId] = selectorName;
    _persist();
  }

  SubscriptionMeta metaOf(String subscriptionId) =>
      _state.metaBySubscriptionId.putIfAbsent(
        subscriptionId,
        SubscriptionMeta.new,
      );

  Future<void> load() async {
    _state = await _store.load();
    final bool markersBackfilled = _backfillSubscriptionMarkers();
    _loaded = true;
    ExitProbeRetention.minutes = settings.exitProbeRetentionMinutes;
    for (final String notice in _state.loadNotices) {
      _log('warn', notice);
    }
    // Persist once after a lossy/migrating load (heal, salvage,
    // schema migration, backup restore) so the repaired
    // document replaces the broken one — the original is in
    // the rotating backups / pre-heal archive. Never persist
    // over a future-schema document.
    final bool repaired = markersBackfilled ||
        _state.healedPolicyCount > 0 ||
        _state.salvagedSections.isNotEmpty ||
        _state.restoredFromBackup ||
        _state.migratedFromVersion != null;
    _state.healedPolicyCount = 0;
    if (repaired && _state.loadBlockedReason == null) {
      _persist();
    } else {
      notifyListeners();
    }
    if (_state.loadBlockedReason == null) {
      startAutoUpdateScheduler();
    }
  }

  Timer? _autoUpdateTimer;
  final Set<String> _autoUpdating = <String>{};

  /// Per-subscription generation, bumped on delete / restore /
  /// clear-all. An update captures it at start; if it changed
  /// by commit time the subscription the update was for no
  /// longer exists (or is a restored incarnation) and the
  /// update aborts without touching state.
  final Map<String, int> _subscriptionGenerations = <String, int>{};

  int _generationOf(String subscriptionId) =>
      _subscriptionGenerations[subscriptionId] ?? 0;

  void _bumpGeneration(String subscriptionId) {
    _subscriptionGenerations[subscriptionId] =
        _generationOf(subscriptionId) + 1;
  }

  /// Subscriptions with an update in flight (manual or auto),
  /// with start times so a wedged marker can expire instead
  /// of blocking auto-update forever.
  final Map<String, DateTime> _updateInFlightSince = <String, DateTime>{};

  static const Duration _updateInFlightExpiry = Duration(minutes: 15);

  bool _isUpdateInFlight(String subscriptionId, {DateTime? now}) {
    final DateTime? since = _updateInFlightSince[subscriptionId];
    if (since == null) return false;
    if ((now ?? DateTime.now()).difference(since) > _updateInFlightExpiry) {
      // Fetch/parse are time-bounded well below this; a marker
      // this old is wedged, not working. Clear it so auto
      // update is not stuck for the process lifetime.
      _updateInFlightSince.remove(subscriptionId);
      _autoUpdating.remove(subscriptionId);
      return false;
    }
    return true;
  }

  /// Real scheduler for per-subscription auto-update: checks on
  /// load and every 5 minutes while the process lives. A source is
  /// due when its interval is > 0 and lastUpdatedAt is missing or
  /// older than the interval. Failures land in meta.lastError (via
  /// updateSubscription) and retry on the next tick after the
  /// interval from the last attempt stamp below.
  final Map<String, DateTime> _autoUpdateAttemptAt = <String, DateTime>{};

  void startAutoUpdateScheduler() {
    _autoUpdateTimer ??= Timer.periodic(const Duration(minutes: 5), (_) {
      unawaited(runDueAutoUpdates());
    });
    unawaited(runDueAutoUpdates());
  }

  bool isAutoUpdateDue(Subscription sub, {DateTime? now}) {
    // Disabled subscriptions are skipped by auto-update (manual
    // 更新 on the card still works while disabled).
    if (!metaOf(sub.id).enabled) return false;
    if (sub.updateIntervalHours <= 0 || sub.url.trim().isEmpty) return false;
    if (_isUpdateInFlight(sub.id, now: now)) return false;
    final DateTime at = now ?? DateTime.now();
    final Duration interval = Duration(hours: sub.updateIntervalHours);
    final DateTime? last = sub.lastUpdatedAt;
    if (last != null && at.difference(last) < interval) return false;
    final DateTime? attempt = _autoUpdateAttemptAt[sub.id];
    // Failed attempts back off 30 minutes instead of hammering.
    if (attempt != null &&
        at.difference(attempt) < const Duration(minutes: 30) &&
        (last == null || attempt.isAfter(last))) {
      return false;
    }
    return true;
  }

  Future<int> runDueAutoUpdates({DateTime? now}) async {
    if (!_loaded) return 0;
    int done = 0;
    for (final Subscription sub
        in List<Subscription>.of(_state.subscriptions)) {
      if (!isAutoUpdateDue(sub, now: now)) continue;
      _autoUpdating.add(sub.id);
      _autoUpdateAttemptAt[sub.id] = now ?? DateTime.now();
      try {
        await updateSubscription(
          sub,
          scope: rememberedScope(sub.id) ?? ImportScopeNames.nodesOnly,
        );
        done++;
      } catch (e) {
        // lastError already recorded; next tick retries after backoff.
        _log('warn', '订阅自动更新失败（${sub.name}）：$e');
      } finally {
        _autoUpdating.remove(sub.id);
      }
    }
    return done;
  }

  /// 全部更新: sequentially refresh every enabled subscription,
  /// returning (succeeded, failed, skippedDisabled). Disabled
  /// subscriptions are skipped (manual per-card 更新 still works);
  /// one failure never blocks the rest.
  Future<(int, int, int)> updateAllSubscriptions() async {
    int ok = 0;
    int failed = 0;
    int skipped = 0;
    for (final Subscription sub
        in List<Subscription>.of(_state.subscriptions)) {
      if (!metaOf(sub.id).enabled) {
        skipped++;
        continue;
      }
      if (_isUpdateInFlight(sub.id)) continue;
      _autoUpdating.add(sub.id);
      try {
        await updateSubscription(
          sub,
          scope: rememberedScope(sub.id) ?? ImportScopeNames.nodesOnly,
        );
        ok++;
      } catch (e) {
        failed++;
        _log('warn', '订阅更新失败（${sub.name}）：$e');
      } finally {
        _autoUpdating.remove(sub.id);
      }
    }
    return (ok, failed, skipped);
  }

  /// 清空全部订阅与节点，and the strategies imported from them:
  /// leaving a 9k-policy imported profile behind after clearing
  /// its nodes was an unopenable-app trap.
  void clearAllSubscriptionsAndNodes() {
    final Set<String> removedIds = <String>{
      for (final ProxyNode n in allNodes) n.id,
    };
    _state.subscriptions.clear();
    _state.manualNodes.clear();
    _state.metaBySubscriptionId.clear();
    _state.scopeBySubscriptionId.clear();
    for (final Subscription s in _state.subscriptions) {
      _bumpGeneration(s.id);
    }
    _state.subscriptionTemplates.clear();
    _state.importedProfileBases.clear();
    _state.nodeOverrides.clear();
    _state.subscriptionRollbacks.clear();
    _state.subscriptionOrder.clear();
    _state.manualEnabled = true;
    _state.activeProfile = defaultProfile();
    _cleanStaleNodeReferences(removedIds);
    _persist();
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    _autoUpdateTimer?.cancel();
    super.dispose();
  }

  /// Serialised, fire-and-forget persistence; errors are swallowed so
  /// a disk hiccup never crashes the UI (next mutation retries).
  bool _saveScheduled = false;

  void _persist() {
    if (_disposed) return; // late async callbacks after dispose
    _stateRevision++;
    if (!identical(_state.activeProfile, _lastPersistedProfile)) {
      _lastPersistedProfile = _state.activeProfile;
      _profileRevision++;
    }
    // Coalesce save bursts: several mutations in one synchronous
    // turn (import + remap + latency record) queue a single disk
    // write of the final state instead of one full-document encode
    // per mutation. Saves still serialise on [_saveChain], and
    // [flushSaves] waits for the coalesced write too. Listeners
    // are notified synchronously as before.
    if (!_saveScheduled) {
      _saveScheduled = true;
      scheduleMicrotask(() {
        _saveScheduled = false;
        final StoredState snapshot = _state;
        _saveChain = _saveChain.then((_) => _store.save(snapshot)).catchError(
          (Object e) {
            _log('warn', '本地状态保存失败（下次修改会重试）：$e');
          },
        );
      });
    }
    notifyListeners();
  }

  /// Test hook: waits for queued saves to flush.
  Future<void> flushSaves() async {
    // Let a coalesced save scheduled this turn join the chain.
    await Future<void>.microtask(() {});
    await _saveChain;
  }

  // ------------------------------------------------------------------
  // Settings / selections
  // ------------------------------------------------------------------

  /// Replaces the whole state with a restored backup and persists
  /// it. The locally configured WebDAV target is kept when the
  /// backup carries no password (backups never contain one), so
  /// restoring does not lock the user out of their own sync target.
  /// External profile (subscription strategy / backup file):
  /// rule-set refs lose any local cache path / version stamps
  /// from the exporting install and re-download into ours.
  static RoutingProfile _sanitizeImportedProfile(RoutingProfile profile) =>
      profile.copyWith(
        ruleSets: profile.ruleSets.map(sanitizeImportedRulesetRef).toList(),
      );

  /// Pre-restore snapshot info for the UI, null when none.
  PreRestoreSnapshot? get preRestoreSnapshot => _state.preRestoreSnapshot;

  /// Rolls back to the automatic snapshot taken before the last
  /// restore. The current state becomes the new snapshot, so
  /// rolling back again re-applies the restore (toggle).
  /// Returns false when there is no snapshot.
  bool rollbackPreRestoreSnapshot() {
    final PreRestoreSnapshot? snap = _state.preRestoreSnapshot;
    if (snap == null) return false;
    final StoredState restored;
    try {
      final (Map<String, dynamic> migrated, int _) =
          migrateStoredStateJson(snap.stateJson);
      restored = StoredState.fromJson(migrated);
    } catch (e) {
      _log('warn', '恢复前快照已损坏，无法回滚：$e');
      return false;
    }
    replaceState(restored);
    return true;
  }

  void clearPreRestoreSnapshot() {
    if (_state.preRestoreSnapshot == null) return;
    _state.preRestoreSnapshot = null;
    _persist();
  }

  void replaceState(StoredState restored) {
    // Automatic pre-restore snapshot （恢复前自动快照）: whatever
    // is live now is kept whole (minus its own snapshot, to
    // stop nesting) so a wrong-file restore can be undone.
    final Map<String, dynamic> beforeJson = _state.toJson()
      ..remove('preRestoreSnapshot');
    restored.preRestoreSnapshot = PreRestoreSnapshot(
      capturedAt: DateTime.now(),
      stateJson: beforeJson,
    );
    final AppSettings local = _state.settings;
    final AppSettings incoming = restored.settings;
    // Local secrets always win on restore. Exports blank them,
    // so taking the incoming blanks would wipe this device's
    // Clash secret / LAN credential; a hand-crafted or
    // bare-state backup carrying its own values must not
    // replace local secrets either. Non-secret identifiers
    // (WebDAV URL/username, LAN username) are adopted from the
    // backup only when this device has none set yet — a fresh
    // device still gets its sync target back, but a backup can
    // never silently retarget a configured device. (Rollback
    // snapshots go through here too: the current device
    // secrets stay, which is the safe side.)
    incoming
      ..webdavUrl =
          local.webdavUrl.isNotEmpty ? local.webdavUrl : incoming.webdavUrl
      ..webdavUsername = local.webdavUsername.isNotEmpty
          ? local.webdavUsername
          : incoming.webdavUsername
      ..webdavPassword = local.webdavPassword
      ..clashApiSecret = local.clashApiSecret
      ..lanUsername = local.lanUsername.isNotEmpty
          ? local.lanUsername
          : incoming.lanUsername
      ..lanPassword = local.lanPassword;
    // A backup file is external input even when it came from
    // this user's other device: its rule-set cache paths do not
    // exist here and must not reach the kernel.
    if (restored.activeProfile != null) {
      restored.activeProfile =
          _sanitizeImportedProfile(restored.activeProfile!);
    }
    for (int i = 0; i < restored.userScenarios.length; i++) {
      restored.userScenarios[i] =
          _sanitizeImportedProfile(restored.userScenarios[i]);
    }
    for (int i = 0; i < restored.subscriptionTemplates.length; i++) {
      final SubscriptionTemplate t = restored.subscriptionTemplates[i];
      restored.subscriptionTemplates[i] = SubscriptionTemplate(
        id: t.id,
        subscriptionId: t.subscriptionId,
        name: t.name,
        // Unknown template scope from a backup must not read
        // back as a full-strategy template (fail-closed).
        scope: ImportScopeNames.normalize(t.scope),
        profile: _sanitizeImportedProfile(t.profile),
        baseProfile: t.baseProfile == null
            ? null
            : _sanitizeImportedProfile(t.baseProfile!),
        updatedAt: t.updatedAt,
      );
    }
    for (final String key in restored.importedProfileBases.keys.toList()) {
      restored.importedProfileBases[key] =
          _sanitizeImportedProfile(restored.importedProfileBases[key]!);
    }
    _state = restored;
    _backfillSubscriptionMarkers();
    ExitProbeRetention.minutes = settings.exitProbeRetentionMinutes;
    _persist();
  }

  void setThemeMode(String mode) {
    settings.themeMode = mode;
    _persist();
  }

  /// Selects an app theme (`SkyThemeId.name`) and optionally a new
  /// custom seed colour; persisted and notified immediately.
  void setTheme(String themeId, {int? customSeed}) {
    settings.themeId = themeId;
    if (customSeed != null) settings.customThemeSeed = customSeed;
    // Keep the legacy field roughly in sync for older builds.
    settings.themeMode = switch (themeId) {
      'deepSpace' || 'indigoNight' => 'dark',
      'system' => 'system',
      _ => 'light',
    };
    _persist();
  }

  /// UI language (`zh-Hans` / `en`); persisted, default Chinese.
  void setLanguage(String language) {
    settings.language =
        language == 'en' || language == 'system' ? language : 'zh-Hans';
    _persist();
  }

  /// Generic settings mutation: apply, persist, notify. The engine
  /// listens and hot-reloads the kernel when a compiled setting
  /// (stack/MTU/TLS/LAN/per-app/...) actually changed.
  void updateSettings(void Function(AppSettings settings) mutate) {
    mutate(settings);
    ExitProbeRetention.minutes = settings.exitProbeRetentionMinutes;
    _persist();
  }

  void setAskImportScope(bool value) {
    settings.askImportScope = value;
    _persist();
  }

  void setSelectedNodeId(String? id) {
    settings.selectedNodeId = id;
    _persist();
  }

  /// Global favorite （全局收藏）: pinned in every pool and shown
  /// by the 全部页收藏 filter.
  bool isFavoriteNode(String nodeId) => _state.favoriteNodeIds.contains(nodeId);

  void toggleFavoriteNode(String nodeId) {
    if (!_state.favoriteNodeIds.remove(nodeId)) {
      _state.favoriteNodeIds.add(nodeId);
    }
    _persist();
  }

  /// Pool-only favorite （仅本池收藏）: pinned inside [poolId]
  /// only; other pools and the 全部收藏 filter ignore it.
  bool isPoolFavoriteNode(String poolId, String nodeId) =>
      _state.poolFavoriteNodeIds[poolId]?.contains(nodeId) ?? false;

  void togglePoolFavoriteNode(String poolId, String nodeId) {
    final List<String> ids =
        _state.poolFavoriteNodeIds.putIfAbsent(poolId, () => <String>[]);
    if (!ids.remove(nodeId)) ids.add(nodeId);
    if (ids.isEmpty) _state.poolFavoriteNodeIds.remove(poolId);
    _persist();
  }

  /// Which favorite scopes apply to [nodeId] inside [poolId].
  FavoriteScope favoriteScopeOf(String poolId, String nodeId) {
    final bool global = isFavoriteNode(nodeId);
    final bool pool = isPoolFavoriteNode(poolId, nodeId);
    if (global && pool) return FavoriteScope.both;
    if (global) return FavoriteScope.global;
    if (pool) return FavoriteScope.poolOnly;
    return FavoriteScope.none;
  }

  void setGroupSelection(String groupId, String exitId) {
    _state.groupSelections[groupId] = exitId;
    _persist();
  }

  /// Records probe results (node id -> latency ms, null = failed)
  /// and persists them. This is the single shared latency store
  /// every page reads （首页路线行 / 代理页节点列表 / 工具页测速
  /// 抽屉）, so a speed test anywhere shows up everywhere and
  /// survives restarts. Each record also appends to the node's
  /// [NodeLatency.history] (capped, oldest dropped) for the
  /// average/min/jitter summary. Info pseudo-nodes are never
  /// recorded.
  void recordLatencies(
    Map<String, int?> results, {
    String source = 'tcp',
    Map<String, DateTime>? checkedAts,
  }) {
    _recordLatencies(
      <String, ({int? ms, String? error})>{
        for (final MapEntry<String, int?> e in results.entries)
          e.key: (ms: e.value, error: null),
      },
      source: source,
      checkedAts: checkedAts,
    );
  }

  /// [recordLatencies] for full [ProbeResult]s: keeps the failure
  /// reason (so 超时 vs 未连通 survives a restart) and skips
  /// UDP-unsupported results entirely — TCP probing cannot measure
  /// those nodes, so it must not overwrite a good urltest value
  /// with a fake failure.
  void recordProbeResults(
    Map<String, ProbeResult> results, {
    String source = 'tcp',
    Map<String, DateTime>? checkedAts,
  }) {
    _recordLatencies(
      <String, ({int? ms, String? error})>{
        for (final MapEntry<String, ProbeResult> e in results.entries)
          if (!e.value.unsupported)
            e.key: (ms: e.value.latencyMs, error: e.value.error),
      },
      source: source,
      checkedAts: checkedAts,
    );
  }

  /// [recordLatencies] with explicit failure reasons, for callers
  /// that know why a probe failed (kernel urltest timeouts).
  /// [checkedAts] carries each result's real measurement time
  /// when the caller knows it (kernel group reports): a stale
  /// report must never overwrite a newer measurement.
  void recordLatencyOutcomes(
    Map<String, ({int? ms, String? error})> results, {
    required String source,
    Map<String, DateTime>? checkedAts,
  }) =>
      _recordLatencies(results, source: source, checkedAts: checkedAts);

  void _recordLatencies(
    Map<String, ({int? ms, String? error})> results, {
    required String source,
    Map<String, DateTime>? checkedAts,
  }) {
    if (results.isEmpty) return;
    // Info + xhttp nodes never record latency: a stale probe
    // result must not resurrect them as measured exits.
    final Set<String> infoIds = <String>{
      for (final ProxyNode n in allNodes)
        if ((n.isInfoNode &&
                !(_state.nodeOverrides[n.id]?.forceUsable ?? false)) ||
            n.isXhttpNode)
          n.id,
    };
    final DateTime now = DateTime.now();
    bool changedAny = false;
    results.forEach((String id, ({int? ms, String? error}) r) {
      if (infoIds.contains(id)) return;
      final NodeLatency? previous = _state.nodeLatencies[id];
      DateTime at = checkedAts?[id] ?? now;
      // Second-granular kernel stamps: a stored record inside
      // the report's second is not definitely newer; keep the
      // headline clock monotonic instead of dropping the write.
      if (previous?.checkedAt != null &&
          at.isBefore(previous!.checkedAt!) &&
          previous.checkedAt!.difference(at) < const Duration(seconds: 1)) {
        at = previous.checkedAt!;
      }
      // Stale report guard: an older measurement (e.g. a kernel
      // group report stamped before a per-node success landed)
      // never overwrites the newer headline, success or failure.
      // Equal stamps are the same round's double-report and the
      // duplicate check below handles them.
      if (previous?.checkedAt != null && at.isBefore(previous!.checkedAt!)) {
        return;
      }
      final List<NodeLatencySample> history = <NodeLatencySample>[
        ...?previous?.history,
      ];
      // The kernel urltest path reports each delay twice in quick
      // succession (group event + round result); an identical
      // sample within 2 s is the same measurement, not a new one.
      final NodeLatencySample? last = history.lastOrNull;
      final bool duplicate = last != null &&
          last.latencyMs == r.ms &&
          last.source == source &&
          at.difference(last.checkedAt).abs() < const Duration(seconds: 2);
      if (!duplicate) {
        history.add(NodeLatencySample(
          checkedAt: at,
          latencyMs: r.ms,
          source: source,
          error: r.error,
        ));
      }
      // A single failure is not yet evidence of death: it must
      // not overwrite a still-fresh good measurement (one
      // congested sweep used to blank every node's latency).
      // The failure lands in history; only a second consecutive
      // failure (a failure sample already recorded after the
      // good headline) confirms it and takes the headline over,
      // as does any failure once the good value is over an hour
      // old. Probe paths also retest once before reporting, so
      // a confirmed failure normally arrives as the second one.
      final bool priorFailureSinceSuccess = previous != null &&
          previous.checkedAt != null &&
          history.any((NodeLatencySample sample) =>
              sample.latencyMs == null &&
              sample.checkedAt.isAfter(previous.checkedAt!) &&
              // The same round's double-report (group event +
              // round result, <2 s apart) is one measurement,
              // not a confirmation.
              (at.difference(sample.checkedAt) >= const Duration(seconds: 2) ||
                  sample.error != r.error));
      if (r.ms == null &&
          previous != null &&
          previous.ok &&
          previous.checkedAt != null &&
          at.difference(previous.checkedAt!) < const Duration(hours: 1) &&
          !priorFailureSinceSuccess) {
        _state.nodeLatencies[id] = NodeLatency(
          latencyMs: previous.latencyMs,
          checkedAt: previous.checkedAt,
          source: previous.source,
          error: null,
          history: history,
        );
      } else {
        _state.nodeLatencies[id] = NodeLatency(
          latencyMs: r.ms,
          checkedAt: at,
          source: source,
          error: r.error,
          history: history,
        );
      }
      changedAny = true;
    });
    // Batch落账一次通知： a whole sweep lands with one persist /
    // notify, and a batch that changed nothing (all stale /
    // info nodes) notifies nobody.
    if (!changedAny) return;
    _latencyRevision++;
    _persist();
  }

  NodeLatency? latencyOf(String nodeId) => _state.nodeLatencies[nodeId];

  /// Chain proxy front node for [nodeId]; null clears it.
  /// Setting a single front supersedes any multi-hop chain
  /// override for the node.
  void setNodeDetour(String nodeId, String? detourNodeId) {
    _state.nodeChainHops.remove(nodeId);
    if (detourNodeId == null || detourNodeId.isEmpty) {
      _state.nodeDetours.remove(nodeId);
    } else {
      _state.nodeDetours[nodeId] = detourNodeId;
    }
    _persist();
  }

  /// Upstream chain hops for [nodeId]: the stored multi-hop
  /// override, else the legacy single detour as one hop, else
  /// empty (chain off / direct).
  List<ChainHop> nodeChainHopsOf(String nodeId) {
    final List<ChainHop>? hops = _state.nodeChainHops[nodeId];
    if (hops != null && hops.isNotEmpty) return List<ChainHop>.of(hops);
    return legacyChainHops(chainNodeId: _state.nodeDetours[nodeId]);
  }

  /// Saves [nodeId]'s upstream chain. Empty [hops] = chain off:
  /// no upstream at all (the legacy detour goes too). A single
  /// node hop mirrors into nodeDetours for older builds; a
  /// chain containing an inherit hop keeps the legacy detour as
  /// the node's own front that inherit resolves to; any other
  /// chain replaces the legacy detour outright.
  void setNodeChainHops(String nodeId, List<ChainHop> hops) {
    if (hops.isEmpty) {
      _state.nodeChainHops.remove(nodeId);
      _state.nodeDetours.remove(nodeId);
    } else {
      _state.nodeChainHops[nodeId] = List<ChainHop>.of(hops);
      if (hops.length == 1 && hops.single.mode == ChainFrontMode.node) {
        _state.nodeDetours[nodeId] = hops.single.nodeId!;
      } else if (!hops.any((ChainHop h) => h.mode == ChainFrontMode.inherit)) {
        _state.nodeDetours.remove(nodeId);
      }
    }
    _persist();
  }

  /// Engine route (B) writes profile edits (preset switch, pool
  /// selector, rule-set refs) back through here so there is exactly
  /// one persisted copy of the active profile.
  void setActiveProfile(RoutingProfile? profile) {
    _state.activeProfile = profile;
    _persist();
  }

  void setLanShare({
    required bool enabled,
    required int port,
    required bool authEnabled,
    String username = '',
    String password = '',
  }) {
    // LAN authentication is mandatory: [authEnabled] is accepted
    // for call-site compatibility but always persisted on, and
    // blank credentials are filled with generated defaults
    // (secure random, never a timestamp) so enabling sharing
    // can never compile into an open LAN proxy. The compiler
    // independently fails closed on incomplete credentials.
    if (username.trim().isEmpty) username = 'skylane';
    if (password.isEmpty) {
      password = generateRandomPassword();
    }
    settings
      ..lanShareEnabled = enabled
      ..lanPort = port
      ..lanAuthEnabled = true
      ..lanUsername = username
      ..lanPassword = password;
    _persist();
  }

  /// Public wrapper so UI menus can change the remembered scope.
  /// A per-subscription change (the card menu's 更新方式） must not
  /// overwrite the global last choice used for future imports.
  void rememberScope(String scope, [String? subscriptionId]) {
    _rememberScope(scope,
        subscriptionId: subscriptionId, global: subscriptionId == null);
    _persist();
  }

  void updateSubscriptionUrl(String subscriptionId, String url) {
    final int index =
        _state.subscriptions.indexWhere((s) => s.id == subscriptionId);
    if (index < 0) return;
    final Subscription old = _state.subscriptions[index];
    _state.subscriptions[index] = old.copyWith(url: url);
    _persist();
  }

  void setUpdateIntervalHours(String subscriptionId, int hours) {
    final int index =
        _state.subscriptions.indexWhere((s) => s.id == subscriptionId);
    if (index < 0) return;
    final Subscription old = _state.subscriptions[index];
    _state.subscriptions[index] = old.copyWith(updateIntervalHours: hours);
    _persist();
  }

  /// Records a scope choice. [global] also updates the last-choice
  /// default for future imports; only a real import-time choice
  /// (strategy actually present, user actually asked / ask-off
  /// default applied) may do that — updates, menu changes, plain
  /// node-only payloads and forced nodes-only entries must not
  /// clobber it.
  void _rememberScope(
    String scope, {
    String? subscriptionId,
    bool global = true,
  }) {
    scope = ImportScopeNames.normalize(scope);
    if (global) {
      settings
        ..lastImportScope = scope
        ..scopeChosenOnce = true;
    }
    if (subscriptionId != null) {
      _state.scopeBySubscriptionId[subscriptionId] = scope;
    }
  }

  /// Scope remembered for a subscription, else the global last choice.
  String? rememberedScope([String? subscriptionId]) {
    if (subscriptionId != null) {
      final String? perSource = _state.scopeBySubscriptionId[subscriptionId];
      // A persisted unknown value degrades to nodes-only, never
      // to the full strategy import (fail-closed).
      if (perSource != null) return ImportScopeNames.normalize(perSource);
    }
    return settings.scopeChosenOnce
        ? ImportScopeNames.normalize(settings.lastImportScope)
        : null;
  }

  // ------------------------------------------------------------------
  // Import
  // ------------------------------------------------------------------

  /// Only the two explicit strategy scopes map to the full
  /// policy import; anything unknown is nodes-only
  /// (fail-closed — see [ImportScopeNames.normalize]).
  ImportMode _modeOf(String scope) => switch (scope) {
        ImportScopeNames.nodesAndPools => ImportMode.nodesAndPools,
        ImportScopeNames.nodesAndStrategy ||
        ImportScopeNames.nodesAndTemplate =>
          ImportMode.nodesAndPolicies,
        _ => ImportMode.nodesOnly,
      };

  /// One staged import: everything computed, nothing committed.
  /// [incomingProfile] is the mapped profile when the scope
  /// replaces strategy/pools, null for nodes-only. Staging is
  /// pure — a failure anywhere before commit (parse timeout,
  /// deletion race, empty payload) leaves state untouched,
  /// which is what makes import/update transactional.
  // (nodes, warnings, parsedCount, skippedCount, incomingProfile)
  _StagedImport _stageScopeOutcome(
    ParseResult parsed,
    String scope,
    String profileName,
    ImportOutcome outcome, {
    String? subscriptionId,
  }) {
    final bool unknownScope = !ImportScopeNames.isKnown(scope);
    scope = ImportScopeNames.normalize(scope);
    final List<ProxyNode> kept = keepAllImportedNodes(outcome.nodes);
    final bool profileReplaced =
        scope != ImportScopeNames.nodesOnly && parsed.hasRoutingInfo;
    RoutingProfile? incoming;
    if (profileReplaced) {
      // nodesAndPools keeps the local profile (only pools are
      // imported), so its rule-set cache paths are ours and stay.
      // Every other scope's profile is provider-supplied: strip
      // foreign rule-set cache paths before it can be committed
      // as active profile / template / merge base.
      final RoutingProfile externalProfile =
          scope == ImportScopeNames.nodesAndPools
              ? outcome.profile
              : _sanitizeImportedProfile(outcome.profile);
      incoming = _remapProfileNodeIds(
        externalProfile,
        <String, String>{
          for (int i = 0; i < outcome.nodes.length; i++)
            outcome.nodes[i].id: kept[i].id,
        },
      );
      if (subscriptionId != null && scope != ImportScopeNames.nodesAndPools) {
        // Stamp a stable per-subscription identity so the
        // template list can recognise the applied template.
        incoming = incoming.copyWith(
          id: 'sub-template-$subscriptionId',
          name: profileName,
        );
      }
    }
    final int xhttpCount = kept.where((ProxyNode n) => n.isXhttpNode).length;
    final List<String> warnings = <String>[
      ...parsed.notices,
      ...parsed.errors,
      ...outcome.warnings,
      if (scope == ImportScopeNames.nodesAndTemplate && !parsed.hasRoutingInfo)
        '该订阅未检测到路由模板，已按仅节点导入',
      if (unknownScope && parsed.hasRoutingInfo) '导入方式记录无法识别，已按仅节点导入，本地策略未改动',
      if (xhttpCount > 0)
        '$xhttpCount 个节点使用 xhttp 传输：sing-box 内核不支持，'
            '已排除出出口池（参数完整保留，可导出到其他客户端）',
    ];
    return (
      nodes: kept,
      warnings: warnings,
      parsedCount: outcome.nodes.length,
      skippedCount: parsed.errors.length,
      incomingProfile: incoming,
    );
  }

  _StagedImport _stageScope(
    ParseResult parsed,
    String scope,
    String profileName, {
    String? subscriptionId,
  }) {
    final ImportOutcome outcome = applyImportMode(
      parsed,
      _modeOf(scope),
      presetProfile: _state.activeProfile,
      profileName: profileName,
      sourceSubscriptionId: subscriptionId,
    );
    return _stageScopeOutcome(
      parsed,
      scope,
      profileName,
      outcome,
      subscriptionId: subscriptionId,
    );
  }

  /// Async twin: large rule lists map in a background isolate
  /// with progress, so importing a 9k-rule Clash config does not
  /// freeze the UI.
  Future<_StagedImport> _stageScopeAsync(
    ParseResult parsed,
    String scope,
    String profileName, {
    String? subscriptionId,
    ImportProgress? onProgress,
  }) async {
    final ImportOutcome outcome = await applyImportModeAsync(
      parsed,
      _modeOf(scope),
      presetProfile: _state.activeProfile,
      profileName: profileName,
      onProgress: onProgress,
      sourceSubscriptionId: subscriptionId,
    );
    return _stageScopeOutcome(
      parsed,
      scope,
      profileName,
      outcome,
      subscriptionId: subscriptionId,
    );
  }

  /// Commits a staged profile as part of the import/update
  /// transaction. Strategy/template scopes three-way merge
  /// against the last imported snapshot so user edits survive
  /// an update; the pure incoming profile becomes the new
  /// snapshot/base. Returns merge notes for the report.
  List<String> _commitStagedProfile(
    _StagedImport staged, {
    required String scope,
    required String profileName,
    String? subscriptionId,
    Map<String, String> idRemap = const <String, String>{},
  }) {
    scope = ImportScopeNames.normalize(scope);
    final RoutingProfile? stagedProfile = staged.incomingProfile;
    // Defence in depth: a nodes-only (incl. unknown-scope)
    // import never commits a profile, whatever was staged.
    if (stagedProfile == null || scope == ImportScopeNames.nodesOnly) {
      return const <String>[];
    }
    final RoutingProfile incoming =
        _remapProfileNodeIds(stagedProfile, idRemap);
    if (subscriptionId == null || scope == ImportScopeNames.nodesAndPools) {
      _state.activeProfile = _state.activeProfile == null
          ? incoming
          : incoming.copyWith(dns: _state.activeProfile!.dns);
      return const <String>[];
    }
    final String templateId = 'sub-template-$subscriptionId';
    final SubscriptionTemplate? existing = templateOf(subscriptionId);
    final RoutingProfile? base = _state.importedProfileBases[subscriptionId] ??
        existing?.baseProfile ??
        existing?.profile;
    // First complete-strategy import has no merge baseline; the
    // incoming profile carries default DNS (provider DNS is not
    // mapped), so keep the user's current DNS settings instead
    // of silently resetting them.
    RoutingProfile merged = _state.activeProfile == null
        ? incoming
        : incoming.copyWith(dns: _state.activeProfile!.dns);
    List<String> notes = const <String>[];
    if (base != null) {
      final RoutingProfile? current = _state.activeProfile?.id == templateId
          ? _state.activeProfile
          : (existing?.profile ?? _state.activeProfile);
      if (current != null) {
        final merge = mergeImportedProfile(
          base: base,
          current: current,
          incoming: incoming,
        );
        merged = merge.profile;
        notes = merge.notes;
      }
    }
    _state.activeProfile = merged;
    _state.importedProfileBases[subscriptionId] = incoming.clone();
    final SubscriptionTemplate record = SubscriptionTemplate(
      id: templateId,
      subscriptionId: subscriptionId,
      name: profileName,
      scope: scope,
      profile: merged.clone(),
      baseProfile: incoming.clone(),
      updatedAt: DateTime.now(),
    );
    final int index = _state.subscriptionTemplates
        .indexWhere((t) => t.subscriptionId == subscriptionId);
    if (index >= 0) {
      _state.subscriptionTemplates[index] = record;
    } else {
      _state.subscriptionTemplates.insert(0, record);
    }
    return notes;
  }

  /// Resolves `dialer-proxy` / `detour` references (by node
  /// name or id) among all current nodes into chain-proxy
  /// detours. [resetNodeIds] are nodes whose previous detour
  /// this import supersedes. Unresolvable/ambiguous references
  /// warn instead of guessing.
  List<String> _applyDialerProxies(
    List<ProxyNode> nodes, {
    Set<String> resetNodeIds = const <String>{},
  }) {
    for (final String id in resetNodeIds) {
      _state.nodeDetours.remove(id);
    }
    final List<String> warnings = <String>[];
    for (final ProxyNode node in nodes) {
      final String? dialer = node.optionString('dialerProxy');
      if (dialer == null || dialer.isEmpty) continue;
      final List<ProxyNode> candidates = <ProxyNode>[
        for (final ProxyNode n in allNodes)
          if (n.id != node.id && (n.name == dialer || n.id == dialer)) n,
      ];
      if (candidates.isEmpty) {
        warnings.add('节点「${node.name}」的 dialer-proxy「$dialer」未找到对应节点，链式代理未生效');
        continue;
      }
      if (candidates.length > 1) {
        warnings.add(
          '节点「${node.name}」的 dialer-proxy「$dialer」有 ${candidates.length} 个同名节点，已用第一个',
        );
      }
      _state.nodeDetours[node.id] = candidates.first.id;
    }
    return warnings;
  }

  List<ProxyNode> _tagSubscription(
    List<ProxyNode> nodes,
    String subscriptionId,
  ) =>
      nodes.map((n) => n.copyWith(subscriptionId: subscriptionId)).toList();

  /// Fetches and parses a subscription URL without committing, so the
  /// UI can ask the import-scope question with real detection results.
  String? _proxyEndpoint(bool viaProxy) =>
      viaProxy ? '127.0.0.1:${_state.activeProfile?.mixedPort ?? 7890}' : null;

  Future<(FetchedSubscription, ParseResult)> previewUrl(
    String url, {
    bool viaProxy = false,
    ImportFormatChoice format = ImportFormatChoice.auto,
    CustomImportTemplate? customTemplate,
    String? userAgent,
    ImportProgress? onProgress,
  }) =>
      _fetchAndParse(
        url,
        viaProxy: viaProxy,
        format: format,
        customTemplate: customTemplate,
        userAgent: userAgent,
        onProgress: onProgress,
      );

  /// Fetches with the User-Agent preset for [format] (panels
  /// dispatch payload shape by UA), parses, and — when the payload
  /// is unusable or the panel gates that UA — sequentially retries
  /// with the other presets (never in parallel: panels rate-limit
  /// per token). The format/UA that worked is stamped onto the
  /// returned [FetchedSubscription] so commit/update remember it.
  Future<(FetchedSubscription, ParseResult)> _fetchAndParse(
    String url, {
    required bool viaProxy,
    required ImportFormatChoice format,
    CustomImportTemplate? customTemplate,
    String? userAgent,
    ImportProgress? onProgress,
  }) async {
    final List<ImportFormatChoice> attempts = <ImportFormatChoice>[
      format,
      ...switch (format) {
        ImportFormatChoice.singBoxJson => const <ImportFormatChoice>[
            ImportFormatChoice.clashYaml,
            ImportFormatChoice.base64,
          ],
        ImportFormatChoice.shareLinks ||
        ImportFormatChoice.base64 =>
          const <ImportFormatChoice>[
            ImportFormatChoice.clashYaml,
            ImportFormatChoice.singBoxJson,
          ],
        _ => const <ImportFormatChoice>[
            ImportFormatChoice.singBoxJson,
            ImportFormatChoice.base64,
          ],
      },
    ];
    Object? lastError;
    (FetchedSubscription, ParseResult)? lastUnusable;
    for (int i = 0; i < attempts.length; i++) {
      final ImportFormatChoice attempt = attempts[i];
      final bool isFallback = i > 0;
      onProgress?.call(
        0.02,
        isFallback ? '换一种请求格式重试（${attempt.label}）' : '下载订阅',
      );
      try {
        final FetchedSubscription fetched = await _fetcher.fetch(
          url,
          // A custom/remembered UA only applies to the first
          // attempt; fallbacks use their own presets.
          userAgent: isFallback ? null : userAgent,
          format: attempt,
          proxy: _proxyEndpoint(viaProxy),
        );
        final ParseResult parsed = await parseSubscriptionAsync(
          fetched.body,
          format: attempt,
          customTemplate:
              attempt == ImportFormatChoice.custom ? customTemplate : null,
          onProgress: onProgress,
        );
        final FetchedSubscription stamped = fetched.copyWith(
          requestedFormat: format,
          effectiveFormat: attempt,
          customTemplateId:
              attempt == ImportFormatChoice.custom ? customTemplate?.id : null,
          clearCustomTemplateId: attempt != ImportFormatChoice.custom,
        );
        // All-xhttp payload: nodes parse but none can run in
        // sing-box. Panels often serve ws/grpc variants under a
        // different UA, so treat it as unusable and try the next
        // request format before settling for excluded nodes.
        final bool hasUsableNode =
            parsed.nodes.any((ProxyNode n) => n.isUsableExit);
        if (hasUsableNode || (parsed.hasRoutingInfo && parsed.nodes.isEmpty)) {
          return (
            stamped,
            isFallback
                ? _parseWithNotice(
                    parsed,
                    '机场未按「${format.label}」返回可用内容，已改用'
                    '「${attempt.label}」请求格式并记住',
                  )
                : parsed,
          );
        }
        // Keep the first unusable payload (the requested format)
        // if every fallback is also unusable / all-xhttp.
        lastUnusable ??= (stamped, parsed);
      } on SubscriptionFetchException catch (e) {
        lastError = e;
        if (!e.retryableWithOtherUserAgent) rethrow;
      }
    }
    if (lastUnusable != null) return lastUnusable;
    throw lastError ?? SubscriptionFetchException('订阅拉取失败，请稍后重试');
  }

  ParseResult _parseWithNotice(ParseResult parsed, String notice) =>
      ParseResult(
        nodes: parsed.nodes,
        errors: parsed.errors,
        format: parsed.format,
        routingSummary: parsed.routingSummary,
        notices: <String>[notice, ...parsed.notices],
        routingData: parsed.routingData,
      );

  /// Stamps provider metadata from a fetch onto subscription meta.
  void _applyFetchedMeta(SubscriptionMeta meta, FetchedSubscription fetched) {
    meta
      ..usedBytes = fetched.usedBytes
      ..totalBytes = fetched.totalBytes
      ..expiresAt = fetched.expiresAt
      ..profileWebPageUrl = fetched.profileWebPageUrl
      ..profileUpdateIntervalHours = fetched.profileUpdateIntervalHours
      ..sourceFileName = fetched.fileName
      ..contentType = fetched.contentType
      ..finalUrl = fetched.finalUrl;
  }

  /// Commits a previewed URL import. [rememberChoice] is false for
  /// forced nodes-only entries （协议地址）: their scope is recorded
  /// for this subscription's updates but never becomes the global
  /// last choice.
  ImportReport commitUrlImport({
    required String url,
    required String name,
    required String scope,
    required FetchedSubscription fetched,
    required ParseResult parsed,
    int updateIntervalHours = 24,
    bool fetchViaProxy = false,
    bool rememberChoice = true,
    String? replaceSubscriptionId,
  }) =>
      _commitUrlImportImpl(
        url: url,
        name: name,
        scope: scope,
        fetched: fetched,
        parsed: parsed,
        updateIntervalHours: updateIntervalHours,
        fetchViaProxy: fetchViaProxy,
        rememberChoice: rememberChoice,
        replaceSubscriptionId: replaceSubscriptionId,
      );

  /// Async twin: strategy mapping runs in a background isolate
  /// with progress for large rule lists.
  Future<ImportReport> commitUrlImportAsync({
    required String url,
    required String name,
    required String scope,
    required FetchedSubscription fetched,
    required ParseResult parsed,
    int updateIntervalHours = 24,
    bool fetchViaProxy = false,
    bool rememberChoice = true,
    String? replaceSubscriptionId,
    ImportProgress? onProgress,
  }) async {
    final (String id, String displayName) =
        _commitIdentity(url, name, fetched, replaceSubscriptionId);
    final applied = await _stageScopeAsync(
      parsed,
      scope,
      displayName,
      subscriptionId: id,
      onProgress: onProgress,
    );
    return _commitUrlImportImpl(
      url: url,
      name: name,
      scope: scope,
      fetched: fetched,
      parsed: parsed,
      updateIntervalHours: updateIntervalHours,
      fetchViaProxy: fetchViaProxy,
      rememberChoice: rememberChoice,
      replaceSubscriptionId: replaceSubscriptionId,
      preApplied: applied,
      precomputedId: id,
    );
  }

  (String, String) _commitIdentity(
    String url,
    String name,
    FetchedSubscription fetched,
    String? replaceSubscriptionId,
  ) {
    final bool replacing = replaceSubscriptionId != null &&
        _state.subscriptions.any((s) => s.id == replaceSubscriptionId);
    final String id = replacing
        ? replaceSubscriptionId
        : 'sub-${DateTime.now().millisecondsSinceEpoch}-${stableNodeId(url)}';
    final String? fileStem = fetched.fileName
        ?.replaceAll(RegExp(r'\.(ya?ml|json|txt)$', caseSensitive: false), '')
        .trim();
    final String displayName = name.trim().isNotEmpty
        ? name.trim()
        : (fetched.profileTitle ??
            ((fileStem != null && fileStem.isNotEmpty) ? fileStem : null) ??
            Uri.tryParse(url)?.host ??
            '订阅');
    return (id, displayName);
  }

  ImportReport _commitUrlImportImpl({
    required String url,
    required String name,
    required String scope,
    required FetchedSubscription fetched,
    required ParseResult parsed,
    int updateIntervalHours = 24,
    bool fetchViaProxy = false,
    bool rememberChoice = true,
    String? replaceSubscriptionId,
    _StagedImport? preApplied,
    String? precomputedId,
  }) {
    final int replaceIndex = replaceSubscriptionId == null
        ? -1
        : _state.subscriptions.indexWhere((s) => s.id == replaceSubscriptionId);
    final List<ProxyNode> replacedNodes =
        replaceIndex >= 0 ? _state.subscriptions[replaceIndex].nodes : const [];
    final (String id, String displayName) = precomputedId != null
        ? (
            precomputedId,
            _commitIdentity(url, name, fetched, replaceSubscriptionId).$2
          )
        : _commitIdentity(url, name, fetched, replaceSubscriptionId);
    // Transaction: everything above staging is pure; the
    // first state mutation happens only after the payload is
    // known usable, and profile/template/meta/scope commit
    // together below with a single persist.
    if (parsed.nodes.isEmpty && !parsed.hasRoutingInfo) {
      throw SubscriptionFetchException(
        '导入失败：未解析到节点'
        '${parsed.errors.isEmpty ? '' : '（${sanitizeParseError(parsed.errors.first)}）'}',
      );
    }
    final _StagedImport staged = preApplied ??
        _stageScope(parsed, scope, displayName, subscriptionId: id);
    final List<ProxyNode> nodes = staged.nodes;
    final List<String> warnings = List<String>.of(staged.warnings);
    // Ids must also be unique against nodes already on device
    // (manual / other subscriptions), not just within this batch.
    // A replace import additionally inherits node identity from
    // the subscription it replaces (same reconcile as update):
    // without it a renamed node got a fresh parser id and its
    // pool membership / favourites / latency were cleaned as
    // stale even though the endpoint never changed.
    final Set<String> reservedIds = <String>{
      for (final ProxyNode n in allNodes)
        if (!replacedNodes.contains(n)) n.id,
    };
    final (List<ProxyNode> uniqueNodes, Map<String, String> idRemap) =
        replaceIndex >= 0
            ? _reconcileNodeIds(replacedNodes, nodes, reservedIds: reservedIds)
            : _uniquifyNodeIds(nodes, reservedIds);
    // Provider-suggested refresh interval wins over the generic
    // daily default, but never over an explicit user choice / off.
    final int? providerInterval = fetched.profileUpdateIntervalHours;
    final Subscription subscription = Subscription(
      id: id,
      name: displayName,
      url: url.trim(),
      updateIntervalHours:
          (providerInterval != null && updateIntervalHours == 24)
              ? providerInterval.clamp(1, 720)
              : updateIntervalHours,
      nodes: _tagSubscription(uniqueNodes, id),
      lastUpdatedAt: DateTime.now(),
      userAgent: fetched.usedCustomUserAgent ? fetched.userAgentUsed : null,
      requestFormat: fetched.effectiveFormat,
      customTemplateId: fetched.customTemplateId,
      lastImportMode: _modeOf(scope),
    );
    if (replaceIndex >= 0) {
      _state.subscriptions[replaceIndex] = subscription;
      final Set<String> survivingIds = <String>{
        for (final ProxyNode n in allNodes) n.id,
      };
      _cleanStaleNodeReferences(<String>{
        for (final ProxyNode n in replacedNodes)
          if (!survivingIds.contains(n.id)) n.id,
      });
    } else {
      _state.subscriptions.insert(0, subscription);
    }
    final SubscriptionMeta meta = SubscriptionMeta(
      formatLabel: formatLabelOf(parsed.format),
      containsStrategy: parsed.hasRoutingInfo,
      fetchViaProxy: fetchViaProxy,
    );
    _applyFetchedMeta(meta, fetched);
    _state.metaBySubscriptionId[id] = meta;
    warnings.addAll(_commitStagedProfile(
      staged,
      scope: scope,
      profileName: displayName,
      subscriptionId: id,
      idRemap: idRemap,
    ));
    warnings.addAll(_applyDialerProxies(
      _tagSubscription(uniqueNodes, id),
      resetNodeIds: <String>{for (final ProxyNode n in replacedNodes) n.id},
    ));
    _rememberScope(
      scope,
      subscriptionId: id,
      global: rememberChoice && parsed.hasRoutingInfo,
    );
    _persist();
    return ImportReport(
      nodeCount: uniqueNodes.length,
      regionCount: groupNodesByRegion(uniqueNodes).length,
      warnings: warnings,
      formatLabel: formatLabelOf(parsed.format),
      containsStrategy: parsed.hasRoutingInfo,
      parsedNodeCount: staged.parsedCount,
      skippedCount: staged.skippedCount,
    );
  }

  /// Imports pasted protocol addresses / share links / raw payload.
  /// Returns null when nothing parseable was found (warnings explain).
  /// [rememberChoice] is false for forced nodes-only entries
  /// （协议地址） so they never overwrite the global last choice.
  ImportReport? importFromText(
    String raw, {
    required String scope,
    bool rememberChoice = true,
    ImportFormatChoice format = ImportFormatChoice.auto,
    CustomImportTemplate? customTemplate,
    ParseResult? preParsed,
  }) {
    final ParseResult parsed = preParsed ??
        parseSubscription(
          raw,
          format: format,
          customTemplate: customTemplate,
        );
    if (parsed.nodes.isEmpty) return null;
    return _finishTextImport(
      parsed,
      scope,
      _stageScope(parsed, scope, '手动导入'),
      rememberChoice: rememberChoice,
    );
  }

  /// Async twin with background-isolate parse + mapping and
  /// progress for large pasted payloads.
  Future<ImportReport?> importFromTextAsync(
    String raw, {
    required String scope,
    bool rememberChoice = true,
    ImportFormatChoice format = ImportFormatChoice.auto,
    CustomImportTemplate? customTemplate,
    ParseResult? preParsed,
    ImportProgress? onProgress,
  }) async {
    final ParseResult parsed = preParsed ??
        await parseSubscriptionAsync(
          raw,
          format: format,
          customTemplate: customTemplate,
          onProgress: onProgress,
        );
    if (parsed.nodes.isEmpty) return null;
    final applied = await _stageScopeAsync(
      parsed,
      scope,
      '手动导入',
      onProgress: onProgress,
    );
    return _finishTextImport(
      parsed,
      scope,
      applied,
      rememberChoice: rememberChoice,
    );
  }

  ImportReport? _finishTextImport(
    ParseResult parsed,
    String scope,
    _StagedImport staged, {
    required bool rememberChoice,
  }) {
    final List<ProxyNode> nodes = staged.nodes;
    final List<String> warnings = List<String>.of(staged.warnings);
    final int parsedCount = staged.parsedCount;
    final int skippedCount = staged.skippedCount;
    // No de-duplication, against the batch or existing manual
    // nodes: every pasted node is added. Names / ids are only
    // uniquified against existing manual nodes so id-keyed stores
    // never merge two kept nodes.
    final Set<String> usedNames = <String>{
      for (final ProxyNode n in _state.manualNodes) n.name,
    };
    final Set<String> usedIds = <String>{
      for (final ProxyNode n in allNodes) n.id,
    };
    final List<ProxyNode> added = <ProxyNode>[];
    final Map<String, String> idRemap = <String, String>{};
    for (final ProxyNode n in nodes) {
      String name = n.name;
      if (!usedNames.add(name)) {
        int suffix = 2;
        while (!usedNames.add('$name $suffix')) {
          suffix++;
        }
        name = '$name $suffix';
      }
      String id = n.id;
      if (!usedIds.add(id)) {
        int suffix = 2;
        while (!usedIds.add('$id-$suffix')) {
          suffix++;
        }
        id = '$id-$suffix';
      }
      idRemap[n.id] = id;
      final ProxyNode addedNode = (id == n.id && name == n.name)
          ? n
          : ProxyNode(
              id: id,
              name: name,
              protocol: n.protocol,
              server: n.server,
              port: n.port,
              password: n.password,
              uuid: n.uuid,
              method: n.method,
              region: n.region,
              tags: List<String>.of(n.tags),
              subscriptionId: n.subscriptionId,
              options: Map<String, dynamic>.of(n.options),
            );
      added.add(addedNode);
      _state.manualNodes.add(addedNode);
    }
    warnings.addAll(_commitStagedProfile(
      staged,
      scope: scope,
      profileName: '手动导入',
      idRemap: idRemap,
    ));
    warnings.addAll(_applyDialerProxies(added));
    if (rememberChoice && parsed.hasRoutingInfo) {
      _rememberScope(scope);
    }
    _persist();
    return ImportReport(
      nodeCount: nodes.length,
      regionCount: groupNodesByRegion(nodes).length,
      warnings: warnings,
      formatLabel: formatLabelOf(parsed.format),
      containsStrategy: parsed.hasRoutingInfo,
      parsedNodeCount: parsedCount,
      skippedCount: skippedCount,
    );
  }

  /// Adds/replaces one manual node (form / endpoint).
  void addManualNode(ProxyNode node) {
    _state.manualNodes.removeWhere((n) => n.id == node.id);
    _state.manualNodes.insert(0, node);
    _persist();
  }

  void removeManualNode(String nodeId) {
    deleteNodes(<String>{nodeId});
  }

  // ------------------------------------------------------------------
  // Update / delete / enable
  // ------------------------------------------------------------------

  /// Re-fetches a subscription and replaces its nodes wholesale:
  /// the old nodes of this subscription are cleared and the new
  /// payload's nodes (all of them, no de-dupe) take their place.
  /// Manual / self-built nodes and other subscriptions are never
  /// touched. A failed fetch/parse keeps the old nodes. Honours
  /// [scope] (the remembered choice unless the UI asked again).
  /// Pre-update rollback snapshot for [subscriptionId], null
  /// when the subscription was never updated (or was deleted).
  SubscriptionRollback? subscriptionRollbackOf(String subscriptionId) =>
      _state.subscriptionRollbacks[subscriptionId];

  /// Rolls [subscriptionId] back to before its last update:
  /// nodes, meta, active profile, template / merge base and the
  /// node-reference maps all return to the captured state. The
  /// state being replaced becomes the new rollback snapshot, so
  /// rolling back again re-applies the update (toggle).
  /// Returns false when there is nothing to roll back to.
  bool rollbackSubscriptionUpdate(String subscriptionId) {
    final SubscriptionRollback? snap =
        _state.subscriptionRollbacks[subscriptionId];
    final int index =
        _state.subscriptions.indexWhere((s) => s.id == subscriptionId);
    if (snap == null || index < 0) return false;
    final SubscriptionRollback current =
        _captureSubscriptionRollback(_state.subscriptions[index]);
    _state.subscriptions[index] = snap.subscription;
    if (snap.meta != null) {
      _state.metaBySubscriptionId[subscriptionId] = snap.meta!;
    }
    _state.activeProfile = snap.activeProfile?.clone();
    _state.subscriptionTemplates
        .removeWhere((t) => t.subscriptionId == subscriptionId);
    if (snap.template != null) {
      _state.subscriptionTemplates.insert(0, snap.template!);
    }
    if (snap.importedBase != null) {
      _state.importedProfileBases[subscriptionId] = snap.importedBase!.clone();
    } else {
      _state.importedProfileBases.remove(subscriptionId);
    }
    _state.favoriteNodeIds
      ..clear()
      ..addAll(snap.favoriteNodeIds);
    _state.poolFavoriteNodeIds
      ..clear()
      ..addAll(snap.poolFavoriteNodeIds.map(
        (k, v) => MapEntry<String, List<String>>(k, List<String>.of(v)),
      ));
    _state.groupSelections
      ..clear()
      ..addAll(snap.groupSelections);
    _state.nodeDetours
      ..clear()
      ..addAll(snap.nodeDetours);
    _state.nodeChainHops
      ..clear()
      ..addAll(snap.nodeChainHops.map(
        (k, v) => MapEntry<String, List<ChainHop>>(k, List<ChainHop>.of(v)),
      ));
    _state.nodeLatencies
      ..clear()
      ..addAll(snap.nodeLatencies);
    _latencyRevision++;
    _state.nodeOverrides
      ..clear()
      ..addAll(snap.nodeOverrides);
    settings.selectedNodeId = snap.selectedNodeId;
    _state.subscriptionRollbacks[subscriptionId] = current;
    _bumpGeneration(subscriptionId);
    _persist();
    return true;
  }

  /// Deep-copied snapshot of everything an update of
  /// [subscription] can rewrite, for [rollbackSubscriptionUpdate].
  SubscriptionRollback _captureSubscriptionRollback(
    Subscription subscription,
  ) {
    final SubscriptionTemplate? template = templateOf(subscription.id);
    return SubscriptionRollback(
      subscription: Subscription.fromJson(subscription.toJson()),
      capturedAt: DateTime.now(),
      meta: _state.metaBySubscriptionId[subscription.id] == null
          ? null
          : SubscriptionMeta.fromJson(
              _state.metaBySubscriptionId[subscription.id]!.toJson()),
      activeProfile: _state.activeProfile == null
          ? null
          : _cloneProfileExact(_state.activeProfile!),
      template: template == null
          ? null
          : SubscriptionTemplate.fromJson(template.toJson()),
      importedBase: _state.importedProfileBases[subscription.id]?.clone(),
      favoriteNodeIds: List<String>.of(_state.favoriteNodeIds),
      poolFavoriteNodeIds: _state.poolFavoriteNodeIds.map(
        (k, v) => MapEntry<String, List<String>>(k, List<String>.of(v)),
      ),
      groupSelections: Map<String, String>.of(_state.groupSelections),
      nodeDetours: Map<String, String>.of(_state.nodeDetours),
      nodeChainHops: _state.nodeChainHops.map(
        (k, v) => MapEntry<String, List<ChainHop>>(k, List<ChainHop>.of(v)),
      ),
      nodeLatencies: _state.nodeLatencies.map(
        (k, v) =>
            MapEntry<String, NodeLatency>(k, NodeLatency.fromJson(v.toJson())),
      ),
      nodeOverrides: Map<String, NodeOverride>.of(_state.nodeOverrides),
      selectedNodeId: settings.selectedNodeId,
    );
  }

  Future<ImportReport> updateSubscription(
    Subscription subscription, {
    required String scope,
    ImportProgress? onProgress,
    Future<bool> Function(SubscriptionUpdateDiff diff)? confirmUpdate,
  }) async {
    if (_isUpdateInFlight(subscription.id)) {
      throw SubscriptionFetchException('该订阅正在更新中，请稍候');
    }
    _updateInFlightSince[subscription.id] = DateTime.now();
    final int generation = _generationOf(subscription.id);
    final SubscriptionMeta meta = metaOf(subscription.id);
    try {
      CustomImportTemplate? customTemplate;
      if (subscription.requestFormat == ImportFormatChoice.custom) {
        for (final CustomImportTemplate t in _state.customImportTemplates) {
          if (t.id == subscription.customTemplateId) customTemplate = t;
        }
      }
      final (FetchedSubscription fetched, ParseResult parsed) =
          await _fetchAndParse(
        subscription.url,
        viaProxy: meta.fetchViaProxy,
        format: subscription.requestFormat,
        customTemplate: customTemplate,
        userAgent: subscription.userAgent,
        onProgress: onProgress,
      );
      if (parsed.nodes.isEmpty) {
        throw SubscriptionFetchException(
          '更新失败：未解析到节点'
          '${parsed.errors.isEmpty ? '' : '（${sanitizeParseError(parsed.errors.first)}）'}',
        );
      }
      // Sudden-drop guard: a panel hiccup / partial payload /
      // wrong-format response can parse to a handful of nodes and
      // would wholesale-replace a healthy subscription, orphaning
      // pool membership and favourites. When the payload loses
      // more than half of a non-trivial node list, keep the old
      // nodes and fail the update instead. A genuine shrink this
      // large can still be applied deliberately via 替换导入
      // (replace import), which does not pass through here.
      final int previousCount = _state.subscriptions
              .where((s) => s.id == subscription.id)
              .map((s) => s.nodes.length)
              .firstOrNull ??
          subscription.nodes.length;
      if (previousCount >= 10 && parsed.nodes.length * 2 < previousCount) {
        throw SubscriptionFetchException(
          '更新已取消：新内容只有 ${parsed.nodes.length} 个节点，'
          '远少于现在的 $previousCount 个，疑似机场返回异常或内容不完整，'
          '已保留原节点。如确认机场确实删减了节点，请用替换导入强制更新',
        );
      }
      // Staging is pure: nothing has mutated yet, so a delete
      // racing the fetch/parse can still abort cleanly below.
      final _StagedImport staged = await _stageScopeAsync(
        parsed,
        scope,
        subscription.name,
        subscriptionId: subscription.id,
        onProgress: onProgress,
      );
      final List<ProxyNode> parsedNodes = staged.nodes;
      final List<String> warnings = List<String>.of(staged.warnings);
      int index =
          _state.subscriptions.indexWhere((s) => s.id == subscription.id);
      if (index < 0 || _generationOf(subscription.id) != generation) {
        throw SubscriptionFetchException('订阅已被删除，更新已取消');
      }
      // Commit against the current record, not the possibly
      // stale object captured at start (rename/interval edits
      // made during the fetch survive).
      Subscription current = _state.subscriptions[index];
      final List<ProxyNode> previousNodes = _state.subscriptions[index].nodes;
      // Diff preview （差异预览）: computed against the staged
      // payload before anything mutates; cancelling here leaves
      // nodes, profile and meta exactly as they were (and does
      // not record an update error).
      final SubscriptionUpdateDiff updateDiff =
          diffSubscriptionNodes(previousNodes, parsedNodes);
      if (confirmUpdate != null && !await confirmUpdate(updateDiff)) {
        if (_generationOf(subscription.id) != generation) {
          throw SubscriptionFetchException('订阅已被删除，更新已取消');
        }
        return ImportReport(
          nodeCount: previousNodes.length,
          regionCount: groupNodesByRegion(previousNodes).length,
          warnings: const <String>[],
          formatLabel: formatLabelOf(parsed.format),
          containsStrategy: parsed.hasRoutingInfo,
          previousNodeCount: previousNodes.length,
          updateDiff: updateDiff,
          cancelled: true,
        );
      }
      // The preview dialog awaited: re-locate the record (a
      // rename during the dialog survives; a delete aborts).
      index = _state.subscriptions.indexWhere((s) => s.id == subscription.id);
      if (index < 0 || _generationOf(subscription.id) != generation) {
        throw SubscriptionFetchException('订阅已被删除，更新已取消');
      }
      current = _state.subscriptions[index];
      // Rollback snapshot （更新回滚）: captured pre-commit on
      // every update, manual or automatic.
      _state.subscriptionRollbacks[subscription.id] =
          _captureSubscriptionRollback(current);
      // Carry ids over for nodes that are still the same endpoint
      // (parser ids hash name@server:port, so a rename or an
      // option change would otherwise orphan pool membership,
      // latency history and favourites). Identical duplicates each
      // take a distinct previous copy, in order. Unmatched new
      // nodes keep their fresh ids, uniquified against manual /
      // other-subscription ids.
      final (List<ProxyNode> nodes, Map<String, String> idRemap) =
          _reconcileNodeIds(
        previousNodes,
        parsedNodes,
        reservedIds: <String>{
          for (final Subscription other in _state.subscriptions)
            if (other.id != subscription.id)
              for (final ProxyNode n in other.nodes) n.id,
          for (final ProxyNode n in _state.manualNodes) n.id,
        },
      );
      _state.subscriptions[index] = current.copyWith(
        nodes: _tagSubscription(nodes, subscription.id),
        lastUpdatedAt: DateTime.now(),
        userAgent: fetched.usedCustomUserAgent ? fetched.userAgentUsed : null,
        clearUserAgent: !fetched.usedCustomUserAgent,
        requestFormat: fetched.effectiveFormat,
        customTemplateId: fetched.customTemplateId,
        clearCustomTemplateId: fetched.customTemplateId == null,
        lastImportMode: _modeOf(scope),
      );
      _applyFetchedMeta(meta, fetched);
      meta
        ..formatLabel = formatLabelOf(parsed.format)
        ..containsStrategy = parsed.hasRoutingInfo
        ..lastError = null;
      // Old nodes the new payload no longer contains are gone;
      // clean references to them (exit pools / picks / favourites /
      // detours / latency) unless the same id still exists as a
      // manual or other-subscription node. Reconciled nodes keep
      // their id, so their references survive untouched.
      final Set<String> survivingIds = <String>{
        for (final ProxyNode n in allNodes) n.id,
      };
      final Set<String> removedIds = <String>{
        for (final ProxyNode n in previousNodes)
          if (!survivingIds.contains(n.id)) n.id,
      };
      final int staleCleaned = _cleanStaleNodeReferences(removedIds);
      warnings.addAll(_commitStagedProfile(
        staged,
        scope: scope,
        profileName: current.name,
        subscriptionId: subscription.id,
        idRemap: idRemap,
      ));
      warnings.addAll(_applyDialerProxies(
        _tagSubscription(nodes, subscription.id),
        resetNodeIds: <String>{
          for (final ProxyNode n in previousNodes) n.id,
          for (final ProxyNode n in nodes) n.id,
        },
      ));
      // An update re-applies the remembered choice; it is not a new
      // choice and must not move the global last-choice default.
      _rememberScope(scope, subscriptionId: subscription.id, global: false);
      _persist();
      return ImportReport(
        nodeCount: nodes.length,
        regionCount: groupNodesByRegion(nodes).length,
        warnings: warnings,
        formatLabel: formatLabelOf(parsed.format),
        containsStrategy: parsed.hasRoutingInfo,
        parsedNodeCount: staged.parsedCount,
        skippedCount: staged.skippedCount,
        previousNodeCount: previousNodes.length,
        staleReferencesCleaned: staleCleaned,
        updateDiff: updateDiff,
      );
    } catch (e) {
      // Only record the failure when this subscription still
      // exists as the same incarnation; a deleted subscription
      // must not get meta/profile resurrected by a late error.
      if (_generationOf(subscription.id) == generation &&
          _state.subscriptions.any((s) => s.id == subscription.id)) {
        meta.lastError = sanitizeParseError(e.toString());
        _persist();
      }
      rethrow;
    } finally {
      _updateInFlightSince.remove(subscription.id);
    }
  }

  /// Reuses previous node ids for updated nodes that are the same
  /// endpoint (full config identity first, then a unique
  /// name+protocol+server+port match for option changes), so an
  /// update does not orphan pool membership / latency / favourites
  /// when the parser-derived id moved. Ids are uniquified within
  /// the result.
  (List<ProxyNode>, Map<String, String>) _reconcileNodeIds(
    List<ProxyNode> previous,
    List<ProxyNode> next, {
    Set<String> reservedIds = const <String>{},
  }) {
    final List<ProxyNode> pool = List<ProxyNode>.of(previous);
    ProxyNode? take(bool Function(ProxyNode) test) {
      final int i = pool.indexWhere(test);
      return i < 0 ? null : pool.removeAt(i);
    }

    final Set<String> usedIds = <String>{...reservedIds};
    final List<ProxyNode> out = <ProxyNode>[];
    final Map<String, String> remap = <String, String>{};
    for (final ProxyNode n in next) {
      final String key = nodeConfigIdentityKey(n);
      final ProxyNode? same = take(
            (ProxyNode o) => nodeConfigIdentityKey(o) == key,
          ) ??
          take(
            (ProxyNode o) =>
                o.name == n.name &&
                o.protocol == n.protocol &&
                o.server.toLowerCase() == n.server.toLowerCase() &&
                o.port == n.port,
          ) ??
          // Endpoint moved: unique name+protocol keeps the id
          // (mirrors the diff preview's 变更 classification).
          (pool
                      .where((ProxyNode o) =>
                          o.name == n.name && o.protocol == n.protocol)
                      .length ==
                  1
              ? take(
                  (ProxyNode o) => o.name == n.name && o.protocol == n.protocol)
              : null);
      String id = same?.id ?? n.id;
      if (!usedIds.add(id)) {
        int suffix = 2;
        while (!usedIds.add('$id-$suffix')) {
          suffix++;
        }
        id = '$id-$suffix';
      }
      remap[n.id] = id;
      out.add(id == n.id
          ? n
          : ProxyNode(
              id: id,
              name: n.name,
              protocol: n.protocol,
              server: n.server,
              port: n.port,
              password: n.password,
              uuid: n.uuid,
              method: n.method,
              region: n.region,
              tags: List<String>.of(n.tags),
              subscriptionId: n.subscriptionId,
              options: Map<String, dynamic>.of(n.options),
            ));
    }
    return (out, remap);
  }

  /// Uniquifies [nodes]' ids against [reservedIds] (and each
  /// other), returning the nodes plus an old-id -> new-id remap.
  (List<ProxyNode>, Map<String, String>) _uniquifyNodeIds(
    List<ProxyNode> nodes,
    Set<String> reservedIds,
  ) {
    final Set<String> usedIds = <String>{...reservedIds};
    final List<ProxyNode> out = <ProxyNode>[];
    final Map<String, String> remap = <String, String>{};
    for (final ProxyNode n in nodes) {
      String id = n.id;
      if (!usedIds.add(id)) {
        int suffix = 2;
        while (!usedIds.add('$id-$suffix')) {
          suffix++;
        }
        id = '$id-$suffix';
      }
      remap[n.id] = id;
      out.add(id == n.id
          ? n
          : ProxyNode(
              id: id,
              name: n.name,
              protocol: n.protocol,
              server: n.server,
              port: n.port,
              password: n.password,
              uuid: n.uuid,
              method: n.method,
              region: n.region,
              tags: List<String>.of(n.tags),
              subscriptionId: n.subscriptionId,
              options: Map<String, dynamic>.of(n.options),
            ));
    }
    return (out, remap);
  }

  RoutingProfile _remapProfileNodeIds(
    RoutingProfile profile,
    Map<String, String> remap,
  ) {
    if (remap.entries.every((e) => e.key == e.value)) return profile;
    String mapId(String id) => remap[id] ?? id;
    List<String> mapIds(List<String> ids) {
      final Set<String> seen = <String>{};
      return <String>[
        for (final String id in ids)
          if (seen.add(mapId(id))) mapId(id),
      ];
    }

    ExitPool remapPool(ExitPool pool) => pool.copyWith(
          nodeIds: mapIds(pool.nodeIds),
          excludedNodeIds: mapIds(pool.excludedNodeIds),
          chainHops: <ChainHop>[
            for (final ChainHop hop in pool.chainHops)
              hop.mode == ChainFrontMode.node
                  ? ChainHop.node(mapId(hop.nodeId!))
                  : hop,
          ],
          selectedNodeId:
              pool.selectedNodeId == null ? null : mapId(pool.selectedNodeId!),
          clearSelectedNodeId: pool.selectedNodeId == null,
        );
    return profile.copyWith(
      pools: <ExitPool>[
        for (final ExitPool pool in profile.pools) remapPool(pool),
      ],
      // Stashed purpose pools are pool definitions too: their
      // members must follow the node-id remap or they restore
      // pointing at nodes that no longer exist.
      preservedBuiltinPools: <String, ExitPool>{
        for (final MapEntry<String, ExitPool> e
            in profile.preservedBuiltinPools.entries)
          e.key: remapPool(e.value),
      },
      policies: <FlowPolicy>[
        for (final FlowPolicy policy in profile.policies)
          policy.copyWith(
            selectedNodeId: policy.selectedNodeId == null
                ? null
                : mapId(policy.selectedNodeId!),
            clearSelectedNodeId: policy.selectedNodeId == null,
            chainHops: <ChainHop>[
              for (final ChainHop hop in policy.chainHops)
                hop.mode == ChainFrontMode.node
                    ? ChainHop.node(mapId(hop.nodeId!))
                    : hop,
            ],
          ),
      ],
    );
  }

  /// References [ids] would lose if deleted, for the confirm
  /// dialog. Only ids that still exist are counted.
  NodeDeletionImpact nodeDeletionImpact(Set<String> ids) {
    final Set<String> manualIds = <String>{
      for (final ProxyNode n in _state.manualNodes)
        if (ids.contains(n.id)) n.id,
    };
    final Set<String> subscriptionIds = <String>{
      for (final Subscription s in _state.subscriptions)
        for (final ProxyNode n in s.nodes)
          if (ids.contains(n.id)) n.id,
    };
    final Set<String> nodeIds = <String>{...manualIds, ...subscriptionIds};
    final List<String> poolNames = <String>[];
    final List<String> currentPoolNames = <String>[];
    final List<String> ruleNames = <String>[];
    final List<String> chainDescriptions = <String>[];
    int references = 0;

    void scanProfile(RoutingProfile profile) {
      void scanPool(ExitPool pool) {
        final int members = pool.nodeIds.where(nodeIds.contains).length +
            pool.chainNodeIds.where(nodeIds.contains).length;
        if (members > 0) {
          if (!poolNames.contains(pool.name)) poolNames.add(pool.name);
          references += members;
        }
        if (pool.selectedNodeId != null &&
            nodeIds.contains(pool.selectedNodeId)) {
          if (!currentPoolNames.contains(pool.name)) {
            currentPoolNames.add(pool.name);
          }
          references++;
        }
        final int front = pool.frontChainHops
            .where((ChainHop h) =>
                h.mode == ChainFrontMode.node && nodeIds.contains(h.nodeId))
            .length;
        if (front > 0) {
          chainDescriptions.add('出口池「${pool.name}」的链式前置 $front 跳');
          references += front;
        }
      }

      for (final ExitPool pool in profile.pools) {
        scanPool(pool);
      }
      for (final ExitPool pool in profile.preservedBuiltinPools.values) {
        scanPool(pool);
      }
      for (final ExitPool pool in profile.preservedScenePools.values) {
        scanPool(pool);
      }
      for (final FlowPolicy policy in profile.policies) {
        if (policy.selectedNodeId != null &&
            nodeIds.contains(policy.selectedNodeId)) {
          if (!ruleNames.contains(policy.name)) ruleNames.add(policy.name);
          references++;
        }
        final int hops = policy.chainHops
            .where((ChainHop h) =>
                h.mode == ChainFrontMode.node && nodeIds.contains(h.nodeId))
            .length;
        if (hops > 0) {
          chainDescriptions.add('规则「${policy.name}」的链式代理 $hops 跳');
          references += hops;
        }
      }
    }

    final RoutingProfile? active = _state.activeProfile;
    if (active != null) scanProfile(active);
    for (final RoutingProfile profile in _state.userScenarios) {
      scanProfile(profile);
    }
    final Map<String, String> nameById = <String, String>{
      for (final ProxyNode n in allNodes) n.id: applyNodeOverride(n).name,
    };
    for (final MapEntry<String, List<ChainHop>> e
        in _state.nodeChainHops.entries) {
      if (nodeIds.contains(e.key)) continue;
      final int hops = e.value
          .where((ChainHop h) =>
              h.mode == ChainFrontMode.node && nodeIds.contains(h.nodeId))
          .length;
      if (hops > 0) {
        chainDescriptions.add('节点「${nameById[e.key] ?? e.key}」的上游链 $hops 跳');
        references += hops;
      }
    }
    if (settings.selectedNodeId != null &&
        nodeIds.contains(settings.selectedNodeId)) {
      if (!currentPoolNames.contains('全局当前选中')) {
        currentPoolNames.add('全局当前选中');
      }
      references++;
    }
    return NodeDeletionImpact(
      nodeIds: nodeIds,
      manualCount: manualIds.length,
      subscriptionCount: subscriptionIds.difference(manualIds).length,
      poolNames: poolNames,
      currentPoolNames: currentPoolNames,
      ruleNames: ruleNames,
      chainDescriptions: chainDescriptions,
      referenceCount: references,
    );
  }

  /// Exact profile copy for undo. RoutingProfile.clone() goes
  /// through JSON, whose load migration folds a manual rule
  /// pin into a dedicated-pool clone — undo must restore the
  /// pin exactly, so copy pools/policies field-wise instead.
  RoutingProfile _cloneProfileExact(RoutingProfile profile) => profile.copyWith(
        pools: <ExitPool>[
          for (final ExitPool pool in profile.pools) pool.copyWithIdentity(),
        ],
        policies: <FlowPolicy>[
          for (final FlowPolicy policy in profile.policies) policy.copyWith(),
        ],
        preservedBuiltinPools: <String, ExitPool>{
          for (final MapEntry<String, ExitPool> e
              in profile.preservedBuiltinPools.entries)
            e.key: e.value.copyWithIdentity(),
        },
        preservedScenePools: <String, ExitPool>{
          for (final MapEntry<String, ExitPool> e
              in profile.preservedScenePools.entries)
            e.key: e.value.copyWithIdentity(),
        },
      );

  NodeDeletionSnapshot _captureNodeDeletion() => NodeDeletionSnapshot(
        manualNodes: List<ProxyNode>.of(_state.manualNodes),
        nodeOverrides: Map<String, NodeOverride>.of(_state.nodeOverrides),
        activeProfile: _state.activeProfile == null
            ? null
            : _cloneProfileExact(_state.activeProfile!),
        userScenarios: <RoutingProfile>[
          for (final RoutingProfile p in _state.userScenarios)
            _cloneProfileExact(p),
        ],
        favoriteNodeIds: List<String>.of(_state.favoriteNodeIds),
        poolFavoriteNodeIds: <String, List<String>>{
          for (final MapEntry<String, List<String>> e
              in _state.poolFavoriteNodeIds.entries)
            e.key: List<String>.of(e.value),
        },
        groupSelections: Map<String, String>.of(_state.groupSelections),
        nodeDetours: Map<String, String>.of(_state.nodeDetours),
        nodeChainHops: _state.nodeChainHops.map(
          (k, v) => MapEntry<String, List<ChainHop>>(k, List<ChainHop>.of(v)),
        ),
        nodeLatencies: Map<String, NodeLatency>.of(_state.nodeLatencies),
        selectedNodeId: settings.selectedNodeId,
      );

  /// Delete nodes for real: manual nodes are removed;
  /// subscription nodes go on the 已删除名单 (overlay
  /// [NodeOverride.deleted], beside the subscription, so an
  /// update never brings them back; restore from
  /// 全部节点 → 已删除）. References are cleaned uniformly
  /// either way. Returns the impact + an undo snapshot.
  NodeDeletionResult deleteNodes(Set<String> ids) {
    final NodeDeletionImpact impact = nodeDeletionImpact(ids);
    final NodeDeletionSnapshot snapshot = _captureNodeDeletion();
    if (impact.nodeIds.isEmpty) {
      return NodeDeletionResult(impact: impact, snapshot: snapshot);
    }
    final Set<String> manualIds = <String>{
      for (final ProxyNode n in _state.manualNodes)
        if (impact.nodeIds.contains(n.id)) n.id,
    };
    _state.manualNodes.removeWhere((n) => manualIds.contains(n.id));
    for (final String id in manualIds) {
      _state.nodeOverrides.remove(id);
    }
    for (final String id in impact.nodeIds.difference(manualIds)) {
      final NodeOverride existing =
          _state.nodeOverrides[id] ?? const NodeOverride();
      _state.nodeOverrides[id] =
          existing.copyWith(hidden: false, deleted: true);
    }
    _cleanStaleNodeReferences(impact.nodeIds);
    _persist();
    return NodeDeletionResult(impact: impact, snapshot: snapshot);
  }

  /// Undo one [deleteNodes]: manual nodes, deleted-list
  /// marks and every cleaned reference return.
  void restoreNodeDeletion(NodeDeletionSnapshot snap) {
    _state.manualNodes
      ..clear()
      ..addAll(snap.manualNodes);
    _state.nodeOverrides
      ..clear()
      ..addAll(snap.nodeOverrides);
    if (snap.activeProfile != null &&
        _state.activeProfile?.id == snap.activeProfile!.id) {
      _state.activeProfile = snap.activeProfile;
    }
    if (snap.userScenarios.length == _state.userScenarios.length) {
      for (int i = 0; i < snap.userScenarios.length; i++) {
        if (_state.userScenarios[i].id == snap.userScenarios[i].id) {
          _state.userScenarios[i] = snap.userScenarios[i];
        }
      }
    }
    _state.favoriteNodeIds
      ..clear()
      ..addAll(snap.favoriteNodeIds);
    _state.poolFavoriteNodeIds
      ..clear()
      ..addAll(snap.poolFavoriteNodeIds);
    _state.groupSelections
      ..clear()
      ..addAll(snap.groupSelections);
    _state.nodeDetours
      ..clear()
      ..addAll(snap.nodeDetours);
    _state.nodeChainHops
      ..clear()
      ..addAll(snap.nodeChainHops);
    _state.nodeLatencies
      ..clear()
      ..addAll(snap.nodeLatencies);
    _latencyRevision++;
    settings.selectedNodeId = snap.selectedNodeId;
    _persist();
  }

  /// Removes references to [removedIds] (nodes cleared by a
  /// subscription update) from exit pools / policy picks in the
  /// active profile and user scenes, plus favourite / detour /
  /// group-selection / latency / global-selection entries.
  /// Returns how many references were removed, for the update
  /// toast. Subscription templates are snapshots and are left
  /// alone; the compiler already skips unknown ids there.
  int _cleanStaleNodeReferences(Set<String> removedIds) {
    if (removedIds.isEmpty) return 0;
    int cleaned = 0;

    RoutingProfile cleanProfile(RoutingProfile profile) {
      ExitPool cleanPool(ExitPool pool) {
        List<String> keep(List<String> ids, {bool count = true}) {
          final List<String> kept = <String>[
            for (final String id in ids)
              if (!removedIds.contains(id)) id,
          ];
          if (count) cleaned += ids.length - kept.length;
          return kept;
        }

        final bool selectedGone = pool.selectedNodeId != null &&
            removedIds.contains(pool.selectedNodeId);
        if (selectedGone) cleaned++;
        final List<ChainHop> frontHops = <ChainHop>[
          for (final ChainHop hop in pool.frontChainHops)
            if (hop.mode != ChainFrontMode.node ||
                !removedIds.contains(hop.nodeId))
              hop,
        ];
        cleaned += pool.frontChainHops.length - frontHops.length;
        final List<ChainHop> chainHops = <ChainHop>[
          for (final ChainHop hop in pool.chainHops)
            if (hop.mode != ChainFrontMode.node ||
                !removedIds.contains(hop.nodeId))
              hop,
        ];
        cleaned += pool.chainHops.length - chainHops.length;
        return pool.copyWith(
          frontChainHops: frontHops,
          // Chain pools mirror node hops into nodeIds; count a
          // removed hop once (via chainHops), not twice.
          nodeIds: keep(pool.nodeIds, count: pool.chainHops.isEmpty),
          excludedNodeIds: keep(pool.excludedNodeIds),
          chainHops: chainHops,
          clearSelectedNodeId: selectedGone,
        );
      }

      final List<FlowPolicy> policies = <FlowPolicy>[];
      for (final FlowPolicy policy in profile.policies) {
        final bool selectedGone = policy.selectedNodeId != null &&
            removedIds.contains(policy.selectedNodeId);
        if (selectedGone) cleaned++;
        final List<ChainHop> hops = <ChainHop>[
          for (final ChainHop hop in policy.chainHops)
            if (hop.mode != ChainFrontMode.node ||
                !removedIds.contains(hop.nodeId))
              hop,
        ];
        cleaned += policy.chainHops.length - hops.length;
        policies.add(policy.copyWith(
          clearSelectedNodeId: selectedGone,
          chainHops: hops,
        ));
      }
      return profile.copyWith(
        pools: <ExitPool>[
          for (final ExitPool pool in profile.pools) cleanPool(pool),
        ],
        // Stashed purpose pools clean up the same way, so a
        // restored pool never points at removed nodes.
        preservedBuiltinPools: <String, ExitPool>{
          for (final MapEntry<String, ExitPool> e
              in profile.preservedBuiltinPools.entries)
            e.key: cleanPool(e.value),
        },
        preservedScenePools: <String, ExitPool>{
          for (final MapEntry<String, ExitPool> e
              in profile.preservedScenePools.entries)
            e.key: cleanPool(e.value),
        },
        policies: policies,
      );
    }

    final RoutingProfile? active = _state.activeProfile;
    if (active != null) _state.activeProfile = cleanProfile(active);
    for (int i = 0; i < _state.userScenarios.length; i++) {
      _state.userScenarios[i] = cleanProfile(_state.userScenarios[i]);
    }
    final int favoritesBefore = _state.favoriteNodeIds.length;
    _state.favoriteNodeIds.removeWhere(removedIds.contains);
    cleaned += favoritesBefore - _state.favoriteNodeIds.length;
    for (final List<String> ids in _state.poolFavoriteNodeIds.values) {
      final int before = ids.length;
      ids.removeWhere(removedIds.contains);
      cleaned += before - ids.length;
    }
    _state.poolFavoriteNodeIds
        .removeWhere((_, List<String> ids) => ids.isEmpty);
    final int groupsBefore = _state.groupSelections.length;
    _state.groupSelections
        .removeWhere((_, String id) => removedIds.contains(id));
    cleaned += groupsBefore - _state.groupSelections.length;
    final int detoursBefore = _state.nodeDetours.length;
    _state.nodeDetours.removeWhere(
      (String id, String front) =>
          removedIds.contains(id) || removedIds.contains(front),
    );
    cleaned += detoursBefore - _state.nodeDetours.length;
    // Upstream chains: drop hops pointing at removed nodes and
    // chains owned by removed nodes.
    for (final String owner in _state.nodeChainHops.keys.toList()) {
      if (removedIds.contains(owner)) {
        cleaned += _state.nodeChainHops.remove(owner)!.length;
        continue;
      }
      final List<ChainHop> hops = _state.nodeChainHops[owner]!;
      final List<ChainHop> kept = <ChainHop>[
        for (final ChainHop hop in hops)
          if (hop.mode != ChainFrontMode.node ||
              !removedIds.contains(hop.nodeId))
            hop,
      ];
      cleaned += hops.length - kept.length;
      if (kept.isEmpty) {
        _state.nodeChainHops.remove(owner);
      } else {
        _state.nodeChainHops[owner] = kept;
      }
    }
    final int latenciesBefore = _state.nodeLatencies.length;
    _state.nodeLatencies.removeWhere(
      (String id, _) => removedIds.contains(id),
    );
    cleaned += latenciesBefore - _state.nodeLatencies.length;
    if (_state.nodeLatencies.length != latenciesBefore) _latencyRevision++;
    if (settings.selectedNodeId != null &&
        removedIds.contains(settings.selectedNodeId)) {
      settings.selectedNodeId = null;
      cleaned++;
    }
    return cleaned;
  }

  /// Snapshot everything [deleteSubscription] would remove/clean,
  /// so the UI can offer 撤销. Profiles are cloned because stale-
  /// reference cleanup rewrites pool memberships inside them.
  DeletedSubscriptionSnapshot? captureSubscriptionDeletion(
    String subscriptionId,
  ) {
    final int index =
        _state.subscriptions.indexWhere((s) => s.id == subscriptionId);
    if (index < 0) return null;
    final Subscription sub = _state.subscriptions[index];
    final int templateIndex = _state.subscriptionTemplates
        .indexWhere((t) => t.subscriptionId == subscriptionId);
    return DeletedSubscriptionSnapshot(
      subscription: sub,
      index: index,
      meta: _state.metaBySubscriptionId[subscriptionId],
      scope: _state.scopeBySubscriptionId[subscriptionId],
      template: templateIndex < 0
          ? null
          : _state.subscriptionTemplates[templateIndex],
      templateIndex: templateIndex,
      activeProfileBefore: _state.activeProfile?.clone(),
      userScenariosBefore: <RoutingProfile>[
        for (final RoutingProfile p in _state.userScenarios) p.clone(),
      ],
      favoriteNodeIds: List<String>.of(_state.favoriteNodeIds),
      poolFavoriteNodeIds: <String, List<String>>{
        for (final MapEntry<String, List<String>> e
            in _state.poolFavoriteNodeIds.entries)
          e.key: List<String>.of(e.value),
      },
      groupSelections: Map<String, String>.of(_state.groupSelections),
      nodeDetours: Map<String, String>.of(_state.nodeDetours),
      nodeChainHops: _state.nodeChainHops.map(
        (k, v) => MapEntry<String, List<ChainHop>>(k, List<ChainHop>.of(v)),
      ),
      nodeLatencies: Map<String, NodeLatency>.of(_state.nodeLatencies),
      selectedNodeId: settings.selectedNodeId,
      subscriptionOrder: List<String>.of(_state.subscriptionOrder),
    );
  }

  /// Undo of [deleteSubscription]: reinsert the subscription and
  /// merge back cleaned references (favorites / selections /
  /// detours / latencies) without clobbering changes made since.
  void restoreDeletedSubscription(DeletedSubscriptionSnapshot snap) {
    if (_state.subscriptions.any((s) => s.id == snap.subscription.id)) {
      return;
    }
    // A restored subscription is a new incarnation: an update
    // started before the deletion must not land on it.
    _bumpGeneration(snap.subscription.id);
    final int at = snap.index.clamp(0, _state.subscriptions.length);
    _state.subscriptions.insert(at, snap.subscription);
    if (snap.meta != null) {
      _state.metaBySubscriptionId[snap.subscription.id] = snap.meta!;
    }
    if (snap.scope != null) {
      _state.scopeBySubscriptionId[snap.subscription.id] = snap.scope!;
    }
    if (snap.template != null &&
        !_state.subscriptionTemplates.any((t) => t.id == snap.template!.id)) {
      final int tat =
          snap.templateIndex.clamp(0, _state.subscriptionTemplates.length);
      _state.subscriptionTemplates.insert(tat, snap.template!);
    }
    // Only roll the active profile back when deletion replaced it
    // (it was this subscription's imported template); otherwise
    // merge pool memberships back by restoring the clone only if
    // the current profile is still the same scene.
    if (snap.activeProfileBefore != null &&
        _state.activeProfile?.id == snap.activeProfileBefore!.id) {
      _state.activeProfile = snap.activeProfileBefore;
    } else if (snap.activeProfileBefore?.id ==
        'sub-template-${snap.subscription.id}') {
      _state.activeProfile = snap.activeProfileBefore;
    }
    if (snap.userScenariosBefore.length == _state.userScenarios.length) {
      for (int i = 0; i < snap.userScenariosBefore.length; i++) {
        if (_state.userScenarios[i].id == snap.userScenariosBefore[i].id) {
          _state.userScenarios[i] = snap.userScenariosBefore[i];
        }
      }
    }
    for (final String id in snap.favoriteNodeIds) {
      if (!_state.favoriteNodeIds.contains(id)) {
        _state.favoriteNodeIds.add(id);
      }
    }
    snap.poolFavoriteNodeIds.forEach((String poolId, List<String> ids) {
      final List<String> current =
          _state.poolFavoriteNodeIds.putIfAbsent(poolId, () => <String>[]);
      for (final String id in ids) {
        if (!current.contains(id)) current.add(id);
      }
    });
    snap.groupSelections.forEach((String k, String v) {
      _state.groupSelections.putIfAbsent(k, () => v);
    });
    snap.nodeDetours.forEach((String k, String v) {
      _state.nodeDetours.putIfAbsent(k, () => v);
    });
    snap.nodeChainHops.forEach((String k, List<ChainHop> v) {
      _state.nodeChainHops.putIfAbsent(k, () => List<ChainHop>.of(v));
    });
    snap.nodeLatencies.forEach((String k, NodeLatency v) {
      _state.nodeLatencies.putIfAbsent(k, () => v);
    });
    _latencyRevision++;
    settings.selectedNodeId ??= snap.selectedNodeId;
    _state.subscriptionOrder
      ..clear()
      ..addAll(snap.subscriptionOrder);
    _persist();
  }

  /// Undo helper for deleting 手动添加 (all manual nodes or one):
  /// restore the captured list wholesale.
  void restoreManualNodes(List<ProxyNode> nodes) {
    _state.manualNodes
      ..clear()
      ..addAll(nodes);
    _persist();
  }

  void deleteSubscription(String subscriptionId) {
    // Deleting a subscription also removes the strategy imported
    // from it (template record + active profile when it is that
    // import): keeping a huge imported profile whose nodes are
    // gone left users with a strategy page that froze/crashed
    // and no way out. The active profile falls back to the
    // default scene; other subscriptions/scenes are untouched.
    final List<ProxyNode> removedNodes = <ProxyNode>[
      for (final Subscription s in _state.subscriptions)
        if (s.id == subscriptionId) ...s.nodes,
    ];
    // Invalidate any update still in flight for this
    // subscription: it will abort at commit instead of
    // resurrecting nodes/profile/meta after the deletion.
    _bumpGeneration(subscriptionId);
    _autoUpdateAttemptAt.remove(subscriptionId);
    _state.subscriptions.removeWhere((s) => s.id == subscriptionId);
    _state.metaBySubscriptionId.remove(subscriptionId);
    _state.scopeBySubscriptionId.remove(subscriptionId);
    _state.subscriptionRollbacks.remove(subscriptionId);
    for (final ProxyNode n in removedNodes) {
      _state.nodeOverrides.remove(n.id);
    }
    _state.importedProfileBases.remove(subscriptionId);
    _state.subscriptionTemplates
        .removeWhere((t) => t.subscriptionId == subscriptionId);
    if (_state.activeProfile?.id == 'sub-template-$subscriptionId') {
      _state.activeProfile =
          defaultProfile().copyWith(dns: _state.activeProfile!.dns);
    }
    final Set<String> survivingIds = <String>{
      for (final ProxyNode n in allNodes) n.id,
    };
    _cleanStaleNodeReferences(<String>{
      for (final ProxyNode n in removedNodes)
        if (!survivingIds.contains(n.id)) n.id,
    });
    _persist();
  }

  void setSubscriptionEnabled(String subscriptionId, bool enabled) {
    metaOf(subscriptionId).enabled = enabled;
    _persist();
  }

  void renameSubscription(String subscriptionId, String name) {
    final int index =
        _state.subscriptions.indexWhere((s) => s.id == subscriptionId);
    if (index < 0 || name.trim().isEmpty) return;
    final Subscription old = _state.subscriptions[index];
    _state.subscriptions[index] = old.copyWith(name: name.trim());
    templateOf(subscriptionId)?.name = name.trim();
    _persist();
  }
}
