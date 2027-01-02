import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import '../../core/models.dart' as core;
import 'card_system.dart';
import 'common_widgets.dart';
import 'exit_node_tile.dart';
import 'manual_failover_switch.dart';
import 'proxy_card_standard.dart';

/// Short mode label for pool card headers everywhere （代理 /
/// 策略 / 首页同一套）: 自动 / 智能 / 手动 / 故障转移 / 负载均衡.
/// (The long poolModeLabelOf 自动最优… stays for stored group
/// mode strings; headers show the short form.)
String poolModeShortLabel(core.SelectorType type) => switch (type) {
      core.SelectorType.auto => '自动',
      core.SelectorType.smart => '智能',
      core.SelectorType.manual => '手动',
      core.SelectorType.failover => '故障转移',
      core.SelectorType.loadBalance => '负载均衡',
    };

/// Pool-card badge wording (simple group model): the pool IS
/// the group — members + mode + pin live on the pool and a rule
/// only binds a poolId — so the badge is the bare pool mode
/// （自动 / 智能 / 手动…), with no 默认· prefix implying a second,
/// per-rule mode layer.
String poolModeBadgeLabel(BuildContext context, core.SelectorType type) =>
    context.pick(
      poolModeShortLabel(type),
      switch (type) {
        core.SelectorType.auto => 'Auto',
        core.SelectorType.smart => 'Smart',
        core.SelectorType.manual => 'Manual',
        core.SelectorType.failover => 'Failover',
        core.SelectorType.loadBalance => 'Load Balance',
      },
    );

/// One attribute badge on a card's fixed attribute row.
/// Order: 兜底 → 处置 → 属性 → 模式. Always directly under
/// the card name, folded or expanded.
enum AttributeKind { role, disposition, ownership, mode, other }

class CardBadge {
  const CardBadge(this.label, this.color, {this.kind = AttributeKind.other});
  final String label;
  final Color color;
  final AttributeKind kind;
}

/// Fixed attribute row under a card name; wraps on narrow
/// screens instead of squeezing the name.
class AttributeBadgeRow extends StatelessWidget {
  const AttributeBadgeRow({super.key, required this.badges});
  final List<CardBadge> badges;
  @override
  Widget build(BuildContext context) {
    if (badges.isEmpty) return const SizedBox.shrink();
    // 属性顺序定版：角色 → 处置 → 归属 → 模式 → 其他，
    // 同类保持调用方顺序。
    final List<(int, CardBadge)> indexed = <(int, CardBadge)>[
      for (int i = 0; i < badges.length; i++) (i, badges[i]),
    ]..sort(((int, CardBadge) a, (int, CardBadge) b) {
        final int c = a.$2.kind.index.compareTo(b.$2.kind.index);
        return c != 0 ? c : a.$1.compareTo(b.$1);
      });
    return Wrap(
      spacing: AppSpacing.s6,
      runSpacing: AppSpacing.xs,
      children: <Widget>[
        for (final (int, CardBadge) e in indexed)
          TagChip(label: e.$2.label, color: e.$2.color),
      ],
    );
  }
}

/// Segments of a `·`-joined detail line, trimmed, empties
/// dropped. Summary fields take exactly one segment (one
/// fact per field); the rest are expanded-信息 detail.
List<String> poolDetailSegments(String line) => <String>[
      for (final String part in line.split(' · '))
        if (part.trim().isNotEmpty) part.trim(),
    ];

/// Folded 成员 value: the member count only (`45节点`).
/// 健康 / 已排除 are separate facts and live in expanded
/// 信息 ([poolMemberDetailSegments]), never packed into
/// the summary field behind a `·`.
String poolMemberSummaryValue(String metaLine) {
  final List<String> segments = poolDetailSegments(metaLine);
  return segments.isEmpty ? '—' : segments.first;
}

/// Expanded-信息 member detail: every meta segment after
/// the count （健康 N / 已排除 N / 不建池）, one per line.
List<String> poolMemberDetailSegments(String metaLine) =>
    poolDetailSegments(metaLine).skip(1).toList();

/// Folded 测速 value: one head fact only — the probe moment
/// (`08:00 已测`), 测速中， or the standing state （等待首次
/// 测速 / 手动固定 / 不定期测速 / 不测速）. 下次 / 全部失败 /
/// 故障才换 and any switch note the caller prepended are
/// separate facts for expanded 信息
/// ([poolTimingDetailSegments]); the summary never joins
/// them behind a `·`.
String poolTimingSummaryHead(String timingLine) {
  final List<String> segments = poolDetailSegments(timingLine);
  if (segments.isEmpty) return '未测速';
  bool has(String needle) => segments.any((String s) => s.contains(needle));
  String pick(bool Function(String) test) =>
      segments.firstWhere(test, orElse: () => segments.first);
  if (has('测速中')) return pick((String s) => s.contains('测速中'));
  if (has('已测')) return pick((String s) => s.contains('已测'));
  if (has('不定期测速')) return pick((String s) => s.contains('不定期测速'));
  if (has('首次测速')) return pick((String s) => s.contains('首次测速'));
  if (has('手动固定')) return pick((String s) => s.contains('手动固定'));
  if (has('不测速')) return pick((String s) => s.contains('不测速'));
  if (has('not probed')) return pick((String s) => s.contains('not probed'));
  return segments.first;
}

/// Expanded-信息 timing detail: every timing segment except
/// the summary head （下次 HH:MM / 全部失败 / 故障才换 /
/// 切换时刻…), in original order, one per line.
List<String> poolTimingDetailSegments(String timingLine) {
  final List<String> segments = poolDetailSegments(timingLine);
  if (segments.length < 2) return const <String>[];
  final String head = poolTimingSummaryHead(timingLine);
  final List<String> rest = <String>[...segments]..remove(head);
  return rest;
}

/// Expanded 信息 notes for a pool/single card under the
/// standard template: the attribute badges （兜底 / 专属·
/// 共用 / 模式 / 单一） live on the template's attribute
/// row under the title (folded and expanded), and the
/// summary states 当前 / 成员节点数 / 测速一头 (one fact
/// per field), so 信息 carries the full detail neither
/// repeats — 健康 / 已排除， the timing remainder （下次 /
/// 全部失败 / 故障才换）, the current latency and the
/// detail line （规则生成来源 / 当前依据 / guidance).
/// An honest empty line replaces a silently blank section.
class PoolCardAttributeBadges extends StatelessWidget {
  const PoolCardAttributeBadges({
    super.key,
    required this.fields,
    this.showTiming = true,
    this.showLatency = false,
  });

  final PoolCardFields fields;

  /// True when no summary above carries the timing head, so
  /// 信息 states the whole timing line. False when the
  /// summary already carries the head: 信息 then states
  /// only the remainder （下次 / 全部失败…), never the head
  /// a second time.
  final bool showTiming;

  /// True on pool cards: the folded summary carries
  /// 成员 / 测速 / 当前， so the current node's latency
  /// lives here in expanded 信息 instead of the summary.
  final bool showLatency;

  @override
  Widget build(BuildContext context) {
    final String latency = fields.latencyText.trim();
    final List<String> notes = <String>[
      ...poolMemberDetailSegments(fields.metaLine),
      if (showTiming && fields.timingLine.isNotEmpty)
        '测速 ${fields.timingLine}'
      else
        for (final String segment
            in poolTimingDetailSegments(fields.timingLine))
          '测速 $segment',
      if (showLatency && latency.isNotEmpty && latency != '无' && latency != '—')
        '当前延迟 $latency',
      if (fields.detailLine.isNotEmpty) fields.detailLine,
    ];
    if (notes.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        for (final String note in notes) ...<Widget>[
          if (note != notes.first) const SizedBox(height: AppSpacing.xs),
          Text(note, style: AppText.of(context).caption()),
        ],
      ],
    );
  }
}

/// Whether [pool] is one rule's exclusive pool （专属池） rather
/// than a template pool （预置 / 手动建的模板池）.
bool poolIsRuleExclusivePool(core.ExitPool pool) =>
    pool.generatedByRule || pool.originRuleId != null;

/// Short scope label for a pool card: 规则专属池 for a rule's
/// own cloned pool, 预置模板池 for a built-in template,
/// 规则模板池 for a manually created one. The label is the
/// template-vs-exclusive distinction wherever both kinds
/// appear; a preset template that left the live list is a
/// clone source only and does not show on home.
String poolScopeLabel(BuildContext context, core.ExitPool pool) {
  if (poolIsRuleExclusivePool(pool)) {
    return context.pick('专属', 'Dedicated');
  }
  return context.pick('共用', 'Shared');
}

/// What editing this pool actually affects, stated on the
/// pool card / editor so the template-vs-exclusive split is
/// never a guess: a template pool only feeds the fallback
/// exit and future rule clones — rules that already cloned
/// it keep their own exclusive pool untouched; an exclusive
/// pool affects only its owning rule.
String poolScopeNote(BuildContext context, core.ExitPool pool) {
  if (poolIsRuleExclusivePool(pool)) {
    return context.pick(
        '专属出口：只影响对应规则。', 'Dedicated exit: affects only its rule.');
  }
  return context.pick('共用出口：改这里，共用它的规则一起变。',
      'Shared exit: changes apply to every rule using it.');
}

Color poolModeColor(BuildContext context, core.SelectorType type) =>
    switch (type) {
      core.SelectorType.manual => AppColors.neutral,
      core.SelectorType.smart => AppColors.accentViolet,
      core.SelectorType.failover => context.palette.warning,
      core.SelectorType.loadBalance => AppColors.accentBlue,
      core.SelectorType.auto => context.palette.accentCyan,
    };

/// One interval wording everywhere: 450s is 七分三十秒 in
/// settings, on the home card and in the pool panel alike
/// (never 7.5 分钟 in one place and 7 分 30 秒 in another).
String poolIntervalLabel(BuildContext context, Duration interval) {
  final int seconds = interval.inSeconds;
  if (seconds < 60) return '$seconds ${context.pick('秒', 's')}';
  if (seconds % 3600 == 0) {
    return '${seconds ~/ 3600} ${context.pick('小时', 'h')}';
  }
  if (seconds % 60 == 0) {
    return '${seconds ~/ 60} ${context.pick('分钟', 'min')}';
  }
  return '${seconds ~/ 60} ${context.pick('分', 'm')} '
      '${seconds % 60} ${context.pick('秒', 's')}';
}

/// The one mode explanation, shared by 首页出口卡 / 池展开面板 /
/// 设置测速规则： interval + tolerance are read back from
/// settings by the caller (engine.poolProbeTiming), so changing
/// 设置 updates every surface with no second copy. Wording is
/// the honest urltest caliber for all four automatic modes.
String poolModeNote(
  BuildContext context, {
  required core.SelectorType type,
  required Duration interval,
  required int toleranceMs,
  required bool manualFailoverEnabled,
}) {
  final String every = poolIntervalLabel(context, interval);
  return switch (type) {
    core.SelectorType.auto => '自动：每 $every 测速选最快，延迟差超过 ${toleranceMs}ms 才换。',
    core.SelectorType.smart => '智能：每 $every 测速选延迟最低，延迟差超过 ${toleranceMs}ms 才换'
        '（内核不做评分，评分只用于界面预计）。',
    core.SelectorType.manual => manualModeNote(
        context,
        failoverEnabled: manualFailoverEnabled,
      ),
    core.SelectorType.failover => '故障转移：每 $every 以 urltest 选当前最优，容差 0，'
        '失效时快速切换（非按顺序转移）。',
    core.SelectorType.loadBalance => '负载均衡：每 $every 以 urltest 选延迟最低，'
        '延迟差超过 ${toleranceMs}ms 才换；内核不分摊连接。',
  };
}

/// One probe-timing wording for every pool surface （代理 /
/// 策略 / 首页）, driven by ONE ledger snapshot
/// (engine.poolProbeTiming: lastProbeAt / nextProbeAt /
/// lastAttemptAt). The UI never recomputes a due time from an
/// interval of its own — [nextProbeAt] is the ledger's word,
/// and [now] (injectable for tests) only compares against it:
///
///  * not due yet (nextProbeAt after now): `HH:MM 已测 · 下次
///    HH:MM` — never 测速已到期 before the ledger says due;
///  * truly due: `待测速` (connected, the scheduler补测s it) or
///    `连接后测速` — it does not sit on 已到期 forever;
///  * a whole round that measured nothing still counts as an
///    attempt: `已测 · 全部失败 · 下次重试 HH:MM`, and once that
///    retry time passes, `待重试`;
///  * [probing] (a sweep of this pool is running) wins over
///    every due wording: `测速中`.
String poolTimingLine({
  required DateTime? lastProbeAt,
  required DateTime? nextProbeAt,
  DateTime? lastAttemptAt,
  bool lastAttemptAllFailed = false,
  required bool connected,
  bool manual = false,
  bool chain = false,
  bool manualFailoverEnabled = true,
  bool compact = false,
  bool probing = false,
  DateTime? now,
}) {
  if (chain) return '按跳顺序拨号 · 不定期测速';
  if (manual) {
    return manualFailoverEnabled ? '手动固定 · 故障才换' : '手动固定 · 故障不换';
  }
  String clock(DateTime at) =>
      '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
  final bool attemptIsLatest = lastAttemptAllFailed &&
      lastAttemptAt != null &&
      (lastProbeAt == null || lastAttemptAt.isAfter(lastProbeAt));
  final DateTime? shown = attemptIsLatest ? lastAttemptAt : lastProbeAt;
  if (probing) {
    return shown == null
        ? '测速中'
        : '${clock(shown)} ${compact ? '已测' : '已测速'} · 测速中';
  }
  if (shown == null) return connected ? '等待首次测速' : '连接后首次测速';
  final DateTime at = now ?? DateTime.now();
  final String next;
  if (nextProbeAt == null) {
    next = '';
  } else if (nextProbeAt.isAfter(at)) {
    next = attemptIsLatest
        ? ' · 下次重试 ${clock(nextProbeAt)}'
        : ' · ${compact ? '下次' : '下次测速'} ${clock(nextProbeAt)}';
  } else if (attemptIsLatest) {
    next = connected ? ' · 待重试' : ' · 连接后重试';
  } else {
    next = connected ? ' · 待测速' : ' · 连接后测速';
  }
  return '${clock(shown)} ${compact ? '已测' : '已测速'}'
      '${attemptIsLatest ? ' · 全部失败' : ''}$next';
}

/// Pool-card current-node label, normalised in this one place
/// for every surface （代理 / 策略 / 首页）:
///
///  * the scope is always spelled out — a bare `当前 X` reads
///    as the global/default exit, so it becomes `本池当前 X`
///    (this pool's current node only; the default exit is
///    named as such on the home card). Labels already carrying
///    `本池当前` and chain-hop labels pass through;
///  * a leading flag emoji is removed from the node name when
///    the region badge already shows that flag:
///    `当前 🇯🇵 日本高速02…` reads `本池当前 日本高速02…`, and
///    a chain label loses only its first hop's flag (later
///    hops keep theirs — the badge does not show them).
///    Without a flag badge (no/invalid region code) the emoji
///    stays, since it is then the only region cue.
String _currentLabelForDisplay(String label, String regionCode) {
  String prefix = '';
  String rest = label;
  if (rest.startsWith('本池当前')) {
    prefix = '本池当前 ';
    rest = rest.substring(4).trimLeft();
  } else if (rest.startsWith('当前')) {
    prefix = '本池当前 ';
    rest = rest.substring(2).trimLeft();
  } else {
    final RegExpMatch? match =
        RegExp(r'^Current[:：]?\s+', caseSensitive: false).firstMatch(rest);
    if (match != null) {
      prefix = 'Pool: ';
      rest = rest.substring(match.end);
    }
  }
  final String name = rest.trimLeft();
  if (RegionBadge.flagOf(regionCode) == null) {
    return prefix.isEmpty ? label : '$prefix$name';
  }
  final String stripped = _stripLeadingFlag(name).trimLeft();
  // A name that is only a flag keeps its (scope-prefixed)
  // label rather than collapsing to a bare 本池当前.
  if (stripped.isEmpty) return prefix.isEmpty ? label : '$prefix$name';
  return '$prefix$stripped';
}

/// [text] without a flag emoji at its very start: a regional
/// indicator pair (🇯🇵), or a subdivision flag (black flag +
/// tag sequence, e.g. England). Anything else is untouched.
String _stripLeadingFlag(String text) {
  final List<int> runes = text.runes.toList();
  bool isRegionalIndicator(int rune) => rune >= 0x1F1E6 && rune <= 0x1F1FF;
  if (runes.length >= 2 &&
      isRegionalIndicator(runes[0]) &&
      isRegionalIndicator(runes[1])) {
    int drop = 2;
    if (runes.length > drop && runes[drop] == 0xFE0F) drop++;
    return String.fromCharCodes(runes.skip(drop));
  }
  if (runes.isNotEmpty && runes[0] == 0x1F3F4) {
    int drop = 1;
    while (drop < runes.length &&
        runes[drop] >= 0xE0020 &&
        runes[drop] <= 0xE007E) {
      drop++;
    }
    if (drop > 1 && drop < runes.length && runes[drop] == 0xE007F) {
      return String.fromCharCodes(runes.skip(drop + 1));
    }
  }
  return text;
}

/// The one field set every exit card shows, wherever it
/// lives （首页默认出口 / 首页其他路线 / 代理 → 出口）: pool
/// name, mode badge, scope badge （专属 / 共用）, 本池当前 node,
/// member · health meta and probe timing, latency. Callers
/// only supply the live values; wording, order and caliber
/// are decided here once, so the home card and the exit-page
/// card for the same pool can never drift into two field
/// sets. The pool name is part of the field set itself —
/// never a card-style field the user can uncheck, and an
/// empty stored name falls back to 出口池 instead of leaving
/// a nameless card.
class PoolCardFields {
  const PoolCardFields({
    required this.name,
    required this.modeLabel,
    required this.modeColor,
    required this.currentLabel,
    required this.metaLine,
    this.detailLine = '',
    required this.timingLine,
    required this.regionCode,
    required this.latencyText,
    required this.latencyColor,
    this.extraBadge,
    this.badges = const <CardBadge>[],
  });

  /// Fields for one stored pool. Attribute facts derive
  /// here from [profile] — 兜底 / 共用·N条 badges, 专属
  /// origin rule — never assembled per page.
  /// [currentDetailParts] carries only current-node facts.
  /// [currentName] is the bare current node (or
  /// 直连 / 拦截 / 无） and gains the 本池当前 scope prefix
  /// here; a chain passes its hop list with [chainLabel] and
  /// keeps it verbatim.
  factory PoolCardFields.forPool(
    BuildContext context, {
    required core.ExitPool pool,
    required String currentName,
    bool chainLabel = false,
    required int memberCount,
    required int healthyCount,
    int excludedCount = 0,
    core.RoutingProfile? profile,
    List<String> currentDetailParts = const <String>[],
    String? currentBasisLabel,
    required String timingLine,
    required String regionCode,
    required String latencyText,
    required Color latencyColor,
  }) {
    final bool fallback = profile?.isDefaultExitPool(pool.id) ?? false;
    final int sharedCount = profile?.policiesUsingPool(pool.id).length ?? 0;
    final String? originName = pool.originRuleId == null
        ? null
        : profile?.policies
            .where((core.FlowPolicy p) => p.id == pool.originRuleId)
            .firstOrNull
            ?.name;
    final String modeLabel =
        pool.isChain ? '代理链' : poolModeBadgeLabel(context, pool.selectorType);
    final Color modeColor = pool.isChain
        ? AppColors.accentViolet
        : poolModeColor(context, pool.selectorType);
    final bool unused = profile?.isUnusedPool(pool) ?? false;
    // 状态只说一次：未被使用已在属性行徽标里，测速字段只留
    // 后果（不测速），不再把「未被使用 · 不测速」整句重复一遍
    // （调用方传整句也在这里归一，首页/策略/代理同一口径）。
    String shownTiming = timingLine.trim();
    if (unused) {
      for (final String prefix in const <String>['未被使用 · ', 'Unused · ']) {
        if (shownTiming.startsWith(prefix)) {
          shownTiming = shownTiming.substring(prefix.length);
          break;
        }
      }
      if (shownTiming == '未被使用' || shownTiming == 'Unused') {
        shownTiming = context.pick('不测速', 'Not probed');
      }
    }
    return PoolCardFields(
      name: pool.name.trim().isEmpty
          ? context.pick('出口池', 'Exit pool')
          : pool.name,
      modeLabel: modeLabel,
      modeColor: modeColor,
      extraBadge: poolScopeLabel(context, pool),
      badges: <CardBadge>[
        if (fallback)
          CardBadge(context.pick('兜底', 'Fallback'), context.palette.warning,
              kind: AttributeKind.role),
        if (unused)
          CardBadge(context.pick('未被使用', 'Unused'), context.palette.warning),
        if (pool.isDedicatedPool)
          CardBadge(context.pick('专属', 'Dedicated'), AppColors.accentViolet,
              kind: AttributeKind.ownership)
        else
          CardBadge(
            context.pick('共用 · $sharedCount条', 'Shared · $sharedCount'),
            AppColors.neutral,
            kind: AttributeKind.ownership,
          ),
        CardBadge(modeLabel, modeColor, kind: AttributeKind.mode),
      ],
      currentLabel: chainLabel ? currentName : '本池当前 $currentName',
      // 成员 field says members only. Origin / basis /
      // guidance are detail, not summary: packing them into
      // metaLine made the folded 成员 field a five-fact
      // sentence （成员45 健康0 规则生成 连接后首次测速…).
      // They ride [detailLine] into the expanded 信息
      // section (and the pool header) instead.
      metaLine: <String>[
        '$memberCount节点 · 健康 $healthyCount',
        if (excludedCount > 0) '已排除 $excludedCount',
      ].join(' · '),
      detailLine: <String>[
        if (originName != null && originName.isNotEmpty) '规则「$originName」生成',
        if (currentBasisLabel != null && currentBasisLabel.isNotEmpty)
          currentBasisLabel == '预计'
              ? pool.selectorType == core.SelectorType.smart
                  ? '预计 · 界面评分最高（内核按延迟选）'
                  : '预计 · 延迟最低'
              : currentBasisLabel,
        for (final String part in currentDetailParts)
          if (part.isNotEmpty) part,
      ].join(' · '),
      timingLine: shownTiming,
      regionCode: regionCode,
      latencyText: latencyText,
      latencyColor: latencyColor,
    );
  }

  /// Fields for a rule's single pinned node （代理 → 出口
  /// 单一筛选）: same slots as a pool card — node name as the
  /// title, 手动 + 单一 badges, the owning rule on the
  /// current line, 1节点 · 不建池 meta, 手动固定测速口径。
  factory PoolCardFields.forSingle(
    BuildContext context, {
    required String nodeName,
    required String policyName,
    required bool policyEnabled,
    required String regionCode,
    required String latencyText,
    required Color latencyColor,
  }) {
    return PoolCardFields(
      name: nodeName.trim().isEmpty
          ? context.pick('单一节点', 'Single node')
          : nodeName,
      modeLabel: '手动',
      modeColor: AppColors.neutral,
      extraBadge: '单一',
      badges: <CardBadge>[
        const CardBadge('单一', AppColors.catAmber,
            kind: AttributeKind.ownership),
        const CardBadge('手动', AppColors.neutral, kind: AttributeKind.mode),
        // 规则已关闭 is an attribute: badge row, stated
        // once — not packed into the 当前 summary field.
        if (!policyEnabled)
          CardBadge(context.pick('规则已关闭', 'Rule off'), context.palette.warning,
              kind: AttributeKind.disposition),
      ],
      currentLabel: '规则「$policyName」固定',
      // Summary 成员 says the count only (1节点; 单一 is
      // already the badge); 不建池 is expanded detail.
      metaLine: '1节点 · 不建池',
      timingLine: '手动固定 · 不定期测速',
      regionCode: regionCode,
      latencyText: latencyText,
      latencyColor: latencyColor,
    );
  }

  final String name;
  final String modeLabel;
  final Color modeColor;
  final String? extraBadge;
  final List<CardBadge> badges;
  final String currentLabel;

  /// Members only: `45节点 · 健康 40` (+ 已排除 N).
  final String metaLine;

  /// Expanded-信息 detail the summary must not pack in:
  /// 规则生成来源 / 当前依据 / guidance, or empty.
  final String detailLine;
  final String timingLine;
  final String regionCode;
  final String latencyText;
  final Color latencyColor;
}

/// Region identity at the standard head's left: the current
/// node's flag badge, or a route icon when there is no region
/// (never a fake flag). One construction for 首页 / 策略 /
/// 代理同一对象.
Widget poolCardLeading(PoolCardFields fields) {
  if (fields.regionCode.isNotEmpty) {
    return RegionBadge(code: fields.regionCode, size: AppSpacing.iconTile);
  }
  return Container(
    width: AppSpacing.iconTile,
    height: AppSpacing.iconTile,
    decoration: BoxDecoration(
      color: fields.modeColor.withValues(alpha: 0.16),
      borderRadius: BorderRadius.circular(AppRadius.iconTile),
    ),
    child: Icon(Icons.route_outlined, size: 18, color: fields.modeColor),
  );
}

/// Folded summary for a pool / single card: at most four
/// fields, one fact per field, status stated once.
/// 类型（专属/共用/单一）与模式在标题下属性行不重复，摘要
/// 说当前 / 成员节点数 / 测速一头（常显，不被延迟顶掉）；
/// 健康 / 已排除 / 下次等明细全量进展开信息，池的当前延迟
/// 也在展开信息，单一卡摘要带延迟四字段。The 当前 label
/// already names the field, so the value drops its 本池当前
/// prefix (and the flag the region badge shows).
List<ProxySummaryField> poolSummaryFields(
  BuildContext context,
  PoolCardFields fields, {
  required bool isPool,
}) {
  String current =
      _currentLabelForDisplay(fields.currentLabel, fields.regionCode).trim();
  if (current.startsWith('本池当前')) {
    current = current.substring(4).trimLeft();
  } else if (current.startsWith('当前')) {
    current = current.substring(2).trimLeft();
  } else if (current.startsWith('Pool:')) {
    current = current.substring(5).trimLeft();
  }
  final String latency = fields.latencyText.trim();
  final bool hasLatency =
      latency.isNotEmpty && latency != '无' && latency != '—';
  return <ProxySummaryField>[
    ProxySummaryField(label: '当前', value: current),
    ProxySummaryField(
        label: '成员', value: poolMemberSummaryValue(fields.metaLine)),
    if (!isPool && hasLatency)
      ProxySummaryField(
        label: '延迟',
        child: Text(
          fields.latencyText,
          softWrap: false,
          style: AppText.of(context).mono(
              size: AppType.bodyCompact,
              color: fields.latencyColor,
              weight: FontWeight.w700),
        ),
      ),
    ProxySummaryField(
      label: '测速',
      value: poolTimingSummaryHead(fields.timingLine),
    ),
  ];
}

/// One flow-card action beside the primary action （编辑 /
/// 设为默认出口 / 换节点…): same height as the primary
/// button, outlined so the primary stays the one filled
/// action. The template allocates these right-to-left from
/// the bottom-right corner （更多最右下，其次移出、主操作，
/// 再附加操作）, folded and expanded alike — never a second
/// left-aligned capsule row inside the expanded content.
class PoolBottomAction extends StatelessWidget implements FlowRoleWidget {
  const PoolBottomAction({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  FlowControlRole get flowRole => flowRoleForLabel(label);

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      onPressed: onTap,
      icon: Icon(icon, size: 16),
      label: Text(context.tr(label)),
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, SkyCardTemplate.railSlotMaxHeight),
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s10),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    );
  }
}

/// The one pool / single card on every surface （首页其他路线 /
/// 策略出口池 / 代理出口）: [ProxyStandardCard] fed from the
/// unified [PoolCardFields] — pool name as title, 调色板 +
/// 展开文字 on the title row, attribute badges under the
/// title, 当前 / 成员节点数 / 测速一头 summary (one fact per field), expanded
/// 信息 / 内容 / 操作 sections, then the bottom action bar
/// allocated right-to-left with 「更多」 at the bottom-right.
/// Same slot id as the proxy page (`proxy.pool.<id>` /
/// `proxy.single.<id>`), so one pool has one appearance and
/// one size wherever it appears; callers only supply the
/// content / actions sections and the bottom actions, never
/// a second head layout.
class PoolStandardCard extends StatelessWidget {
  const PoolStandardCard({
    super.key,
    required this.kind,
    required this.id,
    required this.fields,
    required this.expanded,
    required this.onToggle,
    required this.content,
    required this.actions,
    this.primaryAction,
    this.extraActions = const <Widget>[],
    this.moreAction,
    this.removeAction,
    this.mainSwitch,
    this.switches = const <Widget>[],
    this.badgesOverride,
    this.sectionKeyPrefix,
    this.summaryFieldKeyPrefix,
  });

  /// [ProxyCardKind.pool] or [ProxyCardKind.single].
  final ProxyCardKind kind;

  /// Pool id / policy id (appearance slot + fold identity).
  final String id;
  final PoolCardFields fields;
  final bool expanded;
  final VoidCallback onToggle;

  /// 内容 section: the shared pool panel
  /// (`embeddedInStandardCard: true`, so it repeats neither
  /// the summary nor the bottom actions).
  final Widget content;

  /// 操作 section: real extra operations only; the primary
  /// action and 「更多」 are flow controls and are not
  /// repeated here.
  final Widget actions;
  final ProxyCardPrimaryAction? primaryAction;

  /// Bottom附加操作 （编辑 / 设为默认出口…), most frequent
  /// first; allocated right-to-left after the primary.
  final List<Widget> extraActions;

  /// 「更多」 entry; the template pins it bottom-right.
  final Widget? moreAction;
  final Widget? removeAction;
  final Widget? mainSwitch;
  final List<Widget> switches;

  /// Attribute badges when the host states the pool's role
  /// differently （首页默认出口把「兜底」说成「默认出口」);
  /// null keeps [PoolCardFields.badges].
  final List<CardBadge>? badgesOverride;
  final String? sectionKeyPrefix;
  final String? summaryFieldKeyPrefix;

  @override
  Widget build(BuildContext context) {
    final List<CardBadge> badges = badgesOverride ?? fields.badges;
    return ProxyStandardCard(
      kind: kind,
      slotId: ProxyCardStandard.slotId(kind, id),
      slotLabel: fields.name,
      title: fields.name,
      leading: poolCardLeading(fields),
      expanded: expanded,
      onToggle: onToggle,
      sectionKeyPrefix: sectionKeyPrefix ?? 'pool-card-section-$id',
      summaryFieldKeyPrefix: summaryFieldKeyPrefix ?? 'pool-card-summary-$id',
      attributeRow: badges.isEmpty ? null : AttributeBadgeRow(badges: badges),
      summaryFields: poolSummaryFields(
        context,
        fields,
        isPool: kind == ProxyCardKind.pool,
      ),
      primaryAction: primaryAction,
      extraActions: extraActions,
      removeAction: removeAction,
      headerExtra: moreAction,
      mainSwitch: mainSwitch,
      switches: switches,
      // 属性在标题下属性行，摘要说当前/成员节点数/测速一头
      // 且展开保留，信息段补健康/排除/下次/当前延迟/详情，
      // 状态只说一次。
      info: PoolCardAttributeBadges(
        fields: fields,
        showTiming: false,
        showLatency: kind == ProxyCardKind.pool,
      ),
      content: content,
      actions: actions,
    );
  }
}

/// Legacy pool head, kept only for isolated tests / previews:
/// every surface now renders [PoolStandardCard] (the proxy
/// standard template), so the head carries 调色板 + 展开文字
/// and the same summary fields everywhere.
@Deprecated('改用 PoolStandardCard（代理标准模板）')
class PoolCardHeader extends StatelessWidget {
  const PoolCardHeader({
    super.key,
    required this.name,
    required this.modeLabel,
    required this.modeColor,
    required this.currentLabel,
    required this.latencyText,
    required this.latencyColor,
    this.regionCode = '',
    this.metaLine,
    this.detailLine,
    this.timingLine,
    this.extraBadge,
    this.badges = const <CardBadge>[],
    this.expanded,
    this.compact = false,
    this.onTap,
    this.onLongPress,
    this.style,
    this.trailing,
    this.showChevron = true,
    this.showTitle = true,
  });

  /// Header from the unified [PoolCardFields] set — the one
  /// construction path for 首页 / 代理出口 cards, so fields,
  /// order and sizing cannot diverge per page. [trailing] is
  /// the card-style edit entry: the exit (management) page
  /// passes it, the home cards pass nothing and show no edit
  /// entry at all.
  factory PoolCardHeader.fromFields({
    Key? key,
    required PoolCardFields fields,
    bool? expanded,
    bool compact = false,
    VoidCallback? onTap,
    VoidCallback? onLongPress,
    ResolvedCardStyle? style,
    Widget? trailing,
    bool showChevron = true,
    bool showTitle = true,
  }) {
    return PoolCardHeader(
      key: key,
      name: fields.name,
      modeLabel: fields.modeLabel,
      modeColor: fields.modeColor,
      extraBadge: fields.extraBadge,
      badges: fields.badges,
      currentLabel: fields.currentLabel,
      metaLine: fields.metaLine,
      detailLine: fields.detailLine,
      timingLine: fields.timingLine,
      regionCode: fields.regionCode,
      latencyText: fields.latencyText,
      latencyColor: fields.latencyColor,
      expanded: expanded,
      compact: compact,
      onTap: onTap,
      onLongPress: onLongPress,
      style: style,
      trailing: trailing,
      showChevron: showChevron,
      showTitle: showTitle,
    );
  }

  final String name;
  final String modeLabel;
  final Color modeColor;

  /// Current node (or 直连 / 拦截 / 暂无成员） label, shown on
  /// up to two lines under the pool name.
  final String currentLabel;
  final String latencyText;
  final Color latencyColor;

  /// Current node's region (flag), never the pool's own region
  /// posing as the exit region. Empty shows a route icon.
  final String regionCode;

  /// e.g. `45节点 · 健康40` / `被 2 条策略引用`.
  final String? metaLine;

  /// Origin / basis / guidance caption under the meta row
  /// (see [PoolCardFields.detailLine]); never packed into
  /// the 成员 summary field.
  final String? detailLine;

  /// e.g. `02:18 已测 · 下次 02:33` / `手动固定 · 故障才换`.
  final String? timingLine;
  final String? extraBadge;
  final List<CardBadge> badges;

  /// Null hides the expand chevron (home compact rows show ›).
  final bool? expanded;
  final bool compact;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  /// Resolved card style governing the information layout:
  /// meta line = 状态 field, timing line = 更新时间 field,
  /// current node = 走向， inline 当前延迟 = 延迟. Null keeps
  /// the legacy single detail line (isolated tests).
  final ResolvedCardStyle? style;

  /// Extra control at the title row's right (单卡样式入口）.
  final Widget? trailing;

  /// False hides the chevron entirely (a card with nowhere
  /// to go, e.g. the home default exit with no members);
  /// [expanded] null otherwise shows › (tap opens a picker).
  final bool showChevron;

  /// False omits the name row: the proxy standard card's head
  /// already titles the card, and its expanded 信息 section
  /// reuses this field set (badges / current / meta / timing
  /// / latency) without repeating the name. Every other
  /// surface keeps the title (default).
  final bool showTitle;

  @override
  Widget build(BuildContext context) {
    final String displayName =
        name.trim().isEmpty ? context.pick('出口池', 'Exit pool') : name;
    // Same fields as the proxy pool card, same order:
    // 类型/模式 badges, 当前 line, then 成员 · 测速 ·
    // 当前延迟 on one full-width line — no right-hand
    // latency column squeezing the name/summary.
    final bool showLatency = latencyText.trim().isNotEmpty &&
        latencyText.trim() != '无' &&
        latencyText.trim() != '—';
    final String metaTimingLine = <String>[
      if (metaLine != null && metaLine!.isNotEmpty) metaLine!,
      if (timingLine != null && timingLine!.isNotEmpty) timingLine!,
      if (showLatency) '当前延迟 ${latencyText.trim()}',
    ].join(' · ');
    final List<CardBadge> shownBadges = badges.isNotEmpty
        ? badges
        : <CardBadge>[
            if (extraBadge != null) CardBadge(extraBadge!, AppColors.neutral),
            CardBadge(modeLabel, modeColor, kind: AttributeKind.mode),
          ];
    final TextStyle nameStyle = AppText.of(context).sectionTitle().copyWith(
          fontSize: compact ? AppType.bodyCompact : AppType.subtitle,
          fontWeight: FontWeight.w700,
        );
    final Widget body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (regionCode.isNotEmpty)
              RegionBadge(code: regionCode, size: AppSpacing.iconTile)
            else
              Container(
                width: AppSpacing.iconTile,
                height: AppSpacing.iconTile,
                decoration: BoxDecoration(
                  color: modeColor.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(AppRadius.iconTile),
                ),
                child: Icon(Icons.route_outlined, size: 18, color: modeColor),
              ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  if (showTitle) ...<Widget>[
                    Text(displayName,
                        softWrap: true,
                        overflow: TextOverflow.visible,
                        style: nameStyle),
                    const SizedBox(height: AppSpacing.xs),
                  ],
                  AttributeBadgeRow(badges: shownBadges),
                  ...<Widget>[
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      _currentLabelForDisplay(currentLabel, regionCode),
                      softWrap: true,
                      overflow: TextOverflow.visible,
                      style: AppText.of(context).bodySmall(),
                    ),
                  ],
                ],
              ),
            ),
            if (showChevron) ...<Widget>[
              const SizedBox(width: AppSpacing.sm),
              Icon(
                  expanded == null
                      ? Icons.chevron_right
                      : expanded!
                          ? Icons.expand_less
                          : Icons.expand_more,
                  size: 18,
                  color: context.palette.textMuted),
            ],
            if (trailing != null) trailing!,
          ],
        ),
        if (metaTimingLine.isNotEmpty) ...<Widget>[
          const SizedBox(height: AppSpacing.s6),
          if (style == null)
            Text(metaTimingLine, style: AppText.of(context).caption())
          else
            CardInfoView(style: style!, items: <CardInfoItem>[
              if (metaLine != null && metaLine!.isNotEmpty)
                CardInfoItem(
                    field: CardInfoField.status,
                    label: context.pick('成员', 'Members'),
                    value: metaLine!),
              if (timingLine != null && timingLine!.isNotEmpty)
                CardInfoItem(
                    field: CardInfoField.updatedAt,
                    label: context.pick('测速', 'Probed'),
                    value: timingLine!),
              if (showLatency)
                CardInfoItem(
                    field: CardInfoField.latency,
                    label: context.pick('当前延迟', 'Latency'),
                    value: latencyText.trim()),
            ]),
        ],
        if (detailLine != null && detailLine!.isNotEmpty) ...<Widget>[
          const SizedBox(height: AppSpacing.xs),
          Text(detailLine!, style: AppText.of(context).caption()),
        ],
      ],
    );
    final Widget sized = ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 64), child: body);
    if (onTap == null && onLongPress == null) return sized;
    return InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        borderRadius: BorderRadius.circular(AppRadius.innerCard),
        child: sized);
  }
}
