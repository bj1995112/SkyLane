import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import '../../core/models.dart' as core;
import 'card_system.dart';
import 'common_widgets.dart';
import 'exit_node_tile.dart';
import 'manual_failover_switch.dart';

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
    required this.timingLine,
    required this.regionCode,
    required this.latencyText,
    required this.latencyColor,
    this.extraBadge,
  });

  /// Fields for one stored pool. [memberCount] counts every
  /// candidate including excluded ones (the caliber both
  /// pages already used), [healthyCount] the usable members
  /// scoring healthy; [extraMetaParts] appends page-specific
  /// facts （规则生成 / 共用 N 条规则 / 默认出口的地区·协议·
  /// 判定依据） to the same meta slot instead of inventing a
  /// second line. [currentName] is the bare current node (or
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
    List<String> extraMetaParts = const <String>[],
    required String timingLine,
    required String regionCode,
    required String latencyText,
    required Color latencyColor,
  }) {
    return PoolCardFields(
      name: pool.name.trim().isEmpty
          ? context.pick('出口池', 'Exit pool')
          : pool.name,
      modeLabel:
          pool.isChain ? '代理链' : poolModeBadgeLabel(context, pool.selectorType),
      modeColor: pool.isChain
          ? AppColors.accentViolet
          : poolModeColor(context, pool.selectorType),
      extraBadge: poolScopeLabel(context, pool),
      currentLabel: chainLabel ? currentName : '本池当前 $currentName',
      metaLine: <String>[
        '$memberCount节点 · 健康 $healthyCount',
        if (excludedCount > 0) '已排除 $excludedCount',
        for (final String part in extraMetaParts)
          if (part.isNotEmpty) part,
      ].join(' · '),
      timingLine: timingLine,
      regionCode: regionCode,
      latencyText: latencyText,
      latencyColor: latencyColor,
    );
  }

  /// Fields for a rule's single pinned node （代理 → 出口
  /// 单一筛选）: same slots as a pool card — node name as the
  /// title, 手动 + 单一 badges, the owning rule on the
  /// current line, 单一节点 · 不建池 meta, no probe timing.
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
      currentLabel: '规则「$policyName」固定${policyEnabled ? '' : ' · 规则已关闭'}',
      metaLine: '单一节点 · 不建池',
      timingLine: '',
      regionCode: regionCode,
      latencyText: latencyText,
      latencyColor: latencyColor,
    );
  }

  final String name;
  final String modeLabel;
  final Color modeColor;
  final String? extraBadge;
  final String currentLabel;
  final String metaLine;
  final String timingLine;
  final String regionCode;
  final String latencyText;
  final Color latencyColor;
}

/// Unified pool card header, reused by 代理分组 / 策略出口池 /
/// 首页其他路线 (same non-compact card). When collapsed: flag
/// badge + pool name + mode chip + latency + chevron; the
/// current node below the pool name; member count · health ·
/// last/next probe (or manual/chain wording) on the last line.
/// The pool name ellipsizes on one line, but the current node
/// wraps to a second line instead of truncating (a real name
/// like 日本高速02|BGP|流媒体 must read in full at 360px);
/// short names stay on one line, so their card height is
/// unchanged, and the latency column is never pushed off-card.
///
/// Badge placement is measured, not guessed from width alone:
/// the chip(s) stay beside the pool name only when flag +
/// a readable name + chips + the full latency really fit
/// (a 360dp screen leaves ~292dp inside the 首页 card, where
/// 自动 + 规则专属池 beside the name left it a stub and, moved
/// onto the detail line, squeezed 下次测速 into an ellipsis).
/// Otherwise the chips take their own row above the detail
/// line, which then wraps at full card width with no line cap
/// — the next-probe time is never truncated, at 320dp, large
/// text or in English. A flag emoji at the start of the node
/// name is not repeated when the badge already shows it.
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
    this.timingLine,
    this.extraBadge,
    this.expanded,
    this.compact = false,
    this.onTap,
    this.onLongPress,
    this.style,
    this.trailing,
    this.showChevron = true,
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
  }) {
    return PoolCardHeader(
      key: key,
      name: fields.name,
      modeLabel: fields.modeLabel,
      modeColor: fields.modeColor,
      extraBadge: fields.extraBadge,
      currentLabel: fields.currentLabel,
      metaLine: fields.metaLine,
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

  /// e.g. `02:18 已测 · 下次 02:33` / `手动固定 · 故障才换`.
  final String? timingLine;
  final String? extraBadge;

  /// Null hides the expand chevron (home compact rows show ›).
  final bool? expanded;
  final bool compact;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  /// Resolved card style governing the information layout:
  /// meta line = 状态 field, timing line = 更新时间 field,
  /// current node = 走向， latency column = 延迟. Null keeps
  /// the legacy single detail line (isolated tests).
  final ResolvedCardStyle? style;

  /// Extra control after the latency column (单卡样式入口）.
  final Widget? trailing;

  /// False hides the chevron entirely (a card with nowhere
  /// to go, e.g. the home default exit with no members);
  /// [expanded] null otherwise shows › (tap opens a picker).
  final bool showChevron;

  @override
  Widget build(BuildContext context) {
    // The pool name never disappears: it is not a card-style
    // field, and an empty stored name still titles the card.
    final String displayName =
        name.trim().isEmpty ? context.pick('出口池', 'Exit pool') : name;
    final String detailLine = <String>[
      if (metaLine != null && metaLine!.isNotEmpty) metaLine!,
      if (timingLine != null && timingLine!.isNotEmpty) timingLine!,
    ].join(' · ');
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final TextStyle nameStyle = AppText.of(context).sectionTitle().copyWith(
              fontSize: compact ? AppType.bodyCompact : AppType.subtitle,
              fontWeight: FontWeight.w700,
            );
        // Measure the real chip / latency widths (translated
        // labels, current text scale) instead of a fixed width
        // threshold: 自动 alone fits beside the name at 360dp,
        // 自动 + 规则专属池 does not, and English / large text
        // changes both. Chips keep the approved name-row spot
        // only when a readable name (its full width when short,
        // ~84dp scaled otherwise) and the whole latency fit too.
        double textWidth(String text, TextStyle style) {
          final TextPainter painter = TextPainter(
            text: TextSpan(text: text, style: style),
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
            maxLines: 1,
          )..layout();
          final double width = painter.width;
          painter.dispose();
          return width;
        }

        final TextStyle chipStyle =
            AppText.of(context).caption().copyWith(fontWeight: FontWeight.w600);
        double chipWidth(String label) {
          // TagChip: sm padding each side, 1dp border, 200 cap.
          final double width =
              textWidth(context.tr(label), chipStyle) + AppSpacing.sm * 2 + 2;
          return width > 200 ? 200 : width;
        }

        final List<String> badgeLabels = <String>[
          modeLabel,
          if (extraBadge != null) extraBadge!,
        ];
        final double badgesWidth = badgeLabels
                .map(chipWidth)
                .fold<double>(0, (double sum, double w) => sum + w) +
            AppSpacing.s6 * (badgeLabels.length - 1);
        final double latencyWidth = textWidth(
          latencyText,
          AppText.of(context).mono(
            size: AppType.bodyCompact,
            color: latencyColor,
            weight: FontWeight.w700,
          ),
        );
        final double readableNameWidth = textWidth(displayName, nameStyle)
            .clamp(0, MediaQuery.textScalerOf(context).scale(84));
        // The trailing edit entry (exit page only) also eats
        // name-row width: reserve it here, or the badges stay
        // inline on paper and squeeze the pool name to a stub
        // on screen. Home cards pass no trailing, so their
        // name keeps the full row.
        final double trailingWidth = trailing == null ? 0 : 28;
        final bool badgesInline = constraints.maxWidth >=
            AppSpacing.iconTile +
                AppSpacing.md +
                readableNameWidth +
                AppSpacing.s6 +
                badgesWidth +
                AppSpacing.sm +
                (latencyWidth > 18 ? latencyWidth : 18) +
                trailingWidth;
        final List<Widget> badges = <Widget>[
          TagChip(label: modeLabel, color: modeColor),
          if (extraBadge != null)
            TagChip(label: extraBadge!, color: AppColors.neutral),
        ];
        final Widget body = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              // Top-aligned: the latency stays at the card's
              // top-right even when the current node wraps to
              // two lines, instead of drifting to mid-card.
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
                    child:
                        Icon(Icons.route_outlined, size: 18, color: modeColor),
                  ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Flexible(
                            child: Text(
                              displayName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: nameStyle,
                            ),
                          ),
                          if (badgesInline)
                            for (final Widget badge in badges) ...<Widget>[
                              const SizedBox(width: AppSpacing.s6),
                              badge,
                            ],
                        ],
                      ),
                      const SizedBox(height: AppSpacing.xxs),
                      // Current node owns its line and wraps to a
                      // second one instead of ellipsizing a real
                      // long name away; member count / health rides
                      // the timing line below, so wrapping here
                      // never truncates that either. The badge
                      // already shows the flag, so a flag emoji at
                      // the start of the node name is dropped.
                      if (style == null ||
                          style!.fields.contains(CardInfoField.route))
                        Text(
                          _currentLabelForDisplay(currentLabel, regionCode),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: AppText.of(context).bodySmall(),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: <Widget>[
                    if (style == null ||
                        style!.fields.contains(CardInfoField.latency))
                      Text(
                        latencyText,
                        maxLines: 1,
                        // Never wrap or ellipsize the latency: the
                        // Expanded name column yields, this column
                        // keeps its measured intrinsic width.
                        softWrap: false,
                        style: AppText.of(context).mono(
                          size: AppType.bodyCompact,
                          color: latencyColor,
                          weight: FontWeight.w700,
                        ),
                      ),
                    if (showChevron)
                      Icon(
                        expanded == null
                            ? Icons.chevron_right
                            : expanded!
                                ? Icons.expand_less
                                : Icons.expand_more,
                        size: 18,
                        color: context.palette.textMuted,
                      ),
                  ],
                ),
                if (trailing != null) trailing!,
              ],
            ),
            if (detailLine.isNotEmpty || !badgesInline) ...<Widget>[
              const SizedBox(height: AppSpacing.s6),
              // Badges that did not fit beside the name take
              // their own row — never the detail line's left
              // edge, where they squeezed 下次测速 into an
              // ellipsis on the 首页 exclusive-pool card.
              if (!badgesInline)
                Wrap(
                  spacing: AppSpacing.s6,
                  runSpacing: AppSpacing.xs,
                  children: badges,
                ),
              if (detailLine.isNotEmpty) ...<Widget>[
                if (!badgesInline) const SizedBox(height: AppSpacing.xs),
                if (style == null)
                  // Full card width, no line cap: member/health ·
                  // 已测 · 下次 wraps onto as many lines as it
                  // needs (320dp, 2x text, English) instead of
                  // truncating the next-probe time.
                  Text(
                    detailLine,
                    style: AppText.of(context).caption(),
                  )
                else
                  // Information style decides the layout and
                  // which of 成员/健康 （状态） and 测速时间
                  // （更新时间） show: 简洁/徽标 keep 状态，
                  // 详细 shows both as rows, 自定义 follows
                  // the checked fields.
                  CardInfoView(
                    style: style!,
                    items: <CardInfoItem>[
                      if (metaLine != null && metaLine!.isNotEmpty)
                        CardInfoItem(
                          field: CardInfoField.status,
                          label: context.pick('成员', 'Members'),
                          value: metaLine!,
                        ),
                      if (timingLine != null && timingLine!.isNotEmpty)
                        CardInfoItem(
                          field: CardInfoField.updatedAt,
                          label: context.pick('测速', 'Probed'),
                          value: timingLine!,
                        ),
                    ],
                  ),
              ],
            ],
          ],
        );
        // One minimum card height on every surface: a card
        // whose style hides fields (or a short single-node
        // card) keeps the same size as its neighbours instead
        // of collapsing; longer names / detail still grow it.
        final Widget sized = ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 64),
          child: body,
        );
        if (onTap == null && onLongPress == null) return sized;
        return InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          borderRadius: BorderRadius.circular(AppRadius.innerCard),
          child: sized,
        );
      },
    );
  }
}
