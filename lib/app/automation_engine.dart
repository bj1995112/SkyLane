/// In-app automation execution: evaluates the persisted
/// [AutomationRule]s against the clock / Wi-Fi SSID / charging
/// state and drives connect/disconnect for real.
///
/// Semantics (also stated in the UI):
///  - The engine checks every 30 s while the app process is alive,
///    plus immediately when rules change or the connection state
///    changes. There is no background service: if the system kills
///    the app, rules wait until it is opened again.
///  - A rule "matches" while its condition holds (inside the time
///    window / on that SSID / in that charging state). When matched
///    rules disagree, disconnect wins — never keep a tunnel up
///    against an explicit disconnect rule. A `switchProfile` rule
///    composes with `connect` (switch first, then connect) but is
///    suppressed by a matched disconnect rule. When several
///    switch rules match, the first in list order wins.
///  - Actions fire on condition *transitions* only: if the user
///    manually toggles the connection after a rule acted, the
///    engine does not fight them until the matched set changes.
///  - A 30 s cooldown between actions prevents Wi-Fi flapping from
///    toggling the tunnel repeatedly.
library;

import 'dart:async';

import '../data/app_store.dart';
import '../platform/device_state.dart';

/// Outcome of one evaluation pass.
class AutomationDecision {
  const AutomationDecision({
    required this.matched,
    required this.action,
    this.switchTargetId,
    this.switchTargetName,
  });

  /// Enabled rules whose condition currently holds.
  final List<AutomationRule> matched;

  /// Desired connection action: `connect`, `disconnect`, or null
  /// when no connect/disconnect rule matches (leave the connection
  /// as the user left it). A profile switch can ride along with
  /// `connect`, or stand alone with a null [action].
  final String? action;

  /// Template to switch to (preset or subscription template id),
  /// from the first matched `switchProfile` rule; null when no
  /// switch is wanted or a disconnect rule suppresses it.
  final String? switchTargetId;
  final String? switchTargetName;

  bool get hasWork => action != null || switchTargetId != null;

  /// Transition signature: matched rule ids + desired work.
  String get signature => '${matched.map((AutomationRule r) => r.id).join(',')}'
      '|${action ?? '-'}|${switchTargetId ?? '-'}';
}

/// Minutes since midnight for an `HH:mm` string, or null.
int? parseHhMm(String value) {
  final List<String> parts = value.split(':');
  if (parts.length != 2) return null;
  final int? h = int.tryParse(parts[0]);
  final int? m = int.tryParse(parts[1]);
  if (h == null || m == null || h < 0 || h > 23 || m < 0 || m > 59) {
    return null;
  }
  return h * 60 + m;
}

/// Whether [now] is inside the rule's daily window. Start is
/// inclusive, end exclusive; start > end wraps past midnight;
/// start == end means the whole day.
bool timeRuleMatches(AutomationRule rule, DateTime now) {
  final int? start = parseHhMm(rule.startTime);
  final int? end = parseHhMm(rule.endTime);
  if (start == null || end == null) return false;
  final int minute = now.hour * 60 + now.minute;
  if (start == end) return true;
  if (start < end) return minute >= start && minute < end;
  return minute >= start || minute < end;
}

bool ruleMatches(AutomationRule rule, DateTime now, DeviceState device) {
  if (!rule.enabled) return false;
  return switch (rule.kind) {
    'time' => timeRuleMatches(rule, now),
    'charging' => device.charging == rule.chargingWhen,
    // wifi: exact SSID match (SSIDs are case-sensitive). An unknown
    // SSID (no location permission) never matches.
    _ => rule.ssid.trim().isNotEmpty &&
        device.ssid != null &&
        device.ssid == rule.ssid.trim(),
  };
}

/// Pure evaluation, separated from the runner for unit tests.
AutomationDecision evaluateAutomation(
  List<AutomationRule> rules,
  DateTime now,
  DeviceState device,
) {
  final List<AutomationRule> matched =
      rules.where((AutomationRule r) => ruleMatches(r, now, device)).toList();
  final bool disconnect =
      matched.any((AutomationRule r) => r.action == 'disconnect');
  final bool connect = matched.any((AutomationRule r) => r.action == 'connect');
  AutomationRule? switchRule;
  for (final AutomationRule r in matched) {
    if (r.action == 'switchProfile' && r.targetProfileId.isNotEmpty) {
      switchRule = r;
      break;
    }
  }
  return AutomationDecision(
    matched: matched,
    action: disconnect
        ? 'disconnect'
        : connect
            ? 'connect'
            : null,
    // A disconnect rule suppresses the switch too: tearing the
    // tunnel down and swapping the scheme in the same breath would
    // surprise; the switch fires when the disconnect rule stops
    // matching and the matched set transitions again.
    switchTargetId: disconnect ? null : switchRule?.targetProfileId,
    switchTargetName: disconnect ? null : switchRule?.targetProfileName,
  );
}

/// Human-readable action description, shared by logs and the UI.
String automationActionLabel(AutomationRule rule) => switch (rule.action) {
      'disconnect' => '断开连接',
      'switchProfile' =>
        '切换方案到「${rule.targetProfileName.isEmpty ? '未选择模板' : rule.targetProfileName}」',
      _ => '自动连接',
    };

/// Human-readable trigger description, shared by logs and the UI.
String automationTriggerLabel(AutomationRule rule) => switch (rule.kind) {
      'time' => '每天 ${rule.startTime}–${rule.endTime}',
      'charging' => rule.chargingWhen ? '充电时' : '未充电时',
      _ => '连接 Wi-Fi「${rule.ssid.isEmpty ? '未填写' : rule.ssid}」时',
    };

/// The runner: owns the periodic check and transition/cooldown
/// state. All side effects are injected callbacks so the engine
/// controller (and tests) stay in charge of the real connection.
class AutomationEngine {
  AutomationEngine({
    required this.rules,
    required this.isConnected,
    required this.isBusy,
    required this.connect,
    required this.disconnect,
    required this.log,
    this.switchProfile,
    this.currentProfileId,
    this.onHistory,
    DeviceStateFetcher? deviceState,
    DateTime Function()? clock,
    this.checkInterval = const Duration(seconds: 30),
    this.cooldown = const Duration(seconds: 30),
  })  : _deviceState = deviceState ?? DeviceStateChannel.fetch,
        _clock = clock ?? DateTime.now;

  final List<AutomationRule> Function() rules;
  final bool Function() isConnected;

  /// True while a connect/disconnect is already in flight.
  final bool Function() isBusy;
  final Future<bool> Function() connect;
  final Future<void> Function() disconnect;
  final void Function(String level, String message) log;

  /// Applies the template with the given id through the engine's
  /// existing template channel (preset select / subscription
  /// template apply, snapshot kept for rollback). Returns false
  /// when the target no longer exists. Null = switching unsupported
  /// (recorded as a failed history entry, never silently dropped).
  final Future<bool> Function(String targetProfileId)? switchProfile;

  /// Id of the currently applied profile, to skip no-op switches.
  final String? Function()? currentProfileId;

  /// Receives every executed action for persistence (history list).
  final void Function(AutomationHistoryEntry entry)? onHistory;
  final Duration checkInterval;
  final Duration cooldown;

  final DeviceStateFetcher _deviceState;
  final DateTime Function() _clock;

  Timer? _timer;
  bool _checking = false;
  String? _lastSignature;
  DateTime? _lastActionAt;

  /// Last observed signals / decision, for the automation page.
  DeviceState lastDeviceState = DeviceState.unknown;
  AutomationDecision? lastDecision;
  DateTime? lastCheckedAt;
  String? lastActionSummary;

  /// Executions this process has performed, newest first. The
  /// persisted copy lives in settings via [onHistory]; this mirror
  /// keeps the automation page truthful before a reload.
  final List<AutomationHistoryEntry> history = <AutomationHistoryEntry>[];

  void _record(
    DateTime at,
    AutomationDecision decision,
    String summary, {
    required bool success,
  }) {
    final AutomationHistoryEntry entry = AutomationHistoryEntry(
      at: at,
      ruleNames: decision.matched
          .where((AutomationRule r) =>
              r.action == decision.action ||
              (decision.switchTargetId != null &&
                  r.action == 'switchProfile' &&
                  r.targetProfileId == decision.switchTargetId))
          .map((AutomationRule r) => r.name)
          .toList(),
      summary: summary,
      success: success,
    );
    history.insert(0, entry);
    if (history.length > 30) history.removeRange(30, history.length);
    onHistory?.call(entry);
  }

  bool get hasEnabledRules => rules().any((AutomationRule r) => r.enabled);

  void start() {
    _timer ??= Timer.periodic(checkInterval, (_) => unawaited(check()));
    unawaited(check());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// Rules were edited: forget the transition signature so the new
  /// set is applied on the next check instead of waiting for a
  /// condition change.
  void rulesChanged() {
    _lastSignature = null;
    unawaited(check());
  }

  /// One evaluation pass. Returns the decision (also stored in
  /// [lastDecision]) so callers/tests can inspect it.
  Future<AutomationDecision?> check() async {
    if (_checking) return lastDecision;
    _checking = true;
    try {
      final DateTime now = _clock();
      final DeviceState device = await _deviceState();
      lastDeviceState = device;
      lastCheckedAt = now;
      final AutomationDecision decision =
          evaluateAutomation(rules(), now, device);
      lastDecision = decision;
      final bool transitioned = decision.signature != _lastSignature;
      _lastSignature = decision.signature;
      if (!decision.hasWork || !transitioned) return decision;
      final String? action = decision.action;
      final bool wantConnect = action == 'connect' && !isConnected();
      final bool wantDisconnect = action == 'disconnect' && isConnected();
      final String? switchId = decision.switchTargetId;
      final bool wantSwitch =
          switchId != null && switchId != currentProfileId?.call();
      if (!wantConnect && !wantDisconnect && !wantSwitch) {
        // Already in the desired state. A switch rule whose target
        // is already applied still leaves a history trace on the
        // transition, so the user can see the rule did fire.
        if (switchId != null) {
          _record(
            now,
            decision,
            '已是方案「${decision.switchTargetName ?? switchId}」，未重复切换',
            success: true,
          );
        }
        return decision;
      }
      if (isBusy()) {
        // A manual connect/disconnect is in flight; retry on the
        // next check instead of dropping the rule's intent.
        _lastSignature = null;
        return decision;
      }
      final DateTime? lastAction = _lastActionAt;
      if (lastAction != null && now.difference(lastAction) < cooldown) {
        // Too soon after the previous action: re-arm the signature
        // so a later check retries instead of dropping the intent.
        _lastSignature = null;
        return decision;
      }
      _lastActionAt = now;
      final String names =
          decision.matched.map((AutomationRule r) => '「${r.name}」').join('、');
      final List<String> done = <String>[];
      var success = true;
      if (wantSwitch) {
        final String label = '切换方案到「${decision.switchTargetName ?? switchId}」';
        final bool applied =
            switchProfile == null ? false : await switchProfile!(switchId);
        if (applied) {
          done.add(label);
        } else {
          success = false;
          done.add('$label失败（模板不存在或已被删除）');
        }
      }
      if (wantConnect) {
        done.add('自动连接');
        await connect();
      } else if (wantDisconnect) {
        done.add('自动断开');
        await disconnect();
      }
      final String summary = done.join('，');
      lastActionSummary = '$summary（规则 $names）';
      log(
        success ? 'info' : 'warn',
        '自动化触发：$names → $summary',
      );
      _record(now, decision, summary, success: success);
      return decision;
    } finally {
      _checking = false;
    }
  }
}
