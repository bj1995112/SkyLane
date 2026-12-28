/// Local persistence for SkyLane (route A: data layer).
///
/// Everything user-owned lives in one JSON document
/// (`skylane_state.json`) inside the app documents directory
/// (path_provider), written atomically (tmp file + rename) so a crash
/// mid-write cannot corrupt the previous state. The directory is
/// injectable so unit tests can point the store at a temp folder.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../core/models.dart';

/// One persisted automation rule (Wi-Fi SSID, time-of-day window or
/// charging-state trigger).
///
/// Rules are executed by the in-app automation engine
/// (lib/app/automation_engine.dart) while the app process is alive:
/// it re-checks every 30 s and whenever the connection state or the
/// rule set changes. There is no background service, so a rule does
/// not fire while the app is killed — the UI says so explicitly.
class AutomationRule {
  AutomationRule({
    required this.id,
    required this.name,
    this.kind = 'wifi',
    this.enabled = true,
    this.ssid = '',
    this.startTime = '08:00',
    this.endTime = '23:00',
    this.chargingWhen = true,
    this.action = 'connect',
  });

  final String id;
  String name;

  /// `wifi` (match [ssid]), `time` (match [startTime]-[endTime]) or
  /// `charging` (match [chargingWhen]).
  String kind;
  bool enabled;
  String ssid;

  /// `HH:mm` local times for `time` rules. A window whose start is
  /// after its end wraps past midnight (e.g. 23:00-07:00).
  String startTime;
  String endTime;

  /// For `charging` rules: true matches while charging (incl. full),
  /// false matches while not charging.
  bool chargingWhen;

  /// `connect` or `disconnect`.
  String action;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'kind': kind,
        'enabled': enabled,
        'ssid': ssid,
        'startTime': startTime,
        'endTime': endTime,
        'chargingWhen': chargingWhen,
        'action': action,
      };

  factory AutomationRule.fromJson(Map<String, dynamic> json) => AutomationRule(
        id: json['id']?.toString() ?? '',
        name: json['name']?.toString() ?? '未命名规则',
        kind: switch (json['kind']) {
          'time' => 'time',
          'charging' => 'charging',
          _ => 'wifi',
        },
        enabled: json['enabled'] != false,
        ssid: json['ssid']?.toString() ?? '',
        startTime: json['startTime']?.toString() ?? '08:00',
        endTime: json['endTime']?.toString() ?? '23:00',
        chargingWhen: json['chargingWhen'] != false,
        action: json['action'] == 'disconnect' ? 'disconnect' : 'connect',
      );
}

/// User settings that survive restarts.
///
/// Fields added for the tools/settings redraw (2026-12-28) are all
/// optional in JSON: [AppSettings.fromJson] falls back to the defaults
/// below when a key is absent, so state files written by older builds
/// load unchanged. The compiler/platform consumers read them via
/// `CompileOptions` (engine) and the platform channel sync.
class AppSettings {
  AppSettings({
    this.themeMode = 'light',
    this.askImportScope = true,
    this.lastImportScope = 'nodesOnly',
    this.scopeChosenOnce = false,
    this.selectedNodeId,
    this.lanShareEnabled = false,
    this.lanPort = 7890,
    this.lanAuthEnabled = false,
    this.lanUsername = '',
    this.lanPassword = '',
    this.autoConnectOnBoot = false,
    this.killSwitchEnabled = true,
    this.tunStack = 'gvisor',
    this.tunMtu = 9000,
    this.dnsLeakProtection = true,
    this.ipv6LeakProtection = true,
    this.webrtcLeakProtection = false,
    this.sniffEnabled = true,
    this.verboseCoreLogs = false,
    this.unifiedDelayEnabled = false,
    this.tlsSkipVerify = false,
    this.tlsFingerprint = '',
    this.autoCheckUpdate = true,
    this.rulesetAutoUpdate = true,
    this.lastUpdateCheckAt = '',
    this.lastUpdateCheckResult = '',
    this.language = 'zh-Hans',
    this.dnsSegment = 'remote',
    this.dnsRespectRules = true,
    this.webdavUrl = '',
    this.webdavUsername = '',
    this.webdavPassword = '',
    this.webdavLastSyncAt = '',
    this.webdavLastSyncResult = '',
    this.perAppMode = 'off',
    List<String>? perAppPackages,
    List<AutomationRule>? automationRules,
  })  : automationRules = automationRules ?? <AutomationRule>[],
        perAppPackages = perAppPackages ?? <String>[];

  /// `light` / `dark` / `system` (ThemeMode.name).
  String themeMode;

  /// Prompt for import scope when a subscription carries strategy.
  bool askImportScope;

  /// Last chosen import scope (UI enum name), reused as the default.
  String lastImportScope;
  bool scopeChosenOnce;

  String? selectedNodeId;

  bool lanShareEnabled;
  int lanPort;
  bool lanAuthEnabled;
  String lanUsername;
  String lanPassword;

  // -- tools/settings redraw additions (all JSON-optional) ----------

  /// Reconnect after device boot: synced to platform prefs, read
  /// by BootReceiver together with the last saved kernel config.
  bool autoConnectOnBoot;

  /// Kill switch: compiled to TUN `strict_route`. (True lockdown
  /// when the tunnel process dies is Android's Always-on VPN +
  /// "block connections without VPN" system setting.)
  bool killSwitchEnabled;

  /// TUN stack (`gvisor` / `system` / `mixed`), compiled into the
  /// TUN inbound; changing it hot-reloads a running kernel.
  String tunStack;

  /// TUN MTU (576..9000), compiled into the TUN inbound.
  int tunMtu;

  /// DNS leak guard: off drops the `hijack-dns` route rule.
  bool dnsLeakProtection;

  /// IPv6 leak guard: on carries a v6 TUN address/route so v6
  /// cannot bypass the tunnel; off lets v6 go direct.
  bool ipv6LeakProtection;

  /// WebRTC leak guard: rejects sniffed STUN so ICE cannot expose
  /// real addresses. Breaks WebRTC calls while on.
  bool webrtcLeakProtection;

  /// Protocol sniffing (`sniff` route action). Forced on while
  /// the WebRTC guard needs STUN detection.
  bool sniffEnabled;

  /// Allow trace/debug core logs (settings switch, default off).
  /// Off caps the compiled log level at info and keeps DEBUG/TRACE
  /// core lines out of the UI log, whatever the profile stored.
  bool verboseCoreLogs;

  /// Unified delay: speed tests run two urltest rounds through
  /// the proxy and report the second (warm) round for every node,
  /// so numbers share one basis instead of mixing cold/warm.
  bool unifiedDelayEnabled;

  /// Global TLS skip-verify default; node-explicit `insecure`
  /// (true or false) wins over it.
  bool tlsSkipVerify;

  /// Global uTLS fingerprint default; empty = follow each node
  /// (node fingerprint wins, REALITY defaults to chrome).
  String tlsFingerprint;

  /// Check GitHub Releases on app start when the last check is
  /// over a day old; a found update is offered for download.
  bool autoCheckUpdate;

  /// Refresh rule-sets automatically: connect backfills the cache
  /// and a maintenance timer refreshes stale sets while running.
  bool rulesetAutoUpdate;

  /// ISO time / human result of the last manual update check.
  String lastUpdateCheckAt;
  String lastUpdateCheckResult;

  /// UI language; only `zh-Hans` exists today.
  String language;

  /// Last DNS drawer segment: `remote` / `direct` / `custom`.
  String dnsSegment;

  /// Whether DNS server selection follows routing categories
  /// (CN/private direct). Off: remote resolver for everything
  /// except ads rejection and fake-IP.
  bool dnsRespectRules;

  /// WebDAV backup target (see lib/data/webdav_sync.dart). The
  /// password is stored in plain text inside the app-private state
  /// file — there is no encrypted-storage component yet — so the UI
  /// warns about that and suggests an app-specific password. The
  /// password itself is never included in an uploaded backup.
  String webdavUrl;
  String webdavUsername;
  String webdavPassword;

  /// Per-app proxy mode: `off` / `include` (only listed apps enter
  /// the TUN) / `exclude` (listed apps bypass it). Compiled to TUN
  /// include_package / exclude_package.
  String perAppMode;
  final List<String> perAppPackages;

  /// ISO time / human result of the last WebDAV backup or restore.
  String webdavLastSyncAt;
  String webdavLastSyncResult;

  /// Automation rules, executed in-app by the automation engine.
  final List<AutomationRule> automationRules;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'themeMode': themeMode,
        'askImportScope': askImportScope,
        'lastImportScope': lastImportScope,
        'scopeChosenOnce': scopeChosenOnce,
        if (selectedNodeId != null) 'selectedNodeId': selectedNodeId,
        'lanShareEnabled': lanShareEnabled,
        'lanPort': lanPort,
        'lanAuthEnabled': lanAuthEnabled,
        'lanUsername': lanUsername,
        'lanPassword': lanPassword,
        'autoConnectOnBoot': autoConnectOnBoot,
        'killSwitchEnabled': killSwitchEnabled,
        'tunStack': tunStack,
        'tunMtu': tunMtu,
        'dnsLeakProtection': dnsLeakProtection,
        'ipv6LeakProtection': ipv6LeakProtection,
        'webrtcLeakProtection': webrtcLeakProtection,
        'sniffEnabled': sniffEnabled,
        'verboseCoreLogs': verboseCoreLogs,
        'unifiedDelayEnabled': unifiedDelayEnabled,
        'tlsSkipVerify': tlsSkipVerify,
        'tlsFingerprint': tlsFingerprint,
        'autoCheckUpdate': autoCheckUpdate,
        'rulesetAutoUpdate': rulesetAutoUpdate,
        'lastUpdateCheckAt': lastUpdateCheckAt,
        'lastUpdateCheckResult': lastUpdateCheckResult,
        'language': language,
        'dnsSegment': dnsSegment,
        'dnsRespectRules': dnsRespectRules,
        'webdavUrl': webdavUrl,
        'webdavUsername': webdavUsername,
        'perAppMode': perAppMode,
        'perAppPackages': perAppPackages,
        'webdavPassword': webdavPassword,
        'webdavLastSyncAt': webdavLastSyncAt,
        'webdavLastSyncResult': webdavLastSyncResult,
        'automationRules':
            automationRules.map((AutomationRule r) => r.toJson()).toList(),
      };

  factory AppSettings.fromJson(Map<String, dynamic> json) => AppSettings(
        themeMode: json['themeMode']?.toString() ?? 'light',
        askImportScope: json['askImportScope'] != false,
        lastImportScope: json['lastImportScope']?.toString() ?? 'nodesOnly',
        scopeChosenOnce: json['scopeChosenOnce'] == true,
        selectedNodeId: json['selectedNodeId']?.toString(),
        lanShareEnabled: json['lanShareEnabled'] == true,
        lanPort: (json['lanPort'] as num?)?.toInt() ?? 7890,
        lanAuthEnabled: json['lanAuthEnabled'] == true,
        lanUsername: json['lanUsername']?.toString() ?? '',
        lanPassword: json['lanPassword']?.toString() ?? '',
        // Absent keys (older state files) fall back to the defaults
        // declared on the constructor: backward compatible.
        autoConnectOnBoot: json['autoConnectOnBoot'] == true,
        killSwitchEnabled: json['killSwitchEnabled'] != false,
        tunStack: json['tunStack']?.toString() ?? 'gvisor',
        tunMtu: (json['tunMtu'] as num?)?.toInt() ?? 9000,
        dnsLeakProtection: json['dnsLeakProtection'] != false,
        ipv6LeakProtection: json['ipv6LeakProtection'] != false,
        webrtcLeakProtection: json['webrtcLeakProtection'] == true,
        sniffEnabled: json['sniffEnabled'] != false,
        verboseCoreLogs: json['verboseCoreLogs'] == true,
        unifiedDelayEnabled: json['unifiedDelayEnabled'] == true,
        tlsSkipVerify: json['tlsSkipVerify'] == true,
        tlsFingerprint: json['tlsFingerprint']?.toString() ?? '',
        autoCheckUpdate: json['autoCheckUpdate'] != false,
        rulesetAutoUpdate: json['rulesetAutoUpdate'] != false,
        lastUpdateCheckAt: json['lastUpdateCheckAt']?.toString() ?? '',
        lastUpdateCheckResult: json['lastUpdateCheckResult']?.toString() ?? '',
        language: json['language']?.toString() ?? 'zh-Hans',
        dnsSegment: json['dnsSegment']?.toString() ?? 'remote',
        dnsRespectRules: json['dnsRespectRules'] != false,
        webdavUrl: json['webdavUrl']?.toString() ?? '',
        webdavUsername: json['webdavUsername']?.toString() ?? '',
        perAppMode:
            const <String>{'include', 'exclude'}.contains(json['perAppMode'])
                ? json['perAppMode'].toString()
                : 'off',
        perAppPackages: json['perAppPackages'] is List
            ? (json['perAppPackages'] as List)
                .map((Object? v) => v.toString())
                .where((String v) => v.isNotEmpty)
                .toList()
            : <String>[],
        webdavPassword: json['webdavPassword']?.toString() ?? '',
        webdavLastSyncAt: json['webdavLastSyncAt']?.toString() ?? '',
        webdavLastSyncResult: json['webdavLastSyncResult']?.toString() ?? '',
        automationRules: json['automationRules'] is List
            ? (json['automationRules'] as List)
                .whereType<Map>()
                .map(
                  (Map<dynamic, dynamic> e) => AutomationRule.fromJson(
                    e.map(
                      (dynamic k, dynamic v) =>
                          MapEntry<String, dynamic>(k.toString(), v),
                    ),
                  ),
                )
                .toList()
            : <AutomationRule>[],
      );
}

/// Extra per-subscription UI state the core [Subscription] model does
/// not carry (enabled flag, traffic quota from response headers,
/// detected format, whether the payload carried strategy data).
class SubscriptionMeta {
  SubscriptionMeta({
    this.enabled = true,
    this.usedBytes = 0,
    this.totalBytes = 0,
    this.expiresAt,
    this.formatLabel = '',
    this.containsStrategy = false,
    this.lastError,
    this.fetchViaProxy = false,
  });

  bool enabled;
  int usedBytes;
  int totalBytes;
  DateTime? expiresAt;
  String formatLabel;
  bool containsStrategy;
  String? lastError;

  /// Pull this subscription through the local mixed inbound
  /// (127.0.0.1:mixedPort) instead of a direct connection.
  bool fetchViaProxy;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'enabled': enabled,
        'usedBytes': usedBytes,
        'totalBytes': totalBytes,
        if (expiresAt != null) 'expiresAt': expiresAt!.toIso8601String(),
        'formatLabel': formatLabel,
        'containsStrategy': containsStrategy,
        if (lastError != null) 'lastError': lastError,
        'fetchViaProxy': fetchViaProxy,
      };

  factory SubscriptionMeta.fromJson(Map<String, dynamic> json) =>
      SubscriptionMeta(
        enabled: json['enabled'] != false,
        usedBytes: (json['usedBytes'] as num?)?.toInt() ?? 0,
        totalBytes: (json['totalBytes'] as num?)?.toInt() ?? 0,
        expiresAt: DateTime.tryParse(json['expiresAt']?.toString() ?? ''),
        formatLabel: json['formatLabel']?.toString() ?? '',
        containsStrategy: json['containsStrategy'] == true,
        lastError: json['lastError']?.toString(),
        fetchViaProxy: json['fetchViaProxy'] == true,
      );
}

/// Last measured TCP-connect latency for one node (代理页测速）.
/// [latencyMs] null = probe failed/unsupported at [checkedAt].
class NodeLatency {
  NodeLatency({this.latencyMs, this.checkedAt, this.source = 'tcp'});

  final int? latencyMs;
  final DateTime? checkedAt;

  /// `tcp` = direct TCP connect probe; `urltest` = through-proxy
  /// delay reported by the kernel. Not comparable; UI labels it.
  final String source;

  Map<String, dynamic> toJson() => <String, dynamic>{
        if (latencyMs != null) 'latencyMs': latencyMs,
        if (checkedAt != null) 'checkedAt': checkedAt!.toIso8601String(),
        'source': source,
      };

  factory NodeLatency.fromJson(Map<String, dynamic> json) => NodeLatency(
        latencyMs: (json['latencyMs'] as num?)?.toInt(),
        checkedAt: DateTime.tryParse(json['checkedAt']?.toString() ?? ''),
        source: json['source'] == 'urltest' ? 'urltest' : 'tcp',
      );
}


/// A routing template captured from a subscription import
/// （导入节点和策略 / 路由模板）: shown in the strategy template
/// list alongside the built-in presets, previewable/applicable
/// with rollback, and refreshed whenever the source subscription
/// updates with strategy. Deleting the subscription keeps the
/// template as a standalone record (source shown as deleted)
/// until the user deletes the template itself.
class SubscriptionTemplate {
  SubscriptionTemplate({
    required this.id,
    required this.subscriptionId,
    required this.name,
    required this.profile,
    this.scope = 'nodesAndStrategy',
    this.updatedAt,
  });

  /// Stable id, also used as the snapshot profile id so the
  /// template list can tell which template is currently applied.
  final String id;
  final String subscriptionId;

  /// Subscription display name at capture time (kept in sync on
  /// rename / update).
  String name;

  /// Import scope that produced it: nodesAndStrategy or
  /// nodesAndTemplate.
  String scope;

  /// Strategy snapshot mapped from the subscription payload.
  RoutingProfile profile;
  DateTime? updatedAt;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'subscriptionId': subscriptionId,
        'name': name,
        'scope': scope,
        'profile': profile.toJson(),
        if (updatedAt != null) 'updatedAt': updatedAt!.toIso8601String(),
      };

  factory SubscriptionTemplate.fromJson(Map<String, dynamic> json) =>
      SubscriptionTemplate(
        id: json['id']?.toString() ?? '',
        subscriptionId: json['subscriptionId']?.toString() ?? '',
        name: json['name']?.toString() ?? '订阅模板',
        scope: json['scope']?.toString() ?? 'nodesAndStrategy',
        profile: RoutingProfile.fromJson(
          json['profile'] is Map
              ? (json['profile'] as Map).map(
                  (dynamic k, dynamic v) =>
                      MapEntry<String, dynamic>(k.toString(), v),
                )
              : <String, dynamic>{},
        ),
        updatedAt: DateTime.tryParse(json['updatedAt']?.toString() ?? ''),
      );
}

/// The whole persisted document.
class StoredState {
  StoredState({
    List<Subscription>? subscriptions,
    List<ProxyNode>? manualNodes,
    Map<String, SubscriptionMeta>? metaBySubscriptionId,
    Map<String, String>? scopeBySubscriptionId,
    Map<String, String>? groupSelections,
    List<String>? favoriteNodeIds,
    Map<String, NodeLatency>? nodeLatencies,
    Map<String, String>? nodeDetours,
    List<SubscriptionTemplate>? subscriptionTemplates,
    this.activeProfile,
    AppSettings? settings,
  })  : subscriptions = subscriptions ?? <Subscription>[],
        manualNodes = manualNodes ?? <ProxyNode>[],
        metaBySubscriptionId =
            metaBySubscriptionId ?? <String, SubscriptionMeta>{},
        scopeBySubscriptionId = scopeBySubscriptionId ?? <String, String>{},
        groupSelections = groupSelections ?? <String, String>{},
        favoriteNodeIds = favoriteNodeIds ?? <String>[],
        nodeLatencies = nodeLatencies ?? <String, NodeLatency>{},
        nodeDetours = nodeDetours ?? <String, String>{},
        subscriptionTemplates =
            subscriptionTemplates ?? <SubscriptionTemplate>[],
        settings = settings ?? AppSettings();

  static const int schemaVersion = 1;

  final List<Subscription> subscriptions;

  /// Nodes added by hand (manual form / endpoints / pasted links that
  /// are not tied to a remote subscription).
  final List<ProxyNode> manualNodes;

  final Map<String, SubscriptionMeta> metaBySubscriptionId;

  /// Remembered import scope per subscription (UI enum name).
  final Map<String, String> scopeBySubscriptionId;

  /// Strategy group id -> selected exit node id.
  final Map<String, String> groupSelections;

  /// Starred node ids (代理页「收藏」筛选）, in starring order.
  final List<String> favoriteNodeIds;

  /// Node id -> last TCP probe result (persisted across restarts).
  final Map<String, NodeLatency> nodeLatencies;

  /// Chain proxy: node id -> front (detour) node id. Compiled into
  /// the node's outbound `detour` by the config compiler.
  final Map<String, String> nodeDetours;

  /// Routing profile produced by the last import-mode application
  /// (preset for nodes-only, mapped policies otherwise).
  RoutingProfile? activeProfile;

  /// Templates captured from subscription strategy imports, newest
  /// first; one per source subscription.
  final List<SubscriptionTemplate> subscriptionTemplates;

  final AppSettings settings;

  List<ProxyNode> get allNodes => <ProxyNode>[
        for (final Subscription s in subscriptions) ...s.nodes,
        ...manualNodes,
      ];

  Map<String, dynamic> toJson() => <String, dynamic>{
        'schemaVersion': schemaVersion,
        'subscriptions': subscriptions.map((s) => s.toJson()).toList(),
        'manualNodes': manualNodes.map((n) => n.toJson()).toList(),
        'metaBySubscriptionId': metaBySubscriptionId
            .map((k, v) => MapEntry<String, dynamic>(k, v.toJson())),
        'scopeBySubscriptionId': scopeBySubscriptionId,
        'groupSelections': groupSelections,
        'favoriteNodeIds': favoriteNodeIds,
        'nodeLatencies': nodeLatencies
            .map((k, v) => MapEntry<String, dynamic>(k, v.toJson())),
        'nodeDetours': nodeDetours,
        if (activeProfile != null) 'activeProfile': activeProfile!.toJson(),
        'subscriptionTemplates':
            subscriptionTemplates.map((t) => t.toJson()).toList(),
        'settings': settings.toJson(),
      };

  factory StoredState.fromJson(Map<String, dynamic> json) {
    Map<String, dynamic> asMap(Object? v) => v is Map
        ? v.map((k, value) => MapEntry<String, dynamic>(k.toString(), value))
        : <String, dynamic>{};
    List<Map<String, dynamic>> asMapList(Object? v) => v is List
        ? v.whereType<Map>().map(asMap).toList()
        : <Map<String, dynamic>>[];
    Map<String, String> asStringMap(Object? v) => asMap(v)
        .map((k, value) => MapEntry<String, String>(k, value.toString()));
    return StoredState(
      subscriptions:
          asMapList(json['subscriptions']).map(Subscription.fromJson).toList(),
      manualNodes:
          asMapList(json['manualNodes']).map(ProxyNode.fromJson).toList(),
      metaBySubscriptionId: asMap(json['metaBySubscriptionId']).map(
        (k, v) => MapEntry<String, SubscriptionMeta>(
          k,
          SubscriptionMeta.fromJson(asMap(v)),
        ),
      ),
      scopeBySubscriptionId: asStringMap(json['scopeBySubscriptionId']),
      groupSelections: asStringMap(json['groupSelections']),
      favoriteNodeIds: json['favoriteNodeIds'] is List
          ? (json['favoriteNodeIds'] as List)
              .map((Object? v) => v.toString())
              .toList()
          : <String>[],
      nodeLatencies: asMap(json['nodeLatencies']).map(
        (k, v) => MapEntry<String, NodeLatency>(
          k,
          NodeLatency.fromJson(asMap(v)),
        ),
      ),
      nodeDetours: asStringMap(json['nodeDetours']),
      subscriptionTemplates: asMapList(json['subscriptionTemplates'])
          .map(SubscriptionTemplate.fromJson)
          .where((t) => t.id.isNotEmpty)
          .toList(),
      activeProfile: json['activeProfile'] is Map
          ? RoutingProfile.fromJson(asMap(json['activeProfile']))
          : null,
      settings: AppSettings.fromJson(asMap(json['settings'])),
    );
  }
}

/// Reads/writes [StoredState] as one JSON file.
class AppStore {
  AppStore({Directory? directory, this.fileName = 'skylane_state.json'})
      : _directory = directory;

  final Directory? _directory;
  final String fileName;

  Future<File> _file() async {
    final Directory dir =
        _directory ?? await getApplicationDocumentsDirectory();
    if (!await dir.exists()) await dir.create(recursive: true);
    return File('${dir.path}/$fileName');
  }

  /// Returns an empty state on first run or unreadable/corrupt file
  /// (the corrupt file is kept aside as `.bak` for forensics).
  Future<StoredState> load() async {
    final File file = await _file();
    if (!await file.exists()) return StoredState();
    try {
      final String text = await file.readAsString();
      if (text.trim().isEmpty) return StoredState();
      final Object? decoded = jsonDecode(text);
      if (decoded is! Map) return StoredState();
      return StoredState.fromJson(
        decoded.map((k, v) => MapEntry<String, dynamic>(k.toString(), v)),
      );
    } catch (_) {
      try {
        await file.rename('${file.path}.bak');
      } catch (_) {
        // Best effort only.
      }
      return StoredState();
    }
  }

  /// Atomic save: write to a sibling tmp file, then rename over.
  Future<void> save(StoredState state) async {
    final File file = await _file();
    final File tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode(state.toJson()), flush: true);
    await tmp.rename(file.path);
  }
}
