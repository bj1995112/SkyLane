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
import '../ui/widgets/card_style.dart';
import 'home_cards.dart';
import 'strategy_layout.dart';
import 'tools_layout.dart';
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
/// Default urltest probe URL (204 No Content, tiny response).
const String kDefaultProbeUrl = 'https://www.gstatic.com/generate_204';

int _clampedNum(Object? raw, int fallback, int lo, int hi) =>
    ((raw as num?)?.toInt() ?? fallback).clamp(lo, hi).toInt();

/// connectProbeEnabled migration: an explicit new bool wins;
/// otherwise the legacy `exitProbeTiming` maps `off` -> false and
/// `onOpen` / a numeric interval -> true. Anything else (absent,
/// garbage) keeps the default true — never silently disables the
/// connect probe the user did not turn off.
bool _connectProbeEnabledFromJson(Map<String, dynamic> json) {
  final Object? current = json['connectProbeEnabled'];
  if (current is bool) return current;
  final Object? legacy = json['exitProbeTiming'];
  if (legacy == 'off') return false;
  if (legacy == 'onOpen') return true;
  // `onOpen`, a numeric interval, absent and garbage all keep
  // the probe on; only an explicit legacy `off` disables it.
  return true;
}

/// smartUrltestIntervalSeconds migration: explicit new value
/// clamps 60..3600; absent, derive from the legacy auto interval
/// (`urltestIntervalMinutes` * 30 — the old smart cadence was
/// half the auto interval), clamped to the same range.
int _smartUrltestIntervalFromJson(Map<String, dynamic> json) {
  if (json['smartUrltestIntervalSeconds'] is num) {
    return _clampedNum(json['smartUrltestIntervalSeconds'], 450, 60, 3600);
  }
  final int minutes = _clampedNum(json['urltestIntervalMinutes'], 15, 1, 60);
  return (minutes * 30).clamp(60, 3600).toInt();
}

/// smartUrltestToleranceMs migration: explicit new value clamps
/// 0..1000; absent, the old smart floor applies —
/// max(100, legacy `urltestToleranceMs`).
int _smartUrltestToleranceFromJson(Map<String, dynamic> json) {
  if (json['smartUrltestToleranceMs'] is num) {
    return _clampedNum(json['smartUrltestToleranceMs'], 100, 0, 1000);
  }
  final int legacy = _clampedNum(json['urltestToleranceMs'], 50, 0, 1000);
  return legacy < 100 ? 100 : legacy;
}

/// loadBalanceCheckIntervalSeconds migration: explicit new value
/// clamps 10..3600; absent, load-balance used the failover check
/// interval, so inherit it (default 120).
int _loadBalanceIntervalFromJson(Map<String, dynamic> json) {
  if (json['loadBalanceCheckIntervalSeconds'] is num) {
    return _clampedNum(json['loadBalanceCheckIntervalSeconds'], 120, 10, 3600);
  }
  return _clampedNum(json['failoverCheckIntervalSeconds'], 120, 10, 3600);
}

/// loadBalanceToleranceMs migration: explicit new value clamps
/// 0..1000; absent, load-balance used the legacy urltest
/// tolerance (default 50).
int _loadBalanceToleranceFromJson(Map<String, dynamic> json) {
  if (json['loadBalanceToleranceMs'] is num) {
    return _clampedNum(json['loadBalanceToleranceMs'], 50, 0, 1000);
  }
  return _clampedNum(json['urltestToleranceMs'], 50, 0, 1000);
}

/// probeUrl: a stored non-empty string is kept trimmed; anything
/// else falls back to [kDefaultProbeUrl]. URL validity itself is
/// enforced again by the compiler, which falls back to the
/// default for a malformed value.
String _probeUrlFromJson(Object? raw) {
  final String value = raw?.toString().trim() ?? '';
  return value.isEmpty ? kDefaultProbeUrl : value;
}

/// Parse persisted 链路追踪 app history: entries without a package
/// name drop out, a missing display name falls back to the package
/// name, duplicates keep the newest (first) occurrence, capped at
/// 12 so a hand-edited state file cannot flood the chips row.
List<TraceAppHistoryEntry> _traceAppHistoryFromJson(Object? raw) {
  if (raw is! List) return <TraceAppHistoryEntry>[];
  final Set<String> seen = <String>{};
  final List<TraceAppHistoryEntry> entries = <TraceAppHistoryEntry>[];
  for (final Object? item in raw) {
    if (item is! Map) continue;
    final TraceAppHistoryEntry entry = TraceAppHistoryEntry.fromJson(
      item.map(
        (dynamic k, dynamic v) => MapEntry<String, dynamic>(k.toString(), v),
      ),
    );
    final String packageName = entry.packageName.trim();
    if (packageName.isEmpty || !seen.add(packageName)) continue;
    entries.add(TraceAppHistoryEntry(
      name: entry.name.trim().isEmpty ? packageName : entry.name.trim(),
      packageName: packageName,
    ));
    if (entries.length >= 12) break;
  }
  return entries;
}

/// One app previously tested in 链路追踪 (newest first in
/// [AppSettings.traceAppHistory], capped by the engine). Only the
/// display name + package name persist — no icon bytes — so a
/// history chip can refill the picker field even after a restart;
/// the package name is the match key, the name is just the label.
class TraceAppHistoryEntry {
  const TraceAppHistoryEntry({required this.name, required this.packageName});

  final String name;
  final String packageName;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        'packageName': packageName,
      };

  factory TraceAppHistoryEntry.fromJson(Map<String, dynamic> json) =>
      TraceAppHistoryEntry(
        name: json['name']?.toString() ?? '',
        packageName: json['packageName']?.toString() ?? '',
      );
}

/// One confirmed manual-node fault switch （手动故障切换）: the
/// pinned node failed a real probe twice (evidence + directed
/// retest, or two directed probes after a data-plane health
/// failure) and the pin moved to the fastest available member of
/// the same pool, staying in manual mode. Persisted in
/// [AppSettings.manualFailoverEvents] (newest first, capped) so
/// the exit card / pool row / rule row can still explain the
/// switch after a restart; a user-initiated node change clears
/// the matching event instead of leaving a stale explanation.
class ManualFailoverEvent {
  const ManualFailoverEvent({
    required this.at,
    required this.scope,
    required this.poolId,
    this.policyId,
    required this.fromNodeId,
    required this.fromNodeName,
    required this.toNodeId,
    required this.toNodeName,
    required this.reason,
  });

  final DateTime at;

  /// `pool` （出口池手动） or `policy` （规则手动指定节点）.
  final String scope;
  final String poolId;
  final String? policyId;
  final String fromNodeId;
  final String fromNodeName;
  final String toNodeId;
  final String toNodeName;

  /// Failure wording of the confirming probe （超时 / 未连通）.
  final String reason;

  /// Identity of the pin this event explains; one live event per
  /// key (a newer switch for the same pin replaces the older).
  String get key => scope == 'policy' ? 'policy:$policyId' : 'pool:$poolId';

  static String _clock(DateTime at, DateTime now) {
    String two(int v) => v.toString().padLeft(2, '0');
    final bool sameDay =
        at.year == now.year && at.month == now.month && at.day == now.day;
    return sameDay
        ? '${two(at.hour)}:${two(at.minute)}'
        : '${at.month}/${at.day} ${two(at.hour)}:${two(at.minute)}';
  }

  /// One-line explanation for the exit card / pool row / rule
  /// row: when, why, from where to where, and that the mode is
  /// still manual (the switch never flips the pool to auto).
  String describe({bool english = false, DateTime? now}) {
    final String clock = _clock(at, now ?? DateTime.now());
    if (english) {
      final String why = reason == '超时' ? 'timed out' : 'unreachable';
      return '$clock switched after a confirmed fault: '
          '$fromNodeName $why → $toNodeName, still manual';
    }
    return '$clock 因故障已切换：原$fromNodeName$reason→现$toNodeName，仍为手动';
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'at': at.toIso8601String(),
        'scope': scope,
        'poolId': poolId,
        if (policyId != null) 'policyId': policyId,
        'fromNodeId': fromNodeId,
        'fromNodeName': fromNodeName,
        'toNodeId': toNodeId,
        'toNodeName': toNodeName,
        'reason': reason,
      };

  static ManualFailoverEvent? fromJson(Map<String, dynamic> json) {
    final DateTime? at = DateTime.tryParse(json['at']?.toString() ?? '');
    final String scope = json['scope']?.toString() ?? '';
    final String poolId = json['poolId']?.toString() ?? '';
    final String fromNodeId = json['fromNodeId']?.toString() ?? '';
    final String toNodeId = json['toNodeId']?.toString() ?? '';
    if (at == null ||
        (scope != 'pool' && scope != 'policy') ||
        poolId.isEmpty ||
        fromNodeId.isEmpty ||
        toNodeId.isEmpty ||
        (scope == 'policy' && (json['policyId']?.toString() ?? '').isEmpty)) {
      return null;
    }
    return ManualFailoverEvent(
      at: at,
      scope: scope,
      poolId: poolId,
      policyId: json['policyId']?.toString(),
      fromNodeId: fromNodeId,
      fromNodeName: json['fromNodeName']?.toString() ?? fromNodeId,
      toNodeId: toNodeId,
      toNodeName: json['toNodeName']?.toString() ?? toNodeId,
      reason: json['reason']?.toString() ?? '未连通',
    );
  }
}

/// Parse persisted manual-failover events: malformed entries drop
/// out, one event per pin key (newest first wins), capped at 20.
List<ManualFailoverEvent> _manualFailoverEventsFromJson(Object? raw) {
  if (raw is! List) return <ManualFailoverEvent>[];
  final Set<String> seen = <String>{};
  final List<ManualFailoverEvent> events = <ManualFailoverEvent>[];
  for (final Object? item in raw) {
    if (item is! Map) continue;
    final ManualFailoverEvent? event = ManualFailoverEvent.fromJson(
      item.map(
        (dynamic k, dynamic v) => MapEntry<String, dynamic>(k.toString(), v),
      ),
    );
    if (event == null || !seen.add(event.key)) continue;
    events.add(event);
    if (events.length >= 20) break;
  }
  return events;
}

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
    // LAN authentication is mandatory (compiler-enforced); this
    // flag only mirrors that for persisted-settings compat.
    this.lanAuthEnabled = true,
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
    this.tlsSkipVerify = false,
    this.tlsFingerprint = '',
    this.autoCheckUpdate = true,
    this.rulesetAutoUpdate = true,
    this.rulesetAutoUpdateIntervalHours = 168,
    this.rulesetDownloadViaProxy = true,
    this.connectProbeEnabled = true,
    this.failoverCheckIntervalSeconds = 120,
    this.smartUrltestIntervalSeconds = 450,
    this.smartUrltestToleranceMs = 100,
    this.loadBalanceCheckIntervalSeconds = 120,
    this.loadBalanceToleranceMs = 50,
    this.probeUrl = kDefaultProbeUrl,
    this.trafficRefreshSeconds = 2,
    this.backgroundTrafficStatsSeconds = 60,
    this.homeAnimation = 'always',
    this.homeAnimationDefaultMigrated = true,
    this.connectionOrbStyle = 'rainbowParticles',
    this.connectionOrbColor = 0xFF5B4BDB,
    this.connectionOrbSpeedPercent = 100,
    this.connectionOrbParticles = true,
    this.connectionOrbShowNodeName = true,
    this.connectionOrbShowPoolMode = true,
    this.connectionOrbShowLatency = true,
    this.connectionOrbShowProtocolRegion = true,
    this.connectionOrbShowProbeTime = true,
    this.urltestIntervalMinutes = 15,
    this.urltestToleranceMs = 50,
    this.manualFailoverEnabled = true,
    this.exitProbeRetentionMinutes = 60,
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
    List<String>? traceEnabledConditions,
    List<TraceAppHistoryEntry>? traceAppHistory,
    List<ManualFailoverEvent>? manualFailoverEvents,
    List<String>? toolsExpandedGroups,
    List<String>? exitRiskSources,
    List<CustomUnlockTarget>? customUnlockTargets,
    this.cardStyleConfig = CardStyleConfig.factory,
    this.cardPresetLibrary = const CardPresetLibrary(),
  })  : automationRules = automationRules ?? <AutomationRule>[],
        automationHistory = automationHistory ?? <AutomationHistoryEntry>[],
        disabledUnlockTargets = disabledUnlockTargets ?? <String>[],
        extraEnabledUnlockTargets = extraEnabledUnlockTargets ?? <String>[],
        customProbeDomains = customProbeDomains ?? <String>[],
        simHistory = simHistory ?? <String>[],
        traceEnabledConditions =
            traceEnabledConditions ?? <String>['domain', 'app'],
        traceAppHistory = traceAppHistory ?? <TraceAppHistoryEntry>[],
        manualFailoverEvents = manualFailoverEvents ?? <ManualFailoverEvent>[],
        toolsExpandedGroups = toolsExpandedGroups ?? <String>[],
        exitRiskSources =
            exitRiskSources ?? <String>['ipquery', 'iplocate', 'proxycheck'],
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

  /// Probe the current exit once after connecting (and when
  /// returning to the app). Default on. Migrated from the legacy
  /// `exitProbeTiming`: `onOpen` / a numeric interval -> true,
  /// `off` -> false; [toJson] still writes that legacy key
  /// (`onOpen` / `off`) alongside the new one for rollback.
  bool connectProbeEnabled;

  /// Failover urltest check interval in seconds (compiled into
  /// failover groups; tolerance stays 0). Recommended 120.
  int failoverCheckIntervalSeconds;

  /// Smart （智能） urltest interval in seconds (clamped 60..3600
  /// on load / compile). Default 450 — half the default auto
  /// interval, matching the old derived smart cadence.
  int smartUrltestIntervalSeconds;

  /// Smart switch tolerance in ms (0..1000). Default 100, so
  /// probing more often does not flap between near-equal exits.
  int smartUrltestToleranceMs;

  /// Load-balance urltest check interval in seconds (clamped
  /// 10..3600 on load / compile). Default 120.
  int loadBalanceCheckIntervalSeconds;

  /// Load-balance switch tolerance in ms (0..1000). Default 50.
  int loadBalanceToleranceMs;

  /// Global urltest probe URL for every auto/smart/failover/
  /// load-balance group. Default [kDefaultProbeUrl]; the
  /// compiler validates it and falls back to the default when
  /// malformed (not http(s) with a host).
  String probeUrl;

  /// Foreground traffic UI refresh throttle in seconds (custom 1..60).
  /// Totals always accumulate; only history sampling + listener
  /// notification are throttled. Recommended 2.
  int trafficRefreshSeconds;

  /// Background traffic sampling/persist interval in seconds
  /// (custom 10..3600); 0 = stopped while backgrounded (totals
  /// catch up from kernel counters on return). Recommended 60.
  int backgroundTrafficStatsSeconds;

  /// Home ring animation: `always` (default) or `stopAfter`
  /// (power-saving: stops a few seconds after connecting).
  String homeAnimation;

  /// One-time migration marker: installs that stored the old
  /// `stopAfter` default flip to `always` once; a later manual
  /// switch back to `stopAfter` is then respected.
  bool homeAnimationDefaultMigrated;

  /// Home connection-orb style: `rainbowParticles` (recommended),
  /// `glassCloud`, `deepSpace`, `earthRoute` or
  /// `minimalBreathing`. Unknown persisted values fall back to
  /// the rainbow particle orb on load.
  String connectionOrbStyle;

  /// Custom orb seed colour (opaque ARGB). Every style derives
  /// its palette from this colour; the rainbow style rotates a
  /// hue wheel around it instead of ignoring the custom colour.
  int connectionOrbColor;

  /// Orb animation speed as a percentage of the standard pace
  /// (50..200; 100 is recommended). Rotation is always
  /// clockwise; this only changes how fast it turns/breathes.
  int connectionOrbSpeedPercent;

  /// Whether the orb draws its particle ring / particle river /
  /// stars / orbit dot. Turning it off keeps the style's rings
  /// and gradients, just without the moving particles.
  bool connectionOrbParticles;

  /// Node information shown in three lines directly below the
  /// home connection orb. Each part can be hidden independently;
  /// all five are on in the recommended default graphic:
  /// node name + latency / pool + mode + protocol + region /
  /// last + next probe time.
  bool connectionOrbShowNodeName;
  bool connectionOrbShowPoolMode;
  bool connectionOrbShowLatency;
  bool connectionOrbShowProtocolRegion;
  bool connectionOrbShowProbeTime;

  /// Auto urltest re-probe interval in minutes (custom 1..60,
  /// compiled into auto groups; smart has its own seconds field
  /// above). Recommended 15.
  int urltestIntervalMinutes;

  /// Auto urltest switch tolerance in ms (custom 0..1000, 0 = sensitive).
  /// Recommended 50.
  int urltestToleranceMs;

  /// Manual fault switching （手动故障切换）, default on: a manual
  /// pin (pool or rule-specified node) is never probed on a timer
  /// and never moves for latency, but when a real probe confirms
  /// the pinned node is dead (evidence + directed retest, or a
  /// directed retest after a data-plane health failure) the pin
  /// moves to the fastest available member of the same pool and
  /// stays manual. One global switch, edited from the home exit
  /// card, the pool panel, the rule editor and settings 测速区 —
  /// all four read/write this one field. Off: a dead manual node
  /// stays pinned until the user moves it.
  bool manualFailoverEnabled;

  /// 出口风险检测勾选的数据源 id（预置表见 exit_risk.dart
  /// kExitRiskSourcePresets）：默认无 key 三家
  /// ipquery/iplocate/proxycheck 投票，ipapi 勾选并填免费
  /// key 后加入补字段。key 本身不存这里（Keystore 加密，
  /// 见 exit_risk_keys.dart），设置 JSON / 备份里没有 key。
  final List<String> exitRiskSources;

  /// 网络出口检测保留时长（分钟）：10 / 60 / 360 / 1440，
  /// 0 = 手动刷新才测。时长内滑回出口卡用缓存结果（显示
  /// 更新时间）不重复检测；出口/池变化或手动刷新才重测。
  /// 推荐 60。
  int exitProbeRetentionMinutes;

  /// Recent confirmed manual fault switches, newest first
  /// (capped at 20, one per pin). See [ManualFailoverEvent].
  final List<ManualFailoverEvent> manualFailoverEvents;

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

  /// 链路追踪勾选参与测试的条件键：domain / app / port /
  /// network / protocol。未勾选的值保留填写但不参与判定。
  final List<String> traceEnabledConditions;

  /// 链路追踪测过的应用（最新在前，引擎封顶 12 条、按包名去重）：
  /// 应用选择处以历史 chips 展示，点按填入、可单条删除。
  final List<TraceAppHistoryEntry> traceAppHistory;

  /// 工具页已展开的分组键（ToolsCardGroups 注册表）。
  /// 默认空 = 全部折叠，只露组头与摘要。
  final List<String> toolsExpandedGroups;

  /// User-added unlock targets (name + URL + own switch).
  final List<CustomUnlockTarget> customUnlockTargets;

  /// Automation rules, executed in-app by the automation engine.
  final List<AutomationRule> automationRules;

  /// Recent automation executions, newest first (capped at 30 by
  /// the engine wiring in engine_controller).
  final List<AutomationHistoryEntry> automationHistory;

  /// 卡片样式：全局默认 + 首页/策略/洞察/工具/规则/代理/订阅覆盖 + 单卡
  /// （slot）覆盖，见 card_style.dart。推荐值即出厂默认
  /// （奶油渐变 + 详细、无覆盖）；恢复推荐只重置配置，
  /// 不删用户保存的 [cardPresetLibrary] 我的样式。
  CardStyleConfig cardStyleConfig;

  /// 用户保存的命名卡片样式（我的样式），与配置分开持久化，
  /// 恢复推荐/重置样式都不动它。
  CardPresetLibrary cardPresetLibrary;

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
        'tlsSkipVerify': tlsSkipVerify,
        'tlsFingerprint': tlsFingerprint,
        'autoCheckUpdate': autoCheckUpdate,
        'rulesetAutoUpdate': rulesetAutoUpdate,
        'rulesetAutoUpdateIntervalHours': rulesetAutoUpdateIntervalHours,
        'rulesetDownloadViaProxy': rulesetDownloadViaProxy,
        'connectProbeEnabled': connectProbeEnabled,
        // Legacy mirror for rollback to builds that only know
        // exitProbeTiming; fromJson prefers the new bool.
        'exitProbeTiming': connectProbeEnabled ? 'onOpen' : 'off',
        'failoverCheckIntervalSeconds': failoverCheckIntervalSeconds,
        'smartUrltestIntervalSeconds': smartUrltestIntervalSeconds,
        'smartUrltestToleranceMs': smartUrltestToleranceMs,
        'loadBalanceCheckIntervalSeconds': loadBalanceCheckIntervalSeconds,
        'loadBalanceToleranceMs': loadBalanceToleranceMs,
        'probeUrl': probeUrl,
        'trafficRefreshSeconds': trafficRefreshSeconds,
        'backgroundTrafficStatsSeconds': backgroundTrafficStatsSeconds,
        'homeAnimation': homeAnimation,
        'homeAnimationDefaultMigrated': homeAnimationDefaultMigrated,
        'connectionOrbStyle': connectionOrbStyle,
        'connectionOrbColor': connectionOrbColor,
        'connectionOrbSpeedPercent': connectionOrbSpeedPercent,
        'connectionOrbParticles': connectionOrbParticles,
        'connectionOrbShowNodeName': connectionOrbShowNodeName,
        'connectionOrbShowPoolMode': connectionOrbShowPoolMode,
        'connectionOrbShowLatency': connectionOrbShowLatency,
        'connectionOrbShowProtocolRegion': connectionOrbShowProtocolRegion,
        'connectionOrbShowProbeTime': connectionOrbShowProbeTime,
        'urltestIntervalMinutes': urltestIntervalMinutes,
        'urltestToleranceMs': urltestToleranceMs,
        'manualFailoverEnabled': manualFailoverEnabled,
        'exitRiskSources': exitRiskSources,
        'exitProbeRetentionMinutes': exitProbeRetentionMinutes,
        'manualFailoverEvents': manualFailoverEvents
            .map((ManualFailoverEvent e) => e.toJson())
            .toList(),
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
        'traceEnabledConditions': traceEnabledConditions,
        'traceAppHistory': traceAppHistory
            .map((TraceAppHistoryEntry e) => e.toJson())
            .toList(),
        'toolsExpandedGroups': toolsExpandedGroups,
        'customUnlockTargets': customUnlockTargets
            .map((CustomUnlockTarget t) => t.toJson())
            .toList(),
        'automationRules':
            automationRules.map((AutomationRule r) => r.toJson()).toList(),
        'automationHistory': automationHistory
            .map((AutomationHistoryEntry e) => e.toJson())
            .toList(),
        'cardStyleConfig': cardStyleConfig.toJson(),
        'cardPresetLibrary': cardPresetLibrary.toJson(),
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
        // Absent (older state) defaults to on; a stored false is
        // kept for compat but the compiler forces LAN auth
        // regardless, so it cannot reopen an unauthenticated LAN.
        lanAuthEnabled: json['lanAuthEnabled'] != false,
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
        tlsSkipVerify: json['tlsSkipVerify'] == true,
        tlsFingerprint: json['tlsFingerprint']?.toString() ?? '',
        autoCheckUpdate: json['autoCheckUpdate'] != false,
        rulesetAutoUpdate: json['rulesetAutoUpdate'] != false,
        rulesetAutoUpdateIntervalHours:
            (json['rulesetAutoUpdateIntervalHours'] as num?)?.toInt() ?? 168,
        rulesetDownloadViaProxy: json['rulesetDownloadViaProxy'] != false,
        connectProbeEnabled: _connectProbeEnabledFromJson(json),
        failoverCheckIntervalSeconds:
            ((json['failoverCheckIntervalSeconds'] as num?)?.toInt() ?? 120)
                .clamp(10, 3600)
                .toInt(),
        smartUrltestIntervalSeconds: _smartUrltestIntervalFromJson(json),
        smartUrltestToleranceMs: _smartUrltestToleranceFromJson(json),
        loadBalanceCheckIntervalSeconds: _loadBalanceIntervalFromJson(json),
        loadBalanceToleranceMs: _loadBalanceToleranceFromJson(json),
        probeUrl: _probeUrlFromJson(json['probeUrl']),
        trafficRefreshSeconds:
            ((json['trafficRefreshSeconds'] as num?)?.toInt() ?? 2)
                .clamp(1, 60)
                .toInt(),
        backgroundTrafficStatsSeconds:
            ((json['backgroundTrafficStatsSeconds'] as num?)?.toInt() ?? 60)
                .clamp(0, 3600)
                .toInt(),
        homeAnimation: json['homeAnimationDefaultMigrated'] == true
            ? (json['homeAnimation'] == 'stopAfter' ? 'stopAfter' : 'always')
            : 'always',
        homeAnimationDefaultMigrated: true,
        connectionOrbStyle: const <String>{
          'rainbowParticles',
          'glassCloud',
          'deepSpace',
          'earthRoute',
          'minimalBreathing',
        }.contains(json['connectionOrbStyle'])
            ? json['connectionOrbStyle'].toString()
            : 'rainbowParticles',
        connectionOrbColor:
            ((json['connectionOrbColor'] as num?)?.toInt() ?? 0xFF5B4BDB) |
                0xFF000000,
        connectionOrbSpeedPercent:
            ((json['connectionOrbSpeedPercent'] as num?)?.toInt() ?? 100)
                .clamp(50, 200)
                .toInt(),
        connectionOrbParticles: json['connectionOrbParticles'] != false,
        connectionOrbShowNodeName: json['connectionOrbShowNodeName'] != false,
        connectionOrbShowPoolMode: json['connectionOrbShowPoolMode'] != false,
        connectionOrbShowLatency: json['connectionOrbShowLatency'] != false,
        connectionOrbShowProtocolRegion:
            json['connectionOrbShowProtocolRegion'] != false,
        connectionOrbShowProbeTime: json['connectionOrbShowProbeTime'] != false,
        urltestIntervalMinutes:
            ((json['urltestIntervalMinutes'] as num?)?.toInt() ?? 15)
                .clamp(1, 60)
                .toInt(),
        urltestToleranceMs:
            ((json['urltestToleranceMs'] as num?)?.toInt() ?? 50)
                .clamp(0, 1000)
                .toInt(),
        // Absent (older state) defaults to on, matching the
        // constructor; only an explicit false turns it off.
        manualFailoverEnabled: json['manualFailoverEnabled'] != false,
        exitRiskSources: json['exitRiskSources'] is List
            ? (json['exitRiskSources'] as List)
                .map((Object? v) => v.toString())
                .where((String v) => const <String>{
                      'ipquery',
                      'iplocate',
                      'proxycheck',
                      'ipapi',
                    }.contains(v))
                .toSet()
                .toList()
            : null,
        exitProbeRetentionMinutes: const <int>{0, 10, 60, 360, 1440}
                .contains(json['exitProbeRetentionMinutes'])
            ? json['exitProbeRetentionMinutes'] as int
            : 60,
        manualFailoverEvents:
            _manualFailoverEventsFromJson(json['manualFailoverEvents']),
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
        traceEnabledConditions: json['traceEnabledConditions'] is List
            ? (json['traceEnabledConditions'] as List)
                .map((Object? v) => v.toString())
                .where((String v) => const <String>{
                      'domain',
                      'app',
                      'port',
                      'network',
                      'protocol',
                    }.contains(v))
                .toSet()
                .toList()
            : <String>['domain', 'app'],
        traceAppHistory: _traceAppHistoryFromJson(json['traceAppHistory']),
        toolsExpandedGroups: json['toolsExpandedGroups'] is List
            ? (json['toolsExpandedGroups'] as List)
                .map((Object? v) => v.toString())
                // Registry-driven whitelist: a future tools
                // group persists its expanded state with no
                // store change.
                .where((String v) => ToolsCardGroups.keys.contains(v))
                .toSet()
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
        cardStyleConfig: json['cardStyleConfig'] is Map
            ? CardStyleConfig.fromJson(
                (json['cardStyleConfig'] as Map).cast<String, dynamic>())
            : CardStyleConfig.factory,
        cardPresetLibrary: json['cardPresetLibrary'] is Map
            ? CardPresetLibrary.fromJson(
                (json['cardPresetLibrary'] as Map).cast<String, dynamic>())
            : const CardPresetLibrary(),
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

/// Detailed failure wording for a stored/probed [error]: the
/// refined reasons the probe layer classifies （超时 / DNS 解析
/// 失败 / 连接被拒绝 / 网络不可达 / 连接被重置 / 代理认证失败 /
/// 节点地址不完整 / HTTP … / UDP 不支持） stay detailed instead
/// of collapsing every failure into 未连通. One implementation
/// for the live ProbeResult label and the persisted
/// [NodeLatency] label, so a reason measured now reads the
/// same after a restart. Unknown / empty errors fall back to
/// 未连通 (never a raw socket string in a chip).
String detailedLatencyFailureLabel(String? error) {
  final String e = error ?? '';
  if (e.contains('超时')) return LatencyLabels.timeout;
  if (e.contains('UDP') && e.contains('不支持')) {
    return LatencyLabels.udpUnsupported;
  }
  for (final String known in const <String>[
    'DNS 解析失败',
    '连接被拒绝',
    '网络不可达',
    '连接被重置',
    '代理认证失败',
    '节点地址不完整',
  ]) {
    if (e.contains(known)) return known;
  }
  if (e.contains('HTTP')) return e;
  return LatencyLabels.unreachable;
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

  /// Unified failure wording for the latest probe; null when
  /// [ok]. Detailed reasons pass through
  /// ([detailedLatencyFailureLabel]) instead of collapsing to
  /// 未连通， matching the live probe label.
  String? get failureLabel => ok ? null : detailedLatencyFailureLabel(error);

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
        // Missing = legacy strategy template; a present but
        // unknown value is corrupt/future data and must not
        // read back as a full-strategy scope (fail-closed,
        // mirrors ImportScopeNames.normalize in app_controller).
        scope: switch (json['scope']?.toString()) {
          null => 'nodesAndStrategy',
          'nodesOnly' ||
          'nodesAndPools' ||
          'nodesAndStrategy' ||
          'nodesAndTemplate' =>
            json['scope'].toString(),
          _ => 'nodesOnly',
        },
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
    Map<String, List<ChainHop>>? nodeChainHops,
    Map<String, NodeLatency>? nodeLatencies,
    Map<String, NodeOverride>? nodeOverrides,
    this.selectedNodeId,
  })  : favoriteNodeIds = favoriteNodeIds ?? <String>[],
        poolFavoriteNodeIds = poolFavoriteNodeIds ?? <String, List<String>>{},
        groupSelections = groupSelections ?? <String, String>{},
        nodeDetours = nodeDetours ?? <String, String>{},
        nodeChainHops = nodeChainHops ?? <String, List<ChainHop>>{},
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
  final Map<String, List<ChainHop>> nodeChainHops;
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
        if (nodeChainHops.isNotEmpty)
          'nodeChainHops': nodeChainHops.map(
            (k, v) => MapEntry<String, dynamic>(
                k, v.map((ChainHop h) => h.toJson()).toList()),
          ),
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
      nodeChainHops: nodeChainHopsFromJson(json['nodeChainHops']),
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

/// 首页「流量与会话」卡折叠后的紧凑样式（卡片右上角选择，
/// 不进设置页）。未知/损坏的持久值回落 [fiveTiles]。
enum HomeTrafficCollapsedStyle {
  fiveTiles,
  rateHero,
  miniRiver,
  dualRings;

  static HomeTrafficCollapsedStyle fromName(Object? name) => switch (name) {
        'rateHero' => rateHero,
        'miniRiver' => miniRiver,
        'dualRings' => dualRings,
        _ => fiveTiles,
      };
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
    Map<String, List<ChainHop>>? nodeChainHops,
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
    this.poolSelfHealSnapshot,
    this.poolSelfHealHandledFingerprint,
    this.manualEnabled = true,
    this.homeCards,
    this.homeOtherRoutesCollapsed = true,
    this.homeTrafficCollapsed = true,
    this.homeConnectionCollapsed = true,
    this.homeExitCollapsed = true,
    this.homeNetworkCollapsed = true,
    this.strategyLayout = StrategyLayout.tabs,
    this.strategySceneCollapsed = true,
    this.strategyFlowCollapsed = true,
    this.subscriptionAssetChoice = 'retain',
    this.toolsLayout = ToolsLayout.grouped,
    this.insightsNowCollapsed = true,
    this.homeTrafficCollapsedStyle = HomeTrafficCollapsedStyle.fiveTiles,
    Map<String, String>? homeCardCollapsedStyles,
    Map<String, String>? homeCardExpandedStyles,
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
        nodeChainHops = nodeChainHops ?? <String, List<ChainHop>>{},
        subscriptionTemplates =
            subscriptionTemplates ?? <SubscriptionTemplate>[],
        userScenarios = userScenarios ?? <RoutingProfile>[],
        customImportTemplates =
            customImportTemplates ?? <CustomImportTemplate>[],
        homeCardCollapsedStyles = sanitizeHomeCardStyles(
          homeCardCollapsedStyles,
          validNames: HomeCardCollapsedStyle.values
              .map((HomeCardCollapsedStyle s) => s.name)
              .toSet(),
          defaultName: HomeCardCollapsedStyle.line.name,
        ),
        homeCardExpandedStyles = sanitizeHomeCardStyles(
          homeCardExpandedStyles,
          validNames: HomeCardExpandedStyle.values
              .map((HomeCardExpandedStyle s) => s.name)
              .toSet(),
          defaultName: HomeCardExpandedStyle.standard.name,
        ),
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

  /// Chain proxy: node id -> front (detour) node id. The node's
  /// own/legacy single front (dialer-proxy resolved at import,
  /// or set before multi-hop chains existed).
  final Map<String, String> nodeDetours;

  /// Node id -> upstream chain hops: the multi-hop override of
  /// [nodeDetours]. Present (non-empty) wins at compile time;
  /// [nodeDetours] then only feeds inherit hops. A one-node-hop
  /// chain mirrors into [nodeDetours] for older builds.
  final Map<String, List<ChainHop>> nodeChainHops;

  /// Routing profile produced by the last import-mode application
  /// (preset for nodes-only, mapped policies otherwise).
  RoutingProfile? activeProfile;

  /// Templates captured from subscription strategy imports, newest
  /// first; one per source subscription.
  final List<SubscriptionTemplate> subscriptionTemplates;

  /// User-saved rule templates （规则模板）: full routing profiles captured
  /// from the strategy page, newest first.
  final List<RoutingProfile> userScenarios;

  /// Home-screen card ids in display order (see HomeCards).
  /// Null = never customised, resolves to the default layout.
  List<String>? homeCards;

  /// 首页「其他路线」区是否折叠（默认折叠，展开后记住）。只在首页点按
  /// 标题行切换，不进设置页；折叠后只留一行展开入口。
  bool homeOtherRoutesCollapsed;

  /// 首页「流量与会话」卡是否折叠（默认收起，用户展开后记住）。只在
  /// 卡片标题旁切换，不进设置页；折叠后按
  /// [homeTrafficCollapsedStyle] 显示紧凑样式。
  bool homeTrafficCollapsed;

  /// 首页连接 / 默认出口 / 网络出口卡是否折叠（默认展开，
  /// 折叠后只留标题行与摘要，状态持久记住）。
  bool homeConnectionCollapsed;
  bool homeExitCollapsed;
  bool homeNetworkCollapsed;

  /// 策略页总览布局（页签默认 / 一页滚动），在策略页
  /// 标题行选择并持久记住；恢复推荐回到页签，存量宫格值迁移到页签。
  StrategyLayout strategyLayout;

  /// 策略页场景条是否折叠（默认折叠成瘦身条，展开后记住）。
  /// 折叠状态本身不是样式，恢复推荐不动它。
  bool strategySceneCollapsed;

  /// Last template-switch pick for subscription rules/groups
  /// (`retain` default / `stash`), remembered as the next
  /// prompt's preselect. Internal state only — deliberately
  /// no settings entry; `clear` is never stored here.
  String subscriptionAssetChoice;

  /// 策略页流量走向卡是否折叠（默认折叠，展开后记住）。
  bool strategyFlowCollapsed;

  /// 工具页布局（A 分组列表默认 / B 页签 / C 宫格），在工具页
  /// 页头调色板菜单选择并持久记住；恢复推荐回到 A 分组列表。
  ToolsLayout toolsLayout;

  /// 洞察页「现在」区块卡是否折叠（默认折叠只留真实摘要，
  /// 展开后记住）。折叠状态本身不是样式，恢复推荐不动它。
  bool insightsNowCollapsed;

  /// 流量卡折叠样式（卡片右上角选择并记住，不进设置页）。
  HomeTrafficCollapsedStyle homeTrafficCollapsedStyle;

  /// 首页每卡折叠摘要样式（卡 id → [HomeCardCollapsedStyle]
  /// 名；缺省 = 单行摘要）。流量卡用上面四种专用样式，不进
  /// 这张表。右上角样式菜单选择并持久记住。
  final Map<String, String> homeCardCollapsedStyles;

  /// 首页每卡展开密度（卡 id → [HomeCardExpandedStyle] 名；
  /// 缺省 = 标准）。四卡共用，右上角样式菜单选择并持久记住。
  final Map<String, String> homeCardExpandedStyles;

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

  /// Pre-heal snapshot of the active profile taken by the
  /// load-time fallback-pool self-heal (see
  /// [applyPoolSelfHealOnLoad]): `{capturedAt, profileId,
  /// profile}` where `profile` is the whole pre-heal
  /// [RoutingProfile] JSON. Persisted so the heal stays
  /// rollback-able across restarts ([rollbackPoolSelfHeal]);
  /// cleared on rollback or dismiss. Null when no heal is
  /// outstanding.
  Map<String, dynamic>? poolSelfHealSnapshot;

  /// Fingerprint of the anomalous pool state already healed
  /// or already advised about (see
  /// [poolSelfHealFingerprint]). Persisted so the same state
  /// produces its explanation exactly once and a rolled-back
  /// heal is not re-applied on the next launch; a different
  /// corruption fingerprints differently and heals again.
  String? poolSelfHealHandledFingerprint;

  /// The self-heal outcome applied/advised by this load, for
  /// the UI to present once (the same text is in
  /// [loadNotices]). Transient, never serialised.
  PoolSelfHealResult? lastPoolSelfHeal;

  /// True when this load changed the document for pool
  /// self-heal / pool-id repair and the repaired document
  /// should be persisted (AppStore already writes it back
  /// best-effort; the controller may also treat this as a
  /// repaired load). Transient, never serialised.
  bool poolSelfHealApplied = false;

  /// Rolls the active profile back to the pre-heal snapshot.
  /// The restored state's fingerprint is recorded as handled
  /// first, so the next load does not simply heal it again;
  /// the user can still fix the pools by hand. Returns false
  /// when no snapshot is outstanding.
  bool rollbackPoolSelfHeal() {
    final Object? raw = poolSelfHealSnapshot?['profile'];
    if (raw is! Map) return false;
    final RoutingProfile restored = RoutingProfile.fromJson(
      raw.map(
          (dynamic k, dynamic v) => MapEntry<String, dynamic>(k.toString(), v)),
    );
    activeProfile = restored;
    poolSelfHealHandledFingerprint = poolSelfHealFingerprint(restored);
    poolSelfHealSnapshot = null;
    return true;
  }

  /// Accepts the heal and drops its rollback snapshot.
  void dismissPoolSelfHeal() {
    poolSelfHealSnapshot = null;
  }

  /// Human-readable load-time notices (migration, salvage,
  /// backup restore, pre-heal archive, future-schema refusal).
  /// Transient, never serialised; the controller surfaces them
  /// so a lossy load is never silent.
  final List<String> loadNotices = <String>[];

  /// Sections dropped by load-time salvage, in drop order.
  final List<String> salvagedSections = <String>[];

  /// True when load recovered this state from a backup
  /// generation because the main file was damaged/missing.
  /// Transient, never serialised; the controller persists
  /// once so the repaired document replaces the broken main
  /// file instead of re-recovering on every launch.
  bool restoredFromBackup = false;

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
        if (nodeChainHops.isNotEmpty)
          'nodeChainHops': nodeChainHops.map(
            (k, v) => MapEntry<String, dynamic>(
                k, v.map((ChainHop h) => h.toJson()).toList()),
          ),
        if (activeProfile != null) 'activeProfile': activeProfile!.toJson(),
        'subscriptionTemplates':
            subscriptionTemplates.map((t) => t.toJson()).toList(),
        'userScenarios': userScenarios.map((p) => p.toJson()).toList(),
        if (homeCards != null) 'homeCards': homeCards,
        'homeOtherRoutesCollapsed': homeOtherRoutesCollapsed,
        // Always written: expanded (false) must survive restart
        // now that collapsed is the default.
        'homeTrafficCollapsed': homeTrafficCollapsed,
        'homeConnectionCollapsed': homeConnectionCollapsed,
        'homeExitCollapsed': homeExitCollapsed,
        'homeNetworkCollapsed': homeNetworkCollapsed,
        if (strategyLayout != StrategyLayout.tabs)
          'strategyLayout': strategyLayout.name,
        'strategySceneCollapsed': strategySceneCollapsed,
        'strategyFlowCollapsed': strategyFlowCollapsed,
        if (subscriptionAssetChoice == 'stash')
          'subscriptionAssetChoice': subscriptionAssetChoice,
        if (toolsLayout != ToolsLayout.grouped) 'toolsLayout': toolsLayout.name,
        // Always written: expanded (false) must survive restart
        // now that collapsed is the default.
        'insightsNowCollapsed': insightsNowCollapsed,
        if (homeTrafficCollapsedStyle != HomeTrafficCollapsedStyle.fiveTiles)
          'homeTrafficCollapsedStyle': homeTrafficCollapsedStyle.name,
        if (homeCardCollapsedStyles.isNotEmpty)
          'homeCardCollapsedStyles': homeCardCollapsedStyles,
        if (homeCardExpandedStyles.isNotEmpty)
          'homeCardExpandedStyles': homeCardExpandedStyles,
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
        if (poolSelfHealSnapshot != null)
          'poolSelfHealSnapshot': poolSelfHealSnapshot,
        if (poolSelfHealHandledFingerprint != null)
          'poolSelfHealHandledFingerprint': poolSelfHealHandledFingerprint,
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
      nodeChainHops: nodeChainHopsFromJson(json['nodeChainHops']),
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
      homeOtherRoutesCollapsed: json['homeOtherRoutesCollapsed'] != false,
      // Absent (old documents) = never chosen = default collapsed;
      // explicit false = user expanded, remembered.
      homeTrafficCollapsed: json['homeTrafficCollapsed'] != false,
      homeConnectionCollapsed: json['homeConnectionCollapsed'] != false,
      homeExitCollapsed: json['homeExitCollapsed'] != false,
      homeNetworkCollapsed: json['homeNetworkCollapsed'] != false,
      strategyLayout: StrategyLayout.fromName(json['strategyLayout']),
      strategySceneCollapsed: json['strategySceneCollapsed'] != false,
      strategyFlowCollapsed: json['strategyFlowCollapsed'] != false,
      subscriptionAssetChoice:
          json['subscriptionAssetChoice'] == 'stash' ? 'stash' : 'retain',
      toolsLayout: ToolsLayout.fromName(json['toolsLayout']),
      insightsNowCollapsed: json['insightsNowCollapsed'] != false,
      homeTrafficCollapsedStyle:
          HomeTrafficCollapsedStyle.fromName(json['homeTrafficCollapsedStyle']),
      homeCardCollapsedStyles: asStringMap(json['homeCardCollapsedStyles']),
      homeCardExpandedStyles: asStringMap(json['homeCardExpandedStyles']),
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
      poolSelfHealSnapshot: json['poolSelfHealSnapshot'] is Map &&
              (json['poolSelfHealSnapshot'] as Map).isNotEmpty
          ? asMap(json['poolSelfHealSnapshot'])
          : null,
      poolSelfHealHandledFingerprint:
          json['poolSelfHealHandledFingerprint']?.toString(),
      settings: AppSettings.fromJson(asMap(json['settings'])),
    );
  }
}

/// Deep shape validation of a stored-state document: returns
/// the top-level sections whose present fields have the wrong
/// type (empty = the document is shape-complete).
///
/// [StoredState.fromJson] is deliberately tolerant — a section
/// replaced by a string, `policies` turned into a map, a node's
/// `tags` turned into a number all read back as empty/default
/// instead of throwing. That tolerance is right for opening
/// the app, but it must not be mistaken for completeness:
/// load uses this to prefer a complete backup generation over
/// a main file that would silently lose a section, salvage
/// drops exactly the damaged sections, and backup restore
/// rejects the whole file rather than overwriting live data
/// with the silently-emptied reading.
///
/// Only present fields are checked (absent = older document,
/// defaults apply) and unknown fields are ignored (forward
/// compatibility within a schema version). Scalar null counts
/// as absent; a null container where [StoredState.toJson]
/// always writes one counts as damaged.
List<String> damagedStoredStateSections(Map<String, dynamic> json) =>
    _damagedStoredStateSections(json, 0);

List<String> _damagedStoredStateSections(
  Map<String, dynamic> json,
  int depth,
) {
  bool isMap(Object? v) => v is Map;
  bool isListOfMaps(Object? v) => v is List && v.every((Object? e) => e is Map);
  bool isListOfStrings(Object? v) =>
      v is List && v.every((Object? e) => e is String);
  bool isListOfNums(Object? v) => v is List && v.every((Object? e) => e is num);
  bool isStringMap(Object? v) =>
      v is Map && v.values.every((Object? e) => e is String);
  bool isMapOfMaps(Object? v) =>
      v is Map && v.values.every((Object? e) => e is Map);

  /// Present, non-null fields of [m] keep their JSON types.
  bool fieldsOk(
    Map<dynamic, dynamic> m, {
    List<String> strings = const <String>[],
    List<String> nums = const <String>[],
    List<String> bools = const <String>[],
    List<String> stringLists = const <String>[],
    List<String> numLists = const <String>[],
    List<String> mapLists = const <String>[],
    List<String> maps = const <String>[],
  }) {
    bool ok(List<String> keys, bool Function(Object?) test) => keys.every(
          (String k) => !m.containsKey(k) || m[k] == null || test(m[k]),
        );
    return ok(strings, (Object? v) => v is String) &&
        ok(nums, (Object? v) => v is num) &&
        ok(bools, (Object? v) => v is bool) &&
        ok(stringLists, isListOfStrings) &&
        ok(numLists, isListOfNums) &&
        ok(mapLists, isListOfMaps) &&
        ok(maps, isMap);
  }

  bool nodeOk(Map<dynamic, dynamic> n) => fieldsOk(
        n,
        strings: const <String>[
          'id',
          'name',
          'protocol',
          'server',
          'password',
          'uuid',
          'method',
          'region',
          'subscriptionId',
        ],
        nums: const <String>['port'],
        stringLists: const <String>['tags'],
        maps: const <String>['options'],
      );

  bool subscriptionOk(Map<dynamic, dynamic> s) =>
      fieldsOk(
        s,
        strings: const <String>[
          'id',
          'name',
          'url',
          'lastUpdatedAt',
          'userAgent',
          'requestFormat',
          'customTemplateId',
          'lastImportMode',
        ],
        nums: const <String>['updateIntervalHours'],
        mapLists: const <String>['nodes'],
      ) &&
      (s['nodes'] is! List ||
          (s['nodes'] as List).every(
            (Object? e) => e is Map && nodeOk(e),
          ));

  bool poolOk(Map<dynamic, dynamic> p) => fieldsOk(
        p,
        strings: const <String>[
          'id',
          'name',
          'selectorType',
          'selectedNodeId',
          'sourceSubscriptionId',
          'urltestUrl',
        ],
        nums: const <String>[
          'excludeMultiplierAbove',
          'urltestIntervalSeconds',
          'urltestToleranceMs',
        ],
        bools: const <String>['includeAll', 'includeDirect', 'includeReject'],
        stringLists: const <String>[
          'nodeIds',
          'regionFilter',
          'excludedNodeIds',
          'chainNodeIds',
          'sourceSubscriptionIds',
          'protocolFilter',
          'nameKeywords',
          'nameExcludeKeywords',
        ],
      );

  bool chainHopsOk(Object? v) =>
      v == null ||
      (v is List &&
          v.every((Object? e) =>
              e is Map &&
              fieldsOk(e,
                  strings: const <String>['mode', 'poolId', 'nodeId'])));

  bool nodeChainHopsOk(Object? v) =>
      v == null || (v is Map && v.values.every(chainHopsOk));

  bool policyOk(Map<dynamic, dynamic> p) {
    if (!fieldsOk(
      p,
      strings: const <String>[
        'id',
        'name',
        'poolId',
        'selectorType',
        'selectedNodeId',
        'chainPoolId',
        'chainNodeId',
        'fallbackPoolId',
      ],
      nums: const <String>['priority'],
      bools: const <String>[
        'enabled',
        'logHits',
        'fallbackDirect',
        'chainFrontNone',
      ],
      maps: const <String>['action'],
    )) {
      return false;
    }
    // A policy without its flow class would read back as a
    // catch-all — semantic damage, not a legacy default
    // (toJson has always written it).
    final Object? flowClass = p['flowClass'];
    if (flowClass is! Map) return false;
    if (!fieldsOk(
      flowClass,
      strings: const <String>['id', 'name', 'logic'],
      bools: const <String>['invert', 'ipIsPrivate'],
      stringLists: const <String>[
        'domains',
        'domainSuffixes',
        'domainKeywords',
        'domainRegexes',
        'ipCidrs',
        'portRanges',
        'processNames',
        'processPaths',
        'packageNames',
        'protocols',
        'networks',
        'ruleSetTags',
        'wifiSsids',
        'sourceIpCidrs',
      ],
      numLists: const <String>['ports', 'sourcePorts'],
    )) {
      return false;
    }
    if (!chainHopsOk(p['chainHops'])) return false;
    final Object? action = p['action'];
    return action == null ||
        (action is Map &&
            fieldsOk(action, strings: const <String>['type', 'rejectMethod']));
  }

  bool profileOk(Object? v) {
    if (v is! Map) return false;
    if (!fieldsOk(
      v,
      strings: const <String>[
        'id',
        'name',
        'description',
        'finalPoolId',
        'logLevel',
        'rulesetSource',
        'customRulesetTemplate',
        'preservedFinalPoolId',
      ],
      nums: const <String>['mixedPort', 'clashApiPort'],
      bools: const <String>[
        'finalDirect',
        'blockQuic',
        'tunEnabled',
        'clashApiEnabled',
      ],
      stringLists: const <String>['enabledRulesetSources'],
      mapLists: const <String>[
        'policies',
        'pools',
        'ruleSets',
        'customRulesetSources',
      ],
      maps: const <String>['dns'],
    )) {
      return false;
    }
    bool entriesOk(String key, bool Function(Map<dynamic, dynamic>) test) =>
        v[key] is! List ||
        (v[key] as List).every((Object? e) => e is Map && test(e));
    if (!entriesOk('policies', policyOk) || !entriesOk('pools', poolOk)) {
      return false;
    }
    if (!entriesOk(
      'ruleSets',
      (Map<dynamic, dynamic> r) => fieldsOk(
        r,
        strings: const <String>[
          'tag',
          'url',
          'path',
          'format',
          'downloadDetour',
          'version',
          'contentHash',
          'updatedAt',
          'sourceId',
          'displayName',
          'lastError',
        ],
        nums: const <String>[
          'updateIntervalHours',
          'sizeBytes',
          'entryCount',
        ],
        bools: const <String>['enabled', 'myRecommended'],
      ),
    )) {
      return false;
    }
    // Custom source library (absent in old backups, which carry
    // only customRulesetTemplate and migrate on read).
    if (!entriesOk(
      'customRulesetSources',
      (Map<dynamic, dynamic> r) => fieldsOk(
        r,
        strings: const <String>['id', 'name', 'urlTemplate'],
      ),
    )) {
      return false;
    }
    final Object? dns = v['dns'];
    if (dns != null &&
        !(dns is Map &&
            fieldsOk(
              dns,
              strings: const <String>[
                'remoteServer',
                'remotePath',
                'directServer',
                'directPath',
                'strategy',
                'fakeIpInet4Range',
                'fakeIpInet6Range',
              ],
              bools: const <String>['fakeIpEnabled'],
            ))) {
      return false;
    }
    final Object? bindings = v['preservedPolicyBindings'];
    if (bindings != null &&
        !(isMapOfMaps(bindings) &&
            (bindings as Map).values.every(
                  (Object? e) =>
                      chainHopsOk((e! as Map)['chainHops']) &&
                      fieldsOk(
                        e as Map,
                        strings: const <String>[
                          'poolId',
                          'chainPoolId',
                          'chainNodeId',
                          'fallbackPoolId',
                        ],
                        bools: const <String>[
                          'fallbackDirect',
                          'chainFrontNone'
                        ],
                      ),
                ))) {
      return false;
    }
    final Object? preservedPools = v['preservedBuiltinPools'];
    return preservedPools == null ||
        (isMapOfMaps(preservedPools) &&
            (preservedPools as Map)
                .values
                .every((Object? e) => poolOk(e as Map)));
  }

  bool templateOk(Map<dynamic, dynamic> t) =>
      fieldsOk(
        t,
        strings: const <String>[
          'id',
          'subscriptionId',
          'name',
          'scope',
          'updatedAt',
        ],
      ) &&
      // The profile is the template; missing/wrong-typed would
      // read back as an empty strategy.
      profileOk(t['profile']) &&
      (t['baseProfile'] == null || profileOk(t['baseProfile']));

  bool metaOk(Map<dynamic, dynamic> m) => fieldsOk(
        m,
        strings: const <String>[
          'expiresAt',
          'formatLabel',
          'lastError',
          'profileWebPageUrl',
          'sourceFileName',
          'contentType',
          'finalUrl',
        ],
        nums: const <String>[
          'usedBytes',
          'totalBytes',
          'profileUpdateIntervalHours',
        ],
        bools: const <String>['enabled', 'containsStrategy', 'fetchViaProxy'],
      );

  bool latencyOk(Map<dynamic, dynamic> l) =>
      fieldsOk(
        l,
        strings: const <String>['checkedAt', 'source', 'error'],
        nums: const <String>['latencyMs'],
        mapLists: const <String>['history'],
      ) &&
      (l['history'] is! List ||
          (l['history'] as List).every(
            (Object? e) =>
                e is Map &&
                fieldsOk(
                  e,
                  strings: const <String>['at', 'source', 'error'],
                  nums: const <String>['ms'],
                ),
          ));

  bool overrideOk(Map<dynamic, dynamic> o) => fieldsOk(
        o,
        strings: const <String>['alias', 'region'],
        bools: const <String>['forceUsable', 'hidden'],
      );

  bool settingsOk(Map<dynamic, dynamic> s) =>
      fieldsOk(
        s,
        strings: const <String>[
          'themeMode',
          'themeId',
          'lastImportScope',
          'selectedNodeId',
          'lanUsername',
          'lanPassword',
          'tunStack',
          'ipv6Mode',
          'tlsFingerprint',
          'exitProbeTiming',
          'probeUrl',
          'dnsEcsSubnet',
          'multiplexProtocol',
          'networkStrategy',
          'tlsFragment',
          'lastUpdateCheckAt',
          'lastUpdateCheckResult',
          'language',
          'dnsSegment',
          'webdavUrl',
          'webdavUsername',
          'perAppMode',
          'webdavPassword',
          'webdavLastSyncAt',
          'webdavLastSyncResult',
          'clashApiSecret',
          'homeAnimation',
          'connectionOrbStyle',
        ],
        nums: const <String>[
          'customThemeSeed',
          'connectionOrbColor',
          'connectionOrbSpeedPercent',
          'lanPort',
          'tunMtu',
          'rulesetAutoUpdateIntervalHours',
          'allNodesProbeIntervalMinutes',
          'failoverCheckIntervalSeconds',
          'smartUrltestIntervalSeconds',
          'smartUrltestToleranceMs',
          'loadBalanceCheckIntervalSeconds',
          'loadBalanceToleranceMs',
          'trafficRefreshSeconds',
          'backgroundTrafficStatsSeconds',
          'urltestIntervalMinutes',
          'urltestToleranceMs',
          'dnsCacheCapacity',
          'dnsQueryTimeoutSeconds',
          'clashApiPort',
          'brutalUpMbps',
          'brutalDownMbps',
          'connectTimeoutSeconds',
          'socksInboundPort',
          'httpInboundPort',
          'exitProbeRetentionMinutes',
        ],
        bools: const <String>[
          'askImportScope',
          'scopeChosenOnce',
          'lanShareEnabled',
          'lanAuthEnabled',
          'autoConnectOnBoot',
          'killSwitchEnabled',
          'dnsLeakProtection',
          'ipv6LeakProtection',
          'webrtcLeakProtection',
          'sniffEnabled',
          'verboseCoreLogs',
          'unifiedDelayEnabled',
          'connectProbeEnabled',
          'tlsSkipVerify',
          'autoCheckUpdate',
          'rulesetAutoUpdate',
          'rulesetDownloadViaProxy',
          'homeAnimationDefaultMigrated',
          'connectionOrbParticles',
          'connectionOrbShowNodeName',
          'connectionOrbShowPoolMode',
          'connectionOrbShowLatency',
          'connectionOrbShowProtocolRegion',
          'connectionOrbShowProbeTime',
          'manualFailoverEnabled',
          'interruptExistConnections',
          'dnsDisableCache',
          'dnsDisableExpire',
          'dnsReverseMapping',
          'dnsOptimisticCache',
          'nodeDomainResolverDirectDoh',
          'cacheFileEnabled',
          'cacheStoreDns',
          'clashApiEnabled',
          'multiplexEnabled',
          'tcpFastOpen',
          'udpFragment',
          'dnsRespectRules',
          'dnsFallbackFilter',
        ],
        stringLists: const <String>[
          'perAppPackages',
          'disabledUnlockTargets',
          'extraEnabledUnlockTargets',
          'customProbeDomains',
          'simHistory',
          'traceEnabledConditions',
          'toolsExpandedGroups',
          'exitRiskSources',
        ],
        mapLists: const <String>[
          'customUnlockTargets',
          'automationRules',
          'automationHistory',
          'traceAppHistory',
          'manualFailoverEvents',
        ],
      ) &&
      (s['manualFailoverEvents'] is! List ||
          (s['manualFailoverEvents'] as List).every(
            (Object? e) =>
                e is Map &&
                fieldsOk(
                  e,
                  strings: const <String>[
                    'at',
                    'scope',
                    'poolId',
                    'policyId',
                    'fromNodeId',
                    'fromNodeName',
                    'toNodeId',
                    'toNodeName',
                    'reason',
                  ],
                ),
          )) &&
      (s['traceAppHistory'] is! List ||
          (s['traceAppHistory'] as List).every(
            (Object? e) =>
                e is Map &&
                fieldsOk(e, strings: const <String>['name', 'packageName']),
          )) &&
      (s['customUnlockTargets'] is! List ||
          (s['customUnlockTargets'] as List).every(
            (Object? e) =>
                e is Map &&
                fieldsOk(e,
                    strings: const <String>['name', 'url'],
                    bools: const <String>['enabled']),
          )) &&
      (s['automationRules'] is! List ||
          (s['automationRules'] as List).every(
            (Object? e) =>
                e is Map &&
                fieldsOk(
                  e,
                  strings: const <String>[
                    'id',
                    'name',
                    'kind',
                    'ssid',
                    'startTime',
                    'endTime',
                    'action',
                    'targetProfileId',
                    'targetProfileName',
                  ],
                  bools: const <String>['enabled', 'chargingWhen'],
                ),
          )) &&
      (s['automationHistory'] is! List ||
          (s['automationHistory'] as List).every(
            (Object? e) =>
                e is Map &&
                fieldsOk(
                  e,
                  strings: const <String>['at', 'summary'],
                  bools: const <String>['success'],
                  stringLists: const <String>['ruleNames'],
                ),
          ));

  bool rollbackOk(Map<dynamic, dynamic> r) =>
      fieldsOk(
        r,
        strings: const <String>['capturedAt', 'selectedNodeId'],
        stringLists: const <String>['favoriteNodeIds'],
        maps: const <String>[
          'subscription',
          'meta',
          'activeProfile',
          'template',
          'importedBase',
          'poolFavoriteNodeIds',
          'groupSelections',
          'nodeDetours',
          'nodeChainHops',
          'nodeLatencies',
          'nodeOverrides',
        ],
      ) &&
      (r['subscription'] == null ||
          (r['subscription'] is Map &&
              subscriptionOk(r['subscription'] as Map))) &&
      (r['meta'] == null || (r['meta'] is Map && metaOk(r['meta'] as Map))) &&
      (r['activeProfile'] == null || profileOk(r['activeProfile'])) &&
      (r['template'] == null ||
          (r['template'] is Map && templateOk(r['template'] as Map))) &&
      (r['importedBase'] == null || profileOk(r['importedBase'])) &&
      (r['poolFavoriteNodeIds'] == null ||
          (r['poolFavoriteNodeIds'] is Map &&
              (r['poolFavoriteNodeIds'] as Map)
                  .values
                  .every(isListOfStrings))) &&
      (r['groupSelections'] == null || isStringMap(r['groupSelections'])) &&
      (r['nodeDetours'] == null || isStringMap(r['nodeDetours'])) &&
      nodeChainHopsOk(r['nodeChainHops']) &&
      (r['nodeLatencies'] == null ||
          (isMapOfMaps(r['nodeLatencies']) &&
              (r['nodeLatencies'] as Map)
                  .values
                  .every((Object? e) => latencyOk(e as Map)))) &&
      (r['nodeOverrides'] == null ||
          (isMapOfMaps(r['nodeOverrides']) &&
              (r['nodeOverrides'] as Map)
                  .values
                  .every((Object? e) => overrideOk(e as Map))));

  final List<String> damaged = <String>[];
  void section(String key, bool Function(Object?) ok, {bool nullable = false}) {
    if (!json.containsKey(key)) return;
    final Object? value = json[key];
    if (value == null) {
      if (!nullable) damaged.add(key);
      return;
    }
    if (!ok(value)) damaged.add(key);
  }

  bool listEntriesOk(Object? v, bool Function(Map<dynamic, dynamic>) test) =>
      isListOfMaps(v) && (v as List).every((Object? e) => test(e as Map));
  bool mapEntriesOk(Object? v, bool Function(Map<dynamic, dynamic>) test) =>
      isMapOfMaps(v) && (v as Map).values.every((Object? e) => test(e as Map));

  section('subscriptions', (Object? v) => listEntriesOk(v, subscriptionOk));
  section('manualNodes', (Object? v) => listEntriesOk(v, nodeOk));
  section('metaBySubscriptionId', (Object? v) => mapEntriesOk(v, metaOk));
  section('scopeBySubscriptionId', isStringMap);
  section('groupSelections', isStringMap);
  section('favoriteNodeIds', isListOfStrings);
  section(
    'poolFavoriteNodeIds',
    (Object? v) => v is Map && v.values.every(isListOfStrings),
  );
  section('nodeLatencies', (Object? v) => mapEntriesOk(v, latencyOk));
  section('nodeDetours', isStringMap);
  section('nodeChainHops', nodeChainHopsOk);
  section('activeProfile', profileOk, nullable: true);
  section('subscriptionTemplates', (Object? v) => listEntriesOk(v, templateOk));
  section('userScenarios',
      (Object? v) => isListOfMaps(v) && (v as List).every(profileOk));
  section('homeCards', isListOfStrings, nullable: true);
  section('strategyLayout', (Object? v) => v is String);
  section('strategySceneCollapsed', (Object? v) => v is bool);
  section('strategyFlowCollapsed', (Object? v) => v is bool);
  section('subscriptionAssetChoice', (Object? v) => v is String);
  section('toolsLayout', (Object? v) => v is String);
  section('insightsNowCollapsed', (Object? v) => v is bool);
  section(
    'customImportTemplates',
    (Object? v) => listEntriesOk(
      v,
      (Map<dynamic, dynamic> t) => fieldsOk(
        t,
        strings: const <String>[
          'id',
          'name',
          'listPath',
          'nameField',
          'serverField',
          'portField',
          'protocolField',
          'defaultProtocol',
          'uuidField',
          'passwordField',
          'methodField',
          'usernameField',
        ],
      ),
    ),
  );
  section('subscriptionOrder', isListOfStrings);
  section('manualEnabled', (Object? v) => v is bool);
  section('poolSortModes', isStringMap);
  section('poolLastAutoSelectors', isStringMap);
  section(
    'importedProfileBases',
    (Object? v) => isMapOfMaps(v) && (v as Map).values.every(profileOk),
  );
  section('nodeOverrides', (Object? v) => mapEntriesOk(v, overrideOk));
  section('subscriptionRollbacks', (Object? v) => mapEntriesOk(v, rollbackOk));
  section(
    'preRestoreSnapshot',
    (Object? v) =>
        v is Map &&
        fieldsOk(v, strings: const <String>['capturedAt']) &&
        v['state'] is Map &&
        // The snapshot holds a whole state document (its own
        // snapshot stripped); validate it too, depth-capped so
        // a crafted nesting cannot recurse forever.
        depth < 2 &&
        _damagedStoredStateSections(
          (v['state'] as Map)
              .map((dynamic k, dynamic e) => MapEntry<String, dynamic>(
                    k.toString(),
                    e,
                  )),
          depth + 1,
        ).isEmpty,
    nullable: true,
  );
  section('settings', (Object? v) => v is Map && settingsOk(v));
  return damaged;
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

/// Load-time pool repair, run on every parsed document
/// before it reaches the controller:
///
///  * pool-id repairs [RoutingProfile.fromJson] already made
///    (duplicate/empty ids re-keyed) are surfaced as a load
///    notice instead of staying silent;
///  * the active profile goes through [healFallbackPool]
///    against the full node count. Strong evidence heals
///    (imported definition split to `Proxy（订阅）`, catch-all
///    restored include-all + auto, references untouched),
///    weak evidence only advises. Either way the explanation
///    is added to [StoredState.loadNotices] exactly once for
///    that anomalous state: the fingerprint is persisted in
///    [StoredState.poolSelfHealHandledFingerprint], a heal's
///    pre-state snapshot in
///    [StoredState.poolSelfHealSnapshot] for rollback, and
///    [StoredState.lastPoolSelfHeal] carries the structured
///    event for the UI. A state whose fingerprint is already
///    handled — including one the user rolled back — is left
///    exactly as found.
///
/// Returns true when the document changed (heal applied,
/// advisory recorded, or pool-id repairs to persist), so the
/// caller writes the repaired document back once instead of
/// re-detecting the same state on every launch. Other entry
/// points that materialise a [StoredState] outside
/// [AppStore.load] (backup restore) should call this too
/// before persisting.
bool applyPoolSelfHealOnLoad(StoredState state) {
  bool changed = false;
  final List<String> repairs = <String>[
    ...?state.activeProfile?.loadPoolIdRepairs,
    for (final RoutingProfile profile in state.userScenarios)
      ...profile.loadPoolIdRepairs,
    for (final SubscriptionTemplate template
        in state.subscriptionTemplates) ...<String>[
      ...template.profile.loadPoolIdRepairs,
      ...?template.baseProfile?.loadPoolIdRepairs,
    ],
    for (final RoutingProfile profile in state.importedProfileBases.values)
      ...profile.loadPoolIdRepairs,
  ];
  if (repairs.isNotEmpty) {
    state.loadNotices.add(
      '出口池 id 已修复（${repairs.length} 处）：${repairs.join('；')}',
    );
    changed = true;
  }
  final RoutingProfile? active = state.activeProfile;
  if (active != null) {
    final PoolSelfHealResult result = healFallbackPool(
      active,
      totalNodeCount: state.allNodes.length,
    );
    if (result.needsAttention &&
        result.fingerprint != state.poolSelfHealHandledFingerprint) {
      state.poolSelfHealHandledFingerprint = result.fingerprint;
      state.lastPoolSelfHeal = result;
      if (result.changed) {
        state.activeProfile = result.profile;
        state.poolSelfHealSnapshot = <String, dynamic>{
          'capturedAt': DateTime.now().toIso8601String(),
          'profileId': active.id,
          'profile': result.snapshotJson,
        };
      }
      if (result.notice != null) state.loadNotices.add(result.notice!);
      changed = true;
    }
  }
  if (changed) state.poolSelfHealApplied = true;
  return changed;
}

/// Reads/writes [StoredState] as one JSON file, with two
/// rotating backup generations (`<file>.bak.1`, `<file>.bak.2`)
/// refreshed on every save. Load prefers a complete document:
/// it first tries main -> bak.1 -> bak.2 -> legacy `.bak`
/// with a strict parse (no section dropped), and only when no
/// generation parses whole does it salvage by section in the
/// same order — a complete previous generation beats a newer
/// document with a section amputated. Documents from a newer
/// schema are refused without touching the file.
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
    'userScenarios': '规则模板',
    'nodeLatencies': '测速记录',
    'groupSelections': '分组选择',
    'nodeDetours': '链式代理',
    'nodeChainHops': '链式多跳',
    'poolFavoriteNodeIds': '池内收藏',
    'favoriteNodeIds': '收藏节点',
    'customImportTemplates': '自定义导入模板',
    'metaBySubscriptionId': '订阅状态',
    'scopeBySubscriptionId': '导入方式记录',
    'homeCards': '首页卡片',
    'strategyLayout': '策略页布局',
    'strategySceneCollapsed': '策略场景条折叠',
    'strategyFlowCollapsed': '策略流量走向折叠',
    'subscriptionAssetChoice': '订阅规则切换选择',
    'toolsLayout': '工具页布局',
    'insightsNowCollapsed': '洞察卡折叠',
    'subscriptionOrder': '订阅排序',
    'poolSortModes': '池排序方式',
    'poolLastAutoSelectors': '池选择器记录',
    'nodeOverrides': '节点本地覆盖',
    'subscriptionRollbacks': '订阅更新回滚快照',
    'preRestoreSnapshot': '恢复前快照',
    'manualNodes': '手动节点',
    'manualEnabled': '手动节点开关',
    'subscriptions': '订阅与节点',
    'settings': '设置',
  };

  /// Corrupt-data fallback by section: a broken profile/template
  /// section must not take subscriptions and settings down with
  /// it (that was the unopenable-app failure mode). Sections are
  /// dropped cumulatively in order of expendability until the
  /// rest parses; what was dropped is reported on the state so
  /// the loss is visible, never silent.
  /// Null when every present section had to be dropped: total
  /// loss is not a salvage success, so the caller can still
  /// try the next backup generation instead of starting empty
  /// over a recoverable backup.
  StoredState? _fromJsonSalvaging(Map<String, dynamic> json) {
    final List<String> shapeDamaged = damagedStoredStateSections(json);
    if (shapeDamaged.isEmpty) {
      try {
        return StoredState.fromJson(json);
      } catch (_) {
        // Fall through to section salvage.
      }
    }
    const List<String> expendable = <String>[
      'activeProfile',
      'subscriptionTemplates',
      'importedProfileBases',
      'userScenarios',
      'nodeLatencies',
      'groupSelections',
      'nodeDetours',
      'nodeChainHops',
      'poolFavoriteNodeIds',
      'favoriteNodeIds',
      'customImportTemplates',
      'metaBySubscriptionId',
      'scopeBySubscriptionId',
      'homeCards',
      'strategyLayout',
      'strategySceneCollapsed',
      'strategyFlowCollapsed',
      'subscriptionAssetChoice',
      'toolsLayout',
      'insightsNowCollapsed',
      'subscriptionOrder',
      'poolSortModes',
      'poolLastAutoSelectors',
      'nodeOverrides',
      'subscriptionRollbacks',
      'preRestoreSnapshot',
      'manualNodes',
      'manualEnabled',
      'subscriptions',
      'settings',
    ];
    StoredState? tryDropping(List<String> dropped) {
      try {
        final Map<String, dynamic> copy = Map<String, dynamic>.of(json)
          ..removeWhere((String k, dynamic v) => dropped.contains(k));
        if (damagedStoredStateSections(copy).isNotEmpty) return null;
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
    if (shapeDamaged.isNotEmpty) {
      final StoredState? state = tryDropping(shapeDamaged);
      if (state != null) return state;
    }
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
    return null;
  }

  /// Parses one candidate file. Returns null when the file is
  /// absent/empty/not a JSON object, or (salvage mode) when
  /// nothing at all could be recovered from it; throws
  /// [FutureSchemaException] untouched, and in strict mode
  /// ([allowSalvage] false) throws whatever made the document
  /// not parse whole so the caller can try the next
  /// generation's complete copy before salvaging anything.
  Future<StoredState?> _loadCandidate(
    File file, {
    bool allowSalvage = true,
  }) async {
    if (!await file.exists()) return null;
    final String text = await file.readAsString();
    if (text.trim().isEmpty) return null;
    final Object? decoded = jsonDecode(text);
    if (decoded is! Map) return null;
    final Map<String, dynamic> raw =
        decoded.map((k, v) => MapEntry<String, dynamic>(k.toString(), v));
    final (Map<String, dynamic> json, int fromVersion) =
        migrateStoredStateJson(raw);
    if (!allowSalvage) {
      final List<String> damaged = damagedStoredStateSections(json);
      if (damaged.isNotEmpty) {
        throw FormatException('sections damaged: ${damaged.join(',')}');
      }
    }
    final StoredState? state =
        allowSalvage ? _fromJsonSalvaging(json) : StoredState.fromJson(json);
    if (state == null) return null;
    if (fromVersion < StoredState.schemaVersion) {
      state.migratedFromVersion = fromVersion;
      state.loadNotices.add(
        '本地数据已从 v$fromVersion 迁移到 v${StoredState.schemaVersion}',
      );
    }
    state.healedPolicyCount = _rawPolicyCount(json) - _statePolicyCount(state);
    if (state.healedPolicyCount < 0) state.healedPolicyCount = 0;
    // Pool self-heal / pool-id repair: apply once, explain
    // once (loadNotices + lastPoolSelfHeal), and write the
    // repaired document back so the same anomalous state is
    // not re-detected — and re-explained — on every launch.
    // The pre-heal snapshot rides inside the document for
    // rollback; the rotating backups keep the original too.
    // Best-effort: a failed write-back leaves the in-memory
    // repair in place and says so, rather than failing load.
    if (applyPoolSelfHealOnLoad(state)) {
      try {
        await saveEncoded(
          jsonEncode(state.toJson()),
          blockedReason: state.loadBlockedReason,
        );
      } catch (_) {
        state.loadNotices.add('出口池修复结果未能保存，下次启动会再次检测');
      }
    }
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

  /// Loads the state. Phase 1 tries every generation
  /// (main -> bak.1 -> bak.2 -> legacy `.bak`) with a strict
  /// parse: the newest *complete* document wins, so a main
  /// file with one broken section is restored whole from
  /// `.bak.1` instead of being salvaged with that section
  /// dropped. Phase 2, only when no generation parses whole,
  /// salvages by section in the same order. A future-schema
  /// document is refused as-is (empty state + notice + save
  /// block) so it survives until a newer build reads it.
  /// First run (no file at all) returns an empty state with
  /// no notices.
  Future<StoredState> load() async {
    final File file = await _file();
    // (candidate, notice when it parses whole, notice when it
    // is the salvaged fallback)
    final List<(File, String?, String?)> candidates =
        <(File, String?, String?)>[
      (file, null, null),
      (
        _backupFile(file, 1),
        '主数据文件有损坏，已从上一代完整备份恢复',
        '主数据文件不可读，已从上一代备份恢复',
      ),
      (
        _backupFile(file, 2),
        '主数据与上一代备份均有损坏，已从更早一代完整备份恢复',
        '主数据与上一代备份均不可读，已从更早一代备份恢复',
      ),
      (
        File('${file.path}.bak'),
        '已从旧版留档文件完整恢复数据',
        '已从旧版留档文件恢复数据',
      ),
    ];
    bool sawAnyFile = false;
    for (final bool allowSalvage in const <bool>[false, true]) {
      for (final (File candidate, String? wholeNotice, String? salvageNotice)
          in candidates) {
        try {
          if (await candidate.exists()) sawAnyFile = true;
          final StoredState? state =
              await _loadCandidate(candidate, allowSalvage: allowSalvage);
          if (state == null) continue;
          final String? notice = allowSalvage ? salvageNotice : wholeNotice;
          if (notice != null) {
            state.restoredFromBackup = true;
            state.loadNotices.insert(0, notice);
          }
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
