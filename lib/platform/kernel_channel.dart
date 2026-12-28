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
  });

  final int uplinkBytes;
  final int downlinkBytes;
  final int uplinkBps;
  final int downlinkBps;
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

  static const MethodChannel _methods =
      MethodChannel('com.bj1995112.skylane/kernel');
  static const EventChannel _events =
      EventChannel('com.bj1995112.skylane/kernel_events');

  /// 请求 VPN 授权。未授权时拉起系统授权页并挂起等待用户决定：
  /// 允许返回 true（调用方随即自动继续启动，只需点一次连接），
  /// 取消/拒绝返回 false。
  static Future<bool> prepareVpn() async =>
      await _methods.invokeMethod<bool>('prepareVpn') ?? false;

  /// 启动（或热重载）内核。[configJson] 为引擎编译出的 sing-box 配置。
  /// 返回值仅表示请求已受理，真实状态经 [events] 回报。
  static Future<bool> start(String configJson, {String? profileName}) async =>
      await _methods.invokeMethod<bool>('start', {
        'configJson': configJson,
        'profileName': profileName,
      }) ??
      false;

  static Future<bool> stop() async =>
      await _methods.invokeMethod<bool>('stop') ?? false;

  static Future<KernelStatus> getStatus() async {
    final map = await _methods.invokeMapMethod<String, Object?>('getStatus');
    return KernelStatus(
      state: _parseState(map?['state'] as String?),
      sinceEpochMs: (map?['sinceEpochMs'] as num?)?.toInt() ?? 0,
      coreVersion: map?['coreVersion'] as String? ?? 'unavailable',
      profileName: map?['profileName'] as String?,
    );
  }

  static Future<String> getCoreVersion() async =>
      await _methods.invokeMethod<String>('getCoreVersion') ?? 'unavailable';

  static Future<TrafficStats> getTrafficStats() async {
    final map =
        await _methods.invokeMapMethod<String, Object?>('getTrafficStats');
    return _parseTraffic(map);
  }

  static TrafficStats _parseTraffic(Map<String, Object?>? map) => TrafficStats(
        uplinkBytes: (map?['uplinkBytes'] as num?)?.toInt() ?? 0,
        downlinkBytes: (map?['downlinkBytes'] as num?)?.toInt() ?? 0,
        uplinkBps: (map?['uplinkBps'] as num?)?.toInt() ?? 0,
        downlinkBps: (map?['downlinkBps'] as num?)?.toInt() ?? 0,
      );

  static Stream<KernelEvent>? _eventStream;

  static Stream<KernelEvent> get events =>
      _eventStream ??= _events.receiveBroadcastStream().map((raw) {
        final map = (raw as Map).cast<String, Object?>();
        return switch (map['type']) {
          'traffic' => KernelTrafficEvent(_parseTraffic(map)),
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
