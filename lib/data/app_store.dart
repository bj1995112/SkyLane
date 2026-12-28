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

/// User settings that survive restarts.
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
  });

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
  });

  bool enabled;
  int usedBytes;
  int totalBytes;
  DateTime? expiresAt;
  String formatLabel;
  bool containsStrategy;
  String? lastError;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'enabled': enabled,
        'usedBytes': usedBytes,
        'totalBytes': totalBytes,
        if (expiresAt != null) 'expiresAt': expiresAt!.toIso8601String(),
        'formatLabel': formatLabel,
        'containsStrategy': containsStrategy,
        if (lastError != null) 'lastError': lastError,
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
    this.activeProfile,
    AppSettings? settings,
  })  : subscriptions = subscriptions ?? <Subscription>[],
        manualNodes = manualNodes ?? <ProxyNode>[],
        metaBySubscriptionId =
            metaBySubscriptionId ?? <String, SubscriptionMeta>{},
        scopeBySubscriptionId =
            scopeBySubscriptionId ?? <String, String>{},
        groupSelections = groupSelections ?? <String, String>{},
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
