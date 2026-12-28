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
///    against an explicit disconnect rule.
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
  const AutomationDecision({required this.matched, required this.action});

  /// Enabled rules whose condition currently holds.
  final List<AutomationRule> matched;

  /// Desired action: `connect`, `disconnect`, or null when no rule
  /// matches (leave the connection as the user left it).
  final String? action;

  /// Transition signature: matched rule ids + desired action.
  String get signature =>
      '${matched.map((AutomationRule r) => r.id).join(',')}|${action ?? '-'}';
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
  final String? action = matched.isEmpty
      ? null
      : matched.any((AutomationRule r) => r.action == 'disconnect')
          ? 'disconnect'
          : 'connect';
  return AutomationDecision(matched: matched, action: action);
}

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
      final String? action = decision.action;
      if (action == null || !transitioned) return decision;
      final bool wantConnected = action == 'connect';
      if (wantConnected == isConnected()) return decision;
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
      lastActionSummary = '${wantConnected ? '自动连接' : '自动断开'}（规则 $names）';
      log('info', '自动化触发：$names → ${wantConnected ? '自动连接' : '断开连接'}');
      if (wantConnected) {
        await connect();
      } else {
        await disconnect();
      }
      return decision;
    } finally {
      _checking = false;
    }
  }
}
