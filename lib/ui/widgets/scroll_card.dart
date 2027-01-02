import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Scroll-card （滚动卡） model + information screen + history.
///
/// This file deliberately does NOT import card_style.dart:
/// card_style.dart imports this file for the flat scroll fields
/// on `CardCustomStyle`, so the tone type here is its own
/// [ScrollInfoTone] and template code maps `CardInfoTone` onto
/// it. Everything the other layers need is in this one file:
/// settings, built-in screen palettes, the scrolling
/// [ScrollInfoScreen], the per-card history store + sheet, and
/// [ScrollCardScope] (handed down by `SkyCard` from the resolved
/// style, so every card scrolls by default and a single card's
/// slot layer can switch its own scrolling off).

/// How the information screen cycles through its lines.
enum ScrollCardMode {
  /// 逐行上滚： the window slides up one line at a time.
  vertical('上下滚动', 'Vertical'),

  /// 右往左滚： each line marquees right-to-left (short lines
  /// scroll too), one finished line hands over to the next.
  horizontal('左右滚动', 'Horizontal'),

  /// 淡入淡出： the window cross-fades to the next line.
  fade('淡入淡出', 'Fade'),

  /// 翻页： the whole visible page flips to the next page.
  flip('翻页', 'Flip');

  const ScrollCardMode(this.label, this.labelEn);

  final String label;
  final String labelEn;

  static ScrollCardMode? parse(String? name) {
    for (final ScrollCardMode value in ScrollCardMode.values) {
      if (value.name == name) return value;
    }
    return null;
  }
}

/// Where the information screen's own colours come from.
enum ScrollScreenColorMode {
  /// 跟随主题： no separate screen colours; the caller's
  /// fallback (card/theme) colours are used.
  followTheme('跟随主题', 'Follow Theme'),

  /// 内置屏色： one of [scrollScreenPalettes].
  builtin('内置屏色', 'Built-in'),

  /// 自定义： [ScrollCardSettings.screenColor] paints the
  /// screen; text colours still resolve per role.
  custom('自定义', 'Custom');

  const ScrollScreenColorMode(this.label, this.labelEn);

  final String label;
  final String labelEn;

  static ScrollScreenColorMode? parse(String? name) {
    for (final ScrollScreenColorMode value in ScrollScreenColorMode.values) {
      if (value.name == name) return value;
    }
    return null;
  }
}

/// One built-in information-screen palette （整块屏色）.
class ScrollScreenPalette {
  const ScrollScreenPalette({
    required this.id,
    required this.label,
    required this.labelEn,
    required this.background,
    required this.title,
    required this.content,
    required this.status,
  });

  final String id;
  final String label;
  final String labelEn;
  final Color background;
  final Color title;
  final Color content;
  final Color status;

  static ScrollScreenPalette? byId(String? id) {
    for (final ScrollScreenPalette palette in scrollScreenPalettes) {
      if (palette.id == id) return palette;
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is ScrollScreenPalette &&
      other.id == id &&
      other.background == background &&
      other.title == title &&
      other.content == content &&
      other.status == status;

  @override
  int get hashCode => Object.hash(id, background, title, content, status);
}

/// Built-in screen palettes. Text colours are picked to stay
/// readable on their own background.
const List<ScrollScreenPalette> scrollScreenPalettes = <ScrollScreenPalette>[
  ScrollScreenPalette(
    id: 'deepSea',
    label: '深海',
    labelEn: 'Deep Sea',
    background: Color(0xFF0B3550),
    title: Color(0xFFEDF7FF),
    content: Color(0xFFBFE0F2),
    status: Color(0xFFFFC46B),
  ),
  ScrollScreenPalette(
    id: 'inkGreen',
    label: '墨绿',
    labelEn: 'Ink Green',
    background: Color(0xFF123B2A),
    title: Color(0xFFEAF9F0),
    content: Color(0xFFBEE6CE),
    status: Color(0xFFFFD166),
  ),
  ScrollScreenPalette(
    id: 'grape',
    label: '葡萄',
    labelEn: 'Grape',
    background: Color(0xFF3B2358),
    title: Color(0xFFF3EDFF),
    content: Color(0xFFD9C8F5),
    status: Color(0xFFFFB3C7),
  ),
  ScrollScreenPalette(
    id: 'cream',
    label: '奶油',
    labelEn: 'Cream',
    background: Color(0xFFFFF3DC),
    title: Color(0xFF4A3418),
    content: Color(0xFF6E5636),
    status: Color(0xFFB3261E),
  ),
  ScrollScreenPalette(
    id: 'sunset',
    label: '落日',
    labelEn: 'Sunset',
    background: Color(0xFF7A2E14),
    title: Color(0xFFFFF1E6),
    content: Color(0xFFFFD9BE),
    status: Color(0xFFFFE066),
  ),
  ScrollScreenPalette(
    id: 'inkBlack',
    label: '墨黑',
    labelEn: 'Ink Black',
    background: Color(0xFF17181C),
    title: Color(0xFFF2F3F5),
    content: Color(0xFFC9CDD6),
    status: Color(0xFFFF8A80),
  ),
];

/// Control ids a card can hide / reorder. `extra` is the
///附加操作组 (secondary actions that would otherwise crowd the
/// bottom row); `more` itself can be hidden only by hiding
/// everything it would hold — the template decides.
abstract final class ScrollCardControls {
  static const String palette = 'palette';
  static const String expand = 'expand';
  static const String mainSwitch = 'mainSwitch';
  static const String favorite = 'favorite';
  static const String drag = 'drag';
  static const String status = 'status';
  static const String history = 'history';
  static const String primary = 'primary';
  static const String extra = 'extra';
  static const String remove = 'remove';
  static const String more = 'more';

  static const List<String> all = <String>[
    palette,
    expand,
    mainSwitch,
    favorite,
    drag,
    status,
    history,
    primary,
    extra,
    remove,
    more,
  ];
}

const Object _unset = Object();

double _clampDouble(double value, double min, double max, double fallback) {
  if (value.isNaN || value.isInfinite) return fallback;
  return value.clamp(min, max);
}

double? _clampNullable(Object? raw, double min, double max) {
  if (raw is! num) return null;
  final double value = raw.toDouble();
  if (value.isNaN || value.isInfinite) return null;
  return value.clamp(min, max);
}

Color? _colorOf(Object? raw) =>
    raw is num ? Color(raw.toInt() & 0xFFFFFFFF) : null;

List<String> _stringList(Object? raw) {
  if (raw is! List) return const <String>[];
  final List<String> out = <String>[];
  for (final Object? item in raw) {
    if (item is String && item.isNotEmpty && !out.contains(item)) {
      out.add(item);
    }
  }
  return List<String>.unmodifiable(out);
}

/// Immutable scroll-card settings with the 定版 defaults:
/// vertical scrolling on for every card, two visible lines,
/// expanded cards show everything without scrolling. A single
/// card stops scrolling by setting [scrollEnabled] false at its
/// own style layer (see `CardCustomStyle.scrollSettings`).
class ScrollCardSettings {
  const ScrollCardSettings({
    this.mode = ScrollCardMode.vertical,
    this.lines = 2,
    this.showAll = false,
    this.intervalSeconds = 3,
    this.speed = 1,
    this.scrollEnabled = true,
    this.historyEnabled = true,
    this.expandScroll = false,
    this.screenColorMode = ScrollScreenColorMode.followTheme,
    this.screenBuiltin = 'deepSea',
    this.screenColor,
    this.infoTitleColor,
    this.infoTitleSize,
    this.infoContentColor,
    this.infoContentSize,
    this.statusColor,
    this.statusSize,
    this.hiddenControls = const <String>{},
    this.controlOrder = const <String>[],
  })  : assert(lines >= 1, 'lines must be >= 1'),
        assert(intervalSeconds > 0, 'intervalSeconds must be > 0'),
        assert(speed > 0, 'speed must be > 0');

  static const ScrollCardSettings defaults = ScrollCardSettings();

  /// Default font sizes when the user has not set their own.
  static const double defaultTitleSize = 13;
  static const double defaultContentSize = 13;
  static const double defaultStatusSize = 13;

  final ScrollCardMode mode;

  /// Visible lines when collapsed (custom, >= 1). More lines =
  /// a taller card; fewer information lines than this never
  /// scroll and never leave blank rows.
  final int lines;

  /// 展示全部： every line, no scrolling, card grows to fit.
  final bool showAll;

  /// Dwell time on one step, seconds (before [speed]).
  final double intervalSeconds;

  /// Speed multiplier for dwell and transition alike.
  final double speed;

  /// Master switch, on by default for all cards. Turning it
  /// off at one card's layer stops only that card.
  final bool scrollEnabled;

  final bool historyEnabled;

  /// Expanded cards keep scrolling (default: expanded shows
  /// everything, no scrolling).
  final bool expandScroll;

  final ScrollScreenColorMode screenColorMode;

  /// Id into [scrollScreenPalettes] when [screenColorMode] is
  /// [ScrollScreenColorMode.builtin].
  final String screenBuiltin;

  /// Screen background when [screenColorMode] is
  /// [ScrollScreenColorMode.custom].
  final Color? screenColor;

  /// 信息标题 colour/size; null follows screen/theme.
  final Color? infoTitleColor;
  final double? infoTitleSize;

  /// 信息内容 colour/size; null follows screen/theme.
  final Color? infoContentColor;
  final double? infoContentSize;

  /// 状态 colour/size for non-neutral lines; null follows
  /// screen/theme (status colour is for anomalies by default —
  /// neutral lines always use the content colour).
  final Color? statusColor;
  final double? statusSize;

  /// Control ids (see [ScrollCardControls]) hidden on the card.
  final Set<String> hiddenControls;

  /// User-dragged control order (ids not listed keep their
  /// default relative order after the listed ones).
  final List<String> controlOrder;

  bool isControlHidden(String id) => hiddenControls.contains(id);

  /// Numeric fields clamped to sane ranges; unknown builtin ids
  /// fall back to the first palette at render time, not here,
  /// so a future palette id survives a round-trip.
  ScrollCardSettings sanitized() => ScrollCardSettings(
        mode: mode,
        lines: lines.clamp(1, 50),
        showAll: showAll,
        intervalSeconds: _clampDouble(intervalSeconds, 0.5, 30, 3),
        speed: _clampDouble(speed, 0.25, 4, 1),
        scrollEnabled: scrollEnabled,
        historyEnabled: historyEnabled,
        expandScroll: expandScroll,
        screenColorMode: screenColorMode,
        screenBuiltin: screenBuiltin,
        screenColor: screenColor,
        infoTitleColor: infoTitleColor,
        infoTitleSize: _clampNullable(infoTitleSize, 9, 28),
        infoContentColor: infoContentColor,
        infoContentSize: _clampNullable(infoContentSize, 9, 28),
        statusColor: statusColor,
        statusSize: _clampNullable(statusSize, 9, 28),
        hiddenControls: Set<String>.unmodifiable(
            hiddenControls.where((String id) => id.isNotEmpty)),
        controlOrder: _stringList(controlOrder),
      );

  ScrollCardSettings copyWith({
    ScrollCardMode? mode,
    int? lines,
    bool? showAll,
    double? intervalSeconds,
    double? speed,
    bool? scrollEnabled,
    bool? historyEnabled,
    bool? expandScroll,
    ScrollScreenColorMode? screenColorMode,
    String? screenBuiltin,
    Object? screenColor = _unset,
    Object? infoTitleColor = _unset,
    Object? infoTitleSize = _unset,
    Object? infoContentColor = _unset,
    Object? infoContentSize = _unset,
    Object? statusColor = _unset,
    Object? statusSize = _unset,
    Set<String>? hiddenControls,
    List<String>? controlOrder,
  }) {
    return ScrollCardSettings(
      mode: mode ?? this.mode,
      lines: lines ?? this.lines,
      showAll: showAll ?? this.showAll,
      intervalSeconds: intervalSeconds ?? this.intervalSeconds,
      speed: speed ?? this.speed,
      scrollEnabled: scrollEnabled ?? this.scrollEnabled,
      historyEnabled: historyEnabled ?? this.historyEnabled,
      expandScroll: expandScroll ?? this.expandScroll,
      screenColorMode: screenColorMode ?? this.screenColorMode,
      screenBuiltin: screenBuiltin ?? this.screenBuiltin,
      screenColor: identical(screenColor, _unset)
          ? this.screenColor
          : screenColor as Color?,
      infoTitleColor: identical(infoTitleColor, _unset)
          ? this.infoTitleColor
          : infoTitleColor as Color?,
      infoTitleSize: identical(infoTitleSize, _unset)
          ? this.infoTitleSize
          : (infoTitleSize as num?)?.toDouble(),
      infoContentColor: identical(infoContentColor, _unset)
          ? this.infoContentColor
          : infoContentColor as Color?,
      infoContentSize: identical(infoContentSize, _unset)
          ? this.infoContentSize
          : (infoContentSize as num?)?.toDouble(),
      statusColor: identical(statusColor, _unset)
          ? this.statusColor
          : statusColor as Color?,
      statusSize: identical(statusSize, _unset)
          ? this.statusSize
          : (statusSize as num?)?.toDouble(),
      hiddenControls: hiddenControls ?? this.hiddenControls,
      controlOrder: controlOrder ?? this.controlOrder,
    );
  }

  Map<String, dynamic> toJson() {
    final ScrollCardSettings s = sanitized();
    return <String, dynamic>{
      'mode': s.mode.name,
      'lines': s.lines,
      'showAll': s.showAll,
      'intervalSeconds': s.intervalSeconds,
      'speed': s.speed,
      'scrollEnabled': s.scrollEnabled,
      'historyEnabled': s.historyEnabled,
      'expandScroll': s.expandScroll,
      'screenColorMode': s.screenColorMode.name,
      'screenBuiltin': s.screenBuiltin,
      if (s.screenColor != null) 'screenColor': s.screenColor!.toARGB32(),
      if (s.infoTitleColor != null)
        'infoTitleColor': s.infoTitleColor!.toARGB32(),
      if (s.infoTitleSize != null) 'infoTitleSize': s.infoTitleSize,
      if (s.infoContentColor != null)
        'infoContentColor': s.infoContentColor!.toARGB32(),
      if (s.infoContentSize != null) 'infoContentSize': s.infoContentSize,
      if (s.statusColor != null) 'statusColor': s.statusColor!.toARGB32(),
      if (s.statusSize != null) 'statusSize': s.statusSize,
      'hiddenControls': <String>[
        for (final String id in ScrollCardControls.all)
          if (s.hiddenControls.contains(id)) id,
        for (final String id in s.hiddenControls)
          if (!ScrollCardControls.all.contains(id)) id,
      ],
      'controlOrder': s.controlOrder,
    };
  }

  factory ScrollCardSettings.fromJson(Map<String, dynamic> json) {
    bool flag(String key, bool fallback) =>
        json[key] is bool ? json[key] as bool : fallback;
    return ScrollCardSettings(
      mode: ScrollCardMode.parse(json['mode'] as String?) ??
          ScrollCardMode.vertical,
      lines: json['lines'] is num
          ? (json['lines'] as num).toInt().clamp(1, 50)
          : 2,
      showAll: flag('showAll', false),
      intervalSeconds: _clampNullable(json['intervalSeconds'], 0.5, 30) ?? 3,
      speed: _clampNullable(json['speed'], 0.25, 4) ?? 1,
      scrollEnabled: flag('scrollEnabled', true),
      historyEnabled: flag('historyEnabled', true),
      expandScroll: flag('expandScroll', false),
      screenColorMode:
          ScrollScreenColorMode.parse(json['screenColorMode'] as String?) ??
              ScrollScreenColorMode.followTheme,
      screenBuiltin: json['screenBuiltin'] is String &&
              (json['screenBuiltin'] as String).isNotEmpty
          ? json['screenBuiltin'] as String
          : 'deepSea',
      screenColor: _colorOf(json['screenColor']),
      infoTitleColor: _colorOf(json['infoTitleColor']),
      infoTitleSize: _clampNullable(json['infoTitleSize'], 9, 28),
      infoContentColor: _colorOf(json['infoContentColor']),
      infoContentSize: _clampNullable(json['infoContentSize'], 9, 28),
      statusColor: _colorOf(json['statusColor']),
      statusSize: _clampNullable(json['statusSize'], 9, 28),
      hiddenControls: _stringList(json['hiddenControls']).toSet(),
      controlOrder: _stringList(json['controlOrder']),
    ).sanitized();
  }

  @override
  bool operator ==(Object other) =>
      other is ScrollCardSettings &&
      other.mode == mode &&
      other.lines == lines &&
      other.showAll == showAll &&
      other.intervalSeconds == intervalSeconds &&
      other.speed == speed &&
      other.scrollEnabled == scrollEnabled &&
      other.historyEnabled == historyEnabled &&
      other.expandScroll == expandScroll &&
      other.screenColorMode == screenColorMode &&
      other.screenBuiltin == screenBuiltin &&
      other.screenColor == screenColor &&
      other.infoTitleColor == infoTitleColor &&
      other.infoTitleSize == infoTitleSize &&
      other.infoContentColor == infoContentColor &&
      other.infoContentSize == infoContentSize &&
      other.statusColor == statusColor &&
      other.statusSize == statusSize &&
      setEquals(other.hiddenControls, hiddenControls) &&
      listEquals(other.controlOrder, controlOrder);

  @override
  int get hashCode => Object.hashAll(<Object?>[
        mode,
        lines,
        showAll,
        intervalSeconds,
        speed,
        scrollEnabled,
        historyEnabled,
        expandScroll,
        screenColorMode,
        screenBuiltin,
        screenColor,
        infoTitleColor,
        infoTitleSize,
        infoContentColor,
        infoContentSize,
        statusColor,
        statusSize,
        Object.hashAllUnordered(hiddenControls),
        Object.hashAll(controlOrder),
      ]);
}

/// Semantic tone of one information line. Own enum (not
/// card_style's CardInfoTone) to keep the import graph acyclic;
/// templates map between the two by name.
enum ScrollInfoTone { neutral, success, warning, danger, accent }

/// One line on the information screen: bold [label] （信息标题）
/// followed by [value] （信息内容）. The first line is the
/// current selection — callers order lines so index 0 is
/// always 当前选中， and the screen resets to it whenever it
/// changes.
class ScrollInfoLine {
  const ScrollInfoLine({
    required this.label,
    required this.value,
    this.tone = ScrollInfoTone.neutral,
    this.key,
  });

  final String label;
  final String value;
  final ScrollInfoTone tone;

  /// Stable caller key (field id), not a widget key.
  final String? key;

  @override
  bool operator ==(Object other) =>
      other is ScrollInfoLine &&
      other.label == label &&
      other.value == value &&
      other.tone == tone &&
      other.key == key;

  @override
  int get hashCode => Object.hash(label, value, tone, key);
}

/// History categories （只记真变化）: member changes, current
/// switch, speed tests, chain changes.
abstract final class ScrollHistoryCategory {
  static const String memberChange = 'memberChange';
  static const String currentSwitch = 'currentSwitch';
  static const String speedTest = 'speedTest';
  static const String chainChange = 'chainChange';

  static String label(String category, {bool english = false}) =>
      switch (category) {
        memberChange => english ? 'Members' : '成员变化',
        currentSwitch => english ? 'Current' : '当前切换',
        speedTest => english ? 'Speed' : '测速',
        chainChange => english ? 'Chain' : '链变化',
        _ => category,
      };
}

/// One history entry. Tap handling is deliberately not in the
/// model — the sheet takes an `onTapEntry` callback.
class ScrollCardHistoryEntry {
  const ScrollCardHistoryEntry({
    required this.id,
    required this.category,
    required this.text,
    required this.time,
  });

  final String id;
  final String category;
  final String text;
  final DateTime time;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'category': category,
        'text': text,
        'time': time.toIso8601String(),
      };

  static ScrollCardHistoryEntry? fromJson(Map<String, dynamic> json) {
    final Object? id = json['id'];
    final Object? category = json['category'];
    final Object? text = json['text'];
    final DateTime? time = DateTime.tryParse('${json['time']}');
    if (id is! String ||
        category is! String ||
        text is! String ||
        time == null) {
      return null;
    }
    return ScrollCardHistoryEntry(
        id: id, category: category, text: text, time: time);
  }

  @override
  bool operator ==(Object other) =>
      other is ScrollCardHistoryEntry &&
      other.id == id &&
      other.category == category &&
      other.text == text &&
      other.time == time;

  @override
  int get hashCode => Object.hash(id, category, text, time);
}

/// In-memory per-card history: newest first, at most
/// [maxEntries] per card key. Persistence is the caller's job
/// through [onPersist] (fired with the card key and its full
/// entry list after every change) plus [exportJson] /
/// [importJson] for storage round-trips.
class ScrollCardHistoryStore extends ChangeNotifier {
  ScrollCardHistoryStore({this.onPersist, this.maxEntries = 50});

  static const int defaultMaxEntries = 50;

  final void Function(String key, List<ScrollCardHistoryEntry> entries)?
      onPersist;
  final int maxEntries;

  final Map<String, List<ScrollCardHistoryEntry>> _byKey =
      <String, List<ScrollCardHistoryEntry>>{};

  List<ScrollCardHistoryEntry> entriesFor(String key) =>
      List<ScrollCardHistoryEntry>.unmodifiable(
          _byKey[key] ?? const <ScrollCardHistoryEntry>[]);

  bool hasHistory(String key) => (_byKey[key]?.isNotEmpty) ?? false;

  /// Records a real change. A repeat of the newest entry (same
  /// category + text) is not a change and is dropped, so
  /// rebuilds / re-measurements of the same state never spam
  /// the history. Returns true when the entry was kept.
  bool add(String key, ScrollCardHistoryEntry entry) {
    final List<ScrollCardHistoryEntry> list =
        _byKey.putIfAbsent(key, () => <ScrollCardHistoryEntry>[]);
    if (list.isNotEmpty &&
        list.first.category == entry.category &&
        list.first.text == entry.text) {
      return false;
    }
    list.insert(0, entry);
    if (list.length > maxEntries) {
      list.removeRange(maxEntries, list.length);
    }
    _changed(key);
    return true;
  }

  /// Convenience for callers that only have category + text;
  /// the id is derived from the timestamp.
  bool record(String key, String category, String text, {DateTime? time}) {
    final DateTime at = time ?? DateTime.now();
    return add(
      key,
      ScrollCardHistoryEntry(
        id: '${at.microsecondsSinceEpoch}',
        category: category,
        text: text,
        time: at,
      ),
    );
  }

  void clear(String key) {
    if (_byKey.remove(key) == null) return;
    _changed(key);
  }

  void clearAll() {
    if (_byKey.isEmpty) return;
    final List<String> keys = _byKey.keys.toList();
    _byKey.clear();
    for (final String key in keys) {
      onPersist?.call(key, const <ScrollCardHistoryEntry>[]);
    }
    notifyListeners();
  }

  /// Replaces one card's entries (restore path); newest first
  /// is the caller's order, capped at [maxEntries].
  void restore(String key, List<ScrollCardHistoryEntry> entries) {
    if (entries.isEmpty) {
      _byKey.remove(key);
    } else {
      _byKey[key] = entries.take(maxEntries).toList();
    }
    _changed(key);
  }

  Map<String, dynamic> exportJson() => <String, dynamic>{
        for (final MapEntry<String, List<ScrollCardHistoryEntry>> e
            in _byKey.entries)
          e.key: <Map<String, dynamic>>[
            for (final ScrollCardHistoryEntry entry in e.value) entry.toJson(),
          ],
      };

  void importJson(Map<String, dynamic> json) {
    _byKey.clear();
    json.forEach((String key, dynamic raw) {
      if (raw is! List) return;
      final List<ScrollCardHistoryEntry> entries = <ScrollCardHistoryEntry>[
        for (final Object? item in raw)
          if (item is Map &&
              ScrollCardHistoryEntry.fromJson(item.cast<String, dynamic>()) !=
                  null)
            ScrollCardHistoryEntry.fromJson(item.cast<String, dynamic>())!,
      ];
      if (entries.isNotEmpty) {
        _byKey[key] = entries.take(maxEntries).toList();
      }
    });
    notifyListeners();
  }

  void _changed(String key) {
    onPersist?.call(key, entriesFor(key));
    notifyListeners();
  }
}

String _historyTimeLabel(DateTime time, DateTime now) {
  String two(int value) => value.toString().padLeft(2, '0');
  final String clock =
      '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  final bool sameDay =
      time.year == now.year && time.month == now.month && time.day == now.day;
  return sameDay ? clock : '${time.month}-${time.day} $clock';
}

/// Bottom sheet listing one card's history, newest first.
/// Entries are tappable when [onTapEntry] is given (the sheet
/// closes first, then the callback runs); [onClear] empties
/// the list in place. Cards without history simply never open
/// this — no placeholder is rendered anywhere.
Future<void> showScrollCardHistorySheet(
  BuildContext context, {
  required List<ScrollCardHistoryEntry> entries,
  VoidCallback? onClear,
  void Function(ScrollCardHistoryEntry entry)? onTapEntry,
  String? title,
  bool english = false,
}) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (BuildContext sheetContext) {
      List<ScrollCardHistoryEntry> shown =
          List<ScrollCardHistoryEntry>.of(entries);
      return StatefulBuilder(
        builder: (BuildContext context, StateSetter setSheetState) {
          final ThemeData theme = Theme.of(context);
          final DateTime now = DateTime.now();
          return SafeArea(
            child: Column(
              key: const ValueKey<String>('scroll-history-sheet'),
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 12, 8),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          title ?? (english ? 'History' : '历史'),
                          style: theme.textTheme.titleMedium
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                      ),
                      if (shown.isNotEmpty && onClear != null)
                        // Buttons are text-only （定版：不要图标）.
                        TextButton(
                          key: const ValueKey<String>('scroll-history-clear'),
                          onPressed: () {
                            setSheetState(
                                () => shown = <ScrollCardHistoryEntry>[]);
                            onClear();
                          },
                          child: Text(english ? 'Clear' : '清空'),
                        ),
                    ],
                  ),
                ),
                if (shown.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
                    child: Text(
                      english ? 'No history yet' : '暂无历史',
                      style: theme.textTheme.bodyMedium
                          ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                  )
                else
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: shown.length,
                      itemBuilder: (BuildContext context, int index) {
                        final ScrollCardHistoryEntry entry = shown[index];
                        return ListTile(
                          key: ValueKey<String>(
                              'scroll-history-entry-${entry.id}'),
                          dense: true,
                          title: Text(entry.text),
                          subtitle: Text(
                            '${ScrollHistoryCategory.label(entry.category, english: english)} · ${_historyTimeLabel(entry.time, now)}',
                          ),
                          onTap: onTapEntry == null
                              ? null
                              : () {
                                  Navigator.of(context).pop();
                                  onTapEntry(entry);
                                },
                        );
                      },
                    ),
                  ),
                const SizedBox(height: 12),
              ],
            ),
          );
        },
      );
    },
  );
}

/// Scroll settings (and optional history wiring) handed down
/// the card subtree. `SkyCard` provides it from the resolved
/// style on every card, so templates read
/// `ScrollCardScope.of(context)` and get the layered result —
/// defaults when no layer set anything, the single card's own
/// layer when it opted out.
class ScrollCardScope extends InheritedWidget {
  const ScrollCardScope({
    super.key,
    required this.settings,
    this.historyKey,
    this.historyEntries = const <ScrollCardHistoryEntry>[],
    this.onHistoryTap,
    required super.child,
  });

  final ScrollCardSettings settings;

  /// Store key for this card's history, when it has one.
  final String? historyKey;
  final List<ScrollCardHistoryEntry> historyEntries;
  final void Function(ScrollCardHistoryEntry entry)? onHistoryTap;

  /// Settings for [context]; the 定版 defaults when no scope
  /// is present (scrolling on, vertical, two lines).
  static ScrollCardSettings of(BuildContext context) =>
      maybeOf(context)?.settings ?? ScrollCardSettings.defaults;

  static ScrollCardScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ScrollCardScope>();

  @override
  bool updateShouldNotify(ScrollCardScope oldWidget) =>
      settings != oldWidget.settings ||
      historyKey != oldWidget.historyKey ||
      !listEquals(historyEntries, oldWidget.historyEntries) ||
      onHistoryTap != oldWidget.onHistoryTap;
}

/// Resolved paint values for one screen build.
class _ScreenColors {
  const _ScreenColors({
    required this.background,
    required this.title,
    required this.content,
    required this.status,
  });

  final Color background;
  final Color title;
  final Color content;

  /// Explicit/palette/fallback status colour, when one exists.
  final Color? status;
}

/// The middle zone of a scroll card: an information
/// screen cycling [lines] in the configured mode.
///
/// Long lines wrap in full in every mode (never ellipsis /
/// cropped), but the screen height is FIXED at the configured
/// visible rows × one row height: scrolling advances one
/// *visual* (wrapped) row at a time, so a long line's
/// continuation rows scroll into the screen instead of
/// stretching it — the screen never jumps between two and
/// three rows tall. Only 展示全部 / expanded-all grow to fit
/// everything; content shorter than the visible rows renders
/// statically with no blank rows.
/// Holding a finger on the screen pauses it; scrolling the card
/// off-screen stops both the dwell timer and any running
/// transition, and coming back resumes; system reduced motion,
/// [paused] (editing / dragging) and `scrollEnabled: false`
/// all render the first window statically.
class ScrollInfoScreen extends StatefulWidget {
  const ScrollInfoScreen({
    super.key,
    required this.lines,
    this.settings = ScrollCardSettings.defaults,
    this.expanded = false,
    this.paused = false,
    this.fallbackBackground,
    this.fallbackTitleColor,
    this.fallbackContentColor,
    this.fallbackStatusColor,
  });

  final List<ScrollInfoLine> lines;
  final ScrollCardSettings settings;

  /// Expanded card: all lines, no scrolling, unless
  /// [ScrollCardSettings.expandScroll] is on.
  final bool expanded;

  /// External pause (editing / dragging the card).
  final bool paused;

  /// 跟随主题 colours supplied by the card (its resolved spec);
  /// theme colours are used when these are null.
  final Color? fallbackBackground;
  final Color? fallbackTitleColor;
  final Color? fallbackContentColor;
  final Color? fallbackStatusColor;

  @override
  State<ScrollInfoScreen> createState() => _ScrollInfoScreenState();
}

class _ScrollInfoScreenState extends State<ScrollInfoScreen>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  Timer? _timer;

  /// Window start: a *visual* (wrapped) row offset for
  /// vertical / fade / flip, an information-line index for
  /// horizontal (which marquees whole lines).
  int _index = 0;

  /// Window start before the running transition.
  int _fromIndex = 0;

  /// Total wrapped visual rows of all lines at the last laid
  /// out width; seeded with the line count until first layout
  /// measures the real wraps.
  int _totalVisualRows = 0;
  bool _transitioning = false;
  bool _held = false;

  /// On-screen visibility, self-checked against the viewport;
  /// starts optimistic and is corrected after first layout.
  bool _visible = true;
  bool _reduceMotion = false;
  bool _tickerEnabled = true;
  ScrollPosition? _scrollPosition;
  double _viewportWidth = 0;

  ScrollCardSettings get _settings => widget.settings.sanitized();
  int get _count => widget.lines.length;

  /// 展示全部 / expanded-all: every line, no scrolling.
  bool get _showAllLines {
    final ScrollCardSettings s = _settings;
    return s.showAll || (widget.expanded && !s.expandScroll);
  }

  /// Information lines shown at once (horizontal mode).
  int get _visibleCount {
    if (_count == 0) return 0;
    if (_showAllLines) return _count;
    return math.min(_settings.lines, _count);
  }

  /// Visual (wrapped) rows shown at once: the configured
  /// line count, capped by what actually exists. The screen
  /// height is always this × one row height while scrolling.
  int get _visibleVisualRows {
    final int total = _totalVisualRows > 0 ? _totalVisualRows : _count;
    return math.min(_settings.lines, total);
  }

  bool get _canScroll {
    final ScrollCardSettings s = _settings;
    if (!s.scrollEnabled || _showAllLines || _count == 0) return false;
    if (s.mode == ScrollCardMode.horizontal) {
      return _count > _visibleCount;
    }
    // Vertical / fade / flip scroll by visual row, so a card
    // whose lines fit the count but wrap past the configured
    // rows still scrolls the continuations into view.
    return _totalVisualRows > s.lines;
  }

  bool get _running =>
      _canScroll &&
      !_held &&
      !widget.paused &&
      _visible &&
      !_reduceMotion &&
      _tickerEnabled;

  @override
  void initState() {
    super.initState();
    _totalVisualRows = _count;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    _tickerEnabled = TickerMode.of(context);
    final ScrollPosition? position = Scrollable.maybeOf(context)?.position;
    if (!identical(position, _scrollPosition)) {
      _scrollPosition?.removeListener(_onScrollChanged);
      _scrollPosition = position;
      _scrollPosition?.addListener(_onScrollChanged);
    }
    _scheduleSync();
  }

  @override
  void didUpdateWidget(ScrollInfoScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 当前选中永远第一行： when the first line changes (new
    // selection / new change to announce) restart from it, so
    // it is shown first for one full round.
    final ScrollInfoLine? oldFirst =
        oldWidget.lines.isEmpty ? null : oldWidget.lines.first;
    final ScrollInfoLine? newFirst =
        widget.lines.isEmpty ? null : widget.lines.first;
    if (oldFirst != newFirst ||
        oldWidget.settings.mode != widget.settings.mode) {
      _index = 0;
      _fromIndex = 0;
      _transitioning = false;
      _controller?.stop();
      _controller?.value = 0;
      _timer?.cancel();
      _timer = null;
    }
    if (!listEquals(oldWidget.lines, widget.lines)) {
      // Re-measured at the next layout; until then the line
      // count is the floor estimate for the visual rows.
      _totalVisualRows = _count;
    }
    if (_count == 0) {
      _index = 0;
    } else if (_settings.mode == ScrollCardMode.horizontal) {
      if (_index >= _count) _index %= _count;
    } else if (_totalVisualRows > 0 && _index >= _totalVisualRows) {
      _index %= _totalVisualRows;
    }
    _scheduleSync();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _controller?.dispose();
    _scrollPosition?.removeListener(_onScrollChanged);
    super.dispose();
  }

  void _onScrollChanged() {
    // Layout has not caught up with the new scroll offset yet,
    // so the immediate check can read a stale position; the
    // post-frame recheck (after layout) is the one that
    // reliably flips visibility when the card enters/leaves.
    _checkVisibility();
    _scheduleSync();
  }

  /// Off-screen = stop timer and animation; back on-screen =
  /// resume. Checked after layout and on every scroll tick of
  /// the nearest scrollable.
  void _checkVisibility() {
    if (!mounted) return;
    final RenderObject? renderObject = context.findRenderObject();
    bool visible = true;
    if (renderObject is RenderBox &&
        renderObject.attached &&
        renderObject.hasSize &&
        renderObject.size.height > 0) {
      final Offset topLeft = renderObject.localToGlobal(Offset.zero);
      final Rect rect = topLeft & renderObject.size;
      final Size screen = MediaQuery.sizeOf(context);
      // A zero-size MediaQuery (embedded / test harness) says
      // nothing about visibility; assume visible.
      visible = screen.isEmpty || rect.overlaps(Offset.zero & screen);
    }
    if (visible != _visible) {
      _visible = visible;
      _sync();
    }
  }

  bool _syncScheduled = false;

  void _scheduleSync() {
    if (_syncScheduled) return;
    _syncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncScheduled = false;
      if (!mounted) return;
      _checkVisibility();
      _sync();
    });
  }

  /// Starts/stops dwell + transition to match [_running].
  void _sync() {
    if (!mounted) return;
    if (!_running) {
      _timer?.cancel();
      _timer = null;
      if (_controller?.isAnimating ?? false) _controller!.stop();
      return;
    }
    if (_transitioning || (_controller?.isAnimating ?? false)) {
      if (!(_controller?.isAnimating ?? false)) {
        _controller?.forward();
      }
      return;
    }
    if (_settings.mode == ScrollCardMode.horizontal) {
      _startHorizontalCycle();
      return;
    }
    _timer ??= Timer(_dwell, _beginTransition);
  }

  Duration get _dwell {
    final ScrollCardSettings s = _settings;
    return Duration(milliseconds: (s.intervalSeconds * 1000 / s.speed).round());
  }

  Duration get _transitionDuration {
    final ScrollCardSettings s = _settings;
    final double base = switch (s.mode) {
      ScrollCardMode.vertical => 550,
      ScrollCardMode.fade => 450,
      ScrollCardMode.flip => 550,
      ScrollCardMode.horizontal => 0,
    };
    final double capped = math.min(base, s.intervalSeconds * 600);
    return Duration(milliseconds: (capped / s.speed).round());
  }

  AnimationController _ensureController() {
    _controller ??= AnimationController(vsync: this)
      ..addStatusListener(_onControllerStatus);
    return _controller!;
  }

  void _onControllerStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed || !mounted) return;
    final ScrollCardSettings s = _settings;
    // Vertical / fade advance one visual row (a long line's
    // continuation is the next step), flip one page of
    // visual rows, horizontal one page of whole lines.
    final int modulus = s.mode == ScrollCardMode.horizontal
        ? _count
        : math.max(_totalVisualRows, 1);
    final int step = switch (s.mode) {
      ScrollCardMode.vertical || ScrollCardMode.fade => 1,
      ScrollCardMode.flip => _visibleVisualRows,
      ScrollCardMode.horizontal => _visibleCount,
    };
    setState(() {
      _index = (_fromIndex + step) % modulus;
      _fromIndex = _index;
      _transitioning = false;
    });
    _controller!.value = 0;
    _sync();
  }

  void _beginTransition() {
    _timer = null;
    if (!_running || _count == 0) return;
    final AnimationController controller = _ensureController();
    controller.duration = _transitionDuration;
    setState(() {
      _fromIndex = _index;
      _transitioning = true;
    });
    controller.forward(from: 0);
  }

  void _startHorizontalCycle() {
    if (_viewportWidth <= 0 || _count == 0) {
      // Width unknown until first layout; retry next frame.
      _scheduleSync();
      return;
    }
    final ScrollCardSettings s = _settings;
    final double textWidth = _maxMarqueeTextWidth();
    // ~80 logical px/s at speed 1; the interval is the minimum
    // cycle so the dwell setting still means something here.
    final double travelSeconds = (_viewportWidth + textWidth) / (80 * s.speed);
    final double cycleSeconds =
        math.max(travelSeconds, s.intervalSeconds / s.speed);
    final AnimationController controller = _ensureController();
    controller.duration = Duration(milliseconds: (cycleSeconds * 1000).round());
    setState(() {
      _fromIndex = _index;
      _transitioning = true;
    });
    controller.forward(from: 0);
  }

  double _maxMarqueeTextWidth() {
    double widest = 0;
    for (int slot = 0; slot < _visibleCount; slot++) {
      final ScrollInfoLine line = widget.lines[(_index + slot) % _count];
      final TextPainter painter = TextPainter(
        text: TextSpan(children: _lineSpans(line, _colors(context))),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      widest = math.max(widest, painter.width);
      painter.dispose();
    }
    return widest;
  }

  void _setHeld(bool held) {
    if (_held == held) return;
    _held = held;
    _sync();
  }

  _ScreenColors _colors(BuildContext context) {
    final ScrollCardSettings s = _settings;
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final ScrollScreenPalette? palette =
        s.screenColorMode == ScrollScreenColorMode.builtin
            ? (ScrollScreenPalette.byId(s.screenBuiltin) ??
                scrollScreenPalettes.first)
            : null;
    final Color background = switch (s.screenColorMode) {
      ScrollScreenColorMode.followTheme =>
        widget.fallbackBackground ?? scheme.surfaceContainerHighest,
      ScrollScreenColorMode.builtin => palette!.background,
      ScrollScreenColorMode.custom => s.screenColor ??
          widget.fallbackBackground ??
          scheme.surfaceContainerHighest,
    };
    return _ScreenColors(
      background: background,
      title: s.infoTitleColor ??
          palette?.title ??
          widget.fallbackTitleColor ??
          scheme.onSurface,
      content: s.infoContentColor ??
          palette?.content ??
          widget.fallbackContentColor ??
          scheme.onSurfaceVariant,
      status: s.statusColor ?? palette?.status ?? widget.fallbackStatusColor,
    );
  }

  Color _toneColor(ScrollInfoTone tone, _ScreenColors colors) {
    if (tone == ScrollInfoTone.neutral) return colors.content;
    // An explicit / palette / fallback status colour covers
    // every non-neutral line; with none configured, tones keep
    // their own readable defaults so success is not painted
    // like an anomaly.
    if (colors.status != null) return colors.status!;
    final bool dark = colors.background.computeLuminance() < 0.2;
    return switch (tone) {
      ScrollInfoTone.success =>
        dark ? const Color(0xFF7BD88F) : const Color(0xFF1E7B34),
      ScrollInfoTone.warning =>
        dark ? const Color(0xFFFFC46B) : const Color(0xFF9A5B00),
      ScrollInfoTone.danger =>
        dark ? const Color(0xFFFF8A80) : const Color(0xFFB3261E),
      ScrollInfoTone.accent =>
        dark ? const Color(0xFF8ECBFF) : const Color(0xFF0B5CAD),
      ScrollInfoTone.neutral => colors.content,
    };
  }

  double get _titleSize =>
      _settings.infoTitleSize ?? ScrollCardSettings.defaultTitleSize;
  double get _contentSize =>
      _settings.infoContentSize ?? ScrollCardSettings.defaultContentSize;
  double get _statusSize => _settings.statusSize ?? _contentSize;

  double get _biggestSize =>
      math.max(_titleSize, math.max(_contentSize, _statusSize));

  /// Height of one visual row. Every wrapped row of every
  /// line is exactly this tall (forced strut below), which is
  /// what makes the fixed screen height exact. Scales with
  /// the system text scaler like the glyphs do.
  double get _lineHeight =>
      (MediaQuery.textScalerOf(context).scale(_biggestSize) * 1.45)
          .ceilToDouble();

  /// Height multiplier making a [fontSize] span's line box
  /// exactly [_lineHeight], scaler included.
  double _heightFactor(double fontSize) =>
      _lineHeight / MediaQuery.textScalerOf(context).scale(fontSize);

  StrutStyle get _strut => StrutStyle(
        fontSize: _biggestSize,
        height: _heightFactor(_biggestSize),
        leading: 0,
        forceStrutHeight: true,
      );

  List<TextSpan> _lineSpans(ScrollInfoLine line, _ScreenColors colors) {
    final bool statusLine = line.tone != ScrollInfoTone.neutral;
    return <TextSpan>[
      if (line.label.isNotEmpty)
        TextSpan(
          text: line.label,
          style: TextStyle(
            fontSize: _titleSize,
            fontWeight: FontWeight.w700,
            color: colors.title,
            height: _heightFactor(_titleSize),
          ),
        ),
      if (line.label.isNotEmpty && line.value.isNotEmpty)
        const TextSpan(text: '  '),
      TextSpan(
        text: line.value,
        style: TextStyle(
          fontSize: statusLine ? _statusSize : _contentSize,
          fontWeight: FontWeight.w400,
          color: _toneColor(line.tone, colors),
          height: _heightFactor(statusLine ? _statusSize : _contentSize),
        ),
      ),
    ];
  }

  /// Wrapped visual-row count of every line at [width],
  /// measured with the same spans / strut / scaler the rows
  /// render with, so measured rows and painted rows agree.
  List<int> _visualRowsFor(_ScreenColors colors, double width) {
    if (!width.isFinite || width <= 0) {
      return List<int>.filled(_count, 1);
    }
    final double rowHeight = _lineHeight;
    return <int>[
      for (final ScrollInfoLine line in widget.lines)
        () {
          final TextPainter painter = TextPainter(
            text: TextSpan(children: _lineSpans(line, colors)),
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
            strutStyle: _strut,
          )..layout(maxWidth: width);
          final int rows = math.max(1, (painter.height / rowHeight).round());
          painter.dispose();
          return rows;
        }(),
    ];
  }

  Widget _row(int slot, int lineIndex, _ScreenColors colors) {
    final ScrollInfoLine line = widget.lines[lineIndex % _count];
    // 长行换行全文，不单行省略裁切：续行随滚动逐行
    // 进入固定高的屏内，后半截信息也要看得见。
    return ConstrainedBox(
      key: ValueKey<String>('scroll-info-line-$slot'),
      constraints: BoxConstraints(minHeight: _lineHeight),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Text.rich(
          TextSpan(children: _lineSpans(line, colors)),
          softWrap: true,
          overflow: TextOverflow.visible,
          strutStyle: _strut,
        ),
      ),
    );
  }

  /// Every line at natural wrapped height （展示全部 /
  /// expanded-all / everything fits the configured rows).
  Widget _windowAll(_ScreenColors colors) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (int slot = 0; slot < _count; slot++) _row(slot, slot, colors),
      ],
    );
  }

  /// The fixed-height window at visual-row [offset] (may be
  /// fractional mid-transition): exactly the configured rows
  /// tall, lines positioned by their wrapped rows and clipped
  /// at the screen edges, wrapping around to the first line
  /// at the end. Only lines intersecting the window are built.
  Widget _visualWindow(
      double offset, _ScreenColors colors, List<int> visualRows) {
    final int total = visualRows.fold(0, (int a, int b) => a + b);
    final int visible = math.min(_settings.lines, total);
    final double rowHeight = _lineHeight;
    double start = total == 0 ? 0 : offset % total;
    if (start < 0) start += total;
    // Line containing the first visible visual row.
    int line = 0;
    int lineStart = 0;
    while (line < _count - 1 && lineStart + visualRows[line] <= start) {
      lineStart += visualRows[line];
      line++;
    }
    final List<Widget> children = <Widget>[];
    double top = lineStart - start;
    int slot = 0;
    while (top < visible - 0.001) {
      final int rows = visualRows[line];
      children.add(Positioned(
        left: 0,
        right: 0,
        top: top * rowHeight,
        height: rows * rowHeight,
        child: _row(slot, line, colors),
      ));
      top += rows;
      line = (line + 1) % _count;
      slot++;
    }
    return SizedBox(
      height: visible * rowHeight,
      child: ClipRect(child: Stack(children: children)),
    );
  }

  Widget _horizontal(_ScreenColors colors, double width) {
    final AnimationController? controller = _controller;
    // Null phase = static (paused / reduced motion / not yet
    // started): lines sit at the left edge, readable, instead
    // of parked off the right edge at phase 0.
    Widget buildRows(double? phase) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (int slot = 0; slot < _visibleCount; slot++)
            SizedBox(
              key: ValueKey<String>('scroll-info-line-$slot'),
              height: _lineHeight,
              child: ClipRect(
                child: Stack(
                  children: <Widget>[
                    Positioned(
                      // Right edge -> left edge, short lines too.
                      left: phase == null
                          ? 0
                          : width -
                              phase * (width + _marqueeWidth(slot, colors)),
                      top: 0,
                      bottom: 0,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text.rich(
                          TextSpan(
                              children: _lineSpans(
                                  widget.lines[(_index + slot) % _count],
                                  colors)),
                          maxLines: 1,
                          softWrap: false,
                          strutStyle: _strut,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      );
    }

    if (controller == null || !_transitioning) return buildRows(null);
    return AnimatedBuilder(
      animation: controller,
      builder: (BuildContext context, Widget? child) =>
          buildRows(controller.value),
    );
  }

  double _marqueeWidth(int slot, _ScreenColors colors) {
    final ScrollInfoLine line = widget.lines[(_index + slot) % _count];
    final TextPainter painter = TextPainter(
      text: TextSpan(children: _lineSpans(line, colors)),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final double width = painter.width;
    painter.dispose();
    return width;
  }

  Widget _animatedWindow(
      _ScreenColors colors, double width, List<int> visualRows) {
    final ScrollCardSettings s = _settings;
    final int totalVisual = visualRows.fold(0, (int a, int b) => a + b);
    // 展示全部 / expanded-all, and content that fits the
    // configured rows whole, render at natural height.
    if (_showAllLines ||
        (s.mode == ScrollCardMode.horizontal
            ? _count <= _visibleCount
            : totalVisual <= s.lines)) {
      return _windowAll(colors);
    }
    if (s.mode == ScrollCardMode.horizontal) {
      return _horizontal(colors, width);
    }
    if (!width.isFinite) {
      // Unbounded width never wraps; a plain column of the
      // configured rows is the fixed window.
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (int slot = 0; slot < _visibleCount; slot++)
            _row(slot, _index + slot, colors),
        ],
      );
    }
    if (!_transitioning || _controller == null) {
      return _visualWindow(_index.toDouble(), colors, visualRows);
    }
    final AnimationController controller = _controller!;
    return AnimatedBuilder(
      animation: controller,
      builder: (BuildContext context, Widget? child) {
        final double phase = Curves.easeInOut.transform(controller.value);
        return switch (s.mode) {
          // One visual row up: a long line's continuation
          // slides in before the next line starts.
          ScrollCardMode.vertical =>
            _visualWindow(_fromIndex + phase, colors, visualRows),
          ScrollCardMode.fade => Stack(
              children: <Widget>[
                Opacity(
                    opacity: 1 - phase,
                    child: _visualWindow(
                        _fromIndex.toDouble(), colors, visualRows)),
                Opacity(
                  opacity: phase,
                  child: _visualWindow(_fromIndex + 1.0, colors, visualRows),
                ),
              ],
            ),
          ScrollCardMode.flip => _flipWindow(colors, phase, visualRows),
          ScrollCardMode.horizontal => _horizontal(colors, width),
        };
      },
    );
  }

  Widget _flipWindow(_ScreenColors colors, double phase, List<int> visualRows) {
    final bool firstHalf = phase < 0.5;
    final double angle = firstHalf ? phase * math.pi : (phase - 1) * math.pi;
    final double start = firstHalf
        ? _fromIndex.toDouble()
        : _fromIndex + _visibleVisualRows.toDouble();
    return Transform(
      alignment: Alignment.center,
      transform: Matrix4.identity()
        ..setEntry(3, 2, 0.0015)
        ..rotateX(angle),
      child: _visualWindow(start, colors, visualRows),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Re-read motion / ticker flags every build so toggling
    // them pauses/resumes without a dependency dance.
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    _tickerEnabled = TickerMode.of(context);
    _scheduleSync();

    if (_count == 0) {
      return const SizedBox(
          key: ValueKey<String>('scroll-info-screen'), height: 0);
    }
    final _ScreenColors colors = _colors(context);
    // 屏高固定为设定行数，长行续行滚入屏内不撑高。
    return Semantics(
      container: true,
      label: widget.lines
          .map((ScrollInfoLine line) =>
              line.label.isEmpty ? line.value : '${line.label} ${line.value}')
          .join('，'),
      child: Listener(
        // 按住暂停，松开继续. A passive Listener never steals
        // the card's tap / long-press-drag gestures.
        onPointerDown: (_) => _setHeld(true),
        onPointerUp: (_) => _setHeld(false),
        onPointerCancel: (_) => _setHeld(false),
        child: DecoratedBox(
          key: const ValueKey<String>('scroll-info-screen'),
          decoration: BoxDecoration(
            color: colors.background,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints constraints) {
                _viewportWidth = constraints.maxWidth;
                final List<int> visualRows =
                    _visualRowsFor(colors, constraints.maxWidth);
                _totalVisualRows = visualRows.fold(0, (int a, int b) => a + b);
                return _animatedWindow(
                    colors, constraints.maxWidth, visualRows);
              },
            ),
          ),
        ),
      ),
    );
  }
}
