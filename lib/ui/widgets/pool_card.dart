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

/// One attribute badge on a card's fixed attribute row,
/// always directly under the card name, folded or expanded.
/// Badges are judged and assembled only through the unified
/// attribute entry points below ([PoolAttributes.of],
/// [singleAttributeBadges], [policyAttributeBadges],
/// [subscriptionAttributeBadges]) — no page assembles its
/// own attribute row any more.
class CardBadge {
  const CardBadge(this.label, this.color);
  final String label;
  final Color color;
}

/// The one attribute order on every card, whatever the card
/// kind: 角色 （兜底 / 默认出口） → 处置 （代理 / 直连 / 拦截 /
/// 代理拉取） → 归属 （专属 / 共用·N条 / 单一 / 含策略） → 模式
/// （自动 / 智能 / 手动 / 故障转移 / 负载均衡 / 代理链 / 格式）
/// → 状态 （未被使用 / 规则已关闭）.
enum CardAttributeSlot { role, disposition, ownership, mode, status }

/// One judged attribute fact before assembly. [fact] names
/// the fact itself, so the same fact stated two ways （兜底
/// vs 默认出口 for the one default-exit role) is still said
/// once: assembly keeps the first badge per fact.
class CardAttribute {
  const CardAttribute(this.slot, this.label, this.color, {String? fact})
      : fact = fact ?? label;
  final CardAttributeSlot slot;
  final String label;
  final Color color;
  final String fact;
}

/// The one assembly: sort judged attributes into the fixed
/// [CardAttributeSlot] order (stable within a slot) and drop
/// repeats — same fact or same label, first one wins, so a
/// status is never stated twice on one card.
List<CardBadge> assembleCardAttributeBadges(
    Iterable<CardAttribute?> attributes) {
  final List<(int, CardAttribute)> indexed = <(int, CardAttribute)>[
    for (final (int i, CardAttribute? a) in attributes.indexed)
      if (a != null) (i, a),
  ]..sort(((int, CardAttribute) a, (int, CardAttribute) b) {
      final int bySlot = a.$2.slot.index.compareTo(b.$2.slot.index);
      return bySlot != 0 ? bySlot : a.$1.compareTo(b.$1);
    });
  final Set<String> seenFacts = <String>{};
  final Set<String> seenLabels = <String>{};
  return <CardBadge>[
    for (final (_, CardAttribute a) in indexed)
      if (seenFacts.add(a.fact) && seenLabels.add(a.label))
        CardBadge(a.label, a.color),
  ];
}

/// How the default-exit role is worded on this surface: the
/// pool / policy cards say 兜底， the home default-exit card
/// says 默认出口 (or 默认直连 under final-direct). Wording
/// only — the role itself is judged once, in
/// [PoolAttributes.of], never re-derived per page.
enum PoolRoleWording { fallback, defaultExit }

/// 归属 attribute for a stored pool: 专属 for one rule's own
/// pool, 共用 · N条 for a shared pool (N = rules bound to
/// it). The one ownership judgment for pool cards and rule
/// cards alike.
CardAttribute poolOwnershipAttribute(
  BuildContext context,
  core.ExitPool pool,
  core.RoutingProfile? profile,
) {
  if (pool.isDedicatedPool) {
    return CardAttribute(CardAttributeSlot.ownership,
        context.pick('专属', 'Dedicated'), AppColors.accentViolet,
        fact: 'ownership');
  }
  final int sharedCount = profile?.policiesUsingPool(pool.id).length ?? 0;
  return CardAttribute(
      CardAttributeSlot.ownership,
      context.pick('共用 · $sharedCount条', 'Shared · $sharedCount'),
      AppColors.neutral,
      fact: 'ownership');
}

/// Every judged attribute of one stored pool, assembled in
/// the fixed order: 角色 （兜底 / 默认出口·默认直连） → 归属
/// （专属 / 共用·N条） → 模式 （自动… / 代理链） → 状态
/// （未被使用）. A pool has no 处置 of its own — disposition
/// lives on the rule. [modeLabel] / [modeColor] are the mode
/// attribute's own label and colour, for the card fields
/// that name the mode outside the badge row; [unused] is
/// the status judgment, so callers strip the same fact from
/// the timing line instead of judging it a second time.
class PoolAttributes {
  const PoolAttributes({
    required this.badges,
    required this.modeLabel,
    required this.modeColor,
    required this.unused,
  });

  factory PoolAttributes.of(
    BuildContext context, {
    required core.ExitPool pool,
    core.RoutingProfile? profile,
    PoolRoleWording roleWording = PoolRoleWording.fallback,
  }) {
    final bool isDefaultExit = profile?.isDefaultExitPool(pool.id) ?? false;
    final bool unused = profile?.isUnusedPool(pool) ?? false;
    final String modeLabel =
        pool.isChain ? '代理链' : poolModeBadgeLabel(context, pool.selectorType);
    final Color modeColor = pool.isChain
        ? AppColors.accentViolet
        : poolModeColor(context, pool.selectorType);
    return PoolAttributes(
      badges: assembleCardAttributeBadges(<CardAttribute?>[
        if (roleWording == PoolRoleWording.defaultExit)
          if (isDefaultExit)
            CardAttribute(CardAttributeSlot.role,
                context.pick('默认出口', 'Default exit'),
                context.palette.warning,
                fact: 'role')
          else if (profile?.finalDirect ?? false)
            CardAttribute(CardAttributeSlot.role,
                context.pick('默认直连', 'Default direct'),
                context.palette.success,
                fact: 'role')
          else
            null
        else if (isDefaultExit)
          CardAttribute(CardAttributeSlot.role,
              context.pick('兜底', 'Fallback'), context.palette.warning,
              fact: 'role'),
        poolOwnershipAttribute(context, pool, profile),
        CardAttribute(CardAttributeSlot.mode, modeLabel, modeColor,
            fact: 'mode'),
        if (unused)
          CardAttribute(CardAttributeSlot.status,
              context.pick('未被使用', 'Unused'), context.palette.warning,
              fact: 'status:unused'),
      ]),
      modeLabel: modeLabel,
      modeColor: modeColor,
      unused: unused,
    );
  }

  final List<CardBadge> badges;
  final String modeLabel;
  final Color modeColor;
  final bool unused;
}

/// Attribute badges for a rule's single pinned node （单一）:
/// 归属 单一 → 模式 手动 → 状态 规则已关闭 (when the owning
/// rule is off — stated once here, not in the summary).
List<CardBadge> singleAttributeBadges(
  BuildContext context, {
  required bool policyEnabled,
}) =>
    assembleCardAttributeBadges(<CardAttribute?>[
      const CardAttribute(
          CardAttributeSlot.ownership, '单一', AppColors.catAmber,
          fact: 'ownership'),
      const CardAttribute(CardAttributeSlot.mode, '手动', AppColors.neutral,
          fact: 'mode'),
      if (!policyEnabled)
        CardAttribute(CardAttributeSlot.status,
            context.pick('规则已关闭', 'Rule off'), context.palette.warning,
            fact: 'status:rule-off'),
    ]);

/// Disposition colour for a rule action （代理 / 直连 / 拦截 /
/// DNS): the rule card's side bar and its 处置 badge share
/// this one mapping.
Color policyDispositionColor(core.FlowActionType type) => switch (type) {
      core.FlowActionType.route => AppColors.catIndigo,
      core.FlowActionType.direct => AppColors.catGreen,
      core.FlowActionType.block || core.FlowActionType.reject =>
        AppColors.catRed,
      core.FlowActionType.dns => AppColors.catAmber,
    };

/// Attribute badges for one rule card: 角色 兜底 (a catch-all
/// rule, or a rule bound to the default-exit pool) → 处置
/// （代理 / 直连 / 拦截 / DNS) → 归属 （单一 for an effective
/// single-node pin, else the bound pool's 专属 / 共用·N条）.
/// Pool mode lives on the pool card, never repeated here.
List<CardBadge> policyAttributeBadges(
  BuildContext context, {
  required core.FlowPolicy policy,
  required core.RoutingProfile profile,
  required bool catchAll,
  required bool effectivePin,
}) {
  final core.ExitPool? exitPool =
      policy.action.type == core.FlowActionType.route
          ? profile.poolOrPreservedById(policy.poolId)
          : null;
  final bool isDefaultExit =
      exitPool != null && profile.isDefaultExitPool(exitPool.id);
  return assembleCardAttributeBadges(<CardAttribute?>[
    if (catchAll || isDefaultExit)
      CardAttribute(CardAttributeSlot.role, context.pick('兜底', 'Fallback'),
          context.palette.warning,
          fact: 'role'),
    CardAttribute(
      CardAttributeSlot.disposition,
      switch (policy.action.type) {
        core.FlowActionType.route => '代理',
        core.FlowActionType.direct => '直连',
        core.FlowActionType.block || core.FlowActionType.reject => '拦截',
        core.FlowActionType.dns => 'DNS',
      },
      policyDispositionColor(policy.action.type),
      fact: 'disposition',
    ),
    if (policy.action.type == core.FlowActionType.route)
      if (effectivePin)
        const CardAttribute(
            CardAttributeSlot.ownership, '单一', AppColors.catAmber,
            fact: 'ownership')
      else if (exitPool != null)
        poolOwnershipAttribute(context, exitPool, profile),
  ]);
}

/// Attribute badges for one subscription card, in the same
/// fixed order: 处置 代理拉取 (fetched through the proxy,
/// only when on) → 归属 含策略 / 不含策略 (always stated,
/// either way) → 模式位 格式 (the source format label).
List<CardBadge> subscriptionAttributeBadges({
  required bool containsStrategy,
  required bool fetchViaProxy,
  required String formatLabel,
}) =>
    assembleCardAttributeBadges(<CardAttribute?>[
      if (fetchViaProxy)
        const CardAttribute(
            CardAttributeSlot.disposition, '代理拉取', AppColors.accent,
            fact: 'disposition'),
      CardAttribute(
        CardAttributeSlot.ownership,
        containsStrategy ? '含策略' : '不含策略',
        containsStrategy ? AppColors.accentViolet : AppColors.neutral,
        fact: 'ownership',
      ),
      CardAttribute(CardAttributeSlot.mode, formatLabel, AppColors.accentBlue,
          fact: 'mode'),
    ]);

/// Fixed attribute row under a card name; wraps on narrow
/// screens instead of squeezing the name.
class AttributeBadgeRow extends StatelessWidget {
  const AttributeBadgeRow({super.key, required this.badges});
  final List<CardBadge> badges;
  @override
  Widget build(BuildContext context) {
    if (badges.isEmpty) return const SizedBox.shrink();
    return Wrap(
      spacing: AppSpacing.s6,
      runSpacing: AppSpacing.xs,
      children: <Widget>[
        for (final CardBadge badge in badges)
          TagChip(label: badge.label, color: badge.color),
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

/// What editing this pool actually affects, stated on the
/// pool card / editor so the template-vs-exclusive split is
/// never a guess: a template pool only feeds the fallback
/// exit and future rule clones — rules that already cloned
/// it keep their own exclusive pool untouched; an exclusive
/// pool affects only its owning rule.
String poolScopeNote(BuildContext context, core.ExitPool pool) {
  if (pool.isDedicatedPool) {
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
    this.badges = const <CardBadge>[],
  });

  /// Fields for one stored pool. Attribute badges come from
  /// the one judgment entry ([PoolAttributes.of]) — the home
  /// default-exit card passes [PoolRoleWording.defaultExit]
  /// to reword only the role badge, never re-judging it.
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
    PoolRoleWording roleWording = PoolRoleWording.fallback,
  }) {
    final PoolAttributes attributes = PoolAttributes.of(
      context,
      pool: pool,
      profile: profile,
      roleWording: roleWording,
    );
    final String? originName = pool.originRuleId == null
        ? null
        : profile?.policies
            .where((core.FlowPolicy p) => p.id == pool.originRuleId)
            .firstOrNull
            ?.name;
    // 状态只说一次：未被使用已在属性行徽标里，测速字段只留
    // 后果（不测速），不再把「未被使用 · 不测速」整句重复一遍
    // （调用方传整句也在这里归一，首页/策略/代理同一口径）。
    String shownTiming = timingLine.trim();
    if (attributes.unused) {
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
      modeLabel: attributes.modeLabel,
      modeColor: attributes.modeColor,
      badges: attributes.badges,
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
      badges: singleAttributeBadges(context, policyEnabled: policyEnabled),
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

/// One bottom-bar action beside the primary action （编辑 /
/// 设为默认出口 / 换节点…): same height as the primary
/// button, outlined so the primary stays the one filled
/// action. Folded, the template allocates these
/// right-to-left from the bottom-right corner （更多最右下，
/// 其次移出、主操作，再附加操作）; expanded, they move up
/// into the 操作 section (see [poolExpandedOpsThenContent])
/// so 编辑 / 测速 stay first-screen in the expansion —
/// moved, never duplicated.
class PoolBottomAction extends StatelessWidget {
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

/// Expanded pool-card body order （定版：信息→操作→内容，
/// 内容只留信息不列成员；折叠不变）: the 操作 section —
/// primary / extra bottom actions （测速 / 编辑 /
/// 设为默认出口…) plus the caller's [actions] （重命名 /
/// 改共用 / 改专属…) — renders above the 内容 section (the
/// information panel), so every operation is first-screen.
/// Callers append this under their 信息 widget and pass
/// empty 内容 / 操作 slots plus no bottom primary/extra
/// actions while expanded; folded, the bottom bar keeps them
/// exactly as before. Section titles/keys stay the standard
/// ones (`$keyPrefix-操作` / `$keyPrefix-内容`), so the one
/// template reads identically on 代理 / 策略 / 首页.
///
/// Integration point: if the standard card ever grows a
/// native section-order option, this composition collapses
/// into passing the three sections in this order directly.
Widget poolExpandedOpsThenContent(
  BuildContext context, {
  required String keyPrefix,
  required ProxyCardPrimaryAction? primaryAction,
  required List<Widget> extraActions,
  required Widget actions,
  required Widget content,
}) {
  final bool hasBar = primaryAction != null || extraActions.isNotEmpty;
  final bool hasActions = actions is! SizedBox;
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: <Widget>[
      if (hasBar || hasActions) ...<Widget>[
        const SizedBox(height: ProxyCardStandard.sectionGap),
        ProxyCardSection(
          section: 2,
          keyPrefix: keyPrefix,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (hasBar)
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.sm,
                  children: <Widget>[
                    if (primaryAction != null)
                      proxyPrimaryActionButton(context, primaryAction),
                    ...extraActions,
                  ],
                ),
              if (hasBar && hasActions) const SizedBox(height: AppSpacing.md),
              if (hasActions) actions,
            ],
          ),
        ),
      ],
      const SizedBox(height: ProxyCardStandard.sectionGap),
      ProxyCardSection(section: 1, keyPrefix: keyPrefix, child: content),
    ],
  );
}

/// The one pool / single card on every surface （首页其他路线 /
/// 策略出口池 / 代理出口）: [ProxyStandardCard] fed from the
/// unified [PoolCardFields] — pool name as title, 调色板 +
/// 展开文字 on the title row, attribute badges under the
/// title, 当前 / 成员节点数 / 测速一头 summary (one fact per field), expanded
/// 信息 / 操作 / 内容 sections, then the bottom action bar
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
    this.dragHandle,
    this.mainSwitch,
    this.switches = const <Widget>[],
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
  /// action and 「更多」 live in the bottom bar and are not
  /// repeated here.
  final Widget actions;
  final ProxyCardPrimaryAction? primaryAction;

  /// Bottom附加操作 （编辑 / 设为默认出口…), most frequent
  /// first; allocated right-to-left after the primary.
  final List<Widget> extraActions;

  /// 「更多」 entry; the template pins it bottom-right.
  final Widget? moreAction;
  final Widget? removeAction;
  final Widget? dragHandle;
  final Widget? mainSwitch;
  final List<Widget> switches;

  final String? sectionKeyPrefix;
  final String? summaryFieldKeyPrefix;

  @override
  Widget build(BuildContext context) {
    final List<CardBadge> badges = fields.badges;
    final String sectionPrefix = sectionKeyPrefix ?? 'pool-card-section-$id';
    final Widget info = PoolCardAttributeBadges(
      fields: fields,
      showTiming: false,
      showLatency: kind == ProxyCardKind.pool,
    );
    return ProxyStandardCard(
      kind: kind,
      slotId: ProxyCardStandard.slotId(kind, id),
      slotLabel: fields.name,
      title: fields.name,
      leading: poolCardLeading(fields),
      expanded: expanded,
      onToggle: onToggle,
      sectionKeyPrefix: sectionPrefix,
      summaryFieldKeyPrefix: summaryFieldKeyPrefix ?? 'pool-card-summary-$id',
      attributeRow: badges.isEmpty ? null : AttributeBadgeRow(badges: badges),
      summaryFields: poolSummaryFields(
        context,
        fields,
        isPool: kind == ProxyCardKind.pool,
      ),
      // 折叠不变：测速/编辑在底部条。展开：同一批操作上移
      // 操作段（信息→操作→内容），底部条只留移出/更多/开关层。
      primaryAction: expanded ? null : primaryAction,
      extraActions: expanded ? const <Widget>[] : extraActions,
      removeAction: removeAction,
      dragHandle: dragHandle,
      headerExtra: moreAction,
      mainSwitch: mainSwitch,
      switches: switches,
      // 属性在标题下属性行，摘要说当前/成员节点数/测速一头
      // 且展开保留，信息段补健康/排除/下次/当前延迟/详情，
      // 状态只说一次。展开时信息段后接操作→内容（成员最后）。
      info: expanded
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                info,
                poolExpandedOpsThenContent(
                  context,
                  keyPrefix: sectionPrefix,
                  primaryAction: primaryAction,
                  extraActions: extraActions,
                  actions: actions,
                  content: content,
                ),
              ],
            )
          : info,
      content: expanded ? const SizedBox.shrink() : content,
      actions: expanded ? const SizedBox.shrink() : actions,
    );
  }
}
