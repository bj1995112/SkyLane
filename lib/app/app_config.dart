/// Central brand / identity configuration for SkyLane.
///
/// Everything user-visible that carries the product identity (name,
/// package id, version strings) lives here so a rebrand is a one-file
/// change. Clean-room note: name, wording and marks are SkyLane's own.
class AppConfig {
  const AppConfig._();

  /// Product name shown in the shell, settings and about surfaces.
  static const String appName = 'SkyLane';

  /// Short tagline used under the brand mark in the navigation rail.
  static const String tagline = '可视化流量分流';

  /// Android application id / package name.
  static const String packageName = 'com.bj1995112.skylane';

  /// Semantic version of this build (kept in sync with pubspec.yaml).
  static const String version = '0.1.0';

  /// Build number (kept in sync with pubspec.yaml `+N` suffix).
  static const int buildNumber = 1;

  /// Full version label, e.g. `0.1.0 (1)`.
  static const String versionLabel = '$version ($buildNumber)';

  /// sing-box core version this UI is designed against. The engine layer
  /// owns the real value; this is only a display default for settings.
  static const String coreVersionLabel = 'sing-box 1.14.x';

  /// Default local mixed (HTTP + SOCKS) inbound port.
  static const int defaultMixedPort = 7890;

  /// Default LAN-sharing inbound port.
  static const int defaultLanPort = 7891;
}
