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
import 'net_diagnostics.dart';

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
    this.targetProfileId = '',
    this.targetProfileName = '',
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

  /// `connect`, `disconnect` or `switchProfile`.
  String action;

  /// For `switchProfile` rules: the template to apply — a built-in
  /// preset id (`preset-*`, incl. scenario templates) or a
  /// subscription template id (`sub-template-*`). [targetProfileName]
  /// is the display name captured when the rule was saved, so the UI
  /// and history stay readable even if the template is later deleted
  /// (the engine then records a failed switch instead of guessing).
  String targetProfileId;
  String targetProfileName;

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
        if (targetProfileId.isNotEmpty) 'targetProfileId': targetProfileId,
        if (targetProfileName.isNotEmpty)
          'targetProfileName': targetProfileName,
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
        action: switch (json['action']) {
          'disconnect' => 'disconnect',
          'switchProfile' => 'switchProfile',
          _ => 'connect',
        },
        targetProfileId: json['targetProfileId']?.toString() ?? '',
        targetProfileName: json['targetProfileName']?.toString() ?? '',
      );
}

/// One executed automation action, newest first in
/// [AppSettings.automationHistory] (capped, see the engine wiring).
/// Recorded for connect / disconnect / profile switches alike,
/// including switches that failed because the target template no
/// longer exists.
class AutomationHistoryEntry {
  AutomationHistoryEntry({
    required this.at,
    required this.ruleNames,
    required this.summary,
    this.success = true,
  });

  final DateTime at;

  /// Names of the matched rules that caused the action.
  final List<String> ruleNames;

  /// Human-readable outcome, e.g. `切换方案到「工作」`.
  final String summary;
  final bool success;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'at': at.toIso8601String(),
        'ruleNames': ruleNames,
        'summary': summary,
        'success': success,
      };

  factory AutomationHistoryEntry.fromJson(Map<String, dynamic> json) =>
      AutomationHistoryEntry(
        at: DateTime.tryParse(json['at']?.toString() ?? '') ?? DateTime.now(),
        ruleNames: json['ruleNames'] is List
            ? (json['ruleNames'] as List)
                .map((Object? v) => v.toString())
                .toList()
            : <String>[],
        summary: json['summary']?.toString() ?? '',
        success: json['success'] != false,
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
    this.themeId = '',
    this.customThemeSeed = 0xFF4F46E5,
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
    this.ipv6Mode = 'tunnel',
    this.webrtcLeakProtection = false,
    this.sniffEnabled = true,
    this.verboseCoreLogs = false,
    this.unifiedDelayEnabled = false,
    this.tlsSkipVerify = false,
    this.tlsFingerprint = '',
    this.autoCheckUpdate = true,
    this.rulesetAutoUpdate = true,
    this.rulesetAutoUpdateIntervalHours = 168,
    this.rulesetDownloadViaProxy = true,
    this.exitProbeTiming = 'onOpen',
    this.allNodesProbeIntervalMinutes = 0,
    this.failoverCheckIntervalSeconds = 120,
    this.trafficRefreshSeconds = 2,
    this.backgroundTrafficStatsSeconds = 60,
    this.homeAnimation = 'always',
    this.homeAnimationDefaultMigrated = true,
    this.urltestIntervalMinutes = 15,
    this.urltestToleranceMs = 50,
    this.interruptExistConnections = false,
    this.dnsEcsSubnet = '',
    this.dnsCacheCapacity = 0,
    this.dnsDisableCache = false,
    this.dnsDisableExpire = false,
    this.dnsReverseMapping = false,
    this.dnsOptimisticCache = false,
    this.dnsQueryTimeoutSeconds = 0,
    this.nodeDomainResolverDirectDoh = false,
    this.cacheFileEnabled = true,
    this.cacheStoreDns = false,
    this.clashApiEnabled = false,
    this.clashApiPort = 9090,
    this.clashApiSecret = '',
    this.multiplexEnabled = false,
    this.multiplexProtocol = 'h2mux',
    this.brutalUpMbps = 0,
    this.brutalDownMbps = 0,
    this.tcpFastOpen = false,
    this.udpFragment = false,
    this.connectTimeoutSeconds = 0,
    this.networkStrategy = '',
    this.sniffTimeoutMs = 0,
    this.tlsFragment = '',
    this.socksInboundPort = 0,
    this.httpInboundPort = 0,
    this.lastUpdateCheckAt = '',
    this.lastUpdateCheckResult = '',
    this.language = 'zh-Hans',
    this.dnsSegment = 'remote',
    this.dnsRespectRules = true,
    this.dnsFallbackFilter,
    this.webdavUrl = '',
    this.webdavUsername = '',
    this.webdavPassword = '',
    this.webdavLastSyncAt = '',
    this.webdavLastSyncResult = '',
    this.perAppMode = 'off',
    List<String>? perAppPackages,
    List<AutomationRule>? automationRules,
    List<AutomationHistoryEntry>? automationHistory,
    List<String>? disabledUnlockTargets,
    List<String>? extraEnabledUnlockTargets,
    List<String>? customProbeDomains,
    List<String>? simHistory,
    List<CustomUnlockTarget>? customUnlockTargets,
  })  : automationRules = automationRules ?? <AutomationRule>[],
        automationHistory = automationHistory ?? <AutomationHistoryEntry>[],
        disabledUnlockTargets = disabledUnlockTargets ?? <String>[],
        extraEnabledUnlockTargets = extraEnabledUnlockTargets ?? <String>[],
        customProbeDomains = customProbeDomains ?? <String>[],
        simHistory = simHistory ?? <String>[],
        customUnlockTargets = customUnlockTargets ?? <CustomUnlockTarget>[],
        perAppPackages = perAppPackages ?? <String>[];

  /// Legacy `light` / `dark` / `system`; migrated to [themeId] on
  /// first read (kept in JSON so older builds still load).
  String themeMode;

  /// Selected theme (`SkyThemeId.name`); empty means derive from
  /// the legacy [themeMode].
  String themeId;

  /// Seed colour (ARGB) for the custom theme palette.
  int customThemeSeed;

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

  /// Legacy IPv6 guard mirror (kept in JSON for older builds):
  /// true for tunnel/block, false for direct.
  bool ipv6LeakProtection;

  /// IPv6 handling: `tunnel` (carry v6 in TUN), `block` (carry
  /// then reject + ipv4_only DNS, for nodes without v6), or
  /// `direct` (no v6 TUN route; real v6 address may leak).
  String ipv6Mode;

  /// Leak-protection preset derived from the individual switches
  /// plus the profile QUIC guard: `balanced` / `strict` /
  /// `compat`, or `custom` after any manual change.
  String leakPresetName(bool blockQuic) {
    if (killSwitchEnabled && dnsLeakProtection && sniffEnabled) {
      // Balanced (recommended, and the out-of-box default) keeps
      // the scene QUIC guard on; strict adds WebRTC on top.
      if (ipv6Mode == 'tunnel' && !webrtcLeakProtection && blockQuic) {
        return 'balanced';
      }
      if (ipv6Mode == 'tunnel' && webrtcLeakProtection && blockQuic) {
        return 'strict';
      }
      if (ipv6Mode == 'block' && !webrtcLeakProtection && !blockQuic) {
        return 'compat';
      }
    }
    return 'custom';
  }

  /// Apply a leak preset; returns the profile `blockQuic` value
  /// the caller must persist alongside (QUIC guard is profile-level).
  bool applyLeakPreset(String preset) {
    killSwitchEnabled = true;
    dnsLeakProtection = true;
    sniffEnabled = true;
    switch (preset) {
      case 'strict':
        ipv6Mode = 'tunnel';
        webrtcLeakProtection = true;
        ipv6LeakProtection = true;
        return true;
      case 'compat':
        ipv6Mode = 'block';
        webrtcLeakProtection = false;
        ipv6LeakProtection = true;
        return false;
      default: // balanced (recommended default)
        ipv6Mode = 'tunnel';
        webrtcLeakProtection = false;
        ipv6LeakProtection = true;
        return true; // QUIC guard on, matching scene defaults
    }
  }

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

  /// Hours between automatic rule-set refreshes (UI in 规则集页).
  /// Default weekly (168h): rule-sets change slowly and daily
  /// refreshes mostly burn traffic for identical bytes.
  int rulesetAutoUpdateIntervalHours;

  /// While connected, download rule-sets through the local mixed
  /// inbound (proxy exit) instead of direct; a failed proxy route
  /// falls back to the direct mirror race automatically. Off:
  /// always direct (mirror racing still applies).
  bool rulesetDownloadViaProxy;

  /// ISO time / human result of the last manual update check.
  String lastUpdateCheckAt;
  String lastUpdateCheckResult;

  /// UI language: `zh-Hans` (default), `en`, or `system`
  /// (follow the system locale).
  String language;

  /// Last DNS drawer segment: `remote` / `direct` / `custom`.
  String dnsSegment;

  /// Whether DNS server selection follows routing categories
  /// (CN/private direct). Off: remote resolver for everything
  /// except ads rejection and fake-IP.
  bool dnsRespectRules;

  /// Fallback filter （回退过滤） tri-state: null = auto (off in the
  /// privacy scene, on in every other scene), true/false = the
  /// user's explicit choice, which wins across scene switches
  /// until set back to auto. See [resolveDnsFallbackFilter].
  bool? dnsFallbackFilter;

  /// Effective fallback-filter state for the active profile:
  /// explicit choice first, otherwise scene default — privacy
  /// never probes unclassified names against the domestic
  /// resolver, daily/minimal/etc. keep domestic names direct.
  bool resolveDnsFallbackFilter(String profileId) =>
      dnsFallbackFilter ?? profileId != 'preset-privacy';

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

  // -- 参数设置 (power / kernel tuning, JSON-optional) ---------------

  /// Current-exit probe timing: `onOpen` (after connect, exit
  /// switch and returning to the app — recommended) or a periodic
  /// interval in seconds as a string (`30` / `60` / `300`).
  String exitProbeTiming;

  /// All-nodes probe interval in minutes; 0 = manual only
  /// (recommended). Connected sweeps run through-proxy urltest,
  /// disconnected sweeps run direct TCP probes.
  int allNodesProbeIntervalMinutes;

  /// Failover / load-balance urltest check interval in seconds
  /// (compiled into those groups). Recommended 120.
  int failoverCheckIntervalSeconds;

  /// Foreground traffic UI refresh throttle in seconds (1/2/5/10).
  /// Totals always accumulate; only history sampling + listener
  /// notification are throttled. Recommended 2.
  int trafficRefreshSeconds;

  /// Background traffic sampling/persist interval in seconds;
  /// 0 = pause sampling while backgrounded (totals catch up from
  /// kernel counters on return). Recommended 60.
  int backgroundTrafficStatsSeconds;

  /// Home ring animation: `always` (default) or `stopAfter`
  /// (power-saving: stops a few seconds after connecting).
  String homeAnimation;

  /// One-time migration marker: installs that stored the old
  /// `stopAfter` default flip to `always` once; a later manual
  /// switch back to `stopAfter` is then respected.
  bool homeAnimationDefaultMigrated;

  /// Auto/smart urltest re-probe interval in minutes (1..60,
  /// compiled into those groups). Recommended 15.
  int urltestIntervalMinutes;

  /// Auto urltest switch tolerance in ms (0 = sensitive).
  /// Recommended 50.
  int urltestToleranceMs;

  /// Interrupt existing connections when a group's selected
  /// outbound changes (manual live switch / urltest re-pick),
  /// compiled to `interrupt_exist_connections`. Off keeps
  /// long-lived connections on the exit they started with.
  bool interruptExistConnections;

  // -- 内核高级特性 (sing-box 1.15, JSON-optional) ------------------
  String dnsEcsSubnet;
  int dnsCacheCapacity;
  bool dnsDisableCache;
  bool dnsDisableExpire;
  bool dnsReverseMapping;
  bool dnsOptimisticCache;
  int dnsQueryTimeoutSeconds;

  /// Resolve node server domains via the domestic DoH resolver
  /// instead of the platform local resolver. Default off (local
  /// bootstrap cannot deadlock on a blocked DoH host); see
  /// CompileOptions.nodeDomainResolverDirectDoh.
  bool nodeDomainResolverDirectDoh;
  bool cacheFileEnabled;
  bool cacheStoreDns;
  bool clashApiEnabled;
  int clashApiPort;
  String clashApiSecret;
  bool multiplexEnabled;
  String multiplexProtocol;
  int brutalUpMbps;
  int brutalDownMbps;
  bool tcpFastOpen;
  bool udpFragment;
  int connectTimeoutSeconds;
  String networkStrategy;
  int sniffTimeoutMs;
  String tlsFragment;
  int socksInboundPort;
  int httpInboundPort;

  /// Default-on built-in unlock targets the user switched off
  /// (by name); absent/empty = the default five are probed.
  final List<String> disabledUnlockTargets;

  /// Opt-in built-in unlock targets the user switched on (by
  /// name); the expanded catalogue stays off until enabled here.
  final List<String> extraEnabledUnlockTargets;

  /// User-added candidate domains for trace/diagnosis chips.
  final List<String> customProbeDomains;

  /// Recent match-simulator targets, newest first (capped 20).
  final List<String> simHistory;

  /// User-added unlock targets (name + URL + own switch).
  final List<CustomUnlockTarget> customUnlockTargets;

  /// Automation rules, executed in-app by the automation engine.
  final List<AutomationRule> automationRules;

  /// Recent automation executions, newest first (capped at 30 by
  /// the engine wiring in engine_controller).
  final List<AutomationHistoryEntry> automationHistory;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'themeMode': themeMode,
        'themeId': themeId,
        'customThemeSeed': customThemeSeed,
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
        'ipv6Mode': ipv6Mode,
        'webrtcLeakProtection': webrtcLeakProtection,
        'sniffEnabled': sniffEnabled,
        'verboseCoreLogs': verboseCoreLogs,
        'unifiedDelayEnabled': unifiedDelayEnabled,
        'tlsSkipVerify': tlsSkipVerify,
        'tlsFingerprint': tlsFingerprint,
        'autoCheckUpdate': autoCheckUpdate,
        'rulesetAutoUpdate': rulesetAutoUpdate,
        'rulesetAutoUpdateIntervalHours': rulesetAutoUpdateIntervalHours,
        'rulesetDownloadViaProxy': rulesetDownloadViaProxy,
        'exitProbeTiming': exitProbeTiming,
        'allNodesProbeIntervalMinutes': allNodesProbeIntervalMinutes,
        'failoverCheckIntervalSeconds': failoverCheckIntervalSeconds,
        'trafficRefreshSeconds': trafficRefreshSeconds,
        'backgroundTrafficStatsSeconds': backgroundTrafficStatsSeconds,
        'homeAnimation': homeAnimation,
        'homeAnimationDefaultMigrated': homeAnimationDefaultMigrated,
        'urltestIntervalMinutes': urltestIntervalMinutes,
        'urltestToleranceMs': urltestToleranceMs,
        'interruptExistConnections': interruptExistConnections,
        'dnsEcsSubnet': dnsEcsSubnet,
        'dnsCacheCapacity': dnsCacheCapacity,
        'dnsDisableCache': dnsDisableCache,
        'dnsDisableExpire': dnsDisableExpire,
        'dnsReverseMapping': dnsReverseMapping,
        'dnsOptimisticCache': dnsOptimisticCache,
        'dnsQueryTimeoutSeconds': dnsQueryTimeoutSeconds,
        'nodeDomainResolverDirectDoh': nodeDomainResolverDirectDoh,
        'cacheFileEnabled': cacheFileEnabled,
        'cacheStoreDns': cacheStoreDns,
        'clashApiEnabled': clashApiEnabled,
        'clashApiPort': clashApiPort,
        'clashApiSecret': clashApiSecret,
        'multiplexEnabled': multiplexEnabled,
        'multiplexProtocol': multiplexProtocol,
        'brutalUpMbps': brutalUpMbps,
        'brutalDownMbps': brutalDownMbps,
        'tcpFastOpen': tcpFastOpen,
        'udpFragment': udpFragment,
        'connectTimeoutSeconds': connectTimeoutSeconds,
        'networkStrategy': networkStrategy,
        'sniffTimeoutMs': sniffTimeoutMs,
        'tlsFragment': tlsFragment,
        'socksInboundPort': socksInboundPort,
        'httpInboundPort': httpInboundPort,
        'lastUpdateCheckAt': lastUpdateCheckAt,
        'lastUpdateCheckResult': lastUpdateCheckResult,
        'language': language,
        'dnsSegment': dnsSegment,
        'dnsRespectRules': dnsRespectRules,
        // Absent key = auto (scene default); only an explicit
        // user choice is persisted.
        if (dnsFallbackFilter != null) 'dnsFallbackFilter': dnsFallbackFilter,
        'webdavUrl': webdavUrl,
        'webdavUsername': webdavUsername,
        'perAppMode': perAppMode,
        'perAppPackages': perAppPackages,
        'webdavPassword': webdavPassword,
        'webdavLastSyncAt': webdavLastSyncAt,
        'webdavLastSyncResult': webdavLastSyncResult,
        'disabledUnlockTargets': disabledUnlockTargets,
        'extraEnabledUnlockTargets': extraEnabledUnlockTargets,
        'customProbeDomains': customProbeDomains,
        'simHistory': simHistory,
        'customUnlockTargets': customUnlockTargets
            .map((CustomUnlockTarget t) => t.toJson())
            .toList(),
        'automationRules':
            automationRules.map((AutomationRule r) => r.toJson()).toList(),
        'automationHistory': automationHistory
            .map((AutomationHistoryEntry e) => e.toJson())
            .toList(),
      };

  factory AppSettings.fromJson(Map<String, dynamic> json) => AppSettings(
        themeMode: json['themeMode']?.toString() ?? 'light',
        themeId: json['themeId']?.toString() ?? '',
        customThemeSeed:
            (json['customThemeSeed'] as num?)?.toInt() ?? 0xFF4F46E5,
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
        ipv6LeakProtection: json['ipv6Mode'] == 'direct'
            ? false
            : json['ipv6LeakProtection'] != false,
        ipv6Mode: const <String>{'tunnel', 'block', 'direct'}
                .contains(json['ipv6Mode'])
            ? json['ipv6Mode'].toString()
            : (json['ipv6LeakProtection'] == false ? 'direct' : 'tunnel'),
        webrtcLeakProtection: json['webrtcLeakProtection'] == true,
        sniffEnabled: json['sniffEnabled'] != false,
        verboseCoreLogs: json['verboseCoreLogs'] == true,
        unifiedDelayEnabled: json['unifiedDelayEnabled'] == true,
        tlsSkipVerify: json['tlsSkipVerify'] == true,
        tlsFingerprint: json['tlsFingerprint']?.toString() ?? '',
        autoCheckUpdate: json['autoCheckUpdate'] != false,
        rulesetAutoUpdate: json['rulesetAutoUpdate'] != false,
        rulesetAutoUpdateIntervalHours:
            (json['rulesetAutoUpdateIntervalHours'] as num?)?.toInt() ?? 168,
        rulesetDownloadViaProxy: json['rulesetDownloadViaProxy'] != false,
        exitProbeTiming: const <String>{'onOpen', '30', '60', '300'}
                .contains(json['exitProbeTiming'])
            ? json['exitProbeTiming'].toString()
            : 'onOpen',
        allNodesProbeIntervalMinutes:
            (json['allNodesProbeIntervalMinutes'] as num?)?.toInt() ?? 0,
        failoverCheckIntervalSeconds:
            (json['failoverCheckIntervalSeconds'] as num?)?.toInt() ?? 120,
        trafficRefreshSeconds:
            (json['trafficRefreshSeconds'] as num?)?.toInt() ?? 2,
        backgroundTrafficStatsSeconds:
            (json['backgroundTrafficStatsSeconds'] as num?)?.toInt() ?? 60,
        homeAnimation: json['homeAnimationDefaultMigrated'] == true
            ? (json['homeAnimation'] == 'stopAfter' ? 'stopAfter' : 'always')
            : 'always',
        homeAnimationDefaultMigrated: true,
        urltestIntervalMinutes:
            (json['urltestIntervalMinutes'] as num?)?.toInt() ?? 15,
        urltestToleranceMs: (json['urltestToleranceMs'] as num?)?.toInt() ?? 50,
        interruptExistConnections: json['interruptExistConnections'] == true,
        dnsEcsSubnet: json['dnsEcsSubnet']?.toString() ?? '',
        dnsCacheCapacity: (json['dnsCacheCapacity'] as num?)?.toInt() ?? 0,
        dnsDisableCache: json['dnsDisableCache'] == true,
        dnsDisableExpire: json['dnsDisableExpire'] == true,
        dnsReverseMapping: json['dnsReverseMapping'] == true,
        dnsOptimisticCache: json['dnsOptimisticCache'] == true,
        dnsQueryTimeoutSeconds:
            (json['dnsQueryTimeoutSeconds'] as num?)?.toInt() ?? 0,
        nodeDomainResolverDirectDoh:
            json['nodeDomainResolverDirectDoh'] == true,
        cacheFileEnabled: json['cacheFileEnabled'] != false,
        cacheStoreDns: json['cacheStoreDns'] == true,
        clashApiEnabled: json['clashApiEnabled'] == true,
        clashApiPort: (json['clashApiPort'] as num?)?.toInt() ?? 9090,
        clashApiSecret: json['clashApiSecret']?.toString() ?? '',
        multiplexEnabled: json['multiplexEnabled'] == true,
        multiplexProtocol: json['multiplexProtocol']?.toString() ?? 'h2mux',
        brutalUpMbps: (json['brutalUpMbps'] as num?)?.toInt() ?? 0,
        brutalDownMbps: (json['brutalDownMbps'] as num?)?.toInt() ?? 0,
        tcpFastOpen: json['tcpFastOpen'] == true,
        udpFragment: json['udpFragment'] == true,
        connectTimeoutSeconds:
            (json['connectTimeoutSeconds'] as num?)?.toInt() ?? 0,
        networkStrategy: json['networkStrategy']?.toString() ?? '',
        sniffTimeoutMs: (json['sniffTimeoutMs'] as num?)?.toInt() ?? 0,
        tlsFragment: json['tlsFragment']?.toString() ?? '',
        socksInboundPort: (json['socksInboundPort'] as num?)?.toInt() ?? 0,
        httpInboundPort: (json['httpInboundPort'] as num?)?.toInt() ?? 0,
        lastUpdateCheckAt: json['lastUpdateCheckAt']?.toString() ?? '',
        lastUpdateCheckResult: json['lastUpdateCheckResult']?.toString() ?? '',
        language: json['language'] == 'en'
            ? 'en'
            : json['language'] == 'system'
                ? 'system'
                : 'zh-Hans',
        dnsSegment: json['dnsSegment']?.toString() ?? 'remote',
        dnsRespectRules: json['dnsRespectRules'] != false,
        dnsFallbackFilter: json['dnsFallbackFilter'] is bool
            ? json['dnsFallbackFilter'] as bool
            : null,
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
        disabledUnlockTargets: json['disabledUnlockTargets'] is List
            ? (json['disabledUnlockTargets'] as List)
                .map((Object? v) => v.toString())
                .where((String v) => v.isNotEmpty)
                .toList()
            : <String>[],
        extraEnabledUnlockTargets: json['extraEnabledUnlockTargets'] is List
            ? (json['extraEnabledUnlockTargets'] as List)
                .map((Object? v) => v.toString())
                .where((String v) => v.isNotEmpty)
                .toList()
            : <String>[],
        customProbeDomains: json['customProbeDomains'] is List
            ? (json['customProbeDomains'] as List)
                .map((Object? v) => normalizeProbeDomain(v.toString()))
                .whereType<String>()
                .toList()
            : <String>[],
        simHistory: json['simHistory'] is List
            ? (json['simHistory'] as List)
                .map((Object? v) => v.toString())
                .where((String v) => v.isNotEmpty)
                .take(20)
                .toList()
            : <String>[],
        customUnlockTargets: json['customUnlockTargets'] is List
            ? (json['customUnlockTargets'] as List)
                .whereType<Map>()
                .map(
                  (Map<dynamic, dynamic> e) => CustomUnlockTarget.fromJson(
                    e.map(
                      (dynamic k, dynamic v) =>
                          MapEntry<String, dynamic>(k.toString(), v),
                    ),
                  ),
                )
                .where((CustomUnlockTarget t) =>
                    t.name.isNotEmpty && normalizeUnlockUrl(t.url) != null)
                .toList()
            : <CustomUnlockTarget>[],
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
        automationHistory: json['automationHistory'] is List
            ? (json['automationHistory'] as List)
                .whereType<Map>()
                .map(
                  (Map<dynamic, dynamic> e) => AutomationHistoryEntry.fromJson(
                    e.map(
                      (dynamic k, dynamic v) =>
                          MapEntry<String, dynamic>(k.toString(), v),
                    ),
                  ),
                )
                .toList()
            : <AutomationHistoryEntry>[],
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
    this.profileWebPageUrl,
    this.profileUpdateIntervalHours,
    this.sourceFileName,
    this.contentType,
    this.finalUrl,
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

  /// Provider metadata from response headers (`profile-web-page-url`,
  /// `profile-update-interval`, Content-Disposition / Content-Type,
  /// post-redirect URL). Shown/used by the subscription card; all
  /// optional and absent on old stored data.
  String? profileWebPageUrl;
  int? profileUpdateIntervalHours;
  String? sourceFileName;
  String? contentType;
  String? finalUrl;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'enabled': enabled,
        'usedBytes': usedBytes,
        'totalBytes': totalBytes,
        if (expiresAt != null) 'expiresAt': expiresAt!.toIso8601String(),
        'formatLabel': formatLabel,
        'containsStrategy': containsStrategy,
        if (lastError != null) 'lastError': lastError,
        'fetchViaProxy': fetchViaProxy,
        if (profileWebPageUrl != null) 'profileWebPageUrl': profileWebPageUrl,
        if (profileUpdateIntervalHours != null)
          'profileUpdateIntervalHours': profileUpdateIntervalHours,
        if (sourceFileName != null) 'sourceFileName': sourceFileName,
        if (contentType != null) 'contentType': contentType,
        if (finalUrl != null) 'finalUrl': finalUrl,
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
        profileWebPageUrl: json['profileWebPageUrl']?.toString(),
        profileUpdateIntervalHours:
            (json['profileUpdateIntervalHours'] as num?)?.toInt(),
        sourceFileName: json['sourceFileName']?.toString(),
        contentType: json['contentType']?.toString(),
        finalUrl: json['finalUrl']?.toString(),
      );
}

/// Unified latency-state wording shared by every speed-test entry
/// （首页 / 代理页 / 工具页）: never measured, timed out, or
/// measured-but-unreachable. UDP-only protocols that TCP probing
/// cannot measure are labelled separately, never as a failure.
abstract final class LatencyLabels {
  static const String untested = '未测速';
  static const String timeout = '超时';
  static const String unreachable = '未连通';
  static const String udpUnsupported = 'UDP 不支持';
}

/// Freshness wording for a stored latency: 刚刚测 / x 分钟前测 /
/// x 小时前测 / x 天前测.
String latencyCheckedAgoLabel(DateTime checkedAt, {DateTime? now}) {
  final Duration age = (now ?? DateTime.now()).difference(checkedAt);
  if (age.inMinutes < 1) return '刚刚测';
  if (age.inMinutes < 60) return '${age.inMinutes} 分钟前测';
  if (age.inHours < 24) return '${age.inHours} 小时前测';
  return '${age.inDays} 天前测';
}

/// One historical latency measurement for a node. [latencyMs] null
/// = that probe failed; [error] keeps the raw reason so the UI can
/// tell 超时 from 未连通 after a restart.
class NodeLatencySample {
  const NodeLatencySample({
    required this.checkedAt,
    this.latencyMs,
    this.source = 'tcp',
    this.error,
  });

  final DateTime checkedAt;
  final int? latencyMs;

  /// `tcp` = direct TCP connect probe; `urltest` = through-proxy
  /// delay reported by the kernel.
  final String source;
  final String? error;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'at': checkedAt.toIso8601String(),
        if (latencyMs != null) 'ms': latencyMs,
        'source': source,
        if (error != null) 'error': error,
      };

  static NodeLatencySample? fromJson(Map<String, dynamic> json) {
    final DateTime? at = DateTime.tryParse(json['at']?.toString() ?? '');
    if (at == null) return null;
    return NodeLatencySample(
      checkedAt: at,
      latencyMs: (json['ms'] as num?)?.toInt(),
      source: json['source'] == 'urltest' ? 'urltest' : 'tcp',
      error: json['error']?.toString(),
    );
  }
}

/// Last measured latency for one node, plus its recent history
/// (shared by 首页 / 代理页 / 工具页测速）. [latencyMs] null = the
/// latest probe failed at [checkedAt]; no record at all = 未测速.
class NodeLatency {
  NodeLatency({
    this.latencyMs,
    this.checkedAt,
    this.source = 'tcp',
    this.error,
    List<NodeLatencySample> history = const <NodeLatencySample>[],
  }) : history = List<NodeLatencySample>.unmodifiable(
          history.length <= maxHistory
              ? history
              : history.sublist(history.length - maxHistory),
        );

  /// History kept per node (oldest samples drop off).
  static const int maxHistory = 20;

  final int? latencyMs;
  final DateTime? checkedAt;

  /// `tcp` = direct TCP connect probe; `urltest` = through-proxy
  /// delay reported by the kernel. Not comparable; UI labels it.
  final String source;

  /// Raw failure reason of the latest probe; null on success or
  /// when the recording path only knew "failed".
  final String? error;

  /// Recent measurements, oldest first, capped at [maxHistory].
  /// The latest entry mirrors [latencyMs]/[checkedAt]/[source].
  final List<NodeLatencySample> history;

  bool get ok => latencyMs != null;

  /// Unified failure wording for the latest probe; null when [ok].
  String? get failureLabel => ok
      ? null
      : (error?.contains('超时') ?? false)
          ? LatencyLabels.timeout
          : LatencyLabels.unreachable;

  /// Successful samples in [history] from the same [source] as
  /// the latest measurement (TCP and urltest delays are not
  /// comparable, so stats never mix them; failures carry no ms).
  List<int> get _successfulMs => <int>[
        for (final NodeLatencySample s in history)
          if (s.latencyMs != null && s.source == source) s.latencyMs!,
      ];

  /// Number of successful measurements behind the stats below.
  int get sampleCount => _successfulMs.length;

  /// Mean of successful history samples; null when none succeeded.
  int? get averageMs {
    final List<int> ms = _successfulMs;
    if (ms.isEmpty) return null;
    return (ms.reduce((int a, int b) => a + b) / ms.length).round();
  }

  /// Best (lowest) successful history sample; null when none.
  int? get minMs {
    final List<int> ms = _successfulMs;
    if (ms.isEmpty) return null;
    return ms.reduce((int a, int b) => a < b ? a : b);
  }

  /// Stability as jitter: mean absolute step between consecutive
  /// successful samples, in ms. 0 with fewer than two samples;
  /// null when no sample succeeded.
  int? get jitterMs {
    final List<int> ms = _successfulMs;
    if (ms.isEmpty) return null;
    if (ms.length < 2) return 0;
    int total = 0;
    for (int i = 1; i < ms.length; i++) {
      total += (ms[i] - ms[i - 1]).abs();
    }
    return (total / (ms.length - 1)).round();
  }

  /// Samples from the same [source] as the latest measurement
  /// (successes and failures); the basis for [failureRate] and
  /// [smartScore] so TCP and urltest data never mix.
  List<NodeLatencySample> get _sameSourceSamples => <NodeLatencySample>[
        for (final NodeLatencySample s in history)
          if (s.source == source) s,
      ];

  /// Failed share of same-source history, 0..1; null when there
  /// is no history at all (never measured).
  double? get failureRate {
    final List<NodeLatencySample> samples = _sameSourceSamples;
    if (samples.isEmpty) return null;
    final int failed =
        samples.where((NodeLatencySample s) => s.latencyMs == null).length;
    return failed / samples.length;
  }

  /// 智能评分 0–100 from measured history: mean latency is the
  /// base, failure rate scales it down hard (a fast-but-flaky
  /// node must not win), jitter shaves a little more. Null when
  /// never measured; a node whose every probe failed scores 0.
  /// Display / ordering aid for the 智能 mode — the kernel still
  /// picks via urltest, this never invents a current node.
  int? get smartScore {
    final double? rate = failureRate;
    if (rate == null) return null;
    final int? avg = averageMs;
    if (avg == null) return 0;
    // 50ms→~94, 150ms→~81, 300ms→~63, 600ms→~25, ≥800ms→5.
    final double latencyPart = (100 - avg / 8).clamp(5, 99).toDouble();
    final double jitterPenalty = ((jitterMs ?? 0) / 12).clamp(0, 12).toDouble();
    final double score = latencyPart * (1 - rate * 0.75) - jitterPenalty;
    // Latest probe failed: cap the score so a currently-dead
    // node never looks healthy on old successes alone.
    final double capped = ok ? score : (score > 35 ? 35 : score);
    return capped.round().clamp(0, 100).toInt();
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        if (latencyMs != null) 'latencyMs': latencyMs,
        if (checkedAt != null) 'checkedAt': checkedAt!.toIso8601String(),
        'source': source,
        if (error != null) 'error': error,
        if (history.isNotEmpty)
          'history': <Map<String, dynamic>>[
            for (final NodeLatencySample s in history) s.toJson(),
          ],
      };

  factory NodeLatency.fromJson(Map<String, dynamic> json) {
    final int? latencyMs = (json['latencyMs'] as num?)?.toInt();
    final DateTime? checkedAt =
        DateTime.tryParse(json['checkedAt']?.toString() ?? '');
    final String source = json['source'] == 'urltest' ? 'urltest' : 'tcp';
    final String? error = json['error']?.toString();
    List<NodeLatencySample> history = <NodeLatencySample>[
      if (json['history'] is List)
        for (final Object? raw in json['history'] as List)
          if (raw is Map)
            if (NodeLatencySample.fromJson(
              raw.map((Object? k, Object? v) =>
                  MapEntry<String, dynamic>(k.toString(), v)),
            )
                case final NodeLatencySample sample)
              sample,
    ];
    // Legacy JSON (pre-history) only stored the latest value: seed
    // the history with it so stats/freshness keep working.
    if (history.isEmpty && checkedAt != null) {
      history = <NodeLatencySample>[
        NodeLatencySample(
          checkedAt: checkedAt,
          latencyMs: latencyMs,
          source: source,
          error: error,
        ),
      ];
    }
    return NodeLatency(
      latencyMs: latencyMs,
      checkedAt: checkedAt,
      source: source,
      error: error,
      history: history,
    );
  }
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
    this.baseProfile,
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

  /// Strategy snapshot shown/applied from the template list.
  /// After an update this is the three-way-merged profile (user
  /// edits kept), not the raw provider payload.
  RoutingProfile profile;

  /// The profile exactly as last imported from the provider —
  /// the merge base for the next update's three-way merge.
  /// Null on records saved before snapshots existed; the first
  /// update after that treats [profile] as the base.
  RoutingProfile? baseProfile;
  DateTime? updatedAt;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'subscriptionId': subscriptionId,
        'name': name,
        'scope': scope,
        'profile': profile.toJson(),
        if (baseProfile != null) 'baseProfile': baseProfile!.toJson(),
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
        baseProfile: json['baseProfile'] is Map
            ? RoutingProfile.fromJson(
                (json['baseProfile'] as Map).map(
                  (dynamic k, dynamic v) =>
                      MapEntry<String, dynamic>(k.toString(), v),
                ),
              )
            : null,
        updatedAt: DateTime.tryParse(json['updatedAt']?.toString() ?? ''),
      );
}

/// Everything needed to roll one subscription back to before its
/// last update （订阅更新回滚）: the previous subscription record
/// plus every piece of state an update can rewrite around it
/// (active profile, template / merge base, meta, and the node-id
/// reference maps stale-cleanup prunes). Persisted per
/// subscription (last update only) so rollback survives a
/// restart; excluded from backup exports (local recovery aid).
class SubscriptionRollback {
  SubscriptionRollback({
    required this.subscription,
    required this.capturedAt,
    this.meta,
    this.activeProfile,
    this.template,
    this.importedBase,
    List<String>? favoriteNodeIds,
    Map<String, List<String>>? poolFavoriteNodeIds,
    Map<String, String>? groupSelections,
    Map<String, String>? nodeDetours,
    Map<String, NodeLatency>? nodeLatencies,
    Map<String, NodeOverride>? nodeOverrides,
    this.selectedNodeId,
  })  : favoriteNodeIds = favoriteNodeIds ?? <String>[],
        poolFavoriteNodeIds = poolFavoriteNodeIds ?? <String, List<String>>{},
        groupSelections = groupSelections ?? <String, String>{},
        nodeDetours = nodeDetours ?? <String, String>{},
        nodeLatencies = nodeLatencies ?? <String, NodeLatency>{},
        nodeOverrides = nodeOverrides ?? <String, NodeOverride>{};

  final Subscription subscription;
  final DateTime capturedAt;
  final SubscriptionMeta? meta;
  final RoutingProfile? activeProfile;
  final SubscriptionTemplate? template;
  final RoutingProfile? importedBase;
  final List<String> favoriteNodeIds;
  final Map<String, List<String>> poolFavoriteNodeIds;
  final Map<String, String> groupSelections;
  final Map<String, String> nodeDetours;
  final Map<String, NodeLatency> nodeLatencies;
  final Map<String, NodeOverride> nodeOverrides;
  final String? selectedNodeId;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'subscription': subscription.toJson(),
        'capturedAt': capturedAt.toIso8601String(),
        if (meta != null) 'meta': meta!.toJson(),
        if (activeProfile != null) 'activeProfile': activeProfile!.toJson(),
        if (template != null) 'template': template!.toJson(),
        if (importedBase != null) 'importedBase': importedBase!.toJson(),
        'favoriteNodeIds': favoriteNodeIds,
        'poolFavoriteNodeIds': poolFavoriteNodeIds,
        'groupSelections': groupSelections,
        'nodeDetours': nodeDetours,
        'nodeLatencies': nodeLatencies
            .map((k, v) => MapEntry<String, dynamic>(k, v.toJson())),
        'nodeOverrides': nodeOverrides
            .map((k, v) => MapEntry<String, dynamic>(k, v.toJson())),
        if (selectedNodeId != null) 'selectedNodeId': selectedNodeId,
      };

  factory SubscriptionRollback.fromJson(Map<String, dynamic> json) {
    Map<String, dynamic> asMap(Object? v) => v is Map
        ? v.map((k, value) => MapEntry<String, dynamic>(k.toString(), value))
        : <String, dynamic>{};
    Map<String, String> asStringMap(Object? v) => asMap(v)
        .map((k, value) => MapEntry<String, String>(k, value.toString()));
    return SubscriptionRollback(
      subscription: Subscription.fromJson(asMap(json['subscription'])),
      capturedAt: DateTime.tryParse(json['capturedAt']?.toString() ?? '') ??
          DateTime.now(),
      meta: json['meta'] is Map
          ? SubscriptionMeta.fromJson(asMap(json['meta']))
          : null,
      activeProfile: json['activeProfile'] is Map
          ? RoutingProfile.fromJson(asMap(json['activeProfile']))
          : null,
      template: json['template'] is Map
          ? SubscriptionTemplate.fromJson(asMap(json['template']))
          : null,
      importedBase: json['importedBase'] is Map
          ? RoutingProfile.fromJson(asMap(json['importedBase']))
          : null,
      favoriteNodeIds: json['favoriteNodeIds'] is List
          ? (json['favoriteNodeIds'] as List)
              .map((Object? v) => v.toString())
              .toList()
          : <String>[],
      poolFavoriteNodeIds: asMap(json['poolFavoriteNodeIds']).map(
        (k, v) => MapEntry<String, List<String>>(
          k,
          v is List ? v.map((Object? e) => e.toString()).toList() : <String>[],
        ),
      ),
      groupSelections: asStringMap(json['groupSelections']),
      nodeDetours: asStringMap(json['nodeDetours']),
      nodeLatencies: asMap(json['nodeLatencies']).map(
        (k, v) =>
            MapEntry<String, NodeLatency>(k, NodeLatency.fromJson(asMap(v))),
      ),
      nodeOverrides: asMap(json['nodeOverrides']).map(
        (k, v) =>
            MapEntry<String, NodeOverride>(k, NodeOverride.fromJson(asMap(v))),
      ),
      selectedNodeId: json['selectedNodeId']?.toString(),
    );
  }
}

/// Automatic snapshot of the whole state taken immediately
/// before a backup restore overwrites it （恢复前自动快照）, so a
/// wrong-file restore is one tap to undo. Holds the previous
/// [StoredState] document (without its own snapshot, to stop
/// nesting growth); excluded from backup exports.
class PreRestoreSnapshot {
  PreRestoreSnapshot({required this.capturedAt, required this.stateJson});

  final DateTime capturedAt;
  final Map<String, dynamic> stateJson;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'capturedAt': capturedAt.toIso8601String(),
        'state': stateJson,
      };

  factory PreRestoreSnapshot.fromJson(Map<String, dynamic> json) =>
      PreRestoreSnapshot(
        capturedAt: DateTime.tryParse(json['capturedAt']?.toString() ?? '') ??
            DateTime.now(),
        stateJson: json['state'] is Map
            ? (json['state'] as Map).map(
                (dynamic k, dynamic v) =>
                    MapEntry<String, dynamic>(k.toString(), v),
              )
            : <String, dynamic>{},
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
    List<RoutingProfile>? userScenarios,
    List<CustomImportTemplate>? customImportTemplates,
    List<String>? subscriptionOrder,
    Map<String, String>? poolSortModes,
    Map<String, String>? poolLastAutoSelectors,
    Map<String, List<String>>? poolFavoriteNodeIds,
    Map<String, RoutingProfile>? importedProfileBases,
    Map<String, NodeOverride>? nodeOverrides,
    Map<String, SubscriptionRollback>? subscriptionRollbacks,
    this.preRestoreSnapshot,
    this.manualEnabled = true,
    this.homeCards,
    this.activeProfile,
    AppSettings? settings,
  })  : subscriptionOrder = subscriptionOrder ?? <String>[],
        poolSortModes = poolSortModes ?? <String, String>{},
        poolLastAutoSelectors = poolLastAutoSelectors ?? <String, String>{},
        poolFavoriteNodeIds = poolFavoriteNodeIds ?? <String, List<String>>{},
        importedProfileBases =
            importedProfileBases ?? <String, RoutingProfile>{},
        nodeOverrides = nodeOverrides ?? <String, NodeOverride>{},
        subscriptionRollbacks =
            subscriptionRollbacks ?? <String, SubscriptionRollback>{},
        subscriptions = subscriptions ?? <Subscription>[],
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
        userScenarios = userScenarios ?? <RoutingProfile>[],
        customImportTemplates =
            customImportTemplates ?? <CustomImportTemplate>[],
        settings = settings ?? AppSettings();

  /// Current on-disk schema. History:
  ///  - (absent/0) pre-versioning documents;
  ///  - 1: first versioned document;
  ///  - 2: imported-profile merge bases + pool source markers.
  /// [migrateStoredStateJson] walks older documents up this
  /// chain; anything newer is refused untouched (see AppStore).
  static const int schemaVersion = 2;

  final List<Subscription> subscriptions;

  /// Nodes added by hand (manual form / endpoints / pasted links that
  /// are not tied to a remote subscription).
  final List<ProxyNode> manualNodes;

  final Map<String, SubscriptionMeta> metaBySubscriptionId;

  /// Remembered import scope per subscription (UI enum name).
  final Map<String, String> scopeBySubscriptionId;

  /// Strategy group id -> selected exit node id.
  final Map<String, String> groupSelections;

  /// Globally starred node ids （全局收藏）: pinned in every pool
  /// and listed by the 代理页「全部 → 收藏」filter, in starring
  /// order. Distinct from [poolFavoriteNodeIds] （仅本池收藏）.
  final List<String> favoriteNodeIds;

  /// Pool id -> node ids starred for that pool only （仅本池收藏）:
  /// pinned inside that pool, invisible to other pools and to
  /// the 全部收藏 filter. A node may be both global and pool.
  final Map<String, List<String>> poolFavoriteNodeIds;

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

  /// User-saved scenes （我的场景）: full routing profiles captured
  /// from the strategy page, newest first.
  final List<RoutingProfile> userScenarios;

  /// Home-screen card ids in display order (see HomeCards).
  /// Null = never customised, resolves to the default layout.
  List<String>? homeCards;

  /// User-saved custom import field-mapping templates, newest first.
  final List<CustomImportTemplate> customImportTemplates;

  final AppSettings settings;

  /// Display order of subscription cards on the 代理 page
  /// (subscription ids plus 'manual' for 手动添加）. Display only:
  /// routing / node priority keep following [subscriptions] order.
  /// Empty = natural order; unknown ids are ignored and missing
  /// ids append at the end when sanitised by the controller.
  final List<String> subscriptionOrder;

  /// Whether 手动添加 nodes participate in selection. Mirrors
  /// [SubscriptionMeta.enabled] for real subscriptions; the manual
  /// pseudo-source has no meta record of its own.
  bool manualEnabled;

  /// Pool id -> member sort mode label （延迟 / 名称 / 地区） chosen
  /// on the 代理 page, shared by the expanded card and the detail
  /// drawer so the choice never bounces back on rebuild/restart.
  final Map<String, String> poolSortModes;

  /// Pool id -> last non-manual [SelectorType] name, remembered
  /// when the user pins a member manually so 恢复原模式 can return
  /// to 自动 / 智能 / 故障转移 / 负载均衡 instead of always 自动.
  final Map<String, String> poolLastAutoSelectors;

  /// Policies removed by load-time self-heal (oversized imported
  /// profiles aggregated on read). Transient, never serialised;
  /// the controller persists the healed state once when > 0 so
  /// the huge legacy document does not come back next launch.
  int healedPolicyCount = 0;

  /// Subscription id -> profile exactly as last imported from
  /// that subscription (any strategy/pools scope): the merge
  /// base that lets an update keep user edits three-way.
  final Map<String, RoutingProfile> importedProfileBases;

  /// Node id -> local overlay （别名/地区/强制可用/隐藏）; see
  /// [NodeOverride]. Survives subscription updates by design.
  final Map<String, NodeOverride> nodeOverrides;

  /// Subscription id -> pre-update snapshot for rollback (last
  /// update only). Local recovery aid, not exported in backups.
  final Map<String, SubscriptionRollback> subscriptionRollbacks;

  /// Whole-state snapshot taken before the last backup restore.
  /// Local recovery aid, not exported in backups.
  PreRestoreSnapshot? preRestoreSnapshot;

  /// Human-readable load-time notices (migration, salvage,
  /// backup restore, pre-heal archive, future-schema refusal).
  /// Transient, never serialised; the controller surfaces them
  /// so a lossy load is never silent.
  final List<String> loadNotices = <String>[];

  /// Sections dropped by load-time salvage, in drop order.
  final List<String> salvagedSections = <String>[];

  /// Schema version the document was migrated from, when it was
  /// older than [schemaVersion].
  int? migratedFromVersion;

  /// Archive file (name only) holding the pre-heal original
  /// when load-time heal had to truncate an oversized profile.
  String? healArchiveName;

  /// Non-null when the on-disk document is from a newer schema
  /// and must not be overwritten by this build. AppStore.save
  /// refuses while this is set on the loaded state.
  String? loadBlockedReason;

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
        'userScenarios': userScenarios.map((p) => p.toJson()).toList(),
        if (homeCards != null) 'homeCards': homeCards,
        'customImportTemplates':
            customImportTemplates.map((t) => t.toJson()).toList(),
        if (subscriptionOrder.isNotEmpty)
          'subscriptionOrder': subscriptionOrder,
        if (!manualEnabled) 'manualEnabled': false,
        if (poolSortModes.isNotEmpty) 'poolSortModes': poolSortModes,
        if (poolLastAutoSelectors.isNotEmpty)
          'poolLastAutoSelectors': poolLastAutoSelectors,
        if (poolFavoriteNodeIds.isNotEmpty)
          'poolFavoriteNodeIds': poolFavoriteNodeIds,
        if (importedProfileBases.isNotEmpty)
          'importedProfileBases': importedProfileBases
              .map((k, v) => MapEntry<String, dynamic>(k, v.toJson())),
        if (nodeOverrides.isNotEmpty)
          'nodeOverrides': nodeOverrides
              .map((k, v) => MapEntry<String, dynamic>(k, v.toJson())),
        if (subscriptionRollbacks.isNotEmpty)
          'subscriptionRollbacks': subscriptionRollbacks
              .map((k, v) => MapEntry<String, dynamic>(k, v.toJson())),
        if (preRestoreSnapshot != null)
          'preRestoreSnapshot': preRestoreSnapshot!.toJson(),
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
      userScenarios: asMapList(json['userScenarios'])
          .map(RoutingProfile.fromJson)
          .where((p) => p.id.isNotEmpty)
          .toList(),
      customImportTemplates: asMapList(json['customImportTemplates'])
          .map(CustomImportTemplate.fromJson)
          .where((t) => t.id.isNotEmpty)
          .toList(),
      homeCards: json['homeCards'] is List
          ? (json['homeCards'] as List)
              .map((Object? v) => v.toString())
              .toList()
          : null,
      activeProfile: json['activeProfile'] is Map
          ? RoutingProfile.fromJson(asMap(json['activeProfile']))
          : null,
      subscriptionOrder: json['subscriptionOrder'] is List
          ? (json['subscriptionOrder'] as List)
              .map((Object? v) => v.toString())
              .toList()
          : <String>[],
      manualEnabled: json['manualEnabled'] != false,
      poolSortModes: asStringMap(json['poolSortModes']),
      poolLastAutoSelectors: asStringMap(json['poolLastAutoSelectors']),
      poolFavoriteNodeIds: asMap(json['poolFavoriteNodeIds']).map(
        (k, v) => MapEntry<String, List<String>>(
          k,
          v is List ? v.map((Object? e) => e.toString()).toList() : <String>[],
        ),
      ),
      importedProfileBases: asMap(json['importedProfileBases']).map(
        (k, v) => MapEntry<String, RoutingProfile>(
          k,
          RoutingProfile.fromJson(asMap(v)),
        ),
      ),
      nodeOverrides: asMap(json['nodeOverrides']).map(
        (k, v) =>
            MapEntry<String, NodeOverride>(k, NodeOverride.fromJson(asMap(v))),
      ),
      subscriptionRollbacks: asMap(json['subscriptionRollbacks']).map(
        (k, v) => MapEntry<String, SubscriptionRollback>(
          k,
          SubscriptionRollback.fromJson(asMap(v)),
        ),
      ),
      preRestoreSnapshot: json['preRestoreSnapshot'] is Map
          ? PreRestoreSnapshot.fromJson(asMap(json['preRestoreSnapshot']))
          : null,
      settings: AppSettings.fromJson(asMap(json['settings'])),
    );
  }
}

/// The on-disk document is newer than this build understands.
/// It must be left exactly as found: loading it as empty and
/// saving would destroy data a newer build wrote.
class FutureSchemaException implements Exception {
  FutureSchemaException(this.version);
  final int version;
  @override
  String toString() =>
      '数据文件版本 v$version 比当前 App 支持的 v${StoredState.schemaVersion} 新';
}

/// Walks a stored document up the schema chain to
/// [StoredState.schemaVersion], one version at a time so every
/// step stays small and testable. Returns the migrated document
/// and the version it came from. Throws [FutureSchemaException]
/// for newer documents and [FormatException] for a version field
/// that is not a non-negative integer.
(Map<String, dynamic>, int) migrateStoredStateJson(
  Map<String, dynamic> json,
) {
  final Object? raw = json['schemaVersion'];
  final int from;
  if (raw == null) {
    from = 0;
  } else if (raw is num && raw == raw.roundToDouble() && raw >= 0) {
    from = raw.toInt();
  } else {
    throw const FormatException('schemaVersion 不是有效版本号');
  }
  if (from > StoredState.schemaVersion) {
    throw FutureSchemaException(from);
  }
  Map<String, dynamic> doc = Map<String, dynamic>.of(json);
  int version = from;
  while (version < StoredState.schemaVersion) {
    doc = switch (version) {
      0 => _migrateV0ToV1(doc),
      1 => _migrateV1ToV2(doc),
      _ => throw StateError('no migration from schema v$version'),
    };
    version++;
    doc['schemaVersion'] = version;
  }
  return (doc, from);
}

/// v0 (pre-versioning) -> v1: every container the v1 reader
/// expects exists, so a partial legacy document cannot be
/// mistaken for a corrupt one section by section.
Map<String, dynamic> _migrateV0ToV1(Map<String, dynamic> doc) {
  final Map<String, dynamic> out = Map<String, dynamic>.of(doc);
  for (final String key in const <String>[
    'subscriptions',
    'manualNodes',
    'subscriptionTemplates',
    'userScenarios',
    'customImportTemplates',
    'favoriteNodeIds',
  ]) {
    if (out[key] is! List) out[key] = <dynamic>[];
  }
  for (final String key in const <String>[
    'metaBySubscriptionId',
    'scopeBySubscriptionId',
    'groupSelections',
    'nodeLatencies',
    'nodeDetours',
    'settings',
  ]) {
    if (out[key] is! Map) out[key] = <String, dynamic>{};
  }
  return out;
}

/// v1 -> v2: imported-profile merge bases start empty (the next
/// strategy update snapshots its incoming profile as the base;
/// until then the template profile doubles as base), and pools
/// gain an optional source marker (absent = user/built-in pool).
Map<String, dynamic> _migrateV1ToV2(Map<String, dynamic> doc) {
  final Map<String, dynamic> out = Map<String, dynamic>.of(doc);
  if (out['importedProfileBases'] is! Map) {
    out['importedProfileBases'] = <String, dynamic>{};
  }
  return out;
}

/// Reads/writes [StoredState] as one JSON file, with two
/// rotating backup generations (`<file>.bak.1`, `<file>.bak.2`)
/// refreshed on every save. Load falls back main -> bak.1 ->
/// bak.2 when a file is missing or unparseable, salvages by
/// section when only part of a document is broken, and refuses
/// (without touching the file) documents from a newer schema.
class AppStore {
  AppStore({Directory? directory, this.fileName = 'skylane_state.json'})
      : _directory = directory;

  final Directory? _directory;
  final String fileName;

  /// Set when load met a future-schema document: every later
  /// save through this store is refused so a downgrade can
  /// never overwrite newer data with an empty state.
  bool _futureSchemaBlocked = false;

  Future<File> _file() async {
    final Directory dir =
        _directory ?? await getApplicationDocumentsDirectory();
    if (!await dir.exists()) await dir.create(recursive: true);
    return File('${dir.path}/$fileName');
  }

  File _backupFile(File file, int generation) =>
      File('${file.path}.bak.$generation');

  int _rawPolicyCount(Map<String, dynamic> json) {
    int countOf(Object? profile) =>
        profile is Map && profile['policies'] is List
            ? (profile['policies'] as List).length
            : 0;
    int total = countOf(json['activeProfile']);
    for (final String key in const <String>[
      'subscriptionTemplates',
      'userScenarios',
    ]) {
      final Object? list = json[key];
      if (list is List) {
        for (final Object? entry in list) {
          total += entry is Map ? countOf(entry['profile'] ?? entry) : 0;
          total += entry is Map ? countOf(entry['baseProfile']) : 0;
        }
      }
    }
    final Object? bases = json['importedProfileBases'];
    if (bases is Map) {
      for (final Object? profile in bases.values) {
        total += countOf(profile);
      }
    }
    return total;
  }

  /// Largest single-profile policy count in the raw document;
  /// heal truncates per profile at 2000, so this is the number
  /// that decides whether truncation (not just compaction) ran.
  int _maxRawProfilePolicies(Map<String, dynamic> json) {
    int countOf(Object? profile) =>
        profile is Map && profile['policies'] is List
            ? (profile['policies'] as List).length
            : 0;
    int max = countOf(json['activeProfile']);
    void consider(Object? profile) {
      final int n = countOf(profile);
      if (n > max) max = n;
    }

    for (final String key in const <String>[
      'subscriptionTemplates',
      'userScenarios',
    ]) {
      final Object? list = json[key];
      if (list is List) {
        for (final Object? entry in list) {
          if (entry is Map) {
            consider(entry['profile'] ?? entry);
            consider(entry['baseProfile']);
          }
        }
      }
    }
    final Object? bases = json['importedProfileBases'];
    if (bases is Map) bases.values.forEach(consider);
    return max;
  }

  int _statePolicyCount(StoredState state) =>
      (state.activeProfile?.policies.length ?? 0) +
      state.subscriptionTemplates.fold<int>(
          0,
          (int a, t) =>
              a +
              t.profile.policies.length +
              (t.baseProfile?.policies.length ?? 0)) +
      state.userScenarios.fold<int>(0, (int a, p) => a + p.policies.length) +
      state.importedProfileBases.values
          .fold<int>(0, (int a, p) => a + p.policies.length);

  static const Map<String, String> _sectionLabels = <String, String>{
    'activeProfile': '当前策略',
    'subscriptionTemplates': '订阅策略模板',
    'importedProfileBases': '策略合并快照',
    'userScenarios': '我的场景',
    'nodeLatencies': '测速记录',
    'groupSelections': '分组选择',
    'nodeDetours': '链式代理',
    'poolFavoriteNodeIds': '池内收藏',
    'favoriteNodeIds': '收藏节点',
    'customImportTemplates': '自定义导入模板',
    'metaBySubscriptionId': '订阅状态',
    'scopeBySubscriptionId': '导入方式记录',
    'homeCards': '首页卡片',
    'subscriptionOrder': '订阅排序',
    'poolSortModes': '池排序方式',
    'poolLastAutoSelectors': '池选择器记录',
    'nodeOverrides': '节点本地覆盖',
    'subscriptionRollbacks': '订阅更新回滚快照',
    'preRestoreSnapshot': '恢复前快照',
    'manualNodes': '手动节点',
    'subscriptions': '订阅与节点',
    'settings': '设置',
  };

  /// Corrupt-data fallback by section: a broken profile/template
  /// section must not take subscriptions and settings down with
  /// it (that was the unopenable-app failure mode). Sections are
  /// dropped cumulatively in order of expendability until the
  /// rest parses; what was dropped is reported on the state so
  /// the loss is visible, never silent.
  StoredState _fromJsonSalvaging(Map<String, dynamic> json) {
    try {
      return StoredState.fromJson(json);
    } catch (_) {
      // Fall through to section salvage.
    }
    const List<String> expendable = <String>[
      'activeProfile',
      'subscriptionTemplates',
      'importedProfileBases',
      'userScenarios',
      'nodeLatencies',
      'groupSelections',
      'nodeDetours',
      'poolFavoriteNodeIds',
      'favoriteNodeIds',
      'customImportTemplates',
      'metaBySubscriptionId',
      'scopeBySubscriptionId',
      'homeCards',
      'subscriptionOrder',
      'poolSortModes',
      'poolLastAutoSelectors',
      'nodeOverrides',
      'subscriptionRollbacks',
      'preRestoreSnapshot',
      'manualNodes',
      'subscriptions',
      'settings',
    ];
    StoredState? tryDropping(List<String> dropped) {
      try {
        final Map<String, dynamic> copy = Map<String, dynamic>.of(json)
          ..removeWhere((String k, dynamic v) => dropped.contains(k));
        final StoredState state = StoredState.fromJson(copy);
        state.salvagedSections.addAll(dropped);
        state.loadNotices.add(
          '本地数据有损坏，已舍弃无法读取的部分：'
          '${dropped.map((String s) => _sectionLabels[s] ?? s).join('、')}；'
          '其余数据已保留',
        );
        return state;
      } catch (_) {
        return null;
      }
    }

    final List<String> present = <String>[
      for (final String section in expendable)
        if (json.containsKey(section)) section,
    ];
    // First try dropping each section alone: one broken
    // section (say settings) must not take every section
    // before it in expendability order down with it.
    for (final String section in present) {
      final StoredState? state = tryDropping(<String>[section]);
      if (state != null) return state;
    }
    // Then cumulative drops for multi-section corruption.
    final List<String> dropped = <String>[];
    for (final String section in present) {
      dropped.add(section);
      final StoredState? state = tryDropping(List<String>.of(dropped));
      if (state != null) return state;
    }
    final StoredState empty = StoredState();
    empty.salvagedSections.addAll(dropped);
    empty.loadNotices.add('本地数据损坏且无法恢复任何部分，已按全新状态启动；原文件已留档');
    return empty;
  }

  /// Parses one candidate file. Returns null when the file is
  /// absent/empty/not a JSON object (caller tries the next
  /// generation); throws [FutureSchemaException] untouched.
  Future<StoredState?> _loadCandidate(File file) async {
    if (!await file.exists()) return null;
    final String text = await file.readAsString();
    if (text.trim().isEmpty) return null;
    final Object? decoded = jsonDecode(text);
    if (decoded is! Map) return null;
    final Map<String, dynamic> raw =
        decoded.map((k, v) => MapEntry<String, dynamic>(k.toString(), v));
    final (Map<String, dynamic> json, int fromVersion) =
        migrateStoredStateJson(raw);
    final StoredState state = _fromJsonSalvaging(json);
    if (fromVersion < StoredState.schemaVersion) {
      state.migratedFromVersion = fromVersion;
      state.loadNotices.add(
        '本地数据已从 v$fromVersion 迁移到 v${StoredState.schemaVersion}',
      );
    }
    state.healedPolicyCount = _rawPolicyCount(json) - _statePolicyCount(state);
    if (state.healedPolicyCount < 0) state.healedPolicyCount = 0;
    // Heal truncation (>2000 policies in one profile) is lossy:
    // archive the original document first and say so, instead of
    // letting the controller persist the truncated state over
    // the only copy.
    if (_maxRawProfilePolicies(json) > 2000) {
      try {
        final File archive = File('${file.path}.pre-heal.json');
        if (!await archive.exists()) {
          await file.copy(archive.path);
        }
        state.healArchiveName = archive.uri.pathSegments.last;
        state.loadNotices.add(
          '检测到超大策略（单方案超过 2000 条），已压缩以便打开；'
          '原始数据已存档为 ${state.healArchiveName}，重新导入订阅可恢复完整策略',
        );
      } catch (_) {
        state.loadNotices.add(
          '检测到超大策略（单方案超过 2000 条），已压缩以便打开；原始数据存档失败',
        );
      }
    }
    return state;
  }

  /// Loads the state: main file, then backup generations when
  /// the main file is missing/corrupt. A future-schema document
  /// is refused as-is (empty state + notice + save block) so it
  /// survives until a newer build reads it. First run (no file
  /// at all) returns an empty state with no notices.
  Future<StoredState> load() async {
    final File file = await _file();
    final List<(File, String?)> candidates = <(File, String?)>[
      (file, null),
      (_backupFile(file, 1), '主数据文件不可读，已从上一代备份恢复'),
      (_backupFile(file, 2), '主数据与上一代备份均不可读，已从更早一代备份恢复'),
      (File('${file.path}.bak'), '已从旧版留档文件恢复数据'),
    ];
    bool sawAnyFile = false;
    for (final (File candidate, String? notice) in candidates) {
      try {
        if (await candidate.exists()) sawAnyFile = true;
        final StoredState? state = await _loadCandidate(candidate);
        if (state == null) continue;
        if (notice != null) state.loadNotices.insert(0, notice);
        return state;
      } on FutureSchemaException catch (e) {
        _futureSchemaBlocked = true;
        final StoredState blocked = StoredState()
          ..loadBlockedReason = e.toString();
        blocked.loadNotices.add(
          '$e，请升级 App 后再打开；为保护数据，本版本不会覆盖原文件',
        );
        return blocked;
      } catch (_) {
        continue; // corrupt candidate: try the next generation
      }
    }
    if (sawAnyFile) {
      // Everything on disk is unreadable: keep the main file
      // aside for forensics instead of overwriting it silently.
      try {
        final String stamp = DateTime.now().millisecondsSinceEpoch.toString();
        await file.rename('${file.path}.corrupt-$stamp');
      } catch (_) {
        // Best effort only.
      }
      final StoredState empty = StoredState();
      empty.loadNotices.add('本地数据损坏且备份也不可读，已按全新状态启动；损坏文件已留档');
      return empty;
    }
    return StoredState();
  }

  /// Atomic save with two-generation rotation: the previous
  /// main file becomes `.bak.1`, the old `.bak.1` becomes
  /// `.bak.2`, then the new document renames over main. A crash
  /// between rotation and rename leaves main missing but
  /// `.bak.1` intact, which load recovers from.
  Future<void> save(StoredState state) => saveEncoded(
        jsonEncode(state.toJson()),
        blockedReason: state.loadBlockedReason,
      );

  /// [save] for a document encoded at mutation time, so queued
  /// saves persist the state as of their own mutation instead
  /// of whatever the shared object holds when they run.
  Future<void> saveEncoded(String encoded, {String? blockedReason}) async {
    if (_futureSchemaBlocked || blockedReason != null) {
      throw StateError(
        blockedReason ?? '数据文件来自更新版本，已拒绝覆盖以保护数据',
      );
    }
    final File file = await _file();
    final File tmp =
        File('${file.path}.tmp-$pid-${DateTime.now().microsecondsSinceEpoch}');
    await tmp.writeAsString(encoded, flush: true);
    try {
      final File bak1 = _backupFile(file, 1);
      final File bak2 = _backupFile(file, 2);
      if (await bak1.exists()) {
        if (await bak2.exists()) await bak2.delete();
        await bak1.rename(bak2.path);
      }
      if (await file.exists()) {
        await file.rename(bak1.path);
      }
      await tmp.rename(file.path);
    } catch (_) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      rethrow;
    }
  }
}
