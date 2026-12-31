/// 出口风险报告的共享浅色展示（定版 A+B）：首页网络卡片的
/// 纯净度圆环 / 命中标签 / 来源状态，出口详情抽屉与工具页
/// 风险面板共用的三卡（出口信息由调用方填充、风险纯净度
/// 进度条 + 全字段分区、泄漏判定卡）。
///
/// 只负责展示 [ExitRiskReport] / [LeakAssessment] 已测到的
/// 数据，不发请求、不改判定口径：未检出只说未检出，证据
/// 不足不给分，泄漏卡只在判定为未见迹象时才是绿卡。
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import '../../data/exit_risk.dart';
import '../../data/network_info.dart';

/// 纯净度分数颜色（与等级阈值同口径：85/70/50）。
Color purityScoreColor(BuildContext context, int? score) {
  if (score == null) return context.palette.textMuted;
  if (score >= 85) return context.palette.success;
  if (score >= 70) return context.palette.primarySolid;
  if (score >= 50) return context.palette.warning;
  return context.palette.danger;
}

/// 浅色详情卡：白/奶油面 + 发丝边框 + 标题行，可带状态色
/// 淡染（泄漏绿卡 / 疑似黄卡）。窄屏大字号下内容全宽换行，
/// 靠外层滚动，不截断。
class DetailLightCard extends StatelessWidget {
  const DetailLightCard({
    super.key,
    required this.title,
    required this.child,
    this.icon,
    this.tint,
  });

  final String title;
  final IconData? icon;
  final Widget child;

  /// 状态淡染色（背景 8% + 边框 35%）；null 为普通浅卡。
  final Color? tint;

  @override
  Widget build(BuildContext context) {
    final Color? tint = this.tint;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.cardPadding),
      decoration: BoxDecoration(
        color: tint == null
            ? context.palette.surface
            : Color.alphaBlend(
                tint.withValues(alpha: 0.08), context.palette.surface),
        borderRadius: BorderRadius.circular(AppRadius.card),
        border: Border.all(
          color: tint == null
              ? context.palette.border
              : tint.withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              if (icon != null) ...<Widget>[
                Icon(icon,
                    size: 18, color: tint ?? context.palette.primarySolid),
                const SizedBox(width: AppSpacing.sm),
              ],
              Expanded(
                child: Text(
                  title,
                  style: AppText.of(context)
                      .body()
                      .copyWith(fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          child,
        ],
      ),
    );
  }
}

/// 纯净度进度圆环：分数居中，环弧 = 分数/100；无分时空环
/// + 「—」，不拿 0 冒充。检测中由调用方传 [loading] 显示
/// 转圈小指示，环本身不假装有进度。
class PurityRing extends StatelessWidget {
  const PurityRing({
    super.key,
    required this.score,
    this.loading = false,
    this.size = 92,
  });

  final int? score;
  final bool loading;
  final double size;

  @override
  Widget build(BuildContext context) {
    final Color color = purityScoreColor(context, score);
    // 大字号时圆环跟着长大，环内分数/标签不溢出。
    final double effectiveSize =
        size * MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.5);
    return Semantics(
      label: score == null
          ? context.pick('纯净度暂无分数', 'Purity score unavailable')
          : context.pick('纯净度 $score 分', 'Purity score $score'),
      child: SizedBox(
        width: effectiveSize,
        height: effectiveSize,
        child: Stack(
          alignment: Alignment.center,
          children: <Widget>[
            CustomPaint(
              size: Size.square(effectiveSize),
              painter: _PurityRingPainter(
                fraction: (score ?? 0) / 100,
                color: color,
                track: context.palette.borderStrong,
              ),
            ),
            Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (loading && score == null)
                  const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2.5),
                  )
                else
                  Text(
                    score?.toString() ?? '—',
                    style: AppText.of(context)
                        .numeric(size: AppType.heroSmall, color: color),
                  ),
                Text(
                  context.pick('纯净度', 'Purity'),
                  style: AppText.of(context).caption(),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _PurityRingPainter extends CustomPainter {
  const _PurityRingPainter({
    required this.fraction,
    required this.color,
    required this.track,
  });

  final double fraction;
  final Color color;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    const double stroke = 9;
    final Rect rect = Offset.zero & size;
    final Rect arcRect = rect.deflate(stroke / 2 + 1);
    final Paint trackPaint = Paint()
      ..color = track
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke;
    canvas.drawArc(arcRect, 0, math.pi * 2, false, trackPaint);
    if (fraction <= 0) return;
    final Paint valuePaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(
      arcRect,
      -math.pi / 2,
      math.pi * 2 * fraction.clamp(0, 1),
      false,
      valuePaint,
    );
  }

  @override
  bool shouldRepaint(_PurityRingPainter old) =>
      old.fraction != fraction || old.color != color || old.track != track;
}

/// 风险纯净度进度条（详情卡头）：大分数 + 等级 + 进度条 +
/// 类型与自算口径说明。无分时进度条为空并明示原因。
class PurityProgressBar extends StatelessWidget {
  const PurityProgressBar({super.key, required this.report});

  final ExitRiskReport report;

  @override
  Widget build(BuildContext context) {
    final int? score = report.score;
    final Color color = purityScoreColor(context, score);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: <Widget>[
            Text(
              score?.toString() ?? '—',
              style: AppText.of(context).numeric(size: 34, color: color),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                child: Text(
                  score == null
                      ? context.pick('证据不足，不给分', 'Not enough evidence')
                      : '${report.grade} · '
                          '${context.pick('纯净度参考分', 'Purity reference score')}',
                  style: AppText.of(context)
                      .body()
                      .copyWith(fontWeight: FontWeight.w700),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        Semantics(
          label: score == null
              ? context.pick('纯净度暂无分数', 'Purity score unavailable')
              : context.pick('纯净度 $score 分', 'Purity score $score'),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.pill),
            child: LinearProgressIndicator(
              value: score == null ? 0 : score / 100,
              minHeight: 10,
              backgroundColor: context.palette.surfaceMuted,
              valueColor: AlwaysStoppedAnimation<Color>(color),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          context.pick(
            '类型：${report.derivedTypeLabel}。分数为本应用按扣分表自算，'
                '未检出不等于干净/住宅。',
            'Type: ${report.derivedTypeLabel}. Self-calculated; '
                'not detected does not mean clean.',
          ),
          style: AppText.of(context).bodySmall(),
        ),
        if (score == null && report.scoreBlockedReason != null) ...<Widget>[
          const SizedBox(height: AppSpacing.xs),
          Text(
            report.scoreBlockedReason!,
            style: AppText.of(context)
                .bodySmall()
                .copyWith(color: context.palette.warning),
          ),
        ],
      ],
    );
  }
}

/// 小标签（机房扣分 / 未见泄漏 / 3源 等）：淡染底 + 状态色字。
class RiskTagChip extends StatelessWidget {
  const RiskTagChip({super.key, required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: Color.alphaBlend(
            color.withValues(alpha: 0.12), context.palette.surface),
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: AppType.label,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

/// VPN / 代理 / Tor 三项命中标签：检出带命中比例，未检出与
/// 暂时没查到分开说，不把没查到说成未检出。
class ExitRiskHitChips extends StatelessWidget {
  const ExitRiskHitChips({super.key, required this.report});

  final ExitRiskReport report;

  @override
  Widget build(BuildContext context) {
    Widget chip(ExitRiskSignal signal, String name) {
      final ExitRiskVote vote = report.votes[signal]!;
      final (String text, Color color) = switch (vote.state) {
        ExitRiskTriState.hit => (
            '$name ${context.pick('检出', 'detected')} '
                '${vote.hits}/${vote.answered}',
            context.palette.warning,
          ),
        ExitRiskTriState.notDetected => (
            '$name ${context.pick('未检出', 'not detected')} '
                '0/${vote.answered}',
            context.palette.success,
          ),
        ExitRiskTriState.unknown => (
            '$name ${context.pick('暂时没查到', 'unavailable')}',
            context.palette.textMuted,
          ),
      };
      return RiskTagChip(label: text, color: color);
    }

    return Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.sm,
      children: <Widget>[
        chip(ExitRiskSignal.vpn, 'VPN'),
        chip(ExitRiskSignal.proxy, context.pick('代理', 'Proxy')),
        chip(ExitRiskSignal.tor, 'Tor'),
      ],
    );
  }
}

/// 各数据源状态小标签：查到打勾，失败明示原因（冷却/没填
/// key/超时…），不悄悄少一家。
class ExitRiskSourceChips extends StatelessWidget {
  const ExitRiskSourceChips({super.key, required this.report});

  final ExitRiskReport report;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.sm,
      children: <Widget>[
        for (final ExitRiskSourceAnswer s in report.sources)
          RiskTagChip(
            label: s.ok
                ? '${s.sourceLabel} ✓'
                : '${s.sourceLabel} · ${exitRiskSourceErrorShort(context, s)}',
            color: s.ok ? context.palette.success : context.palette.warning,
          ),
      ],
    );
  }
}

/// 来源失败的短标签（卡片标签用）；完整说明见
/// [exitRiskSourceErrorLabel]。
String exitRiskSourceErrorShort(BuildContext context, ExitRiskSourceAnswer s) {
  return switch (s.errorKind) {
    'cooldown' => context.pick('冷却中', 'cooling down'),
    'noKey' => context.pick('没填 key', 'no key'),
    'auth' => context.pick('key 无效/额度', 'key/quota'),
    'timeout' => context.pick('超时', 'timed out'),
    'parse' => context.pick('格式异常', 'bad format'),
    _ => context.pick('暂时没查到', 'unavailable'),
  };
}

/// 来源失败的完整说明（数据源分区用）。
String exitRiskSourceErrorLabel(BuildContext context, ExitRiskSourceAnswer s) {
  return switch (s.errorKind) {
    'cooldown' =>
      context.pick('限流冷却中，暂时没查到（不重试，稍后再测）', 'Rate-limited, cooling down'),
    'noKey' => context.pick(
        '已勾选但没填 key，暂时没查到（设置里填 ipapi.is 免费 key）', 'Selected but no key set'),
    'auth' => context.pick('key 无效或额度用完（${s.statusCode ?? ''}），检查设置里的 key',
        'Key invalid or quota exhausted'),
    'timeout' => context.pick('超时，暂时没查到', 'Timed out'),
    'parse' => context.pick('返回格式异常，暂时没查到', 'Bad response format'),
    _ => context.pick(
        '暂时没查到（${s.errorKind ?? 'http'}'
            '${s.statusCode == null ? '' : ' ${s.statusCode}'}）',
        'Unavailable (${s.errorKind ?? 'http'})',
      ),
  };
}

/// 泄漏判定卡：未见迹象才是绿卡；疑似黄卡、部分未测/无法
/// 判定中性卡，预计直连/拦截主色卡。结论与逐项依据全展示。
class LeakVerdictCard extends StatelessWidget {
  const LeakVerdictCard({super.key, required this.leak});

  final LeakAssessment? leak;

  @override
  Widget build(BuildContext context) {
    final LeakAssessment? leak = this.leak;
    final Color tint = switch (leak?.level) {
      LeakBadgeLevel.ok => context.palette.success,
      LeakBadgeLevel.suspect => context.palette.warning,
      LeakBadgeLevel.expectedDirect ||
      LeakBadgeLevel.expectedBlock =>
        context.palette.primarySolid,
      _ => context.palette.textMuted,
    };
    return DetailLightCard(
      title: context.pick('泄漏判定', 'Leak check'),
      icon: switch (leak?.level) {
        LeakBadgeLevel.ok => Icons.verified_outlined,
        LeakBadgeLevel.suspect => Icons.warning_amber_outlined,
        _ => Icons.shield_outlined,
      },
      tint: tint,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            leak?.headline ?? context.pick('未知', 'Unknown'),
            style: AppText.of(context).body().copyWith(
                  fontWeight: FontWeight.w700,
                  color: tint,
                ),
          ),
          if (leak != null)
            for (final LeakFinding finding in leak.findings)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.xs),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Icon(
                      finding.suspect
                          ? Icons.warning_amber_outlined
                          : finding.info
                              ? Icons.info_outline
                              : Icons.check_circle_outline,
                      size: 16,
                      color: finding.suspect
                          ? context.palette.warning
                          : context.palette.textSecondary,
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Expanded(
                      child: Text(
                        finding.detail,
                        style: AppText.of(context).bodySmall(),
                      ),
                    ),
                  ],
                ),
              ),
        ],
      ),
    );
  }
}

/// 报告全字段分区：匿名与代理 / 网络类型 / 滥用与声誉 /
/// 纯净度扣分明细 / 数据源。所有字段行常驻渲染——填了
/// ipapi.is key 后它补的字段（VPN 服务商 / 滥用分 / 爬虫 /
/// 主机名等）自动进对应区，没填时明示暂时没查到，不丢字段。
class ExitRiskReportSections extends StatelessWidget {
  const ExitRiskReportSections({super.key, required this.report});

  final ExitRiskReport report;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _section(context, '匿名与代理', <Widget>[
          _signalRow(context, ExitRiskSignal.tor),
          _signalRow(context, ExitRiskSignal.vpn),
          _fieldRow(
            context,
            'VPN 服务商',
            report.fieldValues((ExitRiskSourceAnswer s) => s.vpnService),
          ),
          _signalRow(context, ExitRiskSignal.proxy),
          _signalRow(context, ExitRiskSignal.relay),
        ]),
        _section(context, '网络类型', <Widget>[
          _fieldRow(context, '类型（综合判定）', <({String source, String value})>[
            (source: '综合', value: report.derivedTypeLabel),
          ]),
          _fieldRow(
            context,
            '类型（各家原文）',
            report.fieldValues((ExitRiskSourceAnswer s) => s.typeLabel),
          ),
          _signalRow(context, ExitRiskSignal.datacenter),
          _signalRow(context, ExitRiskSignal.mobile),
          _fieldRow(
            context,
            '运营商 / 组织',
            report.fieldValues((ExitRiskSourceAnswer s) => s.operatorName),
          ),
          _fieldRow(
            context,
            'ASN',
            report.fieldValues((ExitRiskSourceAnswer s) => s.asnLabel),
          ),
          _fieldRow(
            context,
            '主机名',
            report.fieldValues((ExitRiskSourceAnswer s) => s.hostname),
          ),
          _fieldRow(
            context,
            '国家 / 地区',
            report.fieldValues((ExitRiskSourceAnswer s) => s.countryLabel),
          ),
        ]),
        _section(context, '滥用与声誉', <Widget>[
          _signalRow(context, ExitRiskSignal.abuser),
          _fieldRow(
            context,
            '滥用分',
            report.fieldValues((ExitRiskSourceAnswer s) => s.abuserScoreLabel),
          ),
          _signalRow(context, ExitRiskSignal.crawler),
          _fieldRow(
            context,
            '各家风险分',
            <({String source, String value})>[
              for (final ExitRiskSourceAnswer s in report.sources)
                if (s.ok && s.providerScore != null)
                  (
                    source: s.sourceLabel,
                    value:
                        '${s.providerScoreLabel ?? '风险分'} ${s.providerScore}/100',
                  ),
            ],
          ),
        ]),
        _section(context, '纯净度扣分明细', <Widget>[
          if (report.score == null)
            _plainRow(
              context,
              '不给分',
              report.scoreBlockedReason ?? '证据不足',
            )
          else ...<Widget>[
            _plainRow(context, '起始分', '100'),
            if (report.deductions.isEmpty)
              _plainRow(
                context,
                '扣分项',
                context.pick(
                    '无扣分项（未检出不等于干净）', 'No deductions (not detected ≠ clean)'),
              ),
            for (final ExitRiskDeduction d in report.deductions)
              _plainRow(context, d.label, '${d.points} · ${d.detail}'),
            _plainRow(
              context,
              '纯净度参考分',
              '${report.score} · ${report.grade}（本应用自算，非官方分）',
            ),
          ],
        ]),
        _section(context, '数据源', <Widget>[
          if (report.sources.isEmpty) _plainRow(context, '数据源', '暂时没查到（未配置）'),
          for (final ExitRiskSourceAnswer s in report.sources)
            _plainRow(
              context,
              s.sourceLabel,
              s.ok
                  ? '查到 · 回答 ${s.answeredSignals} 项信号'
                      '${s.confidenceLabel == null ? '' : ' · 置信度 ${s.confidenceLabel}'}'
                  : exitRiskSourceErrorLabel(context, s),
            ),
        ]),
      ],
    );
  }

  Widget _section(BuildContext context, String title, List<Widget> rows) {
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            context.tr(title),
            style: AppText.of(context)
                .body()
                .copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: AppSpacing.xs),
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.xs,
            ),
            decoration: BoxDecoration(
              color: context.palette.surfaceMuted,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: context.palette.border),
            ),
            child: Column(children: rows),
          ),
        ],
      ),
    );
  }

  Widget _rowShell(BuildContext context, String label, Widget value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 104,
            child: Text(
              context.tr(label),
              style: AppText.of(context)
                  .bodySmall()
                  .copyWith(fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(child: value),
        ],
      ),
    );
  }

  Widget _plainRow(BuildContext context, String label, String value) {
    return _rowShell(
      context,
      label,
      Text(value, style: AppText.of(context).bodySmall()),
    );
  }

  /// 文本字段：有值逐家列（分歧全列），没值标暂时没查到。
  Widget _fieldRow(
    BuildContext context,
    String label,
    List<({String source, String value})> values,
  ) {
    if (values.isEmpty) {
      return _plainRow(
          context, label, context.pick('暂时没查到', 'Not available yet'));
    }
    final Set<String> distinct =
        values.map((({String source, String value}) v) => v.value).toSet();
    return _rowShell(
      context,
      label,
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          for (final ({String source, String value}) v in values)
            Text(
              distinct.length > 1 || values.length > 1
                  ? '${v.value}（${v.source}）'
                  : v.value,
              style: AppText.of(context).bodySmall(),
            ),
          if (distinct.length > 1)
            Text(
              context.pick('各家说法不一致，已全部列出', 'Sources disagree; all shown'),
              style: AppText.of(context)
                  .caption()
                  .copyWith(color: context.palette.warning),
            ),
        ],
      ),
    );
  }

  /// 信号行：三态 + 命中比例 + 置信度 + 来源名单。
  Widget _signalRow(BuildContext context, ExitRiskSignal signal) {
    final ExitRiskVote vote = report.votes[signal]!;
    final String label = kExitRiskSignalLabels[signal]!;
    final (String stateText, Color color) = switch (vote.state) {
      ExitRiskTriState.hit => (
          context.pick('检出 ${vote.hits}/${vote.answered}',
              'Detected ${vote.hits}/${vote.answered}'),
          context.palette.warning,
        ),
      ExitRiskTriState.notDetected => (
          context.pick(
              '未检出 0/${vote.answered}', 'Not detected 0/${vote.answered}'),
          context.palette.success,
        ),
      ExitRiskTriState.unknown => (
          context.pick('暂时没查到', 'Not available yet'),
          context.palette.textMuted,
        ),
    };
    final List<String> detail = <String>[
      if (vote.hitSources.isNotEmpty)
        context.pick('检出：${vote.hitSources.join('、')}',
            'Hit: ${vote.hitSources.join(', ')}'),
      if (vote.missSources.isNotEmpty)
        context.pick('未检出：${vote.missSources.join('、')}',
            'Miss: ${vote.missSources.join(', ')}'),
      if (vote.answered > 0)
        context.pick('置信度 ${vote.confidence}', 'Confidence ${vote.confidence}'),
      if (vote.disagrees) context.pick('各家分歧', 'Sources disagree'),
    ];
    return _rowShell(
      context,
      label,
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            stateText,
            style: AppText.of(context)
                .bodySmall()
                .copyWith(color: color, fontWeight: FontWeight.w700),
          ),
          if (detail.isNotEmpty)
            Text(
              detail.join(' · '),
              style: AppText.of(context).caption(),
            ),
        ],
      ),
    );
  }
}
