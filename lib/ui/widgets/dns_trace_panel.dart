/// DNS 追踪 / 解析链诊断面板：输入域名，逐歩看它怎么解析、
/// 最后走哪条路（数据层见 data/dns_trace.dart，每步标注
/// 实测 / 推导 / 未知）。
///
/// 自包含组件，参数与 DiagnosticsPanel 一致（engine +
/// controller）；入口由协调者接线（建议并入工具页诊断区，
/// 与链路追踪同组，不要再开重复入口）。候选域名复用
/// ProbeDomainField 的下拉，不平铺 chips。
library;

import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../../app/l10n.dart';
import '../../core/match_simulator.dart' show parseSimTarget;
import '../../data/app_controller.dart';
import '../../data/dns_trace.dart';
import '../../data/net_diagnostics.dart'
    show
        CustomUnlockTarget,
        customTargetDomain,
        mergedCustomProbeDomains,
        siteEntryForDomain;
import 'diagnostics_panel.dart' show ProbeDomainField;

/// 面板顶部常驻用途说明（一行摘要 + 可展开三点）。用户怕
/// 忘记这功能是干什么的，首次进入就要能直接看到用途。
const String kDnsTracePurposeSummary = '看一个域名是怎么解析的、最后走哪条路：查它用了哪台 DNS 服务器、'
    '拿到的 IP 是真的还是 FakeIP、最后从哪个出口出去。系统解析那一步是本机直连基线（本应用不进 TUN），不是内核 DNS 的答案。';

const String kDnsTracePurposeSummaryEn =
    'See how a domain resolves and where it ends up: which DNS server '
    'it uses, whether the IP it gets is real or a FakeIP, and which '
    'exit it finally leaves through. The system-resolver step is a direct baseline from this device (the app never enters the TUN), not the core DNS answer.';

const List<(String, String)> kDnsTracePurposePointsEn = <(String, String)>[
  (
    'What this does',
    'Enter a domain and walk its resolution chain step by step: which '
        'DNS rule it matches, which DNS server is used, what IP actually '
        'comes back, whether it is a FakeIP or a real IP, which policy '
        'it matches, and which exit pool and node it finally uses.',
  ),
  (
    'When to use it',
    'When a site will not load, traffic that should use a proxy goes '
        'direct (or the reverse), a domestic site gets slow, or you '
        'suspect DNS resolution is off — trace the problem domain here.',
  ),
  (
    'How to read the result',
    'Read top to bottom: first whether the DNS server choice is right, '
        'then the returned IP and FakeIP / real IP, then the matched '
        'rule, and finally the exit. Each step is labelled Measured / '
        'Derived / Unknown: Measured means a real query was sent, '
        'Derived means computed from the current config, and Unknown '
        'means it cannot be decided locally and is not guessed.',
  ),
];

const List<(String, String)> kDnsTracePurposePoints = <(String, String)>[
  (
    '这是干什么的',
    '输入一个域名，逐歩展示它的解析链：命中哪条 DNS 规则、用了哪台 '
        'DNS 服务器、实际解析出什么 IP、是 FakeIP 还是真实 IP、'
        '命中哪条策略、最终走哪个出口池和节点。',
  ),
  (
    '什么时候用它',
    '网站打不开、应该走代理却直连了、国内站变慢、怀疑 DNS 解析'
        '不对劲的时候，拿出问题的域名来查一遍。',
  ),
  (
    '结果怎么看',
    '从上往下看：先看 DNS 服务器选得对不对，再看返回的 IP 和 '
        'FakeIP / 真实 IP，然后看命中的规则，最后看最终出口。'
        '每步标了「实测 / 推导 / 未知」：实测是真的发了查询拿到的，'
        '推导是按当前配置算出来的，未知是本地判不了、不硬猜。',
  ),
];

class DnsTracePanel extends StatefulWidget {
  const DnsTracePanel({
    super.key,
    required this.engine,
    required this.controller,
    this.onOpenMatchSimulator,
    this.initialDomain,
    this.resolver,
  });

  final EngineController engine;
  final AppController controller;

  /// 「在链路追踪中打开」：带域名跳转，由协调者接线到
  /// 策略 → 链路追踪（预填域名）。不给则不显示该按钮。
  final ValueChanged<String>? onOpenMatchSimulator;

  final String? initialDomain;

  /// 实测解析器注入（测试用）；默认走真实查询。
  final DnsTraceResolver? resolver;

  @override
  State<DnsTracePanel> createState() => _DnsTracePanelState();
}

class _DnsTracePanelState extends State<DnsTracePanel> {
  late final TextEditingController _domainController =
      TextEditingController(text: widget.initialDomain ?? '');
  bool _purposeExpanded = false;
  bool _running = false;
  int _generation = 0;
  DnsTraceResult? _result;

  /// 错误文案存中英两份，切换语言时不用重跑就能换语言显示。
  ({String zh, String en})? _error;

  /// 上次 build 时的界面语言；结果文案是数据层按语言生成的
  /// 字符串，语言变了且已有结果时自动按新语言重跑一遍。
  bool? _lastEnglish;

  @override
  void dispose() {
    _generation++;
    _domainController.dispose();
    super.dispose();
  }

  void _cancel() {
    // 底层查询可能仍在后台跑完，结果按代次丢弃，不冒充已停。
    _generation++;
    setState(() {
      _running = false;
      _error = (
        zh: '已取消（后台查询结果已丢弃）',
        en: 'Cancelled (background query results discarded)',
      );
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool english = context.l10n.isEnglish;
    final bool? last = _lastEnglish;
    _lastEnglish = english;
    if (last != null && last != english && _result != null && !_running) {
      // 结果里的五步文案是旧语言的，按新语言重跑（会重新实测）。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_running) _run();
      });
    }
  }

  Future<void> _run() async {
    if (_running) return;
    final parsed = parseSimTarget(_domainController.text);
    if (parsed == null || parsed.domain == null) {
      setState(() {
        _error = (
          zh: '请输入完整域名，例如 openai.com',
          en: 'Enter a full domain, e.g. openai.com',
        );
        _result = null;
      });
      return;
    }
    final String domain = parsed.domain!;
    final int generation = ++_generation;
    setState(() {
      _running = true;
      _error = null;
    });
    try {
      final DnsTraceResult result = await runDnsTrace(
        domain: domain,
        config: widget.engine.compiledConfigForSimulation(),
        profile: widget.engine.profile,
        nodes: widget.engine.nodes,
        connected: widget.engine.connected,
        resolver: widget.resolver,
        isCancelled: () => generation != _generation,
        kernelSelectedNodeId: widget.engine.kernelSelectedNodeId,
        poolMembers: widget.engine.poolMembers,
        english: context.l10n.isEnglish,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _running = false;
        _result = result;
      });
    } on DnsTraceCancelled {
      // 取消时 _cancel 已更新界面，这里什么都不做。
    } catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _running = false;
        _error = (
          zh: '追踪失败：$e',
          en: 'Trace failed: ${e is DnsTraceCancelled ? 'cancelled' : e}',
        );
        _result = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final SkyPalette palette = context.palette;
    final bool stacked = MediaQuery.textScalerOf(context).scale(1) > 1.25 ||
        MediaQuery.sizeOf(context).width < 360;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _purposeCard(context),
        const SizedBox(height: AppSpacing.md),
        if (stacked) ...<Widget>[
          _domainField(context),
          const SizedBox(height: AppSpacing.sm),
          Align(alignment: Alignment.centerRight, child: _runButtons(context)),
        ] else
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(child: _domainField(context)),
              const SizedBox(width: AppSpacing.sm),
              _runButtons(context),
            ],
          ),
        if (_running) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          const LinearProgressIndicator(minHeight: 3),
          const SizedBox(height: AppSpacing.sm),
          Text(
            context.pick('正在推导 DNS 规则、实测解析并判定出口…',
                'Deriving DNS rules, measuring resolution and deciding the exit…'),
            style: AppText.of(context).caption(),
          ),
        ],
        if (_error != null) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          Text(
            context.pick(_error!.zh, _error!.en),
            style:
                TextStyle(color: palette.danger, fontSize: AppType.bodyCompact),
          ),
        ],
        if (!_running && _result == null && _error == null) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(Icons.dns_outlined, size: 22, color: palette.textMuted),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Text(
                  context.pick(
                    '输入域名后点「追踪解析链」，逐歩看 DNS 服务器、'
                        '返回 IP、FakeIP、命中规则与最终出口。',
                    'Enter a domain and tap "Trace resolution chain" to walk '
                        'the DNS server, returned IP, FakeIP, matched rule '
                        'and final exit step by step.',
                  ),
                  style: AppText.of(context).bodySmall(),
                ),
              ),
            ],
          ),
        ],
        if (_result != null) ...<Widget>[
          const SizedBox(height: AppSpacing.lg),
          for (int i = 0; i < _result!.steps.length; i++)
            _stepRow(context, _result!.steps[i],
                last: i == _result!.steps.length - 1),
          if (widget.onOpenMatchSimulator != null) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 44),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () => widget.onOpenMatchSimulator!(_result!.domain),
                icon: const Icon(Icons.travel_explore_outlined, size: 18),
                label: Text(context.pick('在链路追踪中打开', 'Open in trace')),
              ),
            ),
          ],
        ],
      ],
    );
  }

  Widget _purposeCard(BuildContext context) {
    final SkyPalette palette = context.palette;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: palette.background,
        borderRadius: BorderRadius.circular(AppRadius.innerCard),
        border: Border.all(color: palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(Icons.dns_outlined, size: 20, color: palette.primarySolid),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  context.pick(
                      kDnsTracePurposeSummary, kDnsTracePurposeSummaryEn),
                  style: AppText.of(context).bodySmall(),
                ),
              ),
            ],
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 44),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                padding: EdgeInsets.zero,
              ),
              onPressed: () =>
                  setState(() => _purposeExpanded = !_purposeExpanded),
              icon: Icon(
                _purposeExpanded ? Icons.expand_less : Icons.expand_more,
                size: 18,
              ),
              label: Text(_purposeExpanded
                  ? context.pick('收起说明', 'Hide explanation')
                  : context.pick(
                      '什么时候用、结果怎么看', 'When to use it & how to read it')),
            ),
          ),
          if (_purposeExpanded)
            for (int i = 0; i < kDnsTracePurposePoints.length; i++) ...<Widget>[
              Text(
                context.pick(kDnsTracePurposePoints[i].$1,
                    kDnsTracePurposePointsEn[i].$1),
                style: const TextStyle(
                  fontSize: AppType.bodyCompact,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: AppSpacing.xxs),
              Text(
                context.pick(kDnsTracePurposePoints[i].$2,
                    kDnsTracePurposePointsEn[i].$2),
                style: AppText.of(context).bodySmall(),
              ),
              const SizedBox(height: AppSpacing.sm),
            ],
        ],
      ),
    );
  }

  Widget _domainField(BuildContext context) {
    return ProbeDomainField(
      controller: _domainController,
      hintText: context.pick('域名，如 openai.com', 'Domain, e.g. openai.com'),
      // 与链路追踪同一份候选：自定义站点合并展示，一处维护。
      customs: mergedCustomProbeDomains(
        customProbeDomains: widget.controller.settings.customProbeDomains,
        customUnlockTargets: widget.controller.settings.customUnlockTargets,
      ),
      onChanged: (_) => setState(() {}),
      onSubmitted: (_) => _run(),
      onAddCustom: (String domain) {
        widget.controller.updateSettings((settings) {
          if (!settings.customProbeDomains.contains(domain)) {
            settings.customProbeDomains.add(domain);
          }
          final bool represented = siteEntryForDomain(domain) != null ||
              settings.customUnlockTargets.any(
                (CustomUnlockTarget t) => customTargetDomain(t) == domain,
              );
          if (!represented) {
            settings.customUnlockTargets.add(CustomUnlockTarget(
              name: domain,
              url: 'https://$domain',
              enabled: false,
            ));
          }
        });
        setState(() {});
      },
      onDeleteCustom: (String domain) {
        widget.controller.updateSettings((settings) {
          settings.customProbeDomains.remove(domain);
          settings.customUnlockTargets.removeWhere(
            (CustomUnlockTarget t) => customTargetDomain(t) == domain,
          );
        });
        setState(() {});
      },
    );
  }

  Widget _runButtons(BuildContext context) {
    final SkyPalette palette = context.palette;
    final Widget run = FilledButton(
      onPressed: _running ? null : _run,
      style: FilledButton.styleFrom(
        backgroundColor: palette.capsuleSelected,
        foregroundColor: palette.capsuleSelectedText,
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.s22, vertical: AppSpacing.s14),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
      ),
      child: Text(_running
          ? context.pick('追踪中…', 'Tracing…')
          : context.pick('追踪解析链', 'Trace resolution chain')),
    );
    if (!_running) return run;
    return Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.sm,
      children: <Widget>[
        run,
        OutlinedButton(
          onPressed: _cancel,
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(0, 44),
            padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.lg, vertical: AppSpacing.s14),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
          ),
          child: Text(context.pick('取消', 'Cancel')),
        ),
      ],
    );
  }

  Widget _evidencePill(BuildContext context, DnsTraceEvidence evidence) {
    final SkyPalette palette = context.palette;
    final Color color = switch (evidence) {
      DnsTraceEvidence.measured => palette.success,
      DnsTraceEvidence.derived => palette.primarySolid,
      DnsTraceEvidence.unknown => palette.warning,
    };
    return Container(
      padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm, vertical: AppSpacing.xxs),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Text(
        evidence.labelFor(context.l10n.isEnglish),
        style: TextStyle(
          fontSize: AppType.labelLarge,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }

  Widget _stepRow(
    BuildContext context,
    DnsTraceStep step, {
    required bool last,
  }) {
    final SkyPalette palette = context.palette;
    final Color dot = switch (step.ok) {
      true => palette.success,
      false => palette.danger,
      null => palette.textMuted,
    };
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Column(
            children: <Widget>[
              Container(
                width: 13,
                height: 13,
                margin: const EdgeInsets.only(top: AppSpacing.s3),
                decoration: BoxDecoration(
                  color: dot,
                  shape: BoxShape.circle,
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: dot.withValues(alpha: 0.35),
                      blurRadius: 6,
                    ),
                  ],
                ),
              ),
              if (!last)
                Expanded(child: Container(width: 2, color: palette.border)),
            ],
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: last ? 0 : AppSpacing.lg),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Wrap(
                    spacing: AppSpacing.sm,
                    runSpacing: AppSpacing.xs,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      Text(
                        step.title,
                        style: const TextStyle(
                          fontSize: AppType.title,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      _evidencePill(context, step.evidence),
                      if (step.trailing.isNotEmpty)
                        Text(
                          step.trailing,
                          style: TextStyle(
                            fontSize: AppType.bodyCompact,
                            fontWeight: FontWeight.w600,
                            color: dot,
                          ),
                        ),
                    ],
                  ),
                  if (step.detail.isNotEmpty) ...<Widget>[
                    const SizedBox(height: AppSpacing.xxs),
                    Text(step.detail, style: AppText.of(context).bodySmall()),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
