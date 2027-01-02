/// Engine controller: the single source of truth between the UI and
/// the core engine (models / presets / compiler) + kernel channel.
///
/// Owns:
///  - the active [RoutingProfile] (preset switching, pool selector
///    editing, policy enable/disable) with JSON persistence,
///  - the known [ProxyNode]s (fed by the subscription/data layer via
///    [setNodes]; empty until the user imports something),
///  - the connection lifecycle: compile config → prepareVpn → start,
///    with kernel state / traffic / log events flowing back,
///  - traffic history + totals and the log ring buffer that the
///    dashboard and insights pages render (real data only: no
///    kernel, no numbers),
///  - rule-set updates via [HttpRulesetUpdater].
///
/// Failure honesty: when the native kernel is not merged yet the
/// method channel throws [MissingPluginException]; that surfaces as
/// [KernelState.error] + [lastError] instead of a fake "connected".
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/bundled_rulesets.dart';
import '../core/compiler.dart';
import '../core/custom_ruleset.dart';
import '../core/local_proxy_client.dart' show applyLocalProxy;
import '../core/models.dart';
import '../core/presets.dart';
import '../core/probe_auth.dart'
    show
        adoptLocalProxyCredentials,
        adoptLocalProxyPassword,
        clearRunningMixedAuth,
        isProbeUsername,
        kLocalProxyUsername,
        kProbeDirectUsername,
        lanSharesMixedPort,
        probeUsernameForPolicy,
        probeUsernameForPool,
        registerMixedAuthFromSettings,
        registerRunningMixedAuth,
        rotateLocalProxyCredentials;
import '../core/ruleset_recommendation.dart';
import '../core/ruleset_sources.dart';
import '../core/ruleset_updater.dart';
import '../data/app_controller.dart';
import '../data/app_store.dart' hide kDefaultProbeUrl;
import '../data/daily_traffic.dart';
import '../data/node_probe.dart';
import '../platform/device_state.dart';
import '../platform/kernel_channel.dart';
import 'automation_engine.dart';

// ---------------------------------------------------------------------------
// Persistence
// ---------------------------------------------------------------------------

/// Where the engine state JSON lives. The data layer (route A) can
/// supply its own store; [FileEngineStateStore] is the default.
abstract class EngineStateStore {
  Future<Map<String, dynamic>?> load();
  Future<void> save(Map<String, dynamic> state);

  /// Directory for cached rule-set files.
  String get rulesetDirectory;
}

class FileEngineStateStore implements EngineStateStore {
  FileEngineStateStore(this.directoryPath, {this.onError});

  /// Corrupt/unreadable state reports here (engine log) instead
  /// of vanishing; startup still falls back to presets.
  void Function(String level, String message)? onError;

  /// App-private directory (application support dir on device).
  final String directoryPath;

  File get _file => File('$directoryPath/engine_state.json');

  @override
  String get rulesetDirectory => '$directoryPath/rulesets';

  @override
  Future<Map<String, dynamic>?> load() async {
    try {
      if (!await _file.exists()) return null;
      final decoded = jsonDecode(await _file.readAsString());
      if (decoded is Map) {
        return decoded.map((k, v) => MapEntry(k.toString(), v));
      }
    } catch (e) {
      // Corrupt state must never brick startup; fall back to presets.
      onError?.call('warn', '引擎状态文件读取失败，已回退默认方案：$e');
    }
    return null;
  }

  @override
  Future<void> save(Map<String, dynamic> state) async {
    await Directory(directoryPath).create(recursive: true);
    final temp = File('${_file.path}.tmp');
    await temp.writeAsString(jsonEncode(state), flush: true);
    await temp.rename(_file.path);
  }
}

class MemoryEngineStateStore implements EngineStateStore {
  Map<String, dynamic>? _state;

  @override
  String get rulesetDirectory =>
      '${Directory.systemTemp.path}/skylane-rulesets';

  @override
  Future<Map<String, dynamic>?> load() async => _state;

  @override
  Future<void> save(Map<String, dynamic> state) async {
    _state = state;
  }
}

// ---------------------------------------------------------------------------
// Traffic / logs / insights shapes
// ---------------------------------------------------------------------------

/// One throughput sample for the dashboard chart (Mbps).
///
/// Rates are sanitised on construction: libbox reports signed
/// per-second diffs, and a kernel restart / counter reset makes
/// the diff hugely negative for one sample. A negative (or
/// non-finite) rate is not a real measurement, so it reads as 0
/// here — otherwise it entered the history verbatim and the
/// sparkline mapped it far below its card (the downward spike
/// drawn through the whole home page).
class TrafficPoint {
  TrafficPoint({
    required this.at,
    required double downloadMbps,
    required double uploadMbps,
  })  : downloadMbps = sanitizeRateMbps(downloadMbps),
        uploadMbps = sanitizeRateMbps(uploadMbps);

  final DateTime at;
  final double downloadMbps;
  final double uploadMbps;

  /// A throughput rate is finite and non-negative; anything else
  /// (counter-reset diff, NaN, infinity) is 0.
  static double sanitizeRateMbps(double value) =>
      value.isFinite && value > 0 ? value : 0;
}

/// Known-benign native `[stage]` lifecycle diagnostics that older
/// builds persisted at warn level. They describe a start that
/// worked (service returned, TUN established, log client up,
/// watchdog saw a running kernel, a localDNS exchange completed),
/// so restoring / ingesting them as warnings left stale 警告
/// entries (and notification noise) for a healthy session.
/// Returns the downgraded level for such a warn line, or null
/// when the line is not one of these. Errors are never
/// downgraded, and any line carrying a failure word stays warn
/// even if it mentions a benign stage.
String? _benignStageDowngrade(String level, String message) {
  if (level != 'warn' || !message.contains('[stage]')) return null;
  final String m = message.toLowerCase();
  if (m.contains('fail') ||
      m.contains('error') ||
      m.contains('timeout') ||
      m.contains('panic') ||
      m.contains('refused')) {
    return null;
  }
  // High-frequency per-query diagnostic: debug, and aggregated
  // into one counted entry by _logKey.
  if (message.contains('localDNS exchange')) return 'debug';
  final bool benign = message.contains('startOrReloadService returned') ||
      message.contains('stable run') ||
      message.contains('openTun establish ok') ||
      message.contains('logClient connected') ||
      message.contains('logClient ready') ||
      (message.contains('watchdog fired') && message.contains('state=running'));
  return benign ? 'info' : null;
}

class EngineLogEntry {
  const EngineLogEntry({
    required this.at,
    required this.level,
    required this.message,
    this.count = 1,
    this.lastAt,
  });

  /// First occurrence.
  final DateTime at;
  final String level;
  final String message;

  /// Aggregated occurrences of the same event (same target +
  /// error); repeats merge into one entry instead of flooding
  /// the log / notification sheet.
  final int count;

  /// Most recent occurrence when [count] > 1.
  final DateTime? lastAt;

  DateTime get latestAt => lastAt ?? at;

  /// Kernel (sing-box core) lines carry a [core] / [core-file]
  /// prefix; everything else was logged by the app engine itself.
  bool get isCore =>
      message.startsWith('[core]') || message.startsWith('[core-file]');

  /// Connection events: per-connection dial / outbound lines from
  /// the kernel, plus engine connect/disconnect state changes.
  /// This is the log-center 连接 category (a cross-cutting filter,
  /// most connection events are also kernel lines).
  bool get isConnectionEvent {
    if (isRoutineConnectionError) return true;
    final String m = message.toLowerCase();
    return m.contains('connection: open connection') ||
        m.contains('dial tcp') ||
        m.contains('dial udp') ||
        m.contains('outbound/') ||
        message.contains('已连接') ||
        message.contains('已断开') ||
        message.contains('连接失败') ||
        message.contains('内核启动') ||
        message.contains('内核停止');
  }

  /// Log-center category label: 连接事件 wins over source so a
  /// refused dial reads as a connection event, not generic core.
  String get categoryLabel =>
      isConnectionEvent ? '连接事件' : (isCore ? '内核' : '引擎');

  /// Routine per-connection failures (the peer refused / was
  /// unreachable / timed out). Apps retry these constantly; they
  /// belong in the log, not in notifications or the badge count.
  bool get isRoutineConnectionError {
    if (level != 'error' && level != 'warn') return false;
    final String m = message.toLowerCase();
    if (!m.contains('connection: open connection to') &&
        !m.contains('dial tcp') &&
        !m.contains('dial udp')) {
      return false;
    }
    return m.contains('connection refused') ||
        m.contains('network is unreachable') ||
        m.contains('no route to host') ||
        m.contains('i/o timeout') ||
        m.contains('connection reset by peer') ||
        m.contains('connection timed out');
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'at': at.toIso8601String(),
        'level': level,
        'message': message,
        if (count > 1) 'count': count,
        if (lastAt != null) 'lastAt': lastAt!.toIso8601String(),
      };

  factory EngineLogEntry.fromJson(Map<String, dynamic> json) {
    final String level = '${json['level'] ?? 'info'}';
    final String message = '${json['message'] ?? ''}';
    return EngineLogEntry(
      at: DateTime.tryParse('${json['at']}') ?? DateTime.now(),
      // Persisted benign [stage] warnings from older builds do
      // not come back as warnings (see _benignStageDowngrade).
      level: _benignStageDowngrade(level, message) ?? level,
      message: message,
      count: (json['count'] as num?)?.toInt() ?? 1,
      lastAt: DateTime.tryParse('${json['lastAt'] ?? ''}'),
    );
  }
}

/// Aggregated numbers for the insights page. Everything derives from
/// real kernel traffic events; with no kernel it is all zeros and
/// [hasData] is false so the UI shows an empty state, not fake rows.
class InsightsSnapshot {
  const InsightsSnapshot({
    required this.hasData,
    required this.sessionUplinkBytes,
    required this.sessionDownlinkBytes,
    required this.totalUplinkBytes,
    required this.totalDownlinkBytes,
    required this.todayUplinkBytes,
    required this.todayDownlinkBytes,
    required this.logCount,
    required this.errorCount,
    required this.connectedSince,
    this.trafficReported = false,
  });

  final bool hasData;

  /// Whether the kernel has reported a traffic/status frame for
  /// the current connect session. False while connected means
  /// the stats subscription has not delivered yet: session bytes
  /// reading 0 then is "unknown", not "no traffic", and the UI
  /// must say so instead of 本次 0 B. A reported true zero keeps
  /// the ordinary zero display.
  final bool trafficReported;
  final int sessionUplinkBytes;
  final int sessionDownlinkBytes;

  /// Lifetime totals persisted across runs.
  final int totalUplinkBytes;
  final int totalDownlinkBytes;

  /// Today's per-day bucket (local calendar day).
  final int todayUplinkBytes;
  final int todayDownlinkBytes;
  final int logCount;
  final int errorCount;
  final DateTime? connectedSince;

  int get connectedSeconds => connectedSince == null
      ? 0
      : DateTime.now().difference(connectedSince!).inSeconds;
}

/// Per-outbound hit aggregate from real connection events
/// (CommandConnections): new-connection count + byte deltas.
///
/// [outbound] is the route head (chain last: pool name /
/// `<policy>出口` / `<policy>二跳` / direct) — the tag the matched
/// rule pointed at. The kernel's own `outbound` field is the final
/// selected node, kept in [finalOutbound]; keying hits by that made
/// every proxied policy look zero-hit because no policy compiles to
/// a node name.
class OutboundHits {
  const OutboundHits({
    required this.outbound,
    required this.outboundType,
    required this.rule,
    required this.connections,
    required this.uplinkBytes,
    required this.downlinkBytes,
    this.finalOutbound = '',
    this.chain = const <String>[],
  });

  /// Route head tag (see class doc).
  final String outbound;

  /// Final selected outbound (node tag / direct), as reported.
  final String finalOutbound;

  /// Full chain final→outward, when reported.
  final List<String> chain;
  final String outboundType;
  final String rule;
  final int connections;
  final int uplinkBytes;
  final int downlinkBytes;

  int get totalBytes => uplinkBytes + downlinkBytes;
}

/// Where a connection came from, classified for 洞察 display and
/// the 按应用 aggregation. 口径：
/// * [app] — a real app identified by the kernel's processInfo
///   (TUN traffic, or another app riding the loopback proxy);
/// * [internal] — SkyLane's own traffic: the reserved internal /
///   probe auth users, or our own package;
/// * [lanDevice] — a LAN device sharing the proxy (LAN inbound or
///   a non-reserved LAN credential / non-loopback source);
/// * [unidentified] — the kernel reported no owner. Kept distinct
///   per entry point (TUN 未识别 vs 本机代理未识别 vs 入口未上报）
///   instead of one anonymous bucket, and never guessed into an
///   app.
enum ConnectionSourceKind { app, internal, lanDevice, unidentified }

/// Source identity of one connection, merged across its events
/// (a later event that finally carries processInfo upgrades an
/// earlier 未识别； a closing event with empty fields never erases
/// what was known).
class ConnectionOrigin {
  const ConnectionOrigin({
    this.sourceAddress = '',
    this.inbound = '',
    this.inboundType = '',
    this.user = '',
    this.packageNames = const <String>[],
    this.appNames = const <String>[],
    this.processId = 0,
    this.processUserId = 0,
    this.processUserName = '',
    this.processPath = '',
  });

  factory ConnectionOrigin.fromEvent(KernelConnectionEvent event) =>
      ConnectionOrigin(
        sourceAddress: event.source,
        inbound: event.inbound,
        inboundType: event.inboundType,
        user: event.user,
        packageNames: event.processInfo.packageNames,
        appNames: event.processInfo.appNames,
        processId: event.processInfo.processId,
        processUserId: event.processInfo.userId,
        processUserName: event.processInfo.userName,
        processPath: event.processInfo.processPath,
      );

  /// SkyLane's own package: its traffic is internal, never an
  /// external "app" row.
  static const String ownPackage = 'com.skylane.app';

  final String sourceAddress;
  final String inbound;
  final String inboundType;

  /// Authenticated inbound user ('' for TUN).
  final String user;
  final List<String> packageNames;

  /// Display labels parallel to [packageNames] ('' = unresolved).
  final List<String> appNames;
  final int processId;
  final int processUserId;
  final String processUserName;
  final String processPath;

  bool get isTun => inboundType == 'tun' || inbound == kTunInTag;
  bool get _isLanInbound => inbound == kLanInTag;
  bool get _isProxyInbound =>
      inbound == kMixedInTag || inbound == 'socks-in' || inbound == 'http-in';
  bool get _isReservedUser =>
      user == kLocalProxyUsername || isProbeUsername(user);

  /// Host part of [sourceAddress] (device IP for LAN clients).
  String get sourceHost {
    final String raw = sourceAddress.trim();
    if (raw.startsWith('[')) {
      final int end = raw.indexOf(']');
      return end > 0 ? raw.substring(1, end) : raw;
    }
    final List<String> parts = raw.split(':');
    if (parts.length == 2 && int.tryParse(parts[1]) != null) {
      return parts[0];
    }
    return raw;
  }

  bool get _sourceIsLoopback {
    final String host = sourceHost.toLowerCase();
    return host == '127.0.0.1' ||
        host == '::1' ||
        host == 'localhost' ||
        host.startsWith('127.');
  }

  ConnectionSourceKind get kind {
    if (_isReservedUser || packageNames.contains(ownPackage)) {
      return ConnectionSourceKind.internal;
    }
    if (_isLanInbound ||
        (_isProxyInbound && user.isNotEmpty) ||
        (_isProxyInbound && sourceHost.isNotEmpty && !_sourceIsLoopback)) {
      return ConnectionSourceKind.lanDevice;
    }
    if (packageNames.isNotEmpty) return ConnectionSourceKind.app;
    return ConnectionSourceKind.unidentified;
  }

  /// First package (the primary app for a shared UID).
  String get packageName => packageNames.isEmpty ? '' : packageNames.first;

  /// Resolved display label of [packageName], '' when unknown.
  String get appName {
    for (int i = 0; i < packageNames.length; i++) {
      if (i < appNames.length && appNames[i].trim().isNotEmpty) {
        return appNames[i].trim();
      }
    }
    return '';
  }

  /// Aggregation identity: one row per app / LAN device, one
  /// internal row, and 未识别 split by entry point so a TUN owner
  /// the kernel missed never merges with an anonymous loopback
  /// proxy client.
  String get key => switch (kind) {
        ConnectionSourceKind.app => 'app:$packageName',
        ConnectionSourceKind.internal => 'internal',
        ConnectionSourceKind.lanDevice =>
          'lan:${sourceHost.isNotEmpty ? sourceHost : user}',
        ConnectionSourceKind.unidentified => isTun
            ? 'unknown:tun'
            : _isProxyInbound
                ? 'unknown:proxy'
                : 'unknown:entry',
      };

  /// Everything search should match for this origin (app label,
  /// packages, device address, user, inbound, process path).
  String get searchText => <String>[
        appName,
        ...packageNames,
        ...appNames,
        sourceAddress,
        sourceHost,
        inbound,
        inboundType,
        user,
        processUserName,
        processPath,
        if (kind == ConnectionSourceKind.internal) 'SkyLane 内部 internal',
        if (kind == ConnectionSourceKind.lanDevice) '局域网 设备 LAN device',
        if (kind == ConnectionSourceKind.unidentified) '未识别 unidentified',
      ].join(' ').toLowerCase();

  /// Merge a newer event's origin over this one: non-empty newer
  /// fields win, empty ones keep what was already known (closing
  /// events may carry no processInfo at all).
  ConnectionOrigin merge(ConnectionOrigin next) => ConnectionOrigin(
        sourceAddress:
            next.sourceAddress.isNotEmpty ? next.sourceAddress : sourceAddress,
        inbound: next.inbound.isNotEmpty ? next.inbound : inbound,
        inboundType:
            next.inboundType.isNotEmpty ? next.inboundType : inboundType,
        user: next.user.isNotEmpty ? next.user : user,
        packageNames:
            next.packageNames.isNotEmpty ? next.packageNames : packageNames,
        appNames: next.appNames.any((String n) => n.trim().isNotEmpty)
            ? next.appNames
            : appNames,
        processId: next.processId != 0 ? next.processId : processId,
        processUserId:
            next.processUserId != 0 ? next.processUserId : processUserId,
        processUserName: next.processUserName.isNotEmpty
            ? next.processUserName
            : processUserName,
        processPath:
            next.processPath.isNotEmpty ? next.processPath : processPath,
      );
}

/// One source app (or internal / LAN-device / 未识别 bucket)
/// accumulated over the whole connection session: traffic,
/// connection count, exits used and policy route heads, so
/// 洞察「按应用」 answers "which app sent how much, via which
/// policy/exit". Session memory only, cleared on kernel stop.
class SessionAppTraffic {
  const SessionAppTraffic({
    required this.origin,
    required this.connections,
    required this.liveConnections,
    required this.uplinkBytes,
    required this.downlinkBytes,
    required this.outbounds,
    required this.routeOutbounds,
    required this.destinations,
    required this.lastActiveAt,
    this.tcpBytes = 0,
    this.udpBytes = 0,
    this.tcpConnections = 0,
    this.udpConnections = 0,
  });

  final ConnectionOrigin origin;
  final int connections;
  final int liveConnections;
  final int uplinkBytes;
  final int downlinkBytes;

  /// Final exits used (node tags / direct), first-seen order.
  final List<String> outbounds;

  /// Route heads used (pool / `<policy>出口` / direct) — the
  /// policy走向 of this app's traffic.
  final List<String> routeOutbounds;

  /// Destination hosts seen (first-seen order, capped).
  final List<String> destinations;
  final DateTime lastActiveAt;

  /// Protocol split of [totalBytes] / [connections] for the
  /// 洞察 protocol filter. Bytes of connections whose network
  /// the kernel never reported count in neither bucket.
  final int tcpBytes;
  final int udpBytes;
  final int tcpConnections;
  final int udpConnections;

  int get totalBytes => uplinkBytes + downlinkBytes;
}

/// One live connection aggregated from CommandConnections events:
/// identity (domain/destination/outbound) plus byte totals summed
/// from per-event deltas. Removed when the kernel reports it
/// closed, so the list is the real active set, not history.
class ActiveConnection {
  const ActiveConnection({
    required this.id,
    required this.domain,
    required this.destination,
    required this.outbound,
    required this.outboundType,
    required this.rule,
    required this.network,
    required this.uplinkBytes,
    required this.downlinkBytes,
    required this.since,
    this.chain = const <String>[],
    this.origin = const ConnectionOrigin(),
  });

  final String id;
  final String domain;
  final String destination;

  /// Source app / internal / LAN device / 未识别 identity.
  final ConnectionOrigin origin;

  /// Final selected outbound (node tag / direct).
  final String outbound;
  final String outboundType;
  final String rule;
  final String network;
  final int uplinkBytes;
  final int downlinkBytes;
  final DateTime since;

  /// Outbound chain final→outward; last is the route head.
  final List<String> chain;

  /// Tag the matched route rule pointed at (pool / policy exit).
  String get routeOutbound => chain.isNotEmpty ? chain.last : outbound;

  int get totalBytes => uplinkBytes + downlinkBytes;

  /// Domain when the kernel sniffed one, else the raw destination.
  String get host => domain.isNotEmpty ? domain : destination;
}

/// One destination accumulated over the whole connection session:
/// byte deltas keep counting after individual connections close,
/// so 热门目的地 is a session ranking, not just the live set.
/// Session memory only — cleared when the kernel stops, never
/// persisted (domains are sensitive; no history is kept).
class SessionDestination {
  const SessionDestination({
    required this.host,
    required this.connections,
    required this.uplinkBytes,
    required this.downlinkBytes,
    required this.outbounds,
    required this.lastActiveAt,
    required this.liveConnections,
    this.sourceApps = const <ConnectionOrigin>[],
    this.routeOutbounds = const <String>[],
    this.tcpBytes = 0,
    this.udpBytes = 0,
    this.tcpConnections = 0,
    this.udpConnections = 0,
  });

  final String host;

  /// Connections seen this session (new events; an update for an
  /// unseen id counts once, e.g. UI attached mid-session).
  final int connections;
  final int uplinkBytes;
  final int downlinkBytes;

  /// Final exits used (node tags / direct), first-seen order.
  /// Route heads live in [routeOutbounds] — mixing both here made
  /// the row read 经 <pool>、<node> and the detail sheet present
  /// the node as a matched policy and the pool as an exit.
  final List<String> outbounds;

  /// Route heads used (pool / `<policy>出口` / direct): the
  /// matched-policy side of this destination's traffic.
  final List<String> routeOutbounds;
  final DateTime lastActiveAt;

  /// Of [connections], how many are still live right now.
  final int liveConnections;

  /// Distinct connection sources that reached this destination
  /// this session (apps, plus internal / LAN / 未识别 buckets).
  final List<ConnectionOrigin> sourceApps;

  /// Protocol split of [totalBytes] / [connections] for the
  /// 洞察 protocol filter (unreported network counts in neither).
  final int tcpBytes;
  final int udpBytes;
  final int tcpConnections;
  final int udpConnections;

  int get totalBytes => uplinkBytes + downlinkBytes;
}

/// Snapshot of a connection at close time (ring buffer of the most
/// recent ones, session only) so 最近连接 can show what just ended.
class ClosedConnection {
  const ClosedConnection({
    required this.id,
    required this.domain,
    required this.destination,
    required this.outbound,
    required this.outboundType,
    required this.rule,
    required this.network,
    required this.uplinkBytes,
    required this.downlinkBytes,
    required this.since,
    required this.closedAt,
    this.chain = const <String>[],
    this.origin = const ConnectionOrigin(),
  });

  final String id;
  final String domain;
  final String destination;
  final String outbound;
  final String outboundType;
  final String rule;
  final String network;
  final int uplinkBytes;
  final int downlinkBytes;
  final DateTime since;
  final DateTime closedAt;

  /// Source identity, retained from before the close (a closing
  /// event with empty processInfo must not erase it).
  final ConnectionOrigin origin;

  /// Outbound chain final→outward; last is the route head.
  final List<String> chain;

  String get routeOutbound => chain.isNotEmpty ? chain.last : outbound;

  int get totalBytes => uplinkBytes + downlinkBytes;
  String get host => domain.isNotEmpty ? domain : destination;
}

class _SessionDestinationAcc {
  _SessionDestinationAcc(this.host, this.lastActiveAt);
  final String host;
  int connections = 0;
  int uplinkBytes = 0;
  int downlinkBytes = 0;
  int tcpBytes = 0;
  int udpBytes = 0;
  int tcpConnections = 0;
  int udpConnections = 0;
  final List<String> outbounds = <String>[];
  final List<String> routeOutbounds = <String>[];
  DateTime lastActiveAt;

  /// Source origins by [ConnectionOrigin.key] with a per-key
  /// connection refcount, so a connection whose owner is only
  /// identified on a later event moves out of the 未识别 bucket
  /// instead of appearing in both.
  final Map<String, ConnectionOrigin> sourceApps = <String, ConnectionOrigin>{};
  final Map<String, int> sourceAppRefs = <String, int>{};
  int get totalBytes => uplinkBytes + downlinkBytes;
}

class _SessionAppAcc {
  _SessionAppAcc(this.origin, this.lastActiveAt);
  ConnectionOrigin origin;
  int connections = 0;
  int uplinkBytes = 0;
  int downlinkBytes = 0;
  int tcpBytes = 0;
  int udpBytes = 0;
  int tcpConnections = 0;
  int udpConnections = 0;
  final List<String> outbounds = <String>[];
  final List<String> routeOutbounds = <String>[];
  final List<String> destinations = <String>[];
  DateTime lastActiveAt;
  int get totalBytes => uplinkBytes + downlinkBytes;
}

/// Per-connection attribution bookkeeping for the 按应用 buckets:
/// which bucket currently owns this connection's count + bytes,
/// so late identification moves both instead of double-counting.
class _AppAttribution {
  _AppAttribution(this.key);
  String key;
  int uplinkBytes = 0;
  int downlinkBytes = 0;
  String network = '';
  int tcpBytes = 0;
  int udpBytes = 0;
}

/// Per-connection destination attribution: which host bucket
/// currently owns this connection's count + bytes, so a domain
/// sniffed after connect moves both instead of leaving the
/// bytes ranked under the raw IP host.
class _DestAttribution {
  _DestAttribution(this.host);
  String host;
  int uplinkBytes = 0;
  int downlinkBytes = 0;
  String network = '';
  int tcpBytes = 0;
  int udpBytes = 0;
}

class _ActiveConnectionAcc {
  _ActiveConnectionAcc(this.since);
  final DateTime since;
  String domain = '';
  String destination = '';
  String outbound = '';
  List<String> chain = const <String>[];
  String outboundType = '';
  String rule = '';
  String network = '';
  ConnectionOrigin origin = const ConnectionOrigin();
  int uplinkBytes = 0;
  int downlinkBytes = 0;
}

class _HitsAccumulator {
  _HitsAccumulator(this.outbound, this.finalOutbound, this.chain,
      this.outboundType, this.rule);

  /// Route head tag.
  final String outbound;

  /// Final selected outbound (node tag).
  final String finalOutbound;
  final List<String> chain;
  final String outboundType;
  final String rule;
  int connections = 0;
  int uplinkBytes = 0;
  int downlinkBytes = 0;
}

// ---------------------------------------------------------------------------
// Reload receipt / self-heal / health shapes
// ---------------------------------------------------------------------------

/// Dart-side view of one hot-reload hand-off. [requested] means a
/// reload pass was scheduled/queued (the UI must never sit in
/// "热重载中" without a receipt behind it); [accepted] only means
/// the platform took the config; [applied] / [rolledBack] arrive
/// via kernel log/state markers from the native side
/// （配置已应用 / 配置已回滚， or the English equivalents). If
/// neither marker lands within the ack timeout the receipt ends
/// [timedOut] instead of silently claiming success.
enum ReloadReceiptState {
  idle,
  requested,
  accepted,
  applied,
  rolledBack,
  rejected,
  preflightFailed,
  timedOut,
}

class ReloadReceipt {
  const ReloadReceipt({
    required this.state,
    required this.generation,
    required this.at,
    this.message,
  });

  final ReloadReceiptState state;

  /// Reload generation this receipt belongs to; markers for an
  /// older generation never resolve a newer receipt.
  final int generation;
  final DateTime at;
  final String? message;

  bool get isPending =>
      state == ReloadReceiptState.requested ||
      state == ReloadReceiptState.accepted;
}

/// Injectable batch TCP probe (tests); defaults to [probeNodes].
typedef NodeBatchProbe = Future<Map<String, ProbeResult>> Function(
    List<ProxyNode> nodes);

/// Injectable per-node through-proxy URL probe (tests): measure
/// [node] against [url] exactly, or return null when the
/// per-node path is unavailable (the scheduler then falls back
/// to a whole-group kernel trigger). The default performs an
/// HTTP GET through the mixed inbound as the node's probe
/// user (see probeUsernameForNode in compiler.dart).
typedef NodeUrlProbe = Future<ProbeResult?> Function(
    ProxyNode node, String url);

/// Outcome of one manual 测速本池 sweep ([EngineController.manualProbePool]):
/// how many members were really measured (ok + failed), how many
/// answered, how many TCP cannot measure (UDP protocols with no
/// urltest coverage), and which path produced the numbers.
typedef PoolProbeSummary = ({
  int total,
  int measured,
  int ok,
  int unsupported,
  int? fastestMs,
  String? fastestNodeId,
  bool viaUrltest,
  bool viaTcp,
});

/// Crash self-heal lifecycle. [exhausted] means the restart budget
/// was spent inside its window: the engine stops retrying and
/// surfaces a notification-grade error until the user reconnects
/// manually (which refills the budget).
enum SelfHealState { idle, scheduled, recovering, exhausted }

/// Optional compiler-side preflight hook: given the compiled
/// config map, return human-readable problems (empty = pass).
/// When the compiler grows its own validator it can be injected
/// here; until then the engine's local structural checks run.
typedef ConfigPreflight = List<String> Function(Map<String, dynamic> config);

/// Injectable data-plane probe (tests); defaults to the SOCKS5
/// greeting probe against the mixed inbound.
typedef DataPlaneProbe = Future<bool> Function(int mixedPort);

/// Injectable directed probe for manual fault switching
/// (tests). [policy] is the rule pinning [node] (null for a pool
/// pin); [candidate] marks a would-be replacement member, which
/// must be probed directly (TCP) — the pool probe user exits via
/// the currently pinned node, never via a candidate. The real
/// implementation probes a pinned node through the mixed inbound
/// as its probe user (pool / policy), falling back to a direct
/// TCP connect probe when no exact through-proxy path exists.
typedef ManualFailoverProbe = Future<ProbeResult> Function(
  ProxyNode node,
  ExitPool pool,
  FlowPolicy? policy, {
  required bool candidate,
});

// ---------------------------------------------------------------------------
// Controller
// ---------------------------------------------------------------------------

/// Outcome of a custom rule-set source library operation. [ok]
/// false means nothing was committed (validation / download
/// failure) and [message] is the plain-Chinese reason to show.
typedef CustomRulesetSourceResult = ({
  bool ok,
  String message,
  CustomRulesetSource? source,
});

/// How [CurrentExit] was determined. Every surface that names a
/// pool's current node (home power subtitle, exit card, proxy
/// 全部 highlight, group highlight, locate-current) reads the one
/// resolver [EngineController.currentExitOf] so they can never
/// disagree about which node is current or why.
enum CurrentExitBasis {
  /// Manual pool pinned to this member.
  manual,

  /// Kernel group report while connected.
  kernel,

  /// Kernel group report from the previous session.
  lastKernel,

  /// No kernel report yet: best measured member, shown as 预计.
  predicted,

  /// DIRECT member / kernel direct selection.
  direct,

  /// REJECT member pinned.
  reject,

  /// Proxy chain: traffic leaves from the last hop (whole chain valid).
  chainLastHop,

  /// No current node (empty pool / nothing measured yet).
  none,
}

/// A pool's current exit as resolved by
/// [EngineController.currentExitOf]: the node (null for
/// direct / reject / none) plus the basis it was picked by.
class CurrentExit {
  const CurrentExit(this.node, this.basis);

  final ProxyNode? node;
  final CurrentExitBasis basis;

  bool get isDirect => basis == CurrentExitBasis.direct;
  bool get isReject => basis == CurrentExitBasis.reject;

  /// Chinese basis label shared by every surface.
  String get basisLabel => switch (basis) {
        CurrentExitBasis.manual => '手动固定',
        CurrentExitBasis.kernel => '内核当前选择',
        CurrentExitBasis.lastKernel => '上次内核选择',
        CurrentExitBasis.predicted => '预计',
        CurrentExitBasis.direct => '直连',
        CurrentExitBasis.reject => '拦截',
        CurrentExitBasis.chainLastHop => '代理链末跳',
        CurrentExitBasis.none => '暂无成员',
      };
}

/// Real-request reachability check for a candidate global probe
/// URL: ok when an HTTP response (2xx/3xx) arrives in time.
/// Injectable for tests; the default performs a real GET.
typedef ProbeUrlTester = Future<({bool ok, String? error})> Function(
    String url);

/// One pending new-pool probe-URL difference: a pool that newly
/// appeared in the profile carrying its own [poolUrl] differing
/// from the global probe URL. Surfaced for the UI to resolve
/// per pool (overwrite with global / keep) — never silently
/// overwritten on import.
typedef PoolProbeUrlDiff = ({
  String poolId,
  String poolName,
  String poolUrl,
  String globalUrl,
});

class EngineController extends ChangeNotifier {
  /// When [app] is provided (the normal wiring), nodes and the active
  /// profile are owned by the data layer ([AppController] /
  /// StoredState) and this controller mirrors them; profile edits
  /// write back through [AppController.setActiveProfile]. The
  /// [store] then only carries engine bookkeeping (traffic totals,
  /// logs). Without [app] everything persists through [store].
  EngineController({
    AppController? app,
    EngineStateStore? store,
    this.startTimeout = const Duration(seconds: 30),
    this.rulesetBudget = const Duration(seconds: 20),
    AssetBytesLoader? bundledAssetLoader,
    DateTime Function()? clock,
    DeviceStateFetcher? deviceStateFetcher,
    this.reloadAckTimeout = const Duration(seconds: 20),
    this.selfHealBackoff = const <Duration>[
      Duration(seconds: 5),
      Duration(seconds: 15),
      Duration(seconds: 30),
      Duration(seconds: 60),
      Duration(seconds: 120),
    ],
    this.selfHealStablePeriod = const Duration(minutes: 5),
    this.healthProbeInterval = const Duration(seconds: 30),
    this.healthFailureThreshold = 3,
    ConfigPreflight? configPreflight,
    DataPlaneProbe? dataPlaneProbe,
    ManualFailoverProbe? manualFailoverProbe,
    this.manualFailoverCooldown = const Duration(minutes: 5),
    this.manualFailoverAttemptDebounce = const Duration(seconds: 60),
    this.exitProbeStreamWaitTimeout = const Duration(seconds: 10),
    this.exitProbeRetryDelays = const <Duration>[
      Duration(milliseconds: 600),
      Duration(milliseconds: 1200),
      Duration(milliseconds: 2400),
    ],
    this.pickerProbeDebounce = const Duration(seconds: 30),
    this.probeSchedulerTick = const Duration(seconds: 45),
    this.probeSchedulerBackoff = const Duration(minutes: 5),
    NodeBatchProbe? nodeBatchProbe,
    ProbeUrlTester? probeUrlTester,
    NodeUrlProbe? nodeUrlProbe,
  })  : _app = app,
        _store = store ?? MemoryEngineStateStore(),
        _clock = clock ?? DateTime.now,
        _deviceStateFetcher = deviceStateFetcher,
        _configPreflight = configPreflight,
        _dataPlaneProbe = dataPlaneProbe,
        _manualFailoverProbe = manualFailoverProbe,
        _nodeBatchProbe = nodeBatchProbe ?? probeNodes,
        _probeUrlTester = probeUrlTester,
        _nodeUrlProbe = nodeUrlProbe,
        _bundledAssetLoader = bundledAssetLoader ?? _rootBundleLoader {
    _profile = _healAppPolicies(migrateProfileSimpleGroups(migrateLegacyProfile(
        _app?.state.activeProfile?.clone() ?? defaultProfile())));
    // Baseline for new-pool probe-URL diff detection: pools in
    // the startup profile are known, never reported as new.
    _knownPoolIds = _profile.pools.map((ExitPool p) => p.id).toSet();
    if (_app != null) {
      _nodes = List<ProxyNode>.of(_app.visibleNodes);
      _nodesFingerprint = _computeNodesFingerprint();
      _seenProfileRevision = _app.profileRevision;
      _app.onLog = _log;
      _app.addListener(_syncFromApp);
    }
    final EngineStateStore storeRef = _store;
    if (storeRef is FileEngineStateStore) storeRef.onError ??= _log;
    _subscribeEvents();
  }

  /// How long an accepted reload may stay unacknowledged before
  /// its receipt is marked timed out.
  final Duration reloadAckTimeout;

  /// Restart delays for crash self-heal; its length is the budget
  /// (attempts per unstable episode). A run that survives
  /// [selfHealStablePeriod] refills the budget.
  final List<Duration> selfHealBackoff;
  final Duration selfHealStablePeriod;

  /// Mixed-port data-plane probe cadence while running, and how
  /// many consecutive failures mark the data plane degraded.
  final Duration healthProbeInterval;
  final int healthFailureThreshold;

  /// 打开时 exit probe: how long to wait for the first status +
  /// groups frames of a connect session before attempting the
  /// RPC anyway (a dead groups stream must not lose the probe
  /// forever), and the backoff between RPC-refusal retries.
  final Duration exitProbeStreamWaitTimeout;
  final List<Duration> exitProbeRetryDelays;

  /// Minimum gap between picker-open补测 sweeps of the same pool.
  final Duration pickerProbeDebounce;

  /// App-side due-probe scheduler cadence while running (see
  /// [_startProbeScheduler]): how often every urltest pool is
  /// due-checked against its effective interval. Not a user
  /// setting — the intervals themselves are the 测速规则.
  final Duration probeSchedulerTick;

  /// After the scheduler dispatches a pool, that pool is not
  /// dispatched again for the shorter of its interval and this
  /// backoff, even if the round's coverage stayed below the
  /// stamp threshold (partial / unmeasured remainder). Without
  /// it a coverage-short pool would re-probe on every tick.
  /// Manual 测速 never consults this.
  final Duration probeSchedulerBackoff;
  final NodeBatchProbe _nodeBatchProbe;
  final ProbeUrlTester? _probeUrlTester;
  final NodeUrlProbe? _nodeUrlProbe;

  final ConfigPreflight? _configPreflight;
  final DataPlaneProbe? _dataPlaneProbe;
  final ManualFailoverProbe? _manualFailoverProbe;

  /// After a confirmed fault switch, the same pin does not
  /// switch again inside this window (the persisted event time
  /// carries the cooldown across restarts).
  final Duration manualFailoverCooldown;

  /// Directed fault probes for the same pin are debounced by
  /// this much, so a burst of failure reports probes once.
  final Duration manualFailoverAttemptDebounce;

  final AppController? _app;

  /// Data-layer controller when wired (strategy layout/scene
  /// fold persistence); null in isolated engine tests.
  AppController? get appController => _app;
  final EngineStateStore _store;

  /// Injectable clock (per-day traffic buckets, automation windows).
  final DateTime Function() _clock;
  final DeviceStateFetcher? _deviceStateFetcher;

  /// Loads bundled rule-set assets; injectable for tests. Builds
  /// without generated assets throw here and degrade to downloads.
  final AssetBytesLoader _bundledAssetLoader;

  static Future<List<int>> _rootBundleLoader(String key) async {
    final data = await rootBundle.load(key);
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }

  /// Max wait for the kernel to report running/error after the
  /// start request was accepted; past this the UI gets an explicit
  /// timeout error instead of spinning in "启动中" forever.
  final Duration startTimeout;

  /// Max time connect() spends pre-downloading rule-sets. Downloads
  /// continue in the background past the budget; uncached sets are
  /// skipped for this run (see [_profileForCompile]).
  final Duration rulesetBudget;
  bool _writingToApp = false;

  int? _settingsFingerprint;

  /// Fingerprint of everything the compiler/platform consume,
  /// derived from the [CompileOptions] actually handed to the
  /// compiler (plus the platform-only boot flag) instead of a
  /// hand-maintained settings list that drifted and duplicated
  /// entries. Every CompileOptions field must appear below; a
  /// guard test parses compiler.dart and fails when a new field
  /// is not fingerprinted here.
  int _computeSettingsFingerprint() {
    final CompileOptions o = compileOptions;
    return Object.hashAll(<Object?>[
      // dnsFallbackFilter auto-resolves by profile id; without
      // the id, an engine-internal scene switch left a stale
      // fingerprint and the next fallback-filter edit compared
      // equal to it, so it never hot-reloaded.
      _profile.id,
      o.tunStack,
      o.tunMtu,
      o.killSwitch,
      o.sniffEnabled,
      o.dnsLeakProtection,
      o.ipv6LeakProtection,
      o.ipv6Mode,
      o.webrtcLeakProtection,
      o.dnsRespectRules,
      o.dnsFallbackFilter,
      o.tlsSkipVerify,
      o.tlsFingerprint,
      o.lanShareEnabled,
      o.lanPort,
      o.lanAuthEnabled,
      o.lanUsername,
      o.lanPassword,
      o.perAppMode,
      Object.hashAll(o.perAppPackages),
      o.verboseCoreLogs,
      o.urltestIntervalMinutes,
      o.urltestToleranceMs,
      o.failoverCheckIntervalSeconds,
      o.smartUrltestIntervalSeconds,
      o.smartUrltestToleranceMs,
      o.loadBalanceCheckIntervalSeconds,
      o.loadBalanceToleranceMs,
      o.probeUrl,
      o.dnsEcsSubnet,
      o.dnsCacheCapacity,
      o.dnsDisableCache,
      o.dnsDisableExpire,
      o.dnsReverseMapping,
      o.dnsOptimisticCache,
      o.dnsQueryTimeoutSeconds,
      o.cacheFileEnabled,
      o.cacheStoreDns,
      o.clashApiEnabled,
      o.clashApiPort,
      o.clashApiSecret,
      o.multiplexEnabled,
      o.multiplexProtocol,
      o.brutalUpMbps,
      o.brutalDownMbps,
      o.tcpFastOpen,
      o.udpFragment,
      o.connectTimeoutSeconds,
      o.networkStrategy,
      o.sniffTimeoutMs,
      o.tlsFragment,
      o.socksInboundPort,
      o.httpInboundPort,
      o.rulesetCacheDirectory,
      o.nodeDomainResolverDirectDoh,
      o.interruptExistConnections,
      // Platform-only (boot receiver), not a CompileOptions field.
      _app?.settings.autoConnectOnBoot,
    ]);
  }

  /// Fingerprint of the node set + chain detours as compiled.
  /// Node edits used to sync silently: a subscription refresh
  /// while connected never reached the running kernel until the
  /// next manual reconnect. Now any compile-relevant node or
  /// detour change hot-reloads (or queues behind a start).
  int? _nodesFingerprint;

  Map<String, String> get _nodeDetours =>
      _app?.state.nodeDetours ?? const <String, String>{};
  Map<String, List<ChainHop>> get _nodeChainHops =>
      _app?.state.nodeChainHops ?? const <String, List<ChainHop>>{};

  int _computeNodesFingerprint() {
    final Map<String, String> detours = _nodeDetours;
    final List<String> detourKeys = detours.keys.toList()..sort();
    final List<String> chainKeys = _nodeChainHops.keys.toList()..sort();
    return Object.hashAll(<Object?>[
      for (final ProxyNode n in _nodes)
        Object.hashAll(<Object?>[
          n.id,
          n.name,
          n.protocol,
          n.server,
          n.port,
          n.password,
          n.uuid,
          n.method,
          n.region,
          Object.hashAll(n.tags),
          n.subscriptionId,
          _stableOptionsHash(n.options),
        ]),
      for (final String k in detourKeys) Object.hash(k, detours[k]),
      for (final String k in chainKeys)
        Object.hash(
            k, _nodeChainHops[k]!.map((ChainHop h) => h.encode).join(',')),
    ]);
  }

  /// Order-insensitive shallow hash of node options (parsers may
  /// rebuild the map in a different insertion order for the same
  /// node; that must not look like a node change).
  static int _stableOptionsHash(Map<String, dynamic> options) {
    final List<String> keys = options.keys.toList()..sort();
    return Object.hashAll(<Object?>[
      for (final String k in keys) Object.hash(k, _stableValueHash(options[k])),
    ]);
  }

  static int _stableValueHash(Object? value) {
    if (value is Map) {
      final List<String> keys = value.keys.map((k) => '$k').toList()..sort();
      return Object.hashAll(<Object?>[
        for (final String k in keys) Object.hash(k, _stableValueHash(value[k])),
      ]);
    }
    if (value is List) {
      return Object.hashAll(value.map(_stableValueHash));
    }
    return value.hashCode;
  }

  /// Global settings as compiler options (defaults when no app).
  CompileOptions get compileOptions {
    final AppSettings? s = _app?.settings;
    if (s == null) {
      return CompileOptions(rulesetCacheDirectory: _store.rulesetDirectory);
    }
    return CompileOptions(
      tunStack: s.tunStack,
      tunMtu: s.tunMtu,
      killSwitch: s.killSwitchEnabled,
      sniffEnabled: s.sniffEnabled,
      dnsLeakProtection: s.dnsLeakProtection,
      ipv6LeakProtection: s.ipv6LeakProtection,
      ipv6Mode: s.ipv6Mode,
      webrtcLeakProtection: s.webrtcLeakProtection,
      dnsRespectRules: s.dnsRespectRules,
      // Tri-state resolved against the active scene: auto is off
      // for privacy, on elsewhere; explicit choice wins. A scene
      // switch reloads via the profile change, so auto follows.
      dnsFallbackFilter: s.resolveDnsFallbackFilter(_profile.id),
      tlsSkipVerify: s.tlsSkipVerify,
      tlsFingerprint: s.tlsFingerprint,
      lanShareEnabled: s.lanShareEnabled,
      lanPort: s.lanPort,
      lanAuthEnabled: s.lanAuthEnabled,
      lanUsername: s.lanUsername,
      lanPassword: s.lanPassword,
      perAppMode: s.perAppMode,
      perAppPackages: List<String>.of(s.perAppPackages),
      verboseCoreLogs: s.verboseCoreLogs,
      urltestIntervalMinutes: s.urltestIntervalMinutes,
      urltestToleranceMs: s.urltestToleranceMs,
      failoverCheckIntervalSeconds: s.failoverCheckIntervalSeconds,
      smartUrltestIntervalSeconds: s.smartUrltestIntervalSeconds,
      smartUrltestToleranceMs: s.smartUrltestToleranceMs,
      loadBalanceCheckIntervalSeconds: s.loadBalanceCheckIntervalSeconds,
      loadBalanceToleranceMs: s.loadBalanceToleranceMs,
      probeUrl: s.probeUrl,
      dnsEcsSubnet: s.dnsEcsSubnet,
      dnsCacheCapacity: s.dnsCacheCapacity,
      dnsDisableCache: s.dnsDisableCache,
      dnsDisableExpire: s.dnsDisableExpire,
      dnsReverseMapping: s.dnsReverseMapping,
      dnsOptimisticCache: s.dnsOptimisticCache,
      dnsQueryTimeoutSeconds: s.dnsQueryTimeoutSeconds,
      cacheFileEnabled: s.cacheFileEnabled,
      cacheStoreDns: s.cacheStoreDns,
      clashApiEnabled: s.clashApiEnabled,
      clashApiPort: s.clashApiPort,
      clashApiSecret: s.clashApiSecret,
      multiplexEnabled: s.multiplexEnabled,
      multiplexProtocol: s.multiplexProtocol,
      brutalUpMbps: s.brutalUpMbps,
      brutalDownMbps: s.brutalDownMbps,
      tcpFastOpen: s.tcpFastOpen,
      udpFragment: s.udpFragment,
      connectTimeoutSeconds: s.connectTimeoutSeconds,
      networkStrategy: s.networkStrategy,
      sniffTimeoutMs: s.sniffTimeoutMs,
      tlsFragment: s.tlsFragment,
      socksInboundPort: s.socksInboundPort,
      httpInboundPort: s.httpInboundPort,
      rulesetCacheDirectory: _store.rulesetDirectory,
      nodeDomainResolverDirectDoh: s.nodeDomainResolverDirectDoh,
      interruptExistConnections: s.interruptExistConnections,
    );
  }

  /// Publish the mixed-inbound auth mode of the config just
  /// handed to the kernel (accepted start / hot reload) to the
  /// unified internal credential resolver (probe_auth.dart):
  /// loopback reserved users, or the LAN credential when LAN
  /// sharing occupies the mixed port. Registered only on
  /// acceptance, so a rejected start/reload keeps resolving
  /// against the config still running.
  void _registerRunningMixedAuth() {
    final CompileOptions o = compileOptions;
    registerMixedAuthFromSettings(
      mixedPort: _profile.mixedPort,
      lanShareEnabled: o.lanShareEnabled,
      lanPort: o.lanPort,
      lanUsername: o.lanUsername,
      lanPassword: o.lanPassword,
    );
  }

  void _syncPlatformSettings() {
    final AppSettings? s = _app?.settings;
    if (s == null) return;
    unawaited(KernelChannel.syncPlatformSettings(
      autoConnectOnBoot: s.autoConnectOnBoot,
      killSwitchEnabled: s.killSwitchEnabled,
    ));
  }

  /// Last [AppController.profileRevision] this engine has seen
  /// (its own writes included); replaces the old double-JSON
  /// encode-and-compare of the whole profile on every notify.
  int _seenProfileRevision = 0;
  int _seenStateRevision = -1;

  /// Hash of the detour map as of the last nodes-fingerprint
  /// computation (detours are part of that fingerprint).
  int? _lastDetoursHash;

  int _detoursHash() {
    final Map<String, String> detours = _nodeDetours;
    final List<String> keys = detours.keys.toList()..sort();
    final List<String> chainKeys = _nodeChainHops.keys.toList()..sort();
    return Object.hashAll(<Object?>[
      for (final String k in keys) Object.hash(k, detours[k]),
      for (final String k in chainKeys)
        Object.hash(
            k, _nodeChainHops[k]!.map((ChainHop h) => h.encode).join(',')),
    ]);
  }

  void _syncFromApp() {
    if (_writingToApp || _app == null) return;
    // Duplicate notifies for one mutation (persist + explicit
    // notify) must not re-run fingerprint/automation sync.
    if (_app.stateRevision == _seenStateRevision) {
      notifyListeners();
      return;
    }
    _seenStateRevision = _app.stateRevision;
    // Latency records and other non-node mutations land here
    // at urltest cadence while connected. When the visible
    // node objects are element-identical and detours are
    // unchanged, the nodes fingerprint cannot have moved:
    // skip replacing the list (keeps the derived-data caches
    // warm) and skip re-hashing every node's options.
    final List<ProxyNode> visible = _app.visibleNodes;
    bool nodesIdentical = visible.length == _nodes.length;
    if (nodesIdentical) {
      for (int i = 0; i < visible.length; i++) {
        if (!identical(visible[i], _nodes[i])) {
          nodesIdentical = false;
          break;
        }
      }
    }
    if (!nodesIdentical) {
      _nodes = List<ProxyNode>.of(visible);
      _nodesGeneration++;
    }
    _syncAutomationRules();
    final int fingerprint = _computeSettingsFingerprint();
    if (fingerprint != _settingsFingerprint) {
      final bool first = _settingsFingerprint == null;
      _settingsFingerprint = fingerprint;
      _syncPlatformSettings();
      if (!first) _reloadIfRunning();
    }
    final int detoursHash = _detoursHash();
    if (!nodesIdentical ||
        detoursHash != _lastDetoursHash ||
        _nodesFingerprint == null) {
      _lastDetoursHash = detoursHash;
      final int nodesFingerprint = _computeNodesFingerprint();
      if (nodesFingerprint != _nodesFingerprint) {
        final bool first = _nodesFingerprint == null;
        _nodesFingerprint = nodesFingerprint;
        if (!first) _reloadIfRunning();
      }
    }
    if (_app.profileRevision != _seenProfileRevision) {
      _seenProfileRevision = _app.profileRevision;
      final RoutingProfile? incoming = _app.state.activeProfile;
      if (incoming != null) {
        _profile = _healAppPolicies(migrateProfileSimpleGroups(
            _mergePresetAdditions(migrateLegacyProfile(incoming.clone()))));
        _detectNewPoolProbeUrlDiffs();
        _reloadIfRunning();
      }
    }
    notifyListeners();
  }

  void _writeProfileToApp() {
    if (_app == null) return;
    _writingToApp = true;
    try {
      _app.setActiveProfile(_profile.clone());
      _seenProfileRevision = _app.profileRevision;
      _seenStateRevision = _app.stateRevision;
    } finally {
      _writingToApp = false;
    }
  }

  // -- profile / nodes -------------------------------------------------------

  late RoutingProfile _profile;
  RoutingProfile get profile => _profile;

  String get activePresetId => _profile.id;

  /// The five built-in templates （极简 / 日常 / 隐私 / 全局代理 /
  /// 全部直连） shown in the 内置模板区.
  List<RoutingProfile> get presets => presetProfiles();

  /// Every selectable preset: the five built-ins plus 全功能模板
  /// from the 规则模板区. Automation target pickers list these.
  List<RoutingProfile> get selectablePresets => selectablePresetProfiles();

  List<ProxyNode> _nodes = <ProxyNode>[];
  List<ProxyNode> get nodes => List<ProxyNode>.unmodifiable(_nodes);

  /// Content fingerprint of [_nodes] + detours, for UI
  /// signatures that must notice node changes without hashing
  /// every node on every engine notification.
  int? get nodesFingerprint => _nodesFingerprint;

  /// Bumped whenever [_nodes] is replaced by different node
  /// objects. Keys the derived-data caches below (by-id map,
  /// pool membership, compiled tags): those lookups run on
  /// every home-card tick and used to rescan all nodes per
  /// call (compileTags + poolCandidates), which is the
  /// connected-state scroll jank with large subscriptions.
  int _nodesGeneration = 0;

  Map<String, ProxyNode>? _nodesByIdCache;
  int _nodesByIdGeneration = -1;

  Map<String, ProxyNode> get _nodesById {
    final Map<String, ProxyNode>? cached = _nodesByIdCache;
    if (cached != null && _nodesByIdGeneration == _nodesGeneration) {
      return cached;
    }
    final Map<String, ProxyNode> byId = <String, ProxyNode>{
      for (final ProxyNode node in _nodes) node.id: node,
    };
    _nodesByIdCache = byId;
    _nodesByIdGeneration = _nodesGeneration;
    return byId;
  }

  /// Pool membership per pool object (Expando: entries die
  /// with draft pool objects from editors), stamped with the
  /// nodes generation they were computed from. Pool objects
  /// are replaced, never mutated, on every profile edit.
  final Expando<(int, List<ProxyNode>)> _poolMembersCache =
      Expando<(int, List<ProxyNode>)>('poolMembers');
  final Expando<(int, List<ProxyNode>)> _poolCandidatesCache =
      Expando<(int, List<ProxyNode>)>('poolCandidates');

  /// Compiled outbound tags for the current profile + nodes +
  /// detours. [compileTags] rescans every pool × node; the
  /// kernel-selection lookups below call it per pool per UI
  /// tick, so the result is cached until an input changes.
  ({
    Map<String, String> poolTags,
    Map<String, String> nodeTags,
    Map<String, String> tagToNodeId,
  })? _compiledTagsCache;
  int? _compiledTagsKey;

  ({
    Map<String, String> poolTags,
    Map<String, String> nodeTags,
    Map<String, String> tagToNodeId,
  }) _compiledTags() {
    final Map<String, String> detours = _nodeDetours;
    final int key = Object.hash(
      identityHashCode(_profile),
      _nodesGeneration,
      _detoursHash(),
    );
    final cached = _compiledTagsCache;
    if (cached != null && _compiledTagsKey == key) return cached;
    final tags = compileTags(_profile, _nodes,
        detourByNodeId: detours, chainHopsByNodeId: _nodeChainHops);
    _compiledTagsCache = tags;
    _compiledTagsKey = key;
    return tags;
  }

  /// Fed by the subscription/data layer whenever nodes change.
  void setNodes(List<ProxyNode> nodes) {
    _nodes = List<ProxyNode>.of(nodes);
    _nodesGeneration++;
    final int fingerprint = _computeNodesFingerprint();
    final bool changed = fingerprint != _nodesFingerprint;
    _nodesFingerprint = fingerprint;
    notifyListeners();
    _persist();
    if (changed) _reloadIfRunning();
  }

  /// Nodes that actually land in [pool] (same membership rules as the
  /// compiler: explicit ids ∪ region filter ∪ includeAll).
  /// Cached per pool object + nodes generation; callers get a
  /// copy so nobody can mutate the cached list.
  List<ProxyNode> poolMembers(ExitPool pool) {
    final (int, List<ProxyNode>)? hit = _poolMembersCache[pool];
    if (hit != null && hit.$1 == _nodesGeneration) {
      return List<ProxyNode>.of(hit.$2);
    }
    final excluded = pool.excludedNodeIds.toSet();
    final List<ProxyNode> members = poolCandidates(pool)
        .where((node) => !excluded.contains(node.id))
        .toList();
    _poolMembersCache[pool] = (_nodesGeneration, members);
    return List<ProxyNode>.of(members);
  }

  /// Members before [ExitPool.excludedNodeIds] is applied; the pool
  /// UI lists these so excluded nodes can be restored.
  List<ProxyNode> poolCandidates(ExitPool pool) {
    final (int, List<ProxyNode>)? hit = _poolCandidatesCache[pool];
    if (hit != null && hit.$1 == _nodesGeneration) {
      return List<ProxyNode>.of(hit.$2);
    }
    bool usable(ProxyNode node) => node.isUsableExit;
    final Map<String, ProxyNode> byId = _nodesById;
    final List<ProxyNode> out = <ProxyNode>[];
    final Set<String> seen = <String>{};
    // Explicit members first, in pool order (Clash group order is
    // meaningful), then dynamic members — same as the compiler.
    for (final String id in pool.nodeIds) {
      final ProxyNode? node = byId[id];
      if (node != null && usable(node) && seen.add(id)) out.add(node);
    }
    if (pool.hasDynamicMembership) {
      for (final ProxyNode node in _nodes) {
        if (!usable(node) || seen.contains(node.id)) continue;
        if (poolDynamicMatches(pool, node)) {
          seen.add(node.id);
          out.add(node);
        }
      }
    }
    _poolCandidatesCache[pool] = (_nodesGeneration, out);
    return List<ProxyNode>.of(out);
  }

  /// Exclude / restore one node in [poolId] without touching the
  /// pool's region or explicit membership definition. A stashed
  /// preset template is edited in the stash (real write, stays
  /// a clone source — it does not resurrect into the live list
  /// and nothing compiled changes, so no reload).
  void setPoolNodeExcluded(String poolId, String nodeId, bool excluded) {
    // Chain hops are explicit: exclusion does not apply to a
    // chain pool (the compiler dials every hop), so this is a
    // no-op there instead of a fake edit. Edit the chain itself.
    if (_profile.poolOrPreservedById(poolId)?.isChain ?? false) return;
    ExitPool edit(ExitPool pool) {
      final ids = List<String>.of(pool.excludedNodeIds);
      if (excluded) {
        if (!ids.contains(nodeId)) ids.add(nodeId);
      } else {
        ids.remove(nodeId);
      }
      return pool.copyWith(
        excludedNodeIds: ids,
        clearSelectedNodeId: excluded && pool.selectedNodeId == nodeId,
      );
    }

    final RoutingProfile beforeEdit = _profile;
    if (_profile.isPreservedTemplatePool(poolId)) {
      _profile = _profile.copyWith(
        preservedBuiltinPools: <String, ExitPool>{
          ..._profile.preservedBuiltinPools,
          poolId: edit(_profile.preservedBuiltinPools[poolId]!),
        },
      );
      _profile = _markUserEdit(beforeEdit, _profile);
      notifyListeners();
      _persist();
      return;
    }
    if (_profile.isPreservedScenePool(poolId)) {
      _profile = _profile.copyWith(
        preservedScenePools: <String, ExitPool>{
          ..._profile.preservedScenePools,
          poolId: edit(_profile.preservedScenePools[poolId]!),
        },
      );
      _profile = _markUserEdit(beforeEdit, _profile);
      notifyListeners();
      _persist();
      return;
    }
    if (_profile.poolById(poolId) == null) return;
    _profile = _markUserEdit(
      beforeEdit,
      _profile.copyWith(
        pools: _profile.pools
            .map((pool) => pool.id == poolId ? edit(pool) : pool)
            .toList(),
      ),
    );
    notifyListeners();
    _persist();
    _reloadIfRunning();
  }

  /// First policy bound to [poolId] (for a dedicated pool, its
  /// owning rule). Mode/pin live on the pool itself.
  FlowPolicy? policyForPool(String poolId) {
    for (final policy in _profile.policies) {
      if (policy.poolId == poolId) return policy;
    }
    return null;
  }

  // -- profile editing ---------------------------------------------------------

  /// Switch the whole four-layer wiring to a preset. User assets
  /// that are not part of the scene template — self-made / region /
  /// imported pools, user-created policies and their pool
  /// bindings — merge into the target built-in scene instead of
  /// being dropped, while built-in purpose pools the target scene
  /// does not preset are removed (customized definitions stashed
  /// for their return); see [_applySceneProfile].
  RoutingProfile? _snapshot;
  DateTime? _snapshotAt;
  bool get hasSnapshot => _snapshot != null;
  String? get snapshotName => _snapshot?.name;
  DateTime? get snapshotAt => _snapshotAt;

  /// Token of the most recent template switch/apply, for
  /// its 6-second undo bar: only that switch can be undone
  /// through [undoLastTemplateSwitch], and only once.
  int _switchUndoToken = 0;
  int get switchUndoToken => _switchUndoToken;

  void _takeSwitchSnapshot() {
    _snapshot = _profile.clone();
    _snapshotAt = DateTime.now();
    _switchUndoToken++;
  }

  /// One-shot undo of the most recent template switch/apply
  /// (the undo bar): restores the complete pre-switch
  /// profile — rules, pools, scene name and subscription
  /// stash/retain/clear state — and consumes the snapshot,
  /// so a stale bar can never restore over a later switch.
  bool undoLastTemplateSwitch(int token) {
    final RoutingProfile? snap = _snapshot;
    if (snap == null || token != _switchUndoToken) return false;
    _snapshot = null;
    _snapshotAt = null;
    _profile = snap.clone();
    _log('info', '已撤销模板切换，恢复方案：${_profile.name}');
    notifyListeners();
    _persist();
    _reloadIfRunning();
    _backfillRuleSetCache();
    return true;
  }

  /// Remembered subscription-asset pick for template
  /// switches (retain by default, no settings entry).
  SubscriptionAssetChoice _subscriptionAssetChoiceLocal =
      SubscriptionAssetChoice.retain;
  SubscriptionAssetChoice get subscriptionAssetChoice =>
      _app?.subscriptionAssetChoice ?? _subscriptionAssetChoiceLocal;

  void _rememberSubscriptionAssetChoice(SubscriptionAssetChoice? choice) {
    if (choice == null || choice == SubscriptionAssetChoice.clear) {
      return;
    }
    _subscriptionAssetChoiceLocal = choice;
    _app?.setSubscriptionAssetChoice(choice);
  }

  SubscriptionAssetChoice _resolveSubscriptionChoice(
    SubscriptionAssetChoice? choice,
  ) =>
      choice ?? subscriptionAssetChoice;

  static String? _targetSubscriptionIdOf(String profileId) =>
      profileId.startsWith('sub-template-')
          ? profileId.substring('sub-template-'.length)
          : null;

  /// Restores the profile kept before the last preset switch
  /// (the current one becomes the new snapshot, so it toggles).
  void rollbackSnapshot() {
    final RoutingProfile? snap = _snapshot;
    if (snap == null) return;
    _snapshot = _profile;
    _snapshotAt = DateTime.now();
    _profile = snap;
    _log('info', '已回滚到快照方案：${_profile.name}');
    notifyListeners();
    _persist();
    _reloadIfRunning();
  }

  /// Applies the scene/preset [presetId] immediately. Searches
  /// selectable presets (the five built-ins plus 全功能模板）
  /// AND user rule templates （规则模板） — the dashboard scene
  /// chips pass both kinds through here, and a user-template id
  /// previously matched nothing, so the tap silently did nothing
  /// while the UI toasted success. A removed template id
  /// （流媒体 / 工作 / 游戏 / 推荐方案） matches nothing: returns
  /// false and leaves the current profile untouched. Returns
  /// whether the profile actually changed, so callers never
  /// claim a switch that did not happen. Re-selecting the
  /// current scene re-applies it (resetting in-place edits)
  /// instead of being swallowed.
  bool selectPreset(
    String presetId, {
    ModifiedRulesChoice modifiedRules = ModifiedRulesChoice.keepAsUser,
    SubscriptionAssetChoice? subscriptionAssets,
  }) {
    RoutingProfile? next = selectablePresetById(presetId);
    final bool isBuiltin = next != null;
    if (next == null) {
      for (final scene in userScenarios) {
        if (scene.id == presetId) next = scene.clone();
      }
    }
    if (next == null) {
      _log('warn', '场景切换失败：未找到场景 $presetId');
      return false;
    }
    if (presetId == _profile.id &&
        jsonEncode(next.toJson()) == jsonEncode(_profile.toJson())) {
      return false;
    }
    // Built-in scenes are templates: user assets merge in and
    // unmodified template rules the target does not contain
    // are cancelled (dedicated pools stashed). A user scene is
    // a saved snapshot; modified template rules still merge
    // in under the default keepAsUser choice.
    _rememberSubscriptionAssetChoice(subscriptionAssets);
    _applySceneProfile(
      next,
      mergeUserAssets: isBuiltin,
      modifiedRules: modifiedRules,
      subscriptionAssets: _resolveSubscriptionChoice(subscriptionAssets),
      targetSubscriptionId: _targetSubscriptionIdOf(presetId),
    );
    return _profile.id == presetId;
  }

  /// Drops binding references to pools that no longer exist.
  PolicyPoolBinding _sanitizeBinding(
    PolicyPoolBinding binding,
    Set<String> poolIds,
  ) =>
      PolicyPoolBinding(
        poolId: poolIds.contains(binding.poolId) ? binding.poolId : null,
        selectedNodeId: binding.selectedNodeId,
        // Pool hops pointing at deleted pools drop out of the
        // chain; node/none/inherit hops are not pool references
        // and survive sanitising untouched.
        chainHops: <ChainHop>[
          for (final ChainHop hop in binding.chainHops)
            if (hop.mode != ChainFrontMode.pool || poolIds.contains(hop.poolId))
              hop,
        ],
        fallbackPoolId: poolIds.contains(binding.fallbackPoolId)
            ? binding.fallbackPoolId
            : null,
        fallbackDirect: binding.fallbackDirect,
      );

  /// Computes the profile a scene/preset switch would land,
  /// without applying it — the template preview diffs against
  /// this, so what it promises is what applying does (user
  /// assets merged, DNS kept, stashes applied). Cached rule-set
  /// copies survive either way (same
  /// tag + URL, so identical bytes), as does the rule-set source
  /// library — a user setting, not scene wiring.
  ///
  /// With [mergeUserAssets] (built-in scene templates), assets the
  /// template does not own merge into the target instead of being
  /// dropped, and built-in purpose pools follow the scene:
  ///  - every non-built-in pool (self-made / region / chain /
  ///    subscription-imported) stays in the live pool list;
  ///  - a built-in purpose pool the target scene does not preset
  ///    （极简's AI池， 隐私's 游戏池） leaves the live
  ///    list — pristine ones drop and recreate fresh later,
  ///    customized ones move to
  ///    [RoutingProfile.preservedBuiltinPools] and are restored
  ///    when a scene that presets them returns, so passing
  ///    through 极简 neither accumulates unbound urltest groups
  ///    nor loses the user's pool edits. The one exception is a
  ///    pool live wiring still references (an enabled preserved
  ///    custom policy, or an enabled target policy's chain /
  ///    fallback): removing it would break that policy, so it
  ///    stays until the reference goes away;
  ///  - a built-in pool resolves in this order: the same-id pool
  ///    already live keeps the user's full definition (membership,
  ///    exclusions, selector, pick); a stashed definition is
  ///    restored; a true legacy single-pool wiring — a preset
  ///    policy that should bind this pool still bound to
  ///    `pool-proxy`, see [legacyInheritedPurposePoolIds] — splits
  ///    the shared pool's membership into it; anything else is a
  ///    new pool and takes the template default (include-all,
  ///    auto-selected). In particular 极简 / 全局代理 / 全部直连
  ///    have no purpose policies, so their catch-all's mode and
  ///    pin never spread into a multi-pool scene's purpose pools,
  ///    and already-customized pools are never silently reset;
  ///  - a scene policy the user had bound to their own pool (or
  ///    given a chain / fallback pool) keeps that binding, a
  ///    user-pool (or built-in purpose-pool) final exit stays
  ///    final in scenes that can use it and is stashed in scenes
  ///    that cannot, and user-created policies (`pol-*`, incl.
  ///    custom rule-set policies) carry over with their bindings
  ///    and rule-sets, ahead of the scene categories.
  ///
  /// Without it (user scenes), the saved snapshot applies
  /// exactly as saved — pools (selector and pick included),
  /// policies, DNS and the stashed bindings — so
  /// edits made after saving never leak back in. Only the
  /// rule-set cache / source-library survival above applies.
  RoutingProfile _sceneProfileResult(
    RoutingProfile next, {
    bool mergeUserAssets = false,
    ModifiedRulesChoice modifiedRules = ModifiedRulesChoice.keepAsUser,
    SubscriptionAssetChoice? subscriptionAssets,
    String? targetSubscriptionId,
    bool resolveSubscriptionAssets = true,
  }) {
    final RoutingProfile old = _profile;
    final bool keepModified = modifiedRules == ModifiedRulesChoice.keepAsUser;
    // Applying a built-in template stamps its rules and pools;
    // user snapshots / imports keep the marking they carry.
    if (mergeUserAssets) next = stampBuiltinTemplate(next);
    final Map<String, FlowPolicy> oldPoliciesByIdEarly = <String, FlowPolicy>{
      for (final FlowPolicy policy in old.policies) policy.id: policy,
    };
    bool isModified(FlowPolicy policy) => isModifiedTemplateRule(policy, old);
    // Modified template rules kept as user rules: they override
    // a same-id target rule and survive absence from the target.
    final Map<String, FlowPolicy> retainedModifiedById = <String, FlowPolicy>{
      if (keepModified)
        for (final FlowPolicy policy in old.policies)
          if (isModified(policy))
            policy.id: policy.copyWith(sourceModified: true),
    };

    final Map<String, ExitPool> oldPoolsById = <String, ExitPool>{
      for (final ExitPool pool in old.pools) pool.id: pool,
    };
    final Set<String> nextPoolIds =
        next.pools.map((ExitPool pool) => pool.id).toSet();
    final Set<String> nextPolicyIds =
        next.policies.map((FlowPolicy policy) => policy.id).toSet();
    // Rules absent from the target that survive the switch:
    // user rules (unmarked, incl. stock data and `pol-*`) and,
    // under keepAsUser, modified template rules. Unmodified
    // template rules absent from a built-in target are
    // cancelled; their dedicated pools stash below. A user
    // snapshot keeps only the modified-rule merge — everything
    // else applies exactly as saved.
    final List<FlowPolicy> preservedPolicies = old.policies
        .where((FlowPolicy policy) =>
            !nextPolicyIds.contains(policy.id) &&
            (mergeUserAssets
                ? (!policy.isTemplateSourced ||
                    (keepModified && isModified(policy)))
                : (keepModified && isModified(policy))))
        .map((FlowPolicy policy) => retainedModifiedById[policy.id] ?? policy)
        .toList();
    final Set<String> cancelledPolicyIds = <String>{
      if (mergeUserAssets)
        for (final FlowPolicy policy in old.policies)
          if (policy.isTemplateSourced &&
              !isModified(policy) &&
              !nextPolicyIds.contains(policy.id))
            policy.id,
    };
    final Set<String> discardedPolicyIds = <String>{
      if (!keepModified)
        for (final FlowPolicy policy in old.policies)
          if (isModified(policy)) policy.id,
    };
    // Pool ids live wiring that survives the switch references
    // (retained rules' binding / fallback / hops, retained
    // modified rules, and the chain/fallback carried onto
    // target rules): a dedicated pool named here stays live
    // even when its own rule is cancelled, or the surviving
    // wiring would dangle. The final exit is excluded on
    // purpose: it stashes like a built-in final exit.
    // Expanded through referenced pools' front chains: a
    // surviving pool's front pool stays live with it.
    final Set<String> retainedReferencedPoolIds = expandFrontPoolReferences(
      <String>{
        for (final FlowPolicy policy in <FlowPolicy>[
          ...preservedPolicies,
          ...retainedModifiedById.values,
        ])
          ...<String?>[
            policy.poolId,
            policy.fallbackPoolId,
            ...policy.hopPoolIds,
          ].whereType<String>(),
        if (mergeUserAssets)
          for (final FlowPolicy policy in old.policies)
            if (nextPolicyIds.contains(policy.id) &&
                !discardedPolicyIds.contains(policy.id))
              ...<String?>[
                policy.fallbackPoolId,
                ...policy.hopPoolIds,
              ].whereType<String>(),
      },
      <ExitPool>[
        ...old.pools,
        ...next.pools,
        ...old.preservedBuiltinPools.values,
        ...old.preservedScenePools.values,
      ],
    );
    // Built-in pools live wiring in the target scene still
    // references must stay even when the scene does not preset
    // them: an enabled preserved custom policy's pool / chain /
    // fallback, and the chain / fallback the user attached to a
    // scene policy the target keeps enabled (the template itself
    // never sets those, and a missing chain pool rejects the
    // policy's traffic). References from disabled or absent
    // policies do not keep a pool alive: the binding is stashed
    // (or stays on the disabled policy) and the pool definition
    // is stashed with it, both restored when they are live again.
    final Set<String> nextEnabledPolicyIds = <String>{
      for (final FlowPolicy policy in next.policies)
        if (policy.enabled) policy.id,
    };
    final Set<String> liveReferencedPoolIds = expandFrontPoolReferences(
      <String>{
        if (mergeUserAssets)
          for (final FlowPolicy policy in preservedPolicies)
            if (policy.enabled)
              ...<String?>[
                policy.poolId,
                policy.fallbackPoolId,
                ...policy.hopPoolIds,
              ].whereType<String>(),
        if (mergeUserAssets)
          for (final FlowPolicy policy in old.policies)
            if (nextEnabledPolicyIds.contains(policy.id)) ...<String>{
              ...policy.hopPoolIds,
              if (policy.fallbackPoolId != null) policy.fallbackPoolId!,
            },
      },
      <ExitPool>[
        ...old.pools,
        ...next.pools,
        ...old.preservedBuiltinPools.values,
        ...old.preservedScenePools.values,
      ],
    );
    final bool oldHasPurposePool = old.pools.any((ExitPool pool) =>
        isBuiltinPoolId(pool.id) && pool.id != kFallbackPoolId);
    final ExitPool? oldFallback = old.poolById(kFallbackPoolId);
    // True legacy evidence, per pool: a preset policy that
    // should bind the pool still rides the catch-all. A
    // single-pool scene （极简 / 全局 / 直连） has no such policy,
    // so its catch-all never splits into new purpose pools.
    final Set<String> legacyInheritPoolIds =
        mergeUserAssets ? legacyInheritedPurposePoolIds(old) : const <String>{};

    // Pools actually split from the catch-all above, so the
    // policy that proved the legacy wiring keeps its manual
    // pick on its new pool (as migrateLegacyProfile does).
    final Set<String> inheritedPoolIds = <String>{};
    final List<ExitPool> pools = <ExitPool>[];
    // Dedicated pools stashed with cancelled template rules.
    // Carried across every switch (built-in, user snapshot,
    // import) until their rule returns and restores them, so
    // passing through another scene never loses the pool.
    final Map<String, ExitPool> sceneStashPools = <String, ExitPool>{
      ...old.preservedScenePools,
      ...next.preservedScenePools,
    };
    if (!keepModified) {
      // Discarding modified rules also discards their stashed
      // modified pools; unmodified stashes stay for the return.
      sceneStashPools
          .removeWhere((String id, ExitPool pool) => pool.sourceModified);
    }
    ExitPool restampTemplatePool(ExitPool pool) => mergeUserAssets
        ? pool.copyWith(sourceTemplateId: next.id, sourceModified: false)
        : pool;
    for (final ExitPool pool in next.pools) {
      final ExitPool? oldPool = oldPoolsById[pool.id];
      if (oldPool != null && mergeUserAssets) {
        // Same id already live: the user's edited definition
        // (its own mode and pick) wins over the template's.
        // Template-pool edits never mark anything, so the
        // pool simply re-stamps to the new template.
        pools.add(restampTemplatePool(oldPool));
      } else if (mergeUserAssets &&
          old.preservedBuiltinPools[pool.id] != null) {
        // The scene presets this pool again: restore the user's
        // stashed definition instead of the fresh template one.
        pools.add(restampTemplatePool(old.preservedBuiltinPools[pool.id]!));
      } else if (mergeUserAssets &&
          isBuiltinPoolId(pool.id) &&
          pool.id != kFallbackPoolId &&
          !oldHasPurposePool &&
          oldFallback != null &&
          legacyInheritPoolIds.contains(pool.id)) {
        // True legacy single-pool wiring: this pool inherits
        // the shared pool's membership and pick, so the split
        // does not silently widen a narrowed exit to every node.
        inheritedPoolIds.add(pool.id);
        pools.add(restampTemplatePool(
            inheritPoolMembership(oldFallback, id: pool.id, name: pool.name)));
      } else {
        // New pool (or a user-scene snapshot pool, exactly as
        // saved): template / saved definition, untouched.
        pools.add(pool);
      }
    }
    if (!mergeUserAssets && preservedPolicies.isNotEmpty ||
        !mergeUserAssets && retainedModifiedById.isNotEmpty) {
      // Snapshot / import landing with modified rules kept as
      // user rules: their referenced pools merge in live.
      final Set<String> liveIds = pools.map((ExitPool pool) => pool.id).toSet();
      for (final String id in retainedReferencedPoolIds) {
        final ExitPool? pool = old.poolOrPreservedById(id);
        if (pool != null && liveIds.add(id)) pools.add(pool);
      }
    }
    // Customized purpose pools the target scene does not preset
    // move here instead of staying in the live list.
    final Map<String, ExitPool> stashPools = <String, ExitPool>{};
    if (mergeUserAssets) {
      for (final ExitPool oldPool in old.pools) {
        if (nextPoolIds.contains(oldPool.id)) continue;
        final String? ownerRuleId = oldPool.originRuleId;
        final bool ownerCancelled =
            ownerRuleId != null && cancelledPolicyIds.contains(ownerRuleId);
        final bool ownerDiscarded =
            ownerRuleId != null && discardedPolicyIds.contains(ownerRuleId);
        // A stamped unmodified dedicated pool whose rule is
        // already absent (cancelled by an earlier switch that
        // left it live, e.g. stock residue) stashes now too.
        final bool ownerAbsentUnmodified = ownerRuleId != null &&
            !oldPoliciesByIdEarly.containsKey(ownerRuleId) &&
            !nextPolicyIds.contains(ownerRuleId) &&
            oldPool.isUnmodifiedTemplatePool;
        if ((ownerCancelled || ownerAbsentUnmodified) &&
            !retainedReferencedPoolIds.contains(oldPool.id)) {
          // Cancelled rule's dedicated pool: stash, not live —
          // not shown, not probed, restored as the same pool
          // when its template returns.
          sceneStashPools[oldPool.id] = oldPool;
        } else if (ownerDiscarded &&
            !retainedReferencedPoolIds.contains(oldPool.id)) {
          // Discarded modified rule: its dedicated pool goes
          // with it (a returning template clones fresh), and
          // any stashed copy is dropped too.
          sceneStashPools.remove(oldPool.id);
        } else if (!isBuiltinPoolId(oldPool.id) ||
            liveReferencedPoolIds.contains(oldPool.id)) {
          pools.add(oldPool);
        } else if (isCustomizedBuiltinPool(oldPool)) {
          stashPools[oldPool.id] = oldPool;
        }
        // Pristine purpose pools drop; the next scene that
        // presets them recreates them fresh.
      }
      // A live-referenced built-in pool that was stashed (or
      // dropped pristine) by an intermediate scene heals back:
      // the enabled policy that references it needs it live.
      final Set<String> liveIds = pools.map((ExitPool pool) => pool.id).toSet();
      for (final String id in liveReferencedPoolIds) {
        if (liveIds.contains(id) || !isBuiltinPoolId(id)) continue;
        final ExitPool? healed =
            old.preservedBuiltinPools[id] ?? builtinPoolById(id);
        if (healed != null) pools.add(healed);
      }
    }
    final Set<String> poolIds = pools.map((ExitPool pool) => pool.id).toSet();
    if (mergeUserAssets) {
      // Carry earlier stash entries forward while their pool is
      // still not live in this scene.
      for (final MapEntry<String, ExitPool> entry
          in old.preservedBuiltinPools.entries) {
        if (!poolIds.contains(entry.key)) {
          stashPools.putIfAbsent(entry.key, () => entry.value);
        }
      }
    }

    final Map<String, FlowPolicy> carry = <String, FlowPolicy>{};
    final Map<String, FlowPolicy> oldPoliciesById = <String, FlowPolicy>{};
    for (final FlowPolicy policy in old.policies) {
      oldPoliciesById[policy.id] = policy;
      if (policy.poolId != null) {
        carry.putIfAbsent(policy.poolId!, () => policy);
      }
    }
    // The user wiring of one policy: a binding to a user pool,
    // plus any chain / fallback exit (templates set neither).
    // A dedicated pool id is non-built-in, so it stashes as
    // poolId — retained whole even while the rule is a direct
    // pin, exactly as on the rule itself. A plain built-in
    // template binding stashes no pool; a direct pin over one
    // stashes only the pin and rebinds the scene's template.
    PolicyPoolBinding bindingOf(FlowPolicy policy) => PolicyPoolBinding(
          poolId: policy.poolId != null && !isBuiltinPoolId(policy.poolId!)
              ? policy.poolId
              : null,
          selectedNodeId: policy.directNodeId,
          chainHops: policy.chainHops,
          fallbackPoolId: policy.fallbackDirect ? null : policy.fallbackPoolId,
          fallbackDirect: policy.fallbackDirect,
        );
    final List<FlowPolicy> policies = <FlowPolicy>[];
    for (final FlowPolicy policy in next.policies) {
      // A modified template rule kept as a user rule overrides
      // the target template's version whole (conditions,
      // enabled, exit, pin, chain, fallback).
      final FlowPolicy? retained = retainedModifiedById[policy.id];
      if (retained != null) {
        policies.add(retained);
        continue;
      }
      FlowPolicy out = policy;
      final FlowPolicy? oldPolicy = oldPoliciesById[policy.id];
      if (mergeUserAssets && !discardedPolicyIds.contains(policy.id)) {
        // Bindings to user pools are user wiring, not scene
        // wiring: they survive the template swap, including via
        // the stash when an intermediate scene had no such
        // policy. A live policy with no user binding wins over a
        // stale stash entry (the user rebound it on purpose).
        final PolicyPoolBinding? binding = oldPolicy != null
            ? bindingOf(oldPolicy)
            : old.preservedPolicyBindings[policy.id];
        if (binding != null) {
          if (binding.poolId != null && poolIds.contains(binding.poolId)) {
            out = out.copyWith(poolId: binding.poolId);
            if (binding.selectedNodeId == null) {
              // User pool wiring restored: mode/pin are the
              // pool's, so the preset's legacy selector must
              // not fold over it in migration.
              out = out.copyWith(
                selectorType: SelectorType.auto,
                clearSelectedNodeId: true,
              );
            }
          }
          if (binding.selectedNodeId != null) {
            // Direct single-node pin rides the stash whole;
            // poolId already points at the retained dedicated
            // pool (or the scene template when none was stashed).
            out = out.copyWith(
              selectorType: SelectorType.manual,
              selectedNodeId: binding.selectedNodeId,
            );
          }
          // A chain / fallback pointing at a built-in purpose
          // pool this scene does not preset stays on the policy:
          // the pool is stashed (or recreates fresh) and heals
          // back when live wiring needs it, while dropping the
          // reference here would forget the user's wiring. (An
          // enabled policy's chain / fallback pool is kept live
          // above, so a dangling reference only rides on a
          // disabled policy, which does not compile.)
          bool refSurvives(String? poolId) =>
              poolId != null &&
              (poolIds.contains(poolId) || isBuiltinPoolId(poolId));
          if (binding.chainHops.isNotEmpty) {
            // Whole chain restores; a hop pool this scene does
            // not preset stays referenced (stashed/heals back,
            // like the old single chain pool).
            out = out.copyWith(chainHops: binding.chainHops);
          }
          if (binding.fallbackDirect) {
            out = out
                .copyWith(clearFallback: true)
                .copyWith(fallbackDirect: true);
          } else if (refSurvives(binding.fallbackPoolId)) {
            out = out.copyWith(
              fallbackPoolId: binding.fallbackPoolId,
              fallbackDirect: false,
            );
          }
        }
      }
      // Only a direct single-node pin carries over, and only
      // within the same pool: a pin made while the policy rode
      // another pool must not follow it onto a different pool.
      // Pool mode/pin themselves live on the pool (kept above),
      // never copied onto the rule. The one lineage exception
      // is the true legacy split: the evidence policy's direct
      // pin follows it from the catch-all onto the pool just
      // split from that catch-all, matching migrateLegacyProfile.
      // The same policy's own pin wins over another policy that
      // happened to share its pool. User scenes are snapshots:
      // their policies apply as saved.
      if (mergeUserAssets &&
          !discardedPolicyIds.contains(policy.id) &&
          !out.hasDirectPin) {
        for (final FlowPolicy? candidate in <FlowPolicy?>[
          oldPolicy,
          out.poolId == null ? null : carry[out.poolId],
        ]) {
          if (candidate != null &&
              candidate.directNodeId != null &&
              candidate.poolId != null &&
              (candidate.poolId == out.poolId ||
                  (identical(candidate, oldPolicy) &&
                      candidate.poolId == kFallbackPoolId &&
                      presetPolicyPoolIds[candidate.id] == out.poolId &&
                      inheritedPoolIds.contains(out.poolId)))) {
            out = out.copyWith(
              selectorType: SelectorType.manual,
              selectedNodeId: candidate.directNodeId,
            );
            break;
          }
        }
      }
      policies.add(out);
    }

    // Restore stashed dedicated pools: a returning rule (or a
    // retained rule) whose dedicated pool sits in the scene
    // stash rebinds that same pool — never a fresh clone —
    // and any stashed pool surviving wiring references returns
    // live. A live dedicated pool for the rule binds the same
    // way, so migration never overwrites its definition with
    // a template clone.
    ExitPool? dedicatedPoolFor(String policyId) {
      for (final ExitPool pool in pools) {
        if (isDedicatedPoolForRule(pool, policyId)) return pool;
      }
      return null;
    }

    List<FlowPolicy> rebindRestored(List<FlowPolicy> input) =>
        input.map((FlowPolicy policy) {
          if (policy.action.type != FlowActionType.route) return policy;
          // Already bound to a live non-template pool (its
          // dedicated pool or a user pool it chose): keep it.
          if (policy.poolId != null &&
              poolIds.contains(policy.poolId) &&
              !isBuiltinPoolId(policy.poolId!)) {
            return policy;
          }
          final ExitPool? live = dedicatedPoolFor(policy.id);
          if (live != null) {
            return policy.poolId == live.id
                ? policy
                : policy.copyWith(poolId: live.id);
          }
          for (final ExitPool stashed in sceneStashPools.values) {
            if (stashed.originRuleId != policy.id) continue;
            pools.add(stashed);
            poolIds.add(stashed.id);
            sceneStashPools.remove(stashed.id);
            return policy.copyWith(poolId: stashed.id);
          }
          return policy;
        }).toList();
    final List<FlowPolicy> landedPolicies = rebindRestored(policies);
    final List<FlowPolicy> landedPreserved = rebindRestored(preservedPolicies);
    // Any remaining stashed pool surviving wiring references
    // (fallback / chain hop of a retained or target rule)
    // returns live instead of dangling into the stash.
    final Set<String> landedReferenced = expandFrontPoolReferences(
      <String>{
        for (final FlowPolicy policy in <FlowPolicy>[
          ...landedPolicies,
          ...landedPreserved,
        ])
          ...<String?>[
            policy.poolId,
            policy.fallbackPoolId,
            ...policy.hopPoolIds,
          ].whereType<String>(),
      },
      <ExitPool>[...pools, ...sceneStashPools.values],
    );
    for (final String id in sceneStashPools.keys.toList()) {
      if (landedReferenced.contains(id) && poolIds.add(id)) {
        pools.add(sceneStashPools.remove(id)!);
      }
    }
    // A live definition supersedes any stash copy of it.
    sceneStashPools
        .removeWhere((String id, ExitPool pool) => poolIds.contains(id));

    // Legacy binding stash: carry earlier entries forward while
    // their policy is still absent. No new entries are created
    // — a cancelled unmodified template rule's record is its
    // stashed dedicated pool, and retained rules stay live
    // whole. Entries pointing at pools that did not survive
    // (deleted) are dropped field by field; built-in and
    // scene-stashed pool references survive sanitizing.
    final Map<String, PolicyPoolBinding> stash = <String, PolicyPoolBinding>{};
    if (mergeUserAssets) {
      for (final MapEntry<String, PolicyPoolBinding> entry
          in old.preservedPolicyBindings.entries) {
        if (oldPoliciesById.containsKey(entry.key) ||
            nextPolicyIds.contains(entry.key)) {
          continue;
        }
        stash[entry.key] = entry.value;
      }
      for (final String key in stash.keys.toList()) {
        final PolicyPoolBinding sanitized = _sanitizeBinding(stash[key]!,
            <String>{...poolIds, ...builtinPoolIds, ...sceneStashPools.keys});
        if (sanitized.isEmpty) {
          stash.remove(key);
        } else {
          stash[key] = sanitized;
        }
      }
    }

    // A user-chosen final exit (user pool or built-in purpose
    // pool) stays final in scenes that can use it. In a
    // final-direct scene （全部直连） or a scene that
    // does not preset the purpose pool it points at （极简 with an
    // AI池 final), it is stashed and restored by the next scene
    // that can — the pool itself follows the stash rules above
    // instead of lingering in the live list.
    String? finalPoolId = next.finalPoolId;
    String? preservedFinalPoolId;
    if (mergeUserAssets) {
      final String? candidate = (!old.finalDirect &&
              old.finalPoolId != null &&
              old.finalPoolId != kFallbackPoolId)
          ? old.finalPoolId
          : old.preservedFinalPoolId;
      if (candidate != null &&
          (poolIds.contains(candidate) ||
              isBuiltinPoolId(candidate) ||
              sceneStashPools.containsKey(candidate) ||
              stashPools.containsKey(candidate))) {
        if (next.finalDirect || !poolIds.contains(candidate)) {
          preservedFinalPoolId = candidate;
        } else {
          finalPoolId = candidate;
        }
      }
    }

    final Set<String> nextLogicalTags =
        next.ruleSets.map((r) => r.logicalTag).toSet();
    final Set<String> preservedTags = <String>{
      for (final FlowPolicy policy in <FlowPolicy>[
        ...landedPreserved,
        ...retainedModifiedById.values,
      ])
        ...policy.flowClass.ruleSetTags,
    };
    // Rebuild per-source variants for the target scene from the
    // sources the user actually enabled. The old code only rewrote
    // each template ref's URL to the primary source while keeping
    // the base tag + sagernet sourceId and every scene enabled
    // flag: with DustinWin selected, unsupported categories stayed
    // "enabled" pointing at SagerNet (then vanished on the next
    // load-time rebuild), multi-source variants were dropped, and
    // bundled adoption missed because tag and URL disagreed.
    // User-added single sets and sets a preserved custom policy
    // references ride along; cache copies carry over by tag+URL
    // (or same URL under a variant tag — identical bytes).
    final List<RuleSetRef> sceneRuleSets = mergeUserAssets
        ? _rebuildVariants(
            <RuleSetRef>[
              ...next.ruleSets,
              ...old.ruleSets.where((RuleSetRef r) =>
                  !nextLogicalTags.contains(r.logicalTag) &&
                  (r.sourceId == 'custom-single' ||
                      preservedTags.contains(r.logicalTag))),
            ],
            old.enabledRulesetSources,
            customTemplates: old.customRulesetTemplatesById,
          )
        : <RuleSetRef>[
            ...next.ruleSets,
            // Sets a kept modified rule references that the
            // snapshot does not carry ride along from the old
            // profile, or the retained rule would compile away.
            ...old.ruleSets.where((RuleSetRef r) =>
                !nextLogicalTags.contains(r.logicalTag) &&
                preservedTags.contains(r.logicalTag)),
          ];
    final List<RuleSetRef> carriedRuleSets =
        sceneRuleSets.map((RuleSetRef ref) {
      if (ref.path != null && ref.path!.isNotEmpty) return ref;
      for (final RuleSetRef oldRef in old.ruleSets) {
        if (oldRef.path == null || oldRef.path!.isEmpty) continue;
        if ((oldRef.tag == ref.tag && oldRef.url == ref.url) ||
            (ref.url != null && oldRef.url == ref.url)) {
          return ref.copyWith(
            path: oldRef.path,
            version: oldRef.version,
            contentHash: oldRef.contentHash,
            updatedAt: oldRef.updatedAt,
            sizeBytes: oldRef.sizeBytes,
            lastSource: oldRef.lastSource,
          );
        }
      }
      return ref;
    }).toList();
    // Dedicated-pool migration last: template rules clone their
    // dedicated pool from the merged template pools, preserved
    // rules keep the dedicated pool their binding carried over,
    // and direct pins pass through — so scene switches neither
    // re-share pools nor accumulate clones.
    // Retained rules sit after the guard policies (ads /
    // private) and before the scene categories, the same slot
    // a newly created user rule takes — never ahead of the
    // guards, never shadowed behind the broad categories.
    final int insertAt = newPolicyInsertionIndex(landedPolicies);
    final RoutingProfile landed = migrateProfileSimpleGroups(next.copyWith(
      pools: pools,
      policies: <FlowPolicy>[
        ...landedPolicies.sublist(0, insertAt),
        ...landedPreserved,
        ...landedPolicies.sublist(insertAt),
      ],
      ruleSets: carriedRuleSets,
      finalPoolId: finalPoolId,
      finalDirect: next.finalDirect,
      // DNS is a user setting edited in the single DNS drawer,
      // not scene wiring: a built-in scene/mode switch must not
      // reset it to the template defaults (that made the DNS
      // settings "change by themselves" after switching).
      // User scenes are snapshots and apply their saved DNS.
      dns: mergeUserAssets ? old.dns : next.dns,
      preservedPolicyBindings:
          mergeUserAssets ? stash : next.preservedPolicyBindings,
      preservedFinalPoolId: preservedFinalPoolId,
      clearPreservedFinalPoolId:
          mergeUserAssets && preservedFinalPoolId == null,
      preservedBuiltinPools:
          mergeUserAssets ? stashPools : next.preservedBuiltinPools,
      preservedScenePools: sceneStashPools,
      rulesetSource: old.rulesetSource,
      enabledRulesetSources: old.enabledRulesetSources,
      customRulesetSources: old.customRulesetSources,
    ));
    // Subscription rules/groups follow the user's switch
    // pick (retain / stash / clear); the target
    // subscription's own assets stay and its stashed assets
    // restore. Self-built rules are untouched by the pick.
    if (!resolveSubscriptionAssets) return landed;
    return resolveSubscriptionAssetsOnSwitch(
      landed: landed,
      previous: old,
      choice: _resolveSubscriptionChoice(subscriptionAssets),
      targetSubscriptionId:
          targetSubscriptionId ?? _targetSubscriptionIdOf(next.id),
    );
  }

  /// Applies a scene/preset wiring, keeping a snapshot for
  /// rollback.
  void _applySceneProfile(
    RoutingProfile next, {
    bool mergeUserAssets = false,
    ModifiedRulesChoice modifiedRules = ModifiedRulesChoice.keepAsUser,
    SubscriptionAssetChoice? subscriptionAssets,
    String? targetSubscriptionId,
    bool resolveSubscriptionAssets = true,
  }) {
    // Keep a snapshot so applying a scene is reversible.
    _takeSwitchSnapshot();
    _profile = _sceneProfileResult(
      next,
      mergeUserAssets: mergeUserAssets,
      modifiedRules: modifiedRules,
      subscriptionAssets: subscriptionAssets,
      targetSubscriptionId: targetSubscriptionId,
      resolveSubscriptionAssets: resolveSubscriptionAssets,
    );
    _log('info', '已切换场景方案：${_profile.name}');
    notifyListeners();
    _persist();
    _reloadIfRunning();
    // The new scene's sets may not be cached yet (极简→日常 while
    // connected): adopt bundled/disk copies and download the rest
    // so the hot-reloaded config actually contains them.
    _backfillRuleSetCache();
  }

  /// The profile applying preset [presetId] (built-in / full
  /// template / user scene, as [selectPreset] resolves it) would
  /// land, without applying anything. Null for an unknown id.
  /// The template preview diffs the current profile against this
  /// actual result instead of the raw template.
  RoutingProfile? previewPresetProfile(
    String presetId, {
    ModifiedRulesChoice modifiedRules = ModifiedRulesChoice.keepAsUser,
    SubscriptionAssetChoice? subscriptionAssets,
  }) {
    RoutingProfile? next = selectablePresetById(presetId);
    final bool isBuiltin = next != null;
    if (next == null) {
      for (final scene in userScenarios) {
        if (scene.id == presetId) next = scene.clone();
      }
    }
    if (next == null) return null;
    return _sceneProfileResult(
      next,
      mergeUserAssets: isBuiltin,
      modifiedRules: modifiedRules,
      subscriptionAssets: subscriptionAssets,
      targetSubscriptionId: _targetSubscriptionIdOf(presetId),
    );
  }

  /// Full scene-switch preview for [targetId] (built-in
  /// template or user scene, as [selectPreset] resolves it):
  /// the landed profile plus core-classified cancelled /
  /// modified / retained-user rules and stashed / restored
  /// dedicated pools, with counts. The UI must use these
  /// counts, not re-derive them — stock unmarked rules count
  /// as user rules here. Null for an unknown id.
  SceneSwitchPreview? previewSceneSwitch(
    String targetId, {
    ModifiedRulesChoice modifiedRules = ModifiedRulesChoice.keepAsUser,
    SubscriptionAssetChoice? subscriptionAssets,
  }) {
    final RoutingProfile? landed = previewPresetProfile(
      targetId,
      modifiedRules: modifiedRules,
      subscriptionAssets: subscriptionAssets,
    );
    if (landed == null) return null;
    return buildSceneSwitchPreview(_profile, landed);
  }

  /// The profile applying user scene [scene] would land
  /// (snapshot, plus modified template rules kept as user
  /// rules under the default choice; rule-set cache / source
  /// library carried over).
  RoutingProfile previewUserScenario(
    RoutingProfile scene, {
    ModifiedRulesChoice modifiedRules = ModifiedRulesChoice.keepAsUser,
    SubscriptionAssetChoice? subscriptionAssets,
  }) =>
      _sceneProfileResult(
        scene.clone(),
        modifiedRules: modifiedRules,
        subscriptionAssets: subscriptionAssets,
        targetSubscriptionId: _targetSubscriptionIdOf(scene.id),
      );

  /// [previewSceneSwitch] for a user scene object.
  SceneSwitchPreview previewUserScenarioSwitch(
    RoutingProfile scene, {
    ModifiedRulesChoice modifiedRules = ModifiedRulesChoice.keepAsUser,
    SubscriptionAssetChoice? subscriptionAssets,
  }) =>
      buildSceneSwitchPreview(
        _profile,
        previewUserScenario(
          scene,
          modifiedRules: modifiedRules,
          subscriptionAssets: subscriptionAssets,
        ),
      );

  /// [previewSceneSwitch] for a subscription template.
  SceneSwitchPreview previewSubscriptionTemplateSwitch(
    SubscriptionTemplate template, {
    ModifiedRulesChoice modifiedRules = ModifiedRulesChoice.keepAsUser,
    SubscriptionAssetChoice? subscriptionAssets,
  }) =>
      buildSceneSwitchPreview(
        _profile,
        _sceneProfileResult(
          _stampedSubscriptionTemplateProfile(template),
          modifiedRules: modifiedRules,
          subscriptionAssets: subscriptionAssets,
          targetSubscriptionId: template.subscriptionId,
        ),
      );

  /// The template's profile with provable subscription
  /// markers stamped (stock templates saved before rule
  /// marking): `imported-policy-*` rules inside the
  /// template and anything its merge base contains.
  RoutingProfile _stampedSubscriptionTemplateProfile(
    SubscriptionTemplate template,
  ) =>
      stampSubscriptionProfile(
        template.profile.clone(),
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

  // -- manual live switch (pool groups) -------------
  //
  // A manual node change whose compiled structure is unchanged
  // goes through libbox selectOutbound instead of a config
  // reload: the pool's own selector group plus every rule clone
  // selector group over the same member set whose effective
  // selection follows the change. Anything else (mode change,
  // chain, a rule gaining its own clone group, REJECT target)
  // returns null and the caller hot-reloads.

  static Object? _stripSelectedNodeId(Object? value) {
    if (value is Map) {
      return <String, Object?>{
        for (final MapEntry<dynamic, dynamic> e in value.entries)
          if (e.key != 'selectedNodeId')
            '${e.key}': _stripSelectedNodeId(e.value),
      };
    }
    if (value is List) {
      return value.map(_stripSelectedNodeId).toList();
    }
    return value;
  }

  /// Groups of [type] (`selector` / `urltest`) in [profile] as
  /// compiled: tag -> member outbound tags. Empty when
  /// compilation fails (caller then falls back to reload).
  Map<String, Set<String>> _compiledGroups(
      RoutingProfile profile, String type) {
    try {
      final Map<String, dynamic> config = compileConfig(
        profile,
        _nodes,
        detourByNodeId: _nodeDetours,
        chainHopsByNodeId: _nodeChainHops,
        options: compileOptions,
      );
      return <String, Set<String>>{
        for (final Object? raw in (config['outbounds'] as List? ?? const []))
          if (raw is Map && raw['type'] == type)
            '${raw['tag']}': <String>{
              for (final Object? member
                  in (raw['outbounds'] as List? ?? const []))
                '$member',
            },
      };
    } catch (_) {
      return const <String, Set<String>>{};
    }
  }

  Map<String, Set<String>> _compiledSelectorGroups(RoutingProfile profile) =>
      _compiledGroups(profile, 'selector');

  /// Outbound tag a manual [selectedNodeId] resolves to in
  /// [pool], or null when it cannot be live-switched (REJECT,
  /// non-member, empty pool).
  String? _manualOutboundTag(
    ExitPool pool,
    String? selectedNodeId,
    Map<String, String> nodeTags,
  ) {
    if (selectedNodeId == kRejectMemberId) return null;
    if (selectedNodeId == kDirectMemberId) {
      return pool.includeDirect ? kDirectTag : null;
    }
    if (selectedNodeId != null) {
      final bool isMember =
          poolMembers(pool).any((ProxyNode n) => n.id == selectedNodeId);
      return isMember ? nodeTags[selectedNodeId] : null;
    }
    // No pin: compiler default is the first member (or direct).
    for (final ProxyNode n in poolMembers(pool)) {
      final String? tag = nodeTags[n.id];
      if (tag != null) return tag;
    }
    return pool.includeDirect ? kDirectTag : null;
  }

  /// Live-switch plan for [oldProfile] -> [newProfile] when the
  /// only difference is manual pool `selectedNodeId` values:
  /// pool group tag -> outbound tag. Null when any part needs a
  /// real reload (including any direct-pin rule change, which
  /// has no group to switch); an empty map when nothing moved.
  Map<String, String>? _manualLiveSwitchPlan(
    RoutingProfile oldProfile,
    RoutingProfile newProfile,
  ) {
    if (!connected || _reloadInFlight) return null;
    if (jsonEncode(_stripSelectedNodeId(oldProfile.toJson())) !=
        jsonEncode(_stripSelectedNodeId(newProfile.toJson()))) {
      return null;
    }
    final Map<String, ExitPool> oldPools = <String, ExitPool>{
      for (final ExitPool pool in oldProfile.pools) pool.id: pool,
    };
    final Map<String, FlowPolicy> oldPolicies = <String, FlowPolicy>{
      for (final FlowPolicy policy in oldProfile.policies) policy.id: policy,
    };
    final Set<String> changedPools = <String>{
      for (final ExitPool pool in newProfile.pools)
        if (oldPools[pool.id]?.selectedNodeId != pool.selectedNodeId) pool.id,
    };
    // A chained rule exits via its chain clone group, not the
    // pool group: live-switching the pool group would leave the
    // chain exit on the old clone. Reload instead.
    if (newProfile.policies.any((FlowPolicy policy) =>
        policy.chainEnabled && changedPools.contains(policy.poolId))) {
      return null;
    }
    final Set<String> changedPolicies = <String>{
      for (final FlowPolicy policy in newProfile.policies)
        if (oldPolicies[policy.id]?.selectedNodeId != policy.selectedNodeId)
          policy.id,
    };
    if (changedPools.isEmpty && changedPolicies.isEmpty) {
      return const <String, String>{};
    }
    final tags = compileTags(oldProfile, _nodes,
        detourByNodeId: _nodeDetours, chainHopsByNodeId: _nodeChainHops);
    final Map<String, Set<String>> selectors =
        _compiledSelectorGroups(oldProfile);
    if (selectors.isEmpty) return null;
    final Map<String, String> targets = <String, String>{};
    for (final String poolId in changedPools) {
      final ExitPool oldPool = oldPools[poolId]!;
      final ExitPool newPool = newProfile.poolById(poolId)!;
      if (oldPool.selectorType != SelectorType.manual || oldPool.isChain) {
        return null;
      }
      final String? groupTag = tags.poolTags[poolId];
      final String? outbound =
          _manualOutboundTag(newPool, newPool.selectedNodeId, tags.nodeTags);
      if (groupTag == null ||
          outbound == null ||
          !(selectors[groupTag]?.contains(outbound) ?? false)) {
        return null;
      }
      targets[groupTag] = outbound;
    }
    // The only live-switchable groups are pool groups (a
    // rule's dedicated pool group, or a template/final group). A direct single-node pin has no selector
    // group to move — any policy pin change needs a reload so
    // the route rule itself is rewritten.
    if (changedPolicies.isNotEmpty) return null;
    return targets;
  }

  /// Run a live-switch [targets] plan: optimistic UI selection,
  /// one selectOutbound per group, hot-reload fallback when any
  /// switch fails and [stillCurrent] (the user has not already
  /// moved on / disconnected).
  void _runLiveSwitch(
    Map<String, String> targets, {
    required bool Function() stillCurrent,
  }) {
    if (targets.isEmpty) return;
    _groupSelections.addAll(targets);
    _syncNotificationLabels();
    notifyListeners();
    unawaited(() async {
      final List<bool> results = await Future.wait(<Future<bool>>[
        for (final MapEntry<String, String> e in targets.entries)
          () async {
            try {
              return await KernelChannel.selectOutbound(e.key, e.value)
                  .timeout(const Duration(seconds: 5));
            } catch (_) {
              return false;
            }
          }(),
      ]);
      if (results.every((bool ok) => ok)) {
        _log('info',
            '已活切换出口（${targets.entries.map((e) => '${e.key} → ${e.value}').join('，')}）');
        return;
      }
      if (!connected || !stillCurrent()) return;
      _log('warn', '活切换出口失败，改走配置热重载');
      _reloadIfRunning();
    }());
  }

  /// Manual selections the current profile prescribes, by pool
  /// group tag. Used to keep a reload-restore snapshot from
  /// overwriting a manual pool pick the new configuration
  /// already carries. Direct-pin rules prescribe no group
  /// selection — their route points at the node itself.
  Map<String, String> _desiredManualSelections() {
    final tags = _compiledTags();
    final Map<String, String> desired = <String, String>{};
    for (final ExitPool pool in _profile.pools) {
      if (pool.selectorType != SelectorType.manual ||
          pool.isChain ||
          pool.selectedNodeId == null) {
        continue;
      }
      final String? groupTag = tags.poolTags[pool.id];
      final String? outbound =
          _manualOutboundTag(pool, pool.selectedNodeId, tags.nodeTags);
      if (groupTag != null && outbound != null) desired[groupTag] = outbound;
    }
    return desired;
  }

  /// Edit [poolId]'s group selector in place. A rule's
  /// dedicated pool moves only that rule; a template pool moves
  /// only the final exit (when it is final), fallback / hop
  /// uses and future clones — existing rules keep their clones.
  /// Rule fields are never rewritten. Switching mode without a
  /// [selectedNodeId] keeps the pool's manual pin, so switching
  /// back to manual restores it. Chain pools have no selector:
  /// no-op.
  ///
  /// A manual→manual default pin switch while running goes
  /// through libbox selectOutbound (live switch, no config
  /// reload, no TUN rebuild) when the compiled structure is
  /// unchanged (see [_manualLiveSwitchPlan]). Any failure falls
  /// back to the hot reload, so the kernel never silently keeps
  /// the old exit.
  void setPoolSelector(
    String poolId, {
    required SelectorType selectorType,
    String? selectedNodeId,
  }) =>
      _setPoolSelector(
        poolId,
        selectorType: selectorType,
        selectedNodeId: selectedNodeId,
        userInitiated: true,
      );

  /// [userInitiated] edits clear the pool's manual-failover
  /// explanation — the user moved the pin, so the old fault
  /// note no longer describes the current node. A fault switch
  /// passes false and moves the pool group pin; direct-pin
  /// rules fault-switch through their own entries in
  /// [_manualPins].
  void _setPoolSelector(
    String poolId, {
    required SelectorType selectorType,
    String? selectedNodeId,
    required bool userInitiated,
  }) {
    final ExitPool? oldPool = _profile.poolById(poolId);
    // Chain pools compile pinned to the last hop; a selector
    // edit would be a fake operation.
    if ((oldPool ?? _profile.preservedBuiltinPools[poolId])?.isChain ?? false) {
      return;
    }
    // Stashed preset template: the edit is real but lands in
    // the stash — the template stays a clone source (future
    // clones inherit mode/pin), it does not resurrect into
    // the live list, and nothing compiled changes (no live
    // switch, no reload, no selection timestamp).
    if (oldPool == null &&
        (_profile.isPreservedTemplatePool(poolId) ||
            _profile.isPreservedScenePool(poolId))) {
      final bool sceneStashed = _profile.isPreservedScenePool(poolId);
      final ExitPool stashed = sceneStashed
          ? _profile.preservedScenePools[poolId]!
          : _profile.preservedBuiltinPools[poolId]!;
      final RoutingProfile beforeEdit = _profile;
      final ExitPool edited = stashed.copyWith(
        selectorType: selectorType,
        selectedNodeId: selectedNodeId ?? stashed.selectedNodeId,
      );
      _profile = sceneStashed
          ? _profile.copyWith(
              preservedScenePools: <String, ExitPool>{
                ..._profile.preservedScenePools,
                poolId: edited,
              },
            )
          : _profile.copyWith(
              preservedBuiltinPools: <String, ExitPool>{
                ..._profile.preservedBuiltinPools,
                poolId: edited,
              },
            );
      if (userInitiated) _profile = _markUserEdit(beforeEdit, _profile);
      if (userInitiated &&
          (stashed.selectorType != selectorType ||
              stashed.selectedNodeId != selectedNodeId)) {
        _clearManualFailoverEvents(poolIds: <String>{poolId});
      }
      notifyListeners();
      _persist();
      return;
    }
    if (oldPool == null) return;
    if (selectorType == SelectorType.manual && selectedNodeId != null) {
      _poolSelectionChangedAt[poolId] = (
        at: _clock(),
        nodeId: selectedNodeId,
        exactSwitch: oldPool.selectedNodeId != selectedNodeId ||
            oldPool.selectorType != SelectorType.manual,
      );
    }
    final RoutingProfile newProfile = _profile.copyWith(
      pools: _profile.pools
          .map((pool) => pool.id == poolId
              ? pool.copyWith(
                  selectorType: selectorType,
                  // No pin passed = keep the stored manual pin:
                  // mode switches never clear it, so manual
                  // restores the same node when switched back.
                  selectedNodeId: selectedNodeId ?? pool.selectedNodeId,
                )
              : pool)
          .toList(),
    );
    final Map<String, String>? liveTargets =
        _manualLiveSwitchPlan(_profile, newProfile);
    _profile = userInitiated ? _markUserEdit(_profile, newProfile) : newProfile;
    if (userInitiated &&
        (oldPool.selectorType != selectorType ||
            oldPool.selectedNodeId != selectedNodeId)) {
      _clearManualFailoverEvents(poolIds: <String>{poolId});
    }
    notifyListeners();
    _persist();
    if (liveTargets == null) {
      _reloadIfRunning();
      return;
    }
    if (selectedNodeId != null && liveTargets.isNotEmpty) {
      _poolSelectionChangedAt[poolId] =
          (at: _clock(), nodeId: selectedNodeId, exactSwitch: true);
    }
    _runLiveSwitch(
      liveTargets,
      stillCurrent: () =>
          _profile.poolById(poolId)?.selectedNodeId == selectedNodeId &&
          _profile.poolById(poolId)?.selectorType == SelectorType.manual,
    );
  }

  // -- probe URL management （全局/每池测速网址） ------------------------------
  //
  // Precedence: a pool's own ExitPool.urltestUrl (empty/null =
  // follow global) beats the global AppSettings.probeUrl, which
  // beats kDefaultProbeUrl. The settings page offers 一键应用
  // (write the global URL into every pool), 清空跟随全局 (clear
  // every pool URL), and 定时应用 (re-apply on an interval);
  // the interval and last-applied time persist in engine state.
  // New pools arriving with a differing own URL are reported
  // via [pendingPoolProbeUrlDiffs] for per-pool resolution.

  static bool _isValidProbeUrl(String url) {
    final Uri? uri = Uri.tryParse(url.trim());
    return uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
  }

  /// The global probe URL as stored (trimmed), default when unset.
  String get globalProbeUrl {
    final String raw = (_app?.settings.probeUrl ?? '').trim();
    return raw.isEmpty ? kDefaultProbeUrl : raw;
  }

  /// Effective probe URL for [pool]: pool's own valid urltestUrl
  /// first, then the global URL, then the default.
  String effectiveProbeUrlForPool(ExitPool pool) =>
      pool.effectiveUrltestUrl(globalProbeUrl, fallback: kDefaultProbeUrl);

  /// Real-request reachability check before saving a probe URL.
  ///
  /// This deliberately measures through the exit that will run
  /// urltest, not this app's direct traffic: the app is excluded
  /// from the TUN, so a direct GET can succeed while every node
  /// fails the same URL (the captive.apple incident). A pool URL
  /// goes through that pool's `probe-<poolId>` user; the global
  /// URL goes through the primary/final pool (or direct when the
  /// final route is direct). When no exit path exists
  /// (disconnected, mixed port off, LAN sharing occupying it)
  /// the check fails closed instead of silently falling back to
  /// a direct request that proves nothing about the nodes.
  /// HEAD + any HTTP response mirrors sing-box urltest, which
  /// counts any status as reachable.
  Future<({bool ok, String? error})> probeUrlReachable(
    String url, {
    String? poolId,
  }) async {
    final String target = url.trim();
    if (!_isValidProbeUrl(target)) {
      return (ok: false, error: '网址格式不对，需 http(s) 开头的完整网址');
    }
    final ProbeUrlTester? injected = _probeUrlTester;
    if (injected != null) return injected(target);
    if (!connected) {
      return (ok: false, error: '未连接，无法经出口测通；连接后再保存');
    }
    final int port = _profile.mixedPort;
    if (port <= 0) {
      return (ok: false, error: '本地混合端口已关闭，无法经出口测通；打开后再保存');
    }
    if (lanSharesMixedPort(port)) {
      return (ok: false, error: '局域网共享占用混合端口，无法指定出口测通；关闭共享后再保存');
    }
    final ExitPool? pool = poolId == null ? null : _profile.poolById(poolId);
    final String username = pool != null
        ? probeUsernameForPool(pool.id)
        : _profile.finalDirect
            ? kProbeDirectUsername
            : primaryPool != null
                ? probeUsernameForPool(primaryPool!.id)
                : kLocalProxyUsername;
    final HttpClient client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 8);
    applyLocalProxy(client, port: port, username: username);
    try {
      final HttpClientRequest request = await client
          .headUrl(Uri.parse(target))
          .timeout(const Duration(seconds: 8));
      request.followRedirects = false;
      final HttpClientResponse response =
          await request.close().timeout(const Duration(seconds: 8));
      await response.drain<void>().timeout(const Duration(seconds: 8));
      if (response.statusCode < 500) {
        return (ok: true, error: null);
      }
      return (ok: false, error: '经出口请求 HTTP ${response.statusCode}');
    } on TimeoutException {
      return (ok: false, error: '经出口请求超时');
    } catch (e) {
      final String raw = '$e'.toLowerCase();
      return (
        ok: false,
        error: raw.contains('timed out') || raw.contains('timeout')
            ? '经出口请求超时'
            : '经出口无法连接',
      );
    } finally {
      client.close(force: true);
    }
  }

  /// Counts for the 一键应用 / 定时应用 confirmations, split by
  /// what applying does to each pool: [overwriteOwn] pools carry
  /// a different own URL that would be overwritten, [pinFollowing]
  /// pools currently follow the global URL (empty own URL) and
  /// would have the current global URL written into them (pinned:
  /// later global changes no longer reach them), [alreadySame]
  /// pools already carry exactly the global URL. [willCover] is
  /// overwriteOwn + pinFollowing, kept for existing callers.
  ({
    int willCover,
    int overwriteOwn,
    int pinFollowing,
    int alreadySame,
    int total
  }) get probeUrlApplyPreview {
    final String global = globalProbeUrl;
    int same = 0;
    int overwriteOwn = 0;
    int pinFollowing = 0;
    for (final ExitPool pool in _profile.pools) {
      final String own = (pool.urltestUrl ?? '').trim();
      if (own == global) {
        same++;
      } else if (own.isEmpty) {
        pinFollowing++;
      } else {
        overwriteOwn++;
      }
    }
    return (
      willCover: overwriteOwn + pinFollowing,
      overwriteOwn: overwriteOwn,
      pinFollowing: pinFollowing,
      alreadySame: same,
      total: _profile.pools.length,
    );
  }

  /// Pools carrying their own probe URL (清空跟随全局 count).
  int get poolProbeUrlCount => _profile.pools
      .where((ExitPool p) => (p.urltestUrl ?? '').trim().isNotEmpty)
      .length;

  DateTime? _probeUrlLastAppliedAt;
  DateTime? get probeUrlLastAppliedAt => _probeUrlLastAppliedAt;

  /// 定时应用 interval in days: 0 = off, else 1/7/30.
  int _probeUrlApplyIntervalDays = 0;
  int get probeUrlApplyIntervalDays => _probeUrlApplyIntervalDays;

  /// Whether turning the schedule on (or changing it to [days])
  /// would apply immediately because it is already due: never
  /// applied, or last applied at least [days] ago. The settings
  /// page confirms with the user first in that case, since the
  /// immediate apply overwrites every pool's own URL and pins
  /// pools that currently follow the global URL.
  bool probeUrlScheduleWouldApplyImmediately(int days) {
    if (days <= 0) return false;
    final DateTime? last = _probeUrlLastAppliedAt;
    return last == null || _clock().difference(last) >= Duration(days: days);
  }

  void setProbeUrlApplyIntervalDays(int days) {
    _probeUrlApplyIntervalDays =
        const <int>{0, 1, 7, 30}.contains(days) ? days : 0;
    _persistEngineState();
    notifyListeners();
    if (_probeUrlApplyIntervalDays > 0) {
      startAutoMaintenance();
      unawaited(_maybeScheduledProbeUrlApply());
    }
  }

  /// 一键应用： write the global probe URL into every pool.
  /// Returns the covered counts split into overwritten-own vs
  /// pinned-following (see [probeUrlApplyPreview]) and logs them;
  /// stamps the last-applied time (scheduled apply shares this).
  ({int covered, int overwrittenOwn, int pinnedFollowing, int alreadySame})
      applyGlobalProbeUrlToAllPools({
    String source = '一键应用',
  }) {
    final preview = probeUrlApplyPreview;
    final String global = globalProbeUrl;
    if (preview.willCover > 0) {
      _profile = _profile.copyWith(
        pools: _profile.pools
            .map((ExitPool pool) => (pool.urltestUrl ?? '').trim() == global
                ? pool
                : pool.copyWith(urltestUrl: global))
            .toList(),
      );
      // Pools just written are known: no new-pool diff for them.
      _knownPoolIds = _profile.pools.map((ExitPool p) => p.id).toSet();
      _pendingPoolProbeUrlDiffs.clear();
      _persist();
      _reloadIfRunning();
    }
    _probeUrlLastAppliedAt = _clock();
    _persistEngineState();
    _log(
        'info',
        '测速网址$source：覆盖自带网址 ${preview.overwriteOwn} 池，'
            '写死跟随全局 ${preview.pinFollowing} 池，'
            '已相同 ${preview.alreadySame} 池（$global）');
    notifyListeners();
    return (
      covered: preview.willCover,
      overwrittenOwn: preview.overwriteOwn,
      pinnedFollowing: preview.pinFollowing,
      alreadySame: preview.alreadySame,
    );
  }

  /// 清空跟随全局： clear every pool's own probe URL so all
  /// pools follow the global one. Returns the cleared count.
  int clearPoolProbeUrls() {
    final int cleared = poolProbeUrlCount;
    if (cleared == 0) return 0;
    _profile = _profile.copyWith(
      pools: _profile.pools
          .map((ExitPool pool) => (pool.urltestUrl ?? '').trim().isEmpty
              ? pool
              : pool.copyWith(clearUrltestUrl: true))
          .toList(),
    );
    _knownPoolIds = _profile.pools.map((ExitPool p) => p.id).toSet();
    _pendingPoolProbeUrlDiffs.clear();
    _persist();
    _reloadIfRunning();
    _log('info', '测速网址清空跟随全局：清空 $cleared 池');
    notifyListeners();
    return cleared;
  }

  /// Scheduled apply when due: interval on and last applied at
  /// least that long ago (never applied = due immediately once
  /// the user turns the schedule on / at load).
  Future<void> _maybeScheduledProbeUrlApply() async {
    final int days = _probeUrlApplyIntervalDays;
    if (days <= 0 || _disposed) return;
    if (!probeUrlScheduleWouldApplyImmediately(days)) return;
    applyGlobalProbeUrlToAllPools(source: '定时应用');
  }

  // New-pool probe-URL differences. _knownPoolIds starts null:
  // the first observation (startup profile) is the baseline and
  // never produces diffs; later ID-set additions do.
  Set<String>? _knownPoolIds;
  final List<({String poolId, String poolName, String poolUrl})>
      _pendingPoolProbeUrlDiffs =
      <({String poolId, String poolName, String poolUrl})>[];

  /// Pending differences for the UI to resolve one by one
  /// （覆盖/跳过 via [resolvePoolProbeUrlDiff]). Entries whose
  /// pool vanished or whose URL now equals the global drop out.
  List<PoolProbeUrlDiff> get pendingPoolProbeUrlDiffs {
    final String global = globalProbeUrl;
    return <PoolProbeUrlDiff>[
      for (final diff in _pendingPoolProbeUrlDiffs)
        if (_profile.poolById(diff.poolId) != null && diff.poolUrl != global)
          (
            poolId: diff.poolId,
            poolName: diff.poolName,
            poolUrl: diff.poolUrl,
            globalUrl: global,
          ),
    ];
  }

  /// Detect pools whose IDs newly appeared since the last
  /// observation and carry an own probe URL differing from the
  /// global. Called from profile-change paths; idempotent.
  void _detectNewPoolProbeUrlDiffs() {
    final Set<String> currentIds =
        _profile.pools.map((ExitPool p) => p.id).toSet();
    final Set<String>? known = _knownPoolIds;
    _knownPoolIds = currentIds;
    // Drop pending entries for pools that no longer exist.
    _pendingPoolProbeUrlDiffs
        .removeWhere((diff) => !currentIds.contains(diff.poolId));
    if (known == null) return;
    final String global = globalProbeUrl;
    for (final ExitPool pool in _profile.pools) {
      if (known.contains(pool.id)) continue;
      final String own = (pool.urltestUrl ?? '').trim();
      if (own.isEmpty || own == global) continue;
      if (_pendingPoolProbeUrlDiffs.any((d) => d.poolId == pool.id)) {
        continue;
      }
      _pendingPoolProbeUrlDiffs
          .add((poolId: pool.id, poolName: pool.name, poolUrl: own));
      _log('info', '新池「${pool.name}」自带测速网址与全局不同，待确认是否覆盖（$own）');
    }
    if (_pendingPoolProbeUrlDiffs.isNotEmpty) notifyListeners();
  }

  /// Resolve one pending difference: [overwrite] writes the
  /// global URL into the pool, otherwise the pool keeps its own.
  void resolvePoolProbeUrlDiff(String poolId, {required bool overwrite}) {
    _pendingPoolProbeUrlDiffs.removeWhere((d) => d.poolId == poolId);
    if (overwrite) {
      final String global = globalProbeUrl;
      _profile = _profile.copyWith(
        pools: _profile.pools
            .map((ExitPool pool) =>
                pool.id == poolId ? pool.copyWith(urltestUrl: global) : pool)
            .toList(),
      );
      _persist();
      _reloadIfRunning();
    }
    notifyListeners();
  }

  // -- manual fault switching （手动故障切换） -------------------------------
  //
  // One global switch (AppSettings.manualFailoverEnabled, default
  // on) governs every manual pin: pool group pins and direct
  // single-node rule pins alike. A manual pin is never probed
  // on a timer and never moves for latency. It moves only on a
  // confirmed fault:
  //   * evidence trigger — a fresh kernel urltest report (the
  //     node also sits in a urltest pool, so the kernel measured
  //     it) shows the pinned node failed;
  //     one directed retest must fail again to confirm;
  //   * health trigger — the data-plane health probe failed
  //     repeatedly; a directed retest of each manual pin must
  //     fail twice to confirm.
  // Manual pool groups compile to selectors and never
  // enter the urltest sweep, so the directed retest uses a
  // real path: an
  // HTTP probe through the mixed inbound as the pool's / rule's
  // probe user (compiler pins that user to exactly the pinned
  // exit), falling back to a direct TCP connect probe
  // (node_probe) when no exact through-proxy path exists (LAN
  // sharing occupies the mixed port, username collision, health
  // trigger where a wedged kernel would confound the result).
  // UDP nodes with no through-proxy path cannot be confirmed and
  // are left pinned — never switched on a guess. The replacement
  // is the fastest available member of the same pool (direct TCP
  // probe, or a recorded urltest latency for UDP members); with
  // no available member nothing switches and no success is
  // claimed. Mode stays manual: only selectedNodeId changes.

  bool _manualFailoverEnabledLocal = true;
  final List<ManualFailoverEvent> _manualFailoverEventsLocal =
      <ManualFailoverEvent>[];
  final Map<String, DateTime> _manualFailoverAttemptAt = <String, DateTime>{};
  Future<List<ManualFailoverEvent>>? _manualFailoverInFlight;

  /// The one global manual-fault-switching switch. All four
  /// editing surfaces （首页出口卡 / 代理池展开面板 / 规则编辑 /
  /// 设置测速区） read and write this same settings field.
  bool get manualFailoverEnabled =>
      _app?.settings.manualFailoverEnabled ?? _manualFailoverEnabledLocal;

  void setManualFailoverEnabled(bool enabled) {
    if (_app != null) {
      _app.updateSettings((AppSettings s) => s.manualFailoverEnabled = enabled);
    } else {
      _manualFailoverEnabledLocal = enabled;
    }
    notifyListeners();
  }

  /// Recent confirmed fault switches, newest first.
  List<ManualFailoverEvent> get manualFailoverEvents =>
      List<ManualFailoverEvent>.unmodifiable(
        _app?.settings.manualFailoverEvents ?? _manualFailoverEventsLocal,
      );

  /// Latest fault switch explaining [poolId]'s current pin, or
  /// null when the pin was moved by the user since (the event is
  /// cleared then) or never fault-switched.
  ManualFailoverEvent? latestManualFailoverForPool(String poolId) {
    for (final ManualFailoverEvent e in manualFailoverEvents) {
      if (e.scope == 'pool' && e.poolId == poolId) return e;
    }
    return null;
  }

  /// Latest fault switch for rule [policyId]. A direct-pin rule
  /// has its own event (a pool event landing on the same node
  /// also explains its row); a pool-following rule is explained
  /// by its pool's event, since the pool pin is its exit.
  ManualFailoverEvent? latestManualFailoverForPolicy(String policyId) {
    for (final ManualFailoverEvent e in manualFailoverEvents) {
      if (e.scope == 'policy' && e.policyId == policyId) return e;
    }
    FlowPolicy? policy;
    for (final FlowPolicy p in _profile.policies) {
      if (p.id == policyId) policy = p;
    }
    if (policy == null || policy.poolId == null) return null;
    final ManualFailoverEvent? poolEvent =
        latestManualFailoverForPool(policy.poolId!);
    if (poolEvent == null) return null;
    if (!policy.hasDirectPin ||
        (policy.chainEnabled && policy.directNodeId != kRejectMemberId)) {
      return poolEvent;
    }
    return poolEvent.toNodeId == policy.directNodeId ? poolEvent : null;
  }

  void _recordManualFailoverEvent(ManualFailoverEvent event) {
    void apply(List<ManualFailoverEvent> events) {
      events.removeWhere((ManualFailoverEvent e) => e.key == event.key);
      events.insert(0, event);
      if (events.length > 20) events.removeRange(20, events.length);
    }

    if (_app != null) {
      _app.updateSettings((AppSettings s) => apply(s.manualFailoverEvents));
    } else {
      apply(_manualFailoverEventsLocal);
    }
  }

  /// Forget fault-switch explanations for pins the user just
  /// moved by hand; the note must never describe a node the user
  /// has since replaced.
  void _clearManualFailoverEvents({
    Set<String> poolIds = const <String>{},
    Set<String> policyIds = const <String>{},
  }) {
    if (poolIds.isEmpty && policyIds.isEmpty) return;
    bool matches(ManualFailoverEvent e) =>
        (e.scope == 'pool' && poolIds.contains(e.poolId)) ||
        (e.scope == 'policy' && policyIds.contains(e.policyId));
    if (!manualFailoverEvents.any(matches)) return;
    if (_app != null) {
      _app.updateSettings(
          (AppSettings s) => s.manualFailoverEvents.removeWhere(matches));
    } else {
      _manualFailoverEventsLocal.removeWhere(matches);
    }
  }

  /// Every manual pin that can fault-switch, one entry per
  /// single instance: manual pool group pins (no pin / vanished
  /// pin = the effective first member the compiler defaults
  /// to) and direct single-node rule pins. Sentinels （直连 /
  /// 拦截） never switch. A direct pin on the same node as its
  /// pool's pin is still its own entry: switching the pool
  /// group must not silently move the rule, and vice versa.
  /// Direct-pin replacement candidates come from the bound
  /// pool ([FlowPolicy.poolId], retained while pinned); a pin with
  /// no candidate pool cannot switch and is skipped. Chained
  /// rules carry no pin of their own — their pool's entry
  /// covers the chain exit group.
  List<({ExitPool pool, FlowPolicy? policy, ProxyNode node, String key})>
      _manualPins() {
    final List<
            ({ExitPool pool, FlowPolicy? policy, ProxyNode node, String key})>
        pins = [];
    ProxyNode? nodeById(String? nodeId) {
      if (nodeId == null ||
          nodeId == kDirectMemberId ||
          nodeId == kRejectMemberId) {
        return null;
      }
      for (final ProxyNode n in _nodes) {
        if (n.id == nodeId && n.isUsableExit) return n;
      }
      return null;
    }

    for (final ExitPool pool in _profile.pools) {
      if (pool.selectorType != SelectorType.manual || pool.isChain) {
        continue;
      }
      if (pool.selectedNodeId == kDirectMemberId ||
          pool.selectedNodeId == kRejectMemberId) {
        continue;
      }
      final List<ProxyNode> members = poolMembers(pool);
      ProxyNode? node = nodeById(pool.selectedNodeId);
      if (node == null || !members.any((ProxyNode n) => n.id == node!.id)) {
        node = members.isEmpty ? null : members.first;
      }
      if (node != null) {
        pins.add(
            (pool: pool, policy: null, node: node, key: 'pool:${pool.id}'));
      }
    }
    for (final FlowPolicy policy in _profile.policies) {
      if (!policy.enabled ||
          policy.action.type != FlowActionType.route ||
          policy.chainEnabled) {
        continue;
      }
      final ProxyNode? node = nodeById(policy.directNodeId);
      if (node == null) continue;
      final ExitPool? pool = _profile.poolById(policy.poolId);
      if (pool == null || pool.isChain) continue;
      pins.add((
        pool: pool,
        policy: policy,
        node: node,
        key: 'policy:${policy.id}',
      ));
    }
    return pins;
  }

  Future<ProbeResult> _probeManualPin(
    ProxyNode node,
    ExitPool pool,
    FlowPolicy? policy, {
    required bool candidate,
    required bool tcpOnly,
  }) async {
    final ManualFailoverProbe? injected = _manualFailoverProbe;
    if (injected != null) {
      try {
        return await injected(node, pool, policy, candidate: candidate);
      } catch (e) {
        return ProbeResult(error: '$e');
      }
    }
    if (candidate || tcpOnly) return probeNode(node);
    // Exact through-proxy path: the probe user the compiler
    // pinned to this pin's outbound. Unavailable when the mixed
    // port is off, LAN sharing occupies it (probe users are not
    // issued there), or a pool id claimed the rule's username.
    String? username;
    if (policy != null) {
      // The compiler issues a rule probe user only for a direct
      // single-node pin, pinned to that node's outbound.
      final bool collision =
          _profile.pools.any((ExitPool p) => p.id == 'policy-${policy.id}');
      if (!collision && policy.directNodeId != null) {
        username = probeUsernameForPolicy(policy.id);
      }
    } else if (pool.selectorType == SelectorType.manual &&
        pool.selectedNodeId == node.id) {
      username = probeUsernameForPool(pool.id);
    }
    final int port = _profile.mixedPort;
    if (username == null || port <= 0 || lanSharesMixedPort(port)) {
      return probeNode(node);
    }
    // Manual directed retest uses the pool's effective probe
    // URL: the pool's own urltestUrl when set, else the global
    // probe URL （测速规则 · 通用）, else the default — same
    // precedence the compiler gives kernel urltest groups.
    final String url = effectiveProbeUrlForPool(pool);
    final HttpClient client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 8);
    applyLocalProxy(client, port: port, username: username);
    final Stopwatch watch = Stopwatch()..start();
    try {
      final HttpClientRequest request = await client
          .getUrl(Uri.parse(url))
          .timeout(const Duration(seconds: 8));
      request.followRedirects = false;
      final HttpClientResponse response =
          await request.close().timeout(const Duration(seconds: 8));
      await response.drain<void>().timeout(const Duration(seconds: 8));
      watch.stop();
      if (response.statusCode >= 200 && response.statusCode < 400) {
        final int ms = watch.elapsedMilliseconds;
        return ProbeResult(latencyMs: ms < 1 ? 1 : ms);
      }
      return ProbeResult(
        error: switch (response.statusCode) {
          407 => '代理认证失败',
          502 || 503 || 504 => '经代理未连通（网关错误 HTTP ${response.statusCode}）',
          _ => '测速网址返回 HTTP ${response.statusCode}',
        },
      );
    } on TimeoutException {
      return const ProbeResult(error: '连接超时');
    } catch (e) {
      final String reason = probeFailureReason(e);
      return ProbeResult(error: reason == '$e' ? '经代理未连通' : reason);
    } finally {
      client.close(force: true);
    }
  }

  /// Fastest available replacement member of [pool] for [pin]:
  /// candidates are verified, never guessed — direct TCP probe
  /// (recorded to the shared latency store), or a recorded
  /// urltest latency for UDP members TCP cannot measure. At most
  /// the 24 best-known candidates are probed so a huge pool does
  /// not turn one fault into a full sweep. Null = none available.
  Future<ProxyNode?> _pickManualCandidate(
    ExitPool pool,
    ProxyNode current,
    FlowPolicy? policy,
  ) async {
    final List<ProxyNode> members =
        poolMembers(pool).where((ProxyNode n) => n.id != current.id).toList();
    if (members.isEmpty) return null;
    int knownMs(ProxyNode n) {
      final NodeLatency? latency = _app?.latencyOf(n.id);
      return (latency != null && latency.ok) ? latency.latencyMs! : 1 << 30;
    }

    final List<ProxyNode> ordered = List<ProxyNode>.of(members)
      ..sort((ProxyNode a, ProxyNode b) => knownMs(a).compareTo(knownMs(b)));
    final List<ProxyNode> targets = ordered.take(24).toList();
    final Map<String, ProbeResult> results = <String, ProbeResult>{};
    for (int i = 0; i < targets.length; i += 4) {
      final List<ProxyNode> batch = targets.skip(i).take(4).toList();
      final List<ProbeResult> batchResults = await Future.wait(
        batch.map((ProxyNode n) async {
          if (!isTcpProbeable(n.protocol)) {
            final NodeLatency? latency = _app?.latencyOf(n.id);
            if (latency != null && latency.ok) {
              return ProbeResult(latencyMs: latency.latencyMs);
            }
            return const ProbeResult(
                unsupported: true, error: 'UDP 协议不支持 TCP 测速');
          }
          return _probeManualPin(n, pool, policy,
              candidate: true, tcpOnly: true);
        }),
      );
      for (int j = 0; j < batch.length; j++) {
        results[batch[j].id] = batchResults[j];
      }
    }
    if (_manualFailoverProbe == null) {
      _app?.recordProbeResults(results, source: 'tcp');
    }
    ProxyNode? best;
    int bestMs = 1 << 30;
    for (final ProxyNode n in targets) {
      final ProbeResult? r = results[n.id];
      if (r != null && r.ok && r.latencyMs! < bestMs) {
        best = n;
        bestMs = r.latencyMs!;
      }
    }
    return best;
  }

  /// Run one manual-fault check. [evidenceNodeIds] non-null =
  /// evidence trigger: only pins on those nodes are retested,
  /// once, and a second failure confirms. Null = directed
  /// trigger (data-plane health failure): every manual pin is
  /// probed and must fail twice. Returns the switches made.
  /// No-op while disconnected or with the global switch off;
  /// concurrent calls coalesce.
  Future<List<ManualFailoverEvent>> checkManualFailover({
    required String trigger,
    Set<String>? evidenceNodeIds,
  }) {
    if (!manualFailoverEnabled || !connected) {
      return Future<List<ManualFailoverEvent>>.value(
          const <ManualFailoverEvent>[]);
    }
    final Future<List<ManualFailoverEvent>>? inFlight = _manualFailoverInFlight;
    if (inFlight != null) return inFlight;
    late final Future<List<ManualFailoverEvent>> run;
    run = () async {
      try {
        return await _checkManualFailover(
          trigger: trigger,
          evidenceNodeIds: evidenceNodeIds,
        );
      } finally {
        if (identical(_manualFailoverInFlight, run)) {
          _manualFailoverInFlight = null;
        }
      }
    }();
    _manualFailoverInFlight = run;
    return run;
  }

  Future<List<ManualFailoverEvent>> _checkManualFailover({
    required String trigger,
    Set<String>? evidenceNodeIds,
  }) async {
    final List<ManualFailoverEvent> switched = <ManualFailoverEvent>[];
    final bool evidence = evidenceNodeIds != null;
    for (final pin in _manualPins()) {
      if (!connected || !manualFailoverEnabled) break;
      if (evidence && !evidenceNodeIds.contains(pin.node.id)) continue;
      final DateTime now = _clock();
      // Cooldown after a switch (persisted event carries it
      // across restarts) + attempt debounce against report bursts.
      final ManualFailoverEvent? last = pin.policy == null
          ? latestManualFailoverForPool(pin.pool.id)
          : latestManualFailoverForPolicy(pin.policy!.id);
      if (last != null && now.difference(last.at) < manualFailoverCooldown) {
        continue;
      }
      final DateTime? lastAttempt = _manualFailoverAttemptAt[pin.key];
      if (lastAttempt != null &&
          now.difference(lastAttempt) < manualFailoverAttemptDebounce) {
        continue;
      }
      _manualFailoverAttemptAt[pin.key] = now;
      final bool tcpOnly = !evidence;
      ProbeResult result = await _probeManualPin(
        pin.node,
        pin.pool,
        pin.policy,
        candidate: false,
        tcpOnly: tcpOnly,
      );
      if (result.ok) continue;
      if (result.unsupported) {
        _log('info', '手动故障切换：${pin.node.name} 无可用探针路径确认故障，保持手动固定');
        continue;
      }
      if (!evidence) {
        // Directed trigger has no prior evidence: a second
        // consecutive failure is the confirmation.
        result = await _probeManualPin(
          pin.node,
          pin.pool,
          pin.policy,
          candidate: false,
          tcpOnly: tcpOnly,
        );
        if (result.ok || result.unsupported) continue;
      }
      // The pin may have moved while probing (user edit, scene
      // switch): never switch a pin that no longer points at
      // the node that just failed.
      final bool stillPinned = _manualPins()
          .any((p) => p.key == pin.key && p.node.id == pin.node.id);
      if (!stillPinned || !connected) continue;
      final ProxyNode? replacement =
          await _pickManualCandidate(pin.pool, pin.node, pin.policy);
      if (replacement == null) {
        _log(
            'warn',
            '手动故障切换：${pin.node.name} 已确认故障，但「${pin.pool.name}」'
                '暂无可用节点，保持手动固定，未切换');
        continue;
      }
      if (!_manualPins()
          .any((p) => p.key == pin.key && p.node.id == pin.node.id)) {
        continue;
      }
      final String reason = result.failureLabel ?? '未连通';
      final ManualFailoverEvent event = ManualFailoverEvent(
        at: _clock(),
        scope: pin.policy == null ? 'pool' : 'policy',
        poolId: pin.pool.id,
        policyId: pin.policy?.id,
        fromNodeId: pin.node.id,
        fromNodeName: pin.node.name,
        toNodeId: replacement.id,
        toNodeName: replacement.name,
        reason: reason,
      );
      if (pin.policy == null) {
        _setPoolSelector(
          pin.pool.id,
          selectorType: SelectorType.manual,
          selectedNodeId: replacement.id,
          userInitiated: false,
        );
      } else {
        _profile = _profile.copyWith(
          policies: _profile.policies
              .map((FlowPolicy p) => p.id == pin.policy!.id
                  ? p.copyWith(
                      selectorType: SelectorType.manual,
                      selectedNodeId: replacement.id,
                    )
                  : p)
              .toList(),
        );
        notifyListeners();
        _persist();
        _reloadIfRunning();
      }
      _recordManualFailoverEvent(event);
      switched.add(event);
      _log(
          'warn',
          '手动故障切换（$trigger）：${event.describe()}'
              '（「${pin.pool.name}」${pin.policy == null ? '' : ' · 规则「${pin.policy!.name}」'}）');
      notifyListeners();
    }
    return switched;
  }

  /// Enables/disables every policy bound to [poolId] (代理页分组
  /// 开关； the pool itself stays editable while disabled).
  void setPoolPoliciesEnabled(String poolId, bool enabled) {
    final RoutingProfile beforeEdit = _profile;
    _profile = _profile.copyWith(
      policies: _profile.policies
          .map((policy) => policy.poolId == poolId
              ? policy.copyWith(enabled: enabled)
              : policy)
          .toList(),
    );
    if (enabled) {
      _profile = _withRuleSetsEnabled(_profile, <String>{
        for (final FlowPolicy p in _profile.policies)
          if (p.poolId == poolId) ...p.flowClass.ruleSetTags,
      });
    }
    _profile = _markUserEdit(beforeEdit, _profile);
    notifyListeners();
    _persist();
    _reloadIfRunning();
    if (enabled) _backfillRuleSetCache();
  }

  /// External config inputs changed (e.g. node detours stored in
  /// the data layer): hot-reload the kernel when running.
  void notifyExternalConfigChange() => _reloadIfRunning();

  /// Category-level adjustment: toggles every source variant of the
  /// logical category. Sources that had all their sets checked drop
  /// to the partial state (see [sourceSelection]).
  void setRuleSetEnabled(String tag, bool enabled) {
    _profile = _profile.copyWith(
      ruleSets: _profile.ruleSets
          .map((r) => r.logicalTag == tag ? r.copyWith(enabled: enabled) : r)
          .toList(),
    );
    _persist();
    notifyListeners();
    _reloadIfRunning();
    // Newly enabled but uncached: compile would drop it silently.
    if (enabled) _backfillRuleSetCache();
  }

  /// One-tap recommended plan for the current scene (enabled
  /// policies' sets + 「我的推荐」 pins), computed without applying
  /// so the rule-set page can show the diff on the card.
  RecommendedEnablePlan get recommendedRulesetPlan =>
      planRecommendedEnable(_profile);

  /// Enables exactly the recommended sets for the current scene
  /// and disables the rest. Returns a human summary. Newly enabled
  /// sets without a local copy are fetched in the background
  /// (connect also backfills, so a failed fetch is not fatal).
  String enableRecommendedRuleSets() {
    final RecommendedEnablePlan plan = recommendedRulesetPlan;
    if (plan.isNoop) return plan.summary;
    _profile = applyRecommendedEnable(_profile);
    final String message =
        '已按「${plan.sceneName}」启用推荐规则集：启用 ${plan.toEnable.length} 个、'
        '关闭 ${plan.toDisable.length} 个'
        '${plan.missingTags.isEmpty ? '' : '（${plan.missingTags.length} 个被引用但未添加）'}';
    _log('info', message);
    _persist();
    notifyListeners();
    _reloadIfRunning();
    if (plan.toEnable.isNotEmpty) {
      unawaited(updateRuleSets(force: false));
    }
    return message;
  }

  /// Pins/unpins a set (logical tag) into 「我的推荐」: pinned sets
  /// stay enabled under one-tap recommended enablement in every
  /// scene, even when the scene's policies do not reference them.
  void setRuleSetMyRecommended(String tag, bool pinned) {
    _profile = _profile.copyWith(
      ruleSets: _profile.ruleSets
          .map((r) =>
              r.logicalTag == tag ? r.copyWith(myRecommended: pinned) : r)
          .toList(),
    );
    _persist();
    notifyListeners();
  }

  /// Rule-set diff the scene-switch prompt shows before applying
  /// [presetId]: current profile vs the preset as [selectPreset]
  /// would land it (user-added custom sets carry over, so they do
  /// not show as removed). Returns null for an unknown preset.
  /// Pair with [RulesetProfileDiff.describe] for the dialog body.
  ({RulesetProfileDiff diff, RoutingProfile target})? rulesetDiffForPreset(
      String presetId) {
    final RoutingProfile? next = selectablePresetById(presetId);
    if (next == null) return null;
    final Set<String> nextTags = next.ruleSets.map((r) => r.tag).toSet();
    final RoutingProfile target = next.copyWith(
      ruleSets: <RuleSetRef>[
        ...next.ruleSets,
        ..._profile.ruleSets.where((r) =>
            r.sourceId == customSingleSourceId && !nextTags.contains(r.tag)),
      ],
    );
    return (diff: diffRuleSets(_profile, target), target: target);
  }

  /// Templates captured from subscription strategy imports,
  /// shown in the strategy template list next to the presets.
  List<SubscriptionTemplate> get subscriptionTemplates =>
      _app?.subscriptionTemplates ?? const <SubscriptionTemplate>[];

  bool templateSourceDeleted(SubscriptionTemplate template) =>
      _app?.templateSourceDeleted(template) ?? false;

  /// Applies a subscription template snapshot (snapshot kept for
  /// rollback, same as importing a template profile).
  void applySubscriptionTemplate(
    SubscriptionTemplate template, {
    ModifiedRulesChoice modifiedRules = ModifiedRulesChoice.keepAsUser,
    SubscriptionAssetChoice? subscriptionAssets,
  }) {
    importProfile(
      _stampedSubscriptionTemplateProfile(template),
      modifiedRules: modifiedRules,
      subscriptionAssets: subscriptionAssets,
      targetSubscriptionId: template.subscriptionId,
    );
  }

  void deleteSubscriptionTemplate(String templateId) {
    _app?.deleteSubscriptionTemplate(templateId);
    notifyListeners();
  }

  /// User-saved rule templates （规则模板）, newest first.
  List<RoutingProfile> get userScenarios =>
      _app?.userScenarios ?? const <RoutingProfile>[];

  /// The saved user scene the active profile belongs to, if
  /// any. Identity lives in the profile id itself, so it
  /// survives restarts — no page-level draft state.
  RoutingProfile? get activeUserScene {
    for (final RoutingProfile scene in userScenarios) {
      if (scene.id == _profile.id) return scene;
    }
    return null;
  }

  bool get activeIsUserScene => activeUserScene != null;

  /// Canonical scene JSON for dirty checks: runtime-only
  /// fields (rule-set cache paths/stamps, source-library
  /// carry-over, stash bookkeeping) are stripped so a cache
  /// refresh never reads as an unsaved edit.
  static String _sceneCanonicalJson(RoutingProfile profile) {
    final Map<String, dynamic> json =
        Map<String, dynamic>.from(profile.toJson());
    for (final String key in <String>[
      'rulesetSource',
      'enabledRulesetSources',
      'customRulesetSources',
      'customRulesetTemplate',
      'preservedPolicyBindings',
      'preservedFinalPoolId',
      'preservedBuiltinPools',
      'preservedScenePools',
      'preservedSubscriptionPolicies',
      'preservedSubscriptionPools',
    ]) {
      json.remove(key);
    }
    final Object? sets = json['ruleSets'];
    if (sets is List) {
      json['ruleSets'] = <Object?>[
        for (final Object? ref in sets)
          if (ref is Map)
            <String, dynamic>{
              for (final MapEntry<dynamic, dynamic> e in ref.entries)
                if (!<String>{
                  'path',
                  'version',
                  'contentHash',
                  'updatedAt',
                  'sizeBytes',
                  'lastSource',
                  'entryCount',
                  'lastError',
                }.contains(e.key))
                  '${e.key}': e.value,
            }
          else
            ref,
      ];
    }
    return jsonEncode(json);
  }

  /// Whether the active user scene has edits not yet saved
  /// back to its snapshot. Always false for built-in/imported
  /// profiles (copying them is the save path there).
  bool get activeSceneDirty {
    final RoutingProfile? scene = activeUserScene;
    if (scene == null) return false;
    return _sceneCanonicalJson(_profile) != _sceneCanonicalJson(scene);
  }

  String _uniqueSceneName(String base) {
    final Set<String> taken = <String>{
      for (final RoutingProfile s in userScenarios) s.name.trim(),
    };
    if (!taken.contains(base)) return base;
    var i = 2;
    while (taken.contains('$base $i')) {
      i++;
    }
    return '$base $i';
  }

  /// Whether another saved user scene already uses [name].
  /// Built-in template names are deliberately not reserved:
  /// only the copy in Rule Templates must be unambiguous.
  bool userSceneNameTaken(String name, {String? excludeSceneId}) {
    final String trimmed = name.trim();
    if (trimmed.isEmpty) return false;
    return userScenarios.any(
      (RoutingProfile scene) =>
          scene.id != excludeSceneId && scene.name.trim() == trimmed,
    );
  }

  /// Renames a saved user scene. Built-in templates cannot be
  /// renamed through this path. When the scene is active, the
  /// active profile name changes with it, so the strategy hero
  /// and Rule Templates list stay in sync without marking wiring
  /// edits saved or dirty by themselves.
  RoutingProfile? renameUserScene(String sceneId, String name) {
    final AppController? app = _app;
    final String trimmed = name.trim();
    if (app == null || trimmed.isEmpty) return null;
    RoutingProfile? scene;
    for (final RoutingProfile candidate in userScenarios) {
      if (candidate.id == sceneId) scene = candidate;
    }
    if (scene == null || userSceneNameTaken(trimmed, excludeSceneId: sceneId)) {
      return null;
    }
    if (!app.renameUserScenario(sceneId, trimmed)) return null;
    final RoutingProfile renamed = scene.clone().copyWith(name: trimmed);
    if (_profile.id == sceneId) {
      _profile = _profile.copyWith(name: trimmed);
      _persist();
    }
    _log('info', '已重命名规则模板：$trimmed');
    notifyListeners();
    return renamed;
  }

  /// Saves the current wiring as a user scene named [name].
  /// Returns the saved profile (null without the data layer).
  RoutingProfile? saveCurrentAsScenario(String name, {String? existingId}) {
    final AppController? app = _app;
    if (app == null) return null;
    final String trimmed = name.trim();
    if (trimmed.isEmpty ||
        userSceneNameTaken(trimmed, excludeSceneId: existingId)) {
      return null;
    }
    // Saving as a NEW template copies the wiring: the copy
    // is the user's own (source markers stripped). Updating
    // the active template in place keeps classification.
    final RoutingProfile base = existingId == null
        ? stripCopiedSourceMarkers(_profile.clone())
        : _profile.clone();
    final RoutingProfile saved = base.copyWith(
      id: existingId ?? 'user-scene-${DateTime.now().microsecondsSinceEpoch}',
      name: trimmed,
      description: '规则模板',
    );
    app.saveUserScenario(saved);
    if (existingId != null && existingId == _profile.id) {
      _profile = _profile.copyWith(name: trimmed, description: '规则模板');
      _persist();
    }
    _log('info', '已保存规则模板：$trimmed');
    notifyListeners();
    return saved;
  }

  /// Copies the current wiring into a new user scene and
  /// adopts the copy's identity immediately: the active
  /// profile becomes that scene (same wiring, so no kernel
  /// reload), later saves update the same id, and the
  /// identity survives restarts. This is also the explicit
  /// save-as path.
  RoutingProfile? copyCurrentToUserScene({String? name}) {
    final AppController? app = _app;
    if (app == null) return null;
    final String? requestedName =
        (name == null || name.trim().isEmpty) ? null : name.trim();
    // An explicitly entered name is never silently suffixed:
    // duplicates fail so the UI can ask for another name. Only
    // the automatic default gets a unique suffix.
    if (requestedName != null && userSceneNameTaken(requestedName)) {
      return null;
    }
    final String sceneName =
        requestedName ?? _uniqueSceneName('${_profile.name} · 我的版');
    // The copy is the user's own template: live template /
    // subscription markers are stripped on the saved copy
    // and on the active profile adopting its identity. The
    // original template keeps its classification.
    final RoutingProfile stripped = stripCopiedSourceMarkers(_profile.clone());
    final RoutingProfile saved = stripped.copyWith(
      id: 'user-scene-${DateTime.now().microsecondsSinceEpoch}',
      name: sceneName,
      description: '规则模板',
    );
    app.saveUserScenario(saved);
    _profile = stripped.copyWith(
      id: saved.id,
      name: saved.name,
      description: saved.description,
    );
    _persist();
    _log('info', '已复制为规则模板：$sceneName');
    notifyListeners();
    return saved;
  }

  /// Copies a built-in template into a new user scene and
  /// switches to the copy for editing. A different template
  /// goes through [selectPreset] first (user assets merge,
  /// pre-switch snapshot kept for rollback); copying the
  /// active template copies the current wiring as-is,
  /// including in-place edits, without resetting them.
  RoutingProfile? copyPresetToUserScene(String presetId, {String? name}) {
    // Selectable, so 全功能模板 can be copied & edited too.
    final RoutingProfile? preset = selectablePresetById(presetId);
    if (preset == null) return null;
    final String? requestedName =
        (name == null || name.trim().isEmpty) ? null : name.trim();
    // Validate before switching templates: a duplicate name
    // must not leave the user on a different scene.
    if (requestedName != null && userSceneNameTaken(requestedName)) {
      return null;
    }
    if (presetId != _profile.id && !selectPreset(presetId)) return null;
    return copyCurrentToUserScene(name: requestedName);
  }

  /// Explicitly saves active edits back to the active user
  /// scene (same id). No auto-save anywhere.
  RoutingProfile? updateActiveUserScene() {
    final RoutingProfile? scene = activeUserScene;
    if (scene == null) return null;
    return saveCurrentAsScenario(_profile.name, existingId: scene.id);
  }

  /// Abandons unsaved edits, restoring the saved snapshot of
  /// the active user scene.
  bool discardActiveSceneEdits() {
    final RoutingProfile? scene = activeUserScene;
    if (scene == null || !activeSceneDirty) return false;
    _applySceneProfile(
      scene.clone(),
      modifiedRules: ModifiedRulesChoice.discard,
      // Exact snapshot restore, not a template switch: no
      // subscription retain/stash/clear disposition.
      resolveSubscriptionAssets: false,
    );
    return _profile.id == scene.id && !activeSceneDirty;
  }

  /// Applies a saved user scene exactly as saved (no user-asset
  /// merge: the snapshot already contains the pools, policies
  /// and re-applying it
  /// resets later edits; only the rule-set cache / source
  /// library, which are not scene wiring, carry over).
  bool applyUserScenario(
    RoutingProfile scene, {
    ModifiedRulesChoice modifiedRules = ModifiedRulesChoice.keepAsUser,
    SubscriptionAssetChoice? subscriptionAssets,
  }) {
    if (scene.id == _profile.id &&
        jsonEncode(scene.toJson()) == jsonEncode(_profile.toJson()) &&
        !_profile.policies
            .any((FlowPolicy p) => isModifiedTemplateRule(p, _profile))) {
      return false;
    }
    _rememberSubscriptionAssetChoice(subscriptionAssets);
    _applySceneProfile(
      scene.clone(),
      modifiedRules: modifiedRules,
      subscriptionAssets: _resolveSubscriptionChoice(subscriptionAssets),
      targetSubscriptionId: _targetSubscriptionIdOf(scene.id),
    );
    return _profile.id == scene.id;
  }

  void deleteUserScenario(String scenarioId) {
    _app?.deleteUserScenario(scenarioId);
    notifyListeners();
  }

  /// Imports a template profile, keeping a snapshot for
  /// rollback. Default [ModifiedRulesChoice.discard] is the
  /// exact import; keepAsUser merges the current profile's
  /// modified template rules into the imported wiring.
  void importProfile(
    RoutingProfile profile, {
    ModifiedRulesChoice modifiedRules = ModifiedRulesChoice.discard,
    SubscriptionAssetChoice? subscriptionAssets,
    String? targetSubscriptionId,
  }) {
    _rememberSubscriptionAssetChoice(subscriptionAssets);
    final RoutingProfile previous = _profile;
    _takeSwitchSnapshot();
    // Same dedicated-pool migration as applyProfile: every
    // imported pool-bound rule lands on its own cloned pool,
    // legacy per-rule modes fold into the clone, manual pins
    // stay direct pins.
    final RoutingProfile landed = modifiedRules ==
            ModifiedRulesChoice.keepAsUser
        ? _sceneProfileResult(
            profile.clone(),
            modifiedRules: modifiedRules,
            subscriptionAssets: _resolveSubscriptionChoice(subscriptionAssets),
            targetSubscriptionId: targetSubscriptionId,
          )
        : migrateProfileSimpleGroups(profile);
    _profile = modifiedRules == ModifiedRulesChoice.keepAsUser
        ? landed
        : resolveSubscriptionAssetsOnSwitch(
            landed: landed,
            previous: previous,
            choice: _resolveSubscriptionChoice(subscriptionAssets),
            targetSubscriptionId:
                targetSubscriptionId ?? _targetSubscriptionIdOf(profile.id),
          );
    _log('info', '已导入策略模板：${_profile.name}');
    _persist();
    notifyListeners();
    _reloadIfRunning();
  }

  /// Imports nodes bundled in a template export as manual nodes
  /// (subscription linkage stripped: the source subscription does
  /// not exist on this install). Returns how many were imported.
  int importTemplateNodes(List<ProxyNode> nodes) {
    final AppController? app = _app;
    if (app == null) return 0;
    var count = 0;
    for (final ProxyNode node in nodes) {
      app.addManualNode(ProxyNode(
        id: node.id,
        name: node.name,
        protocol: node.protocol,
        server: node.server,
        port: node.port,
        password: node.password,
        uuid: node.uuid,
        method: node.method,
        region: node.region,
        tags: List<String>.of(node.tags),
        options: Map<String, dynamic>.of(node.options),
      ));
      count++;
    }
    if (count > 0) _log('info', '已随模板导入 $count 个节点');
    return count;
  }

  /// Applies an edited profile wholesale (strategy page editors).
  /// Enables rule-sets referenced by [tags] in [profile] (every
  /// source variant). Enabling a policy whose sets stayed disabled
  /// compiled the policy away silently — several edit paths
  /// (diagnosis fix, class editor, undo) bypassed setPolicyEnabled,
  /// which was the only place that kept them in sync.
  RoutingProfile _withRuleSetsEnabled(
    RoutingProfile profile,
    Set<String> tags,
  ) {
    if (tags.isEmpty) return profile;
    return profile.copyWith(
      ruleSets: profile.ruleSets
          .map((RuleSetRef r) => tags.contains(r.logicalTag) && !r.enabled
              ? r.copyWith(enabled: true)
              : r)
          .toList(),
    );
  }

  /// Heals built-in purpose pools an enabled policy references
  /// but the live pool list lacks — the pool was stashed (or
  /// dropped pristine) while a scene that does not preset it was
  /// active, and enabling its policy （隐私里开游戏）
  /// must bring the pool back with it, stashed definition first.
  /// Disabled policies do not heal their pool: it stays out of
  /// the list until the policy is actually on.
  RoutingProfile _withBuiltinPoolsHealed(RoutingProfile profile) {
    final Set<String> liveIds =
        profile.pools.map((ExitPool pool) => pool.id).toSet();
    final List<ExitPool> healed = <ExitPool>[];
    // A live pool's front hop pool heals with it: the front
    // chain dials through it wherever the pool is used.
    final Set<String> frontPoolIds = expandFrontPoolReferences(
      profile.pools.map((ExitPool pool) => pool.id).toSet(),
      <ExitPool>[
        ...profile.pools,
        ...profile.preservedBuiltinPools.values,
        ...profile.preservedScenePools.values,
      ],
    );
    for (final FlowPolicy policy in profile.policies) {
      if (!policy.enabled) continue;
      for (final String? poolId in <String?>[
        policy.poolId,
        ...policy.hopPoolIds,
        policy.fallbackPoolId,
        ...frontPoolIds,
      ]) {
        if (poolId == null || liveIds.contains(poolId)) {
          continue;
        }
        // Built-in templates heal from their stash / fresh
        // definition; a scene-stashed dedicated pool heals
        // back as the same pool.
        final ExitPool? pool = profile.preservedScenePools[poolId] ??
            (isBuiltinPoolId(poolId)
                ? profile.preservedBuiltinPools[poolId] ??
                    builtinPoolById(poolId)
                : null);
        if (pool != null && liveIds.add(poolId)) healed.add(pool);
      }
    }
    if (healed.isEmpty) return profile;
    return profile.copyWith(
      pools: <ExitPool>[...profile.pools, ...healed],
      preservedBuiltinPools: <String, ExitPool>{
        for (final MapEntry<String, ExitPool> e
            in profile.preservedBuiltinPools.entries)
          if (!liveIds.contains(e.key)) e.key: e.value,
      },
      preservedScenePools: <String, ExitPool>{
        for (final MapEntry<String, ExitPool> e
            in profile.preservedScenePools.entries)
          if (!liveIds.contains(e.key)) e.key: e.value,
      },
    );
  }

  /// Moves user per-app policies that were created behind the
  /// broad category policies (where they could never match) up
  /// to the new-policy slot. See [healMisplacedAppPolicies].
  RoutingProfile _healAppPolicies(RoutingProfile profile) {
    final List<FlowPolicy> healed = healMisplacedAppPolicies(profile.policies);
    return identical(healed, profile.policies)
        ? profile
        : profile.copyWith(policies: healed);
  }

  void applyProfile(RoutingProfile inputProfile) {
    // A profile arriving from an editor save, import, backup or
    // an older build may bind rules to template / shared pools
    // or carry legacy per-rule selectors. Migrate first: every
    // pool-bound rule is rebound to its own dedicated clone
    // (legacy mode folded in), manual pins stay direct pins, so
    // the exit each rule had is the exit it keeps and no save
    // can re-share a pool between rules. Idempotent (see
    // models); a rule already on its dedicated pool is
    // untouched, so routine saves clone nothing.
    final RoutingProfile profile = migrateProfileSimpleGroups(inputProfile);
    // 池 id/名唯一、内置池不带订阅来源：落盘前硬校验，
    // 重复身份直接拒绝而不是静默覆盖（问题3防再发）。
    assertPoolIdentitiesValid(profile.pools, context: '应用策略被拒绝');
    // Policies that just became enabled (or gained rule-set tags)
    // pull their sets on with them; a set the user deliberately
    // disabled under an already-enabled policy stays disabled.
    final Map<String, FlowPolicy> oldById = <String, FlowPolicy>{
      for (final FlowPolicy p in _profile.policies) p.id: p,
    };
    final Set<String> pullOn = <String>{};
    for (final FlowPolicy p in profile.policies) {
      if (!p.enabled) continue;
      final FlowPolicy? old = oldById[p.id];
      if (old == null || !old.enabled) {
        pullOn.addAll(p.flowClass.ruleSetTags);
      } else {
        pullOn.addAll(p.flowClass.ruleSetTags
            .where((String t) => !old.flowClass.ruleSetTags.contains(t)));
      }
    }
    final RoutingProfile oldProfile = _profile;
    final RoutingProfile healedProfile =
        _withBuiltinPoolsHealed(_withRuleSetsEnabled(profile, pullOn));
    // Only a manual pool pin moved (structure unchanged):
    // live-switch the pool group instead of reloading. Any
    // other difference (incl. direct-pin edits) reloads. The
    // plan is computed before source marking, whose flag
    // changes are not structural.
    final Map<String, String>? liveTargets = pullOn.isEmpty
        ? _manualLiveSwitchPlan(oldProfile, healedProfile)
        : null;
    // A different profile id is a wholesale replacement
    // (import / backup / template), not an edit of the current
    // wiring: its marking stands as arrived, no diff.
    final RoutingProfile newProfile = healedProfile.id == oldProfile.id
        ? _markUserEdit(oldProfile, healedProfile)
        : healedProfile;
    _profile = newProfile;
    // A user edit that moves a manual pin clears its fault
    // explanation; unrelated edits keep it.
    final Map<String, ExitPool> oldPools = <String, ExitPool>{
      for (final ExitPool p in oldProfile.pools) p.id: p,
    };
    final Map<String, FlowPolicy> oldPolicies = <String, FlowPolicy>{
      for (final FlowPolicy p in oldProfile.policies) p.id: p,
    };
    _clearManualFailoverEvents(
      poolIds: <String>{
        for (final ExitPool p in _profile.pools)
          if (oldPools[p.id] case final ExitPool old)
            if (old.selectorType != p.selectorType ||
                old.selectedNodeId != p.selectedNodeId)
              p.id,
      },
      policyIds: <String>{
        for (final FlowPolicy p in _profile.policies)
          if (oldPolicies[p.id] case final FlowPolicy old)
            if (old.selectorType != p.selectorType ||
                old.selectedNodeId != p.selectedNodeId ||
                old.poolId != p.poolId)
              p.id,
      },
    );
    _persist();
    notifyListeners();
    if (liveTargets == null) {
      _reloadIfRunning();
    } else {
      _runLiveSwitch(liveTargets,
          stillCurrent: () => identical(_profile, newProfile));
    }
    if (pullOn.isNotEmpty) _backfillRuleSetCache();
  }

  /// Every pool whose name/id stays reserved, live or stashed:
  /// naming a new / renamed pool must not collide with a pool
  /// a scene switch later restores.
  List<ExitPool> get _poolsForNaming => <ExitPool>[
        ..._profile.pools,
        ..._profile.preservedBuiltinPools.values,
        ..._profile.preservedScenePools.values,
      ];

  /// Retention references for pool edits: live bindings /
  /// fallback / hops / final exit (retained final included,
  /// finalDirect or not) plus every stashed reference. A pool
  /// named here is never dropped, overwritten in place or
  /// deleted by an unrelated edit.
  Set<String> get _retentionReferencedPoolIds => _profile.allReferencedPoolIds;

  /// Drops stale stash copies of [poolIds] that now live in
  /// the live list (or were just removed from it): one id
  /// never carries two definitions.
  RoutingProfile _withoutStashCopies(
    RoutingProfile profile,
    Set<String> poolIds,
  ) {
    if (poolIds.isEmpty) return profile;
    return profile.copyWith(
      preservedBuiltinPools: <String, ExitPool>{
        for (final MapEntry<String, ExitPool> e
            in profile.preservedBuiltinPools.entries)
          if (!poolIds.contains(e.key)) e.key: e.value,
      },
      preservedScenePools: <String, ExitPool>{
        for (final MapEntry<String, ExitPool> e
            in profile.preservedScenePools.entries)
          if (!poolIds.contains(e.key)) e.key: e.value,
      },
    );
  }

  /// Edit one policy's target. Exactly two target kinds, and
  /// neither ever shares state with another rule:
  /// - bind a pool: pass [poolId]. Binding the rule's own
  ///   dedicated pool binds it as-is (the editor edited it in
  ///   place — same id, mode/member/pin edits never add a
  ///   pool); binding any other pool — a template the user
  ///   just picked, or another rule's dedicated pool — clones
  ///   it into this rule's dedicated pool first (see
  ///   [clonePoolForRule]: full member口径 / mode / pin /
  ///   per-pool probe URL copy, no subscription source marker),
  ///   overwriting the definition of a dedicated pool the rule
  ///   already owns in place (same id/name) instead of adding
  ///   one and orphaning the old. The picked pool and its
  ///   rules never move.
  /// - direct single node: pass [selectedNodeId]. The rule
  ///   routes straight to that node, no pool is created, and
  ///   [FlowPolicy.poolId] keeps pointing at its dedicated
  ///   pool, so switching back rebinds the same pool instead
  ///   of cloning. [poolId] alongside a pin only seeds that
  ///   retained reference when the rule has none yet.
  /// [clearSelectedNodeId] alone switches a direct pin back
  /// to a pool mode: the retained dedicated pool rebinds
  /// as-is; a retained template pool clones once into the
  /// dedicated pool. Renaming the rule ([name]) renames its
  /// dedicated pool to match (numeric suffix past collisions,
  /// never a prompt). Changing the exit attribute away from
  /// the dedicated pool — a true-shared binding, a bare
  /// [clearPoolId], or a non-route [action] — auto-cleans the
  /// old dedicated pool unless the default exit or other
  /// wiring still references it. Mode is never stored on the
  /// rule: edit the dedicated pool ([setPoolSelector] /
  /// [upsertPool]),
  /// whose pin survives mode switches.
  void updatePolicy(
    String policyId, {
    String? name,
    String? poolId,
    bool clearPoolId = false,
    String? selectedNodeId,
    bool clearSelectedNodeId = false,
    FlowAction? action,
    int? priority,
    List<String>? ruleSetTags,
    bool? sharedExit,
  }) {
    final FlowPolicy? existing =
        _profile.policies.where((p) => p.id == policyId).firstOrNull;
    if (existing == null) return;
    final RoutingProfile beforeEdit = _profile;
    FlowPolicy out = existing.copyWith(
      name: name,
      action: action,
      priority: priority,
      flowClass: ruleSetTags == null
          ? null
          : existing.flowClass.copyWith(ruleSetTags: ruleSetTags),
    );
    List<ExitPool> pools = _profile.pools;
    final Set<String> stashCopyIdsToDrop = <String>{};
    List<ExitPool> namingPools() => <ExitPool>[
          ...pools,
          ..._profile.preservedBuiltinPools.values,
          ..._profile.preservedScenePools.values,
        ];
    if (selectedNodeId != null && !clearSelectedNodeId) {
      // Single node hard-retains its pool reference: switching
      // to a pin never drops the dedicated pool it can switch
      // back to, clearPoolId notwithstanding. A poolId seed
      // only fills a missing reference and only when it names
      // a pool that actually exists, live or stashed.
      final String? retained = existing.poolId ??
          (poolId != null && _profile.poolOrPreservedById(poolId) != null
              ? poolId
              : null);
      out = out.copyWith(
        poolId: retained,
        clearPoolId: retained == null,
        selectorType: SelectorType.manual,
        selectedNodeId: selectedNodeId,
        sharedExit: false,
      );
    } else if (poolId != null || clearSelectedNodeId) {
      final String? wanted = clearPoolId ? null : (poolId ?? existing.poolId);
      // A stashed preset template is a clone source, never a
      // binding target: resolve through the stash too, or
      // picking a template pool would bind the rule straight
      // to the (non-live) template id instead of cloning it
      // into the rule's dedicated pool.
      final ExitPool? template = _profile.poolOrPreservedById(wanted);
      String? bound = wanted;
      if (sharedExit == true && template != null && !template.isDedicatedPool) {
        bound = template.id;
        if (_profile.isPreservedTemplatePool(template.id)) {
          pools = <ExitPool>[...pools, template];
          stashCopyIdsToDrop.add(template.id);
        }
        // Drop this rule's old dedicated pool only if nothing
        // else references it — other rules, fallback / hops,
        // the final exit, or stashed wiring included.
        final Set<String> refs = <String>{
          if (_profile.finalPoolId != null) _profile.finalPoolId!,
          ..._profile.preservedReferencedPoolIds,
          for (final FlowPolicy p in _profile.policies)
            if (p.id != policyId)
              ...<String?>[
                p.poolId,
                p.fallbackPoolId,
                ...p.hopPoolIds,
              ].whereType<String>(),
          for (final FlowPolicy p in _profile.policies)
            ...<String?>[p.fallbackPoolId, ...p.hopPoolIds].whereType<String>(),
          // A pool another pool dials through as its front hop
          // is referenced wiring, not residue.
          for (final ExitPool pool in _profile.pools)
            ...pool.referencedHopPoolIds,
        };
        final List<ExitPool> kept = <ExitPool>[];
        for (final ExitPool candidate in pools) {
          if (isDedicatedPoolForRule(candidate, policyId) &&
              !refs.contains(candidate.id)) {
            stashCopyIdsToDrop.add(candidate.id);
          } else {
            kept.add(candidate);
          }
        }
        pools = kept;
      } else if (template == null && clearSelectedNodeId && !clearPoolId) {
        // Single node with no retained pool -> new dedicated,
        // all nodes auto. No template clone.
        final Set<String> takenIds = <String>{
          for (final ExitPool pool in namingPools()) pool.id,
        };
        String newId = 'pool-${DateTime.now().millisecondsSinceEpoch}';
        int idSuffix = 2;
        while (!takenIds.add(newId)) {
          newId = 'pool-${DateTime.now().millisecondsSinceEpoch}-${idSuffix++}';
        }
        final ExitPool clone = ExitPool(
          id: newId,
          name: uniqueDedicatedPoolName(out.name, namingPools()),
          includeAll: true,
          selectorType: SelectorType.auto,
          originRuleId: policyId,
          generatedByRule: true,
        );
        pools = <ExitPool>[...pools, clone];
        bound = clone.id;
      } else if (template != null &&
          !isDedicatedPoolForRule(template, policyId)) {
        ExitPool clone = clonePoolForRule(
          template: template,
          ruleId: policyId,
          ruleName: out.name,
          existingPools: namingPools(),
          sourceTemplateId: existing.sourceTemplateId,
          sourceModified: existing.sourceModified,
        );
        // Overwriting the rule's old dedicated pool in place
        // must not move any other reference to it: another
        // rule's binding / retained pin, fallback / hops, the
        // final exit, or stashed wiring. The rule's own
        // current binding is the pool being overwritten, not
        // a blocker. Referenced old pools stay (inactive) and
        // the clone lands fresh instead.
        final Set<String> otherReferences = <String>{
          if (_profile.finalPoolId != null) _profile.finalPoolId!,
          ..._profile.preservedReferencedPoolIds,
          for (final FlowPolicy p in _profile.policies)
            if (p.id != policyId)
              ...<String?>[
                p.poolId,
                p.fallbackPoolId,
                ...p.hopPoolIds,
              ].whereType<String>(),
          for (final FlowPolicy p in _profile.policies)
            ...<String?>[p.fallbackPoolId, ...p.hopPoolIds].whereType<String>(),
          // A pool another pool dials through as its front hop
          // is referenced wiring, not residue.
          for (final ExitPool pool in _profile.pools)
            ...pool.referencedHopPoolIds,
        };
        final ExitPool? existingDedicated = pools
            .where((ExitPool candidate) =>
                isDedicatedPoolForRule(candidate, policyId) &&
                candidate.id != template.id &&
                !otherReferences.contains(candidate.id))
            .firstOrNull;
        if (existingDedicated != null) {
          clone = clone
              .copyWithIdentity(
                id: existingDedicated.id,
                name: existingDedicated.customName
                    ? existingDedicated.name
                    : uniqueDedicatedPoolName(out.name, namingPools(),
                        excludePoolId: existingDedicated.id),
              )
              .copyWith(customName: existingDedicated.customName);
          stashCopyIdsToDrop.add(existingDedicated.id);
          pools = pools
              .map((ExitPool candidate) =>
                  candidate.id == existingDedicated.id ? clone : candidate)
              .toList();
        } else {
          pools = <ExitPool>[...pools, clone];
        }
        bound = clone.id;
      }
      // Hard guarantee: sharedExit follows the pool actually
      // bound, never the caller's flag alone. Binding a
      // dedicated pool (own, or cloned from another rule's)
      // always clears it; only truly sharing a non-dedicated
      // pool keeps it. A dangling binding clears it too.
      final ExitPool? boundPool = clearPoolId
          ? null
          : pools.where((ExitPool p) => p.id == bound).firstOrNull ??
              (template != null && template.id == bound ? template : null);
      out = out.copyWith(
        poolId: bound,
        clearPoolId: clearPoolId,
        selectorType: SelectorType.auto,
        clearSelectedNodeId: true,
        sharedExit: (sharedExit ?? existing.sharedExit) &&
            boundPool != null &&
            !boundPool.isDedicatedPool,
      );
    } else if (clearPoolId) {
      out = out.copyWith(clearPoolId: true, sharedExit: false);
    }
    if (name != null && name != existing.name) {
      // The dedicated pool is named after its rule: sync the
      // rename onto it (suffix past collisions, no prompt).
      final ExitPool? dedicated = pools
          .where((ExitPool candidate) =>
              candidate.id == out.poolId &&
              isDedicatedPoolForRule(candidate, policyId))
          .firstOrNull;
      if (dedicated != null && !dedicated.customName) {
        final String poolName = uniqueDedicatedPoolName(out.name, namingPools(),
            excludePoolId: dedicated.id);
        if (poolName != dedicated.name) {
          pools = pools
              .map((ExitPool candidate) => candidate.id == dedicated.id
                  ? candidate.copyWithIdentity(name: poolName)
                  : candidate)
              .toList();
        }
      }
    }
    // Exit-attribute change leaves no residue: switching the
    // disposition away from route （直连 / 拦截 / DNS） drops the
    // whole exit wiring (binding, pin, chain, fallback) with
    // it, and the old dedicated pool is auto-cleaned below —
    // kept only when the default exit or other wiring still
    // references it (see pruneDedicatedPoolResidue). A bare
    // clearPoolId likewise abandons the dedicated pool. A
    // direct pin alone is not an attribute change here (node
    // pickers pin within the current exit), so its retained
    // pool reference above stands.
    final bool nonRoute = action != null && action.type != FlowActionType.route;
    final bool abandonExit =
        nonRoute || (clearPoolId && selectedNodeId == null);
    if (nonRoute) {
      out = out.copyWith(
        clearPoolId: true,
        selectorType: SelectorType.auto,
        clearSelectedNodeId: true,
        sharedExit: false,
        chainHops: const <ChainHop>[],
        clearFallback: true,
      );
    }
    // Final invariant sweep for the edited rule, whatever
    // branch ran (rename-only, action change, clearPoolId):
    // sharedExit survives only on a route, non-pin rule bound
    // to an existing non-dedicated pool.
    if (out.sharedExit) {
      final ExitPool? boundPool =
          pools.where((ExitPool p) => p.id == out.poolId).firstOrNull ??
              _profile.poolOrPreservedById(out.poolId);
      if (out.hasDirectPin ||
          out.action.type != FlowActionType.route ||
          boundPool == null ||
          boundPool.isDedicatedPool) {
        out = out.copyWith(sharedExit: false);
      }
    }
    _profile = _withoutStashCopies(
      _profile.copyWith(
        pools: pools,
        policies:
            _profile.policies.map((p) => p.id == policyId ? out : p).toList(),
      ),
      stashCopyIdsToDrop,
    );
    if (abandonExit || out.sharedExit) {
      // True-shared binding and abandoned exits auto-clean
      // the rule's old dedicated pool(s); a pool the default
      // exit / fallback / hops / another rule / stashed
      // wiring still references is kept, never dangled.
      _profile =
          pruneDedicatedPoolResidue(_profile, policyId, keepPoolId: out.poolId);
    }
    if (ruleSetTags != null) {
      _profile = _withRuleSetsEnabled(_profile, ruleSetTags.toSet());
    }
    _profile = _markUserEdit(beforeEdit, _withBuiltinPoolsHealed(_profile))
        .prunePoolsBecameUnused(beforeEdit);
    _persist();
    notifyListeners();
    _reloadIfRunning();
    if (ruleSetTags != null) _backfillRuleSetCache();
  }

  /// Convert a dedicated pool to a shared exit: same pool id and
  /// definition, ownership markers cleared so other rules may
  /// bind it explicitly as shared. Route rules bound to it
  /// become truly shared; a direct-pin / direct/block rule
  /// merely retaining the reference keeps sharedExit=false.
  /// Returns false for missing / already shared pools, and
  /// never reports success unless the converted profile
  /// actually satisfies the invariant (source marking must
  /// not resurrect the ownership markers on an orphan /
  /// rebound / pin-retained pool).
  bool convertPoolToShared(String poolId) {
    final ExitPool? pool = _profile.poolById(poolId);
    if (pool == null || !pool.isDedicatedPool) return false;
    final RoutingProfile before = _profile;
    RoutingProfile enforce(RoutingProfile profile) => _withoutStashCopies(
          profile.copyWith(
            pools: profile.pools
                .map((ExitPool p) => p.id == poolId
                    ? p.copyWith(
                        clearOriginRuleId: true,
                        generatedByRule: false,
                        clearSourceTemplateId: true,
                      )
                    : p)
                .toList(),
            policies: profile.policies
                .map((FlowPolicy p) => p.poolId == poolId
                    ? p.copyWith(
                        sharedExit: !p.hasDirectPin &&
                            p.action.type == FlowActionType.route)
                    : p)
                .toList(),
          ),
          <String>{poolId},
        );
    final RoutingProfile candidate =
        enforce(_markUserEdit(before, enforce(_profile)));
    final ExitPool? converted = candidate.poolById(poolId);
    final bool ok = converted != null &&
        !converted.isDedicatedPool &&
        candidate.policies.where((FlowPolicy p) => p.poolId == poolId).every(
            (FlowPolicy p) =>
                p.sharedExit ==
                (!p.hasDirectPin && p.action.type == FlowActionType.route));
    if (!ok) return false;
    _profile = candidate;
    _persist();
    notifyListeners();
    _reloadIfRunning();
    return true;
  }

  /// Detach ONE rule from the shared pool it currently exits
  /// through — the per-rule replacement for converting a whole
  /// shared pool to dedicated (see [convertPoolToDedicated],
  /// disabled). Only [policyId] moves; the shared pool itself
  /// (id, name, members, mode, pin, markers) and every other
  /// rule bound to it — plus final / fallback / hop references
  /// to it — stay exactly as they were, so detaching one rule
  /// can never move another rule's exit.
  ///
  /// Two shapes, mirroring the two exit kinds:
  /// - pool (default): the rule gets its own dedicated pool
  ///   cloned from the shared pool via [clonePoolForRule] —
  ///   full member口径 (explicit members, includeAll, region /
  ///   source / protocol / name筛选， exclusions, chain hops,
  ///   DIRECT / REJECT membership), selector mode, manual pin
  ///   and per-pool probe URL all copy, so the exit definition
  ///   does not change at detach time. Afterwards the clone is
  ///   the rule's dedicated pool and is edited in place
  ///   ([upsertPool] / [setPoolSelector]) like any other:
  ///   editing its members or mode moves only this rule, never
  ///   the shared pool or the rules still sharing it. An old
  ///   dedicated pool of this rule that nothing else references
  ///   is overwritten in place (same id, custom name kept)
  ///   instead of leaving an orphan beside the clone; a
  ///   referenced one stays untouched and the clone is fresh.
  /// - single node ([singleNodeId] given): the rule becomes a
  ///   direct single-node pin on that node. The same dedicated
  ///   clone is still made and kept as the rule's retained
  ///   [FlowPolicy.poolId] (inactive while pinned: not shown,
  ///   not probed), so the rule no longer references the shared
  ///   pool at all and switching back to a pool mode rebinds
  ///   its own editable copy instead of rejoining the shared
  ///   pool. The node id is taken as given (existence is not
  ///   checked, same as a pin saved through [updatePolicy]);
  ///   a blank id is refused.
  ///
  /// Returns false — without touching the profile — when the
  /// rule does not exist, is not a route rule, already carries
  /// a direct pin, or is not bound to a live non-dedicated
  /// (shared) pool; success is verified against the detached
  /// profile (clone ownership, shared pool byte-identical,
  /// other rules unmoved) before it is persisted.
  bool detachPolicyFromSharedPool(
    String policyId, {
    String? singleNodeId,
  }) {
    final FlowPolicy? policy =
        _profile.policies.where((FlowPolicy p) => p.id == policyId).firstOrNull;
    if (policy == null ||
        policy.hasDirectPin ||
        policy.action.type != FlowActionType.route) {
      return false;
    }
    if (singleNodeId != null && singleNodeId.trim().isEmpty) return false;
    final ExitPool? shared = _profile.poolById(policy.poolId);
    if (shared == null || shared.isDedicatedPool) return false;
    final RoutingProfile before = _profile;
    final Set<String> retentionRefs = _retentionReferencedPoolIds;
    ExitPool clone = clonePoolForRule(
      template: shared,
      ruleId: policyId,
      ruleName: policy.name,
      existingPools: _poolsForNaming,
      sourceTemplateId: policy.sourceTemplateId,
      sourceModified: policy.sourceModified,
    );
    final Set<String> stashCopyIdsToDrop = <String>{};
    final ExitPool? existingDedicated = _profile.pools
        .where((ExitPool candidate) =>
            isDedicatedPoolForRule(candidate, policyId) &&
            candidate.id != shared.id &&
            !retentionRefs.contains(candidate.id))
        .firstOrNull;
    final List<ExitPool> pools;
    if (existingDedicated != null) {
      clone = clone
          .copyWithIdentity(
            id: existingDedicated.id,
            name: existingDedicated.customName
                ? existingDedicated.name
                : uniqueDedicatedPoolName(policy.name, _poolsForNaming,
                    excludePoolId: existingDedicated.id),
          )
          .copyWith(customName: existingDedicated.customName);
      stashCopyIdsToDrop.add(existingDedicated.id);
      pools = _profile.pools
          .map((ExitPool candidate) =>
              candidate.id == existingDedicated.id ? clone : candidate)
          .toList();
    } else {
      pools = <ExitPool>[..._profile.pools, clone];
    }
    final FlowPolicy detached = singleNodeId == null
        ? policy.copyWith(
            poolId: clone.id,
            selectorType: SelectorType.auto,
            clearSelectedNodeId: true,
            sharedExit: false,
          )
        : policy.copyWith(
            poolId: clone.id,
            selectorType: SelectorType.manual,
            selectedNodeId: singleNodeId,
            sharedExit: false,
          );
    final RoutingProfile candidate = _withoutStashCopies(
      _markUserEdit(
        before,
        _profile.copyWith(
          pools: pools,
          policies: _profile.policies
              .map((FlowPolicy p) => p.id == policyId ? detached : p)
              .toList(),
        ),
      ),
      stashCopyIdsToDrop,
    );
    // Peeling the last referencing rule deletes the original
    // shared pool (clone already copied members/mode); while
    // other references remain it stays byte-identical. The
    // fallback pool is exempt and always stays.
    final RoutingProfile pruned = candidate.prunePoolsBecameUnused(before);
    final FlowPolicy? saved =
        pruned.policies.where((FlowPolicy p) => p.id == policyId).firstOrNull;
    final ExitPool? savedClone = pruned.poolById(clone.id);
    final ExitPool? savedShared = pruned.poolById(shared.id);
    final bool sharedGoneAsUnused = savedShared == null &&
        shared.id != kReservedFallbackPoolId &&
        candidate.poolReferenceCount(shared.id) == 0;
    final bool ok = saved != null &&
        saved.poolId == clone.id &&
        !saved.sharedExit &&
        (singleNodeId == null
            ? !saved.hasDirectPin
            : saved.directNodeId == singleNodeId) &&
        savedClone != null &&
        isDedicatedPoolForRule(savedClone, policyId) &&
        savedClone.originPoolId == shared.id &&
        (sharedGoneAsUnused ||
            (savedShared != null &&
                !savedShared.isDedicatedPool &&
                jsonEncode(savedShared.toJson()) ==
                    jsonEncode(shared.toJson()))) &&
        pruned.policies.every((FlowPolicy p) {
          if (p.id == policyId) return true;
          final FlowPolicy? old =
              before.policies.where((FlowPolicy o) => o.id == p.id).firstOrNull;
          return old != null &&
              p.poolId == old.poolId &&
              p.sharedExit == old.sharedExit &&
              p.directNodeId == old.directNodeId;
        });
    if (!ok) return false;
    _profile = pruned;
    _persist();
    notifyListeners();
    _reloadIfRunning();
    return true;
  }

  /// DISABLED: converting a whole shared pool into one rule's
  /// dedicated pool (rebinding every other rule onto clones)
  /// is no longer supported — it moved exits the user did not
  /// point at. Detach rules one at a time instead with
  /// [detachPolicyFromSharedPool], which leaves the shared
  /// pool and its remaining rules untouched. The signature is
  /// kept so existing callers still compile; it always
  /// returns false and never touches the profile.
  bool convertPoolToDedicated(String poolId, String keepPolicyId) => false;

  /// Rename a dedicated exit without renaming its rule.
  /// The new name must be free across live pools, stashed
  /// pools (a scene switch restores those names live) and
  /// the reserved built-in names; any collision returns
  /// false without saving. Success is verified against the
  /// saved profile, never assumed from the upsert call.
  bool renameDedicatedPool(String poolId, String name) {
    final ExitPool? pool = _profile.poolById(poolId);
    final String trimmed = name.trim();
    if (pool == null || !pool.isDedicatedPool || trimmed.isEmpty) return false;
    final String wanted = normalizedPoolName(trimmed);
    final bool taken = _poolsForNaming.any((ExitPool p) =>
            p.id != poolId && normalizedPoolName(p.name) == wanted) ||
        kReservedBuiltinPoolNames.entries.any(
            (MapEntry<String, String> reserved) =>
                reserved.key != poolId &&
                normalizedPoolName(reserved.value) == wanted);
    if (taken) return false;
    upsertPool(pool.copyWith(name: trimmed, customName: true));
    final ExitPool? saved = _profile.poolById(poolId);
    return saved != null && saved.name == trimmed && saved.customName;
  }

  /// Deletes a rule and its dedicated pool (kept only when
  /// something else still references it — final exit, another
  /// rule's fallback / hop, a stashed scene binding).
  void deletePolicy(String policyId) {
    final RoutingProfile before = _profile;
    _profile = removePolicyWithDedicatedPool(_profile, policyId)
        .prunePoolsBecameUnused(before);
    _persist();
    notifyListeners();
    _reloadIfRunning();
  }

  /// Duplicates a rule right after itself, cloning its
  /// dedicated pool for the copy so the two never share pool
  /// state. Returns the copy, or null when the rule is gone.
  FlowPolicy? duplicatePolicy(String policyId) {
    final String newId = 'pol-${DateTime.now().millisecondsSinceEpoch}';
    final ({RoutingProfile profile, FlowPolicy policy})? result =
        duplicatePolicyWithDedicatedPool(_profile, policyId,
            newPolicyId: newId);
    if (result == null) return null;
    _profile = _withRuleSetsEnabled(
      result.profile,
      result.policy.flowClass.ruleSetTags.toSet(),
    );
    _persist();
    notifyListeners();
    _reloadIfRunning();
    return result.policy;
  }

  /// Creates a route policy from a new flow class, bound to the
  /// default pool; inserted before the catch-all.
  void addClassPolicy(String name, List<String> domainSuffixes) {
    addFlowClassPolicy(FlowClass(
      id: 'class-${DateTime.now().millisecondsSinceEpoch}',
      name: name,
      domainSuffixes: domainSuffixes,
    ));
  }

  void addFlowClassPolicy(FlowClass flowClass) {
    final String id = 'pol-${DateTime.now().millisecondsSinceEpoch}';
    // New dedicated exit: all nodes, auto mode. No template clone.
    final ExitPool pool = ExitPool(
      id: 'pool-${DateTime.now().millisecondsSinceEpoch}',
      name: uniqueDedicatedPoolName(flowClass.name, _poolsForNaming),
      includeAll: true,
      selectorType: SelectorType.auto,
      originRuleId: id,
      generatedByRule: true,
    );
    final policy = FlowPolicy(
      id: id,
      name: flowClass.name,
      flowClass: flowClass,
      poolId: pool.id,
    );
    final List<FlowPolicy> policies = List<FlowPolicy>.of(_profile.policies);
    // Specific user rules go before the broad category policies,
    // and priorities are renumbered to list order: appending at
    // the end with priority 0 left per-app rules shadowed by
    // CN-direct / category rules (or sorted last entirely).
    policies.insert(newPolicyInsertionIndex(policies), policy);
    final List<FlowPolicy> ordered = renumberPolicyPriorities(policies);
    _profile = _withRuleSetsEnabled(
      _profile.copyWith(
        policies: ordered,
        pools: <ExitPool>[..._profile.pools, pool],
      ),
      flowClass.ruleSetTags.toSet(),
    );
    _persist();
    notifyListeners();
    _reloadIfRunning();
    _backfillRuleSetCache();
  }

  void updateFlowClass(
    String policyId, {
    String? name,
    List<String>? domainSuffixes,
    FlowClass? flowClass,
    bool enablePolicy = false,
  }) {
    final RoutingProfile beforeEdit = _profile;
    _profile = _profile.copyWith(
      policies: _profile.policies.map((p) {
        if (p.id != policyId) return p;
        final FlowClass old = p.flowClass;
        return p.copyWith(
          enabled: enablePolicy ? true : null,
          flowClass: flowClass ??
              old.copyWith(name: name, domainSuffixes: domainSuffixes),
        );
      }).toList(),
    );
    if (enablePolicy) {
      // Saving-and-enabling a user per-app policy that sat behind
      // the broad category rules must also heal its position,
      // or it is enabled yet still shadowed.
      _profile = _profile.copyWith(
          policies: healMisplacedAppPolicies(_profile.policies));
    }
    if (flowClass != null) {
      _profile = _withRuleSetsEnabled(_profile, flowClass.ruleSetTags.toSet());
    }
    _profile = _markUserEdit(beforeEdit, _profile);
    _persist();
    notifyListeners();
    _reloadIfRunning();
    if (flowClass != null) _backfillRuleSetCache();
  }

  void reorderPolicies(List<String> orderedIds) {
    final byId = <String, FlowPolicy>{
      for (final FlowPolicy p in _profile.policies) p.id: p,
    };
    final reordered = <FlowPolicy>[
      for (final String id in orderedIds)
        if (byId[id] != null) byId[id]!,
      for (final FlowPolicy p in _profile.policies)
        if (!orderedIds.contains(p.id)) p,
    ];
    _profile = _profile.copyWith(policies: reordered);
    _persist();
    notifyListeners();
    _reloadIfRunning();
  }

  /// Insert or replace a pool definition in place: membership,
  /// mode and pin are the pool's own state. Editing a rule's
  /// dedicated pool moves only that rule; editing a template
  /// pool moves only final / fallback / hop uses and future
  /// clones. Rule fields are never rewritten; direct-pin rules
  /// keep their node.
  ///
  /// A stashed preset template edited through here stays in
  /// the stash — an edit must not resurrect it into the live
  /// list beside its exclusive clones. It becomes live only
  /// when live wiring actually references it (a rule binding /
  /// fallback / hop, or being set as the default exit, which
  /// materialises it through applyProfile); if such a
  /// reference already exists while the definition sits in
  /// the stash, the upsert heals it live.
  void upsertPool(ExitPool pool) {
    assertPoolUpsertValid(_profile.pools, pool);
    final RoutingProfile beforeEdit = _profile;
    final bool liveReferenced = _profile.policies.any((FlowPolicy p) =>
            p.poolId == pool.id ||
            p.fallbackPoolId == pool.id ||
            p.hopPoolIds.contains(pool.id)) ||
        _profile.pools.any((ExitPool other) =>
            other.id != pool.id &&
            other.referencedHopPoolIds.contains(pool.id)) ||
        (!_profile.finalDirect && _profile.finalPoolId == pool.id);
    if (_profile.isPreservedScenePool(pool.id) && !liveReferenced) {
      // A stashed dedicated pool edited in place stays stashed
      // (not shown, not probed); the edit marks it modified.
      _profile = _markUserEdit(
        beforeEdit,
        _profile.copyWith(
          preservedScenePools: <String, ExitPool>{
            ..._profile.preservedScenePools,
            pool.id: pool,
          },
        ),
      );
      _persist();
      notifyListeners();
      return;
    }
    if (_profile.isPreservedTemplatePool(pool.id) && !liveReferenced) {
      final ExitPool? oldStashed = _profile.preservedBuiltinPools[pool.id];
      if (oldStashed != null &&
          (oldStashed.selectorType != pool.selectorType ||
              oldStashed.selectedNodeId != pool.selectedNodeId)) {
        _clearManualFailoverEvents(poolIds: <String>{pool.id});
      }
      _profile = _markUserEdit(
        beforeEdit,
        _profile.copyWith(
          preservedBuiltinPools: <String, ExitPool>{
            ..._profile.preservedBuiltinPools,
            pool.id: pool,
          },
        ),
      );
      _persist();
      notifyListeners();
      return;
    }
    final pools = List<ExitPool>.of(_profile.pools);
    final int index = pools.indexWhere((p) => p.id == pool.id);
    final ExitPool? oldPool = index >= 0 ? pools[index] : null;
    final bool selectorChanged = oldPool != null &&
        (oldPool.selectorType != pool.selectorType ||
            oldPool.selectedNodeId != pool.selectedNodeId);
    if (selectorChanged) {
      _clearManualFailoverEvents(poolIds: <String>{pool.id});
    }
    if (index >= 0) {
      pools[index] = pool;
    } else {
      pools.add(pool);
    }
    _profile = _markUserEdit(
      beforeEdit,
      _profile.copyWith(
        pools: pools,
        // A live definition supersedes any stashed one.
        preservedBuiltinPools: <String, ExitPool>{
          for (final MapEntry<String, ExitPool> e
              in _profile.preservedBuiltinPools.entries)
            if (e.key != pool.id) e.key: e.value,
        },
        preservedScenePools: <String, ExitPool>{
          for (final MapEntry<String, ExitPool> e
              in _profile.preservedScenePools.entries)
            if (e.key != pool.id) e.key: e.value,
        },
      ),
    );
    _persist();
    notifyListeners();
    _reloadIfRunning();
  }

  /// Deletes a live or stashed pool. Returns false when the
  /// pool does not exist, or when a hard retention reference
  /// still names it: a fallback / chain hop, the final exit
  /// (retained while finalDirect included), a stashed policy
  /// binding, or the stashed final exit. Stashed references
  /// are never silently sanitised away to make a deletion
  /// succeed, and an active pool bound by a rule is never
  /// deleted under it.
  ///
  /// The one deletable bound pool is an inactive dedicated
  /// pool （停用专属池： owner disabled / direct / block /
  /// direct-pin / rebound / gone). Deleting it synchronously
  /// clears every rule binding that merely retained it
  /// (poolId -> null, sharedExit -> false; a direct pin and
  /// the rule action themselves are untouched). The impact
  /// is explicit: the retained exit definition is gone, so
  /// a pin rule switching back to a pool mode and a disabled
  /// route rule being re-enabled each get a fresh dedicated
  /// pool instead of the deleted one. Closing a rule alone
  /// never deletes its pool — it stays, inactive, until the
  /// user deletes it here.
  /// One-tap cleanup of stock unused shared pools （未被使用）:
  /// removes every shared pool nothing references. The
  /// fallback pool is exempt. Returns false when there was
  /// nothing to remove.
  bool deleteUnusedPools() {
    final RoutingProfile cleaned = _profile.withoutUnusedPools();
    if (cleaned.pools.length == _profile.pools.length) return false;
    _profile = cleaned;
    _persist();
    notifyListeners();
    _reloadIfRunning();
    return true;
  }

  bool deletePool(String poolId) {
    final ExitPool? livePool = _profile.poolById(poolId);
    final bool exists = livePool != null ||
        _profile.preservedBuiltinPools.containsKey(poolId) ||
        _profile.preservedScenePools.containsKey(poolId);
    if (!exists) return false;
    // Another pool dialing through this one as its front hop
    // is a hard reference, root or not: deleting it would
    // leave that pool's chain dangling (fail-closed, but the
    // user must turn the front off first, not discover it).
    final bool frontReferenced = <ExitPool>[
      ..._profile.pools,
      ..._profile.preservedBuiltinPools.values,
      ..._profile.preservedScenePools.values,
      ..._profile.preservedSubscriptionPools.values,
    ].any((ExitPool pool) =>
        pool.id != poolId && pool.referencedHopPoolIds.contains(poolId));
    if (frontReferenced) return false;
    if (_retentionReferencedPoolIds.contains(poolId)) {
      final bool inactiveDedicated =
          livePool != null && _profile.isPoolInactive(livePool);
      final bool hardRefs = _profile.finalPoolId == poolId ||
          _profile.preservedReferencedPoolIds.contains(poolId) ||
          _profile.policies.any((FlowPolicy p) =>
              p.fallbackPoolId == poolId || p.hopPoolIds.contains(poolId));
      // Only mere binding retention may remain: any enabled
      // route rule truly bound to the pool would have kept
      // it active, so it cannot be inactive here.
      if (!inactiveDedicated || hardRefs) return false;
    }
    final Set<String> survivingIds = <String>{
      for (final ExitPool pool in _profile.pools)
        if (pool.id != poolId) pool.id,
      // Stashed pools still exist as binding targets; only
      // references to pools that exist nowhere are sanitised.
      for (final String id in _profile.preservedBuiltinPools.keys)
        if (id != poolId) id,
      for (final String id in _profile.preservedScenePools.keys)
        if (id != poolId) id,
      for (final String id in builtinPoolIds)
        if (id != poolId) id,
    };
    final RoutingProfile candidate = _profile.copyWith(
      pools: _profile.pools.where((p) => p.id != poolId).toList(),
      // Synchronous binding cleanup for a deleted inactive
      // dedicated pool (see above): no rule keeps pointing
      // at a pool that no longer exists.
      policies: _profile.policies
          .map((FlowPolicy p) => p.poolId == poolId
              ? p.copyWith(clearPoolId: true, sharedExit: false)
              : p)
          .toList(),
      preservedPolicyBindings: <String, PolicyPoolBinding>{
        for (final MapEntry<String, PolicyPoolBinding> e
            in _profile.preservedPolicyBindings.entries)
          if (!_sanitizeBinding(e.value, survivingIds).isEmpty)
            e.key: _sanitizeBinding(e.value, survivingIds),
      },
      // A deleted pool is not resurrected from either stash.
      preservedBuiltinPools: <String, ExitPool>{
        for (final MapEntry<String, ExitPool> e
            in _profile.preservedBuiltinPools.entries)
          if (e.key != poolId) e.key: e.value,
      },
      preservedScenePools: <String, ExitPool>{
        for (final MapEntry<String, ExitPool> e
            in _profile.preservedScenePools.entries)
          if (e.key != poolId) e.key: e.value,
      },
    );
    final bool removed = candidate.poolById(poolId) == null &&
        !candidate.preservedBuiltinPools.containsKey(poolId) &&
        !candidate.preservedScenePools.containsKey(poolId) &&
        candidate.policies.every((FlowPolicy p) => p.poolId != poolId);
    if (!removed) return false;
    _profile = candidate;
    _persist();
    notifyListeners();
    _reloadIfRunning();
    return true;
  }

  void upsertRuleSet(RuleSetRef ref) {
    final sets = List<RuleSetRef>.of(_profile.ruleSets);
    final int index = sets.indexWhere((r) => r.tag == ref.tag);
    if (index >= 0) {
      sets[index] = ref;
    } else {
      sets.add(ref);
    }
    _profile = _profile.copyWith(ruleSets: sets);
    _persist();
    notifyListeners();
    _reloadIfRunning();
    if (ref.enabled) _backfillRuleSetCache();
  }

  /// Delete a rule-set. [tag] may be a logical tag: every variant
  /// goes and the tag is unbound from all flow classes. Any policy
  /// left condition-less by the unbind is removed with it —
  /// auto-created or hand-made alike — because a condition-less
  /// class is a catch-all: keeping it would silently route (or
  /// direct/reject) ALL traffic through that policy. An exact
  /// variant tag (`x@source`) deletes only that variant and keeps
  /// the binding.
  void deleteRuleSet(String tag) {
    if (tag.contains('@')) {
      _profile = _profile.copyWith(
        ruleSets: _profile.ruleSets.where((r) => r.tag != tag).toList(),
      );
    } else {
      final policies = <FlowPolicy>[];
      for (final policy in _profile.policies) {
        if (!policy.flowClass.ruleSetTags.contains(tag)) {
          policies.add(policy);
          continue;
        }
        final unbound = policy.copyWith(
          flowClass: policy.flowClass.copyWith(
            ruleSetTags:
                policy.flowClass.ruleSetTags.where((t) => t != tag).toList(),
          ),
        );
        // Never leave a catch-all behind (see above). The UI
        // undo re-inserts the removed policy whole.
        if (unbound.flowClass.isCatchAll) continue;
        policies.add(unbound);
      }
      final Set<String> survivingIds =
          policies.map((FlowPolicy p) => p.id).toSet();
      final List<FlowPolicy> removedPolicies = _profile.policies
          .where((FlowPolicy p) => !survivingIds.contains(p.id))
          .toList();
      _profile = _profile.copyWith(
        ruleSets: _profile.ruleSets.where((r) => r.logicalTag != tag).toList(),
        policies: policies,
      );
      // Rules removed above take their dedicated pools with
      // them (same rule as deletePolicy).
      for (final FlowPolicy policy in removedPolicies) {
        final Set<String> referenced = expandFrontPoolReferences(
          <String>{
            for (final FlowPolicy p in policies)
              ...<String?>[
                p.poolId,
                p.fallbackPoolId,
                ...p.hopPoolIds,
              ].whereType<String>(),
            if (_profile.finalPoolId != null) _profile.finalPoolId!,
          },
          _profile.pools,
        );
        _profile = _profile.copyWith(
          pools: _profile.pools
              .where((ExitPool pool) =>
                  pool.originRuleId != policy.id ||
                  referenced.contains(pool.id))
              .toList(),
        );
      }
    }
    _persist();
    notifyListeners();
    _reloadIfRunning();
  }

  // -- rule-set source ---------------------------------------------------------

  /// The custom source library on the active profile. Scene
  /// switches preserve it (it is a user setting, not scene
  /// wiring); backups/scenarios carry it inside the profile JSON.
  List<CustomRulesetSource> get customRulesetSources =>
      List<CustomRulesetSource>.unmodifiable(_profile.customRulesetSources);

  /// The single selected source (first enabled; legacy multi-source
  /// profiles show their primary until the next switch).
  String get activeRulesetSource => _profile.enabledRulesetSources.first;

  bool isActiveRulesetSource(String source) => activeRulesetSource == source;

  /// Display label for any source id: library name for custom
  /// entries, built-in label otherwise.
  String rulesetSourceLabel(String source) =>
      _profile.customRulesetSourceById(source)?.name ??
      RulesetSource.labels[source] ??
      (isCustomRulesetSource(source) ? '自定义来源（已删除）' : source);

  int _customSourceIdCounter = 0;

  /// Stable, name-independent id for a new library entry.
  String _newCustomRulesetSourceId() {
    String id;
    do {
      id = 'custom:${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
          '${(_customSourceIdCounter++).toRadixString(36)}';
    } while (_profile.customRulesetSourceById(id) != null);
    return id;
  }

  String? _validateCustomSourceInput(String name, String urlTemplate) {
    if (name.trim().isEmpty) return '请填写来源名称';
    if (name.trim().length > 40) return '来源名称不能超过 40 个字';
    return validateCustomRulesetTemplate(urlTemplate);
  }

  List<CustomRulesetSource> _libraryWith(CustomRulesetSource entry) =>
      <CustomRulesetSource>[
        for (final CustomRulesetSource s in _profile.customRulesetSources)
          if (s.id == entry.id) entry else s,
        if (_profile.customRulesetSourceById(entry.id) == null) entry,
      ];

  Map<String, String> _templateMapOf(List<CustomRulesetSource> library) =>
      <String, String>{
        for (final CustomRulesetSource s in library) s.id: s.urlTemplate,
      };

  /// Logical categories no enabled source publishes. User-added
  /// single sets are excluded: no source publishes them by design,
  /// and flagging them unsupported would be a false alarm.
  List<String> get unsupportedRuleSetTags {
    final logical = <String>{
      for (final r in _profile.ruleSets)
        if (r.sourceId != 'custom-single') r.logicalTag,
    };
    return logical
        .where((tag) => !_profile.enabledRulesetSources.any((source) =>
            sourceSupports(source, tag,
                customTemplate: _profile.customTemplateForSource(source))))
        .toList();
  }

  int supportedCountFor(String source) {
    final logical = <String>{
      for (final r in _profile.ruleSets)
        if (r.sourceId != 'custom-single') r.logicalTag,
    };
    return logical
        .where((tag) => sourceSupports(source, tag,
            customTemplate: _profile.customTemplateForSource(source)))
        .length;
  }

  DateTime? sourceUpdatedAt(String source) {
    DateTime? latest;
    for (final r in _profile.ruleSets.where((r) => r.sourceId == source)) {
      final at = r.updatedAt;
      if (at != null && (latest == null || at.isAfter(latest))) latest = at;
    }
    return latest;
  }

  /// Selection state of one source over its subordinate rule-sets:
  /// [total] categories it publishes, [selected] of them checked.
  /// selected == total is fully on, 0 < selected < total is the
  /// partial state (some categories adjusted individually).
  ({int selected, int total}) sourceSelection(String source) {
    final total = supportedCountFor(source);
    if (!_profile.enabledRulesetSources.contains(source)) {
      return (selected: 0, total: total);
    }
    final selected = <String>{
      for (final r in _profile.ruleSets)
        if (r.sourceId == source &&
            r.enabled &&
            sourceSupports(source, r.logicalTag,
                customTemplate: _profile.customTemplateForSource(source)))
          r.logicalTag,
    }.length;
    return (selected: selected, total: total);
  }

  /// Rebuild per-source variants from the logical categories.
  /// Per-variant (source x category) check state is preserved, so a
  /// category adjusted individually stays adjusted across rebuilds
  /// and restarts; caches survive when the variant URL is unchanged.
  /// [selectAllSource] checks every subordinate set of that source
  /// (turning a source on selects all of its rules).
  List<RuleSetRef> _rebuildVariants(
    List<RuleSetRef> current,
    List<String> enabledSources, {
    Map<String, String> customTemplates = const <String, String>{},
    String? selectAllSource,
  }) {
    final logicalTags = <String>{};
    final logicalEnabled = <String, bool>{};
    final passthrough = <RuleSetRef>[];
    for (final r in current) {
      // User-added single sets (paste-link / recommended) are never
      // rebuilt from a source template — even when their tag looks
      // like a preset category (geosite-xxx), rebuilding would
      // silently replace the user's URL with a source variant or
      // drop the set altogether.
      if (r.sourceId == 'custom-single' ||
          logicalCategoryOf(r.logicalTag) == null) {
        passthrough.add(r);
      } else {
        logicalTags.add(r.logicalTag);
        logicalEnabled[r.logicalTag] =
            (logicalEnabled[r.logicalTag] ?? false) || r.enabled;
      }
    }
    final out = <RuleSetRef>[...passthrough];
    for (final logical in logicalTags) {
      var any = false;
      for (final source in enabledSources) {
        final url = rulesetUrlFor(source, logical,
            customTemplate: customTemplates[source]);
        if (url == null) continue;
        any = true;
        final tag =
            source == RulesetSource.sagernet ? logical : '$logical@$source';
        RuleSetRef? old;
        RuleSetRef? sameTag;
        for (final r in current) {
          if (r.tag == tag && r.url == url) old = r;
          if (r.tag == tag) sameTag = r;
        }
        out.add(RuleSetRef(
          tag: tag,
          url: url,
          path: old?.path,
          version: old?.version,
          contentHash: old?.contentHash,
          updatedAt: old?.updatedAt,
          sizeBytes: old?.sizeBytes,
          lastSource: old?.lastSource,
          // Source switched on: check all its subordinate rules.
          // Otherwise keep this variant's own check state (partial
          // selection); a brand-new variant follows the category.
          enabled: source == selectAllSource
              ? true
              : (sameTag?.enabled ?? logicalEnabled[logical] ?? true),
          sourceId: source,
          displayName: old?.displayName ?? sameTag?.displayName,
          entryCount: old?.entryCount,
          lastError: old?.lastError,
        ));
      }
      if (!any) {
        // No enabled source publishes it: keep the previous variant
        // (flagged unsupported in the UI) but unchecked, so turning
        // a source off sync-cancels all of its subordinate rules.
        out.addAll(current
            .where((r) => r.logicalTag == logical)
            .map((r) => r.copyWith(enabled: false)));
      }
    }
    return out;
  }

  /// Toggle one source independently; several may stay enabled and
  /// their sets merge per category. Turning a source on checks all
  /// of its subordinate rule-sets (also from the partial state);
  /// turning it off sync-cancels them. Categories can afterwards
  /// be adjusted individually, which puts the source into the
  /// partial state. Newly added variants download.
  ///
  /// [customTemplate] is the legacy singleton entry point: it
  /// upserts the library entry for [source] (creating the legacy
  /// `custom` entry when needed) before toggling. Editing the
  /// template of a source already in use goes through the
  /// download-validated transaction in [updateCustomRulesetSource].
  Future<String> setRulesetSourceEnabled(
    String source,
    bool enabled, {
    String? customTemplate,
  }) async {
    if (!isBuiltinRulesetSource(source) && !isCustomRulesetSource(source)) {
      return '未知规则集来源：$source';
    }
    final CustomRulesetSource? existing =
        _profile.customRulesetSourceById(source);
    if (customTemplate != null) {
      final String? error = validateCustomRulesetTemplate(customTemplate);
      if (error != null) return error;
      if (enabled &&
          existing != null &&
          existing.urlTemplate != customTemplate.trim() &&
          _profile.enabledRulesetSources.contains(source)) {
        final CustomRulesetSourceResult edited =
            await updateCustomRulesetSource(
          source,
          name: existing.name,
          urlTemplate: customTemplate,
        );
        if (!edited.ok) return edited.message;
      }
    } else if (isCustomRulesetSource(source) && existing == null) {
      return '自定义来源不存在，请先在「我的自定义来源」里新增';
    }
    final sources = List<String>.of(_profile.enabledRulesetSources);
    if (enabled && !sources.contains(source)) sources.add(source);
    if (!enabled) sources.remove(source);
    if (sources.isEmpty) return '至少保留一个规则集来源';
    List<CustomRulesetSource> library = _profile.customRulesetSources;
    if (customTemplate != null) {
      final String id = isCustomRulesetSource(source) ? source : 'custom';
      library = _libraryWith(CustomRulesetSource(
        id: id,
        name: _profile.customRulesetSourceById(id)?.name ?? '自定义模板',
        urlTemplate: customTemplate.trim(),
      ));
    }
    _profile = _profile.copyWith(
      enabledRulesetSources: sources,
      rulesetSource: sources.first,
      customRulesetSources: library,
      ruleSets: _rebuildVariants(
        _profile.ruleSets,
        sources,
        customTemplates: _templateMapOf(library),
        selectAllSource: enabled ? source : null,
      ),
    );
    _persist();
    notifyListeners();
    final selection = sourceSelection(source);
    _log(
        'info',
        '规则集来源 ${rulesetSourceLabel(source)} '
            '${enabled ? '已开启，下属规则已全部勾选（${selection.selected}/${selection.total}）' : '已关闭，下属规则已同步取消'}'
            '（当前 ${sources.length} 个来源）');
    if (enabled) return updateRuleSets(force: false, sourceId: source);
    _reloadIfRunning();
    return '来源已关闭，下属规则已同步取消';
  }

  /// Single-source switch (the source picker's model): exactly
  /// one source stays enabled — [source] — and its subordinate
  /// rule-sets are all checked, other sources' variants are
  /// sync-cancelled by the rebuild. Atomic: disabling the old
  /// source first would trip the at-least-one guard and leave
  /// two sources enabled. Works for built-ins and every custom
  /// library entry alike; the library itself is untouched, so
  /// switching away never loses a saved custom source.
  Future<String> switchRulesetSource(
    String source, {
    String? customTemplate,
  }) async {
    if (!isBuiltinRulesetSource(source) && !isCustomRulesetSource(source)) {
      return '未知规则集来源：$source';
    }
    final CustomRulesetSource? existing =
        _profile.customRulesetSourceById(source);
    if (customTemplate != null) {
      final String? error = validateCustomRulesetTemplate(customTemplate);
      if (error != null) return error;
      if (existing != null &&
          existing.urlTemplate != customTemplate.trim() &&
          _profile.enabledRulesetSources.contains(source)) {
        final CustomRulesetSourceResult edited =
            await updateCustomRulesetSource(
          source,
          name: existing.name,
          urlTemplate: customTemplate,
        );
        if (!edited.ok) return edited.message;
      }
    } else if (isCustomRulesetSource(source) && existing == null) {
      return '自定义来源不存在，请先在「我的自定义来源」里新增';
    }
    List<CustomRulesetSource> library = _profile.customRulesetSources;
    if (customTemplate != null) {
      final String id = isCustomRulesetSource(source) ? source : 'custom';
      library = _libraryWith(CustomRulesetSource(
        id: id,
        name: _profile.customRulesetSourceById(id)?.name ?? '自定义模板',
        urlTemplate: customTemplate.trim(),
      ));
    }
    _profile = _profile.copyWith(
      enabledRulesetSources: <String>[source],
      rulesetSource: source,
      customRulesetSources: library,
      ruleSets: _rebuildVariants(
        _profile.ruleSets,
        <String>[source],
        customTemplates: _templateMapOf(library),
        selectAllSource: source,
      ),
    );
    _persist();
    notifyListeners();
    final selection = sourceSelection(source);
    _log(
        'info',
        '规则集来源已切换为 ${rulesetSourceLabel(source)}，'
            '下属规则已全部勾选（${selection.selected}/${selection.total}）');
    return updateRuleSets(force: false, sourceId: source);
  }

  // -- custom rule-set source library ------------------------------------------

  /// Adds a library entry without switching to it (adding while
  /// another custom source is in use must not disturb the running
  /// config, so this never reloads).
  Future<CustomRulesetSourceResult> addCustomRulesetSource({
    required String name,
    required String urlTemplate,
  }) async {
    final String? error = _validateCustomSourceInput(name, urlTemplate);
    if (error != null) return (ok: false, message: error, source: null);
    final CustomRulesetSource entry = CustomRulesetSource(
      id: _newCustomRulesetSourceId(),
      name: name.trim(),
      urlTemplate: urlTemplate.trim(),
    );
    _profile = _profile.copyWith(
      customRulesetSources: <CustomRulesetSource>[
        ..._profile.customRulesetSources,
        entry,
      ],
    );
    _persist();
    notifyListeners();
    _log('info', '已新增自定义规则集来源「${entry.name}」');
    return (
      ok: true,
      message: '已新增来源「${entry.name}」，点卡片即可切换使用',
      source: entry,
    );
  }

  /// Duplicates a library entry under a fresh stable id; the copy
  /// is not switched to and the running config is untouched.
  Future<CustomRulesetSourceResult> copyCustomRulesetSource(
    String sourceId,
  ) async {
    final CustomRulesetSource? existing =
        _profile.customRulesetSourceById(sourceId);
    if (existing == null) {
      return (ok: false, message: '自定义来源不存在', source: null);
    }
    final Set<String> names = <String>{
      for (final CustomRulesetSource s in _profile.customRulesetSources) s.name,
    };
    String name = '${existing.name} 副本';
    int suffix = 2;
    while (names.contains(name)) {
      name = '${existing.name} 副本 ${suffix++}';
    }
    final CustomRulesetSource entry = CustomRulesetSource(
      id: _newCustomRulesetSourceId(),
      name: name,
      urlTemplate: existing.urlTemplate,
    );
    final List<CustomRulesetSource> library =
        List<CustomRulesetSource>.of(_profile.customRulesetSources);
    library.insert(
      library.indexWhere((CustomRulesetSource s) => s.id == sourceId) + 1,
      entry,
    );
    _profile = _profile.copyWith(customRulesetSources: library);
    _persist();
    notifyListeners();
    return (ok: true, message: '已复制为「$name」', source: entry);
  }

  /// Edits a library entry.
  ///
  /// Rename-only (and any edit of a source not in use) commits
  /// immediately with no download and no kernel reload: the id and
  /// tag suffix are stable, so nothing compiled changes. Editing
  /// the URL template of the source in use is transactional: the
  /// new template's enabled sets are downloaded and validated into
  /// staging files first, and only on full success are the
  /// template, variant URLs and caches committed (one reload).
  /// Any failure leaves the old template, refs and caches exactly
  /// as they were.
  Future<CustomRulesetSourceResult> updateCustomRulesetSource(
    String sourceId, {
    required String name,
    required String urlTemplate,
  }) async {
    final CustomRulesetSource? existing =
        _profile.customRulesetSourceById(sourceId);
    if (existing == null) {
      return (ok: false, message: '自定义来源不存在', source: null);
    }
    // A legacy template that predates validation may be renamed
    // without being forced to fix the template first; any actual
    // template change must pass validation.
    final String? error = urlTemplate.trim() == existing.urlTemplate
        ? (name.trim().isEmpty
            ? '请填写来源名称'
            : name.trim().length > 40
                ? '来源名称不能超过 40 个字'
                : null)
        : _validateCustomSourceInput(name, urlTemplate);
    if (error != null) return (ok: false, message: error, source: null);
    final CustomRulesetSource entry = CustomRulesetSource(
      id: sourceId,
      name: name.trim(),
      urlTemplate: urlTemplate.trim(),
    );
    if (entry == existing) {
      return (ok: true, message: '未修改', source: existing);
    }
    final bool inUse = _profile.enabledRulesetSources.contains(sourceId);
    if (!inUse || entry.urlTemplate == existing.urlTemplate) {
      // Not compiled in (or rename-only): commit without reload.
      // Disabled residue variants of this source follow the new
      // template URL so a later switch rebuilds from live data;
      // their stale cache record is cleared with the URL change.
      _profile = _profile.copyWith(
        customRulesetSources: _libraryWith(entry),
        ruleSets: _profile.ruleSets.map((RuleSetRef ref) {
          if (ref.sourceId != sourceId || ref.enabled) return ref;
          final String? url = rulesetUrlFor(
            sourceId,
            ref.logicalTag,
            customTemplate: entry.urlTemplate,
          );
          if (url == null || url == ref.url) return ref;
          return ref.copyWith(
            url: url,
            clearCache: true,
            clearLastError: true,
          );
        }).toList(),
      );
      _persist();
      notifyListeners();
      _log('info', '已保存自定义规则集来源「${entry.name}」');
      return (ok: true, message: '已保存来源「${entry.name}」', source: entry);
    }
    return _updateInUseCustomRulesetSource(existing, entry);
  }

  Future<CustomRulesetSourceResult> _updateInUseCustomRulesetSource(
    CustomRulesetSource existing,
    CustomRulesetSource entry,
  ) async {
    if (_updatingRuleSets) {
      return (ok: false, message: '规则集正在更新中，请稍后再保存', source: null);
    }
    final List<String> enabledAtStart =
        List<String>.of(_profile.enabledRulesetSources);
    final List<CustomRulesetSource> candidateLibrary = _libraryWith(entry);
    final List<RuleSetRef> candidateRuleSets = _rebuildVariants(
      _profile.ruleSets,
      enabledAtStart,
      customTemplates: _templateMapOf(candidateLibrary),
    );
    List<RuleSetRef> targets = candidateRuleSets
        .where((RuleSetRef r) =>
            r.sourceId == entry.id && r.enabled && r.url != null)
        .toList();
    final bool sampleOnly = targets.isEmpty;
    if (sampleOnly) {
      // Nothing checked: still prove the template downloads and
      // validates before committing it.
      final String logical = _profile.ruleSets
              .where((RuleSetRef r) => r.sourceId != 'custom-single')
              .map((RuleSetRef r) => r.logicalTag)
              .firstOrNull ??
          'geosite-cn';
      targets = <RuleSetRef>[
        RuleSetRef(
          tag: '$logical@${entry.id}',
          url: expandCustomRulesetTemplate(entry.urlTemplate, logical),
          sourceId: entry.id,
        ),
      ];
    }
    _updatingRuleSets = true;
    _rulesetStatus = '正在下载校验新模板…';
    _rulesetProgress = (0, targets.length, targets.first.tag);
    notifyListeners();
    final HttpRulesetUpdater updater = _rulesetUpdater();
    final String stagingSalt =
        DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final Map<String, RuleSetRef> stagedByTag = <String, RuleSetRef>{};
    final List<String> errors = <String>[];
    int next = 0;
    int done = 0;
    Future<void> worker() async {
      while (next < targets.length) {
        final int index = next++;
        final RuleSetRef target = targets[index];
        try {
          final RuleSetRef stagingRef = RuleSetRef(
            tag: '${target.tag}@staging-$stagingSalt-$index',
            url: target.url,
            format: target.format,
            updateIntervalHours: target.updateIntervalHours,
            downloadDetour: target.downloadDetour,
            sourceId: entry.id,
            displayName: target.displayName,
            myRecommended: target.myRecommended,
          );
          final downloaded = await updater.downloadWithSource(stagingRef);
          stagedByTag[target.tag] = await updater.atomicReplace(
            stagingRef,
            downloaded.bytes,
            version: downloaded.stamp,
            source: downloaded.source,
          );
        } catch (e) {
          errors.add('${target.logicalTag}：${_humanizeRulesetError(e)}');
        }
        done++;
        _rulesetProgress = (done, targets.length, target.tag);
        _rulesetStatus = '正在下载校验新模板 $done/${targets.length}';
        _notifyRulesetProgress();
      }
    }

    Future<void> discardStaged() async {
      for (final RuleSetRef staged in stagedByTag.values) {
        final String? path = staged.path;
        if (path != null && path.isNotEmpty) {
          try {
            await File(path).delete();
          } catch (_) {
            // Staging cleanup is best-effort; the file is in the
            // app-private cache dir and never referenced.
          }
        }
      }
    }

    try {
      final int workers = targets.length.clamp(1, 6);
      await Future.wait(List.generate(workers, (_) => worker()));
      // Someone changed the in-use source/template underneath the
      // download: abort rather than commit over their edit. The
      // old template and caches are still untouched at this point.
      final CustomRulesetSource? current =
          _profile.customRulesetSourceById(entry.id);
      final bool drifted = current == null ||
          current.urlTemplate != existing.urlTemplate ||
          _profile.enabledRulesetSources.join(',') != enabledAtStart.join(',');
      if (errors.isNotEmpty || drifted) {
        await discardStaged();
        final String reason = drifted
            ? '来源已变化，请重新打开编辑'
            : errors.first +
                (errors.length > 1 ? '（另有 ${errors.length - 1} 个失败）' : '');
        _rulesetStatus = '新模板下载校验失败，已保留旧模板';
        _log('warn', '自定义来源「${existing.name}」新模板校验失败，已保留旧模板：$reason');
        return (
          ok: false,
          message: '新模板下载校验失败，已保留旧模板：$reason',
          source: null,
        );
      }
      // Commit: move staging files onto the real cache paths
      // (same directory, atomic rename), then swap profile state.
      final Map<String, RuleSetRef> finalByTag = <String, RuleSetRef>{};
      if (sampleOnly) {
        await discardStaged();
      } else {
        for (final RuleSetRef target in targets) {
          final RuleSetRef staged = stagedByTag[target.tag]!;
          final String finalPath =
              updater.localPathFor(target.copyWith(format: staged.format));
          await Directory(updater.directoryPath).create(recursive: true);
          await File(staged.path!).rename(finalPath);
          finalByTag[target.tag] = RuleSetRef(
            tag: target.tag,
            url: target.url,
            path: finalPath,
            format: staged.format,
            updateIntervalHours: target.updateIntervalHours,
            downloadDetour: target.downloadDetour,
            version: staged.version,
            contentHash: staged.contentHash,
            updatedAt: staged.updatedAt,
            enabled: target.enabled,
            sizeBytes: staged.sizeBytes,
            lastSource: staged.lastSource,
            sourceId: entry.id,
            displayName: target.displayName,
            entryCount: staged.entryCount,
            myRecommended: target.myRecommended,
          );
        }
      }
      // Merge into the *current* library so entries added/copied
      // while the download ran are preserved.
      _profile = _profile.copyWith(
        customRulesetSources: _libraryWith(entry),
        ruleSets: candidateRuleSets
            .map((RuleSetRef r) => finalByTag[r.tag] ?? r)
            .toList(),
      );
      _rulesetStatus = '来源「${entry.name}」已更新并校验通过';
      _persist();
      notifyListeners();
      _log('info', '自定义规则集来源「${entry.name}」模板已更新（下载校验通过）');
      _reloadIfRunning();
      return (
        ok: true,
        message: '已保存来源「${entry.name}」，新模板下载校验通过',
        source: entry,
      );
    } catch (e) {
      await discardStaged();
      final String reason = _humanizeRulesetError(e);
      _rulesetStatus = '新模板保存失败，已保留旧模板';
      _log('warn', '自定义来源「${existing.name}」保存失败，已保留旧模板：$reason');
      return (
        ok: false,
        message: '保存失败，已保留旧模板：$reason',
        source: null,
      );
    } finally {
      _updatingRuleSets = false;
      _rulesetProgress = null;
      notifyListeners();
    }
  }

  /// Deletes a library entry. Deleting the source in use first
  /// switches to SagerNet and only deletes after that switch's
  /// downloads succeed; on failure the profile is rolled back so
  /// the custom source stays in use with its caches intact.
  /// Deleting an unused entry never reloads the kernel.
  Future<CustomRulesetSourceResult> deleteCustomRulesetSource(
    String sourceId,
  ) async {
    final CustomRulesetSource? existing =
        _profile.customRulesetSourceById(sourceId);
    if (existing == null) {
      return (ok: false, message: '自定义来源不存在', source: null);
    }
    if (_profile.enabledRulesetSources.contains(sourceId)) {
      if (_updatingRuleSets) {
        return (ok: false, message: '规则集正在更新中，请稍后再删除', source: null);
      }
      final RoutingProfile snapshot = _profile.clone();
      final String switchMessage =
          await switchRulesetSource(RulesetSource.sagernet);
      final List<RulesetUpdateResult> failures = lastRulesetResults
          .where((RulesetUpdateResult r) => r.error != null)
          .toList();
      if (failures.isNotEmpty) {
        _profile = snapshot;
        _persist();
        notifyListeners();
        _reloadIfRunning();
        _log('warn', '删除自定义来源「${existing.name}」前切换 SagerNet 失败，已保留该来源');
        return (
          ok: false,
          message: '切换到 SagerNet 失败，已保留「${existing.name}」：$switchMessage',
          source: null,
        );
      }
    }
    _profile = _profile.copyWith(
      customRulesetSources: _profile.customRulesetSources
          .where((CustomRulesetSource s) => s.id != sourceId)
          .toList(),
    );
    _persist();
    notifyListeners();
    _log('info', '已删除自定义规则集来源「${existing.name}」');
    return (ok: true, message: '已删除来源「${existing.name}」', source: null);
  }

  /// Per-card refresh. In use: force-update its sets. Not in use:
  /// download-validate one representative set from the template
  /// without switching or touching the running config, so a saved
  /// source can be proven before it is selected.
  Future<CustomRulesetSourceResult> refreshCustomRulesetSource(
    String sourceId,
  ) async {
    final CustomRulesetSource? existing =
        _profile.customRulesetSourceById(sourceId);
    if (existing == null) {
      return (ok: false, message: '自定义来源不存在', source: null);
    }
    final String? error = validateCustomRulesetTemplate(existing.urlTemplate);
    if (error != null) {
      return (ok: false, message: '「${existing.name}」$error', source: null);
    }
    if (_profile.enabledRulesetSources.contains(sourceId)) {
      final String message =
          await updateRuleSets(force: true, sourceId: sourceId);
      final bool failed =
          lastRulesetResults.any((RulesetUpdateResult r) => r.error != null);
      return (ok: !failed, message: message, source: existing);
    }
    if (_updatingRuleSets) {
      return (ok: false, message: '规则集正在更新中', source: null);
    }
    final String logical = _profile.ruleSets
            .where((RuleSetRef r) => r.sourceId != 'custom-single')
            .map((RuleSetRef r) => r.logicalTag)
            .firstOrNull ??
        'geosite-cn';
    _updatingRuleSets = true;
    _rulesetStatus = '正在校验来源「${existing.name}」…';
    _rulesetProgress = (0, 1, logical);
    notifyListeners();
    try {
      await _rulesetUpdater().downloadWithSource(RuleSetRef(
        tag: '$logical@${existing.id}',
        url: expandCustomRulesetTemplate(existing.urlTemplate, logical),
        sourceId: existing.id,
      ));
      _rulesetStatus = '来源「${existing.name}」模板可用';
      return (
        ok: true,
        message: '「${existing.name}」模板可用（已下载校验 $logical，未切换来源）',
        source: existing,
      );
    } catch (e) {
      final String reason = _humanizeRulesetError(e);
      _rulesetStatus = '来源「${existing.name}」校验失败';
      return (
        ok: false,
        message: '「${existing.name}」校验失败：$reason',
        source: null,
      );
    } finally {
      _updatingRuleSets = false;
      _rulesetProgress = null;
      notifyListeners();
    }
  }

  /// Returns true when re-enabling healed the policy's position
  /// (a user per-app policy moved ahead of the broad category
  /// rules it was shadowed by), so the UI can say so.
  bool setPolicyEnabled(String policyId, bool enabled) {
    final RoutingProfile beforeEdit = _profile;
    // Enabling a policy also enables the rule-sets it references
    // (optional preset categories ship disabled together) and
    // heals its built-in purpose pool back if the scene had it
    // stashed away （隐私里开游戏 -> 游戏池回来）.
    // Closing a policy never deletes its dedicated pool: the
    // pool stays in the list, inactive, bound as before. The
    // reverse heal covers the explicit deletion of that
    // inactive pool (deletePool clears the binding): enabling
    // a route rule with no pool binding creates a fresh
    // dedicated pool (all nodes, auto) instead of enabling a
    // rule with no exit. A direct pin / direct / block rule
    // needs no pool and is left exactly as stored.
    final FlowPolicy? target =
        _profile.policies.where((p) => p.id == policyId).firstOrNull;
    ExitPool? freshDedicated;
    if (enabled &&
        target != null &&
        target.action.type == FlowActionType.route &&
        !target.hasDirectPin &&
        target.poolId == null) {
      final Set<String> takenIds = <String>{
        for (final ExitPool pool in _poolsForNaming) pool.id,
      };
      final String safeId =
          policyId.replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '-');
      String newId = 'pool-rule-$safeId';
      int idSuffix = 2;
      while (!takenIds.add(newId)) {
        newId = 'pool-rule-$safeId-${idSuffix++}';
      }
      freshDedicated = ExitPool(
        id: newId,
        name: uniqueDedicatedPoolName(target.name, _poolsForNaming),
        includeAll: true,
        selectorType: SelectorType.auto,
        originRuleId: policyId,
        generatedByRule: true,
      );
    }
    final tags = <String>{
      for (final p in _profile.policies)
        if (p.id == policyId) ...p.flowClass.ruleSetTags,
    };
    _profile = _withBuiltinPoolsHealed(_profile.copyWith(
      pools: freshDedicated == null
          ? _profile.pools
          : <ExitPool>[..._profile.pools, freshDedicated],
      policies: _profile.policies
          .map((p) => p.id == policyId
              ? p.copyWith(
                  enabled: enabled,
                  poolId: freshDedicated?.id,
                  sharedExit: freshDedicated == null ? null : false,
                )
              : p)
          .toList(),
      ruleSets: enabled
          ? _profile.ruleSets
              .map((r) => tags.contains(r.logicalTag) && !r.enabled
                  ? r.copyWith(enabled: true)
                  : r)
              .toList()
          : _profile.ruleSets,
    ));
    bool moved = false;
    if (enabled) {
      final int before = _profile.policies.indexWhere((p) => p.id == policyId);
      final List<FlowPolicy> healed =
          healMisplacedAppPolicies(_profile.policies);
      final int after = healed.indexWhere((p) => p.id == policyId);
      moved = before >= 0 && after >= 0 && after != before;
      if (moved) _profile = _profile.copyWith(policies: healed);
    }
    _profile = _markUserEdit(beforeEdit, _profile);
    notifyListeners();
    _persist();
    _reloadIfRunning();
    if (enabled) _backfillRuleSetCache();
    return moved;
  }

  /// Replace the profile wholesale (imported strategy, data layer).
  void setProfile(RoutingProfile profile) {
    _profile = profile.clone();
    notifyListeners();
    _persist();
    _reloadIfRunning();
  }

  /// Extract rule-sets bundled in the APK into the cache directory
  /// and adopt them into the profile, so first connect downloads
  /// nothing. Idempotent and cheap (hashes ~0.2 MB); app upgrades
  /// refresh the bundled copies but never overwrite a copy the user
  /// updated manually. No-op on builds without bundled assets.
  Future<void>? _bundledInstallInFlight;

  Future<void> _installBundledRulesets() {
    // Load-time background extraction and connect-time extraction
    // may overlap; share one run instead of racing on temp files.
    return _bundledInstallInFlight ??= _installBundledRulesetsOnce()
        .whenComplete(() => _bundledInstallInFlight = null);
  }

  Future<void> _installBundledRulesetsOnce() async {
    final List<BundledInstallResult> results;
    try {
      results = await installBundledRulesets(
        directoryPath: _store.rulesetDirectory,
        loadAsset: _bundledAssetLoader,
      );
    } catch (e) {
      _log('warn', '内置规则集解压失败，将改为下载：$e');
      return;
    }
    if (results.isEmpty || _disposed) return;
    final byTag = <String, BundledInstallResult>{
      for (final r in results) r.entry.tag: r,
    };
    // Same upstream bytes under another tag (a base tag whose URL
    // was re-sourced to DustinWin after a scene switch, a variant
    // tag, a custom set sharing the category URL): adopt by URL so
    // the bundled copy is not missed just because the tag shape
    // changed. Content is identical by construction (same URL).
    final byUrl = <String, BundledInstallResult>{
      for (final r in results) r.entry.url: r,
    };
    var changed = 0;
    var fresh = 0;
    _profile = _profile.copyWith(
      ruleSets: _profile.ruleSets.map((ref) {
        // Multi-source variants are tagged `geosite-cn@sagernet`
        // while the bundled manifest uses the logical tag; match
        // on the logical tag too (the URL check below still
        // ensures only the bundled upstream copy is adopted).
        // Without this, enabling a second source silently lost
        // the bundled CN sets and domestic direct vanished until
        // a download happened to succeed.
        final result = byTag[ref.tag] ??
            byTag[ref.logicalTag] ??
            (ref.url == null ? null : byUrl[ref.url]);
        // Only refs still pointing at the bundled upstream URL adopt
        // it; other sources / custom templates keep their own path.
        if (result == null || !result.usable || ref.url != result.entry.url) {
          return ref;
        }
        if (result.status == BundledInstallStatus.current &&
            ref.path != null &&
            ref.path!.isNotEmpty) {
          return ref;
        }
        changed++;
        if (result.status != BundledInstallStatus.current) fresh++;
        return ref.copyWith(
          path: result.path,
          // Bundled bytes have no upstream stamp; the manifest
          // hash binds the content instead. Storing it as the
          // version made every update check claim a new version
          // (HEAD ETag never equals a content hash).
          clearVersion: true,
          contentHash: result.entry.sha256,
          updatedAt: result.generatedAt ?? ref.updatedAt,
          sizeBytes: result.entry.sizeBytes,
        );
      }).toList(),
    );
    if (changed > 0) {
      _log('info',
          '内置规则集已就绪（$changed 个${fresh > 0 ? '，新解压 $fresh 个' : ''}），无需下载');
      _persist();
      notifyListeners();
      // Sets that just became local must reach a running kernel
      // (one coalesced reload for the whole batch). This includes
      // refs that only now adopted an already-extracted copy —
      // e.g. switching 极简→日常 while connected, where the new
      // scene's refs start path-less and the running config was
      // compiled without them. Reloading only on fresh extraction
      // left those policies silently uncompiled until reconnect.
      if (connected) _reloadIfRunning();
    }
  }

  /// Download enabled remote sets that have no local cache yet
  /// (mirror fallback inside the updater). Bounded by
  /// [rulesetBudget] and parallel inside the updater: a blocked
  /// mirror must never stall connecting. Failures never block
  /// connecting either: [_profileForCompile] drops still-uncached
  /// remote sets so the kernel starts without them.
  Future<void>? _ensureInFlight;
  bool _ensureInFlightDownloads = false;

  /// Fire-and-forget cache backfill after an edit that enabled
  /// policies/rule-sets (scene switch, policy toggle, class edit):
  /// bundled/disk adoption always, network download only while
  /// connected (a disconnected edit must not spend traffic; the
  /// connect path backfills within its budget). Without this, a
  /// scene switched while connected compiled without its
  /// not-yet-cached sets and most categories never matched.
  void _backfillRuleSetCache() {
    final bool missing = _profile.ruleSets.any((RuleSetRef r) =>
        r.enabled && r.isRemote && (r.path == null || r.path!.isEmpty));
    if (!missing) return;
    unawaited(
        _ensureRuleSetsCached(allowDownload: connected).catchError((Object e) {
      _log('warn', '规则集缓存补齐失败：$e');
    }));
  }

  Future<void> _ensureRuleSetsCached({bool allowDownload = true}) {
    final Future<void>? inFlight = _ensureInFlight;
    if (inFlight != null) {
      if (!allowDownload || _ensureInFlightDownloads) return inFlight;
      // A no-download pass is running but this caller (connect)
      // needs downloads too: chain a full pass after it.
      return inFlight.then((_) => _ensureRuleSetsCached());
    }
    _ensureInFlightDownloads = allowDownload;
    return _ensureInFlight =
        _ensureRuleSetsCachedOnce(allowDownload: allowDownload)
            .whenComplete(() {
      _ensureInFlight = null;
      _ensureInFlightDownloads = false;
    });
  }

  Future<void> _ensureRuleSetsCachedOnce({bool allowDownload = true}) async {
    // Bundled copies first: with them installed, the download below
    // only fills gaps (other sources, custom sets) and never blocks.
    await _installBundledRulesets();
    // Short per-request timeout for the connect path: the primary
    // raw.githubusercontent host is often unreachable direct, and
    // waiting 30s per candidate per set is what made first connect
    // look hung. Mirrors get their chance within the budget.
    // Not connected yet, so this is the direct mirror race: a
    // blocked raw host only costs one hedge delay per set.
    final updater = HttpRulesetUpdater(
      directoryPath: _store.rulesetDirectory,
      timeout: const Duration(seconds: 8),
      hedgeDelay: const Duration(milliseconds: 500),
      maxRounds: 1,
    );

    // Validate every enabled cached set before compiling it into
    // the kernel (full parse via checkCached, not just magic):
    // a corrupt/missing/outside-cache copy is repaired by
    // clearing the record and re-downloading (repairAndRedownload),
    // in parallel and bounded by the same connect budget. A set
    // that still cannot be repaired comes back cleared, so
    // _profileForCompile drops it for this run instead of the
    // kernel dying on a bad local path.
    final List<RuleSetRef> cachedRefs = _profile.ruleSets
        .where(
            (RuleSetRef r) => r.enabled && r.path != null && r.path!.isNotEmpty)
        .toList();
    if (cachedRefs.isNotEmpty) {
      final List<RulesetCacheCheck> checks = await Future.wait(
        cachedRefs.map(updater.checkCached),
      );
      final List<RuleSetRef> broken = <RuleSetRef>[
        for (final RulesetCacheCheck check in checks)
          if (!check.usable) check.ref,
      ];
      if (broken.isNotEmpty && !allowDownload) {
        // No network behind a disconnected edit: clear the broken
        // records so diagnosis/compile stay honest; connect (or a
        // manual update) re-downloads them.
        _adoptRepairedRuleSets(
          <RuleSetRef>[
            for (final RuleSetRef ref in broken)
              ref.copyWith(
                clearCache: true,
                lastError: '本地缓存损坏，连接时重新下载',
              ),
          ],
          reloadIfRunning: false,
        );
      } else if (broken.isNotEmpty) {
        _setStage('修复规则集缓存 ${broken.length} 个');
        for (final RuleSetRef ref in broken) {
          _log('warn', '规则集缓存已损坏或不可用，正在修复：${ref.tag}');
        }
        Future<RuleSetRef> repair(RuleSetRef ref) async {
          try {
            return await updater.repairAndRedownload(ref);
          } catch (e) {
            _log('warn', '规则集缓存修复失败，本次连接先跳过：${ref.tag}（$e）');
            return ref.copyWith(
              clearCache: true,
              lastError: '本地缓存损坏且重新下载失败，已清除',
            );
          }
        }

        final Future<List<RuleSetRef>> repairs =
            Future.wait(broken.map(repair));
        List<RuleSetRef>? repaired;
        try {
          repaired = await repairs.timeout(rulesetBudget);
        } on TimeoutException {
          _log('warn', '规则集缓存修复超过 ${rulesetBudget.inSeconds} 秒，先启动内核，修复后台继续');
          // Late repairs still land in the cache directory; adopt
          // their refs when they finish (and reload once if the
          // kernel is already up without them).
          unawaited(repairs.then((List<RuleSetRef> refs) {
            _adoptRepairedRuleSets(refs);
          }).catchError((Object e) {
            _log('warn', '规则集缓存后台修复失败：$e');
          }));
          // Compile without the broken paths meanwhile.
          repaired = <RuleSetRef>[
            for (final RuleSetRef ref in broken)
              ref.copyWith(
                clearCache: true,
                lastError: '本地缓存损坏，修复中',
              ),
          ];
        }
        _adoptRepairedRuleSets(repaired, reloadIfRunning: false);
      }
    }

    // Adopt cache files already on disk (e.g. a background download
    // from a previous connect finished after the budget expired).
    // checkCached fully parses the candidate: a truncated leftover
    // must not be adopted and handed to the kernel.
    var adopted = false;
    final adoptedSets = <RuleSetRef>[];
    for (final ref in _profile.ruleSets) {
      if (ref.enabled &&
          ref.isRemote &&
          (ref.path == null || ref.path!.isEmpty)) {
        final RuleSetRef candidate =
            ref.copyWith(path: updater.localPathFor(ref));
        final RulesetCacheCheck check = await updater.checkCached(candidate);
        if (check.usable) {
          adoptedSets.add(candidate);
          adopted = true;
          continue;
        }
        if (check.health == RulesetCacheHealth.corrupt) {
          _log('warn', '规则集缓存文件损坏，已忽略：${ref.tag}');
        }
      }
      adoptedSets.add(ref);
    }
    if (adopted) {
      _profile = _profile.copyWith(ruleSets: adoptedSets);
      _persist();
      // Adopted after a scene/policy edit while running: the live
      // config was compiled without these sets, reload once.
      if (connected) _reloadIfRunning();
    }

    final missing = _profile.ruleSets
        .where((r) =>
            r.enabled && r.isRemote && (r.path == null || r.path!.isEmpty))
        .toList();
    if (missing.isEmpty) return;
    if (!allowDownload) {
      // Bundled/disk adoption above already ran; the rest waits
      // for connect (or a manual update) instead of downloading
      // behind a disconnected edit.
      return;
    }
    _setStage('下载规则集 0/${missing.length}');
    // onMerged fires once after the whole batch settles (even
    // past the budget): merge into the *current* profile by tag
    // (preserving edits/additions made while downloading) and
    // hot-reload exactly once for the batch.
    final download = updater.updateAll(
      missing,
      concurrency: 8,
      onProgress: (done, total, tag) {
        if (_kernelState == KernelState.starting) {
          _setStage('下载规则集 $done/$total');
        }
      },
      onMerged: (results, mergedRefs) {
        final Map<String, RuleSetRef> byTag = <String, RuleSetRef>{
          for (final RuleSetRef ref in mergedRefs) ref.tag: ref,
        };
        final int newlyCached = _profile.ruleSets
            .where((ref) =>
                (ref.path == null || ref.path!.isEmpty) &&
                (byTag[ref.tag]?.path?.isNotEmpty ?? false))
            .length;
        _profile = _profile.copyWith(
          ruleSets:
              _profile.ruleSets.map((ref) => byTag[ref.tag] ?? ref).toList(),
        );
        final failed = results.where((r) => r.error != null).length;
        if (failed > 0) {
          _log('warn', '$failed 个规则集下载失败，本次连接先跳过它们');
        }
        _persist();
        notifyListeners();
        // Reload only when the running/starting kernel compiled
        // without these sets. Still in _ensureRuleSetsCached
        // (config not yet compiled) they are picked up by the
        // imminent compile, so no extra reload is queued.
        if (newlyCached > 0 && (connected || _startingConfigCompiled)) {
          _log('info', '$newlyCached 个规则集下载完成，热重载生效');
          _reloadIfRunning();
        }
      },
    );
    unawaited(download.catchError((Object e) {
      _log('warn', '规则集预下载失败，本次连接先跳过远程集：$e');
      return <RulesetUpdateResult>[];
    }));
    try {
      await download.timeout(rulesetBudget);
    } on TimeoutException {
      _log('warn', '规则集预下载超过 ${rulesetBudget.inSeconds} 秒，先启动内核，未缓存的集后台继续下载');
    }
  }

  /// True once the in-flight connect has compiled its config:
  /// rule-sets landing after that point need a hot-reload, sets
  /// landing before it are already in the compiled config.
  bool _startingConfigCompiled = false;

  /// Merge repaired rule-set refs into the current profile by
  /// tag, persist, and (for late background repairs) reload once
  /// when a set became usable again while the kernel is running.
  void _adoptRepairedRuleSets(
    List<RuleSetRef> repaired, {
    bool reloadIfRunning = true,
  }) {
    if (repaired.isEmpty) return;
    final Map<String, RuleSetRef> byTag = <String, RuleSetRef>{
      for (final RuleSetRef ref in repaired) ref.tag: ref,
    };
    final int restored = _profile.ruleSets
        .where((RuleSetRef ref) =>
            (ref.path == null || ref.path!.isEmpty) &&
            (byTag[ref.tag]?.path?.isNotEmpty ?? false))
        .length;
    _profile = _profile.copyWith(
      ruleSets: _profile.ruleSets.map((ref) => byTag[ref.tag] ?? ref).toList(),
    );
    _persist();
    notifyListeners();
    if (reloadIfRunning && restored > 0 && connected) {
      _log('info', '$restored 个规则集缓存已修复，热重载生效');
      _reloadIfRunning();
    }
  }

  /// Profile as compiled: enabled remote sets without a local cache
  /// are disabled for this run so a download failure cannot prevent
  /// the kernel from starting (they retry next connect / update).
  String _warnedUncachedSignature = '';

  RoutingProfile _profileForCompile() {
    final List<RuleSetRef> dropped = _profile.ruleSets
        .where((r) =>
            r.enabled && r.isRemote && (r.path == null || r.path!.isEmpty))
        .toList();
    if (dropped.isEmpty) {
      _warnedUncachedSignature = '';
      return _profile;
    }
    // Never silently lose categories: every dropped set is named
    // (once per distinct set, compile runs on every edit/simulate)
    // so "模板启用了却命中不了" has a visible cause in the log and
    // in hit diagnosis instead of looking like a routing mystery.
    final String signature = dropped.map((RuleSetRef r) => r.tag).join(',');
    if (signature != _warnedUncachedSignature) {
      _warnedUncachedSignature = signature;
      _log(
          'warn',
          '${dropped.length} 个已启用规则集无本地副本，本次编译先跳过'
              '（引用它们的策略不会命中）：'
              '${dropped.map((RuleSetRef r) => r.tag).join('、')}。'
              '正在后台补齐，完成后自动热重载；也可去规则集页手动更新');
    }
    return _profile.copyWith(
      ruleSets: _profile.ruleSets
          .map((r) =>
              r.enabled && r.isRemote && (r.path == null || r.path!.isEmpty)
                  ? r.copyWith(enabled: false)
                  : r)
          .toList(),
    );
  }

  /// Merge newly-added preset categories/policies into a persisted
  /// 全功能模板 profile so existing users gain them without
  /// resetting their edits. (The removed 推荐方案 template is
  /// not migrated: migrateLegacyProfile falls it back to 极简
  /// before this ever sees it.)
  RoutingProfile _mergePresetAdditions(RoutingProfile profile) {
    if (profile.id != 'preset-full') return profile;
    final preset = fullProfile();
    final haveTags = profile.ruleSets.map((r) => r.tag).toSet();
    final havePolicies = profile.policies.map((p) => p.id).toSet();
    final newSets =
        preset.ruleSets.where((r) => !haveTags.contains(r.tag)).toList();
    final newPolicies =
        preset.policies.where((p) => !havePolicies.contains(p.id)).toList();
    // New policies bind purpose pools; heal any such pool an
    // enabled policy needs but the persisted profile lacks, so
    // the binding never dangles. A disabled policy's pool stays
    // out of the list until the policy is enabled.
    final havePools = profile.pools.map((pool) => pool.id).toSet();
    final referencedPools = <String>{
      for (final policy in <FlowPolicy>[...profile.policies, ...newPolicies])
        if (policy.enabled && policy.poolId != null) policy.poolId!,
    };
    final newPools = preset.pools
        .where((pool) =>
            !havePools.contains(pool.id) && referencedPools.contains(pool.id))
        .toList();
    // Refresh tag lists of existing preset policies (new categories
    // joined AI/streaming/social) without touching user choices.
    final presetById = <String, FlowPolicy>{
      for (final p in preset.policies) p.id: p,
    };
    final policies = profile.policies.map((p) {
      final fresh = presetById[p.id];
      if (fresh == null) return p;
      final merged = <String>{
        ...p.flowClass.ruleSetTags,
        ...fresh.flowClass.ruleSetTags,
      }.toList();
      if (merged.length == p.flowClass.ruleSetTags.length) return p;
      return p.copyWith(
        flowClass: p.flowClass.copyWith(ruleSetTags: merged),
      );
    }).toList();
    // Domestic-direct migration for profiles persisted with the
    // old preset order (CN last, mail ports OR): broad proxy
    // categories claimed domestic traffic before 国内直连 ever
    // saw it, and every 993/465 connection was proxied. Move
    // policy-cn to right after policy-private (its new preset
    // slot) when it still sits behind the proxy categories, and
    // switch the preset mail class to AND. Only the untouched
    // preset policies are touched; a user who deliberately
    // reordered CN behind everything gets the new order once —
    // the old order was the bug being fixed.
    final cnAt = policies.indexWhere((p) => p.id == 'policy-cn');
    final privateAt = policies.indexWhere((p) => p.id == 'policy-private');
    if (cnAt >= 0 && privateAt >= 0 && cnAt > privateAt + 1) {
      final cn = policies.removeAt(cnAt);
      policies.insert(privateAt + 1, cn);
    }
    for (var i = 0; i < policies.length; i++) {
      final p = policies[i];
      if (p.id == 'policy-mail' &&
          p.flowClass.logic == FlowLogic.or &&
          p.flowClass.ports.isNotEmpty &&
          p.flowClass.domainSuffixes.isNotEmpty) {
        policies[i] = p.copyWith(
          flowClass: p.flowClass.copyWith(logic: FlowLogic.and),
        );
      }
    }
    if (newSets.isEmpty && newPolicies.isEmpty) {
      return migrateProfileSimpleGroups(profile.copyWith(
        policies: policies,
        pools: <ExitPool>[...profile.pools, ...newPools],
      ));
    }
    // Insert new policies before 国内直连 to keep chain order sane.
    final cnIndex = policies.indexWhere((p) => p.id == 'policy-cn');
    if (cnIndex >= 0) {
      policies.insertAll(cnIndex, newPolicies);
    } else {
      policies.addAll(newPolicies);
    }
    // New sets follow the profile's chosen source.
    final sourcedSets = newSets.map((ref) {
      final url = rulesetUrlFor(
        profile.rulesetSource,
        ref.tag,
        customTemplate: profile.customTemplateForSource(profile.rulesetSource),
      );
      return url == null ? ref : ref.copyWith(url: url);
    }).toList();
    // New preset policies arrive bound to template pools; the
    // migration clones each one its dedicated pool.
    return migrateProfileSimpleGroups(profile.copyWith(
      policies: policies,
      pools: <ExitPool>[...profile.pools, ...newPools],
      ruleSets: <RuleSetRef>[...profile.ruleSets, ...sourcedSets],
    ));
  }

  // -- automation --------------------------------------------------------------

  AutomationEngine? _automation;

  /// The in-app automation runner, created lazily once an enabled
  /// rule exists. Null when there is nothing to execute (which also
  /// keeps idle timers out of tests and first-run UI).
  AutomationEngine? get automation => _automation;

  String _automationRulesJson = '';

  List<AutomationRule> get _automationRules =>
      _app?.settings.automationRules ?? const <AutomationRule>[];

  /// Starts/stops the runner to match the persisted rule set and
  /// re-evaluates immediately after an edit.
  void _syncAutomationRules() {
    if (_app == null || !_loaded) return;
    final String json = jsonEncode(
      _automationRules.map((AutomationRule r) => r.toJson()).toList(),
    );
    final bool changed = json != _automationRulesJson;
    _automationRulesJson = json;
    final bool anyEnabled =
        _automationRules.any((AutomationRule r) => r.enabled);
    if (!anyEnabled) {
      _automation?.stop();
      _automation = null;
      return;
    }
    if (_automation == null) {
      _automation = AutomationEngine(
        rules: () => _automationRules,
        isConnected: () => connected,
        isBusy: () => busy,
        connect: connect,
        disconnect: disconnect,
        log: _log,
        // switchProfile rules ride the existing template channels:
        // selectable presets (five built-ins + 全功能模板） via
        // selectPreset, user rule templates via applyUserScenario,
        // subscription templates via applySubscriptionTemplate
        // (all keep the rollback snapshot). Unknown id = template
        // deleted / removed.
        switchProfile: (String targetId) async {
          if (targetId == _profile.id) return true;
          if (selectablePresetById(targetId) != null) {
            selectPreset(targetId);
            return true;
          }
          for (final RoutingProfile scene in userScenarios) {
            if (scene.id == targetId) {
              applyUserScenario(scene);
              return true;
            }
          }
          for (final SubscriptionTemplate template in subscriptionTemplates) {
            if (template.id == targetId) {
              applySubscriptionTemplate(template);
              return true;
            }
          }
          return false;
        },
        currentProfileId: () => _profile.id,
        onHistory: (AutomationHistoryEntry entry) {
          _app.updateSettings((AppSettings settings) {
            settings.automationHistory.insert(0, entry);
            if (settings.automationHistory.length > 30) {
              settings.automationHistory
                  .removeRange(30, settings.automationHistory.length);
            }
          });
        },
        deviceState: _deviceStateFetcher,
        clock: _clock,
      )..start();
    } else if (changed) {
      _automation!.rulesChanged();
    }
  }

  // -- connection --------------------------------------------------------------

  KernelState _kernelState = KernelState.stopped;
  KernelState get kernelState => _kernelState;
  bool get connected => _kernelState == KernelState.running;
  bool get busy =>
      _kernelState == KernelState.starting ||
      _kernelState == KernelState.stopping;

  String? _lastError;
  String? get lastError => _lastError;

  /// POST_NOTIFICATIONS is requested once per process, before
  /// the first connect (Android 13+); see _connectOnce.
  bool _notificationPermissionRequested = false;

  /// Warnings from the most recent compile (validateCompileInputs
  /// + compileConfigWithWarnings): fail-closed degradations the
  /// UI/log should surface. Empty when the last compile was clean.
  List<CompileIssue> _lastCompileWarnings = const <CompileIssue>[];
  List<CompileIssue> get lastCompileWarnings =>
      List<CompileIssue>.unmodifiable(_lastCompileWarnings);
  String _lastCompileWarningSignature = '';

  String _coreVersion = 'unavailable';
  String get coreVersion => _coreVersion;

  /// Null when the kernel is not merged / has not answered yet.
  /// Raw version as reported by libbox (e.g. `1.15.0-beta.7`);
  /// display surfaces should use [kernelVersionLabel] instead so
  /// the number is never mistaken for the SkyLane app version.
  String? get kernelVersion =>
      _kernelAvailable && _coreVersion != 'unavailable' ? _coreVersion : null;

  /// Kernel version with its `sing-box` prefix for display
  /// (e.g. `sing-box 1.15.0-beta.7`), or null when unavailable.
  String? get kernelVersionLabel {
    final String? version = kernelVersion;
    if (version == null || version.trim().isEmpty) return null;
    return formatKernelVersionLabel(version);
  }

  /// Adds the `sing-box` prefix unless the reported version
  /// already carries it (libbox normally returns the bare number).
  static String formatKernelVersionLabel(String version) {
    final String trimmed = version.trim();
    if (trimmed.toLowerCase().startsWith('sing-box')) return trimmed;
    return 'sing-box $trimmed';
  }

  /// False until the native side answers; the UI uses this to show
  /// "内核未集成" instead of pretending.
  bool _kernelAvailable = false;
  bool get kernelAvailable => _kernelAvailable;

  DateTime? _connectedSince;
  DateTime? get connectedSince => _connectedSince;

  StreamSubscription<KernelEvent>? _eventSub;

  void _subscribeEvents() {
    try {
      _eventSub = KernelChannel.events.listen(
        _onKernelEvent,
        onError: (Object e) {
          // Event channel missing (kernel not merged): connect()
          // reports the error explicitly, but keep a trace.
          _log('warn', '内核事件通道不可用：$e');
        },
      );
    } catch (e) {
      _log('warn', '内核事件通道订阅失败：$e');
    }
  }

  @visibleForTesting
  void debugIngestKernelEvent(KernelEvent event) => _onKernelEvent(event);

  void _onKernelEvent(KernelEvent event) {
    switch (event) {
      case KernelStateEvent(:final state, :final message):
        final KernelState previousState = _kernelState;
        _kernelState = state;
        _kernelAvailable = true;
        if (message != null) _resolveReloadMarker(message);
        if (state == KernelState.running) {
          if (_sessionEnded) {
            _sessionEnded = false;
            _clearSessionStats();
          }
          _connectedSince ??= DateTime.now();
          _lastError = null;
          _connectStage = null;
          _cancelWatchdog();
          _onKernelRunning();
          // Only the first running event of a connect session
          // probes: hot-reload cycles also pass through
          // starting -> running with the same generation, and
          // probing on every reload (mode switch, settings edit,
          // scene change) re-picked the exit far more often than
          // the configured urltest interval.
          if ((_app?.settings.connectProbeEnabled ?? true) &&
              (_exitProbeArmedGeneration != _connectGeneration ||
                  _hasFirstMeasureWork())) {
            // The generation is marked only once the probe is
            // accepted (or due-check satisfied): marking here
            // used to consume the one onOpen chance while the
            // command client was not subscribed yet, the RPC
            // refused, and nothing ever retried.
            unawaited(_probeExitOnOpen(_connectGeneration));
          }
        }
        if (state == KernelState.stopped || state == KernelState.error) {
          _pendingSelectionRestore = null;
          _connectStage = null;
          _trafficReportedThisSession = false;
          _statusFrameGeneration = -1;
          _groupsFrameGeneration = -1;
          _wakeStreamWaiters();
          _cancelWatchdog();
          _onKernelDown(previousState, state, message);
        }
        if (state == KernelState.stopped || state == KernelState.error) {
          _sessionEnded = true;
        }
        if (state == KernelState.stopped) {
          _connectedSince = null;
          _clearSessionStats();
        }
        if (state == KernelState.error && message != null) {
          _lastError = message;
        }
        if (message != null && message.isNotEmpty) {
          _log(state == KernelState.error ? 'error' : 'info', message);
        }
        if (state == KernelState.stopped) {
          // Flush per-day/lifetime totals before the process can
          // die. Engine bookkeeping only: a stop must not rewrite
          // the profile / whole app state.
          _persistEngineState();
        }
        // Connection-state trigger for automation rules.
        final AutomationEngine? automation = _automation;
        if (automation != null) unawaited(automation.check());
      case KernelTrafficEvent(:final stats):
        _noteStreamFrame(status: true);
        _onTraffic(stats);
        // Traffic UI refresh throttle （省电：流量刷新）: totals
        // accumulate on every event inside _onTraffic, listeners
        // only rebuild at the configured cadence.
        if (!_trafficNotifyDue()) return;
      case KernelConnectionsEvent(:final events):
        _onConnectionEvents(events);
      case KernelGroupsEvent(:final groups):
        _noteStreamFrame(status: false);
        _onGroups(groups);
      case KernelLogEvent(:final level, :final message, :final epochMs):
        _resolveReloadMarker(message);
        // DEBUG/TRACE core lines stay out of the UI log unless
        // verbose logs are explicitly on: at debug level the core
        // emits hundreds of lines a minute and every one used to
        // rebuild the whole UI (device jank report 2026-12-28).
        // Native [stage] diagnostics are exempt: they are bounded
        // lifecycle lines and repeats aggregate into one counted
        // entry in _log, so a downgrade to debug stays visible
        // without flooding.
        if (!_verboseCoreLogs &&
            _isVerboseCoreLine(level, message) &&
            !message.contains('[stage]')) {
          return;
        }
        _log(
          level,
          message,
          at: epochMs > 0 ? DateTime.fromMillisecondsSinceEpoch(epochMs) : null,
        );
        // Batch UI refreshes: log bursts coalesce into one
        // notify per 300 ms instead of one per line.
        _scheduleLogNotify();
        return;
    }
    notifyListeners();
  }

  bool get _verboseCoreLogs => _app?.settings.verboseCoreLogs ?? false;

  static bool _isVerboseCoreLine(String level, String message) {
    if (level == 'debug' || level == 'trace') return true;
    // Older/native paths tag every core line info; the embedded
    // sing-box level marker is authoritative then.
    return message.contains(' DEBUG[') ||
        message.contains(' TRACE[') ||
        message.startsWith('[core] DEBUG') ||
        message.startsWith('[core] TRACE');
  }

  Timer? _logNotifyTimer;

  void _scheduleLogNotify() {
    if (_logNotifyTimer?.isActive ?? false) return;
    _logNotifyTimer = Timer(const Duration(milliseconds: 300), () {
      if (!_disposed) notifyListeners();
    });
  }

  /// Human-readable connect stage for the UI (准备授权 / 下载规则集
  /// x/y / 启动内核). Null when not connecting.
  String? _connectStage;
  String? get connectStage => _connectStage;

  void _setStage(String? stage) {
    _connectStage = stage;
    _rulesetStatus = stage;
    notifyListeners();
  }

  /// Lifecycle generation token: bumped by every start/stop
  /// transition. In-flight work (connect awaits, watchdog, heal
  /// timers, health probes) captures it and aborts when stale, so
  /// a superseded start can never orphan a kernel and an old
  /// self-heal timer can never hijack a newer session.
  int _connectGeneration = 0;
  int get lifecycleGeneration => _connectGeneration;

  /// Serialises start/stop transitions: a stop requested while a
  /// start is still handing off runs after it settles (the start
  /// itself aborts early via the generation token), instead of
  /// racing native calls into a wedged half-started kernel.
  Future<void> _lifecycleTail = Future<void>.value();
  int _lifecyclePending = 0;

  Future<T> _enqueueLifecycle<T>(Future<T> Function() op) {
    _lifecyclePending++;
    final Future<T> result = _lifecycleTail.then((_) => op());
    _lifecycleTail = result.then<void>(
      (_) {},
      onError: (Object e) => _log('warn', '连接状态机操作失败：$e'),
    );
    unawaited(result.then<void>((_) => _lifecyclePending--,
        onError: (Object _) => _lifecyclePending--));
    return result;
  }

  /// True between an accepted start and a user disconnect: the
  /// intent self-heal restores after a crash. Cleared by user
  /// stop, VPN denial, preflight failure and budget exhaustion.
  bool _wantConnected = false;

  // -- crash self-heal -------------------------------------------------------

  SelfHealState _selfHealState = SelfHealState.idle;
  SelfHealState get selfHealState => _selfHealState;

  /// Restarts already consumed in the current unstable episode.
  int _selfHealAttempts = 0;
  int get selfHealAttempts => _selfHealAttempts;
  int get selfHealBudget => selfHealBackoff.length;

  Timer? _selfHealTimer;
  Timer? _stableTimer;

  void _cancelSelfHeal() {
    _selfHealTimer?.cancel();
    _selfHealTimer = null;
    if (_selfHealState == SelfHealState.scheduled) {
      _selfHealState = SelfHealState.idle;
    }
  }

  void _resetSelfHealBudget() {
    _cancelSelfHeal();
    _selfHealAttempts = 0;
    _selfHealState = SelfHealState.idle;
  }

  /// Kernel reached running: arm the stability timer (a run that
  /// survives [selfHealStablePeriod] refills the heal budget —
  /// deliberately long, so crash-looping every minute still
  /// exhausts instead of resetting forever), start data-plane
  /// health probing, and flush edits queued during start.
  int _runningArmedGeneration = -1;

  void _onKernelRunning() {
    final int generation = _connectGeneration;
    // A hot-reload cycle (starting -> running) does not bump the
    // connect generation, so its running event looks like a
    // duplicate of the session's first one. Edits queued during
    // that starting window must still flush here — returning
    // early used to drop them silently, leaving the UI banner in
    // "热重载中，等内核受理…" forever with no reload ever sent.
    final bool flushPending = _pendingReloadAfterStart;
    if (flushPending) _pendingReloadAfterStart = false;
    // Due-probe scheduler runs for the whole running session
    // (idempotent per generation; a hot-reload starting window
    // may have stopped it, this running event re-arms it).
    _startProbeScheduler(generation);
    if (_runningArmedGeneration == generation &&
        (_stableTimer?.isActive ?? false)) {
      if (flushPending) {
        _log('info', '启动期间的配置编辑已排队，内核就绪后补发热重载');
        _reloadIfRunning();
      }
      return; // duplicate running event for the same session
    }
    _runningArmedGeneration = generation;
    _stableTimer?.cancel();
    _stableTimer = Timer(selfHealStablePeriod, () {
      if (generation != _connectGeneration || !connected) return;
      if (_selfHealAttempts > 0) {
        _log('info', '内核已稳定运行 ${selfHealStablePeriod.inMinutes} 分钟，自愈预算已恢复');
      }
      _selfHealAttempts = 0;
      if (_selfHealState != SelfHealState.exhausted) {
        _selfHealState = SelfHealState.idle;
      }
    });
    _startHealthProbe(generation);
    if (flushPending) {
      _log('info', '启动期间的配置编辑已排队，内核就绪后补发热重载');
      _reloadIfRunning();
    }
  }

  /// Kernel went down. An unexpected down (crash) while the user
  /// wants to be connected schedules a budgeted restart; a user
  /// stop arrives via stopping / cleared intent and never heals.
  void _onKernelDown(KernelState previous, KernelState state, String? message) {
    _stableTimer?.cancel();
    _runningArmedGeneration = -1;
    _stopHealthProbe();
    _stopProbeScheduler();
    // No running config to resolve credentials against; do not
    // keep presenting its LAN credential to the port.
    clearRunningMixedAuth();
    if (_reloadReceipt.isPending) {
      _setReloadReceipt(
          ReloadReceiptState.rolledBack, message ?? '内核在热重载后退出，已回滚到上一配置');
    }
    final bool unexpected = _wantConnected &&
        (previous == KernelState.running || previous == KernelState.starting);
    if (unexpected) {
      _scheduleSelfHeal(
          state == KernelState.error ? (message ?? '内核异常退出') : '内核意外停止');
    }
  }

  void _scheduleSelfHeal(String reason) {
    if (_selfHealTimer?.isActive ?? false) return; // already counting
    if (_selfHealAttempts >= selfHealBackoff.length) {
      _selfHealState = SelfHealState.exhausted;
      _wantConnected = false;
      _lastError = '内核反复崩溃，自愈预算已用完（${selfHealBackoff.length} 次），'
          '已停止自动重启；请检查配置后手动连接。';
      _log('error', '崩溃自愈触顶：$reason。$_lastError');
      notifyListeners();
      return;
    }
    final Duration delay = selfHealBackoff[_selfHealAttempts];
    _selfHealAttempts++; // consume at schedule time, not on success
    _selfHealState = SelfHealState.scheduled;
    final int generation = _connectGeneration;
    _log(
        'warn',
        '内核崩溃（$reason），${delay.inSeconds} 秒后自动重启'
            '（第 $_selfHealAttempts/${selfHealBackoff.length} 次）');
    _selfHealTimer = Timer(delay, () {
      _selfHealTimer = null;
      // Stale timer (user stopped / manually reconnected since):
      // never hijack the newer session.
      if (generation != _connectGeneration ||
          !_wantConnected ||
          busy ||
          connected) {
        if (_selfHealState == SelfHealState.scheduled) {
          _selfHealState = SelfHealState.idle;
        }
        return;
      }
      _selfHealState = SelfHealState.recovering;
      unawaited(_connectInternal(manual: false));
    });
    notifyListeners();
  }

  // -- data-plane health probe ------------------------------------------------

  Timer? _healthTimer;
  int _healthConsecutiveFailures = 0;
  int get healthConsecutiveFailures => _healthConsecutiveFailures;
  DateTime? _lastHealthOkAt;
  DateTime? get lastHealthOkAt => _lastHealthOkAt;
  bool _dataPlaneDegraded = false;
  bool get dataPlaneDegraded => _dataPlaneDegraded;
  bool _healthSwitchAttempted = false;

  void _startHealthProbe(int generation) {
    _stopHealthProbe();
    if (_profile.mixedPort <= 0) return;
    _healthTimer = Timer.periodic(healthProbeInterval, (_) {
      unawaited(_healthProbeTick(generation));
    });
  }

  void _stopHealthProbe() {
    _healthTimer?.cancel();
    _healthTimer = null;
  }

  Future<void> _healthProbeTick(int generation) async {
    if (generation != _connectGeneration || !connected) return;
    final int port = _profile.mixedPort;
    if (port <= 0) return;
    bool ok;
    try {
      ok = await (_dataPlaneProbe?.call(port) ?? probeMixedPort(port));
    } catch (e) {
      _log('warn', '数据面健康探针异常：$e');
      ok = false;
    }
    if (generation != _connectGeneration || !connected) return;
    if (ok) {
      if (_dataPlaneDegraded) {
        _log('info', '数据面健康探针恢复正常（混合端口 $port）');
      }
      _healthConsecutiveFailures = 0;
      _dataPlaneDegraded = false;
      _healthSwitchAttempted = false;
      _lastHealthOkAt = _clock();
      return;
    }
    _healthConsecutiveFailures++;
    _log('warn', '数据面健康探针失败（混合端口 $port，连续 $_healthConsecutiveFailures 次）');
    if (_healthConsecutiveFailures < healthFailureThreshold) return;
    if (!_dataPlaneDegraded) {
      _dataPlaneDegraded = true;
      _lastError = '数据面无响应：混合端口 $port 连续 '
          '$_healthConsecutiveFailures 次探针失败，正在尝试切换出口。';
      _log('error', _lastError!);
      notifyListeners();
    }
    if (!_healthSwitchAttempted) {
      // First remedy: force a urltest sweep so auto pools switch
      // away from a dead exit before blaming the kernel itself.
      // Manual pins never enter that sweep, so they get a
      // directed fault retest instead (TCP probe of the pinned
      // node, twice — a wedged kernel must not be read as a dead
      // node through the very inbound that just failed).
      _healthSwitchAttempted = true;
      unawaited(_probeCurrentExit(force: true));
      unawaited(checkManualFailover(trigger: '数据面健康探针失败'));
    } else if (_healthConsecutiveFailures >= healthFailureThreshold * 2 &&
        _wantConnected) {
      // Still dead after a switch attempt: treat as a wedged
      // kernel and spend self-heal budget on a restart.
      _log('error', '数据面持续无响应，触发内核自愈重启');
      _healthConsecutiveFailures = 0;
      _dataPlaneDegraded = false;
      _healthSwitchAttempted = false;
      _stopHealthProbe();
      _stableTimer?.cancel();
      _runningArmedGeneration = -1;
      _kernelState = KernelState.error;
      unawaited(KernelChannel.stop().catchError((Object e) {
        _log('warn', '自愈重启前停止内核失败：$e');
        return false;
      }));
      _scheduleSelfHeal('数据面探针持续失败');
      notifyListeners();
    }
  }

  Timer? _startWatchdog;

  void _cancelWatchdog() {
    _startWatchdog?.cancel();
    _startWatchdog = null;
  }

  /// After the start request is accepted the kernel must report
  /// running/error via events. Poll getStatus as a fallback (an
  /// event emitted before the sink attached would be dropped) and
  /// fail loudly on timeout: never sit in "启动中" forever.
  void _armStartWatchdog(int generation) {
    _cancelWatchdog();
    final deadline = DateTime.now().add(startTimeout);
    var pollFailuresLogged = false;
    _startWatchdog = Timer.periodic(const Duration(seconds: 2), (timer) {
      if (generation != _connectGeneration ||
          _kernelState != KernelState.starting) {
        timer.cancel();
        return;
      }
      unawaited(() async {
        try {
          final status = await KernelChannel.getStatus()
              .timeout(const Duration(seconds: 3));
          if (generation != _connectGeneration ||
              _kernelState != KernelState.starting) {
            return;
          }
          if (status.state == KernelState.running ||
              status.state == KernelState.error ||
              status.state == KernelState.stopped) {
            _onKernelEvent(KernelStateEvent(
              status.state,
              status.state == KernelState.error ? '内核启动失败（状态轮询）' : null,
            ));
            return;
          }
        } catch (e) {
          if (!pollFailuresLogged) {
            pollFailuresLogged = true;
            _log('warn', '启动看门狗状态轮询失败（将按超时处理）：$e');
          }
        }
        if (DateTime.now().isAfter(deadline) &&
            generation == _connectGeneration &&
            _kernelState == KernelState.starting) {
          timer.cancel();
          _kernelState = KernelState.error;
          _connectStage = null;
          _lastError = '内核启动超时（${startTimeout.inSeconds} 秒无响应）：'
              '请到设置 → 日志中心查看，或重启 App 后重试。';
          _log('error', _lastError!);
          notifyListeners();
          unawaited(KernelChannel.stop().catchError((Object e) {
            _log('warn', '启动超时后停止内核失败：$e');
            return false;
          }));
          if (_wantConnected) _scheduleSelfHeal('内核启动超时');
        }
      }());
    });
  }

  /// Compile the current profile and hand it to the kernel.
  /// Returns true only when the kernel accepted the start request;
  /// the running state itself arrives via events. A manual connect
  /// refills the self-heal budget.
  /// Mode label for the native notification / QS tile:
  /// 直连 / 全局 for the preset profiles, 规则 · 方案名 otherwise.
  String get notificationModeLabel => switch (_profile.id) {
        'preset-direct' => '直连',
        'preset-global' => '全局',
        _ => '规则 · ${_profile.name}',
      };

  /// Current-exit label for the native notification / QS tile.
  /// Resolved through the same [primaryPool] + [currentExitOf]
  /// the home current-exit card uses, so the notification can
  /// never name a different exit than the home page: manual /
  /// kernel / chain picks name the node, 直连/拦截 name the
  /// sentinel, a merely predicted auto pick stays 自动选择
  /// (never dressed up as the kernel's choice), and an empty
  /// pool reads 暂无可用出口 — never 直连, which would claim
  /// traffic leaves directly when it is in fact rejected.
  /// A final-direct scene with no enabled proxy policy is
  /// genuinely all-direct and reads 直连.
  String get notificationExitLabel {
    final bool anyProxyPolicy = _profile.policies.any(
      (FlowPolicy p) => p.enabled && p.action.type == FlowActionType.route,
    );
    if (_profile.finalDirect && !anyProxyPolicy) return '直连';
    final ExitPool? pool = primaryPool;
    if (pool == null) return '暂无可用出口';
    final CurrentExit current = currentExitOf(pool);
    return switch (current.basis) {
      CurrentExitBasis.direct => '直连',
      CurrentExitBasis.reject => '拦截',
      CurrentExitBasis.manual ||
      CurrentExitBasis.kernel ||
      CurrentExitBasis.lastKernel ||
      CurrentExitBasis.chainLastHop =>
        current.node?.name ?? '自动选择（${pool.name}）',
      CurrentExitBasis.predicted => '自动选择（${pool.name}）',
      CurrentExitBasis.none =>
        poolMembers(pool).isEmpty && !pool.includeDirect && !pool.includeReject
            ? '暂无可用出口（${pool.name}）'
            : '自动选择（${pool.name}）',
    };
  }

  String? _lastNotificationLabels;

  /// Push fresh 出口/模式 labels to the native notification /
  /// QS tile when they changed while connected (auto pool
  /// re-picked, manual live switch, scene change). Start/reload
  /// already carry labels; without this the shade kept naming
  /// the exit from connect time.
  void _syncNotificationLabels() {
    if (!connected) return;
    final String labels =
        '${_profile.name}\u0000$notificationExitLabel\u0000$notificationModeLabel';
    if (labels == _lastNotificationLabels) return;
    _lastNotificationLabels = labels;
    unawaited(KernelChannel.updateNotificationLabels(
      profileName: _profile.name,
      exitName: notificationExitLabel,
      modeLabel: notificationModeLabel,
    ));
  }

  Future<bool> connect() => _connectInternal(manual: true);

  Future<bool> _connectInternal({required bool manual}) {
    if (busy || connected) return Future<bool>.value(connected);
    if (manual) _resetSelfHealBudget();
    final int tokenAtCall = _connectGeneration;
    return _enqueueLifecycle<bool>(() async {
      // Superseded while queued (a stop landed after this call):
      // do not start an orphan kernel behind the user's back.
      if (tokenAtCall != _connectGeneration) return false;
      if (busy || connected) return connected;
      return _connectOnce();
    });
  }

  Future<bool> _connectOnce() async {
    final needsProxy = !_profile.finalDirect ||
        _profile.policies.any(
          (p) => p.enabled && p.action.type == FlowActionType.route,
        );
    if (needsProxy && _nodes.isEmpty) {
      _kernelState = KernelState.error;
      _lastError = '尚未导入节点：先在代理页添加订阅或节点，再连接。';
      _log('error', _lastError!);
      notifyListeners();
      return false;
    }

    final generation = ++_connectGeneration;
    bool cancelled() => generation != _connectGeneration;
    // New session: no status frame yet, whatever the previous
    // session reported.
    _trafficReportedThisSession = false;
    _kernelState = KernelState.starting;
    _startingConfigCompiled = false;
    _lastError = null;
    _setStage('准备 VPN 授权');

    try {
      // Android 13+ notification permission, asked once before
      // the first connect so the foreground-service notification
      // is actually visible. Denial never blocks connecting.
      if (!_notificationPermissionRequested) {
        _notificationPermissionRequested = true;
        final bool? granted =
            await KernelChannel.requestNotificationPermission();
        if (cancelled()) return false;
        if (granted == false) {
          _log('warn', '通知权限未授予：连接通知可能不显示，可在系统设置中开启');
        }
      }
      // VPN permission first: the system dialog must appear
      // immediately, not after minutes of rule-set downloads.
      // prepareVpn waits for the user's decision in the system
      // dialog; on grant this connect() continues automatically
      // (one tap total, like the official client). No short
      // timeout: the user may take a while to decide.
      final prepared = await KernelChannel.prepareVpn();
      if (cancelled()) return false;
      if (!prepared) {
        _wantConnected = false;
        _kernelState = KernelState.stopped;
        _connectStage = null;
        _lastError = 'VPN 授权已取消，未连接。';
        _log('warn', _lastError!);
        notifyListeners();
        return false;
      }
      await _ensureRuleSetsCached();
      if (cancelled()) return false;
      // Fresh random local-proxy credentials for this kernel
      // start (copyable local + internal probe, rotated
      // together): the config compiled below embeds them and
      // every internal client reads the same process-wide
      // values, so they stay in sync. Rotating only here (not
      // on hot reload) keeps a running session's credentials
      // stable.
      rotateLocalProxyCredentials();
      _setStage('编译配置');
      await _sanitizeRulesetPaths();
      if (cancelled()) return false;
      final ({String? json, List<String> problems}) compiled =
          _compileChecked();
      if (compiled.json == null) {
        // Bad config never touches the kernel.
        _wantConnected = false;
        _kernelState = KernelState.error;
        _connectStage = null;
        _lastError = '配置预检未通过，未启动内核：${compiled.problems.join('；')}';
        _log('error', _lastError!);
        notifyListeners();
        return false;
      }
      _startingConfigCompiled = true;
      _setStage('启动内核');
      final accepted = await KernelChannel.start(
        compiled.json!,
        profileName: _profile.name,
        exitName: notificationExitLabel,
        modeLabel: notificationModeLabel,
      ).timeout(const Duration(seconds: 15));
      if (cancelled()) {
        unawaited(KernelChannel.stop().catchError((Object e) {
          _log('warn', '取消启动后停止内核失败：$e');
          return false;
        }));
        return false;
      }
      _kernelAvailable = true;
      if (!accepted) {
        _kernelState = KernelState.error;
        _connectStage = null;
        _lastError = '内核拒绝启动（配置未被接受）';
        _log('error', _lastError!);
        notifyListeners();
        return false;
      }
      _wantConnected = true;
      _registerRunningMixedAuth();
      if (_selfHealState == SelfHealState.recovering) {
        _selfHealState = SelfHealState.idle;
      }
      _log('info', '内核启动请求已受理（方案：${_profile.name}），等待内核就绪');
      _armStartWatchdog(generation);
      notifyListeners();
      return true;
    } on TimeoutException {
      if (cancelled()) return false;
      _kernelState = KernelState.error;
      _connectStage = null;
      _lastError = '内核通道响应超时：请重启 App 后重试。';
      _log('error', _lastError!);
      notifyListeners();
      return false;
    } on MissingPluginException {
      if (cancelled()) return false;
      _kernelAvailable = false;
      _wantConnected = false;
      _kernelState = KernelState.error;
      _connectStage = null;
      _lastError = '内核未集成：当前构建不含 sing-box 内核（libbox），'
          '连接功能待内核合并后可用。';
      _log('error', _lastError!);
      notifyListeners();
      return false;
    } on PlatformException catch (e) {
      if (cancelled()) return false;
      _kernelState = KernelState.error;
      _connectStage = null;
      _lastError = '内核启动失败：${e.message ?? e.code}';
      _log('error', _lastError!);
      notifyListeners();
      return false;
    } catch (e) {
      if (cancelled()) return false;
      _kernelState = KernelState.error;
      _connectStage = null;
      _lastError = '连接失败：$e';
      _log('error', _lastError!);
      notifyListeners();
      return false;
    }
  }

  Future<void> disconnect() async {
    if (_kernelState == KernelState.stopped && _lifecyclePending == 0) {
      return;
    }
    // Preempt immediately: bump the token so an in-flight start
    // aborts at its next await, cancel heal/health, then serialise
    // the actual stop behind the start's settle.
    _connectGeneration++;
    _wantConnected = false;
    _cancelSelfHeal();
    _stableTimer?.cancel();
    _stopHealthProbe();
    _stopProbeScheduler();
    _cancelWatchdog();
    _connectStage = null;
    _pendingReloadAfterStart = false;
    if (_kernelState == KernelState.starting ||
        _kernelState == KernelState.running) {
      _kernelState = KernelState.stopping;
    }
    notifyListeners();
    final Future<void> stop = _enqueueLifecycle<void>(_disconnectOnce);
    try {
      // A start wedged in the VPN dialog must not wedge the stop
      // forever: after the grace period force the stop anyway
      // (the queued stop later re-runs idempotently, and the
      // stale start's own cancel path stops any orphan).
      await stop.timeout(const Duration(seconds: 12));
    } on TimeoutException {
      _log('warn', '停止排队超时，直接向内核发出停止');
      unawaited(KernelChannel.stop().catchError((Object e) {
        _log('warn', '强制停止内核失败：$e');
        return false;
      }));
    }
  }

  Future<void> _disconnectOnce() async {
    try {
      await KernelChannel.stop().timeout(const Duration(seconds: 10));
      _kernelState = KernelState.stopped;
      _connectedSince = null;
    } on MissingPluginException catch (e) {
      _log('warn', '断开时内核通道不存在，按已停止处理：$e');
      _kernelAvailable = false;
      _kernelState = KernelState.stopped;
      _connectedSince = null;
    } on TimeoutException {
      _kernelState = KernelState.error;
      _lastError = '断开超时：内核无响应，请重启 App。';
      _log('error', _lastError!);
    } catch (e) {
      _kernelState = KernelState.error;
      _lastError = '断开失败：$e';
      _log('error', _lastError!);
    }
    notifyListeners();
  }

  Future<void> toggleConnection() =>
      connected || busy ? disconnect() : connect();

  /// Probe the native side once (core version / availability).
  Future<void> refreshKernelInfo() async {
    try {
      _coreVersion = await KernelChannel.getCoreVersion();
      _kernelAvailable = _coreVersion != 'unavailable';
      final status = await KernelChannel.getStatus();
      _kernelState = status.state;
      if (status.state == KernelState.running) {
        _connectedSince ??=
            DateTime.fromMillisecondsSinceEpoch(status.sinceEpochMs);
        // Adopted a kernel started outside this session (boot
        // recovery): treat as wanted so a crash self-heals.
        _wantConnected = true;
        // That kernel resumed the saved config, whose loopback
        // inbounds carry the credentials from the session that
        // compiled it — not this process's fresh random ones.
        // Adopt both saved passwords (copyable local + internal
        // probe) so internal proxy clients (exit probe,
        // subscription/rule-set fetch) authenticate against the
        // running kernel instead of failing until the next
        // reconnect, and register the saved config's
        // mixed-inbound mode (LAN credential when LAN sharing
        // widened the port) with the unified resolver. A
        // pre-split saved config migrates inside the adopt
        // (probe takes the shared password until next rotation).
        final saved = await KernelChannel.savedLocalProxyCredentials();
        if (saved != null) {
          adoptLocalProxyCredentials(
            localPassword: saved.localPassword,
            probePassword: saved.probePassword,
          );
          if (saved.mixedPort != null) {
            registerRunningMixedAuth(
              mixedPort: saved.mixedPort!,
              lanUsername: saved.lanUsername,
              lanPassword: saved.lanPassword,
            );
          } else {
            _registerRunningMixedAuth();
          }
        } else {
          // Older native side: single-password readback only.
          adoptLocalProxyPassword(
            await KernelChannel.savedLocalProxyPassword(),
          );
          _registerRunningMixedAuth();
        }
        _onKernelRunning();
      }
    } on MissingPluginException catch (e) {
      _log('warn', '内核信息查询失败（内核未集成）：$e');
      _kernelAvailable = false;
      _coreVersion = 'unavailable';
    } catch (e) {
      _log('warn', '内核信息查询失败：$e');
      _kernelAvailable = false;
    }
    notifyListeners();
  }

  bool _reloadInFlight = false;
  bool _reloadQueued = false;

  /// Group selections snapshotted before a hot reload; selector
  /// picks are restored once on the first groups report after it
  /// (the kernel resets them to the compiled defaults on reload).
  /// One-shot: consumed by that first report, never re-armed by
  /// the restore itself, so it cannot loop.
  Map<String, String>? _pendingSelectionRestore;

  /// Edits made while the kernel is still starting: coalesced
  /// here and flushed as one reload when running arrives, instead
  /// of being dropped (the start compiled the pre-edit profile).
  bool _pendingReloadAfterStart = false;
  bool get pendingReloadAfterStart => _pendingReloadAfterStart;

  int _reloadGeneration = 0;
  ReloadReceipt _reloadReceipt = ReloadReceipt(
    state: ReloadReceiptState.idle,
    generation: 0,
    at: DateTime.fromMillisecondsSinceEpoch(0),
  );
  ReloadReceipt get lastReloadReceipt => _reloadReceipt;
  Timer? _reloadAckTimer;

  /// Max wait for the platform to accept one reload hand-off;
  /// also the extra budget a [ReloadReceiptState.requested]
  /// receipt gets on top of [reloadAckTimeout] before it times
  /// out (sanitize + compile + this hand-off precede the ack).
  static const Duration _reloadStartTimeout = Duration(seconds: 15);

  /// Generation whose config has actually been handed to
  /// [KernelChannel.start]. A native applied/rolled-back marker
  /// may beat the method-channel reply back to Dart; it resolves
  /// the receipt only once its generation was dispatched, so a
  /// stale marker from the previous reload cannot fake-apply a
  /// pass that is still compiling.
  int _reloadDispatchedGeneration = -1;

  void _setReloadReceipt(ReloadReceiptState state, [String? message]) {
    _reloadAckTimer?.cancel();
    _reloadAckTimer = null;
    _reloadReceipt = ReloadReceipt(
      state: state,
      generation: _reloadGeneration,
      at: _clock(),
      message: message,
    );
    // An in-flight reload can land after dispose; recording the
    // receipt is harmless, notifying a disposed notifier is not.
    if (!_disposed) notifyListeners();
  }

  /// Mark a queued/pending reload as requested so the UI has a
  /// pending receipt (with an ack timeout behind it) instead of
  /// an indefinite "热重载中" with nothing to resolve it. Never
  /// downgrades an already-accepted receipt.
  void _markReloadRequested() {
    if (_reloadReceipt.isPending) return;
    _setReloadReceipt(ReloadReceiptState.requested, _profile.name);
    _armReloadAckTimeout(_reloadGeneration,
        after: reloadAckTimeout + _reloadStartTimeout);
  }

  /// Native applied/rolled-back markers (log or state message).
  /// Only resolves a pending receipt whose config was already
  /// dispatched (or accepted); stale markers with no reload in
  /// flight are ignored.
  void _resolveReloadMarker(String message) {
    if (!_reloadReceipt.isPending) return;
    if (_reloadReceipt.state == ReloadReceiptState.requested &&
        _reloadDispatchedGeneration != _reloadReceipt.generation) {
      return;
    }
    final String m = message.toLowerCase();
    if (message.contains('配置已回滚') ||
        m.contains('reload rolled back') ||
        m.contains('config rolled back')) {
      _lastError = '配置热重载失败，内核已回滚到上一配置';
      _log('error', _lastError!);
      _setReloadReceipt(ReloadReceiptState.rolledBack, message);
    } else if (message.contains('配置已应用') ||
        message.contains('热重载已生效') ||
        m.contains('reload applied') ||
        m.contains('config applied')) {
      _log('info', '配置热重载已生效');
      _setReloadReceipt(ReloadReceiptState.applied, message);
    }
  }

  void _armReloadAckTimeout(int generation, {Duration? after}) {
    final Duration budget = after ?? reloadAckTimeout;
    _reloadAckTimer?.cancel();
    _reloadAckTimer = Timer(budget, () {
      if (_reloadGeneration != generation || !_reloadReceipt.isPending) {
        return;
      }
      _log(
          'warn',
          '配置热重载 ${budget.inSeconds} 秒内未收到生效回执，'
              '请留意实际出口是否已切换');
      _setReloadReceipt(
          ReloadReceiptState.timedOut, '等待生效回执超时（${budget.inSeconds} 秒）');
    });
  }

  /// Validate + compile + preflight. Returns the JSON only when
  /// validation has no errors and the compiled config passes;
  /// a failing config must never reach a running kernel (it
  /// would take the working tunnel down with it). Warnings are
  /// recorded in [lastCompileWarnings] and logged once per
  /// distinct warning set.
  ({String? json, List<String> problems}) _compileChecked() {
    final Map<String, String> detours = _nodeDetours;
    final CompileOptions options = compileOptions;
    // Pre-start validation against the real profile (errors block
    // start / hot-reload before the kernel is touched), then
    // compile the run profile (uncached remote sets disabled)
    // with warnings. Warnings land in state + log, de-duplicated
    // by signature so repeated reloads do not spam the log.
    final List<CompileIssue> issues = validateCompileInputs(
      _profile,
      _nodes,
      detourByNodeId: detours,
      chainHopsByNodeId: _nodeChainHops,
      options: options,
    );
    final CompileResult result = compileConfigWithWarnings(
      _profileForCompile(),
      _nodes,
      detourByNodeId: detours,
      chainHopsByNodeId: _nodeChainHops,
      options: options,
    );
    final Set<String> seenWarnings = <String>{};
    final List<CompileIssue> warnings = <CompileIssue>[
      for (final CompileIssue issue in <CompileIssue>[
        ...issues.where((CompileIssue i) => !i.isError),
        ...result.warnings,
      ])
        if (seenWarnings.add('${issue.code}|${issue.subjectId ?? ''}')) issue,
    ];
    _lastCompileWarnings = warnings;
    final String signature = warnings
        .map((CompileIssue i) => '${i.code}|${i.subjectId ?? ''}|${i.message}')
        .join('\n');
    if (signature != _lastCompileWarningSignature) {
      _lastCompileWarningSignature = signature;
      for (final CompileIssue warning in warnings) {
        _log('warn', '配置警告：${warning.message}');
      }
    }
    final List<String> problems = <String>[
      for (final CompileIssue issue in issues)
        if (issue.isError) issue.message,
      ...validateCompiledConfig(result.config),
      ...?_configPreflight?.call(result.config),
    ];
    if (problems.isNotEmpty) return (json: null, problems: problems);
    return (json: jsonEncode(result.config), problems: const <String>[]);
  }

  /// Local structural preflight for a compiled sing-box config:
  /// the failures that make the kernel reject (or crash on) a
  /// config — duplicate/empty tags, dangling detour/final/DNS
  /// references, detour cycles, clashing inbound ports, local
  /// rule-sets without a path. Pure and synchronous; the compiler
  /// may later supply a deeper validator via [ConfigPreflight].
  @visibleForTesting
  static List<String> validateCompiledConfig(Map<String, dynamic> config) {
    final List<String> problems = <String>[];
    List<Map<String, dynamic>> mapsOf(Object? raw) => raw is List
        ? raw
            .whereType<Map>()
            .map((e) => e.map((k, v) => MapEntry(k.toString(), v)))
            .toList()
        : <Map<String, dynamic>>[];

    final List<Map<String, dynamic>> outbounds = mapsOf(config['outbounds']);
    final List<Map<String, dynamic>> endpoints = mapsOf(config['endpoints']);
    if (outbounds.isEmpty && endpoints.isEmpty) {
      problems.add('配置没有任何出口（outbounds 为空）');
    }
    final Set<String> tags = <String>{};
    final Map<String, String> detourOf = <String, String>{};
    for (final Map<String, dynamic> outbound in <Map<String, dynamic>>[
      ...outbounds,
      ...endpoints,
    ]) {
      final String tag = '${outbound['tag'] ?? ''}';
      if (tag.isEmpty) {
        problems.add('存在无 tag 的出口');
        continue;
      }
      if (!tags.add(tag)) problems.add('出口 tag 重复：$tag');
      final Object? detour = outbound['detour'];
      if (detour is String && detour.isNotEmpty) detourOf[tag] = detour;
      final Object? members = outbound['outbounds'];
      if (members is List && members.isEmpty) {
        problems.add('出口组 $tag 没有成员');
      }
    }
    detourOf.forEach((String tag, String detour) {
      if (detour == tag) {
        problems.add('出口 $tag 的 detour 指向自己');
      } else if (!tags.contains(detour)) {
        problems.add('出口 $tag 的 detour 指向不存在的 $detour');
      }
    });
    // Detour cycles would loop the kernel dialer.
    for (final String start in detourOf.keys) {
      final Set<String> seen = <String>{start};
      String? cursor = detourOf[start];
      while (cursor != null) {
        if (!seen.add(cursor)) {
          problems.add('detour 链存在环（涉及 $start）');
          break;
        }
        cursor = detourOf[cursor];
      }
    }
    final Map<String, dynamic> route =
        config['route'] is Map ? mapsOf(<Object?>[config['route']]).first : {};
    final Object? finalTag = route['final'];
    if (finalTag is String && finalTag.isNotEmpty && !tags.contains(finalTag)) {
      problems.add('route.final 指向不存在的出口 $finalTag');
    }
    final Set<String> ruleSetTags = <String>{};
    for (final Map<String, dynamic> ref in mapsOf(route['rule_set'])) {
      final String tag = '${ref['tag'] ?? ''}';
      if (tag.isEmpty || !ruleSetTags.add(tag)) {
        problems.add('规则集 tag 为空或重复：$tag');
      }
      if (ref['type'] == 'local' && ('${ref['path'] ?? ''}').isEmpty) {
        problems.add('本地规则集 $tag 缺少 path');
      }
    }
    final Set<int> inboundPorts = <int>{};
    for (final Map<String, dynamic> inbound in mapsOf(config['inbounds'])) {
      final Object? port = inbound['listen_port'];
      if (port is num) {
        final int p = port.toInt();
        if (p < 1 || p > 65535) {
          problems.add('入站 ${inbound['tag']} 端口不合法：$p');
        } else if (!inboundPorts.add(p)) {
          problems.add('入站端口冲突：$p');
        }
      }
    }
    final Map<String, dynamic> dns =
        config['dns'] is Map ? mapsOf(<Object?>[config['dns']]).first : {};
    final Set<String> dnsTags = <String>{
      for (final Map<String, dynamic> server in mapsOf(dns['servers']))
        '${server['tag'] ?? ''}',
    };
    final Object? dnsFinal = dns['final'];
    if (dnsFinal is String &&
        dnsFinal.isNotEmpty &&
        !dnsTags.contains(dnsFinal)) {
      problems.add('dns.final 指向不存在的 DNS 服务器 $dnsFinal');
    }
    return problems;
  }

  /// Verify cached rule-set files before compiling: a missing or
  /// corrupt (.srs magic mismatch) cache path is cleared so the
  /// set falls back to remote/skipped instead of handing the
  /// kernel a path that kills it on load. Returns how many paths
  /// were cleared.
  Future<int> _sanitizeRulesetPaths() async {
    var cleared = 0;
    final List<RuleSetRef> next = <RuleSetRef>[];
    for (final RuleSetRef ref in _profile.ruleSets) {
      final String? path = ref.path;
      if (path == null || path.isEmpty) {
        next.add(ref);
        continue;
      }
      var ok = false;
      try {
        final File file = File(path);
        if (await file.exists() && await file.length() > 4) {
          final List<int> head = await file.openRead(0, 4).first;
          // .srs magic "SRS" + version byte; source-format sets
          // (json/text) only need to be non-empty.
          ok = ref.format != 'binary' ||
              (head.length >= 3 &&
                  head[0] == 0x53 &&
                  head[1] == 0x52 &&
                  head[2] == 0x53);
        }
      } catch (e) {
        _log('warn', '规则集缓存校验失败（${ref.tag}）：$e');
      }
      if (ok) {
        next.add(ref);
      } else {
        cleared++;
        _log('warn', '规则集缓存已损坏或丢失，已清除本地路径：${ref.tag}');
        next.add(ref.copyWith(clearCache: true, lastError: '本地缓存损坏，已清除'));
      }
    }
    if (cleared > 0) {
      _profile = _profile.copyWith(ruleSets: next);
      _persist();
      notifyListeners();
    }
    return cleared;
  }

  /// Hot-reload the running kernel after an edit. Coalesced:
  /// edits during a reload queue one more pass with the latest
  /// profile; edits during start queue behind the start and flush
  /// on running. The receipt distinguishes accepted / applied /
  /// rolled-back / timed-out; preflight failure never touches
  /// the running kernel.
  void _reloadIfRunning() {
    if (_kernelState == KernelState.starting) {
      _pendingReloadAfterStart = true;
      _markReloadRequested();
      return;
    }
    if (!connected) return;
    if (_reloadInFlight) {
      _reloadQueued = true;
      _markReloadRequested();
      return;
    }
    _reloadInFlight = true;
    unawaited(() async {
      var rerunQueued = false;
      try {
        do {
          _reloadQueued = false;
          // Snapshot before this pass compiles/dispatches: manual
          // groups whose new configuration already prescribes a
          // different pick are excluded (new manual choice wins),
          // everything else is restored after the reload lands.
          _pendingSelectionRestore = null;
          final Map<String, String> desiredManual = _desiredManualSelections();
          final Map<String, String> selectionSnapshot = <String, String>{
            for (final MapEntry<String, String> e in _groupSelections.entries)
              if (desiredManual[e.key] == null ||
                  desiredManual[e.key] == e.value)
                e.key: e.value,
          };
          final int generation = ++_reloadGeneration;
          final String sceneName = _profile.name;
          // Pending receipt from pass start: sanitize/compile can
          // take a while, and the UI banner keys off this receipt
          // instead of scanning log text for an outcome line.
          _setReloadReceipt(ReloadReceiptState.requested, sceneName);
          _armReloadAckTimeout(generation,
              after: reloadAckTimeout + _reloadStartTimeout);
          await _sanitizeRulesetPaths();
          if (!connected) {
            // Never break silently: a starting kernel flushes
            // this edit on running; a stopped/errored one ends
            // the receipt so the banner cannot hang in 热重载中.
            if (_kernelState == KernelState.starting) {
              _pendingReloadAfterStart = true;
            } else {
              _lastError = '内核已停止，配置热重载未执行（$sceneName）';
              _log('warn', _lastError!);
              _setReloadReceipt(ReloadReceiptState.rejected, _lastError);
            }
            break;
          }
          final ({String? json, List<String> problems}) compiled =
              _compileChecked();
          if (compiled.json == null) {
            _lastError = '配置预检未通过，运行中的内核未受影响：${compiled.problems.join('；')}';
            _log('error', _lastError!);
            _setReloadReceipt(ReloadReceiptState.preflightFailed, _lastError);
            // A queued newer edit may pass preflight; let the
            // loop condition decide instead of dropping it.
            continue;
          }
          _reloadDispatchedGeneration = generation;
          final bool accepted = await KernelChannel.start(
            compiled.json!,
            profileName: sceneName,
            exitName: notificationExitLabel,
            modeLabel: notificationModeLabel,
          ).timeout(_reloadStartTimeout);
          // The native marker can beat this reply and already
          // resolve the receipt to applied/rolledBack; the late
          // accepted/rejected must not overwrite that terminal
          // state back into a pending one nobody resolves.
          final bool markerResolved = _reloadReceipt.generation == generation &&
              !_reloadReceipt.isPending;
          // The accepted config is the running one now (unless
          // it already rolled back): internal clients must
          // resolve credentials against its mixed-inbound mode,
          // e.g. LAN sharing newly occupying the port.
          if (accepted &&
              !(markerResolved &&
                  _reloadReceipt.state == ReloadReceiptState.rolledBack)) {
            _registerRunningMixedAuth();
          }
          if ((accepted ||
                  (markerResolved &&
                      _reloadReceipt.state == ReloadReceiptState.applied)) &&
              selectionSnapshot.isNotEmpty) {
            _pendingSelectionRestore = selectionSnapshot;
          }
          if (markerResolved) {
            // Terminal receipt already recorded by the marker.
          } else if (accepted) {
            _log('info', '配置热重载已受理（$sceneName），等待内核生效回执');
            _setReloadReceipt(ReloadReceiptState.accepted, sceneName);
            _armReloadAckTimeout(generation);
          } else {
            _lastError = '配置热重载未被内核受理（$sceneName）';
            _log('error', _lastError!);
            _setReloadReceipt(ReloadReceiptState.rejected, _lastError);
          }
        } while (_reloadQueued && connected);
        if (_reloadQueued) {
          // Queued edit, but the kernel left `running` (the
          // accepted reload itself flips it to starting): hand
          // the edit to the pending-after-start flush instead of
          // dropping it with the loop exit.
          _reloadQueued = false;
          if (connected) {
            rerunQueued = true;
          } else if (_kernelState == KernelState.starting) {
            _pendingReloadAfterStart = true;
          } else if (!_reloadReceipt.isPending) {
            _lastError = '内核已停止，排队的配置热重载未执行';
            _log('warn', _lastError!);
            _setReloadReceipt(ReloadReceiptState.rejected, _lastError);
          }
        }
      } catch (e) {
        if (_reloadReceipt.isPending) {
          _lastError = '配置热重载失败：$e';
          _log('error', _lastError!);
          _setReloadReceipt(ReloadReceiptState.rejected, _lastError);
        }
      } finally {
        _reloadInFlight = false;
      }
      if (!_disposed) notifyListeners();
      if (rerunQueued && !_disposed) _reloadIfRunning();
    }());
  }

  // -- 测速规则 / 流量刷新 --------------------------------------------------
  // Kernel urltest goes idle after ~30 min without traffic
  // through a group, so a no-traffic auto pool would never
  // re-probe on its interval. The app-side due-probe scheduler
  // below closes that gap: while running, a tick due-checks
  // every urltest pool against the ledger (interval =
  // _effectivePoolInterval, the same 测速规则 the kernel uses)
  // and sweeps the due ones merged; returning to the foreground
  // 补测s all due pools immediately. A pool enters
  // urltestPoolIds when its OWN mode is a urltest mode;
  // purely manual and chain pools never enter, so they are
  // never auto-probed, whatever legacy selector a bound rule
  // still stores. The delay ledger is global per node + probe
  // URL (see _nodeProbeLedger): already-measured results are
  // referenced by every pool sharing the node, never re-probed
  // until they expire under the user's settings — only an
  // explicit manual 测速 forces a fresh round.
  // 连接后自动测速 (connectProbeEnabled) only gates the
  // connect / foreground exit direct probe, not this interval
  // schedule — the kernel itself would probe on the same
  // interval whenever traffic flows.

  bool _probingCurrentExit = false;
  String? _probingExitPoolId;

  /// Global delay ledger: `nodeId + probe URL + node-config
  /// fingerprint` -> when that node was last actually probed
  /// against that URL and whether it answered. Every pool /
  /// rule sharing the node references the same entry: five
  /// pools over one member set probe once and all read the
  /// result back (health, current selection, timing), instead
  /// of stacking a sweep per pool. A result is fresh for the
  /// pool mode's user-set interval; changing the probe URL
  /// (global or per-pool) or the node's dial config changes
  /// the key, so stale results are never referenced. Failure
  /// entries expire on the same interval (plus the whole-round
  /// all-failed suppression below) — failures are not cited
  /// forever. Only an explicit manual 测速 (and the health
  /// remedy) forces a probe regardless of freshness. Persisted
  /// in engine state; entries older than any configurable
  /// interval are pruned. No network-environment signal exists
  /// to invalidate on, so a network switch alone does not
  /// expire entries early (known limit, reported upstream).
  final Map<String, ({DateTime at, bool ok})> _nodeProbeLedger =
      <String, ({DateTime at, bool ok})>{};

  /// Derived per-pool stamp (oldest member ledger entry),
  /// kept for change notification; due/timing read the node
  /// ledger itself so shared pools always agree. Expiry is
  /// node-level: a pool is due when a member entry is missing
  /// or older than that pool's interval, and补测 probes only
  /// the expired members (see [_probeExpiredNodes]).
  final Map<String, DateTime> _lastPoolProbeAt = <String, DateTime>{};

  /// Last whole-round attempt that measured nothing, per pool.
  /// A failed round is still a real probe: without this the
  /// ledger stayed at the last success, the card read
  /// 测速已到期 forever, and due-checks kept re-firing a round
  /// that had just failed. Kept separate from
  /// [_lastPoolProbeAt] so a failure never poses as a success.
  final Map<String, DateTime> _lastPoolProbeAttemptAt = <String, DateTime>{};
  final Set<String> _lastPoolProbeAllFailed = <String>{};

  void _stampPoolProbeAttempt(String poolId, {required bool allFailed}) {
    _lastPoolProbeAttemptAt[poolId] = _clock();
    if (allFailed) {
      _lastPoolProbeAllFailed.add(poolId);
    } else {
      _lastPoolProbeAllFailed.remove(poolId);
    }
  }

  /// Whether [pool]'s own group auto-probes: the pool mode
  /// alone decides. Manual and chain
  /// pools never auto-probe.
  bool _poolIsUrltest(ExitPool pool) =>
      !pool.isChain && pool.selectorType != SelectorType.manual;

  /// Kernel probe interval for one [mode] from the 测速规则
  /// settings, read fresh on every call so a settings edit
  /// changes due judgement on the next tick: 自动
  /// urltestIntervalMinutes, 智能 smartUrltestIntervalSeconds,
  /// 故障转移 failoverCheckIntervalSeconds, 负载均衡
  /// loadBalanceCheckIntervalSeconds. Mirrors compiler.dart's
  /// urltest parameters (same clamps). Tolerance settings do
  /// not enter due judgement; they only tune kernel switching.
  Duration _intervalForMode(SelectorType mode) {
    final AppSettings? s = _app?.settings;
    return switch (mode) {
      SelectorType.failover => Duration(
          seconds:
              (s?.failoverCheckIntervalSeconds ?? 120).clamp(10, 3600).toInt()),
      SelectorType.loadBalance => Duration(
          seconds: (s?.loadBalanceCheckIntervalSeconds ?? 120)
              .clamp(10, 3600)
              .toInt()),
      SelectorType.smart => Duration(
          seconds:
              (s?.smartUrltestIntervalSeconds ?? 450).clamp(60, 3600).toInt()),
      _ => Duration(
          minutes: (s?.urltestIntervalMinutes ?? 15).clamp(1, 60).toInt()),
    };
  }

  /// Effective app-side probe interval for [pool]: its own
  /// mode's user-set interval. Manual/chain pools schedule
  /// nothing; the 自动 interval is only a display fallback.
  Duration _effectivePoolInterval(ExitPool pool) =>
      _intervalForMode(pool.selectorType);

  bool _poolHasAutoSmartMode(ExitPool pool) =>
      !pool.isChain &&
      (pool.selectorType == SelectorType.auto ||
          pool.selectorType == SelectorType.smart);

  /// The urltest group tag an app-side sweep of [pool]
  /// triggers: the pool's own group (one pool, one group).
  /// Null for manual/chain pools or when compilation has no
  /// tag for it.
  String? _urltestTriggerTag(ExitPool pool) {
    if (!_poolIsUrltest(pool)) return null;
    return _compiledTags().poolTags[pool.id];
  }

  /// Stable fingerprint of everything that changes how [node]
  /// dials (protocol, server, port, credentials, method,
  /// options, detour/front wiring). Only the hash is stored in
  /// the ledger — never credential text. Name/region/tags are
  /// display metadata and do not invalidate a measurement.
  String _nodeConfigFingerprint(ProxyNode node) {
    Object? canonical(Object? value) {
      if (value is Map) {
        final List<String> keys = value.keys.map((Object? k) => '$k').toList()
          ..sort();
        return <String, Object?>{
          for (final String k in keys) k: canonical(value[k]),
        };
      }
      if (value is List) return value.map(canonical).toList();
      return value;
    }

    final String material = jsonEncode(<String, Object?>{
      'protocol': node.protocol.name,
      'server': node.server,
      'port': node.port,
      'password': node.password,
      'uuid': node.uuid,
      'method': node.method,
      'options': canonical(node.options),
      'detour': _nodeDetours[node.id],
      'chainHops': (_nodeChainHops[node.id] ?? const <ChainHop>[])
          .map((ChainHop h) => h.encode)
          .toList(),
    });
    return sha256.convert(utf8.encode(material)).toString().substring(0, 16);
  }

  String _ledgerKey(ProxyNode node, String url) =>
      '${node.id}\u0000$url\u0000${_nodeConfigFingerprint(node)}';

  /// Depth of an open ledger batch: while >0, per-node records
  /// defer prune+persist so a whole sweep落账s once.
  int _ledgerBatchDepth = 0;
  bool _ledgerBatchDirty = false;

  void _beginLedgerBatch() => _ledgerBatchDepth++;

  void _endLedgerBatch() {
    if (--_ledgerBatchDepth > 0) return;
    _ledgerBatchDepth = 0;
    if (!_ledgerBatchDirty) return;
    _ledgerBatchDirty = false;
    _pruneNodeProbeLedger();
    _persistEngineState();
  }

  /// Record one real probe result in the global ledger.
  /// Returns whether the entry changed (for notify/persist).
  /// An older report never overwrites a newer entry, and at
  /// equal stamps a success wins over a failure (the same
  /// round reported twice must not flip a node to dead).
  bool _recordNodeProbe(ProxyNode node, String url, DateTime at, bool ok) {
    final String key = _ledgerKey(node, url);
    final ({DateTime at, bool ok})? existing = _nodeProbeLedger[key];
    if (existing != null) {
      if (at.isBefore(existing.at)) return false;
      if (!at.isAfter(existing.at) && (existing.ok || existing.ok == ok)) {
        return false;
      }
    }
    _nodeProbeLedger[key] = (at: at, ok: ok);
    if (_ledgerBatchDepth > 0) {
      _ledgerBatchDirty = true;
    } else {
      _pruneNodeProbeLedger();
      _persistEngineState();
    }
    return true;
  }

  void _pruneNodeProbeLedger() {
    // No configurable interval exceeds one hour, so entries
    // older than two hours can never read fresh again; cap the
    // map as a second guard against unbounded growth.
    final DateTime cutoff = _clock().subtract(const Duration(hours: 2));
    _nodeProbeLedger.removeWhere(
        (String _, ({DateTime at, bool ok}) e) => e.at.isBefore(cutoff));
    if (_nodeProbeLedger.length > 5000) {
      final List<MapEntry<String, ({DateTime at, bool ok})>> entries =
          _nodeProbeLedger.entries.toList()
            ..sort((a, b) => b.value.at.compareTo(a.value.at));
      _nodeProbeLedger
        ..clear()
        ..addEntries(entries.take(5000));
    }
  }

  /// Compiled members of [pool] that node-level expiry reads:
  /// pool members with a compiled outbound, WireGuard excluded
  /// (no node outbound / probe user; kernel group rounds still
  /// record them when they run).
  List<ProxyNode> _expiryMembers(ExitPool pool) {
    final tags = _compiledTags();
    return <ProxyNode>[
      for (final ProxyNode member in poolMembers(pool))
        if (member.protocol != ProxyProtocol.wireguard &&
            tags.nodeTags.containsKey(member.id))
          member,
    ];
  }

  /// Members of [pool] whose ledger entry at the pool's
  /// effective probe URL is missing or older than the pool's
  /// interval — the node-level expiry set. The pool is due
  /// exactly when this is non-empty;补测 probes only these
  /// nodes, never the whole pool. A member measured through
  /// a sharing pool at the same URL is fresh here too.
  List<ProxyNode> _expiredMembers(ExitPool pool) {
    final Duration interval = _effectivePoolInterval(pool);
    final String url = effectiveProbeUrlForPool(pool);
    final DateTime now = _clock();
    return <ProxyNode>[
      for (final ProxyNode member in _expiryMembers(pool))
        if (_nodeProbeLedger[_ledgerKey(member, url)]
            case final ({DateTime at, bool ok}) entry
            when now.difference(entry.at) < interval)
          ...const <ProxyNode>[]
        else
          member,
    ];
  }

  /// Members actually due for补测 right now: expired members
  /// minus failure-suppressed ones. Suppression is per node,
  /// not per pool: a member whose last measurement failed
  /// inside the interval is not re-probed until it expires,
  /// but a never-measured member (new node, fresh import) or
  /// an expired success in the same pool is due immediately —
  /// one dead round must not freeze the whole pool.
  List<ProxyNode> _dueMembers(ExitPool pool) => _expiredMembers(pool);

  /// Whether [pool] currently has a healthy member: a fresh
  /// successful ledger entry at its effective URL, or a fresh
  /// successful latency record. 全部失败 may only be shown /
  /// stamped when this is false.
  bool _poolHasHealthyMember(ExitPool pool) {
    final Duration interval = _effectivePoolInterval(pool);
    final String url = effectiveProbeUrlForPool(pool);
    final DateTime now = _clock();
    for (final ProxyNode member in _expiryMembers(pool)) {
      final ({DateTime at, bool ok})? entry =
          _nodeProbeLedger[_ledgerKey(member, url)];
      if (entry != null && entry.ok && now.difference(entry.at) < interval) {
        return true;
      }
      final NodeLatency? latency = _app?.latencyOf(member.id);
      if (latency != null &&
          latency.ok &&
          latency.checkedAt != null &&
          now.difference(latency.checkedAt!) < interval) {
        return true;
      }
    }
    return false;
  }

  /// Stamp a probe attempt for [pool], deriving allFailed
  /// from reality: only when the round measured members, none
  /// succeeded, and no healthy member remains.
  void _stampPoolAttemptFromResults(
    ExitPool pool, {
    required bool measuredAny,
    required bool anyOk,
  }) {
    _stampPoolProbeAttempt(
      pool.id,
      allFailed: measuredAny && !anyOk && !_poolHasHealthyMember(pool),
    );
  }

  /// Oldest member ledger time of [pool] at its effective
  /// probe URL, or null when no member has an entry. This is
  /// the pool card's 已测时间： derived from member entries,
  /// so sharing pools cite the same measurements.
  DateTime? _oldestMemberProbeAt(ExitPool pool) {
    final String url = effectiveProbeUrlForPool(pool);
    DateTime? oldest;
    for (final ProxyNode member in _expiryMembers(pool)) {
      final ({DateTime at, bool ok})? entry =
          _nodeProbeLedger[_ledgerKey(member, url)];
      if (entry != null && (oldest == null || entry.at.isBefore(oldest))) {
        oldest = entry.at;
      }
    }
    return oldest;
  }

  /// Effective switch tolerance of [pool]'s group, by its mode:
  /// 自动 urltestToleranceMs, 智能 smartUrltestToleranceMs,
  /// 负载均衡 loadBalanceToleranceMs, 故障转移 stays 0 (lowest
  /// latency at each check, not ordered first-healthy).
  /// Settings are the one source;
  /// the home card only reads this back for its mode note.
  int effectivePoolToleranceMs(ExitPool pool) {
    final AppSettings? s = _app?.settings;
    return switch (pool.selectorType) {
      SelectorType.smart =>
        (s?.smartUrltestToleranceMs ?? 100).clamp(0, 1000).toInt(),
      SelectorType.loadBalance =>
        (s?.loadBalanceToleranceMs ?? 50).clamp(0, 1000).toInt(),
      SelectorType.failover => 0,
      _ => (s?.urltestToleranceMs ?? 50).clamp(0, 1000).toInt(),
    };
  }

  /// Last probe time [pool] may cite: the oldest member
  /// ledger entry at its effective probe URL (results measured
  /// through any sharing pool count). Latency-store timestamps
  /// are NOT cited: they carry no probe URL and may be TCP
  /// results, so citing them would reference a measurement
  /// never made against this URL. The ledger persists across
  /// restarts, so no restart fallback is needed.
  DateTime? _poolLastProbeAt(ExitPool pool) => _oldestMemberProbeAt(pool);

  /// Real probe timing for [pool], derived from member ledger
  /// entries on the SAME time base and interval source as due
  /// judgement ([_poolProbeDue]): last probe is the oldest
  /// member entry at the effective URL, interval is the pool
  /// mode's current user setting, next probe is when the
  /// first member expires (oldest + interval), or now when a
  /// member is already expired / unmeasured, or the all-failed
  /// attempt + interval (the next retry). No member expired
  /// => nextProbeAt is in the future and the UI must not read
  /// 已到期； changing the interval setting moves nextProbeAt
  /// immediately. Manual / chain pools have no automatic next
  /// probe (null).
  ({
    DateTime? lastProbeAt,
    DateTime? nextProbeAt,
    DateTime? lastAttemptAt,
    bool lastAttemptAllFailed,
    Duration interval,
    int toleranceMs
  }) poolProbeTiming(ExitPool pool) {
    final DateTime? last = _poolLastProbeAt(pool);
    final Duration interval = _effectivePoolInterval(pool);
    final DateTime? attempt = _lastPoolProbeAttemptAt[pool.id];
    // 全部失败 only while no healthy member exists: a member
    // measured healthy through a sharing pool (or a fresh
    // latency) retires the label even if this pool's own last
    // round measured nothing.
    final bool allFailed = _lastPoolProbeAllFailed.contains(pool.id) &&
        !_poolHasHealthyMember(pool);
    DateTime? next;
    if (_poolIsUrltest(pool)) {
      final List<ProxyNode> due = _dueMembers(pool);
      // All-failed round whose due members are exactly the
      // freshly-failed ones: next retry is attempt + interval.
      // A disconnected manual TCP round stamps the attempt and
      // per-node failure latencies but records no urltest
      // ledger entries, so its members still read "due" here —
      // "now" would read 待重试 immediately after the round
      // and invite a补测 loop. A due member with no fresh
      // failure record (never measured / expired success) is
      // genuinely due now and wins below.
      final DateTime now = _clock();
      final bool suppressedAllFailed = allFailed &&
          attempt != null &&
          due.every((ProxyNode member) {
            final NodeLatency? latency = _app?.latencyOf(member.id);
            return latency != null &&
                !latency.ok &&
                latency.checkedAt != null &&
                now.difference(latency.checkedAt!) < interval;
          });
      if (suppressedAllFailed) {
        next = attempt.add(interval);
      } else if (due.isNotEmpty) {
        // A member is due now (never measured, or expired):
        // failure suppression is per node, so a suppressed
        // failure elsewhere in the pool does not defer this.
        next = now;
      } else if (last == null) {
        next = _clock();
      } else {
        // First member expiry moment (future: nothing due).
        next = last.add(interval);
      }
    }
    return (
      lastProbeAt: last,
      nextProbeAt: next,
      lastAttemptAt: attempt,
      lastAttemptAllFailed: allFailed,
      interval: interval,
      toleranceMs: effectivePoolToleranceMs(pool),
    );
  }

  /// Record per-member results of one real probe round into
  /// the global ledger under [pool]'s effective URL, then
  /// refresh the derived pool stamp (oldest member entry).
  /// Sharing pools read the same entries back — no per-pool
  /// re-probe.
  void _recordPoolProbeResults(
    ExitPool pool,
    Map<String, ({DateTime at, bool ok})> resultsByNodeId,
  ) {
    final String url = effectiveProbeUrlForPool(pool);
    _beginLedgerBatch();
    try {
      for (final ProxyNode member in poolMembers(pool)) {
        final ({DateTime at, bool ok})? result = resultsByNodeId[member.id];
        if (result != null) {
          _recordNodeProbe(member, url, result.at, result.ok);
        }
      }
    } finally {
      _endLedgerBatch();
    }
    final DateTime? oldest = _oldestMemberProbeAt(pool);
    if (oldest != null) _stampPoolProbed(<String>[pool.id], oldest);
  }

  /// A compiled member with no measurement at all （未测速）: no
  /// latency record, no kernel report, and no ledger entry at
  /// this pool's effective URL. The pool is due no matter what
  /// coverage says, because a stamp earned by other members
  /// says nothing about this one. A member measured through a
  /// sharing pool at the same URL is measured, full stop.
  bool poolHasUnmeasuredMember(ExitPool pool) {
    final tags = _compiledTags();
    final String url = effectiveProbeUrlForPool(pool);
    for (final ProxyNode member in poolMembers(pool)) {
      if (!tags.nodeTags.containsKey(member.id)) continue;
      if (_app?.latencyOf(member.id) == null &&
          !_urlTestTimes.containsKey(member.id) &&
          !_nodeProbeLedger.containsKey(_ledgerKey(member, url))) {
        return true;
      }
    }
    return false;
  }

  /// Whether [pool] compiles to a real kernel urltest group
  /// (auto / smart / failover / load-balance with members).
  bool isUrltestPool(String poolId) =>
      urltestPoolIds(_profile, _nodes).contains(poolId);

  /// Due judgement, node-level: [poolId] is due exactly when
  /// a compiled member is due ([_dueMembers]: no ledger entry
  /// at the pool's effective URL, or an entry older than the
  /// pool mode's current interval). Failure suppression lives
  /// on the node: a fresh failure entry keeps that node out
  /// until it expires, but never suppresses other members —
  /// a new/unmeasured node in an all-failed pool is due now.
  /// [interval] is accepted for call-site symmetry; the pool's
  /// own effective interval is the one due judgement reads.
  bool _poolProbeDue(String poolId, Duration interval) {
    final ExitPool? pool = _profile.poolById(poolId);
    if (pool == null) return false;
    return _dueMembers(pool).isNotEmpty;
  }

  void _stampPoolProbed(Iterable<String> poolIds, [DateTime? at]) {
    final DateTime stamp = at ?? _clock();
    for (final String id in poolIds) {
      final DateTime? last = _lastPoolProbeAt[id];
      if (last == null || stamp.isAfter(last)) _lastPoolProbeAt[id] = stamp;
    }
  }

  // -- due-probe scheduler ---------------------------------------------------

  Timer? _probeSchedulerTimer;
  int _probeSchedulerGeneration = -1;

  /// Pool id -> when the scheduler (tick or foreground return)
  /// last dispatched that pool. A dispatched round whose member
  /// coverage stays below the stamp threshold leaves the pool
  /// due; this stamp keeps the tick from re-probing it every
  /// [probeSchedulerTick] (suppressed for the shorter of the
  /// pool interval and [probeSchedulerBackoff]). Only the tick
  /// consults it: foreground return and manual 测速 do not.
  final Map<String, DateTime> _lastScheduledProbeAttemptAt =
      <String, DateTime>{};

  void _startProbeScheduler(int generation) {
    if (_disposed || !connected) return;
    if (_probeSchedulerTimer?.isActive ?? false) {
      if (_probeSchedulerGeneration == generation) return;
      _stopProbeScheduler();
    }
    _probeSchedulerGeneration = generation;
    _probeSchedulerTimer = Timer.periodic(probeSchedulerTick, (_) {
      // Session moved on (disconnect bumps the generation; a
      // hot-reload starting window flips connected off and its
      // running event re-arms via _onKernelRunning).
      if (_disposed || generation != _connectGeneration || !connected) {
        _stopProbeScheduler();
        return;
      }
      _runProbeSchedulerTick();
    });
  }

  void _stopProbeScheduler() {
    _probeSchedulerTimer?.cancel();
    _probeSchedulerTimer = null;
    _probeSchedulerGeneration = -1;
  }

  @visibleForTesting
  bool get debugProbeSchedulerActive => _probeSchedulerTimer?.isActive ?? false;

  /// One scheduler tick, exposed for tests with a fake clock:
  /// dispatches every due urltest pool merged into one sweep
  /// and returns the dispatched pool ids.
  @visibleForTesting
  Set<String> debugRunProbeSchedulerTick() => _runProbeSchedulerTick();

  Set<String> _runProbeSchedulerTick() {
    // 到期判定完全读用户测速设置（各模式间隔/容差/网址），
    // 不写死 lazy/idle 口径；后台被系统冻结错过的轮次回
    // 前台由 _probeDuePoolsOnForeground 补齐。
    if (!connected || _disposed) return <String>{};
    final Set<String> due = _dueUrltestPoolIds(respectSchedulerBackoff: true);
    if (due.isEmpty) return due;
    final DateTime now = _clock();
    for (final String id in due) {
      _lastScheduledProbeAttemptAt[id] = now;
    }
    _sweepDuePools(due, now);
    return due;
  }

  /// Urltest pools due right now: every pool in
  /// [urltestPoolIds] (purely manual / chain pools excluded)
  /// whose [_poolProbeDue] check passes at its effective
  /// interval — which also carries the whole-round all-failed
  /// suppression. The pool an exit direct probe is already
  /// probing is left to that probe. With
  /// [respectSchedulerBackoff] a pool dispatched inside its
  /// suppression window is skipped even if still due.
  Set<String> _dueUrltestPoolIds({required bool respectSchedulerBackoff}) {
    final Set<String> urltestPools = urltestPoolIds(_profile, _nodes);
    if (urltestPools.isEmpty) return <String>{}; // caller mutates
    _lastScheduledProbeAttemptAt
        .removeWhere((String id, DateTime _) => !urltestPools.contains(id));
    final DateTime now = _clock();
    final Set<String> due = <String>{};
    for (final ExitPool pool in _profile.pools) {
      if (!urltestPools.contains(pool.id)) continue;
      if (pool.id == _probingExitPoolId) continue;
      final Duration interval = _effectivePoolInterval(pool);
      if (!_poolProbeDue(pool.id, interval)) continue;
      if (respectSchedulerBackoff) {
        final DateTime? lastAttempt = _lastScheduledProbeAttemptAt[pool.id];
        if (lastAttempt != null) {
          final Duration suppress = interval < probeSchedulerBackoff
              ? interval
              : probeSchedulerBackoff;
          if (now.difference(lastAttempt) < suppress) continue;
        }
      }
      due.add(pool.id);
    }
    return due;
  }

  ///补测 [poolIds]' expired members only, merged across
  /// pools: the probe set is the union of (node, effective
  /// URL) pairs whose ledger entry is missing/expired under
  /// the dispatching pool's interval, de-duplicated — a node
  /// shared by a short-interval and a long-interval pool is
  /// probed once when the short pool expires it and the long
  /// pool then references the fresh entry. Fresh members are
  /// never re-probed. Nothing measured (per-node path
  /// unavailable and the group fallback refused) clears the
  /// dispatch stamps so the next tick retries.
  void _sweepDuePools(Set<String> poolIds, DateTime stamp) {
    unawaited(_probeExpiredNodes(poolIds).then((bool landed) {
      if (!landed) {
        for (final String id in poolIds) {
          _clearScheduledAttempt(id, stamp);
        }
      }
    }, onError: (Object _) {
      for (final String id in poolIds) {
        _clearScheduledAttempt(id, stamp);
      }
    }));
  }

  /// Probe exactly the expired members of [poolIds] (see
  /// [_sweepDuePools]). Each node is measured through the
  /// mixed inbound as its probe user against the pool's
  /// effective URL, so the result is a real through-proxy
  /// measurement of that node alone; results land in the
  /// global ledger and the latency store. Returns false when
  /// nothing could be measured at all.
  ///
  /// Fallback, stated plainly: when the per-node path is
  /// unavailable (mixed port off, LAN sharing the mixed port,
  /// or a username collision), the kernel can only trigger a
  /// whole urltest group, so the representative pool's group
  /// is triggered whole — fresh members are re-measured by
  /// the kernel in that configuration only.
  /// In-flight per-node URL probes, shared across concurrent
  /// sweeps: a template pool and its dedicated clones over the
  /// same members dial each node once, however many sweeps ask.
  final Map<String, Future<ProbeResult?>> _nodeUrlProbeInFlight =
      <String, Future<ProbeResult?>>{};

  Future<bool> _probeExpiredNodes(
    Set<String> poolIds, {
    Set<String> excludeNodeUrlKeys = const <String>{},
  }) async {
    final Map<String, ({ProxyNode node, String url})> targets =
        <String, ({ProxyNode node, String url})>{};
    final Map<String, List<ProxyNode>> expiredByPool =
        <String, List<ProxyNode>>{};
    for (final String poolId in poolIds) {
      final ExitPool? pool = _profile.poolById(poolId);
      if (pool == null || !_poolIsUrltest(pool)) continue;
      final String poolUrl = effectiveProbeUrlForPool(pool);
      final List<ProxyNode> expired = <ProxyNode>[
        for (final ProxyNode member in _dueMembers(pool))
          if (!excludeNodeUrlKeys.contains('${member.id}\u0000$poolUrl'))
            member,
      ];
      if (expired.isEmpty) continue;
      expiredByPool[poolId] = expired;
      final String url = poolUrl;
      for (final ProxyNode node in expired) {
        // Global de-dupe by node+URL: template / dedicated /
        // sharing pools over one member set probe it once.
        targets['${node.id}\u0000$url'] = (node: node, url: url);
      }
    }
    if (targets.isEmpty) return true;
    final List<({ProxyNode node, String url})> queue = targets.values.toList();
    final Map<String, ProbeResult> results = <String, ProbeResult>{};
    final Set<String> unavailableNodeIds = <String>{};
    // Bounded concurrency 4 (was 8: a fresh import's first
    // sweep hammered the mixed inbound and the nodes, and the
    // resulting failures looked like dead nodes).
    int index = 0;
    Future<void> worker() async {
      while (index < queue.length) {
        final ({ProxyNode node, String url}) target = queue[index++];
        final ProbeResult? result =
            await _probeNodeUrlConfirmed(target.node, target.url);
        if (result == null) {
          unavailableNodeIds.add(target.node.id);
        } else {
          results[target.node.id] = result;
        }
      }
    }

    await Future.wait(<Future<void>>[
      for (int i = 0; i < (queue.length < 4 ? queue.length : 4); i++) worker(),
    ]);
    // Disposed mid-sweep: recording into the (also disposed) app
    // controller / notifying listeners would throw; drop results.
    if (_disposed) return results.isNotEmpty;
    if (results.isNotEmpty) {
      // Batch落账一次通知： ledger + latency store + listeners
      // each settle once for the whole sweep, not per node.
      _beginLedgerBatch();
      try {
        for (final ({ProxyNode node, String url}) target in queue) {
          final ProbeResult? result = results[target.node.id];
          if (result != null) {
            _recordNodeProbe(target.node, target.url, _clock(), result.ok);
          }
        }
      } finally {
        _endLedgerBatch();
      }
      _app?.recordProbeResults(results, source: 'urltest');
      for (final MapEntry<String, List<ProxyNode>> e in expiredByPool.entries) {
        final ExitPool? pool = _profile.poolById(e.key);
        if (pool == null) continue;
        final List<ProxyNode> measured = <ProxyNode>[
          for (final ProxyNode n in e.value)
            if (results.containsKey(n.id)) n,
        ];
        _stampPoolAttemptFromResults(
          pool,
          measuredAny: measured.isNotEmpty,
          anyOk: measured.any((ProxyNode n) => results[n.id]!.ok),
        );
      }
      notifyListeners();
    }
    if (unavailableNodeIds.isNotEmpty) {
      // Per-node path unavailable for some/all targets (mixed
      // port off, LAN sharing it, username collision): fall
      // back to the kernel whole-group trigger for the pools
      // containing those nodes instead of leaving them
      // unmeasured behind scheduler backoff. Signature
      // de-dupe inside the round keeps sharing pools from
      // re-triggering the same member set.
      final Set<String> fallbackPools = <String>{
        for (final MapEntry<String, List<ProxyNode>> e in expiredByPool.entries)
          if (e.value.any((ProxyNode n) => unavailableNodeIds.contains(n.id)))
            e.key,
      };
      if (fallbackPools.isNotEmpty) {
        final Map<String, int?> group =
            await _urlTestPools(fallbackPools, force: false);
        return results.isNotEmpty || group.isNotEmpty;
      }
    }
    return results.isNotEmpty;
  }

  /// Per-node probe with single-failure retest confirmation:
  /// a first failure is probed once more before it is reported
  /// (cold DNS / a congested first dial must not mark a node
  /// dead). Shared in-flight across sweeps (see
  /// [_nodeUrlProbeInFlight]); null = path unavailable.
  Future<ProbeResult?> _probeNodeUrlConfirmed(ProxyNode node, String url) {
    final String key = '${node.id}\u0000$url';
    final Future<ProbeResult?>? existing = _nodeUrlProbeInFlight[key];
    if (existing != null) return existing;
    late final Future<ProbeResult?> run;
    run = () async {
      try {
        final ProbeResult? first = await _probeNodeUrl(node, url);
        if (first == null || first.ok) return first;
        final ProbeResult? second = await _probeNodeUrl(node, url);
        return second ?? first;
      } finally {
        if (identical(_nodeUrlProbeInFlight[key], run)) {
          _nodeUrlProbeInFlight.remove(key);
        }
      }
    }();
    _nodeUrlProbeInFlight[key] = run;
    return run;
  }

  /// One per-node through-proxy URL measurement, or null when
  /// the per-node path is unavailable (see
  /// [_probeExpiredNodes] fallback).
  Future<ProbeResult?> _probeNodeUrl(ProxyNode node, String url) async {
    final NodeUrlProbe? injected = _nodeUrlProbe;
    if (injected != null) {
      try {
        return await injected(node, url);
      } catch (e) {
        return ProbeResult(error: probeFailureReason(e));
      }
    }
    final int port = _profile.mixedPort;
    if (!connected || port <= 0 || lanSharesMixedPort(port)) return null;
    // A pool id'd `node-<nodeId>` claimed this username first;
    // probing as it would measure that pool, not this node.
    if (_profile.pools.any((ExitPool p) => p.id == 'node-${node.id}')) {
      return null;
    }
    final HttpClient client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 8);
    applyLocalProxy(client,
        port: port, username: probeUsernameForNode(node.id));
    final Stopwatch watch = Stopwatch()..start();
    try {
      final HttpClientRequest request = await client
          .getUrl(Uri.parse(url))
          .timeout(const Duration(seconds: 8));
      request.followRedirects = false;
      final HttpClientResponse response =
          await request.close().timeout(const Duration(seconds: 8));
      await response.drain<void>().timeout(const Duration(seconds: 8));
      watch.stop();
      if (response.statusCode >= 200 && response.statusCode < 400) {
        final int ms = watch.elapsedMilliseconds;
        return ProbeResult(latencyMs: ms < 1 ? 1 : ms);
      }
      return ProbeResult(
        error: switch (response.statusCode) {
          407 => '代理认证失败',
          502 || 503 || 504 => '经代理未连通（网关错误 HTTP ${response.statusCode}）',
          _ => '测速网址返回 HTTP ${response.statusCode}',
        },
      );
    } on TimeoutException {
      return const ProbeResult(error: '连接超时');
    } catch (e) {
      final String reason = probeFailureReason(e);
      return ProbeResult(
        error: reason == '$e' ? '经代理未连通' : reason,
      );
    } finally {
      client.close(force: true);
    }
  }

  void _clearScheduledAttempt(String poolId, DateTime stamp) {
    if (_lastScheduledProbeAttemptAt[poolId] == stamp) {
      _lastScheduledProbeAttemptAt.remove(poolId);
    }
  }

  /// The current exit urltest pool: the final pool when it is
  /// one, else the first urltest pool. Null when none exists.
  String? _exitUrltestPoolId() {
    final Set<String> pools = urltestPoolIds(_profile, _nodes);
    if (pools.contains(_profile.finalPoolId)) return _profile.finalPoolId;
    return pools.isEmpty ? null : pools.first;
  }

  /// Foreground return: 补测 the expired members of every due
  /// urltest pool (node-level, see [_probeExpiredNodes]), not
  /// gated by 连接后自动测速 — that switch only governs the
  /// connect exit probe. Scheduler backoff is not consulted
  /// here — the user just came back to look — but dispatch
  /// stamps are written so the next tick does not immediately
  /// repeat the round.
  void _probeDuePoolsOnForeground() {
    if (!connected || _disposed) return;
    final Set<String> due = _dueUrltestPoolIds(respectSchedulerBackoff: false);
    if (due.isEmpty) return;
    final DateTime now = _clock();
    for (final String id in due) {
      _lastScheduledProbeAttemptAt[id] = now;
    }
    _sweepDuePools(due, now);
  }

  /// Connect generation whose onOpen exit probe was accepted by
  /// the kernel (or satisfied by due-check). Marked only after
  /// acceptance, never at the running event: a refused RPC must
  /// leave the generation unmarked so a later trigger retries.
  int _exitProbeArmedGeneration = -1;

  /// Generation with an onOpen probe currently waiting/retrying,
  /// so duplicate running events do not stack probes.
  int _exitProbePendingGeneration = -1;

  /// First status (traffic) / groups frame per connect
  /// generation. The command client subscribes only after the
  /// kernel reaches running, so urlTestGroup RPCs issued at the
  /// running event race that subscription and refuse; the
  /// onOpen probe waits for both first frames instead.
  int _statusFrameGeneration = -1;
  int _groupsFrameGeneration = -1;
  final List<Completer<void>> _streamWaiters = <Completer<void>>[];

  bool get _commandStreamsReady =>
      _statusFrameGeneration == _connectGeneration &&
      _groupsFrameGeneration == _connectGeneration;

  void _noteStreamFrame({required bool status}) {
    if (status) {
      _statusFrameGeneration = _connectGeneration;
    } else {
      _groupsFrameGeneration = _connectGeneration;
    }
    _wakeStreamWaiters();
  }

  void _wakeStreamWaiters() {
    if (_streamWaiters.isEmpty) return;
    final List<Completer<void>> waiters =
        List<Completer<void>>.of(_streamWaiters);
    _streamWaiters.clear();
    for (final Completer<void> waiter in waiters) {
      if (!waiter.isCompleted) waiter.complete();
    }
  }

  /// Wait until both first frames of [generation] arrived, the
  /// session ends, or [exitProbeStreamWaitTimeout] elapses
  /// (then the caller attempts the RPC with refusal retries —
  /// a dead groups stream must not lose the probe forever).
  Future<void> _waitForCommandStreams(int generation) async {
    final DateTime deadline = DateTime.now().add(exitProbeStreamWaitTimeout);
    while (!_commandStreamsReady &&
        generation == _connectGeneration &&
        connected &&
        !_disposed) {
      final Duration remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) return;
      final Completer<void> waiter = Completer<void>();
      _streamWaiters.add(waiter);
      // Manual timer so waking early cancels it (Future.timeout
      // would leave the timer pending until the deadline).
      final Timer timer = Timer(remaining, () {
        if (!waiter.isCompleted) waiter.complete();
      });
      await waiter.future;
      timer.cancel();
      _streamWaiters.remove(waiter);
    }
  }

  /// onOpen exit probe for one connect session: wait for the
  /// command streams, probe with refusal backoff, and mark the
  /// generation only once accepted / due-check satisfied.
  Future<void> _probeExitOnOpen(int generation) async {
    if (_exitProbePendingGeneration == generation) return;
    // A hot reload in the same session (subscription imported
    // while connected) can bring due pools / unmeasured nodes
    // the first sweep never saw: re-run then, but stay quiet
    // on plain reload cycles with nothing due.
    if (_exitProbeArmedGeneration == generation && !_hasFirstMeasureWork()) {
      return;
    }
    _exitProbePendingGeneration = generation;
    try {
      await _waitForCommandStreams(generation);
      if (generation != _connectGeneration || !connected) return;
      // A sweep already running may cover some pools; let it
      // land (its ledger stamps then satisfy due-check)
      // instead of racing a second trigger at the same groups.
      final Future<Map<String, int?>>? sweep = _urlTestSweepInFlight;
      if (sweep != null) {
        await sweep.catchError((Object _) => const <String, int?>{});
        if (generation != _connectGeneration || !connected) return;
      }
      // First-measure sweep for the whole connect session, not
      // just the exit pool: on a fresh install (no ledger, no
      // latencies) every urltest pool is due, and probing only
      // the exit pool left every other pool showing 未测速
      // until the first 45 s scheduler tick — and forever when
      // the exit pool was manual / failover / load-balance
      // (the old exit probe settled without measuring). Due
      // pools merge into one node-de-duplicated sweep; fresh
      // members are referenced, never re-probed. Refusals
      // (kernel command client not ready) retry with backoff
      // and leave the generation unmarked.
      final int attempts = exitProbeRetryDelays.length + 1;
      bool exitSettled = false;
      for (int attempt = 0; attempt < attempts; attempt++) {
        if (attempt > 0) {
          await Future<void>.delayed(exitProbeRetryDelays[attempt - 1]);
        }
        if (generation != _connectGeneration || !connected || _disposed) {
          return;
        }
        // The exit pool (auto/smart) still goes through the
        // kernel group trigger: per-node measurements alone
        // never make the kernel re-pick its fastest member.
        // Every other due pool is measured per node in the
        // same first sweep, excluding members the kernel
        // round is already measuring.
        if (!exitSettled) {
          exitSettled = await _probeCurrentExit(
            dueByPoolInterval: true,
            waitForStreams: false,
            retryRefusals: true,
            generation: generation,
          );
          if (generation != _connectGeneration || !connected) return;
        }
        final String? triggeredExit =
            exitSettled ? _lastExitProbeTriggeredPoolId : null;
        final Set<String> due =
            _dueUrltestPoolIds(respectSchedulerBackoff: false)
              ..remove(triggeredExit);
        final ExitPool? triggeredPool =
            triggeredExit == null ? null : _profile.poolById(triggeredExit);
        final Set<String> kernelCovered = <String>{
          if (triggeredPool != null)
            for (final ProxyNode member in poolMembers(triggeredPool))
              '${member.id}\u0000${effectiveProbeUrlForPool(triggeredPool)}',
        };
        // Pools whose due members are all kernel-covered are
        // not dispatched (and must not earn a backoff stamp).
        due.removeWhere((String poolId) {
          final ExitPool? pool = _profile.poolById(poolId);
          if (pool == null) return true;
          final String url = effectiveProbeUrlForPool(pool);
          return _dueMembers(pool).every((ProxyNode member) =>
              kernelCovered.contains('${member.id}\u0000$url'));
        });
        final DateTime stamp = _clock();
        for (final String id in due) {
          _lastScheduledProbeAttemptAt[id] = stamp;
        }
        bool landed = exitSettled;
        if (due.isNotEmpty) {
          landed = await _probeExpiredNodes(due,
                  excludeNodeUrlKeys: kernelCovered) &&
              landed;
        }
        if (generation != _connectGeneration || !connected) return;
        final bool manualLanded = await _probeUnmeasuredManualOnlyNodes();
        if (landed && manualLanded) {
          _exitProbeArmedGeneration = generation;
          return;
        }
        for (final String id in due) {
          _clearScheduledAttempt(id, stamp);
        }
        if (attempt == attempts - 1) {
          _log(
              'info',
              '连接后测速跳过：内核未就绪，本次未测'
                  '${attempts > 1 ? '，已重试 ${attempts - 1} 次' : ''}');
        }
      }
    } finally {
      if (_exitProbePendingGeneration == generation) {
        _exitProbePendingGeneration = -1;
      }
    }
  }

  /// First measure for nodes no urltest pool covers (manual /
  /// chain pools only — e.g. an imported subscription whose
  /// pools are all selector/manual): without this they stay
  /// 未测速 forever, because manual pools never auto-probe and
  /// the kernel urltest never sees them. Only nodes with no
  /// latency record at all are TCP-probed (concurrency 4,
  /// de-duplicated, failure retested inside [probeNodes]);
  /// the manual pin never moves for latency. Returns false
  /// only when there was something to measure and nothing
  /// could be measured.
  bool _hasFirstMeasureWork() =>
      _dueUrltestPoolIds(respectSchedulerBackoff: false).isNotEmpty ||
      _unmeasuredManualOnlyNodes().isNotEmpty;

  Map<String, ProxyNode> _unmeasuredManualOnlyNodes() {
    if (_app == null) return const <String, ProxyNode>{};
    final Set<String> urltestPools = urltestPoolIds(_profile, _nodes);
    final Set<String> covered = <String>{
      for (final ExitPool pool in _profile.pools)
        if (urltestPools.contains(pool.id))
          for (final ProxyNode member in poolMembers(pool)) member.id,
    };
    final Map<String, ProxyNode> targets = <String, ProxyNode>{};
    for (final ExitPool pool in _profile.pools) {
      if (_profile.isPoolNotCompiled(pool)) continue;
      for (final ProxyNode member in poolMembers(pool)) {
        if (covered.contains(member.id)) continue;
        if (!member.isUsableExit || member.isInfoNode || member.isXhttpNode) {
          continue;
        }
        if (_app.latencyOf(member.id) != null) continue;
        targets[member.id] = member;
      }
    }
    return targets;
  }

  Future<bool> _probeUnmeasuredManualOnlyNodes() async {
    final Map<String, ProxyNode> targets = _unmeasuredManualOnlyNodes();
    if (targets.isEmpty) return true;
    try {
      final Map<String, ProbeResult> results =
          await _nodeBatchProbe(targets.values.toList());
      if (results.isEmpty) return false;
      _app?.recordProbeResults(results, source: 'tcp');
      notifyListeners();
      return true;
    } catch (e) {
      _log('info', '手动池节点首测失败：$e');
      return false;
    }
  }

  /// In-flight urltest sweep, coalesced: manual 测速 and the
  /// scheduled all-nodes sweep can ask at once, and each
  /// uncoalesced sweep re-probes its groups and can re-pick
  /// their exits. A request covered by the in-flight pool set
  /// joins it; a wider request waits, then sweeps its remainder.
  Future<Map<String, int?>>? _urlTestSweepInFlight;
  Set<String>? _urlTestSweepPoolIds;
  bool _appForeground = true;
  DateTime? _lastTrafficNotifyAt;
  DateTime? _lastTrafficSampleAt;

  /// App lifecycle feed (app shell): returning to the app 补测s
  /// every due urltest pool (see [_probeDuePoolsOnForeground]);
  /// backgrounding switches traffic sampling to the background
  /// cadence.
  void setAppForeground(bool foreground) {
    final bool was = _appForeground;
    _appForeground = foreground;
    if (foreground && !was) {
      _lastTrafficNotifyAt = null;
      if (connected) _probeDuePoolsOnForeground();
      notifyListeners();
    }
  }

  bool _dashboardVisible = false;

  /// Home-tab visibility feed (dashboard page, from its
  /// `active` flag): while the home page is in front, connected
  /// and foregrounded, the traffic card's notify / sample
  /// cadence tightens to 1 s regardless of the 省电
  /// trafficRefreshSeconds setting, so the live throughput the
  /// user is watching does not lag a 2 s+ throttle. Only the
  /// traffic notify/sample paths read this — every other
  /// card's throttle keeps its own cadence, and off-home /
  /// background / disconnected traffic keeps the configured
  /// cadence exactly.
  void setDashboardVisible(bool visible) {
    if (_dashboardVisible == visible) return;
    _dashboardVisible = visible;
    // First traffic frame after the home page shows refreshes
    // immediately instead of waiting out the old cadence.
    if (visible) _lastTrafficNotifyAt = null;
  }

  bool get _trafficFastLane => _dashboardVisible && _appForeground && connected;

  /// Effective foreground traffic cadence: the configured
  /// refresh seconds, tightened to 1 s on the home fast lane.
  int _trafficCadenceSeconds() {
    final int setting =
        (_app?.settings.trafficRefreshSeconds ?? 2).clamp(1, 60).toInt();
    return _trafficFastLane && setting > 1 ? 1 : setting;
  }

  bool _trafficNotifyDue() {
    final int seconds = _trafficCadenceSeconds();
    final DateTime now = _clock();
    if (_lastTrafficNotifyAt == null ||
        now.difference(_lastTrafficNotifyAt!) >= Duration(seconds: seconds)) {
      _lastTrafficNotifyAt = now;
      return true;
    }
    return false;
  }

  bool _trafficSampleDue() {
    final AppSettings? s = _app?.settings;
    final int seconds = _appForeground
        ? _trafficCadenceSeconds()
        : (s?.backgroundTrafficStatsSeconds ?? 60).clamp(0, 3600).toInt();
    if (seconds == 0) return false; // 后台停止采样， totals 回前台追平
    final DateTime now = _clock();
    if (_lastTrafficSampleAt == null ||
        now.difference(_lastTrafficSampleAt!) >= Duration(seconds: seconds)) {
      _lastTrafficSampleAt = now;
      return true;
    }
    return false;
  }

  @visibleForTesting
  bool debugTrafficNotifyDue() => _trafficNotifyDue();

  @visibleForTesting
  bool debugTrafficSampleDue() => _trafficSampleDue();

  /// Probes the current exit group only (final pool, else first
  /// urltest pool) through the kernel urltest; no-op disconnected.
  /// The connect probe （连接后自动测） only fires when the exit
  /// pool's own mode is 自动/智能： a 手动 exit is never
  /// auto-probed, and 故障转移/负载均衡 already check on their
  /// own short kernel interval. Automatic callers pass [dueByPoolInterval] (the
  /// pool's effective urltest interval): if the pool was really
  /// probed inside that window by any schedule, this trigger is
  /// already satisfied and does nothing. [force] is the health
  /// remedy only and bypasses the mode gate.
  ///
  /// Returns true when the trigger is settled: RPC accepted, or
  /// due-check already satisfied (ledger fresh), or there is no
  /// urltest exit pool to probe. False when the RPC refused
  /// (after [retryRefusals] backoff retries), the session
  /// changed, or another probe is in flight — the caller must
  /// not mark the connect generation consumed then. Acceptance
  /// does NOT stamp the ledger: the groups report records it
  /// per node (see _recordPoolProbeResults). [force] is the
  /// health remedy only and may bypass ledger freshness.
  /// Pool whose kernel group the last accepted exit probe
  /// triggered (null when it settled without triggering:
  /// not due / not auto-smart / no exit pool).
  String? _lastExitProbeTriggeredPoolId;

  Future<bool> _probeCurrentExit({
    bool force = false,
    bool dueByPoolInterval = false,
    Duration? dueInterval,
    bool waitForStreams = false,
    bool retryRefusals = false,
    int? generation,
  }) async {
    final int gen = generation ?? _connectGeneration;
    if (waitForStreams) await _waitForCommandStreams(gen);
    if (!connected ||
        gen != _connectGeneration ||
        _probingCurrentExit ||
        _profile.pools.isEmpty) {
      return false;
    }
    _lastExitProbeTriggeredPoolId = null;
    final String? exitPoolId = _exitUrltestPoolId();
    if (exitPoolId == null) return true;
    // A sweep already covering the exit pool is probing it;
    // a sweep of other pools (scheduler / manual) must not
    // block the exit direct probe.
    if (_urlTestSweepPoolIds?.contains(exitPoolId) ?? false) {
      return false;
    }
    final ExitPool exitPool =
        _profile.pools.firstWhere((ExitPool e) => e.id == exitPoolId);
    if (!force && !_poolHasAutoSmartMode(exitPool)) {
      return true;
    }
    if (!force) {
      final Duration interval = dueByPoolInterval
          ? _effectivePoolInterval(exitPool)
          : (dueInterval ?? Duration.zero);
      if (!_poolProbeDue(exitPoolId, interval)) return true;
    }
    final String? tag = _urltestTriggerTag(exitPool);
    if (tag == null) return true;
    _probingCurrentExit = true;
    _probingExitPoolId = exitPoolId;
    try {
      final int attempts = retryRefusals ? exitProbeRetryDelays.length + 1 : 1;
      for (int attempt = 0; attempt < attempts; attempt++) {
        if (attempt > 0) {
          await Future<void>.delayed(exitProbeRetryDelays[attempt - 1]);
        }
        // Re-check right before triggering: the kernel may have
        // gone down (or a new session started) since entry, and
        // a trigger that never landed must not count as probed.
        if (!connected || gen != _connectGeneration || _disposed) {
          return false;
        }
        bool triggered = false;
        Object? error;
        try {
          triggered = await KernelChannel.urlTestGroup(tag)
              .timeout(const Duration(seconds: 15), onTimeout: () => false);
        } catch (e) {
          error = e;
        }
        if (triggered) {
          _lastExitProbeTriggeredPoolId = exitPoolId;
          return true;
        }
        // RPC refused (command client not ready yet): not a
        // measurement, no ledger stamp, not a warning. Retry
        // with backoff when the caller asked; log once at the end.
        if (attempt == attempts - 1) {
          _log(
            'info',
            '出口测速跳过：内核未就绪，本次未测（$tag）'
                '${attempts > 1 ? '，已重试 ${attempts - 1} 次' : ''}'
                '${error == null ? '' : '：$error'}',
          );
        }
      }
      return false;
    } finally {
      _probingCurrentExit = false;
      _probingExitPoolId = null;
    }
  }

  // -- urltest delay reporting -------------------------------------------------

  /// Latest through-proxy delays by node id, from libbox group
  /// reports (urltest history). Persisted into node latencies with
  /// source `urltest` whenever a value actually changes.
  final Map<String, int> _urlTestDelays = <String, int>{};
  Map<String, int> get urlTestDelays =>
      Map<String, int>.unmodifiable(_urlTestDelays);

  /// Group tag -> selected member tag, from the same reports.
  final Map<String, String> _groupSelections = <String, String>{};
  Map<String, String> get groupSelections =>
      Map<String, String>.unmodifiable(_groupSelections);

  /// Pool id -> when its current node was first observed / really
  /// switched to. [exactSwitch] is false for the first kernel
  /// report after launch (the node may have been current long
  /// before), so the UI must not dress it up as a switch moment.
  final Map<String, ({DateTime at, String nodeId, bool exactSwitch})>
      _poolSelectionChangedAt =
      <String, ({DateTime at, String nodeId, bool exactSwitch})>{};

  ({DateTime at, String nodeId, bool exactSwitch})? poolSelectionChangedAt(
          ExitPool pool) =>
      _poolSelectionChangedAt[pool.id];

  /// Node id the kernel currently has selected in [pool] (urltest /
  /// selector report), or null when no report has arrived. This is
  /// the real current exit for auto pools — never a TCP-fastest
  /// guess.
  /// The exact config a connect would hand the kernel right now
  /// (same profile-for-compile, nodes, detours and options), for
  /// the match simulator to evaluate rule by rule.
  /// Candidate domains + simulator history, persisted in
  /// settings (strategy page has no direct AppController).
  List<String> get customProbeDomains =>
      _app?.settings.customProbeDomains ?? const <String>[];
  List<String> get simHistory => _app?.settings.simHistory ?? const <String>[];

  void addCustomProbeDomain(String domain) =>
      _app?.updateSettings((AppSettings settings) {
        if (!settings.customProbeDomains.contains(domain)) {
          settings.customProbeDomains.add(domain);
        }
      });

  void removeCustomProbeDomain(String domain) => _app?.updateSettings(
      (AppSettings settings) => settings.customProbeDomains.remove(domain));

  void recordSimHistory(List<String> targets) =>
      _app?.updateSettings((AppSettings settings) {
        for (final String t in targets.reversed) {
          settings.simHistory.remove(t);
          settings.simHistory.insert(0, t);
        }
        if (settings.simHistory.length > 20) {
          settings.simHistory.removeRange(20, settings.simHistory.length);
        }
      });

  void clearSimHistory() => _app
      ?.updateSettings((AppSettings settings) => settings.simHistory.clear());

  /// 链路追踪勾选状态（持久化）：勾选才参与测试。
  Set<String> get traceEnabledConditions => <String>{
        ...?_app?.settings.traceEnabledConditions,
        if (_app == null) ...<String>['domain', 'app'],
      };

  void setTraceConditionEnabled(String key, bool enabled) =>
      _app?.updateSettings((AppSettings settings) {
        if (enabled) {
          if (!settings.traceEnabledConditions.contains(key)) {
            settings.traceEnabledConditions.add(key);
          }
        } else {
          settings.traceEnabledConditions.remove(key);
        }
      });

  /// 链路追踪测过的应用（持久化，最新在前）：应用选择处以
  /// 历史 chips 展示，点按填入。空 = 还没测过任何应用。
  List<TraceAppHistoryEntry> get traceAppHistory =>
      _app?.settings.traceAppHistory ?? const <TraceAppHistoryEntry>[];

  /// Record one app that actually took part in a trace run:
  /// newest first, deduped by package name (the display name is
  /// refreshed), capped at 12 like the persisted parse.
  void recordTraceAppHistory({
    required String name,
    required String packageName,
  }) {
    final String pkg = packageName.trim();
    if (pkg.isEmpty) return;
    _app?.updateSettings((AppSettings settings) {
      settings.traceAppHistory.removeWhere(
        (TraceAppHistoryEntry e) => e.packageName == pkg,
      );
      settings.traceAppHistory.insert(
        0,
        TraceAppHistoryEntry(
          name: name.trim().isEmpty ? pkg : name.trim(),
          packageName: pkg,
        ),
      );
      if (settings.traceAppHistory.length > 12) {
        settings.traceAppHistory
            .removeRange(12, settings.traceAppHistory.length);
      }
    });
  }

  /// Delete one history chip (by package name). The currently
  /// selected app in the picker is untouched — this only forgets
  /// the history entry.
  void removeTraceAppHistory(String packageName) =>
      _app?.updateSettings((AppSettings settings) {
        settings.traceAppHistory.removeWhere(
          (TraceAppHistoryEntry e) => e.packageName == packageName,
        );
      });

  Map<String, dynamic> compiledConfigForSimulation() => compileConfig(
        _profileForCompile(),
        _nodes,
        detourByNodeId: _nodeDetours,
        chainHopsByNodeId: _nodeChainHops,
        options: compileOptions,
      );

  String? kernelSelectedNodeId(ExitPool pool) {
    final String? selectedTag = kernelSelectedTag(pool);
    if (selectedTag == null) return null;
    return _compiledTags().tagToNodeId[selectedTag];
  }

  /// Raw outbound tag the kernel currently selects for [pool],
  /// including non-node members [kernelSelectedNodeId] cannot
  /// represent (`direct` for a DIRECT member, `<pool>链路N` for
  /// a chain pool's last hop). Null before any kernel report.
  String? kernelSelectedTag(ExitPool pool) {
    final tags = _compiledTags();
    final String? poolTag = tags.poolTags[pool.id];
    if (poolTag == null) return null;
    final String? selectedTag = _groupSelections[poolTag];
    return (selectedTag == null || selectedTag.isEmpty) ? null : selectedTag;
  }

  /// The pool the home current-exit card governs and the proxy
  /// 全部 page pins into: the profile's final (default) pool,
  /// else the shared `pool-proxy`, else the first pool. In a
  /// final-direct scene the proxy pool still governs proxied
  /// categories, so it stays primary there.
  ExitPool? get primaryPool {
    final List<ExitPool> pools = _profile.pools;
    if (pools.isEmpty) return null;
    if (!_profile.finalDirect) {
      for (final ExitPool pool in pools) {
        if (pool.id == _profile.finalPoolId) return pool;
      }
    }
    for (final ExitPool pool in pools) {
      if (pool.id == kFallbackPoolId) return pool;
    }
    return pools.first;
  }

  /// THE current-exit resolver. Manual = the pinned member (or
  /// the compiler's selector default, the first member, when the
  /// pin is missing / stale). Auto / smart / failover /
  /// load-balance = the kernel-reported selection; before any
  /// kernel report the best measured member is returned as
  /// [CurrentExitBasis.predicted], never dressed up as real.
  /// Chain pools report the last hop only when the whole chain
  /// is usable; a broken chain reports no exit (never the last
  /// remaining hop). Direct / reject pins and kernel direct
  /// selections carry no node.
  ///
  /// Reading this never probes: selection changes must not
  /// trigger urltest sweeps (feedback loop, see _onGroups).
  CurrentExit currentExitOf(ExitPool pool) => _currentExitOf(pool, <String>{});

  CurrentExit _currentExitOf(ExitPool pool, Set<String> visitingPools) {
    if (pool.isChain) {
      if (!visitingPools.add(pool.id)) {
        return const CurrentExit(null, CurrentExitBasis.none);
      }
      final Map<String, ProxyNode> byId = _nodesById;
      final Set<String> seen = <String>{};
      ProxyNode? last;
      for (final ChainHop hop in pool.chainHops) {
        if (!seen.add(hop.encode)) {
          return const CurrentExit(null, CurrentExitBasis.none);
        }
        switch (hop.mode) {
          case ChainFrontMode.node:
            final ProxyNode? node = byId[hop.nodeId];
            if (node == null ||
                !node.isUsableExit ||
                node.protocol == ProxyProtocol.wireguard) {
              return const CurrentExit(null, CurrentExitBasis.none);
            }
            last = node;
          case ChainFrontMode.pool:
            final ExitPool? hopPool = _profile.poolById(hop.poolId);
            if (hopPool == null) {
              return const CurrentExit(null, CurrentExitBasis.none);
            }
            final CurrentExit hopExit = _currentExitOf(hopPool, visitingPools);
            if (hopExit.node == null) {
              return const CurrentExit(null, CurrentExitBasis.none);
            }
            last = hopExit.node;
          case ChainFrontMode.none || ChainFrontMode.inherit:
            return const CurrentExit(null, CurrentExitBasis.none);
        }
      }
      return last == null
          ? const CurrentExit(null, CurrentExitBasis.none)
          : CurrentExit(last, CurrentExitBasis.chainLastHop);
    }
    final List<ProxyNode> members = poolMembers(pool);
    if (pool.selectorType == SelectorType.manual) {
      if (pool.selectedNodeId == kDirectMemberId && pool.includeDirect) {
        return const CurrentExit(null, CurrentExitBasis.direct);
      }
      if (pool.selectedNodeId == kRejectMemberId) {
        return const CurrentExit(null, CurrentExitBasis.reject);
      }
      if (pool.selectedNodeId == kDirectMemberId) {
        // DIRECT pin without a DIRECT member: broken, not the
        // first proxy member.
        return const CurrentExit(null, CurrentExitBasis.none);
      }
      for (final ProxyNode member in members) {
        if (member.id == pool.selectedNodeId) {
          return CurrentExit(member, CurrentExitBasis.manual);
        }
      }
      if (members.isNotEmpty) {
        // Compiler selector default: first member tag.
        return CurrentExit(members.first, CurrentExitBasis.manual);
      }
      if (pool.includeDirect) {
        return const CurrentExit(null, CurrentExitBasis.direct);
      }
      return const CurrentExit(null, CurrentExitBasis.none);
    }
    if (kernelSelectedTag(pool) == kDirectTag) {
      return const CurrentExit(null, CurrentExitBasis.direct);
    }
    final String? kernelId = kernelSelectedNodeId(pool);
    for (final ProxyNode member in members) {
      if (member.id == kernelId) {
        return CurrentExit(
          member,
          connected ? CurrentExitBasis.kernel : CurrentExitBasis.lastKernel,
        );
      }
    }
    final ProxyNode? predicted = _predictedExit(pool, members);
    if (predicted != null) {
      return CurrentExit(predicted, CurrentExitBasis.predicted);
    }
    return const CurrentExit(null, CurrentExitBasis.none);
  }

  /// Best measured member for the 预计 display: smart ranks by
  /// smart score (latency + failure rate + jitter), other auto
  /// modes by latest latency. Unmeasured / failed members never
  /// win; null when nothing has a successful measurement.
  ProxyNode? _predictedExit(ExitPool pool, List<ProxyNode> members) {
    ProxyNode? best;
    double bestKey = -1;
    for (final ProxyNode member in members) {
      final NodeLatency? latency = _app?.latencyOf(member.id);
      if (latency == null || !latency.ok) continue;
      final double key = pool.selectorType == SelectorType.smart
          ? (latency.smartScore ?? 0).toDouble()
          : 100000.0 / (latency.latencyMs! + 1);
      if (key > bestKey) {
        bestKey = key;
        best = member;
      }
    }
    return best;
  }

  final List<void Function()> _groupsWaiters = <void Function()>[];

  void _onGroups(List<KernelGroup> groups) {
    // Snapshot the UI-visible selection / probe-ledger state:
    // a kernel re-pick or a fresh ledger stamp must reach the
    // home orb node information and pool cards even when no
    // latency value changed (recording latencies notifies via
    // the app controller, but selection/timing alone did not).
    final Map<String, String> selectionsBefore =
        Map<String, String>.of(_groupSelections);
    final Map<String, DateTime> probeBefore =
        Map<String, DateTime>.of(_lastPoolProbeAt);
    final Map<String, DateTime> attemptBefore =
        Map<String, DateTime>.of(_lastPoolProbeAttemptAt);
    final Set<String> allFailedBefore = Set<String>.of(_lastPoolProbeAllFailed);
    final int ledgerSizeBefore = _nodeProbeLedger.length;
    final tags = _compiledTags();
    final Map<String, String> nodeIdByTag = tags.tagToNodeId;
    final Map<String, ({int? ms, String? error})> changed =
        <String, ({int? ms, String? error})>{};
    final Map<String, DateTime> changedAt = <String, DateTime>{};
    final Map<String, String> poolIdByTag = <String, String>{
      for (final MapEntry<String, String> e in tags.poolTags.entries)
        e.value: e.key,
    };
    // Fresh urltest failures: evidence for manual fault
    // switching. A manual pin's node measured dead by a kernel
    // urltest group it also belongs to gets one directed retest;
    // only a second failure switches it. Repeated reports of the
    // same measurement (same stamp) and stale history do not
    // re-trigger.
    final Set<String> freshFailures = <String>{};
    final int nowSec = _clock().millisecondsSinceEpoch ~/ 1000;
    _beginLedgerBatch();
    try {
      for (final KernelGroup group in groups) {
        // Kernel periodic urltest is a real probe: record it in
        // the global node+URL ledger so app-side schedules
        // reference it instead of re-probing nodes the kernel
        // just measured. Only a pool's own urltest group
        // reports here (manual/chain selector
        // reports carry no URL-attributable measurement and are
        // not recorded under the pool's URL).
        final String? probedPoolId = poolIdByTag[group.tag];
        if (probedPoolId != null) {
          final ExitPool? probedPool = _profile.poolById(probedPoolId);
          if (probedPool != null && _poolIsUrltest(probedPool)) {
            _recordPoolProbeResults(
                probedPool, <String, ({DateTime at, bool ok})>{
              for (final KernelGroupItem item in group.items)
                if (item.urlTestTimeSec > 0 && nodeIdByTag[item.tag] != null)
                  nodeIdByTag[item.tag]!: (
                    at: DateTime.fromMillisecondsSinceEpoch(
                        item.urlTestTimeSec * 1000),
                    ok: item.urlTestDelayMs > 0,
                  ),
            });
          }
        }
        if (group.selected.isNotEmpty &&
            _groupSelections[group.tag] != group.selected) {
          final bool firstReport = !_groupSelections.containsKey(group.tag);
          _groupSelections[group.tag] = group.selected;
          final String? selectedPoolId = poolIdByTag[group.tag];
          final String? selectedNodeId = nodeIdByTag[group.selected];
          if (selectedPoolId != null && selectedNodeId != null) {
            _poolSelectionChangedAt[selectedPoolId] = (
              at: _clock(),
              nodeId: selectedNodeId,
              exactSwitch: !firstReport,
            );
          }
        }
        for (final KernelGroupItem item in group.items) {
          final String? nodeId = nodeIdByTag[item.tag];
          if (nodeId == null || item.urlTestTimeSec <= 0) continue;
          final DateTime itemAt =
              DateTime.fromMillisecondsSinceEpoch(item.urlTestTimeSec * 1000);
          final int? previousSec = _urlTestTimes[nodeId];
          // Stale report guard: a group report stamped before
          // the newest measurement we already hold (per-node
          // success, a fresher group round) must not overwrite
          // it — an old failure flipping a healthy node to
          // 未连通 was exactly this. Equal stamps: success wins.
          final NodeLatency? stored = _app?.latencyOf(nodeId);
          // Kernel stamps are second-granular: a stored record
          // inside the report's second may predate the actual
          // measurement, so only a record past that second is
          // definitely newer.
          final bool storedNewer = stored?.checkedAt != null &&
              stored!.checkedAt!
                  .isAfter(itemAt.add(const Duration(seconds: 1)));
          final bool staleItem =
              previousSec != null && item.urlTestTimeSec < previousSec;
          if (item.urlTestDelayMs <= 0 &&
              !staleItem &&
              !storedNewer &&
              !(stored?.ok == true &&
                  stored?.checkedAt != null &&
                  !stored!.checkedAt!.isBefore(itemAt)) &&
              (previousSec == null || item.urlTestTimeSec > previousSec) &&
              item.urlTestTimeSec >= nowSec - 1800 &&
              item.urlTestTimeSec <= nowSec + 300) {
            freshFailures.add(nodeId);
          }
          if (staleItem || storedNewer) continue;
          if (previousSec == null || item.urlTestTimeSec > previousSec) {
            _urlTestTimes[nodeId] = item.urlTestTimeSec;
          }
          final DateTime? alreadyAt = changedAt[nodeId];
          if (alreadyAt != null && alreadyAt.isAfter(itemAt)) continue;
          final int? delay =
              item.urlTestDelayMs > 0 ? item.urlTestDelayMs : null;
          if (delay != null) {
            // Write on delay change OR when the shared store has
            // no matching record: the in-memory delay alone used
            // to suppress the write, leaving a node the kernel
            // measured showing 未测速 in every list reading the
            // store (record cleared / never landed).
            if (_urlTestDelays[nodeId] != delay ||
                stored == null ||
                stored.latencyMs != delay ||
                alreadyAt != null) {
              changed[nodeId] = (ms: delay, error: null);
              changedAt[nodeId] = itemAt;
            }
            _urlTestDelays[nodeId] = delay;
          } else {
            // Equal-stamp failure never replaces a success from
            // this same report batch.
            if (alreadyAt != null &&
                !alreadyAt.isBefore(itemAt) &&
                changed[nodeId]?.ms != null) {
              continue;
            }
            if (stored?.ok == true &&
                stored?.checkedAt != null &&
                !stored!.checkedAt!.isBefore(itemAt)) {
              continue;
            }
            _urlTestDelays.remove(nodeId);
            // Record the failure even when the node never succeeded
            // (otherwise it stays 未测速 forever), but only when the
            // stored record is not already this same failure, so
            // repeated group reports do not spam history.
            if (stored == null || stored.ok || stored.source != 'urltest') {
              changed[nodeId] = (ms: null, error: '经代理未连通');
              changedAt[nodeId] = itemAt;
            }
          }
        }
      }
    } finally {
      _endLedgerBatch();
    }
    if (changed.isNotEmpty) {
      _app?.recordLatencyOutcomes(changed,
          source: 'urltest', checkedAts: changedAt);
    }
    for (final void Function() waiter
        in List<void Function()>.of(_groupsWaiters)) {
      waiter();
    }
    // Reload selection restore (one-shot): the first groups
    // report after a hot reload re-selects the pre-reload picks
    // on selector groups that still exist with that member.
    // urltest groups reject selectOutbound in the native layer,
    // so skip them instead of issuing a doomed RPC (and its
    // failure log) on every reload. Manual groups whose current
    // profile prescribes a different pick are also skipped — a
    // manual choice made since the snapshot wins. The pending
    // map is cleared before any RPC, so the restore can never
    // re-trigger itself on the next report.
    final Map<String, String>? restore =
        groups.isEmpty ? null : _pendingSelectionRestore;
    if (restore != null) {
      _pendingSelectionRestore = null;
      final Map<String, String> desiredManual = _desiredManualSelections();
      for (final KernelGroup group in groups) {
        if (group.type != 'selector') continue;
        final String? wanted = restore[group.tag];
        if (wanted == null || wanted == group.selected) continue;
        if (desiredManual[group.tag] != null &&
            desiredManual[group.tag] != wanted) {
          continue;
        }
        if (!group.items.any((KernelGroupItem i) => i.tag == wanted)) {
          continue;
        }
        unawaited(() async {
          bool ok = false;
          try {
            ok = await KernelChannel.selectOutbound(group.tag, wanted)
                .timeout(const Duration(seconds: 5));
          } catch (_) {
            ok = false;
          }
          if (ok && !_disposed) {
            _groupSelections[group.tag] = wanted;
            notifyListeners();
          }
        }());
      }
    }
    // Deliberately no probe on selection change: urlTestGroup
    // re-probes the whole group and can re-pick the exit, so
    // probing because the selection changed feeds back into
    // another selection change (the exit card visibly flapped
    // between near-equal nodes). Delays for the new selection
    // already arrive with this group report.
    if (freshFailures.isNotEmpty && connected) {
      unawaited(checkManualFailover(
        trigger: 'urltest 报告失败',
        evidenceNodeIds: freshFailures,
      ));
    }
    // Kernel re-pick may have moved the primary exit.
    _syncNotificationLabels();
    bool mapChanged<K, V>(Map<K, V> before, Map<K, V> after) =>
        before.length != after.length ||
        before.entries.any((MapEntry<K, V> e) => after[e.key] != e.value);
    if (changed.isNotEmpty ||
        mapChanged(selectionsBefore, _groupSelections) ||
        mapChanged(probeBefore, _lastPoolProbeAt) ||
        mapChanged(attemptBefore, _lastPoolProbeAttemptAt) ||
        allFailedBefore.length != _lastPoolProbeAllFailed.length ||
        !allFailedBefore.containsAll(_lastPoolProbeAllFailed) ||
        ledgerSizeBefore != _nodeProbeLedger.length) {
      notifyListeners();
    }
  }

  /// Manual 测速全部： force-sweeps every urltest pool group and
  /// waits for fresh delay reports. Returns node id -> delay ms
  /// (null = triggered but no report within [timeout]).
  /// Requires a running kernel; returns empty when not
  /// connected or when no pool's trigger landed (kernel not
  /// ready: nothing was measured, so no member is recorded as a
  /// timeout and the ledger is not stamped). Manual sweeps
  /// ignore due-checks; a round whose member coverage reaches
  /// the threshold stamps the ledger, resetting every
  /// automatic schedule's clock.
  Future<Map<String, int?>> urlTestAll({
    Duration timeout = const Duration(seconds: 15),
  }) =>
      urlTestPools(urltestPoolIds(_profile, _nodes), timeout: timeout);

  /// Manual scoped sweep: only [poolIds] (intersected with real
  /// urltest pools) are probed — 点本组只测本组，其他池出口不动.
  /// Manual is the one forced re-probe entry: it ignores
  /// ledger freshness and refreshes the ledger for every
  /// sharing pool to reference.
  Future<Map<String, int?>> urlTestPools(
    Set<String> poolIds, {
    Duration timeout = const Duration(seconds: 15),
  }) =>
      _urlTestPools(poolIds, timeout: timeout, force: true);

  Future<Map<String, int?>> _urlTestPools(
    Set<String> poolIds, {
    Duration timeout = const Duration(seconds: 15),
    required bool force,
  }) async {
    final Set<String> wantedPools =
        poolIds.intersection(urltestPoolIds(_profile, _nodes));
    if (wantedPools.isEmpty || !connected || _nodes.isEmpty) {
      return const <String, int?>{};
    }
    final Future<Map<String, int?>>? inFlight = _urlTestSweepInFlight;
    if (inFlight != null) {
      final Set<String> covered = _urlTestSweepPoolIds ?? const <String>{};
      if (covered.containsAll(wantedPools)) return inFlight;
      // Wider than the running sweep: wait for it, then sweep
      // only the remainder the running sweep did not cover.
      await inFlight.catchError((Object _) => const <String, int?>{});
      final Map<String, int?> rest = await _urlTestPools(
          wantedPools.difference(covered),
          timeout: timeout,
          force: force);
      return rest;
    }
    late final Future<Map<String, int?>> sweep;
    sweep = () async {
      try {
        if (!connected || _nodes.isEmpty) return const <String, int?>{};
        // Null = no trigger landed (kernel not ready): the whole
        // sweep is abandoned — no ledger stamp, no latency
        // writes.
        final Map<String, int?>? result =
            await _urlTestRound(wantedPools, timeout, force: force);
        return result ?? const <String, int?>{};
      } finally {
        if (identical(_urlTestSweepInFlight, sweep)) {
          _urlTestSweepInFlight = null;
          _urlTestSweepPoolIds = null;
        }
      }
    }();
    _urlTestSweepInFlight = sweep;
    _urlTestSweepPoolIds = wantedPools;
    return sweep;
  }

  /// Manual sweep for a node scope. By default （单节点测速）
  /// borrows the single urltest pool covering the most of
  /// [nodeIds] (final pool wins ties) instead of sweeping every
  /// pool and re-picking other exits as a side effect. With
  /// [coverAll] （测速全部 / 订阅测速， where the user explicitly
  /// asked for the whole scope) every urltest pool containing a
  /// target node is swept, so coverage is the full scope rather
  /// than whichever one pool happened to cover the most.
  /// Nodes in no urltest pool stay absent from the result.
  Future<Map<String, int?>> urlTestForNodes(
    Set<String> nodeIds, {
    Duration timeout = const Duration(seconds: 15),
    bool coverAll = false,
  }) async {
    final Set<String> urltestPools = urltestPoolIds(_profile, _nodes);
    if (coverAll) {
      final Set<String> covering = <String>{
        for (final ExitPool pool in _profile.pools)
          if (urltestPools.contains(pool.id) &&
              poolMembers(pool).any((ProxyNode n) => nodeIds.contains(n.id)))
            pool.id,
      };
      if (covering.isEmpty) return const <String, int?>{};
      return urlTestPools(covering, timeout: timeout);
    }
    String? bestPoolId;
    int bestCover = 0;
    for (final ExitPool pool in _profile.pools) {
      if (!urltestPools.contains(pool.id)) continue;
      final int cover = poolMembers(pool)
          .where((ProxyNode n) => nodeIds.contains(n.id))
          .length;
      if (cover > bestCover ||
          (cover == bestCover &&
              cover > 0 &&
              pool.id == _profile.finalPoolId)) {
        bestCover = cover;
        bestPoolId = pool.id;
      }
    }
    if (bestPoolId == null) return const <String, int?>{};
    return urlTestPools(<String>{bestPoolId}, timeout: timeout);
  }

  /// Picker-open补测: opening a pool's node selector while
  /// connected, with members still 未测速， sweeps this pool once
  /// so the list the user is looking at fills in — only when
  /// the pool's own mode auto-probes and the ledger says due
  /// (a member measured through a sharing pool at the same URL
  /// is not 未测速）. Manual and chain pools never auto-probe
  /// (their selector carries an explicit 测速本池 button).
  /// Not gated by connectProbeEnabled (that switch governs the
  /// connect exit probe only). Debounced per pool and
  /// coalesced with in-flight sweeps / the exit probe.
  /// Returns whether a sweep was fired.
  final Map<String, DateTime> _pickerProbeAttemptAt = <String, DateTime>{};

  bool maybeProbePoolOnPickerOpen(String poolId) {
    if (!connected) return false;
    final ExitPool? pool = _profile.poolById(poolId);
    if (pool == null || pool.isChain || !isUrltestPool(poolId)) {
      return false;
    }
    if (!poolHasUnmeasuredMember(pool)) return false;
    if (!_poolProbeDue(poolId, _effectivePoolInterval(pool))) return false;
    if ((_urlTestSweepPoolIds?.contains(poolId) ?? false) ||
        _probingExitPoolId == poolId) {
      return false;
    }
    final DateTime now = _clock();
    final DateTime? last = _pickerProbeAttemptAt[poolId];
    if (last != null && now.difference(last) < pickerProbeDebounce) {
      return false;
    }
    _pickerProbeAttemptAt[poolId] = now;
    unawaited(_probeExpiredNodes(<String>{poolId}));
    return true;
  }

  /// Manual 测速本池： one explicit forced sweep of [poolId]'s
  /// members, ignoring ledger freshness. Connected urltest
  /// pools sweep through the
  /// kernel; a purely manual pool borrows the urltest pool
  /// covering most members for through-proxy delays and TCP
  /// probes the uncovered remainder directly (the app's own
  /// traffic never enters the TUN), so every member gets a
  /// real measurement or an honest failure — UDP members with
  /// no urltest coverage stay unmeasured, never fake-failed.
  /// Disconnected is TCP only. Results land in the shared
  /// latency store; the manual pin never moves for latency.
  /// Concurrent calls for one pool coalesce.
  final Map<String, Future<PoolProbeSummary>> _manualPoolProbeInFlight =
      <String, Future<PoolProbeSummary>>{};

  Future<PoolProbeSummary> manualProbePool(String poolId) {
    final Future<PoolProbeSummary>? inFlight = _manualPoolProbeInFlight[poolId];
    if (inFlight != null) return inFlight;
    late final Future<PoolProbeSummary> run;
    run = () async {
      try {
        return await _manualProbePool(poolId);
      } finally {
        if (identical(_manualPoolProbeInFlight[poolId], run)) {
          _manualPoolProbeInFlight.remove(poolId);
        }
      }
    }();
    _manualPoolProbeInFlight[poolId] = run;
    return run;
  }

  Future<PoolProbeSummary> _manualProbePool(String poolId) async {
    const PoolProbeSummary empty = (
      total: 0,
      measured: 0,
      ok: 0,
      unsupported: 0,
      fastestMs: null,
      fastestNodeId: null,
      viaUrltest: false,
      viaTcp: false,
    );
    final ExitPool? pool = _profile.poolById(poolId);
    if (pool == null) return empty;
    final List<ProxyNode> members = poolMembers(pool);
    if (members.isEmpty) return empty;
    final Map<String, ProbeResult> results = <String, ProbeResult>{};
    bool viaUrltest = false;
    bool viaTcp = false;
    if (connected) {
      final Set<String> memberIds = members.map((ProxyNode n) => n.id).toSet();
      final Map<String, int?> delays = isUrltestPool(poolId)
          ? await urlTestPools(<String>{poolId})
          : await urlTestForNodes(memberIds);
      viaUrltest = delays.isNotEmpty;
      for (final ProxyNode member in members) {
        if (!delays.containsKey(member.id)) continue;
        final int? ms = delays[member.id];
        // Null here is a reported, retest-confirmed failure
        // (unreported members are absent and TCP-probed below),
        // never an unreported member dressed as a timeout.
        results[member.id] = ms == null
            ? const ProbeResult(error: '经代理未连通')
            : ProbeResult(latencyMs: ms);
      }
      // Uncovered members (manual-only nodes, or a refused
      // kernel sweep) still get a real TCP measurement instead
      // of staying 未测速 behind a button that did nothing.
      final List<ProxyNode> uncovered = <ProxyNode>[
        for (final ProxyNode member in members)
          if (!results.containsKey(member.id)) member,
      ];
      if (uncovered.isNotEmpty) {
        viaTcp = true;
        final Map<String, ProbeResult> tcp = await _nodeBatchProbe(uncovered);
        _app?.recordProbeResults(tcp, source: 'tcp');
        results.addAll(tcp);
      }
    } else {
      viaTcp = true;
      final Map<String, ProbeResult> tcp = await _nodeBatchProbe(members);
      _app?.recordProbeResults(tcp, source: 'tcp');
      results.addAll(tcp);
    }
    int ok = 0;
    int unsupported = 0;
    int? fastestMs;
    String? fastestNodeId;
    for (final MapEntry<String, ProbeResult> e in results.entries) {
      if (e.value.unsupported) {
        unsupported++;
      } else if (e.value.ok) {
        ok++;
        if (fastestMs == null || e.value.latencyMs! < fastestMs) {
          fastestMs = e.value.latencyMs;
          fastestNodeId = e.key;
        }
      }
    }
    _stampPoolAttemptFromResults(
      pool,
      measuredAny: results.isNotEmpty && unsupported < results.length,
      anyOk: ok > 0,
    );
    notifyListeners();
    return (
      total: members.length,
      measured: results.length - unsupported,
      ok: ok,
      unsupported: unsupported,
      fastestMs: fastestMs,
      fastestNodeId: fastestNodeId,
      viaUrltest: viaUrltest,
      viaTcp: viaTcp,
    );
  }

  /// One sweep round. Returns null when no pool's trigger
  /// landed (disconnected at trigger time, or every urlTestGroup
  /// RPC refused / errored): the round is abandoned whole — no
  /// ledger stamp, no latency writes — because nothing was
  /// measured. Members of pools whose trigger refused stay
  /// absent from a partial round's result for the same reason.
  /// A landed round records every measured member result
  /// into the global node+URL ledger; unreported members are
  /// retest-confirmed per node or left unmeasured.
  /// Non-[force] (automatic) rounds re-check ledger due right
  /// before triggering: a pool measured fresh through a
  /// sharing pool since dispatch is referenced, not re-probed.
  /// [force] is manual 测速 only.
  Future<Map<String, int?>?> _urlTestRound(
    Set<String> sweepPoolIds,
    Duration timeout, {
    required bool force,
  }) async {
    final tags = _compiledTags();
    // Only members of the swept urltest pools get a report.
    // Manual / chain pools compile to selectors and nodes
    // outside every swept pool are never probed: absent from
    // the result (unmeasured), never a fake timeout
    // overwriting good data.
    Set<String> urltestPools =
        sweepPoolIds.intersection(urltestPoolIds(_profile, _nodes));
    if (!force) {
      urltestPools = urltestPools.where((String poolId) {
        final ExitPool? pool = _profile.poolById(poolId);
        return pool != null &&
            _poolProbeDue(poolId, _effectivePoolInterval(pool));
      }).toSet();
      if (urltestPools.isEmpty) return const <String, int?>{};
    }
    final Map<String, Set<String>> membersByPool = <String, Set<String>>{
      for (final ExitPool pool in _profile.pools)
        if (urltestPools.contains(pool.id))
          pool.id: <String>{
            for (final ProxyNode n in poolMembers(pool))
              if (tags.nodeTags.containsKey(n.id)) n.id,
          },
    };
    // Filled in once triggers land: only members of pools whose
    // trigger returned true are waited on / recorded.
    final Set<String> wanted = <String>{};
    final Map<String, int?> results = <String, int?>{};
    // Only reports stamped in/after the trigger second count, so
    // stale history cannot masquerade as a fresh measurement (a
    // same-second stamp is at most a second old, which is fresh
    // enough and avoids waiting out the timeout on fast sweeps).
    final int triggerSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final Set<String> reported = <String>{};
    final Completer<void> done = Completer<void>();
    void check() {
      if (done.isCompleted || wanted.isEmpty) return;
      for (final String id in wanted) {
        final int? at = _urlTestTimes[id];
        if (at != null && at >= triggerSec) {
          reported.add(id);
          results[id] = _urlTestDelays[id];
        }
      }
      if (reported.length >= wanted.length) done.complete();
    }

    Set<String> triggeredPoolsThisRound = const <String>{};
    _groupsWaiters.add(check);
    try {
      // Re-check right before triggering, then wait for every
      // trigger's verdict: urlTestGroup returning false (or
      // throwing) means the kernel command client was not ready
      // and no probe ran. Treating that as a measurement used
      // to stamp the ledger and, after the full timeout, record
      // every member as 经代理测速超时 over its real latency.
      if (!connected) {
        _log('info', '经代理测速跳过：内核未就绪，本次未测');
        return null;
      }
      final DateTime deadline = DateTime.now().add(timeout);
      // 节点级去重：同测速网址下，成员集合相同或为另一池子集
      // 的池（模板池 includeAll + 专属池子集）只触发覆盖最大
      // 的代表组测一遍，其余池共享本轮结果落账，不按池重复
      // 整组测同一批节点。
      final List<String> poolsBySize = urltestPools.toList()
        ..sort((String a, String b) => (membersByPool[b]?.length ?? 0)
            .compareTo(membersByPool[a]?.length ?? 0));
      final Map<String, Set<String>> poolsByRepresentative =
          <String, Set<String>>{};
      for (final String poolId in poolsBySize) {
        final ExitPool? pool = _profile.poolById(poolId);
        if (pool == null) continue;
        final Set<String> members = membersByPool[poolId] ?? const <String>{};
        String? representative;
        for (final String candidate in poolsByRepresentative.keys) {
          final ExitPool? candidatePool = _profile.poolById(candidate);
          if (candidatePool == null) continue;
          if (effectiveProbeUrlForPool(candidatePool) !=
              effectiveProbeUrlForPool(pool)) {
            continue;
          }
          final Set<String> candidateMembers =
              membersByPool[candidate] ?? const <String>{};
          if (candidateMembers.containsAll(members)) {
            representative = candidate;
            break;
          }
        }
        poolsByRepresentative
            .putIfAbsent(representative ?? poolId, () => <String>{})
            .add(poolId);
      }
      final List<Future<(String, bool)>> triggers = <Future<(String, bool)>>[
        for (final String poolId in poolsByRepresentative.keys)
          if (_profile.poolById(poolId) case final ExitPool pool)
            if (_urltestTriggerTag(pool) case final String groupTag)
              () async {
                try {
                  // Bounded by the round timeout: a wedged RPC
                  // that never answers counts as not landed, it
                  // must not hang the sweep forever.
                  final bool ok = await KernelChannel.urlTestGroup(groupTag)
                      .timeout(timeout, onTimeout: () => false);
                  return (poolId, ok);
                } catch (e) {
                  _log('info', '经代理测速跳过：内核未就绪，本次未测（$groupTag）：$e');
                  return (poolId, false);
                }
              }(),
      ];
      final List<(String, bool)> verdicts = await Future.wait(triggers);
      final Set<String> triggeredPools = <String>{
        for (final (String poolId, bool ok) in verdicts)
          if (ok) ...(poolsByRepresentative[poolId] ?? <String>{poolId}),
      };
      if (triggeredPools.isEmpty) {
        _log('info', '经代理测速跳过：内核未就绪，本次未测');
        return null;
      }
      // Only pools that really probed have their members waited
      // on / recorded. The ledger stamps after the round, from
      // member coverage — trigger acceptance alone is not a
      // measurement of the whole pool.
      triggeredPoolsThisRound = triggeredPools;
      for (final String poolId in triggeredPools) {
        wanted.addAll(membersByPool[poolId] ?? const <String>{});
      }
      for (final String id in wanted) {
        results[id] = null;
      }
      check();
      final Duration remaining = deadline.difference(DateTime.now());
      if (!done.isCompleted && remaining > Duration.zero) {
        await done.future.timeout(remaining, onTimeout: () {});
      }
    } finally {
      _groupsWaiters.remove(check);
    }
    // Single-failure retest confirmation + 未报告不标超时：
    // members the kernel reported failed, and members it never
    // reported within the round, each get one per-node
    // through-proxy retest (concurrency 4, globally
    // de-duplicated). A retest success replaces the failure;
    // a retest failure is the confirmed reason. An unreported
    // member whose retest path is unavailable was simply not
    // measured: it leaves the result and the ledger untouched
    // instead of being recorded as 经代理测速超时.
    final Map<String, String> failureReasons = <String, String>{};
    final List<String> toConfirm = <String>[
      for (final MapEntry<String, int?> e in results.entries)
        if (e.value == null) e.key,
    ];
    if (toConfirm.isNotEmpty && connected) {
      // Probe URL per node: the first triggered pool containing
      // it (sharing pools share the measurement).
      final Map<String, String> urlByNode = <String, String>{};
      for (final String poolId in triggeredPoolsThisRound) {
        final ExitPool? pool = _profile.poolById(poolId);
        if (pool == null) continue;
        for (final String id in membersByPool[poolId] ?? const <String>{}) {
          urlByNode.putIfAbsent(id, () => effectiveProbeUrlForPool(pool));
        }
      }
      int confirmIndex = 0;
      Future<void> confirmWorker() async {
        while (confirmIndex < toConfirm.length) {
          final String id = toConfirm[confirmIndex++];
          final ProxyNode? node = _nodesById[id];
          final String? url = urlByNode[id];
          if (node == null || url == null) continue;
          final ProbeResult? retest = await _probeNodeUrl(node, url);
          if (retest == null) continue;
          if (retest.ok) {
            results[id] = retest.latencyMs;
            reported.add(id);
            _urlTestDelays[id] = retest.latencyMs!;
          } else {
            failureReasons[id] = retest.error ?? '经代理未连通';
            reported.add(id);
          }
        }
      }

      await Future.wait(<Future<void>>[
        for (int i = 0; i < (toConfirm.length < 4 ? toConfirm.length : 4); i++)
          confirmWorker(),
      ]);
    }
    // Unreported and unconfirmed: not measured, drop them.
    results.removeWhere(
        (String id, int? ms) => ms == null && !reported.contains(id));
    // Record the round's real measurements as urltest
    // latencies with the reason and measurement time kept.
    // Only triggered pools' measured members are in [results].
    _app?.recordLatencyOutcomes(
      <String, ({int? ms, String? error})>{
        for (final MapEntry<String, int?> e in results.entries)
          e.key: (
            ms: e.value,
            error: e.value != null ? null : failureReasons[e.key] ?? '经代理未连通',
          ),
      },
      source: 'urltest',
      checkedAts: <String, DateTime>{
        for (final String id in results.keys)
          id: _urlTestTimes[id] != null &&
                  _urlTestTimes[id]! >= triggerSec &&
                  failureReasons[id] == null
              ? DateTime.fromMillisecondsSinceEpoch(_urlTestTimes[id]! * 1000)
              : _clock(),
      },
    );
    // Ledger record from the round's own measured results;
    // sharing pools (subset / same member set + URL, one
    // representative trigger) each record the same entries.
    // 全部失败 stamps only when nothing measured succeeded
    // and no healthy member remains.
    _beginLedgerBatch();
    try {
      for (final String poolId in triggeredPoolsThisRound) {
        final ExitPool? pool = _profile.poolById(poolId);
        if (pool == null) continue;
        final Set<String> memberIds = <String>{
          for (final String id in membersByPool[poolId] ?? const <String>{})
            if (results.containsKey(id)) id,
        };
        _recordPoolProbeResults(pool, <String, ({DateTime at, bool ok})>{
          for (final String id in memberIds)
            id: (
              at: _urlTestTimes[id] != null &&
                      _urlTestTimes[id]! >= triggerSec &&
                      failureReasons[id] == null
                  ? DateTime.fromMillisecondsSinceEpoch(
                      _urlTestTimes[id]! * 1000)
                  : _clock(),
              ok: results[id] != null,
            ),
        });
        _stampPoolAttemptFromResults(
          pool,
          measuredAny: memberIds.isNotEmpty,
          anyOk: memberIds.any((String id) => results[id] != null),
        );
      }
    } finally {
      _endLedgerBatch();
    }
    notifyListeners();
    return results;
  }

  /// node id -> urlTestTime (unix seconds) of the last report.
  final Map<String, int> _urlTestTimes = <String, int>{};

  // -- traffic / logs / insights ----------------------------------------------

  static const int _maxTrafficPoints = 60;
  static const int _maxLogEntries = 300;

  final List<TrafficPoint> _trafficHistory = <TrafficPoint>[];
  List<TrafficPoint> get trafficHistory =>
      List<TrafficPoint>.unmodifiable(_trafficHistory);

  TrafficStats? _lastTraffic;
  TrafficStats? get lastTraffic => _lastTraffic;

  /// A traffic/status frame arrived for the current connect
  /// session. Reset on every new connect and when the kernel
  /// goes down, so a reconnect whose stats subscription never
  /// delivers reads as 未上报 instead of inheriting the previous
  /// session's frame (or a stale zero). Hot reloads keep it:
  /// they reuse the session and its subscription.
  bool _trafficReportedThisSession = false;
  bool get trafficReported =>
      _trafficReportedThisSession && _lastTraffic != null;

  double? _cpuPercent;

  /// App-process CPU share of all cores (%), from the native
  /// jiffies sampler riding the traffic stream / system polls.
  /// Null until two native samples exist.
  double? get cpuPercent => _cpuPercent;

  /// Kernel-reported live connection counts (CommandStatus).
  /// Null while not connected or before the first status sample,
  /// so the UI can tell "0 connections" from "not reported".
  int? get connectionsIn => connected ? _lastTraffic?.connectionsIn : null;
  int? get connectionsOut => connected ? _lastTraffic?.connectionsOut : null;

  /// Poll native stats for the system drawer: refreshes CPU even
  /// while the kernel is stopped (no traffic stream then). Only
  /// CPU is adopted; session counters stay event-driven so a
  /// stale post-stop snapshot cannot pollute session totals.
  Future<void> refreshSystemStats() async {
    try {
      final TrafficStats stats = await KernelChannel.getTrafficStats();
      if (stats.cpuPercent != null && stats.cpuPercent != _cpuPercent) {
        _cpuPercent = stats.cpuPercent;
        notifyListeners();
      }
    } catch (e) {
      // No native side (tests / other platforms): CPU stays null
      // and the UI shows it as still sampling, never a fake 0.
      _log('warn', '系统状态查询失败：$e');
    }
  }

  int _totalUplinkBytes = 0;
  int _totalDownlinkBytes = 0;

  /// Per-day buckets (`yyyy-MM-dd` -> totals), persisted with the
  /// engine state; pruned to [dailyTrafficRetentionDays].
  final Map<String, DailyTraffic> _dailyTraffic = <String, DailyTraffic>{};

  Map<String, DailyTraffic> get dailyTraffic =>
      Map<String, DailyTraffic>.unmodifiable(_dailyTraffic);

  /// Last [days] calendar days ending today, zero-filled.
  List<DailyTraffic> dailyTrafficLastDays(int days) =>
      dailyTrafficSeries(_dailyTraffic, days, now: _clock());

  DailyTraffic get todayTraffic =>
      _dailyTraffic[trafficDayKey(_clock())] ??
      DailyTraffic(day: trafficDayKey(_clock()));

  DateTime? _lastTrafficPersistAt;

  final List<EngineLogEntry> _logs = <EngineLogEntry>[];
  List<EngineLogEntry> get logs => List<EngineLogEntry>.unmodifiable(_logs);

  void _onTraffic(TrafficStats stats) {
    final previous = _lastTraffic;
    if (previous != null) {
      // Session counters reset on kernel restart; only accumulate
      // positive deltas into the lifetime and per-day totals.
      final upDelta = stats.uplinkBytes - previous.uplinkBytes;
      final downDelta = stats.downlinkBytes - previous.downlinkBytes;
      if (upDelta > 0 || downDelta > 0) {
        if (upDelta > 0) _totalUplinkBytes += upDelta;
        if (downDelta > 0) _totalDownlinkBytes += downDelta;
        final String day = trafficDayKey(_clock());
        final DailyTraffic bucket = _dailyTraffic.putIfAbsent(
          day,
          () => DailyTraffic(day: day),
        );
        bucket.add(uplink: upDelta, downlink: downDelta);
        // Traffic events arrive ~1/s while connected; persist the
        // totals at most every 30 s (plus on stop, see state
        // events). Accounting persists engine bookkeeping ONLY:
        // it must not rewrite the profile / whole app state.
        final DateTime now = _clock();
        if (_lastTrafficPersistAt == null ||
            now.difference(_lastTrafficPersistAt!) >=
                const Duration(seconds: 30)) {
          _lastTrafficPersistAt = now;
          pruneDailyTraffic(_dailyTraffic, now: now);
          _persistEngineState();
        }
      }
    }
    _lastTraffic = stats;
    // A frame landing after the kernel already went down is a
    // stale tail of the old session; it must not mark the next
    // session as reported before its own subscription delivers.
    if (_kernelState == KernelState.running ||
        _kernelState == KernelState.starting) {
      _trafficReportedThisSession = true;
    }
    if (stats.cpuPercent != null) _cpuPercent = stats.cpuPercent;
    if (!_trafficSampleDue()) return;
    // Bps are signed diffs from the kernel; clamp the counter-reset
    // negative spike to 0 before it can reach any chart.
    _trafficHistory.add(TrafficPoint(
      at: _clock(),
      downloadMbps:
          (stats.downlinkBps > 0 ? stats.downlinkBps : 0) * 8 / 1000000,
      uploadMbps: (stats.uplinkBps > 0 ? stats.uplinkBps : 0) * 8 / 1000000,
    ));
    if (_trafficHistory.length > _maxTrafficPoints) {
      _trafficHistory.removeRange(
        0,
        _trafficHistory.length - _maxTrafficPoints,
      );
    }
  }

  static final RegExp _ansiPattern = RegExp(r'\x1B\[[0-9;]*m|\[[0-9;]+m');

  /// Strip ANSI color escapes core logs carry ([36mINFO[0m ...).
  /// Kotlin strips too; this also cleans entries persisted earlier.
  static String stripAnsi(String message) =>
      message.replaceAll(_ansiPattern, '');

  /// Aggregation key: same level + same event with volatile
  /// parts stripped (core log sequence / connection id /
  /// elapsed), so repeats against the same target with the
  /// same error merge into one counted entry.
  static String _logKey(String level, String message) {
    // Benign localDNS exchanges are per-query diagnostics whose
    // only varying parts are sizes / ids / names: one counted
    // entry per level bucket, whatever the byte counts were.
    // (Failures keep their tail below so distinct errors stay
    // distinct, and an error-level line never merges into a
    // benign bucket.)
    final String lower = message.toLowerCase();
    final bool benignLocalDns = message.contains('localDNS exchange') &&
        !lower.contains('fail') &&
        !lower.contains('error') &&
        !lower.contains('timeout') &&
        !lower.contains('refused');
    if (benignLocalDns && level != 'error' && level != 'warn') {
      return 'stage-info|[stage] localDNS exchange';
    }
    String normalized = message
        // replaceAllMapped, not a '$1' replacement string:
        // Dart does not expand group references in the latter,
        // it inserts them literally (which happened to still
        // aggregate, but would erase the qtype below).
        .replaceAllMapped(
          RegExp(r'(ERROR|WARN|INFO|DEBUG|TRACE)\[\d+\]'),
          (Match m) => m[1]!,
        )
        .replaceAll(RegExp(r'\[\d+ [\d.]+(ms|s|m)\]'), '')
        // A DNS exchange failure is systemic (resolver/node
        // down), not per-name: apps reverse-resolving many
        // addresses produced one entry per PTR name, each
        // count 1, flooding the log and the error badge. Key
        // on qtype + error only; the first name stays visible
        // as the example in the merged entry's message.
        .replaceAllMapped(
          RegExp(r'(dns exchange failed for) \S+ (IN \w+:)'),
          (Match m) => '${m[1]} * ${m[2]}',
        )
        // Volatile native [stage] fields: sizes, fds, generations
        // and line counts change on every start / exchange, so
        // keying on them defeated aggregation exactly for the
        // lines that repeat most (and downgrading them from warn
        // to info/debug would have flooded worse without this).
        .replaceAllMapped(
          RegExp(
              r'\b(bytes|byteCount|sizeBytes|configBytes|fd|gen|generation|totalLines|lines|lineCount|elapsedMs|durationMs|tookMs|attempt|seq)\s*[:=]\s*-?\d+(?:\.\d+)?'),
          (Match m) => '${m[1]}=*',
        )
        .replaceAllMapped(
          RegExp(r'\b(bytes|fd|gen|totalLines|configBytes)\s+\d+\b'),
          (Match m) => '${m[1]} *',
        );
    if (message.contains('[stage]')) {
      // Remaining bare numbers in a stage line are the same
      // class of volatile diagnostics (counts, ids, elapsed);
      // the event wording is the identity. First example stays
      // visible in the merged entry's message.
      normalized = normalized.replaceAll(RegExp(r'-?\d+(?:\.\d+)?'), '*');
    }
    normalized = normalized.replaceAll(RegExp(r'\s+'), ' ').trim();
    // debug/info stage lines share one bucket so a line the
    // native side tags either way still merges into one entry;
    // warn/error keep their own buckets so a real warning or
    // error is never swallowed by a benign entry (and the
    // important-error count still counts it exactly once).
    final String bucket =
        message.contains('[stage]') && level != 'error' && level != 'warn'
            ? 'stage-info'
            : level;
    return '$bucket|$normalized';
  }

  void _log(String level, String message, {DateTime? at}) {
    final DateTime when = at ?? DateTime.now();
    final String clean = stripAnsi(message);
    // Known-benign [stage] lifecycle lines are not warnings,
    // whichever side tagged them (see _benignStageDowngrade).
    final String effectiveLevel = _benignStageDowngrade(level, clean) ?? level;
    // Merge repeats (warn/error bursts especially) into the
    // existing entry, bumped to the end so it sorts as latest.
    // debug/info [stage] lines aggregate too: downgrading them
    // out of warn must not turn one counted entry into a flood
    // of per-exchange lines.
    if (effectiveLevel == 'error' ||
        effectiveLevel == 'warn' ||
        clean.contains('[stage]') ||
        clean.contains('localDNS exchange')) {
      final String key = _logKey(effectiveLevel, clean);
      for (int i = _logs.length - 1; i >= 0; i--) {
        final EngineLogEntry e = _logs[i];
        if (_logKey(e.level, e.message) == key) {
          _logs.removeAt(i);
          _logs.add(EngineLogEntry(
            at: e.at,
            level: e.level,
            message: e.message,
            count: e.count + 1,
            lastAt: when,
          ));
          if (effectiveLevel == 'error' || effectiveLevel == 'warn') {
            _persistThrottled();
          }
          return;
        }
      }
    }
    _logs.add(EngineLogEntry(
      at: when,
      level: effectiveLevel,
      message: clean,
    ));
    if (_logs.length > _maxLogEntries) {
      _logs.removeRange(0, _logs.length - _maxLogEntries);
    }
    // Persist errors/warnings so a kernel that exits on start
    // leaves its message behind, but throttle: _persist rewrites
    // the whole state file, and error bursts (e.g. unreachable v6
    // dials) used to trigger it per line and jank the UI.
    if (effectiveLevel == 'error' || effectiveLevel == 'warn') {
      _persistThrottled();
    }
  }

  DateTime? _lastLogPersistAt;
  Timer? _logPersistTimer;

  void _persistThrottled() {
    final DateTime now = DateTime.now();
    final DateTime? last = _lastLogPersistAt;
    if (last == null || now.difference(last) >= const Duration(seconds: 5)) {
      _lastLogPersistAt = now;
      _persistEngineState();
      return;
    }
    // Flush the tail of the burst once the window opens.
    _logPersistTimer ??= Timer(const Duration(seconds: 5), () {
      _logPersistTimer = null;
      _lastLogPersistAt = DateTime.now();
      if (!_disposed) _persistEngineState();
    });
  }

  /// Notifications surface: warnings/errors plus key app events.
  /// Routine core info/debug lines stay in the log page only —
  /// they arrive by the hundred while connected.
  List<EngineLogEntry> get notifications => _logs.where((e) {
        // Routine connection refusals/unreachable stay in the
        // log only; they must not flood notifications.
        if (e.isRoutineConnectionError) return false;
        if (e.level == 'warn' || e.level == 'error') return true;
        // [stage] lifecycle diagnostics (incl. benign lines
        // downgraded out of warn) are log-page material, like
        // routine core lines — not notifications.
        return !e.message.startsWith('[core]') &&
            !e.message.startsWith('[core-file]') &&
            !e.message.contains('[stage]');
      }).toList();

  /// Badge count: distinct important errors only (aggregated,
  /// routine connection failures excluded).
  int get importantErrorCount => _logs
      .where((e) => e.level == 'error' && !e.isRoutineConnectionError)
      .length;

  // -- hit analysis (connection events) ------------------------------------

  final Map<String, _HitsAccumulator> _hits = <String, _HitsAccumulator>{};
  final Map<String, _ActiveConnectionAcc> _activeConnections =
      <String, _ActiveConnectionAcc>{};
  final Map<String, _SessionDestinationAcc> _sessionDestinations =
      <String, _SessionDestinationAcc>{};
  final Map<String, String> _sessionDestinationSeenIds = <String, String>{};
  final Map<String, _DestAttribution> _destAttributionById =
      <String, _DestAttribution>{};

  /// Set when a session ends (stopped / error); the next running
  /// transition clears the session stats first, so a reconnect
  /// after an error never mixes two sessions' destinations.
  /// Hot-reload starting→running does not set it.
  bool _sessionEnded = false;

  void _clearSessionStats() {
    _hits.clear();
    _activeConnections.clear();
    _sessionDestinations.clear();
    _sessionDestinationSeenIds.clear();
    _destAttributionById.clear();
    _closedConnections.clear();
    _sessionApps.clear();
    _originByConnectionId.clear();
    _appAttributionById.clear();
    _destSourceById.clear();
  }

  final List<ClosedConnection> _closedConnections = <ClosedConnection>[];
  final Map<String, _SessionAppAcc> _sessionApps = <String, _SessionAppAcc>{};

  /// Merged source identity per connection id (kept past close so
  /// a closing event with empty processInfo, and the destination /
  /// app aggregates, retain the identified app).
  final Map<String, ConnectionOrigin> _originByConnectionId =
      <String, ConnectionOrigin>{};
  final Map<String, _AppAttribution> _appAttributionById =
      <String, _AppAttribution>{};

  /// (host, origin key) currently refcounted in a destination's
  /// sourceApps for this connection id.
  final Map<String, (String, String)> _destSourceById =
      <String, (String, String)>{};

  /// Session destinations, busiest first. Live counts are derived
  /// from the active set at read time.
  List<SessionDestination> get sessionDestinations {
    final Map<String, int> liveByHost = <String, int>{};
    for (final _ActiveConnectionAcc acc in _activeConnections.values) {
      final String host = _sessionHostOf(acc.domain, acc.destination);
      if (host.isNotEmpty) liveByHost[host] = (liveByHost[host] ?? 0) + 1;
    }
    final list = _sessionDestinations.values
        .map((a) => SessionDestination(
              host: a.host,
              connections: a.connections,
              uplinkBytes: a.uplinkBytes,
              downlinkBytes: a.downlinkBytes,
              outbounds: List<String>.unmodifiable(a.outbounds),
              routeOutbounds: List<String>.unmodifiable(a.routeOutbounds),
              lastActiveAt: a.lastActiveAt,
              liveConnections: liveByHost[a.host] ?? 0,
              tcpBytes: a.tcpBytes,
              udpBytes: a.udpBytes,
              tcpConnections: a.tcpConnections,
              udpConnections: a.udpConnections,
              sourceApps: List<ConnectionOrigin>.unmodifiable(
                a.sourceApps.values.toList()
                  ..sort((ConnectionOrigin x, ConnectionOrigin y) {
                    final int byKind = x.kind.index.compareTo(y.kind.index);
                    if (byKind != 0) return byKind;
                    final String xn =
                        x.appName.isNotEmpty ? x.appName : x.packageName;
                    final String yn =
                        y.appName.isNotEmpty ? y.appName : y.packageName;
                    return xn.compareTo(yn);
                  }),
              ),
            ))
        .toList()
      ..sort((a, b) {
        final byBytes = b.totalBytes.compareTo(a.totalBytes);
        if (byBytes != 0) return byBytes;
        final byCount = b.connections.compareTo(a.connections);
        return byCount != 0 ? byCount : a.host.compareTo(b.host);
      });
    return list;
  }

  /// Most recently closed connections first (ring buffer, max 500,
  /// session only — cleared when the kernel stops).
  List<ClosedConnection> get recentClosedConnections =>
      List<ClosedConnection>.unmodifiable(_closedConnections.reversed);

  /// Per-source-app session traffic, busiest first (apps, plus
  /// the SkyLane-internal / LAN-device / 未识别 buckets). Live
  /// counts are derived from the active set at read time.
  List<SessionAppTraffic> get sessionAppTraffic {
    final Map<String, int> liveByKey = <String, int>{};
    for (final _ActiveConnectionAcc acc in _activeConnections.values) {
      final String key = acc.origin.key;
      liveByKey[key] = (liveByKey[key] ?? 0) + 1;
    }
    final List<SessionAppTraffic> list = _sessionApps.entries
        .map((MapEntry<String, _SessionAppAcc> e) => SessionAppTraffic(
              origin: e.value.origin,
              connections: e.value.connections,
              liveConnections: liveByKey[e.key] ?? 0,
              uplinkBytes: e.value.uplinkBytes,
              downlinkBytes: e.value.downlinkBytes,
              outbounds: List<String>.unmodifiable(e.value.outbounds),
              routeOutbounds: List<String>.unmodifiable(e.value.routeOutbounds),
              destinations: List<String>.unmodifiable(e.value.destinations),
              lastActiveAt: e.value.lastActiveAt,
              tcpBytes: e.value.tcpBytes,
              udpBytes: e.value.udpBytes,
              tcpConnections: e.value.tcpConnections,
              udpConnections: e.value.udpConnections,
            ))
        .toList()
      ..sort((SessionAppTraffic a, SessionAppTraffic b) {
        final int byBytes = b.totalBytes.compareTo(a.totalBytes);
        if (byBytes != 0) return byBytes;
        final int byCount = b.connections.compareTo(a.connections);
        return byCount != 0 ? byCount : a.origin.key.compareTo(b.origin.key);
      });
    return list;
  }

  static String _sessionHostOf(String domain, String destination) {
    if (domain.trim().isNotEmpty) return domain.trim().toLowerCase();
    final String dest = destination.trim();
    if (dest.isEmpty) return '';
    if (dest.startsWith('[')) {
      final int end = dest.indexOf(']');
      return end > 0
          ? dest.substring(1, end).toLowerCase()
          : dest.toLowerCase();
    }
    final List<String> parts = dest.split(':');
    if (parts.length == 2 && int.tryParse(parts[1]) != null) {
      return parts[0].toLowerCase();
    }
    return dest.toLowerCase();
  }

  static bool _isTcpNetwork(String network) =>
      network.trim().toLowerCase() == 'tcp';
  static bool _isUdpNetwork(String network) =>
      network.trim().toLowerCase() == 'udp';

  /// Live connections tracked from CommandConnections events.
  int get activeConnections => _activeConnections.length;

  /// Active connection list, busiest first (total bytes desc,
  /// then oldest first).
  List<ActiveConnection> get activeConnectionList {
    final list = _activeConnections.entries
        .map((e) => ActiveConnection(
              id: e.key,
              domain: e.value.domain,
              destination: e.value.destination,
              outbound: e.value.outbound,
              outboundType: e.value.outboundType,
              rule: e.value.rule,
              network: e.value.network,
              uplinkBytes: e.value.uplinkBytes,
              downlinkBytes: e.value.downlinkBytes,
              since: e.value.since,
              chain: e.value.chain,
              origin: e.value.origin,
            ))
        .toList()
      ..sort((a, b) {
        final byBytes = b.totalBytes.compareTo(a.totalBytes);
        return byBytes != 0 ? byBytes : a.since.compareTo(b.since);
      });
    return list;
  }

  /// Hits sorted by traffic desc, then connection count desc.
  List<OutboundHits> get outboundHits {
    final list = _hits.values
        .map((a) => OutboundHits(
              outbound: a.outbound,
              finalOutbound: a.finalOutbound,
              chain: a.chain,
              outboundType: a.outboundType,
              rule: a.rule,
              connections: a.connections,
              uplinkBytes: a.uplinkBytes,
              downlinkBytes: a.downlinkBytes,
            ))
        .toList()
      ..sort((a, b) {
        final byBytes = b.totalBytes.compareTo(a.totalBytes);
        return byBytes != 0 ? byBytes : b.connections.compareTo(a.connections);
      });
    return list;
  }

  void _onConnectionEvents(List<KernelConnectionEvent> events) {
    for (final event in events) {
      // Source identity, merged across this connection's events:
      // processInfo may only arrive on a later update, and a
      // closing event may carry none — neither may lose the app.
      final ConnectionOrigin origin = event.id.isEmpty
          ? ConnectionOrigin.fromEvent(event)
          : (_originByConnectionId[event.id] ?? const ConnectionOrigin())
              .merge(ConnectionOrigin.fromEvent(event));
      if (event.id.isNotEmpty) {
        _originByConnectionId[event.id] = origin;
        while (_originByConnectionId.length > 5000) {
          _originByConnectionId.remove(_originByConnectionId.keys.first);
        }
      }
      // Active list first: it tracks every live connection even
      // when hit recording is opted out for its policy below.
      // Update events for an unseen id (missed new, e.g. UI
      // attached mid-session) still create the entry.
      if (event.id.isNotEmpty) {
        if (event.isClosed) {
          final _ActiveConnectionAcc? closing =
              _activeConnections.remove(event.id);
          // Snapshot for 最近已关闭 (final deltas included). An
          // unseen id still records what the event itself carries.
          _closedConnections.add(ClosedConnection(
            id: event.id,
            domain: event.domain.isNotEmpty
                ? event.domain
                : (closing?.domain ?? ''),
            destination: event.destination.isNotEmpty
                ? event.destination
                : (closing?.destination ?? ''),
            outbound: event.outbound.isNotEmpty
                ? event.outbound
                : (closing?.outbound ?? ''),
            outboundType: event.outboundType.isNotEmpty
                ? event.outboundType
                : (closing?.outboundType ?? ''),
            rule: event.rule.isNotEmpty ? event.rule : (closing?.rule ?? ''),
            network: event.network.isNotEmpty
                ? event.network
                : (closing?.network ?? ''),
            uplinkBytes: (closing?.uplinkBytes ?? 0) +
                (event.uplinkDelta > 0 ? event.uplinkDelta : 0),
            downlinkBytes: (closing?.downlinkBytes ?? 0) +
                (event.downlinkDelta > 0 ? event.downlinkDelta : 0),
            since: closing?.since ?? _clock(),
            closedAt: _clock(),
            chain: event.chain.isNotEmpty
                ? event.chain
                : (closing?.chain ?? const <String>[]),
            origin: (closing?.origin ?? const ConnectionOrigin()).merge(origin),
          ));
          while (_closedConnections.length > 500) {
            _closedConnections.removeAt(0);
          }
        } else {
          final acc = _activeConnections.putIfAbsent(
            event.id,
            () => _ActiveConnectionAcc(_clock()),
          );
          if (event.domain.isNotEmpty) acc.domain = event.domain;
          if (event.destination.isNotEmpty) {
            acc.destination = event.destination;
          }
          if (event.outbound.isNotEmpty) acc.outbound = event.outbound;
          if (event.chain.isNotEmpty) acc.chain = event.chain;
          if (event.outboundType.isNotEmpty) {
            acc.outboundType = event.outboundType;
          }
          if (event.rule.isNotEmpty) acc.rule = event.rule;
          if (event.network.isNotEmpty) acc.network = event.network;
          acc.origin = acc.origin.merge(origin);
          if (event.uplinkDelta > 0) acc.uplinkBytes += event.uplinkDelta;
          if (event.downlinkDelta > 0) {
            acc.downlinkBytes += event.downlinkDelta;
          }
          // Bound the map if a closed event is ever missed:
          // evict the oldest entries past the cap.
          while (_activeConnections.length > 1000) {
            String? oldestId;
            DateTime? oldestAt;
            _activeConnections.forEach((id, value) {
              if (oldestAt == null || value.since.isBefore(oldestAt!)) {
                oldestId = id;
                oldestAt = value.since;
              }
            });
            if (oldestId == null) break;
            _activeConnections.remove(oldestId);
          }
        }
      }
      // Session destination accumulation: independent of the
      // per-policy 记录命中 opt-out below (this is the user's own
      // destination ranking, not policy hit statistics).
      {
        String host = _sessionHostOf(event.domain, event.destination);
        if (host.isEmpty && event.isClosed && event.id.isNotEmpty) {
          host = _sessionDestinationSeenIds[event.id] ?? '';
        }
        if (host.isNotEmpty) {
          final _SessionDestinationAcc dest = _sessionDestinations.putIfAbsent(
            host,
            () => _SessionDestinationAcc(host, _clock()),
          );
          final int upDelta = event.uplinkDelta > 0 ? event.uplinkDelta : 0;
          final int downDelta =
              event.downlinkDelta > 0 ? event.downlinkDelta : 0;
          final int deltaBytes = upDelta + downDelta;
          if (event.id.isEmpty) {
            dest.connections++;
            dest.uplinkBytes += upDelta;
            dest.downlinkBytes += downDelta;
            if (_isTcpNetwork(event.network)) {
              dest.tcpConnections++;
              dest.tcpBytes += deltaBytes;
            } else if (_isUdpNetwork(event.network)) {
              dest.udpConnections++;
              dest.udpBytes += deltaBytes;
            }
          } else {
            _sessionDestinationSeenIds[event.id] = host;
            while (_sessionDestinationSeenIds.length > 5000) {
              _sessionDestinationSeenIds
                  .remove(_sessionDestinationSeenIds.keys.first);
            }
            final _DestAttribution? attribution =
                _destAttributionById[event.id];
            if (attribution == null) {
              dest.connections++;
              _destAttributionById[event.id] = _DestAttribution(host)
                ..uplinkBytes = upDelta
                ..downlinkBytes = downDelta
                ..network = event.network
                ..tcpBytes = _isTcpNetwork(event.network) ? deltaBytes : 0
                ..udpBytes = _isUdpNetwork(event.network) ? deltaBytes : 0;
              while (_destAttributionById.length > 5000) {
                _destAttributionById.remove(_destAttributionById.keys.first);
              }
              dest.uplinkBytes += upDelta;
              dest.downlinkBytes += downDelta;
              if (_isTcpNetwork(event.network)) {
                dest.tcpConnections++;
                dest.tcpBytes += deltaBytes;
              } else if (_isUdpNetwork(event.network)) {
                dest.udpConnections++;
                dest.udpBytes += deltaBytes;
              }
            } else {
              if (attribution.host != host) {
                // Domain sniffed after connect: move the count
                // AND the already-counted bytes (protocol split
                // included) to the real host, so the ranking
                // never splits one connection across the raw IP
                // and the domain.
                final _SessionDestinationAcc? prev =
                    _sessionDestinations[attribution.host];
                if (prev != null) {
                  if (prev.connections > 0) prev.connections--;
                  prev.uplinkBytes -= attribution.uplinkBytes;
                  prev.downlinkBytes -= attribution.downlinkBytes;
                  prev.tcpBytes -= attribution.tcpBytes;
                  prev.udpBytes -= attribution.udpBytes;
                  if (_isTcpNetwork(attribution.network) &&
                      prev.tcpConnections > 0) {
                    prev.tcpConnections--;
                  }
                  if (_isUdpNetwork(attribution.network) &&
                      prev.udpConnections > 0) {
                    prev.udpConnections--;
                  }
                  if (prev.connections <= 0 && prev.totalBytes <= 0) {
                    _sessionDestinations.remove(attribution.host);
                  }
                }
                dest.connections++;
                dest.uplinkBytes += attribution.uplinkBytes;
                dest.downlinkBytes += attribution.downlinkBytes;
                dest.tcpBytes += attribution.tcpBytes;
                dest.udpBytes += attribution.udpBytes;
                if (_isTcpNetwork(attribution.network)) {
                  dest.tcpConnections++;
                } else if (_isUdpNetwork(attribution.network)) {
                  dest.udpConnections++;
                }
                attribution.host = host;
              }
              // Network learned late: the bytes already counted
              // join that protocol bucket now.
              if (attribution.network.isEmpty && event.network.isNotEmpty) {
                attribution.network = event.network;
                final int prior =
                    attribution.uplinkBytes + attribution.downlinkBytes;
                if (_isTcpNetwork(event.network)) {
                  attribution.tcpBytes += prior;
                  dest.tcpBytes += prior;
                  dest.tcpConnections++;
                } else if (_isUdpNetwork(event.network)) {
                  attribution.udpBytes += prior;
                  dest.udpBytes += prior;
                  dest.udpConnections++;
                }
              }
              attribution.uplinkBytes += upDelta;
              attribution.downlinkBytes += downDelta;
              dest.uplinkBytes += upDelta;
              dest.downlinkBytes += downDelta;
              if (_isTcpNetwork(attribution.network)) {
                attribution.tcpBytes += deltaBytes;
                dest.tcpBytes += deltaBytes;
              } else if (_isUdpNetwork(attribution.network)) {
                attribution.udpBytes += deltaBytes;
                dest.udpBytes += deltaBytes;
              }
            }
          }
          // Final exit and route head are different facts; keep
          // them in separate lists (see SessionDestination).
          if (event.outbound.isNotEmpty &&
              !dest.outbounds.contains(event.outbound)) {
            dest.outbounds.add(event.outbound);
          }
          final String routeHead = event.routeOutbound;
          if (routeHead.isNotEmpty &&
              !dest.routeOutbounds.contains(routeHead)) {
            dest.routeOutbounds.add(routeHead);
          }
          // Source apps for this destination, refcounted per
          // connection so late identification (or a sniffed host
          // change) moves the ref instead of listing both the
          // 未识别 bucket and the real app.
          if (event.id.isEmpty) {
            dest.sourceApps[origin.key] = origin;
            dest.sourceAppRefs[origin.key] =
                (dest.sourceAppRefs[origin.key] ?? 0) + 1;
          } else {
            final (String, String)? previous = _destSourceById[event.id];
            if (previous == null ||
                previous.$1 != host ||
                previous.$2 != origin.key) {
              if (previous != null) {
                final _SessionDestinationAcc? prevDest =
                    _sessionDestinations[previous.$1];
                if (prevDest != null) {
                  final int refs =
                      (prevDest.sourceAppRefs[previous.$2] ?? 1) - 1;
                  if (refs <= 0) {
                    prevDest.sourceAppRefs.remove(previous.$2);
                    prevDest.sourceApps.remove(previous.$2);
                  } else {
                    prevDest.sourceAppRefs[previous.$2] = refs;
                  }
                }
              }
              dest.sourceAppRefs[origin.key] =
                  (dest.sourceAppRefs[origin.key] ?? 0) + 1;
              _destSourceById[event.id] = (host, origin.key);
              while (_destSourceById.length > 5000) {
                _destSourceById.remove(_destSourceById.keys.first);
              }
            }
            dest.sourceApps[origin.key] = origin;
          }
          dest.lastActiveAt = _clock();
          // Bound memory: evict the quietest destination past cap.
          while (_sessionDestinations.length > 500) {
            String? quietest;
            int? quietestBytes;
            _sessionDestinations.forEach((String h, _SessionDestinationAcc a) {
              if (h == host) return;
              if (quietestBytes == null || a.totalBytes < quietestBytes!) {
                quietest = h;
                quietestBytes = a.totalBytes;
              }
            });
            if (quietest == null) break;
            _sessionDestinations.remove(quietest);
          }
        }
      }
      // Per-app session accumulation （按应用）: independent of the
      // per-policy 记录命中 opt-out, like destinations. A
      // connection first seen as 未识别 and identified later
      // moves its count + already-counted bytes to the real app
      // bucket, so the unknown row never keeps traffic that is
      // known to belong to an app.
      {
        final String appKey = origin.key;
        final _SessionAppAcc bucket = _sessionApps.putIfAbsent(
          appKey,
          () => _SessionAppAcc(origin, _clock()),
        );
        bucket.origin = bucket.origin.merge(origin);
        final int up = event.uplinkDelta > 0 ? event.uplinkDelta : 0;
        final int down = event.downlinkDelta > 0 ? event.downlinkDelta : 0;
        final int deltaBytes = up + down;
        if (event.id.isEmpty) {
          bucket.connections++;
          if (_isTcpNetwork(event.network)) {
            bucket.tcpConnections++;
            bucket.tcpBytes += deltaBytes;
          } else if (_isUdpNetwork(event.network)) {
            bucket.udpConnections++;
            bucket.udpBytes += deltaBytes;
          }
        } else {
          final _AppAttribution? attribution = _appAttributionById[event.id];
          if (attribution == null) {
            bucket.connections++;
            _appAttributionById[event.id] = _AppAttribution(appKey)
              ..network = event.network;
            while (_appAttributionById.length > 5000) {
              _appAttributionById.remove(_appAttributionById.keys.first);
            }
            if (_isTcpNetwork(event.network)) {
              bucket.tcpConnections++;
            } else if (_isUdpNetwork(event.network)) {
              bucket.udpConnections++;
            }
          } else if (attribution.key != appKey) {
            final _SessionAppAcc? previous = _sessionApps[attribution.key];
            if (previous != null) {
              if (previous.connections > 0) previous.connections--;
              previous.uplinkBytes -= attribution.uplinkBytes;
              previous.downlinkBytes -= attribution.downlinkBytes;
              previous.tcpBytes -= attribution.tcpBytes;
              previous.udpBytes -= attribution.udpBytes;
              if (_isTcpNetwork(attribution.network) &&
                  previous.tcpConnections > 0) {
                previous.tcpConnections--;
              }
              if (_isUdpNetwork(attribution.network) &&
                  previous.udpConnections > 0) {
                previous.udpConnections--;
              }
              bucket.uplinkBytes += attribution.uplinkBytes;
              bucket.downlinkBytes += attribution.downlinkBytes;
              bucket.tcpBytes += attribution.tcpBytes;
              bucket.udpBytes += attribution.udpBytes;
              if (_isTcpNetwork(attribution.network)) {
                bucket.tcpConnections++;
              } else if (_isUdpNetwork(attribution.network)) {
                bucket.udpConnections++;
              }
              // The 未识别 bucket this connection just left must
              // not linger as an empty row once nothing is left
              // in it.
              if (previous.connections <= 0 && previous.totalBytes <= 0) {
                _sessionApps.remove(attribution.key);
              }
            }
            bucket.connections++;
            attribution.key = appKey;
          }
          final _AppAttribution current = _appAttributionById[event.id]!;
          if (current.network.isEmpty && event.network.isNotEmpty) {
            current.network = event.network;
            final int prior = current.uplinkBytes + current.downlinkBytes;
            if (_isTcpNetwork(event.network)) {
              current.tcpBytes += prior;
              bucket.tcpBytes += prior;
              bucket.tcpConnections++;
            } else if (_isUdpNetwork(event.network)) {
              current.udpBytes += prior;
              bucket.udpBytes += prior;
              bucket.udpConnections++;
            }
          }
          current.uplinkBytes += up;
          current.downlinkBytes += down;
          if (_isTcpNetwork(current.network)) {
            current.tcpBytes += deltaBytes;
            bucket.tcpBytes += deltaBytes;
          } else if (_isUdpNetwork(current.network)) {
            current.udpBytes += deltaBytes;
            bucket.udpBytes += deltaBytes;
          }
        }
        bucket.uplinkBytes += up;
        bucket.downlinkBytes += down;
        if (event.outbound.isNotEmpty &&
            !bucket.outbounds.contains(event.outbound)) {
          bucket.outbounds.add(event.outbound);
        }
        final String routeHead = event.routeOutbound;
        if (routeHead.isNotEmpty &&
            !bucket.routeOutbounds.contains(routeHead)) {
          bucket.routeOutbounds.add(routeHead);
        }
        String appHost = _sessionHostOf(event.domain, event.destination);
        if (appHost.isEmpty && event.id.isNotEmpty) {
          appHost = _sessionDestinationSeenIds[event.id] ?? '';
        }
        if (appHost.isNotEmpty &&
            bucket.destinations.length < 50 &&
            !bucket.destinations.contains(appHost)) {
          bucket.destinations.add(appHost);
        }
        bucket.lastActiveAt = _clock();
        // Bound memory: evict the quietest bucket past cap (the
        // internal / unknown buckets are ordinary rows here).
        while (_sessionApps.length > 500) {
          String? quietest;
          int? quietestBytes;
          _sessionApps.forEach((String k, _SessionAppAcc a) {
            if (k == appKey) return;
            if (quietestBytes == null || a.totalBytes < quietestBytes!) {
              quietest = k;
              quietestBytes = a.totalBytes;
            }
          });
          if (quietest == null) break;
          _sessionApps.remove(quietest);
        }
      }
      // Attribute by route head (chain last), not the final node:
      // event.outbound is the selected node, which no policy
      // compiles to, so keying by it made every proxied policy
      // read zero-hit and the 记录命中 opt-out never matched.
      final String head =
          event.routeOutbound.isEmpty ? '未知出口' : event.routeOutbound;
      // Respect per-policy 记录命中: skip when every policy whose
      // compiled route outbound is this head opted out. The final
      // fallback sharing the head does not rescue recording: the
      // opt-out is about this exit's statistics.
      final List<FlowPolicy> bound = _profile.policies
          .where((pol) =>
              policyOutboundTagLabel(_profile, pol, nodes: _nodes) == head)
          .toList();
      if (bound.isNotEmpty && bound.every((pol) => !pol.logHits)) {
        continue;
      }
      final key = '$head\u0000${event.outbound}\u0000${event.rule}';
      final acc = _hits.putIfAbsent(
        key,
        () => _HitsAccumulator(
            head, event.outbound, event.chain, event.outboundType, event.rule),
      );
      if (event.isNew) acc.connections++;
      if (event.uplinkDelta > 0) acc.uplinkBytes += event.uplinkDelta;
      if (event.downlinkDelta > 0) {
        acc.downlinkBytes += event.downlinkDelta;
      }
    }
  }

  /// Really delete log entries (the log center is the single
  /// place logs live, so clearing there clears everywhere,
  /// including the notification badge). With [where], only the
  /// matching (filtered) subset is removed. Returns how many
  /// entries were removed.
  int clearLogs({bool Function(EngineLogEntry entry)? where}) {
    final int before = _logs.length;
    if (where == null) {
      _logs.clear();
    } else {
      _logs.removeWhere(where);
    }
    final int removed = before - _logs.length;
    if (removed > 0) {
      _persistEngineState();
      notifyListeners();
    }
    return removed;
  }

  /// Plain-text recent log for copy/share from the log center.
  String exportLogs() => _logs
      .map((e) => '${e.latestAt.toIso8601String()} [${e.level}]'
          '${e.count > 1 ? ' (×${e.count})' : ''} ${e.message}')
      .join('\n');

  InsightsSnapshot get insights => InsightsSnapshot(
        hasData: _lastTraffic != null ||
            _totalUplinkBytes > 0 ||
            _totalDownlinkBytes > 0,
        sessionUplinkBytes: _lastTraffic?.uplinkBytes ?? 0,
        sessionDownlinkBytes: _lastTraffic?.downlinkBytes ?? 0,
        totalUplinkBytes: _totalUplinkBytes,
        totalDownlinkBytes: _totalDownlinkBytes,
        todayUplinkBytes: todayTraffic.uplinkBytes,
        todayDownlinkBytes: todayTraffic.downlinkBytes,
        logCount: _logs.length,
        errorCount: importantErrorCount,
        connectedSince: _connectedSince,
        trafficReported: trafficReported,
      );

  // -- rule-set updates ---------------------------------------------------------

  bool _updatingRuleSets = false;
  bool get updatingRuleSets => _updatingRuleSets;
  bool get rulesetUpdating => _updatingRuleSets;

  String? _rulesetStatus;
  String? get rulesetStatus => _rulesetStatus;

  /// Batch update progress: (done, total, current tag).
  (int, int, String)? _rulesetProgress;
  (int, int, String)? get rulesetProgress => _rulesetProgress;

  DateTime _lastRulesetNotify = DateTime.fromMillisecondsSinceEpoch(0);

  /// Progress notifications are throttled: every notify rebuilds
  /// the whole strategy page (rows + cards), so per-chunk/per-set
  /// notifies were the update jank. State fields always update;
  /// only the rebuild signal is coalesced to ~7/s.
  void _notifyRulesetProgress({bool force = false}) {
    final DateTime now = DateTime.now();
    if (!force &&
        now.difference(_lastRulesetNotify) <
            const Duration(milliseconds: 150)) {
      return;
    }
    _lastRulesetNotify = now;
    notifyListeners();
  }

  DateTime? get rulesetsUpdatedAt {
    DateTime? latest;
    for (final ref in _profile.ruleSets) {
      final at = ref.updatedAt;
      if (at != null && (latest == null || at.isAfter(latest))) {
        latest = at;
      }
    }
    return latest;
  }

  /// One-tap rule-set update for the active profile. Downloaded sets
  /// become local refs (path/version/updatedAt recorded) and the
  /// compiler then references the local files.
  List<RulesetUpdateResult> lastRulesetResults = const <RulesetUpdateResult>[];

  /// Returns a user-facing summary message. Failures are recorded
  /// on each set's [RuleSetRef.lastError] (and cleared on success)
  /// so the list can flag broken sets instead of failing silently.
  Future<String> updateRuleSets({
    bool force = false,
    String? sourceId,
  }) async {
    if (_updatingRuleSets) return '规则集正在更新中';
    _updatingRuleSets = true;
    _rulesetStatus = '正在更新规则集…';
    notifyListeners();
    try {
      final targets = _profile.ruleSets
          .where(
              (r) => r.enabled && (sourceId == null || r.sourceId == sourceId))
          .toList();
      final regular =
          targets.where((r) => r.sourceId != 'custom-single').toList();
      final custom =
          targets.where((r) => r.sourceId == 'custom-single').toList();
      final results = <RulesetUpdateResult>[];
      if (regular.isNotEmpty) {
        final updater = _rulesetUpdater();
        var lastProgressBucket = -1;
        // onMerged is the single merge point for the batch: the
        // merged refs are adopted below (after custom sets) and
        // the whole update hot-reloads exactly once at the end,
        // never once per set / per lane.
        List<RuleSetRef>? mergedRegularRefs;
        final regularResults = await updater.updateAll(
          regular,
          force: force,
          onMerged: (results, mergedRefs) {
            mergedRegularRefs = mergedRefs;
          },
          onProgress: (done, total, tag) {
            _rulesetProgress = (done, targets.length, tag);
            _rulesetStatus = '正在更新规则集 $done/${targets.length}（$tag）';
            _notifyRulesetProgress();
          },
          onDownloadProgress: (tag, received, total) {
            // Byte progress, throttled to 16 KB buckets so a fast
            // mirror does not rebuild the page per chunk.
            final bucket = received ~/ (16 * 1024);
            if (bucket == lastProgressBucket) return;
            lastProgressBucket = bucket;
            final size = total == null
                ? _formatByteSize(received)
                : '${_formatByteSize(received)} / ${_formatByteSize(total)}';
            _rulesetStatus = '正在下载规则集 $tag（$size）';
            _notifyRulesetProgress();
          },
        );
        final Map<String, RulesetUpdateResult> regularByTag =
            <String, RulesetUpdateResult>{
          for (final RulesetUpdateResult r in regularResults) r.ref.tag: r,
        };
        for (final RuleSetRef mergedRef
            in mergedRegularRefs ?? regularResults.map((r) => r.ref)) {
          final RulesetUpdateResult? r = regularByTag[mergedRef.tag];
          if (r == null) continue;
          results.add(RulesetUpdateResult(
            ref: r.error == null
                ? mergedRef.copyWith(clearLastError: true)
                : mergedRef.copyWith(
                    lastError: _humanizeRulesetError(r.error!)),
            updated: r.updated,
            error: r.error,
          ));
        }
      }
      // User-added sets go through download + inspect so text /
      // source formats are re-validated and entry counts refresh;
      // the plain updater would reject anything that is not .srs.
      for (int i = 0; i < custom.length; i++) {
        final ref = custom[i];
        _rulesetProgress = (regular.length + i, targets.length, ref.tag);
        _rulesetStatus =
            '正在更新规则集 ${regular.length + i}/${targets.length}（${ref.displayName ?? ref.tag}）';
        _notifyRulesetProgress();
        final outcome = await _refreshCustomRef(ref, force: force);
        results.add(RulesetUpdateResult(
          ref: outcome.ref,
          updated: outcome.updated,
          error: outcome.error,
        ));
        _rulesetProgress = (regular.length + i + 1, targets.length, ref.tag);
        _notifyRulesetProgress();
      }
      final byTag = <String, RuleSetRef>{
        for (final r in results) r.ref.tag: r.ref,
      };
      _profile = _profile.copyWith(
        ruleSets:
            _profile.ruleSets.map((ref) => byTag[ref.tag] ?? ref).toList(),
      );
      final updated = results.where((r) => r.updated).length;
      final failed = results.where((r) => r.error != null).length;
      _rulesetStatus = targets.isEmpty
          ? '没有可更新的规则集'
          : failed == 0
              ? '规则集已更新（$updated 个有新版本）'
              : '规则集更新完成：$updated 个更新，$failed 个失败（失败原因已标在列表里）';
      _log(failed == 0 ? 'info' : 'warn', _rulesetStatus!);
      lastRulesetResults = results;
      _persist();
      // One reload for the whole batch, and only when something
      // actually changed (or a corrupt cache path was cleared):
      // a no-op update must not bounce the running kernel.
      final int cleared = await _sanitizeRulesetPaths();
      if (updated > 0 || cleared > 0) _reloadIfRunning();
      return _rulesetStatus!;
    } catch (e) {
      _rulesetStatus = '规则集更新失败：${_humanizeRulesetError(e)}';
      _log('error', _rulesetStatus!);
      return _rulesetStatus!;
    } finally {
      _updatingRuleSets = false;
      _rulesetProgress = null;
      notifyListeners();
    }
  }

  /// Update one set. [tag] may be a logical tag (the list row id):
  /// the first variant of that category is updated, preferring an
  /// enabled one. Exact tag matches win.
  Future<String> updateRuleSet(String tag) async {
    if (_updatingRuleSets) return '规则集正在更新中';
    RuleSetRef? ref = _profile.ruleSets.where((r) => r.tag == tag).firstOrNull;
    if (ref == null) {
      final variants = _profile.ruleSets
          .where((r) => r.logicalTag == tag)
          .toList()
        ..sort((a, b) => (b.enabled ? 1 : 0) - (a.enabled ? 1 : 0));
      ref = variants.firstOrNull;
    }
    if (ref == null) return '规则集不存在：$tag';
    final String label = ref.displayName ?? ref.logicalTag;
    _updatingRuleSets = true;
    _rulesetStatus = '正在更新 $label…';
    _rulesetProgress = (0, 1, ref.tag);
    notifyListeners();
    try {
      final RuleSetRef after;
      if (ref.sourceId == 'custom-single') {
        final outcome = await _refreshCustomRef(ref, force: true);
        after = outcome.ref;
        _replaceRuleSetRef(after);
        if (outcome.error != null) {
          _rulesetStatus = '$label 更新失败：${outcome.error}';
          _persist();
          return _rulesetStatus!;
        }
      } else {
        final updater = _rulesetUpdater();
        after = (await updater.update(ref, force: true))
            .copyWith(clearLastError: true);
        _replaceRuleSetRef(after);
      }
      _rulesetStatus = '$label 已更新';
      _persist();
      _reloadIfRunning();
      return _rulesetStatus!;
    } catch (e) {
      final String reason = _humanizeRulesetError(e);
      _replaceRuleSetRef(ref.copyWith(lastError: reason));
      _rulesetStatus = '$label 更新失败：$reason';
      _persist();
      // If the failure left a corrupt cache behind, clear its
      // path and reload once without it.
      if (await _sanitizeRulesetPaths() > 0) _reloadIfRunning();
      return _rulesetStatus!;
    } finally {
      _updatingRuleSets = false;
      _rulesetProgress = null;
      notifyListeners();
    }
  }

  void _replaceRuleSetRef(RuleSetRef ref) {
    _profile = _profile.copyWith(
      ruleSets:
          _profile.ruleSets.map((r) => r.tag == ref.tag ? ref : r).toList(),
    );
  }

  // -- custom rule-sets (paste-link / recommended) -----------------------------

  /// Source id for user-added single sets. Deliberately not
  /// 'custom' (that is the URL-template source); [_rebuildVariants]
  /// passes these through untouched.
  static const String customSingleSourceId = 'custom-single';

  /// Add rule-sets from pasted links: each URL is really downloaded
  /// (mirror fallback), inspected/validated, cached on disk, then
  /// bound either to [bindPolicyId]'s flow class or to a new/reused
  /// policy named after the set with disposition [action]
  /// ('proxy' = route via the default pool, 'direct', 'reject').
  /// The returned message has one line per URL: success with entry
  /// count / size, failure with a human-readable reason (also
  /// recorded as lastError when the set already existed).
  Future<({bool ok, String message})> addCustomRuleSets(
    List<String> urls, {
    String action = 'proxy',
    String? bindPolicyId,
    bool joinMyRecommendations = false,
  }) {
    return _addCustomRuleSetItems(
      <({String url, String? name, String? tag})>[
        for (final String url in urls) (url: url, name: null, tag: null),
      ],
      action: action,
      bindPolicyId: bindPolicyId,
      joinMyRecommendations: joinMyRecommendations,
    );
  }

  /// One-tap add of a recommended set, keeping its curated name/tag
  /// and suggested disposition.
  Future<String> addRecommendedRuleset(RecommendedRuleset r) async {
    final String? normalized = _tryNormalizeRulesetUrl(r.url);
    final bool already = _profile.ruleSets.any((ref) =>
        ref.logicalTag == r.tag ||
        (normalized != null &&
            ref.url != null &&
            _tryNormalizeRulesetUrl(ref.url!) == normalized));
    if (already) return '「${r.name}」已添加';
    final result = await _addCustomRuleSetItems(
      <({String url, String? name, String? tag})>[
        (url: r.url, name: r.name, tag: r.tag),
      ],
      action: r.suggestedAction,
    );
    return result.message;
  }

  Future<({bool ok, String message})> _addCustomRuleSetItems(
    List<({String url, String? name, String? tag})> items, {
    String action = 'proxy',
    String? bindPolicyId,
    bool joinMyRecommendations = false,
  }) async {
    if (_updatingRuleSets) {
      return (ok: false, message: '规则集正在更新中，请稍后再试');
    }
    if (bindPolicyId != null &&
        !_profile.policies.any((p) => p.id == bindPolicyId)) {
      return (ok: false, message: '要绑定的分类不存在，请重新选择');
    }
    final lines = <String>[];
    final pending = <({String url, String? name, String? tag})>[];
    final seen = <String>{};
    for (final item in items) {
      final String? normalized = _tryNormalizeRulesetUrl(item.url);
      if (normalized == null) {
        lines.add('✗ ${item.url.trim()}：不是有效的 http(s) 链接');
      } else if (seen.add(normalized)) {
        pending.add((url: normalized, name: item.name, tag: item.tag));
      }
    }
    if (pending.isEmpty) {
      return (
        ok: false,
        message: lines.isEmpty
            ? '没有可添加的链接，请先粘贴规则集地址'
            : <String>['添加失败', ...lines].join('\n'),
      );
    }
    _updatingRuleSets = true;
    _rulesetProgress = (0, pending.length, '');
    _rulesetStatus = '正在添加规则集 0/${pending.length}…';
    notifyListeners();
    int succeeded = 0;
    try {
      for (int i = 0; i < pending.length; i++) {
        final item = pending[i];
        _rulesetProgress = (i, pending.length, item.url);
        _rulesetStatus = '正在下载校验 ${i + 1}/${pending.length}…';
        notifyListeners();
        try {
          // Same URL already added: refresh that set in place
          // instead of inventing a duplicate tag.
          final RuleSetRef? existingByUrl = _profile.ruleSets
              .where((r) =>
                  r.url != null && _tryNormalizeRulesetUrl(r.url!) == item.url)
              .firstOrNull;
          final String name;
          final String tag;
          if (existingByUrl != null &&
              existingByUrl.sourceId == customSingleSourceId) {
            name = item.name ?? existingByUrl.displayName ?? existingByUrl.tag;
            tag = existingByUrl.tag;
          } else if (item.tag != null) {
            name = item.name ?? item.tag!;
            tag = _uniqueRuleSetTag(item.tag!);
          } else {
            final CustomRulesetDraft draft = inferCustomRuleset(
              item.url,
              existingTags: _profile.ruleSets.map((r) => r.tag).toSet(),
            );
            name = item.name ?? draft.name;
            tag = draft.tag;
          }
          // Same display name as another set: suffix it so every
          // custom entry stays independently identifiable (the tag
          // is already de-conflicted the same way).
          final String uniqueName = _uniqueRuleSetName(name, exceptTag: tag);
          final fetched = await _fetchInspectStore(
            url: item.url,
            tag: tag,
            name: uniqueName,
            existing: existingByUrl?.tag == tag ? existingByUrl : null,
          );
          final RuleSetRef storedRef = fetched.ref.copyWith(
            myRecommended: joinMyRecommendations ||
                (existingByUrl?.myRecommended ?? false),
          );
          final sets = List<RuleSetRef>.of(_profile.ruleSets);
          final int index = sets.indexWhere((r) => r.tag == tag);
          if (index >= 0) {
            sets[index] = storedRef;
          } else {
            sets.add(storedRef);
          }
          _profile = _profile.copyWith(ruleSets: sets);
          _bindCustomRuleSet(
            storedRef,
            action: action,
            bindPolicyId: bindPolicyId,
          );
          succeeded++;
          lines.add('✓ $uniqueName：${fetched.detail}');
        } catch (e) {
          final String reason = _humanizeRulesetError(e);
          // Record the failure on the pre-existing set (if any) so
          // the list flags it instead of looking healthy.
          final RuleSetRef? existingByUrl = _profile.ruleSets
              .where((r) =>
                  r.url != null && _tryNormalizeRulesetUrl(r.url!) == item.url)
              .firstOrNull;
          if (existingByUrl != null) {
            _replaceRuleSetRef(existingByUrl.copyWith(lastError: reason));
          }
          lines.add('✗ ${item.name ?? item.url}：$reason');
        }
        _rulesetProgress = (i + 1, pending.length, item.url);
        notifyListeners();
      }
    } finally {
      _updatingRuleSets = false;
      _rulesetProgress = null;
    }
    final int failed = lines.where((l) => l.startsWith('✗')).length;
    final String summary =
        failed == 0 ? '已添加 $succeeded 个规则集' : '添加完成：$succeeded 个成功，$failed 个失败';
    _rulesetStatus = summary;
    _log(failed == 0 ? 'info' : 'warn', summary);
    _persist();
    notifyListeners();
    if (succeeded > 0) _reloadIfRunning();
    return (
      ok: succeeded > 0 && failed == 0,
      message: <String>[summary, ...lines].join('\n'),
    );
  }

  String? _tryNormalizeRulesetUrl(String raw) {
    try {
      final String? normalized = normalizeRulesetUrl(raw.trim());
      if (normalized == null || normalized.isEmpty) return null;
      final Uri? uri = Uri.tryParse(normalized);
      if (uri == null ||
          (uri.scheme != 'http' && uri.scheme != 'https') ||
          uri.host.isEmpty) {
        return null;
      }
      return normalized;
    } catch (e) {
      _log('warn', '规则集链接解析失败（$raw）：$e');
      return null;
    }
  }

  String _uniqueRuleSetTag(String wanted) {
    final taken = _profile.ruleSets.map((r) => r.tag).toSet();
    if (!taken.contains(wanted)) return wanted;
    for (int i = 2;; i++) {
      final candidate = '$wanted-$i';
      if (!taken.contains(candidate)) return candidate;
    }
  }

  String _uniqueRuleSetName(String wanted, {required String exceptTag}) {
    final taken = <String>{
      for (final r in _profile.ruleSets)
        if (r.tag != exceptTag && r.displayName != null) r.displayName!,
    };
    if (!taken.contains(wanted)) return wanted;
    for (int i = 2;; i++) {
      final candidate = '$wanted（$i）';
      if (!taken.contains(candidate)) return candidate;
    }
  }

  static String _normalizeRulesetAction(String action) {
    switch (action.trim().toLowerCase()) {
      case 'direct':
      case '直连':
        return 'direct';
      case 'reject':
      case 'block':
      case '拦截':
        return 'reject';
      default:
        return 'proxy';
    }
  }

  String? get _defaultPoolId {
    for (final pool in _profile.pools) {
      if (pool.id == kFallbackPoolId) return pool.id;
    }
    final String? finalPoolId = _profile.finalPoolId;
    if (finalPoolId != null && _profile.pools.any((p) => p.id == finalPoolId)) {
      return finalPoolId;
    }
    return _profile.pools.isEmpty ? null : _profile.pools.first.id;
  }

  /// Bind a freshly added set: into [bindPolicyId]'s flow class
  /// when given, else a policy named after the set (reused when one
  /// with the same name/disposition already references it or
  /// exists), inserted after 国内直连 so broad proxy categories do
  /// not claim its traffic first, else before the catch-all.
  void _bindCustomRuleSet(
    RuleSetRef ref, {
    required String action,
    String? bindPolicyId,
  }) {
    final RoutingProfile beforeEdit = _profile;
    final String tag = ref.logicalTag;
    if (bindPolicyId != null) {
      _profile = _profile.copyWith(
        policies: _profile.policies.map((p) {
          if (p.id != bindPolicyId || p.flowClass.ruleSetTags.contains(tag)) {
            return p;
          }
          return p.copyWith(
            flowClass: p.flowClass.copyWith(
              ruleSetTags: <String>[...p.flowClass.ruleSetTags, tag],
            ),
          );
        }).toList(),
      );
      _profile = _markUserEdit(beforeEdit, _profile);
      return;
    }
    final String key = _normalizeRulesetAction(action);
    final String name = ref.displayName ?? tag;
    // Re-adding a set that is already bound keeps its binding; an
    // auto-created policy for this set alone follows the newly
    // chosen disposition. Otherwise every custom entry gets its
    // own policy — never merged into a same-named one.
    FlowPolicy? reuse;
    for (final p in _profile.policies) {
      if (p.flowClass.ruleSetTags.contains(tag)) {
        reuse = p;
        break;
      }
    }
    if (reuse != null) {
      final String reuseId = reuse.id;
      final bool autoOwn = reuse.flowClass.ruleSetTags.length == 1 &&
          (reuse.id.startsWith('pol-custom-') || reuse.name == name);
      _profile = _profile.copyWith(
        policies: _profile.policies.map((p) {
          if (p.id != reuseId) return p;
          if (!autoOwn) return p.copyWith(enabled: true);
          return p.copyWith(
            name: name,
            enabled: true,
            action: switch (key) {
              'direct' => const FlowAction.direct(),
              'reject' => const FlowAction.reject(),
              _ => const FlowAction.route(),
            },
            // poolId is ignored for direct/reject actions.
            poolId: key == 'proxy' ? _defaultPoolId : p.poolId,
          );
        }).toList(),
      );
      _profile = _markUserEdit(beforeEdit, _profile);
      return;
    }
    final String stamp = DateTime.now().millisecondsSinceEpoch.toString();
    final policy = FlowPolicy(
      id: 'pol-custom-$stamp-${tag.hashCode.abs()}',
      name: name,
      flowClass: FlowClass(
        id: 'class-custom-$stamp-${tag.hashCode.abs()}',
        name: name,
        ruleSetTags: <String>[tag],
      ),
      action: switch (key) {
        'direct' => const FlowAction.direct(),
        'reject' => const FlowAction.reject(),
        _ => const FlowAction.route(),
      },
      poolId: key == 'proxy' ? _defaultPoolId : null,
    );
    final policies = List<FlowPolicy>.of(_profile.policies);
    int insertAt = policies.indexWhere((p) => p.id == 'policy-cn');
    if (insertAt >= 0) {
      insertAt += 1;
    } else {
      final int catchAll =
          policies.lastIndexWhere((p) => p.flowClass.isCatchAll);
      insertAt = catchAll >= 0 ? catchAll : policies.length;
    }
    policies.insert(insertAt, policy);
    _profile = _profile.copyWith(policies: policies);
  }

  /// Download (mirror fallback) → inspect/validate → atomic cache
  /// write. Throws with a human-readable message on any failure;
  /// nothing is persisted by the caller in that case.
  Future<({RuleSetRef ref, String detail})> _fetchInspectStore({
    required String url,
    required String tag,
    required String name,
    RuleSetRef? existing,
  }) async {
    final downloaded = await _downloadRulesetBytes(url);
    final RulesetInspection inspection =
        await inspectRulesetBytesAsync(downloaded.bytes, urlHint: url);
    final List<int> stored = inspection.storedBytes;
    final File target = File('${_store.rulesetDirectory}/$tag.srs');
    await target.parent.create(recursive: true);
    final File temp = File('${target.path}.tmp');
    await temp.writeAsBytes(stored, flush: true);
    await temp.rename(target.path);
    final ref = RuleSetRef(
      tag: tag,
      url: url,
      path: target.path,
      format: inspection.format,
      updateIntervalHours: existing?.updateIntervalHours ?? 168,
      downloadDetour: existing?.downloadDetour,
      // Stamp of the response that served these bytes (never
      // the previous copy's), hash binds the stored content.
      version: downloaded.stamp,
      contentHash: sha256.convert(stored).toString(),
      updatedAt: DateTime.now(),
      enabled: true,
      sizeBytes: stored.length,
      lastSource: downloaded.host,
      sourceId: customSingleSourceId,
      displayName: name,
      entryCount: inspection.entryCount,
    );
    final String size = _formatByteSize(stored.length);
    final int? entryCount = inspection.entryCount;
    final String detail = entryCount != null && entryCount > 0
        ? '$entryCount 条 · $size'
        : (inspection.summary.trim().isNotEmpty
            ? inspection.summary.trim()
            : size);
    return (ref: ref, detail: detail);
  }

  /// Refresh one user-added set through the inspect pipeline.
  /// Never throws: the outcome carries the ref to persist (with
  /// lastError set on failure, cleared on success).
  Future<({RuleSetRef ref, bool updated, String? error})> _refreshCustomRef(
    RuleSetRef ref, {
    required bool force,
  }) async {
    final String? url = ref.url;
    if (url == null || url.isEmpty) {
      const String reason = '没有远程地址，无法更新';
      return (
        ref: ref.copyWith(lastError: reason),
        updated: false,
        error: reason
      );
    }
    if (!force && ref.path != null && ref.path!.isNotEmpty) {
      final DateTime? updatedAt = ref.updatedAt;
      final bool fresh = updatedAt != null &&
          ref.updateIntervalHours > 0 &&
          DateTime.now().difference(updatedAt).inHours <
              ref.updateIntervalHours &&
          await File(ref.path!).exists();
      if (fresh) {
        return (
          ref: ref.copyWith(clearLastError: true),
          updated: false,
          error: null
        );
      }
    }
    try {
      final fetched = await _fetchInspectStore(
        url: url,
        tag: ref.tag,
        name: ref.displayName ?? ref.tag,
        existing: ref,
      );
      return (
        ref: fetched.ref.copyWith(enabled: ref.enabled),
        updated: true,
        error: null,
      );
    } catch (e) {
      final String reason = _humanizeRulesetError(e);
      return (
        ref: ref.copyWith(lastError: reason),
        updated: false,
        error: reason
      );
    }
  }

  /// GET racing mirror candidates with retry/backoff (shared with
  /// the preset updater); while connected and the setting is on it
  /// tries the local mixed inbound first, then direct. Reports the
  /// serving host. Throws a human-readable [StateError].
  Future<({List<int> bytes, String host, String? stamp})> _downloadRulesetBytes(
    String url,
  ) async {
    try {
      final result = await downloadBytesRacing(
        url,
        proxyPort: _rulesetProxyPort,
        timeout: const Duration(seconds: 20),
        validate: (bytes) async {
          await inspectRulesetBytesAsync(bytes, urlHint: url);
        },
      );
      return (bytes: result.bytes, host: result.host, stamp: result.stamp);
    } on StateError catch (e) {
      throw StateError('下载失败：${e.message}');
    }
  }

  static String _formatByteSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(bytes >= 102400 ? 0 : 1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  /// Turn download/inspect failures into one human sentence.
  static String _humanizeRulesetError(Object error) {
    if (error is FormatException) {
      final String message = error.message.toString().trim();
      if (message.isNotEmpty) return message;
    }
    if (error is TimeoutException) return '连接超时，请检查网络后重试';
    if (error is SocketException) return '网络连接失败，请检查网络后重试';
    String text = error.toString().trim();
    for (final String prefix in const <String>[
      'StateError: ',
      'Exception: ',
      'HttpException: ',
    ]) {
      if (text.startsWith(prefix)) text = text.substring(prefix.length);
    }
    // Unwrap the updater's aggregate message to the root cause.
    final int aggregate = text.indexOf('所有下载源均失败：');
    if (aggregate >= 0) {
      text = text.substring(aggregate + '所有下载源均失败：'.length).trim();
    }
    final RegExpMatch? http = RegExp(r'HTTP (\d{3})').firstMatch(text);
    if (http != null) {
      final String code = http.group(1)!;
      return switch (code) {
        '404' => '链接不存在（HTTP 404），请确认地址是否正确',
        '403' => '下载被拒绝（HTTP 403），该链接可能需要登录或已失效',
        '401' => '需要登录才能下载（HTTP 401），请换一个公开链接',
        _ => '下载失败（HTTP $code），请稍后重试',
      };
    }
    if (text.contains('SocketException') ||
        text.contains('Failed host lookup') ||
        text.contains('Connection refused') ||
        text.contains('Connection reset') ||
        text.contains('Network is unreachable')) {
      return '网络连接失败，请检查网络后重试';
    }
    if (text.contains('TimeoutException') || text.contains('timed out')) {
      return '连接超时，请检查网络后重试';
    }
    if (text.contains('校验失败') || text.contains('verification')) {
      return '下载到的内容不是有效的规则集，请确认链接指向规则集文件';
    }
    if (text.length > 160) text = '${text.substring(0, 160)}…';
    return text.isEmpty ? '未知错误' : text;
  }

  // -- persistence ---------------------------------------------------------------

  bool _loaded = false;
  bool get loaded => _loaded;

  Future<void> load() async {
    // The loaded profile is the new baseline for new-pool
    // probe-URL diff detection, not a batch of new pools.
    _knownPoolIds = null;
    _pendingPoolProbeUrlDiffs.clear();
    if (_app != null && !_app.loaded) {
      await _app.load();
    }
    if (_app != null) _syncFromApp();
    final state = await _store.load();
    if (state != null) {
      try {
        if (_app == null) {
          final profileJson = state['profile'];
          if (profileJson is Map) {
            // Same recognition as the app path: 全功能模板
            // survives, a removed template id falls back to
            // 极简 instead of resurrecting dead wiring.
            _profile = _healAppPolicies(migrateLegacyProfile(
              RoutingProfile.fromJson(
                profileJson.map((k, v) => MapEntry(k.toString(), v)),
              ),
            ));
          }
          final nodesJson = state['nodes'];
          if (nodesJson is List) {
            _nodes = nodesJson
                .whereType<Map>()
                .map((e) => ProxyNode.fromJson(
                      e.map((k, v) => MapEntry(k.toString(), v)),
                    ))
                .toList();
            _nodesGeneration++;
          }
        }
        _probeUrlApplyIntervalDays =
            (state['probeUrlApplyIntervalDays'] as num?)?.toInt() ?? 0;
        _probeUrlLastAppliedAt =
            DateTime.tryParse('${state['probeUrlLastAppliedAt'] ?? ''}');
        // Global node+URL delay ledger: restore unexpired
        // entries so a restart references fresh results instead
        // of re-probing (prune drops anything stale).
        final Object? ledgerJson = state['nodeProbeLedger'];
        if (ledgerJson is List) {
          _nodeProbeLedger.clear();
          for (final Object? raw in ledgerJson.whereType<Map>()) {
            final Map<String, dynamic> e =
                (raw as Map).map((k, v) => MapEntry(k.toString(), v));
            final String nodeId = '${e['n'] ?? ''}';
            final String url = '${e['u'] ?? ''}';
            final String fingerprint = '${e['f'] ?? ''}';
            final DateTime? at = DateTime.tryParse('${e['at'] ?? ''}');
            if (nodeId.isEmpty ||
                url.isEmpty ||
                fingerprint.isEmpty ||
                at == null) {
              continue;
            }
            _nodeProbeLedger['$nodeId\u0000$url\u0000$fingerprint'] =
                (at: at, ok: e['ok'] == true);
          }
          _pruneNodeProbeLedger();
        }
        _totalUplinkBytes = (state['totalUplinkBytes'] as num?)?.toInt() ?? 0;
        _totalDownlinkBytes =
            (state['totalDownlinkBytes'] as num?)?.toInt() ?? 0;
        _dailyTraffic
          ..clear()
          ..addAll(dailyTrafficFromJson(state['dailyTraffic']));
        pruneDailyTraffic(_dailyTraffic, now: _clock());
        final logsJson = state['logs'];
        if (logsJson is List) {
          _logs.clear();
          // Restore through the same aggregation as live logging:
          // fromJson already downgrades benign [stage] warnings,
          // and repeats that only differ in volatile fields
          // (localDNS byte counts, fds, generations…) merge into
          // one counted entry instead of resurrecting a flood of
          // stale lines. Counts sum; first example / earliest
          // time and latest time are kept.
          for (final EngineLogEntry entry in logsJson.whereType<Map>().map(
                (e) => EngineLogEntry.fromJson(
                  e.map((k, v) => MapEntry(k.toString(), v)),
                ),
              )) {
            final EngineLogEntry clean = EngineLogEntry(
              at: entry.at,
              level: entry.level,
              message: stripAnsi(entry.message),
              count: entry.count,
              lastAt: entry.lastAt,
            );
            final bool aggregatable = clean.level == 'error' ||
                clean.level == 'warn' ||
                clean.message.contains('[stage]') ||
                clean.message.contains('localDNS exchange');
            int mergedAt = -1;
            if (aggregatable) {
              final String key = _logKey(clean.level, clean.message);
              for (int i = _logs.length - 1; i >= 0; i--) {
                if (_logKey(_logs[i].level, _logs[i].message) == key) {
                  mergedAt = i;
                  break;
                }
              }
            }
            if (mergedAt < 0) {
              _logs.add(clean);
            } else {
              final EngineLogEntry existing = _logs.removeAt(mergedAt);
              final DateTime latest = existing.latestAt.isAfter(clean.latestAt)
                  ? existing.latestAt
                  : clean.latestAt;
              _logs.add(EngineLogEntry(
                at: existing.at.isBefore(clean.at) ? existing.at : clean.at,
                level: existing.level,
                message: existing.message,
                count: existing.count + clean.count,
                lastAt: latest,
              ));
            }
          }
          if (_logs.length > _maxLogEntries) {
            _logs.removeRange(0, _logs.length - _maxLogEntries);
          }
        }
      } catch (e) {
        // Keep preset defaults on any shape mismatch.
        _log('warn', '引擎状态恢复失败，已回退默认方案：$e');
      }
    }
    _profile = _mergePresetAdditions(_profile);
    _profile = _profile.copyWith(
      ruleSets: _rebuildVariants(
        _profile.ruleSets,
        _profile.enabledRulesetSources,
        customTemplates: _profile.customRulesetTemplatesById,
      ),
    );
    _loaded = true;
    _detectNewPoolProbeUrlDiffs();
    _syncAutomationRules();
    _syncPlatformSettings();
    startAutoMaintenance();
    notifyListeners();
    // Extract bundled rule-sets in the background so the strategy
    // page shows local copies and first connect downloads nothing.
    unawaited(_installBundledRulesets());
  }

  int get rulesetAutoUpdateIntervalHours =>
      _app?.settings.rulesetAutoUpdateIntervalHours ?? 168;
  bool get rulesetAutoUpdateEnabled => _app?.settings.rulesetAutoUpdate ?? true;

  /// 连接时走代理下载规则集 (default on): while connected, rule-set
  /// downloads go through the local mixed inbound first and fall
  /// back to the direct mirror race if that route fails.
  bool get rulesetDownloadViaProxy =>
      _app?.settings.rulesetDownloadViaProxy ?? true;

  int get _rulesetProxyPort =>
      connected && rulesetDownloadViaProxy && _profile.mixedPort > 0
          ? _profile.mixedPort
          : 0;

  HttpRulesetUpdater _rulesetUpdater({Duration? timeout}) => HttpRulesetUpdater(
        directoryPath: _store.rulesetDirectory,
        timeout: timeout ?? const Duration(seconds: 30),
        proxyPort: _rulesetProxyPort,
      );

  void setRulesetAutoUpdate({bool? enabled, int? intervalHours}) {
    _app?.updateSettings((s) {
      if (enabled != null) s.rulesetAutoUpdate = enabled;
      if (intervalHours != null) {
        s.rulesetAutoUpdateIntervalHours = intervalHours;
      }
    });
    notifyListeners();
    if (enabled ?? rulesetAutoUpdateEnabled) {
      unawaited(_maintenanceTick());
    }
  }

  Timer? _maintenanceTimer;

  /// Periodic housekeeping while the app process is alive:
  /// rule-set auto-update when enabled and the newest cached set
  /// is over a day old. Idempotent; safe to call from load().
  void startAutoMaintenance() {
    if (_app == null) return;
    _maintenanceTimer ??= Timer.periodic(const Duration(minutes: 30), (_) {
      unawaited(_maintenanceTick());
    });
    unawaited(_maintenanceTick());
  }

  Future<void> _maintenanceTick() async {
    await _maybeScheduledProbeUrlApply();
    final AppSettings? s = _app?.settings;
    if (s == null || !s.rulesetAutoUpdate || _updatingRuleSets) return;
    final DateTime? latest = rulesetsUpdatedAt;
    final int intervalHours =
        s.rulesetAutoUpdateIntervalHours.clamp(1, 24 * 30);
    final bool stale = latest == null ||
        _clock().difference(latest) > Duration(hours: intervalHours);
    if (!stale) return;
    // Only refresh sets that already have a local cache copy or
    // when connected: a cold start must not spend its first
    // minutes downloading (connect backfills within its budget).
    final bool anyCached = _profile.ruleSets
        .any((r) => r.enabled && r.path != null && r.path!.isNotEmpty);
    if (!anyCached && !connected) return;
    await updateRuleSets(force: false);
  }

  /// Profile edit persist: profile write-back + engine state.
  /// The engine's single source-modification diff: every core
  /// save path funnels its edit through here so no UI entry
  /// point marks anything itself (see [markSourceModifications]
  /// for the rules: template-pool edits mark nothing, a
  /// dedicated-pool edit maps onto its rule, priority /
  /// showOnHome / urltestUrl do not count).
  RoutingProfile _markUserEdit(
    RoutingProfile before,
    RoutingProfile after,
  ) =>
      markSourceModifications(before, after);

  void _persist() {
    _detectNewPoolProbeUrlDiffs();
    _writeProfileToApp();
    _persistEngineState();
  }

  bool _enginePersistScheduled = false;
  DateTime? _lastPersistErrorLogAt;

  /// Engine bookkeeping only (traffic totals / logs / preset id),
  /// debounced by microtask coalescing: a burst of edits in one
  /// turn writes the state file once with the final snapshot.
  /// Traffic accounting and log flushing use this directly so
  /// they never rewrite the profile or the whole app document.
  void _persistEngineState() {
    if (_enginePersistScheduled) return;
    _enginePersistScheduled = true;
    scheduleMicrotask(_flushEnginePersist);
  }

  void _flushEnginePersist() {
    if (!_enginePersistScheduled) return;
    _enginePersistScheduled = false;
    {
      unawaited(_store.save(<String, dynamic>{
        'version': 1,
        'activePresetId': _profile.id,
        if (_app == null) 'profile': _profile.toJson(),
        if (_app == null) 'nodes': _nodes.map((n) => n.toJson()).toList(),
        'probeUrlApplyIntervalDays': _probeUrlApplyIntervalDays,
        if (_probeUrlLastAppliedAt != null)
          'probeUrlLastAppliedAt': _probeUrlLastAppliedAt!.toIso8601String(),
        'nodeProbeLedger': <Map<String, dynamic>>[
          for (final MapEntry<String, ({DateTime at, bool ok})> e
              in _nodeProbeLedger.entries)
            <String, dynamic>{
              'n': e.key.split('\u0000')[0],
              'u': e.key.split('\u0000')[1],
              'f': e.key.split('\u0000')[2],
              'at': e.value.at.toIso8601String(),
              'ok': e.value.ok,
            },
        ],
        'totalUplinkBytes': _totalUplinkBytes,
        'totalDownlinkBytes': _totalDownlinkBytes,
        'dailyTraffic': _dailyTraffic.map(
          (String day, DailyTraffic t) =>
              MapEntry<String, dynamic>(day, t.toJson()),
        ),
        'logs': _logs
            .skip(_logs.length > 100 ? _logs.length - 100 : 0)
            .map((e) => e.toJson())
            .toList(),
      }).catchError((Object e) {
        // Log at most once a minute: _log itself schedules a
        // throttled persist, and a dead disk must not loop.
        final DateTime now = DateTime.now();
        if (_lastPersistErrorLogAt == null ||
            now.difference(_lastPersistErrorLogAt!) >=
                const Duration(minutes: 1)) {
          _lastPersistErrorLogAt = now;
          _log('warn', '引擎状态保存失败：$e');
        }
      }));
    }
  }

  bool _disposed = false;

  @override
  void dispose() {
    _flushEnginePersist();
    _disposed = true;
    _maintenanceTimer?.cancel();
    _logNotifyTimer?.cancel();
    _wakeStreamWaiters();
    _logPersistTimer?.cancel();
    _selfHealTimer?.cancel();
    _stableTimer?.cancel();
    _healthTimer?.cancel();
    _probeSchedulerTimer?.cancel();
    _reloadAckTimer?.cancel();
    _automation?.stop();
    _cancelWatchdog();
    if (_app?.onLog == _log) _app?.onLog = null;
    _app?.removeListener(_syncFromApp);
    unawaited(_eventSub?.cancel());
    super.dispose();
  }
}
