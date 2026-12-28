import 'dart:convert';

import 'package:flutter/services.dart';

/// One installed Android app, as reported by the Kotlin side
/// (`listInstalledApps` on the kernel method channel).
class InstalledApp {
  const InstalledApp({
    required this.name,
    required this.packageName,
    required this.isSystem,
    this.iconPng,
  });

  final String name;
  final String packageName;
  final bool isSystem;

  /// 48px PNG icon bytes, or null when the platform could not
  /// render one (the picker falls back to an initial-letter tile).
  final Uint8List? iconPng;

  factory InstalledApp.fromMap(Map<String, Object?> map) {
    final Object? icon = map['iconBase64'];
    Uint8List? iconPng;
    if (icon is String && icon.isNotEmpty) {
      try {
        iconPng = base64Decode(icon);
      } on FormatException {
        iconPng = null;
      }
    }
    return InstalledApp(
      name: map['name'] as String? ?? map['packageName'] as String? ?? '',
      packageName: map['packageName'] as String? ?? '',
      isSystem: map['isSystem'] as bool? ?? false,
      iconPng: iconPng,
    );
  }
}

/// Splits a condition-row value into package names. The app picker
/// writes comma-separated names into one row; manual entry may use
/// commas, Chinese commas, semicolons or whitespace. The compiler
/// consumes the result as the `package_name` array.
List<String> splitPackageNames(String value) => value
    .split(RegExp(r'[,，;；\s]+'))
    .map((String v) => v.trim())
    .where((String v) => v.isNotEmpty)
    .toList();

/// Lists installed apps via the Android platform side. Throws
/// [MissingPluginException] / [PlatformException] when unavailable
/// (non-Android, old build) so the picker can show a retry state.
Future<List<InstalledApp>> listInstalledApps() async {
  const MethodChannel channel = MethodChannel('com.bj1995112.skylane/kernel');
  final List<Object?>? raw =
      await channel.invokeListMethod<Object?>('listInstalledApps');
  final List<InstalledApp> apps = <InstalledApp>[
    for (final Object? entry in raw ?? const <Object?>[])
      if (entry is Map) InstalledApp.fromMap(entry.cast<String, Object?>()),
  ]..removeWhere((InstalledApp a) => a.packageName.isEmpty);
  apps.sort((InstalledApp a, InstalledApp b) =>
      a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  return apps;
}
