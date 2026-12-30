import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import '../../core/models.dart' as core;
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
/// 策略 / 首页）: a whole round that measured nothing still
/// counts as an attempt, so it reads 已测 · 全部失败 with the
/// next time instead of staying 测速已到期 forever.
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
  if (shown == null) return connected ? '等待首次测速' : '连接后首次测速';
  final String next = nextProbeAt == null
      ? ''
      : nextProbeAt.isAfter(DateTime.now())
          ? ' · ${compact ? '下次' : '下次测速'} ${clock(nextProbeAt)}'
          : ' · 测速已到期';
  return '${clock(shown)} ${compact ? '已测' : '已测速'}'
      '${attemptIsLatest ? ' · 全部失败' : ''}$next';
}

/// Unified pool card header, reused by 代理分组 / 策略出口池 /
/// 首页其他路线 (same non-compact card). Three lines max when collapsed:
/// flag + name + mode chip + latency + chevron; current node ·
/// member count · health; last/next probe (or manual/chain
/// wording). Long names ellipsize on one line — never wrap the
/// card tall or push the latency off-card.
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
  });

  final String name;
  final String modeLabel;
  final Color modeColor;

  /// Current node (or 直连 / 拦截 / 暂无成员） one-line label.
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

  @override
  Widget build(BuildContext context) {
    final String detailLine = <String>[
      if (metaLine != null && metaLine!.isNotEmpty) metaLine!,
      if (timingLine != null && timingLine!.isNotEmpty) timingLine!,
    ].join(' · ');
    final Widget body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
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
                  Row(
                    children: <Widget>[
                      Flexible(
                        child: Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppText.of(context).sectionTitle().copyWith(
                                fontSize: compact
                                    ? AppType.bodyCompact
                                    : AppType.subtitle,
                                fontWeight: FontWeight.w700,
                              ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.s6),
                      TagChip(label: modeLabel, color: modeColor),
                      if (extraBadge != null) ...<Widget>[
                        const SizedBox(width: AppSpacing.s6),
                        TagChip(label: extraBadge!, color: AppColors.neutral),
                      ],
                    ],
                  ),
                  const SizedBox(height: AppSpacing.xxs),
                  // Current node owns its line and ellipsizes alone;
                  // member count / health rides the timing line so a
                  // long node name never truncates it away.
                  Text(
                    currentLabel,
                    maxLines: 1,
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
                Text(
                  latencyText,
                  maxLines: 1,
                  style: AppText.of(context).mono(
                    size: AppType.bodyCompact,
                    color: latencyColor,
                    weight: FontWeight.w700,
                  ),
                ),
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
          ],
        ),
        if (detailLine.isNotEmpty) ...<Widget>[
          const SizedBox(height: AppSpacing.xxs),
          // Full card width, never squeezed between flag and
          // latency: 首页 used to truncate 下次测速 here while
          // 代理 (shorter wording) happened to fit.
          Text(
            detailLine,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppText.of(context).caption(),
          ),
        ],
      ],
    );
    if (onTap == null && onLongPress == null) return body;
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      borderRadius: BorderRadius.circular(AppRadius.innerCard),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: body,
      ),
    );
  }
}
