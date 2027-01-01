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

  /// Other routes: every non-default pool / rule-pinned /
  /// direct route, as its own home card below the default
  /// exit card (hidden when it has no content).
  static const String otherRoutes = 'otherRoutes';

  /// Network exit: selected pool + IPv4 / IPv6 exit & region.
  static const String network = 'network';

  /// Per-card theme slot id (single-card card-style override,
  /// home scope). Every home card — present and future — gets
  /// its own `home.<card>` slot so the style button's 主题 entry
  /// restyles exactly that card, while global / home-scope
  /// defaults stay in Settings.
  static String slotId(String cardId) => switch (cardId) {
        connection => 'home.connection',
        trafficSession => 'home.traffic',
        exit => 'home.exit',
        otherRoutes => 'home.otherRoutes',
        network => 'home.network',
        _ => 'home.$cardId',
      };

  /// Every card in the library, in library display order.
  static const List<String> all = <String>[
    connection,
    exit,
    trafficSession,
    otherRoutes,
    network,
  ];

  /// Default home layout: connection, traffic, default exit,
  /// other routes (below exit, above network; hidden while
  /// empty), network.
  static const List<String> defaults = <String>[
    connection,
    trafficSession,
    exit,
    otherRoutes,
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

/// Folded-summary layout shared by every home card except
/// traffic (which keeps its four dedicated styles): [line] is
/// the wrapping summary, [tiles] shows the same real values
/// as labelled info tiles. The connection card instead uses
/// its three dedicated styles — [connectionE] 状态主行
/// (default), [connectionF] 节点主行, [connectionG] 延迟仪表
/// — replacing the generic options there; a stored generic
/// choice migrates to [connectionE]. Unknown persisted names
/// fall back to [line].
enum HomeCardCollapsedStyle {
  line,
  tiles,
  connectionE,
  connectionF,
  connectionG;

  static HomeCardCollapsedStyle fromName(Object? name) => switch (name) {
        'tiles' => tiles,
        'connectionE' => connectionE,
        'connectionF' => connectionF,
        'connectionG' => connectionG,
        _ => line,
      };

  bool get isConnectionStyle =>
      this == connectionE || this == connectionF || this == connectionG;
}

/// Expanded density shared by every home card: [standard] is
/// the shipped layout, [compact] truly tightens the card's
/// content padding and section gaps. Unknown persisted names
/// fall back to [standard].
enum HomeCardExpandedStyle {
  standard,
  compact;

  static HomeCardExpandedStyle fromName(Object? name) =>
      name == 'compact' ? compact : standard;

  bool get isCompact => this == compact;

  /// Section-gap multiplier applied to the card's own gaps.
  double get gapFactor => isCompact ? 0.5 : 1.0;
}

/// Sanitises a persisted per-card style map: only known home
/// card ids with a recognised style name survive, and entries
/// equal to the default are dropped (absence = default), so a
/// corrupt / future-build document can never invent a card or
/// a style. [validNames] is the owning enum's value names and
/// [defaultName] its default.
Map<String, String> sanitizeHomeCardStyles(
  Map<String, String>? raw, {
  required Set<String> validNames,
  required String defaultName,
}) {
  if (raw == null) return <String, String>{};
  return <String, String>{
    for (final MapEntry<String, String> entry in raw.entries)
      if (HomeCards.all.contains(entry.key) &&
          validNames.contains(entry.value) &&
          entry.value != defaultName)
        entry.key: entry.value,
  };
}
