/// Home-screen card library model: which cards exist, which are on
/// by default, and how a persisted selection is sanitised.
///
/// The default layout is the borrowed AirLane home form exactly as
/// before customisation existed （连接圆环+模式 / 流量与会话 /
/// 当前出口 / 网络）; the remaining cards are opt-in from the
/// edit-mode card library. A null persisted selection means "never
/// customised" and resolves to [HomeCards.defaults]; an explicitly
/// saved empty list is honoured (the edit entry lives in the top
/// bar, so an empty home is still recoverable).
library;

abstract final class HomeCards {
  /// Power ring + 直连/规则/全局 mode segment.
  static const String connection = 'connection';

  /// Merged traffic + session card: up/down rates + sparkline,
  /// duration / session bytes / connection count, then today's
  /// totals + last-7-days bars. Legacy ids merge here ([sanitize]).
  static const String trafficSession = 'trafficSession';

  /// Current exit stacked card + route list + fastest measured
  /// nodes (the old standalone 延迟 card merged in here).
  static const String exit = 'exit';

  // Removed cards (persisted ids sanitised away / merged by
  // [sanitize]): 'quickActions' and 'connections' deleted,
  // 'scenario' deleted, 'todayTraffic' merged into
  // [trafficSession], 'latency' merged into [exit].

  /// Network detail: exit IP / region / ISP / ASN + local link.
  static const String network = 'network';

  /// Every card in the library, in library display order.
  static const List<String> all = <String>[
    connection,
    exit,
    trafficSession,
    network,
  ];

  /// Default home layout (the pre-customisation borrowed form).
  static const List<String> defaults = <String>[
    connection,
    trafficSession,
    exit,
    network,
  ];

  /// Resolves a persisted selection: null -> [defaults]; otherwise
  /// unknown ids (from a newer/older build) and duplicates drop out,
  /// order is preserved. Legacy ids merge: 'traffic' / 'session' /
  /// 'todayTraffic' -> [trafficSession], 'latency' -> [exit],
  /// at whichever came first; deleted cards drop out.
  static List<String> sanitize(List<String>? raw) {
    if (raw == null) return List<String>.of(defaults);
    final Set<String> seen = <String>{};
    final List<String> result = <String>[];
    for (final String id in raw) {
      final String mapped = switch (id) {
        'traffic' || 'session' || 'todayTraffic' => trafficSession,
        'latency' => exit,
        _ => id,
      };
      if (all.contains(mapped) && seen.add(mapped)) result.add(mapped);
    }
    return result;
  }
}
