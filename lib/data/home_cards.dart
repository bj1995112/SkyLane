/// Home-screen card library model: which cards exist, which are on
/// by default, and how a persisted selection is sanitised.
///
/// The default layout is the borrowed AirLane home form exactly as
/// before customisation existed （连接圆环+模式 / 实时流量 / 本次会话 /
/// 当前出口 / 快捷操作）; the remaining cards are opt-in from the
/// edit-mode card library. A null persisted selection means "never
/// customised" and resolves to [HomeCards.defaults]; an explicitly
/// saved empty list is honoured (the edit entry lives in the top
/// bar, so an empty home is still recoverable).
library;

abstract final class HomeCards {
  /// Power ring + 直连/规则/全局 mode segment.
  static const String connection = 'connection';

  /// Live up/down rates + sparkline.
  static const String traffic = 'traffic';

  /// Session duration / bytes / connection count.
  static const String session = 'session';

  /// Current exit stacked card + route list.
  static const String exit = 'exit';

  /// 2x2 quick actions （测速 / IP 检测 / 分享 / 设置）.
  static const String quickActions = 'quickActions';

  /// Today's traffic bucket + last-7-days mini bars.
  static const String todayTraffic = 'todayTraffic';

  // Note: the old 'scenario' home card was removed — scene/template
  // switching has a single entry on the strategy page scene card.
  // Persisted layouts containing 'scenario' are sanitised away.

  /// Current-exit latency + fastest measured nodes.
  static const String latency = 'latency';

  /// Live connection counts + top active destinations.
  static const String connections = 'connections';

  /// Network detail: exit IP / region / ISP / ASN + local link.
  static const String network = 'network';

  /// Every card in the library, in library display order.
  static const List<String> all = <String>[
    connection,
    exit,
    traffic,
    todayTraffic,
    latency,
    connections,
    session,
    network,
    quickActions,
  ];

  /// Default home layout (the pre-customisation borrowed form).
  static const List<String> defaults = <String>[
    connection,
    traffic,
    session,
    exit,
    network,
    quickActions,
  ];

  /// Resolves a persisted selection: null -> [defaults]; otherwise
  /// unknown ids (from a newer/older build) and duplicates drop out,
  /// order is preserved.
  static List<String> sanitize(List<String>? raw) {
    if (raw == null) return List<String>.of(defaults);
    final Set<String> seen = <String>{};
    return <String>[
      for (final String id in raw)
        if (all.contains(id) && seen.add(id)) id,
    ];
  }
}
