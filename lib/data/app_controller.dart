/// App-wide state controller (route A): owns [StoredState], persists
/// every mutation through [AppStore], and exposes real subscription /
/// node operations to the UI. Pages listen via [ChangeNotifier].
library;

import 'package:flutter/foundation.dart';

import '../core/models.dart';
import '../core/parsers.dart';
import 'app_store.dart';
import 'subscription_service.dart';

/// UI import-scope names (kept as strings here to avoid a data->UI
/// import cycle; values mirror the page enum).
abstract final class ImportScopeNames {
  static const String nodesOnly = 'nodesOnly';
  static const String nodesAndStrategy = 'nodesAndStrategy';
  static const String nodesAndTemplate = 'nodesAndTemplate';
}

/// Outcome surfaced to the UI after an import/update.
class ImportReport {
  const ImportReport({
    required this.nodeCount,
    required this.regionCount,
    required this.duplicatesDropped,
    required this.warnings,
    required this.formatLabel,
    required this.containsStrategy,
  });

  final int nodeCount;
  final int regionCount;
  final int duplicatesDropped;
  final List<String> warnings;
  final String formatLabel;
  final bool containsStrategy;
}

class AppController extends ChangeNotifier {
  AppController({AppStore? store, SubscriptionFetcher? fetcher})
      : _store = store ?? AppStore(),
        _fetcher = fetcher ?? SubscriptionFetcher();

  final AppStore _store;
  final SubscriptionFetcher _fetcher;

  StoredState _state = StoredState();
  bool _loaded = false;
  Future<void> _saveChain = Future<void>.value();

  StoredState get state => _state;
  bool get loaded => _loaded;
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

  void deleteSubscriptionTemplate(String templateId) {
    _state.subscriptionTemplates.removeWhere((t) => t.id == templateId);
    _persist();
  }

  List<ProxyNode> get manualNodes => _state.manualNodes;
  List<ProxyNode> get allNodes => _state.allNodes;

  /// Nodes visible in the pool: enabled subscriptions + manual
  /// nodes, minus subscription info pseudo-nodes （剩余流量/到期/
  /// 官网…), which are account notices, not exits. They remain in
  /// [subscriptions] so the node list can show them marked 信息.
  List<ProxyNode> get visibleNodes => <ProxyNode>[
        for (final Subscription s in _state.subscriptions)
          if (metaOf(s.id).enabled)
            ...s.nodes.where((ProxyNode n) => !n.isInfoNode),
        ..._state.manualNodes.where((ProxyNode n) => !n.isInfoNode),
      ];

  SubscriptionMeta metaOf(String subscriptionId) =>
      _state.metaBySubscriptionId.putIfAbsent(
        subscriptionId,
        SubscriptionMeta.new,
      );

  Future<void> load() async {
    _state = await _store.load();
    _loaded = true;
    notifyListeners();
  }

  /// Serialised, fire-and-forget persistence; errors are swallowed so
  /// a disk hiccup never crashes the UI (next mutation retries).
  void _persist() {
    final StoredState snapshot = _state;
    _saveChain = _saveChain.then((_) => _store.save(snapshot)).catchError(
          (Object _) {},
        );
    notifyListeners();
  }

  /// Test hook: waits for queued saves to flush.
  Future<void> flushSaves() => _saveChain;

  // ------------------------------------------------------------------
  // Settings / selections
  // ------------------------------------------------------------------

  /// Replaces the whole state with a restored backup and persists
  /// it. The locally configured WebDAV target is kept when the
  /// backup carries no password (backups never contain one), so
  /// restoring does not lock the user out of their own sync target.
  void replaceState(StoredState restored) {
    final AppSettings local = _state.settings;
    final AppSettings incoming = restored.settings;
    if (incoming.webdavPassword.isEmpty && local.webdavPassword.isNotEmpty) {
      incoming
        ..webdavUrl = local.webdavUrl
        ..webdavUsername = local.webdavUsername
        ..webdavPassword = local.webdavPassword;
    }
    _state = restored;
    _persist();
  }

  void setThemeMode(String mode) {
    settings.themeMode = mode;
    _persist();
  }

  /// Generic settings mutation: apply, persist, notify. The engine
  /// listens and hot-reloads the kernel when a compiled setting
  /// (stack/MTU/TLS/LAN/per-app/...) actually changed.
  void updateSettings(void Function(AppSettings settings) mutate) {
    mutate(settings);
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

  bool isFavoriteNode(String nodeId) => _state.favoriteNodeIds.contains(nodeId);

  void toggleFavoriteNode(String nodeId) {
    if (!_state.favoriteNodeIds.remove(nodeId)) {
      _state.favoriteNodeIds.add(nodeId);
    }
    _persist();
  }

  void setGroupSelection(String groupId, String exitId) {
    _state.groupSelections[groupId] = exitId;
    _persist();
  }

  /// Records probe results (node id -> latency ms, null =
  /// failed/unsupported) and persists them. This is the single
  /// shared latency store every page reads （首页路线行 / 代理页节点
  /// 列表）, so a speed test anywhere shows up everywhere and
  /// survives restarts. Info pseudo-nodes are never recorded.
  void recordLatencies(Map<String, int?> results, {String source = 'tcp'}) {
    final Set<String> infoIds = <String>{
      for (final ProxyNode n in allNodes)
        if (n.isInfoNode) n.id,
    };
    final DateTime now = DateTime.now();
    results.forEach((String id, int? ms) {
      if (infoIds.contains(id)) return;
      _state.nodeLatencies[id] =
          NodeLatency(latencyMs: ms, checkedAt: now, source: source);
    });
    _persist();
  }

  NodeLatency? latencyOf(String nodeId) => _state.nodeLatencies[nodeId];

  /// Chain proxy front node for [nodeId]; null clears it.
  void setNodeDetour(String nodeId, String? detourNodeId) {
    if (detourNodeId == null || detourNodeId.isEmpty) {
      _state.nodeDetours.remove(nodeId);
    } else {
      _state.nodeDetours[nodeId] = detourNodeId;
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
    settings
      ..lanShareEnabled = enabled
      ..lanPort = port
      ..lanAuthEnabled = authEnabled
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
    _state.subscriptions[index] = Subscription(
      id: old.id,
      name: old.name,
      url: url,
      updateIntervalHours: old.updateIntervalHours,
      nodes: old.nodes,
      lastUpdatedAt: old.lastUpdatedAt,
      userAgent: old.userAgent,
      lastImportMode: old.lastImportMode,
    );
    _persist();
  }

  void setUpdateIntervalHours(String subscriptionId, int hours) {
    final int index =
        _state.subscriptions.indexWhere((s) => s.id == subscriptionId);
    if (index < 0) return;
    final Subscription old = _state.subscriptions[index];
    _state.subscriptions[index] = Subscription(
      id: old.id,
      name: old.name,
      url: old.url,
      updateIntervalHours: hours,
      nodes: old.nodes,
      lastUpdatedAt: old.lastUpdatedAt,
      userAgent: old.userAgent,
      lastImportMode: old.lastImportMode,
    );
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
      if (perSource != null) return perSource;
    }
    return settings.scopeChosenOnce ? settings.lastImportScope : null;
  }

  // ------------------------------------------------------------------
  // Import
  // ------------------------------------------------------------------

  ImportMode _modeOf(String scope) => scope == ImportScopeNames.nodesOnly
      ? ImportMode.nodesOnly
      : ImportMode.nodesAndPolicies;

  /// Applies parse + scope to produce the nodes/profile actually kept.
  (List<ProxyNode>, List<String>, int) _applyScope(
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
    );
    // Nodes-only keeps the current profile; strategy/template replace
    // it with the mapped one.
    if (scope != ImportScopeNames.nodesOnly && parsed.hasRoutingInfo) {
      RoutingProfile profile = outcome.profile;
      if (subscriptionId != null) {
        // Stamp a stable per-subscription identity so the template
        // list can recognise the applied template, and capture /
        // refresh the subscription template record shown there.
        final String templateId = 'sub-template-$subscriptionId';
        final Map<String, dynamic> json = profile.toJson()
          ..['id'] = templateId
          ..['name'] = profileName;
        profile = RoutingProfile.fromJson(json);
        _upsertSubscriptionTemplate(
          templateId: templateId,
          subscriptionId: subscriptionId,
          name: profileName,
          scope: scope,
          profile: profile.clone(),
        );
      }
      _state.activeProfile = profile;
    }
    final (List<ProxyNode> deduped, int dropped) = dedupeNodes(outcome.nodes);
    final List<String> warnings = <String>[
      ...parsed.errors,
      ...outcome.warnings,
      if (scope == ImportScopeNames.nodesAndTemplate && !parsed.hasRoutingInfo)
        '该订阅未检测到路由模板，已按仅节点导入',
    ];
    return (deduped, warnings, dropped);
  }

  void _upsertSubscriptionTemplate({
    required String templateId,
    required String subscriptionId,
    required String name,
    required String scope,
    required RoutingProfile profile,
  }) {
    final int index = _state.subscriptionTemplates
        .indexWhere((t) => t.subscriptionId == subscriptionId);
    final SubscriptionTemplate record = SubscriptionTemplate(
      id: templateId,
      subscriptionId: subscriptionId,
      name: name,
      scope: scope,
      profile: profile,
      updatedAt: DateTime.now(),
    );
    if (index >= 0) {
      _state.subscriptionTemplates[index] = record;
    } else {
      _state.subscriptionTemplates.insert(0, record);
    }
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
  }) async {
    final FetchedSubscription fetched =
        await _fetcher.fetch(url, proxy: _proxyEndpoint(viaProxy));
    return (fetched, parseSubscription(fetched.body));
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
  }) {
    final String id =
        'sub-${DateTime.now().millisecondsSinceEpoch}-${stableNodeId(url)}';
    final String displayName = name.trim().isNotEmpty
        ? name.trim()
        : (fetched.profileTitle ?? Uri.tryParse(url)?.host ?? '订阅');
    final (List<ProxyNode> nodes, List<String> warnings, int dropped) =
        _applyScope(parsed, scope, displayName, subscriptionId: id);
    final Subscription subscription = Subscription(
      id: id,
      name: displayName,
      url: url.trim(),
      updateIntervalHours: updateIntervalHours,
      nodes: _tagSubscription(nodes, id),
      lastUpdatedAt: DateTime.now(),
      lastImportMode: _modeOf(scope),
    );
    _state.subscriptions.insert(0, subscription);
    _state.metaBySubscriptionId[id] = SubscriptionMeta(
      usedBytes: fetched.usedBytes,
      totalBytes: fetched.totalBytes,
      expiresAt: fetched.expiresAt,
      formatLabel: formatLabelOf(parsed.format),
      containsStrategy: parsed.hasRoutingInfo,
      fetchViaProxy: fetchViaProxy,
    );
    _rememberScope(
      scope,
      subscriptionId: id,
      global: rememberChoice && parsed.hasRoutingInfo,
    );
    _persist();
    return ImportReport(
      nodeCount: nodes.length,
      regionCount: groupNodesByRegion(nodes).length,
      duplicatesDropped: dropped,
      warnings: warnings,
      formatLabel: formatLabelOf(parsed.format),
      containsStrategy: parsed.hasRoutingInfo,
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
  }) {
    final ParseResult parsed = parseSubscription(raw);
    if (parsed.nodes.isEmpty) return null;
    final (List<ProxyNode> nodes, List<String> warnings, int dropped) =
        _applyScope(parsed, scope, '手动导入');
    // Merge into manual nodes, replacing same-id entries.
    final Map<String, ProxyNode> byId = <String, ProxyNode>{
      for (final ProxyNode n in _state.manualNodes) n.id: n,
    };
    for (final ProxyNode n in nodes) {
      byId[n.id] = n;
    }
    _state.manualNodes
      ..clear()
      ..addAll(byId.values);
    if (rememberChoice && parsed.hasRoutingInfo) {
      _rememberScope(scope);
    }
    _persist();
    return ImportReport(
      nodeCount: nodes.length,
      regionCount: groupNodesByRegion(nodes).length,
      duplicatesDropped: dropped,
      warnings: warnings,
      formatLabel: formatLabelOf(parsed.format),
      containsStrategy: parsed.hasRoutingInfo,
    );
  }

  /// Adds/replaces one manual node (form / endpoint).
  void addManualNode(ProxyNode node) {
    _state.manualNodes.removeWhere((n) => n.id == node.id);
    _state.manualNodes.insert(0, node);
    _persist();
  }

  void removeManualNode(String nodeId) {
    _state.manualNodes.removeWhere((n) => n.id == nodeId);
    _persist();
  }

  // ------------------------------------------------------------------
  // Update / delete / enable
  // ------------------------------------------------------------------

  /// Re-fetches a subscription and replaces its nodes, honouring
  /// [scope] (the remembered choice unless the UI asked again).
  Future<ImportReport> updateSubscription(
    Subscription subscription, {
    required String scope,
  }) async {
    final SubscriptionMeta meta = metaOf(subscription.id);
    try {
      final FetchedSubscription fetched = await _fetcher.fetch(
        subscription.url,
        proxy: _proxyEndpoint(meta.fetchViaProxy),
      );
      final ParseResult parsed = parseSubscription(fetched.body);
      if (parsed.nodes.isEmpty) {
        throw SubscriptionFetchException(
          '更新失败：未解析到节点'
          '${parsed.errors.isEmpty ? '' : '（${parsed.errors.first}）'}',
        );
      }
      final (List<ProxyNode> nodes, List<String> warnings, int dropped) =
          _applyScope(parsed, scope, subscription.name,
              subscriptionId: subscription.id);
      final int index =
          _state.subscriptions.indexWhere((s) => s.id == subscription.id);
      if (index < 0) {
        throw SubscriptionFetchException('订阅已被删除');
      }
      _state.subscriptions[index] = Subscription(
        id: subscription.id,
        name: subscription.name,
        url: subscription.url,
        updateIntervalHours: subscription.updateIntervalHours,
        nodes: _tagSubscription(nodes, subscription.id),
        lastUpdatedAt: DateTime.now(),
        userAgent: subscription.userAgent,
        lastImportMode: _modeOf(scope),
      );
      meta
        ..usedBytes = fetched.usedBytes
        ..totalBytes = fetched.totalBytes
        ..expiresAt = fetched.expiresAt
        ..formatLabel = formatLabelOf(parsed.format)
        ..containsStrategy = parsed.hasRoutingInfo
        ..lastError = null;
      // An update re-applies the remembered choice; it is not a new
      // choice and must not move the global last-choice default.
      _rememberScope(scope, subscriptionId: subscription.id, global: false);
      _persist();
      return ImportReport(
        nodeCount: nodes.length,
        regionCount: groupNodesByRegion(nodes).length,
        duplicatesDropped: dropped,
        warnings: warnings,
        formatLabel: formatLabelOf(parsed.format),
        containsStrategy: parsed.hasRoutingInfo,
      );
    } catch (e) {
      meta.lastError = e.toString();
      _persist();
      rethrow;
    }
  }

  void deleteSubscription(String subscriptionId) {
    // The captured template is kept as a standalone record (the
    // template list marks its source as deleted and offers its
    // own delete), so removing a subscription never silently
    // destroys a strategy the user may still be running.
    _state.subscriptions.removeWhere((s) => s.id == subscriptionId);
    _state.metaBySubscriptionId.remove(subscriptionId);
    _state.scopeBySubscriptionId.remove(subscriptionId);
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
    _state.subscriptions[index] = Subscription(
      id: old.id,
      name: name.trim(),
      url: old.url,
      updateIntervalHours: old.updateIntervalHours,
      nodes: old.nodes,
      lastUpdatedAt: old.lastUpdatedAt,
      userAgent: old.userAgent,
      lastImportMode: old.lastImportMode,
    );
    templateOf(subscriptionId)?.name = name.trim();
    _persist();
  }
}
