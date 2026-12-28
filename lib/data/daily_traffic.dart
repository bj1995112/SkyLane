/// Per-day traffic totals, persisted with the engine state.
///
/// The kernel reports cumulative session counters; the engine adds
/// each positive delta to today's bucket (local calendar day), so
/// the insights page can chart real 7/30-day bars. Buckets older
/// than [dailyTrafficRetentionDays] are pruned on load and on write.
library;

/// How many days of history are kept (covers the 30-day chart with
/// headroom; one small JSON entry per day).
const int dailyTrafficRetentionDays = 90;

class DailyTraffic {
  DailyTraffic({
    required this.day,
    this.uplinkBytes = 0,
    this.downlinkBytes = 0,
  });

  /// Local calendar day, `yyyy-MM-dd`.
  final String day;
  int uplinkBytes;
  int downlinkBytes;

  int get totalBytes => uplinkBytes + downlinkBytes;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'uplinkBytes': uplinkBytes,
        'downlinkBytes': downlinkBytes,
      };

  factory DailyTraffic.fromJson(String day, Map<String, dynamic> json) =>
      DailyTraffic(
        day: day,
        uplinkBytes: (json['uplinkBytes'] as num?)?.toInt() ?? 0,
        downlinkBytes: (json['downlinkBytes'] as num?)?.toInt() ?? 0,
      );
}

/// `yyyy-MM-dd` for [at] in local time.
String trafficDayKey(DateTime at) => '${at.year.toString().padLeft(4, '0')}-'
    '${at.month.toString().padLeft(2, '0')}-'
    '${at.day.toString().padLeft(2, '0')}';

/// The last [days] calendar days ending today (oldest first),
/// zero-filled for days with no recorded traffic so charts always
/// get exactly [days] bars.
List<DailyTraffic> dailyTrafficSeries(
  Map<String, DailyTraffic> byDay,
  int days, {
  DateTime? now,
}) {
  final DateTime today = now ?? DateTime.now();
  final DateTime start = DateTime(today.year, today.month, today.day)
      .subtract(Duration(days: days - 1));
  return List<DailyTraffic>.generate(days, (int i) {
    final String key = trafficDayKey(start.add(Duration(days: i)));
    return byDay[key] ?? DailyTraffic(day: key);
  });
}

/// Drops buckets older than the retention window (relative to
/// [now]). Mutates and returns [byDay] for chaining.
Map<String, DailyTraffic> pruneDailyTraffic(
  Map<String, DailyTraffic> byDay, {
  DateTime? now,
}) {
  final DateTime today = now ?? DateTime.now();
  final String cutoff = trafficDayKey(
    DateTime(today.year, today.month, today.day)
        .subtract(const Duration(days: dailyTrafficRetentionDays - 1)),
  );
  // yyyy-MM-dd sorts lexicographically.
  byDay.removeWhere((String day, _) => day.compareTo(cutoff) < 0);
  return byDay;
}

/// Parses the persisted `dailyTraffic` map; tolerant of shape
/// drift (non-map entries are skipped).
Map<String, DailyTraffic> dailyTrafficFromJson(Object? raw) {
  if (raw is! Map) return <String, DailyTraffic>{};
  final Map<String, DailyTraffic> result = <String, DailyTraffic>{};
  raw.forEach((Object? key, Object? value) {
    if (key is String && value is Map) {
      result[key] = DailyTraffic.fromJson(
        key,
        value.map((k, v) => MapEntry<String, dynamic>(k.toString(), v)),
      );
    }
  });
  return result;
}
