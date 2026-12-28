/// Device signals the automation engine matches rules against:
/// current Wi-Fi SSID and charging state, read from the native side
/// over the existing kernel method channel (`getDeviceState`).
///
/// SSID caveat (Android 10+): the real SSID is only readable with
/// the fine-location permission granted and location services on;
/// otherwise Android reports "<unknown ssid>" and [ssid] is null
/// with [wifiConnected] still true. The UI surfaces that instead
/// of silently never matching.
library;

import 'package:flutter/services.dart';

class DeviceState {
  const DeviceState({
    this.ssid,
    this.wifiConnected = false,
    this.charging = false,
    this.batteryLevel,
  });

  /// Current Wi-Fi network name, or null when not on Wi-Fi or when
  /// Android hides it (no location permission).
  final String? ssid;
  final bool wifiConnected;

  /// Plugged in and charging (or full).
  final bool charging;

  /// 0-100, when reported.
  final int? batteryLevel;

  static const DeviceState unknown = DeviceState();

  factory DeviceState.fromMap(Map<String, Object?> map) {
    final String? rawSsid = map['ssid']?.toString();
    return DeviceState(
      ssid: (rawSsid == null || rawSsid.isEmpty || rawSsid == '<unknown ssid>')
          ? null
          : rawSsid,
      wifiConnected: map['wifiConnected'] == true,
      charging: map['charging'] == true,
      batteryLevel: (map['batteryLevel'] as num?)?.toInt(),
    );
  }
}

typedef DeviceStateFetcher = Future<DeviceState> Function();

abstract final class DeviceStateChannel {
  static const MethodChannel _methods =
      MethodChannel('com.bj1995112.skylane/kernel');

  /// Reads the current signals. Any platform failure (channel not
  /// merged, desktop test host) degrades to [DeviceState.unknown]
  /// so time rules still evaluate and wifi/charging rules simply
  /// do not match.
  static Future<DeviceState> fetch() async {
    try {
      final Map<String, Object?>? map =
          await _methods.invokeMapMethod<String, Object?>('getDeviceState');
      if (map == null) return DeviceState.unknown;
      return DeviceState.fromMap(map);
    } catch (_) {
      return DeviceState.unknown;
    }
  }

  /// Asks for the fine-location permission Android requires before
  /// it reveals the Wi-Fi SSID. Returns whether it is granted.
  static Future<bool> requestLocationPermission() async {
    try {
      return await _methods.invokeMethod<bool>(
            'requestLocationPermission',
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }
}
