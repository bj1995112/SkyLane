import 'dart:async';

import 'package:flutter/services.dart';

/// 内核运行状态，与 Kotlin 侧 state 字符串一一对应。
enum KernelState { stopped, starting, running, stopping, error }

KernelState _parseState(String? value) => switch (value) {
      'starting' => KernelState.starting,
      'running' => KernelState.running,
      'stopping' => KernelState.stopping,
      'error' => KernelState.error,
      _ => KernelState.stopped,
    };

class KernelStatus {
  const KernelStatus({
    required this.state,
    required this.sinceEpochMs,
    required this.coreVersion,
    this.profileName,
  });

  final KernelState state;
  final int sinceEpochMs;
  final String coreVersion;
  final String? profileName;
}

class TrafficStats {
  const TrafficStats({
    required this.uplinkBytes,
    required this.downlinkBytes,
    required this.uplinkBps,
    required this.downlinkBps,
    this.connectionsIn = 0,
    this.connectionsOut = 0,
    this.cpuPercent,
  });

  final int uplinkBytes;
  final int downlinkBytes;
  final int uplinkBps;
  final int downlinkBps;
  final int connectionsIn;
  final int connectionsOut;

  /// App-process CPU share of all cores in percent (0..100),
  /// sampled natively from /proc/self/stat jiffies. Null until
  /// two samples exist to diff (or on builds without it).
  final double? cpuPercent;
}

/// One libbox connection event (CommandConnections subscription).
/// [type]: 0=new, 1=update, 2=closed. Deltas are bytes since the
/// previous event for this connection.
///
/// [outbound] is the *final* outbound (the selected node), not the
/// route rule's outbound: a connection routed to the AI池 urltest
/// group reports the node it picked. [chain] is the outbound chain
/// final→outward (`[node, AI池]`), so the route head — the tag the
/// matched rule pointed at — is `chain.last`. Hit attribution must
/// use the head; comparing [outbound] to pool names made every
/// proxied policy look zero-hit.
/// Originating-process info the kernel resolved for a connection
/// (libbox `Connection.processInfo`, populated because the
/// compiler emits `route.find_process: true`). On Android
/// [packageNames] is the real source app (several entries for a
/// shared UID); [appNames] is the parallel display-label list the
/// Kotlin side resolves via PackageManager ('' where a label
/// could not be read). All-empty when the kernel could not
/// identify the owner — callers must show 未识别， never guess.
class KernelProcessInfo {
  const KernelProcessInfo({
    this.processId = 0,
    this.userId = 0,
    this.userName = '',
    this.processPath = '',
    this.packageNames = const <String>[],
    this.appNames = const <String>[],
  });

  final int processId;
  final int userId;
  final String userName;
  final String processPath;
  final List<String> packageNames;
  final List<String> appNames;

  bool get isEmpty =>
      processId == 0 &&
      userId == 0 &&
      userName.isEmpty &&
      processPath.isEmpty &&
      packageNames.isEmpty;
}

class KernelConnectionEvent {
  const KernelConnectionEvent({
    required this.type,
    required this.id,
    required this.uplinkDelta,
    required this.downlinkDelta,
    required this.outbound,
    required this.outboundType,
    required this.rule,
    required this.domain,
    required this.destination,
    required this.network,
    this.chain = const <String>[],
    this.source = '',
    this.inbound = '',
    this.inboundType = '',
    this.user = '',
    this.processInfo = const KernelProcessInfo(),
  });

  final int type;
  final String id;
  final int uplinkDelta;
  final int downlinkDelta;
  final String outbound;
  final String outboundType;
  final String rule;
  final String domain;
  final String destination;
  final String network;

  /// Outbound chain final→outward; last element is the route head
  /// (pool / `<policy>出口` / `<policy>二跳` / direct). Empty on
  /// events from older native builds.
  final List<String> chain;

  /// Source address (`host:port`) the connection came from: the
  /// TUN client address for app traffic, a LAN device address for
  /// shared-proxy clients, loopback for internal clients.
  final String source;

  /// Inbound tag/type that accepted the connection (`tun-in` /
  /// `tun`, `mixed-in`, `lan-in`, ...). Empty on events from
  /// older native builds.
  final String inbound;
  final String inboundType;

  /// Authenticated inbound user: the reserved internal users
  /// (`skylane-local`, `probe-*`) mark SkyLane's own traffic, a
  /// LAN credential marks a shared-proxy device. Empty for TUN.
  final String user;

  /// Resolved originating process/app (see [KernelProcessInfo]).
  final KernelProcessInfo processInfo;

  /// Tag the matched route rule pointed at (chain head), falling
  /// back to [outbound] when no chain was reported.
  String get routeOutbound => chain.isNotEmpty ? chain.last : outbound;

  bool get isNew => type == 0;
  bool get isClosed => type == 2;
}

class KernelConnectionsEvent extends KernelEvent {
  const KernelConnectionsEvent(this.events);
  final List<KernelConnectionEvent> events;
}

/// One member of a libbox outbound group (CommandGroup stream).
/// [urlTestDelayMs] is the through-proxy delay the kernel measured
/// for this outbound (0 = not measured / failed), [urlTestTimeSec]
/// when it measured it (unix seconds, 0 = never).
class KernelGroupItem {
  const KernelGroupItem({
    required this.tag,
    required this.type,
    required this.urlTestDelayMs,
    required this.urlTestTimeSec,
  });

  final String tag;
  final String type;
  final int urlTestDelayMs;
  final int urlTestTimeSec;
}

/// One outbound group (selector/urltest pool) as reported by libbox.
class KernelGroup {
  const KernelGroup({
    required this.tag,
    required this.type,
    required this.selected,
    required this.items,
  });

  final String tag;
  final String type;

  /// Tag of the currently selected member ('' when unknown).
  final String selected;
  final List<KernelGroupItem> items;
}

class KernelGroupsEvent extends KernelEvent {
  const KernelGroupsEvent(this.groups);
  final List<KernelGroup> groups;
}

sealed class KernelEvent {
  const KernelEvent();
}

class KernelStateEvent extends KernelEvent {
  const KernelStateEvent(this.state, this.message);
  final KernelState state;
  final String? message;
}

class KernelTrafficEvent extends KernelEvent {
  const KernelTrafficEvent(this.stats);
  final TrafficStats stats;
}

class KernelLogEvent extends KernelEvent {
  const KernelLogEvent(this.level, this.message, this.epochMs);
  final String level;
  final String message;
  final int epochMs;
}

/// Flutter ↔ Kotlin 内核通道的 Dart 封装。
/// 接口约定见 docs/kernel-integration.md 第 3 节。
class KernelChannel {
  KernelChannel._();

  static const MethodChannel _methods = MethodChannel('com.skylane.app/kernel');
  static const EventChannel _events =
      EventChannel('com.skylane.app/kernel_events');

  /// 请求 VPN 授权。未授权时拉起系统授权页并挂起等待用户决定：
  /// 允许返回 true（调用方随即自动继续启动，只需点一次连接），
  /// 取消/拒绝返回 false。
  static Future<bool> prepareVpn() async =>
      await _methods.invokeMethod<bool>('prepareVpn') ?? false;

  /// Android 13+ POST_NOTIFICATIONS runtime permission, asked
  /// before the first connect so the foreground-service
  /// notification is visible. True when granted (or not needed
  /// below Android 13), false when denied, null when the
  /// platform side does not implement it (old build).
  static Future<bool?> requestNotificationPermission() async {
    try {
      return await _methods.invokeMethod<bool>('requestNotificationPermission');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return false;
    }
  }

  /// 启动（或热重载）内核。[configJson] 为引擎编译出的 sing-box 配置。
  /// 返回值仅表示请求已受理，真实状态经 [events] 回报。
  /// [exitName] / [modeLabel] feed the foreground-service
  /// notification, QS tile subtitle and boot/QS restarts
  /// (persisted natively alongside the config).
  static Future<bool> start(
    String configJson, {
    String? profileName,
    String? exitName,
    String? modeLabel,
  }) async =>
      await _methods.invokeMethod<bool>('start', {
        'configJson': configJson,
        'profileName': profileName,
        'exitName': exitName,
        'modeLabel': modeLabel,
      }) ??
      false;

  /// App-shortcut deep link waiting from MainActivity
  /// (`insights` / `tools`), consumed once. Null when none or
  /// on non-Android builds.
  static Future<String?> consumeLaunchAction() async {
    try {
      return await _methods.invokeMethod<String>('consumeLaunchAction');
    } catch (_) {
      return null;
    }
  }

  static Future<bool> stop() async =>
      await _methods.invokeMethod<bool>('stop') ?? false;

  /// Refresh the foreground-notification / QS-tile 出口·模式
  /// labels without a config reload (auto pool re-picked, manual
  /// live switch). Best-effort: old native builds ignore it.
  static Future<void> updateNotificationLabels({
    String? profileName,
    String? exitName,
    String? modeLabel,
  }) async {
    try {
      await _methods.invokeMethod<void>('updateNotificationLabels', {
        'profileName': profileName,
        'exitName': exitName,
        'modeLabel': modeLabel,
      });
    } catch (_) {
      // Non-Android / old build: labels refresh on next start.
    }
  }

  /// Trigger an immediate urltest sweep of one outbound group
  /// (pool tag). Results arrive via [KernelGroupsEvent]. Returns
  /// false when the kernel is not running / group unknown.
  static Future<bool> urlTestGroup(String groupTag) async =>
      await _methods.invokeMethod<bool>('urlTestGroup', {
        'groupTag': groupTag,
      }) ??
      false;

  /// Live-switch a selector group to [outboundTag] without a
  /// config reload (libbox CommandClient.selectOutbound).
  /// Returns false when the kernel is not running, the group or
  /// member is unknown, or the platform side does not implement
  /// it — callers must fall back to a hot reload, never assume
  /// the switch landed.
  static Future<bool> selectOutbound(
    String groupTag,
    String outboundTag,
  ) async {
    try {
      return await _methods.invokeMethod<bool>('selectOutbound', {
            'groupTag': groupTag,
            'outboundTag': outboundTag,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Mirror boot-relevant settings into platform prefs so
  /// BootReceiver (which runs without Flutter) can act on them.
  static Future<void> syncPlatformSettings({
    required bool autoConnectOnBoot,
    required bool killSwitchEnabled,
  }) async {
    try {
      await _methods.invokeMethod<void>('syncPlatformSettings', {
        'autoConnectOnBoot': autoConnectOnBoot,
        'killSwitchEnabled': killSwitchEnabled,
      });
    } catch (_) {
      // Non-Android / old build: boot recovery simply stays off.
    }
  }

  /// Hand a downloaded APK to the system installer via
  /// FileProvider. Returns `installing` when the installer was
  /// launched, `permission` when the user must first allow
  /// "install unknown apps" (the settings page was opened), or
  /// throws [PlatformException] on real failure.
  static Future<String> installApk(String path) async =>
      await _methods.invokeMethod<String>('installApk', {'path': path}) ??
      'error';

  /// Password of the reserved local-proxy user embedded in the
  /// last-known-good config the native side resumes for boot /
  /// QS-tile / shortcut starts. The engine adopts it when it
  /// takes over a kernel started without Flutter, so internal
  /// clients authenticate against the running config. Null when
  /// there is no saved config or it carries no local user
  /// (LAN-widened mixed port), and on non-Android builds.
  static Future<String?> savedLocalProxyPassword() async {
    try {
      return await _methods.invokeMethod<String>('savedLocalProxyPassword');
    } catch (_) {
      return null;
    }
  }

  /// Both reserved local-proxy passwords (copyable local +
  /// internal probe, probe_auth.dart) embedded in the
  /// last-known-good config, plus the mixed port and, when LAN
  /// sharing widened that port, the LAN credential present on
  /// it. The engine adopts all of it when taking over a kernel
  /// started without Flutter, so internal clients (including
  /// pool measurement) authenticate against the running config
  /// and resolve the right mode. Fields are null when absent
  /// (no saved config / no such user); the whole record is
  /// null on non-Android builds or an older native side, in
  /// which case callers fall back to [savedLocalProxyPassword].
  static Future<
      ({
        String? localPassword,
        String? probePassword,
        int? mixedPort,
        String? lanUsername,
        String? lanPassword,
      })?> savedLocalProxyCredentials() async {
    try {
      final Map<String, Object?>? map = await _methods
          .invokeMapMethod<String, Object?>('savedLocalProxyCredentials');
      if (map == null) return null;
      String? str(String key) {
        final Object? v = map[key];
        return v is String && v.isNotEmpty ? v : null;
      }

      final Object? port = map['mixedPort'];
      return (
        localPassword: str('localPassword'),
        probePassword: str('probePassword'),
        mixedPort: port is num && port > 0 ? port.toInt() : null,
        lanUsername: str('lanUsername'),
        lanPassword: str('lanPassword'),
      );
    } catch (_) {
      return null;
    }
  }

  static Future<KernelStatus> getStatus() async {
    final map = await _methods.invokeMapMethod<String, Object?>('getStatus');
    return KernelStatus(
      state: _parseState(map?['state'] as String?),
      sinceEpochMs: (map?['sinceEpochMs'] as num?)?.toInt() ?? 0,
      coreVersion: map?['coreVersion'] as String? ?? 'unavailable',
      profileName: map?['profileName'] as String?,
    );
  }

  /// System Always-on VPN state for this app: `alwaysOn` (this
  /// app is the always-on VPN) and `lockdown` ("block connections
  /// without VPN"). Null on non-Android / old builds. This is the
  /// only true kill switch when the tunnel process dies.
  static Future<({bool alwaysOn, bool lockdown})?> alwaysOnVpnState() async {
    try {
      final map =
          await _methods.invokeMapMethod<String, Object?>('alwaysOnVpnState');
      if (map == null) return null;
      return (
        alwaysOn: map['alwaysOn'] == true,
        lockdown: map['lockdown'] == true,
      );
    } catch (_) {
      return null;
    }
  }

  /// Open the system VPN settings page (Always-on / lockdown
  /// toggles live there; apps cannot set them directly).
  static Future<bool> openVpnSettings() async {
    try {
      return await _methods.invokeMethod<bool>('openVpnSettings') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<String> getCoreVersion() async =>
      await _methods.invokeMethod<String>('getCoreVersion') ?? 'unavailable';

  static Future<TrafficStats> getTrafficStats() async {
    final map =
        await _methods.invokeMapMethod<String, Object?>('getTrafficStats');
    return _parseTraffic(map);
  }

  // Totals, rates and connection counts cannot be negative.
  // libbox rates are signed per-second diffs: a kernel restart /
  // counter reset reports one hugely negative sample, which used
  // to reach the dashboard chart and spike far below its card.
  static int _nonNegativeInt(Object? value) {
    final int v = (value as num?)?.toInt() ?? 0;
    return v > 0 ? v : 0;
  }

  static TrafficStats _parseTraffic(Map<String, Object?>? map) => TrafficStats(
        uplinkBytes: _nonNegativeInt(map?['uplinkBytes']),
        downlinkBytes: _nonNegativeInt(map?['downlinkBytes']),
        uplinkBps: _nonNegativeInt(map?['uplinkBps']),
        downlinkBps: _nonNegativeInt(map?['downlinkBps']),
        connectionsIn: _nonNegativeInt(map?['connectionsIn']),
        connectionsOut: _nonNegativeInt(map?['connectionsOut']),
        cpuPercent: switch ((map?['cpuPercent'] as num?)?.toDouble()) {
          final double v when v >= 0 => v,
          _ => null,
        },
      );

  static List<String> _stringList(Object? raw) =>
      (raw as List? ?? const <Object?>[])
          .map((Object? e) => e.toString())
          .where((String e) => e.isNotEmpty)
          .toList();

  static KernelProcessInfo _parseProcessInfo(Object? raw) {
    if (raw is! Map) return const KernelProcessInfo();
    final Map<String, Object?> map = raw.cast<String, Object?>();
    return KernelProcessInfo(
      processId: (map['processId'] as num?)?.toInt() ?? 0,
      userId: (map['userId'] as num?)?.toInt() ?? 0,
      userName: map['userName'] as String? ?? '',
      processPath: map['processPath'] as String? ?? '',
      packageNames: _stringList(map['packageNames']),
      // App labels stay parallel to packageNames, so empty
      // entries are kept here (unlike _stringList).
      appNames: (map['appNames'] as List? ?? const <Object?>[])
          .map((Object? e) => e.toString())
          .toList(),
    );
  }

  static KernelConnectionEvent _parseConnection(Map<String, Object?> map) =>
      KernelConnectionEvent(
        type: (map['type'] as num?)?.toInt() ?? 1,
        id: map['id'] as String? ?? '',
        uplinkDelta: (map['uplinkDelta'] as num?)?.toInt() ?? 0,
        downlinkDelta: (map['downlinkDelta'] as num?)?.toInt() ?? 0,
        outbound: map['outbound'] as String? ?? '',
        outboundType: map['outboundType'] as String? ?? '',
        rule: map['rule'] as String? ?? '',
        domain: map['domain'] as String? ?? '',
        destination: map['destination'] as String? ?? '',
        network: map['network'] as String? ?? '',
        chain: _stringList(map['chain']),
        source: map['source'] as String? ?? '',
        inbound: map['inbound'] as String? ?? '',
        inboundType: map['inboundType'] as String? ?? '',
        user: map['user'] as String? ?? '',
        processInfo: _parseProcessInfo(map['processInfo']),
      );

  /// SAF 文件选择：返回 (文件名, 文本内容)，用户取消返回 null。
  /// 读取失败抛 PlatformException，调用方必须给用户提示。
  static Future<({String name, String content})?> pickTextFile() async {
    final map = await _methods.invokeMapMethod<String, Object?>('pickTextFile');
    if (map == null) return null;
    return (
      name: map['name'] as String? ?? '本地文件',
      content: map['content'] as String? ?? '',
    );
  }

  /// SAF 保存文件：系统文件选择器让用户选位置/文件名
  /// (ACTION_CREATE_DOCUMENT)，[content] 以 UTF-8 写入所选文件。
  /// 返回实际保存的文件名，用户取消返回 null。写入失败抛
  /// PlatformException，调用方必须给用户提示；无此通道的平台抛
  /// MissingPluginException，调用方决定是否走本地目录兜底。
  static Future<String?> saveTextFile({
    required String name,
    required String content,
    String mimeType = 'application/json',
  }) async {
    final String? saved = await _methods.invokeMethod<String>(
      'saveTextFile',
      <String, Object?>{
        'name': name,
        'content': content,
        'mimeType': mimeType,
      },
    );
    return saved;
  }

  static List<KernelGroup> _parseGroups(Map<String, Object?> map) {
    final List<KernelGroup> groups = <KernelGroup>[];
    for (final Object? rawGroup in (map['groups'] as List?) ?? const []) {
      if (rawGroup is! Map) continue;
      final Map<String, Object?> group = rawGroup.cast<String, Object?>();
      final List<KernelGroupItem> items = <KernelGroupItem>[];
      for (final Object? rawItem in (group['items'] as List?) ?? const []) {
        if (rawItem is! Map) continue;
        final Map<String, Object?> item = rawItem.cast<String, Object?>();
        items.add(KernelGroupItem(
          tag: item['tag'] as String? ?? '',
          type: item['type'] as String? ?? '',
          urlTestDelayMs: (item['urlTestDelayMs'] as num?)?.toInt() ?? 0,
          urlTestTimeSec: (item['urlTestTimeSec'] as num?)?.toInt() ?? 0,
        ));
      }
      groups.add(KernelGroup(
        tag: group['tag'] as String? ?? '',
        type: group['type'] as String? ?? '',
        selected: group['selected'] as String? ?? '',
        items: items,
      ));
    }
    return groups;
  }

  static Stream<KernelEvent>? _eventStream;

  static Stream<KernelEvent> get events =>
      _eventStream ??= _events.receiveBroadcastStream().map((raw) {
        final map = (raw as Map).cast<String, Object?>();
        return switch (map['type']) {
          'traffic' => KernelTrafficEvent(_parseTraffic(map)),
          'connections' => KernelConnectionsEvent(
              ((map['events'] as List?) ?? const <Object?>[])
                  .whereType<Map>()
                  .map((e) => _parseConnection(e.cast<String, Object?>()))
                  .toList(),
            ),
          'groups' => KernelGroupsEvent(_parseGroups(map)),
          'log' => KernelLogEvent(
              map['level'] as String? ?? 'info',
              map['message'] as String? ?? '',
              (map['epochMs'] as num?)?.toInt() ?? 0,
            ),
          _ => KernelStateEvent(
              _parseState(map['state'] as String?),
              map['message'] as String?,
            ),
        };
      });
}
