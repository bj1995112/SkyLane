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

/// One persisted automation rule (Wi-Fi SSID or time-of-day trigger).
///
/// Rules are stored for real, but the execution engine (Wi-Fi state
/// listening + background scheduling on the platform side) is not
/// wired yet, so a saved rule never fires on its own. The UI labels
/// this explicitly instead of pretending otherwise.
class AutomationRule {
  AutomationRule({
    required this.id,
    required this.name,
    this.kind = 'wifi',
    this.enabled = true,
    this.ssid = '',
    this.startTime = '08:00',
    this.endTime = '23:00',
    this.action = 'connect',
  });

  final String id;
  String name;

  /// `wifi` (match [ssid]) or `time` (match [startTime]-[endTime]).
  String kind;
  bool enabled;
  String ssid;

  /// `HH:mm` local times for `time` rules.
  String startTime;
  String endTime;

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
        'action': action,
      };

  factory AutomationRule.fromJson(Map<String, dynamic> json) => AutomationRule(
        id: json['id']?.toString() ?? '',
        name: json['name']?.toString() ?? '未命名规则',
        kind: json['kind'] == 'time' ? 'time' : 'wifi',
        enabled: json['enabled'] != false,
        ssid: json['ssid']?.toString() ?? '',
        startTime: json['startTime']?.toString() ?? '08:00',
        endTime: json['endTime']?.toString() ?? '23:00',
        action: json['action'] == 'disconnect' ? 'disconnect' : 'connect',
      );
}

/// User settings that survive restarts.
///
/// Fields added for the tools/settings redraw (2026-12-28) are all
/// optional in JSON: [AppSettings.fromJson] falls back to the defaults
/// below when a key is absent, so state files written by older builds
/// load unchanged. Several of them are persisted preferences whose
/// consumer (compiler / kernel / platform) does not read them yet;
/// those are marked "待内核支持" in the UI and noted per-field here.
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
    List<AutomationRule>? automationRules,
  }) : automationRules = automationRules ?? <AutomationRule>[];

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

  /// Reconnect after device boot. Persisted only: no boot receiver
  /// on the platform side yet （待平台支持）.
  bool autoConnectOnBoot;

  /// Block traffic when the tunnel drops. The compiler currently
  /// always emits `strict_route: true` for TUN, so turning this off
  /// has no effect until the compiler reads it （待内核支持）.
  bool killSwitchEnabled;

  /// TUN stack (`gvisor` / `system` / `mixed`). The compiler
  /// currently hard-codes `gvisor` （待内核支持）.
  String tunStack;

  /// TUN MTU. The compiler currently hard-codes 9000 （待内核支持）.
  int tunMtu;

  /// DNS leak guard. The compiler currently always hijacks DNS
  /// (`hijack-dns`), so off has no effect yet （待内核支持）.
  bool dnsLeakProtection;

  /// IPv6 leak guard preference （待内核支持； TUN already carries an
  /// IPv6 address and DNS strategy lives in the profile).
  bool ipv6LeakProtection;

  /// WebRTC leak guard preference （待内核支持； WebRTC is decided by
  /// the browser/app layer, not the tunnel alone).
  bool webrtcLeakProtection;

  /// Protocol sniffing. The compiler currently always emits the
  /// `sniff` route action （待内核支持）.
  bool sniffEnabled;

  /// Unified delay measurement for urltest pools （待内核支持）.
  bool unifiedDelayEnabled;

  /// Global TLS skip-verify default. Per-node `insecure` options are
  /// what the compiler reads today （待内核支持）.
  bool tlsSkipVerify;

  /// Global uTLS fingerprint default; empty = follow each node
  /// （待内核支持）.
  String tlsFingerprint;

  /// Check for app updates automatically. Manual check is real
  /// (GitHub Releases); the automatic schedule is not wired yet.
  bool autoCheckUpdate;

  /// Refresh rule-sets automatically. Connecting already backfills
  /// the local cache; a periodic schedule is not wired yet.
  bool rulesetAutoUpdate;

  /// ISO time / human result of the last manual update check.
  String lastUpdateCheckAt;
  String lastUpdateCheckResult;

  /// UI language; only `zh-Hans` exists today.
  String language;

  /// Last DNS drawer segment: `remote` / `direct` / `custom`.
  String dnsSegment;

  /// Whether DNS answers should follow routing rules. The compiler
  /// always emits DNS rules today （待内核支持）.
  bool dnsRespectRules;

  /// WebDAV backup target. Stored for real; the sync engine itself
  /// is not implemented yet, so no password is collected.
  String webdavUrl;
  String webdavUsername;

  /// Automation rules (persisted; execution engine not wired yet).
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
  NodeLatency({this.latencyMs, this.checkedAt});

  final int? latencyMs;
  final DateTime? checkedAt;

  Map<String, dynamic> toJson() => <String, dynamic>{
        if (latencyMs != null) 'latencyMs': latencyMs,
        if (checkedAt != null) 'checkedAt': checkedAt!.toIso8601String(),
      };

  factory NodeLatency.fromJson(Map<String, dynamic> json) => NodeLatency(
        latencyMs: (json['latencyMs'] as num?)?.toInt(),
        checkedAt: DateTime.tryParse(json['checkedAt']?.toString() ?? ''),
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
        'nodeLatencies':
            nodeLatencies.map((k, v) => MapEntry<String, dynamic>(k, v.toJson())),
        'nodeDetours': nodeDetours,
        if (activeProfile != null) 'activeProfile': activeProfile!.toJson(),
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
