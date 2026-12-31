/// 出口风险检测面板（工具页「诊断与测速」入口）。
///
/// 流程：选出口池（默认出口/任意池/直连/实际路线）→ 点
/// 开始才测：先经所选池测出出口 IP（IPv4/IPv6 可切换），
/// 再按设置勾选的数据源查风险——默认无 key 三家投票，
/// ipapi.is 填免费 key 勾选后加入补全字段。查询全程经所选池探针凭据 + HTTPS，不在后台
/// 自动跑。
///
/// 展示学 Bettbox 的分组等级（总分+等级在上、分组明细在
/// 下），但不生成「干净」结论：统一字段全展示——类型 /
/// VPN 及服务商 / 代理 / Tor / 中继 / 机房 / 移动 / 滥用
/// 标记与滥用分 / 爬虫 / 主机名 / 运营商 / ASN / 国家 /
/// 各家风险分 / 置信度 / 命中比例 / 扣分明细 / 数据源
/// 状态。有数据显示数据并标注来源，没数据标「未检出」
/// （信号）或「暂时没查到」（文本字段），多源分歧逐家
/// 列明，不丢字段、不悄悄挑一个。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../../app/l10n.dart';
import '../../core/models.dart' show ExitPool;
import '../../core/probe_auth.dart';
import '../../data/app_controller.dart';
import '../../data/exit_risk.dart';
import '../../data/exit_risk_keys.dart';
import '../../data/network_info.dart';
import 'exit_risk_report_view.dart';
import 'section_card.dart';

/// 测试注入：测出口快照。
typedef ExitRiskSnapshotFetcher = Future<NetworkSnapshot> Function({
  required int proxyPort,
  required String username,
  String? password,
});

class ExitRiskPanel extends StatefulWidget {
  const ExitRiskPanel({
    super.key,
    required this.engine,
    required this.controller,
    this.resolver,
    this.keyStore,
    this.snapshotFetcher,
    this.riskGet,
    this.embedded = false,
  });

  final EngineController engine;
  final AppController controller;
  final ExitRiskResolver? resolver;
  final ExitRiskKeyStore? keyStore;
  final ExitRiskSnapshotFetcher? snapshotFetcher;

  /// 测试注入的风险查询传输；生产按所选池绑定。
  final RiskHttpGet? riskGet;
  final bool embedded;

  @override
  State<ExitRiskPanel> createState() => _ExitRiskPanelState();
}

enum _ExitKind { pool, direct, actual }

class _ExitChoice {
  const _ExitChoice({
    required this.kind,
    required this.label,
    this.poolId,
    this.enabled = true,
    this.note,
  });

  final _ExitKind kind;
  final String label;
  final String? poolId;
  final bool enabled;
  final String? note;

  String get key => switch (kind) {
        _ExitKind.pool => 'pool:$poolId',
        _ExitKind.direct => 'direct',
        _ExitKind.actual => 'actual',
      };
}

class _ExitRiskPanelState extends State<ExitRiskPanel> {
  String? _selectedExitKey;
  bool _running = false;
  String? _progress;
  String? _error;
  NetworkSnapshot? _snapshot;
  String? _snapshotExitLabel;
  String? _selectedIp;
  ExitRiskReport? _report;
  int _generation = 0;

  EngineController get _engine => widget.engine;
  List<String> get _enabledSources =>
      sanitizeExitRiskSourceIds(widget.controller.settings.exitRiskSources);

  String get _enabledLabels => <String>[
        for (final ExitRiskSourcePreset preset in kExitRiskSourcePresets)
          if (_enabledSources.contains(preset.id)) preset.label,
      ].join(' + ');

  bool get _lanSharesMixed {
    final settings = widget.controller.settings;
    final bool authIncomplete =
        settings.lanUsername.trim().isEmpty || settings.lanPassword.isEmpty;
    return settings.lanShareEnabled &&
        !authIncomplete &&
        settings.lanPort >= 1 &&
        settings.lanPort <= 65535 &&
        _engine.profile.mixedPort > 0 &&
        settings.lanPort == _engine.profile.mixedPort;
  }

  @override
  void initState() {
    super.initState();
    _engine.addListener(_onExternalChange);
    widget.controller.addListener(_onExternalChange);
  }

  @override
  void dispose() {
    _engine.removeListener(_onExternalChange);
    widget.controller.removeListener(_onExternalChange);
    super.dispose();
  }

  void _onExternalChange() {
    if (mounted && !_running) setState(() {});
  }

  List<_ExitChoice> _choices(BuildContext context) {
    final profile = _engine.profile;
    final List<ExitPool> pools = profile.pools;
    final _ExitChoice direct = _ExitChoice(
      kind: _ExitKind.direct,
      label: context.pick('直连（本机）', 'Direct (this device)'),
      note: context.pick(
          '测本机真实出口，不经代理池', 'Measures the real local exit, bypassing pools'),
    );
    if (_lanSharesMixed) {
      final String reason = context.pick(
        '局域网共享占用混合端口，探针用户未下发，不可选池',
        'LAN sharing occupies the mixed port; pools unavailable',
      );
      return <_ExitChoice>[
        _ExitChoice(
          kind: _ExitKind.actual,
          label: context.pick('实际路线', 'Actual route'),
          note: context.pick(
              '只能测当前分流的实际路线', 'Only the actual routed path can be measured'),
        ),
        direct,
        for (final ExitPool pool in pools)
          _ExitChoice(
            kind: _ExitKind.pool,
            label: pool.name,
            poolId: pool.id,
            enabled: false,
            note: reason,
          ),
      ];
    }
    if (!_engine.connected) {
      return <_ExitChoice>[
        direct,
        for (final ExitPool pool in pools)
          _ExitChoice(
            kind: _ExitKind.pool,
            label: pool.name,
            poolId: pool.id,
            enabled: false,
            note: context.pick(
                '未连接，无法按出口池检测', 'Not connected; pools unavailable'),
          ),
      ];
    }
    if (profile.mixedPort <= 0) {
      return <_ExitChoice>[
        direct,
        for (final ExitPool pool in pools)
          _ExitChoice(
            kind: _ExitKind.pool,
            label: pool.name,
            poolId: pool.id,
            enabled: false,
            note: context.pick(
                '混合端口关闭，无法按出口池检测', 'Mixed port off; pools unavailable'),
          ),
      ];
    }
    final ExitPool? finalPool = profile.finalDirect
        ? null
        : (profile.poolById(profile.finalPoolId) ??
            (pools.isEmpty ? null : pools.first));
    return <_ExitChoice>[
      if (profile.finalDirect)
        _ExitChoice(
          kind: _ExitKind.direct,
          label: context.pick(
              '默认出口 · 直连（本机）', 'Default exit · Direct (this device)'),
          note: context.pick('默认出口为直连', 'The default exit is direct'),
        )
      else if (finalPool != null)
        _ExitChoice(
          kind: _ExitKind.pool,
          label: '${context.pick('默认出口', 'Default exit')} · ${finalPool.name}',
          poolId: finalPool.id,
        ),
      for (final ExitPool pool in pools)
        if (pool.id != finalPool?.id)
          _ExitChoice(kind: _ExitKind.pool, label: pool.name, poolId: pool.id),
      if (!profile.finalDirect) direct,
      _ExitChoice(
        kind: _ExitKind.actual,
        label: context.pick('实际路线（按分流规则）', 'Actual route (by routing rules)'),
        note: context.pick(
            '不指定池，按当前分流规则测', 'No pool pinned; follows routing rules'),
      ),
    ];
  }

  _ExitChoice _selected(List<_ExitChoice> choices) {
    for (final _ExitChoice c in choices) {
      if (c.key == _selectedExitKey && c.enabled) return c;
    }
    return choices.firstWhere((_ExitChoice c) => c.enabled,
        orElse: () => choices.first);
  }

  ({int port, String username, String? password}) _route(_ExitChoice choice) {
    final settings = widget.controller.settings;
    if (choice.kind == _ExitKind.direct || !_engine.connected) {
      return (port: 0, username: kLocalProxyUsername, password: null);
    }
    final int port = _engine.profile.mixedPort;
    if (_lanSharesMixed) {
      return (
        port: port,
        username: settings.lanUsername.trim(),
        password: settings.lanPassword,
      );
    }
    return switch (choice.kind) {
      _ExitKind.pool => (
          port: port,
          username: probeUsernameForPool(choice.poolId!),
          password: probePassword,
        ),
      _ExitKind.actual => (
          port: port,
          username: kLocalProxyUsername,
          password: localProxyPassword,
        ),
      _ExitKind.direct => (
          port: 0,
          username: kLocalProxyUsername,
          password: null
        ),
    };
  }

  List<String> get _ips {
    final NetworkSnapshot? snap = _snapshot;
    if (snap == null) return const <String>[];
    final List<String> ips = <String>[];
    final String? main = snap.exit?.ip;
    if (main != null && main.isNotEmpty) ips.add(main);
    final String? v6 = snap.ipv6Exit;
    if (v6 != null && v6.isNotEmpty && !ips.contains(v6)) ips.add(v6);
    return ips;
  }

  Future<void> _start(_ExitChoice choice, {bool forceRisk = false}) async {
    final int gen = ++_generation;
    final route = _route(choice);
    setState(() {
      _running = true;
      _error = null;
      _progress = context.pick('正在经所选出口测 IP…', 'Measuring exit IP…');
    });
    try {
      final NetworkSnapshot snap = await (widget.snapshotFetcher?.call(
            proxyPort: route.port,
            username: route.username,
            password: route.password,
          ) ??
          fetchNetworkSnapshot(
            proxyPort: route.port,
            username: route.username,
            password: route.password,
          ));
      if (!mounted || gen != _generation) return;
      setState(() {
        _snapshot = snap;
        _snapshotExitLabel = choice.label;
        _selectedIp = _ips.isEmpty ? null : _ips.first;
        _report = null;
      });
      if (_selectedIp == null) {
        setState(() {
          _running = false;
          _progress = null;
          _error = snap.error ??
              context.pick('没测到出口 IP，无法查风险（先确认连接/池可用）',
                  'No exit IP measured; cannot check risk');
        });
        return;
      }
      await _checkRisk(choice, _selectedIp!, gen: gen, force: forceRisk);
    } catch (_) {
      if (!mounted || gen != _generation) return;
      setState(() {
        _running = false;
        _progress = null;
        _error = context.pick('出口检测失败，可重试', 'Exit measurement failed; retry');
      });
    }
  }

  Future<void> _checkRisk(_ExitChoice choice, String ip,
      {required int gen, bool force = false}) async {
    final route = _route(choice);
    setState(() {
      _running = true;
      _progress = context.pick('勾选的数据源同时查询中，等齐合并…',
          'Querying selected sources, merging when all return…');
    });
    String? ipapiKey;
    if (_enabledSources.contains('ipapi')) {
      final ExitRiskKeyStore store = widget.keyStore ?? exitRiskKeyStore;
      ipapiKey = await store.read(ExitRiskKeyKind.ipapi);
    }
    final RiskHttpGet get = widget.riskGet ??
        proxiedRiskHttpGet(
          proxyPort: route.port,
          username: route.username,
          password: route.password,
        );
    final ExitRiskReport report =
        await (widget.resolver ?? exitRiskResolver).check(
      ip,
      enabledSourceIds: _enabledSources,
      get: get,
      ipapiKey: ipapiKey,
      forceRefresh: force,
    );
    if (!mounted || gen != _generation) return;
    setState(() {
      _report = report;
      _running = false;
      _progress = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final List<_ExitChoice> choices = _choices(context);
    final _ExitChoice selected = _selected(choices);
    final Widget body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          context.pick(
            '干什么：看出口 IP 被各家数据库标成机房/VPN/代理/Tor/滥用的情况。'
                '什么时候用：注册老被风控、验证码特别多，或换节点前后对比。'
                '怎么看：先看等级与扣分明细，再看每项命中比例；'
                '「未检出」只是这几家没查到，不等于干净。',
            'What: how databases label your exit IP. When: signup '
                'risk checks or comparing nodes. Read the grade and '
                'deductions first; not detected does not mean clean.',
          ),
          style: AppText.of(context).bodySmall().copyWith(height: 1.45),
        ),
        const SizedBox(height: AppSpacing.md),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: <Widget>[
            for (final _ExitChoice choice in choices)
              ChoiceChip(
                key: ValueKey<String>('exit-risk-exit-${choice.key}'),
                label: Text(choice.label),
                selected: choice.key == selected.key,
                onSelected: choice.enabled && !_running
                    ? (_) => setState(() => _selectedExitKey = choice.key)
                    : null,
              ),
          ],
        ),
        if (selected.note != null) ...<Widget>[
          const SizedBox(height: AppSpacing.xs),
          Text(selected.note!, style: AppText.of(context).caption()),
        ],
        const SizedBox(height: AppSpacing.sm),
        Text(
          context.pick(
            '当前数据源：$_enabledLabels（设置里勾选；ipapi.is 填免费 key 后加入补字段）',
            'Sources: $_enabledLabels (toggle in Settings)',
          ),
          style: AppText.of(context).caption(),
        ),
        const SizedBox(height: AppSpacing.md),
        FilledButton.icon(
          key: const ValueKey<String>('exit-risk-start'),
          style: FilledButton.styleFrom(
            minimumSize: const Size.fromHeight(48),
            backgroundColor: context.palette.primarySolid,
            foregroundColor: context.palette.onPrimary,
          ),
          onPressed: _running ? null : () => _start(selected),
          icon: _running
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.shield_outlined, size: 18),
          label: Text(_running
              ? (_progress ?? context.pick('检测中…', 'Checking…'))
              : context.pick('开始检测', 'Start check')),
        ),
        if (_error != null) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          Text(
            _error!,
            style: AppText.of(context)
                .bodySmall()
                .copyWith(color: context.palette.warning),
          ),
        ],
        if (_ips.length > 1) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          _ipTabs(context, selected),
        ],
        if (_report != null) ...<Widget>[
          const SizedBox(height: AppSpacing.lg),
          _reportView(context, _report!, selected),
        ],
      ],
    );
    if (widget.embedded) return body;
    return SectionCard(
      title: context.pick('出口风险检测', 'Exit risk check'),
      accentColor: context.palette.primarySolid,
      child: body,
    );
  }

  // -- 报告展示 -----------------------------------------------------------

  /// IPv4 / IPv6 页签（与出口详情抽屉同形态）：切栈即按
  /// 该栈出口 IP 重新查风险（解析器缓存内不重复请求）。
  Widget _ipTabs(BuildContext context, _ExitChoice selected) {
    Widget option(String ip) {
      final bool isSelected = ip == _selectedIp;
      final String family = ip.contains(':') ? 'IPv6' : 'IPv4';
      return Expanded(
        child: Semantics(
          button: true,
          selected: isSelected,
          label: '$family $ip',
          child: InkWell(
            key: ValueKey<String>('exit-risk-ip-$ip'),
            borderRadius: BorderRadius.circular(AppRadius.pill),
            onTap: _running || isSelected
                ? null
                : () {
                    setState(() => _selectedIp = ip);
                    _checkRisk(selected, ip, gen: ++_generation);
                  },
            child: Container(
              constraints: const BoxConstraints(minHeight: 48),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md, vertical: AppSpacing.sm),
              decoration: BoxDecoration(
                color: isSelected
                    ? context.palette.primarySolid
                    : context.palette.surface,
                borderRadius: BorderRadius.circular(AppRadius.pill),
                border: Border.all(color: context.palette.border),
              ),
              child: Text(
                family,
                style: AppText.of(context).body().copyWith(
                      fontWeight: FontWeight.w700,
                      color: isSelected
                          ? context.palette.onPrimary
                          : context.palette.textPrimary,
                    ),
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(AppSpacing.xs),
      decoration: BoxDecoration(
        color: context.palette.capsuleTrack,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(color: context.palette.border),
      ),
      child: Row(
        children: <Widget>[
          for (int i = 0; i < _ips.length; i++) ...<Widget>[
            if (i > 0) const SizedBox(width: AppSpacing.sm),
            option(_ips[i]),
          ],
        ],
      ),
    );
  }

  /// 报告三卡（浅色定版，与出口详情抽屉同形态）：出口信息 /
  /// 风险与纯净度（进度条 + 全字段分区）/ 泄漏判定。
  Widget _reportView(
      BuildContext context, ExitRiskReport report, _ExitChoice choice) {
    final DateTime at = report.fetchedAt;
    String two(int v) => v.toString().padLeft(2, '0');
    final String time =
        '${at.month}/${at.day} ${two(at.hour)}:${two(at.minute)}';
    final NetworkSnapshot? snap = _snapshot;
    final ExitIpDetail? detail = snap == null
        ? null
        : (snap.exit?.ip == report.ip
            ? snap.exit
            : (snap.ipv6ExitDetail?.ip == report.ip
                ? snap.ipv6ExitDetail
                : null));
    final LeakAssessment? leak = snap == null
        ? null
        : assessExitLeak(
            connected: _engine.connected,
            expectsDirect: choice.kind == _ExitKind.direct,
            measuredViaPool: choice.kind != _ExitKind.direct &&
                _engine.connected &&
                _engine.profile.mixedPort > 0,
            poolSelected: choice.kind == _ExitKind.pool,
            snapshot: snap,
            ipv6Mode: widget.controller.settings.ipv6Mode,
            chinese: !context.l10n.isEnglish,
          );
    final bool hasIpapi = report.configuredSourceIds.contains('ipapi');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        DetailLightCard(
          key: const ValueKey<String>('exit-risk-card-exit'),
          title: context.pick('出口信息', 'Exit information'),
          icon: Icons.public_outlined,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                '${_snapshotExitLabel ?? choice.label} · '
                '${report.ip.contains(':') ? 'IPv6' : 'IPv4'}',
                style: AppText.of(context)
                    .body()
                    .copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: AppSpacing.xxs),
              Text(
                report.ip,
                style: AppText.of(context).mono(size: AppType.bodyStrong),
              ),
              if (detail != null && detail.hasGeo) ...<Widget>[
                const SizedBox(height: AppSpacing.xxs),
                Text(
                  <String>[
                    detail.locationLabelFor(chinese: !context.l10n.isEnglish),
                    if (detail.asn != null && detail.asn!.isNotEmpty)
                      detail.asn!,
                    if (detail.isp != null && detail.isp!.isNotEmpty)
                      detail.isp!,
                  ].join(' · '),
                  style: AppText.of(context).bodySmall(),
                ),
              ],
              const SizedBox(height: AppSpacing.xs),
              Text(
                context.pick(
                  '${report.configuredSourceIds.join(' + ')} · '
                      '${report.answeredSources}/${report.configuredSourceIds.length} 家查到 · '
                      '$time${report.fromCache ? ' · 缓存结果（3 天内同 IP 不重复查）' : ''}',
                  '${report.answeredSources}/'
                      '${report.configuredSourceIds.length} sources · $time'
                      '${report.fromCache ? ' · cached' : ''}',
                ),
                style: AppText.of(context).caption(),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        DetailLightCard(
          key: const ValueKey<String>('exit-risk-card-risk'),
          title: context.pick('风险与纯净度', 'Risk & purity'),
          icon: Icons.shield_outlined,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              PurityProgressBar(report: report),
              const SizedBox(height: AppSpacing.md),
              ExitRiskHitChips(report: report),
              const SizedBox(height: AppSpacing.sm),
              ExitRiskSourceChips(report: report),
              ExitRiskReportSections(report: report),
              const SizedBox(height: AppSpacing.sm),
              Text(
                hasIpapi
                    ? context.pick(
                        'ipapi.is 已加入，补的字段已进对应区；'
                            '「未检出」只是这几家没查到，不代表干净',
                        'ipapi.is joined; its fields are in the sections above',
                      )
                    : context.pick(
                        '填 ipapi.is 免费 key 并勾选后自动加入，'
                            '补 VPN 服务商/滥用分等字段进对应区；'
                            '「未检出」只是这几家没查到，不代表干净',
                        'Add an ipapi.is key to fill more fields',
                      ),
                style: AppText.of(context).caption(),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  key: const ValueKey<String>('exit-risk-refresh'),
                  style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
                  onPressed: _running
                      ? null
                      : () => _checkRisk(choice, report.ip,
                          gen: ++_generation, force: true),
                  icon: const Icon(Icons.refresh, size: 16),
                  label: Text(context.pick('重新检测（绕过缓存）', 'Re-check')),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        LeakVerdictCard(
          key: const ValueKey<String>('exit-risk-card-leak'),
          leak: leak,
        ),
      ],
    );
  }
}
