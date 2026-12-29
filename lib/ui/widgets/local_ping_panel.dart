/// LocalPing 面板：任意目标 TCP / UDP / ICMP 延迟、抖动、丢包
/// 实测（数据层 lib/data/local_ping.dart），只诊断展示，不写
/// 选节点评分 / 延迟历史 / 测速账本。
///
/// 自包含组件，参数与 DiagnosticsPanel 一致（engine +
/// controller）；协调者接入方式二选一：
/// - 工具页「诊断」分组加一行，push [LocalPingPage]；
/// - 或把 [LocalPingPanel] 嵌进已有诊断卡 / 页面。
/// 候选目标收进输入框下拉（复用 ProbeDomainField），不平铺。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../../core/models.dart' show ExitPool;
import '../../data/app_controller.dart';
import '../../data/local_ping.dart';
import '../../data/net_diagnostics.dart';
import 'common_widgets.dart';
import 'diagnostics_panel.dart' show ProbeDomainField;

/// 面板顶部用途说明（常驻摘要 + 可展开三点）。用户怕忘记这
/// 功能是干什么的，首次进入就能直接看到用途；文案大白话，
/// 改动时三点（干什么 / 什么时候用 / 结果怎么看）必须齐全。
const String kLocalPingPurposeSummary =
    '测你到某个目标的延迟、抖动和丢包（TCP / UDP / ICMP 都能测）。';

const List<({String title, String body})> kLocalPingPurposePoints =
    <({String title, String body})>[
  (
    title: '这是干什么的',
    body: '向你填的目标发几次探测，看每次多久回、稳不稳、有没有丢。'
        '可以选出口池、直连或实际路线，测的到底是哪条路结果里会写清。',
  ),
  (
    title: '什么时候用它',
    body: '选节点打游戏前、怀疑某个节点不稳、某个服务卡但不知道是节点'
        '还是目标本身的问题时，测一下就有数。',
  ),
  (
    title: '结果怎么看',
    body: '平均 / 最低 / 最高看快慢，抖动看稳不稳（越小越稳），'
        '丢包率看丢没丢。延迟低但丢包高也不好，玩起来照样卡。',
  ),
];

/// 带 Scaffold 的整页包装，工具页入口直接 push。
class LocalPingPage extends StatelessWidget {
  const LocalPingPage({
    super.key,
    required this.engine,
    required this.controller,
    this.runner,
  });

  final EngineController engine;
  final AppController controller;

  /// 测试注入；生产留空用真传输层。
  final LocalPingRunner? runner;

  static Route<void> route({
    required EngineController engine,
    required AppController controller,
  }) {
    return MaterialPageRoute<void>(
      builder: (BuildContext context) =>
          LocalPingPage(engine: engine, controller: controller),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('LocalPing 延迟检测')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.page,
            AppSpacing.md,
            AppSpacing.page,
            AppSpacing.pageBottom,
          ),
          child: LocalPingPanel(
            engine: engine,
            controller: controller,
            runner: runner,
          ),
        ),
      ),
    );
  }
}

class _ExitChoice {
  const _ExitChoice(this.exit, {this.enabled = true, this.note});

  final LocalPingExit exit;
  final bool enabled;

  /// 禁用原因 / 口径说明，显示在下拉下方。
  final String? note;

  String get key => exit.key;
}

class LocalPingPanel extends StatefulWidget {
  const LocalPingPanel({
    super.key,
    required this.engine,
    required this.controller,
    this.runner,
  });

  final EngineController engine;
  final AppController controller;

  /// 测试注入；生产留空用真传输层。
  final LocalPingRunner? runner;

  @override
  State<LocalPingPanel> createState() => _LocalPingPanelState();
}

class _LocalPingPanelState extends State<LocalPingPanel> {
  late final LocalPingRunner _runner = widget.runner ?? LocalPingRunner();
  final TextEditingController _targetController =
      TextEditingController(text: 'example.com');
  final TextEditingController _portController =
      TextEditingController(text: '443');

  LocalPingProtocol _protocol = LocalPingProtocol.tcp;
  bool _portTouched = false;
  int _count = 10;
  int _timeoutSeconds = 2;
  String? _selectedExitKey;
  bool _purposeExpanded = false;

  bool _running = false;
  LocalPingCancelToken? _cancelToken;
  List<LocalPingSample> _liveSamples = const <LocalPingSample>[];
  LocalPingResult? _result;
  String? _error;

  EngineController get _engine => widget.engine;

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
    _cancelToken?.cancel();
    _engine.removeListener(_onExternalChange);
    widget.controller.removeListener(_onExternalChange);
    _targetController.dispose();
    _portController.dispose();
    super.dispose();
  }

  void _onExternalChange() {
    if (mounted && !_running) setState(() {});
  }

  List<_ExitChoice> _exitChoices() {
    final profile = _engine.profile;
    final List<ExitPool> pools = profile.pools;
    if (_protocol == LocalPingProtocol.icmp) {
      return <_ExitChoice>[
        const _ExitChoice(
          LocalPingExit.direct('直连（系统 ping）'),
          note: 'ICMP 只能直连测：系统 ping 不经出口池、也不经分流规则',
        ),
        for (final ExitPool pool in pools)
          _ExitChoice(LocalPingExit.pool(pool.id, pool.name),
              enabled: false, note: 'ICMP 不支持经出口池测，想测池请改用 TCP / UDP'),
        const _ExitChoice(LocalPingExit.actualRoute(),
            enabled: false, note: 'ICMP 测不了实际路线，想测实际路线请改用 TCP / UDP'),
      ];
    }
    if (_lanSharesMixed) {
      const String reason = '局域网共享占用混合端口，探针用户未下发，不可选池 / 内核直连';
      return <_ExitChoice>[
        const _ExitChoice(
          LocalPingExit.actualRoute('实际路线'),
          note: '局域网共享占用混合端口，只能测当前分流的实际路线',
        ),
        for (final ExitPool pool in pools)
          _ExitChoice(LocalPingExit.pool(pool.id, pool.name),
              enabled: false, note: reason),
        const _ExitChoice(LocalPingExit.direct(), enabled: false, note: reason),
      ];
    }
    if (!_engine.connected) {
      return <_ExitChoice>[
        const _ExitChoice(
          LocalPingExit.direct('直连（未连接 · 本机）'),
          note: '未连接：测的是本机直连，不代表任何出口池',
        ),
        for (final ExitPool pool in pools)
          _ExitChoice(LocalPingExit.pool(pool.id, pool.name),
              enabled: false, note: '未连接，无法按出口池测'),
        const _ExitChoice(LocalPingExit.actualRoute(),
            enabled: false, note: '未连接，没有实际路线可测（与本机直连相同）'),
      ];
    }
    if (profile.mixedPort <= 0) {
      return <_ExitChoice>[
        const _ExitChoice(
          LocalPingExit.direct('直连（混合端口关闭 · 本机）'),
          note: '混合端口关闭，无法选池；本应用流量不进 TUN，测得的是本机直连',
        ),
        for (final ExitPool pool in pools)
          _ExitChoice(LocalPingExit.pool(pool.id, pool.name),
              enabled: false, note: '混合端口关闭，无法按出口池测'),
        const _ExitChoice(LocalPingExit.actualRoute(),
            enabled: false, note: '混合端口关闭，测不了实际路线'),
      ];
    }
    final ExitPool? finalPool = profile.finalDirect
        ? null
        : (profile.poolById(profile.finalPoolId) ??
            (pools.isEmpty ? null : pools.first));
    return <_ExitChoice>[
      if (profile.finalDirect)
        const _ExitChoice(LocalPingExit.direct('默认出口 · 直连'))
      else if (finalPool != null)
        _ExitChoice(
            LocalPingExit.pool(finalPool.id, '默认出口 · ${finalPool.name}')),
      for (final ExitPool pool in pools)
        if (pool.id != finalPool?.id)
          _ExitChoice(LocalPingExit.pool(pool.id, pool.name)),
      if (!profile.finalDirect)
        const _ExitChoice(LocalPingExit.direct('直连（内核直连）')),
      const _ExitChoice(
        LocalPingExit.actualRoute('实际路线（按分流规则）'),
        note: '不指定池，按当前分流规则命中哪条路线测哪条',
      ),
    ];
  }

  _ExitChoice _selectedChoice(List<_ExitChoice> choices) {
    for (final _ExitChoice choice in choices) {
      if (choice.key == _selectedExitKey && choice.enabled) return choice;
    }
    return choices.firstWhere((_ExitChoice c) => c.enabled,
        orElse: () => choices.first);
  }

  void _onProtocolChanged(LocalPingProtocol protocol) {
    setState(() {
      _protocol = protocol;
      if (!_portTouched && protocol != LocalPingProtocol.icmp) {
        _portController.text = '${protocol.defaultPort}';
      }
      if (protocol == LocalPingProtocol.icmp) {
        _selectedExitKey = const LocalPingExit.direct().key;
      }
    });
  }

  Future<void> _start(_ExitChoice choice) async {
    final ParsedLocalPingTarget parsed = parseLocalPingTarget(
      hostInput: _targetController.text,
      portInput: _portController.text,
      protocol: _protocol,
    );
    if (parsed.target == null) {
      setState(() => _error = parsed.error ?? '目标格式不对');
      return;
    }
    final bool connected = _engine.connected;
    final int mixedPort = connected ? _engine.profile.mixedPort : 0;
    final LocalPingCancelToken token = LocalPingCancelToken();
    setState(() {
      _running = true;
      _cancelToken = token;
      _liveSamples = const <LocalPingSample>[];
      _result = null;
      _error = null;
    });
    try {
      final LocalPingResult result = await _runner.run(
        LocalPingRequest(
          target: parsed.target!,
          protocol: _protocol,
          exit: choice.exit,
          proxyPort: mixedPort,
          count: _count,
          timeout: Duration(seconds: _timeoutSeconds),
          probeAvailable: connected && mixedPort > 0 && !_lanSharesMixed,
          probeUnavailableReason:
              _lanSharesMixed ? '局域网共享占用混合端口时不可选池 / 内核直连，只能测实际路线' : null,
        ),
        cancelToken: token,
        onSample: (LocalPingSample sample) {
          if (!mounted) return;
          setState(() {
            _liveSamples = <LocalPingSample>[..._liveSamples, sample];
          });
        },
      );
      if (!mounted) return;
      setState(() => _result = result);
    } on LocalPingException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '检测失败（${e.runtimeType}），没有测到数据');
    } finally {
      if (mounted) {
        setState(() {
          _running = false;
          _cancelToken = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final SkyPalette palette = context.palette;
    final List<_ExitChoice> choices = _exitChoices();
    final _ExitChoice selected = _selectedChoice(choices);
    final bool stacked = MediaQuery.textScalerOf(context).scale(1) > 1.25 ||
        MediaQuery.sizeOf(context).width < 360;
    final int? portValue = int.tryParse(_portController.text.trim());

    final Widget targetField = ProbeDomainField(
      controller: _targetController,
      hintText: '域名或 IP，如 example.com',
      customs: mergedCustomProbeDomains(
        customProbeDomains: widget.controller.settings.customProbeDomains,
        customUnlockTargets: widget.controller.settings.customUnlockTargets,
      ),
      onChanged: (_) => setState(() {}),
      onSubmitted: (_) {
        if (!_running) unawaited(_start(selected));
      },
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

    final Widget portField = TextField(
      controller: _portController,
      enabled: _protocol != LocalPingProtocol.icmp && !_running,
      keyboardType: TextInputType.number,
      inputFormatters: <TextInputFormatter>[
        FilteringTextInputFormatter.digitsOnly,
        LengthLimitingTextInputFormatter(5),
      ],
      decoration: skyInputDecoration(
        context,
        label: _protocol == LocalPingProtocol.icmp ? '端口（ICMP 无）' : '端口',
        hint: _protocol == LocalPingProtocol.icmp
            ? '—'
            : '${_protocol.defaultPort}',
      ),
      onChanged: (_) => setState(() => _portTouched = true),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            Icon(Icons.radar_outlined, size: 20, color: palette.primarySolid),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                'LocalPing 延迟检测',
                style: AppText.of(context).sectionTitle(),
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        _purposeBox(context),
        const SizedBox(height: AppSpacing.lg),
        _label(context, '协议'),
        ChoiceChips(
          options: const <String>['TCP', 'UDP', 'ICMP'],
          selected: _protocol.label,
          onSelected: _running
              ? (_) {}
              : (String value) => _onProtocolChanged(
                    LocalPingProtocol.values.firstWhere(
                      (LocalPingProtocol p) => p.label == value,
                    ),
                  ),
        ),
        const SizedBox(height: AppSpacing.md),
        _label(context, '目标'),
        if (stacked) ...<Widget>[
          targetField,
          const SizedBox(height: AppSpacing.sm),
          portField,
        ] else
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(child: targetField),
              const SizedBox(width: AppSpacing.sm),
              SizedBox(width: 104, child: portField),
            ],
          ),
        const SizedBox(height: AppSpacing.md),
        _label(context, '出口'),
        DropdownButtonFormField<String>(
          // initialValue 不随外部选择变化刷新，用 key 强制重建
          // （协议切换 / 连接状态变化时选中项要跟着变）。
          key: ValueKey<String>('${_protocol.name}:${selected.key}'),
          initialValue: selected.key,
          isExpanded: true,
          itemHeight: null,
          decoration: skyInputDecoration(context, label: ''),
          items: <DropdownMenuItem<String>>[
            for (final _ExitChoice choice in choices)
              DropdownMenuItem<String>(
                value: choice.key,
                enabled: choice.enabled,
                child: Text(
                  choice.enabled
                      ? choice.exit.label
                      : '${choice.exit.label}（不可用）',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppType.bodyCompact,
                    color: choice.enabled
                        ? palette.textPrimary
                        : palette.textMuted,
                  ),
                ),
              ),
          ],
          onChanged: _running
              ? null
              : (String? value) => setState(() => _selectedExitKey = value),
        ),
        if (selected.note != null) ...<Widget>[
          const SizedBox(height: AppSpacing.xs),
          Text(
            selected.note!,
            style: AppText.of(context).caption(palette.textSecondary),
          ),
        ],
        const SizedBox(height: AppSpacing.md),
        Wrap(
          spacing: AppSpacing.xl,
          runSpacing: AppSpacing.md,
          children: <Widget>[
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                _label(context, '次数'),
                ChoiceChips(
                  options: const <String>['4 次', '10 次', '20 次'],
                  selected: '$_count 次',
                  onSelected: _running
                      ? (_) {}
                      : (String value) => setState(
                            () =>
                                _count = int.parse(value.replaceAll(' 次', '')),
                          ),
                ),
              ],
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                _label(context, '单次超时'),
                ChoiceChips(
                  options: const <String>['1 秒', '2 秒', '5 秒'],
                  selected: '$_timeoutSeconds 秒',
                  onSelected: _running
                      ? (_) {}
                      : (String value) => setState(
                            () => _timeoutSeconds =
                                int.parse(value.replaceAll(' 秒', '')),
                          ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        Text(
          localPingProtocolNote(
            _protocol,
            portValue ?? _protocol.defaultPort,
          ),
          style: AppText.of(context).caption(palette.textSecondary),
        ),
        const SizedBox(height: AppSpacing.md),
        if (_running)
          OutlinedButton.icon(
            onPressed: () => _cancelToken?.cancel(),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 48),
              foregroundColor: palette.danger,
              side: BorderSide(color: palette.danger),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadius.button),
              ),
            ),
            icon: const Icon(Icons.stop_circle_outlined, size: 18),
            label: Text('取消（已测 ${_liveSamples.length} / $_count 次）'),
          )
        else
          SkyPrimaryButton(
            label: '开始检测',
            icon: Icons.play_arrow_rounded,
            expand: true,
            onPressed: () => unawaited(_start(selected)),
          ),
        if (_error != null) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          _banner(context, _error!, palette.danger),
        ],
        if (_running && _liveSamples.isNotEmpty) ...<Widget>[
          const SizedBox(height: AppSpacing.lg),
          _samplesList(context, _liveSamples),
        ],
        if (!_running && _result != null) ...<Widget>[
          const SizedBox(height: AppSpacing.lg),
          _resultSection(context, _result!),
        ],
      ],
    );
  }

  Widget _label(BuildContext context, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Text(
        text,
        style: AppText.of(context)
            .caption(context.palette.textSecondary)
            .copyWith(fontWeight: FontWeight.w600),
      ),
    );
  }

  /// 常驻一行摘要 + 可展开三点说明，首次进入直接看到用途。
  Widget _purposeBox(BuildContext context) {
    final SkyPalette palette = context.palette;
    return Container(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.xs,
        AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.xxs),
                child: Icon(Icons.info_outline,
                    size: 17, color: palette.primarySolid),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
                  child: Text(
                    kLocalPingPurposeSummary,
                    style: AppText.of(context)
                        .bodySmall(palette.textPrimary)
                        .copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
              ),
              IconButton(
                tooltip: _purposeExpanded ? '收起用途说明' : '展开用途说明',
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                padding: EdgeInsets.zero,
                icon: Icon(
                  _purposeExpanded ? Icons.expand_less : Icons.expand_more,
                  size: 20,
                  color: palette.textSecondary,
                ),
                onPressed: () =>
                    setState(() => _purposeExpanded = !_purposeExpanded),
              ),
            ],
          ),
          if (_purposeExpanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.xl,
                0,
                AppSpacing.sm,
                AppSpacing.sm,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  for (final ({String title, String body}) point
                      in kLocalPingPurposePoints)
                    Padding(
                      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                      child: Text.rich(
                        TextSpan(
                          children: <InlineSpan>[
                            TextSpan(
                              text: '${point.title}：',
                              style: AppText.of(context)
                                  .bodySmall(palette.textPrimary)
                                  .copyWith(fontWeight: FontWeight.w700),
                            ),
                            TextSpan(
                              text: point.body,
                              style: AppText.of(context)
                                  .bodySmall(palette.textSecondary),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _banner(BuildContext context, String text, Color color) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(Icons.error_outline, size: 17, color: color),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              text,
              style: AppText.of(context).bodySmall(context.palette.textPrimary),
            ),
          ),
        ],
      ),
    );
  }

  String _fmtMs(double? value) =>
      value == null ? '—' : value.toStringAsFixed(value < 10 ? 2 : 1);

  Widget _resultSection(BuildContext context, LocalPingResult result) {
    final SkyPalette palette = context.palette;
    final LocalPingStats stats = result.stats;
    final String lossLabel =
        result.protocol == LocalPingProtocol.udp ? '无响应率' : '丢包率';
    final List<({String label, String value, String unit})> cells =
        <({String label, String value, String unit})>[
      (label: '平均', value: _fmtMs(stats.avgMs), unit: 'ms'),
      (label: '最低', value: _fmtMs(stats.minMs), unit: 'ms'),
      (label: '最高', value: _fmtMs(stats.maxMs), unit: 'ms'),
      (label: '抖动', value: _fmtMs(stats.jitterMs), unit: 'ms'),
      (
        label: lossLabel,
        value: stats.lossPercent == null
            ? '—'
            : stats.lossPercent!
                .toStringAsFixed(stats.lossPercent! % 1 == 0 ? 0 : 1),
        unit: '%',
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          '${result.target.display} · ${result.protocol.label} · '
          '${result.exitLabel}',
          style: AppText.of(context)
              .bodySmall(palette.textPrimary)
              .copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          '成功 ${stats.received} / 已测 ${stats.sent} 次'
          '${result.cancelled ? '（已取消，未测的不算丢包）' : ''}'
          '${result.resolvedAddress != null ? ' · 实际拨 ${result.resolvedAddress}' : ''}',
          style: AppText.of(context).caption(palette.textSecondary),
        ),
        const SizedBox(height: AppSpacing.md),
        LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final int cols = constraints.maxWidth >= 520
                ? 5
                : constraints.maxWidth >= 340
                    ? 3
                    : 2;
            final double cellWidth =
                (constraints.maxWidth - AppSpacing.sm * (cols - 1)) / cols;
            return Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: <Widget>[
                for (final ({String label, String value, String unit}) cell
                    in cells)
                  SizedBox(
                    width: cellWidth,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.sm,
                        vertical: AppSpacing.md,
                      ),
                      decoration: BoxDecoration(
                        color: palette.surfaceMuted,
                        borderRadius: BorderRadius.circular(AppRadius.md),
                      ),
                      child: Column(
                        children: <Widget>[
                          Text(
                            cell.label,
                            textAlign: TextAlign.center,
                            style: AppText.of(context)
                                .caption(palette.textSecondary),
                          ),
                          const SizedBox(height: AppSpacing.xxs),
                          Text.rich(
                            TextSpan(
                              children: <InlineSpan>[
                                TextSpan(
                                  text: cell.value,
                                  style: TextStyle(
                                    fontSize: AppType.metric,
                                    fontWeight: FontWeight.w700,
                                    color: palette.textPrimary,
                                  ),
                                ),
                                TextSpan(
                                  text: ' ${cell.unit}',
                                  style: AppText.of(context)
                                      .caption(palette.textMuted),
                                ),
                              ],
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
        const SizedBox(height: AppSpacing.md),
        _samplesList(context, result.samples),
        const SizedBox(height: AppSpacing.md),
        Text(
          result.basisNote,
          style: AppText.of(context).caption(palette.textSecondary),
        ),
        for (final String warning in result.warnings) ...<Widget>[
          const SizedBox(height: AppSpacing.xs),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(Icons.warning_amber_outlined,
                  size: 15, color: palette.warning),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: Text(
                  warning,
                  style: AppText.of(context).caption(palette.textSecondary),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _samplesList(BuildContext context, List<LocalPingSample> samples) {
    final SkyPalette palette = context.palette;
    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: palette.border),
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      child: Column(
        children: <Widget>[
          for (int i = 0; i < samples.length; i++) ...<Widget>[
            if (i > 0) Divider(height: 1, color: palette.border),
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.sm,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  SizedBox(
                    width: 36,
                    child: Text(
                      '#${samples[i].index}',
                      style: AppText.of(context).caption(palette.textMuted),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      samples[i].ok
                          ? (samples[i].detail ?? '成功')
                          : (samples[i].error ?? '失败'),
                      style: AppText.of(context).bodySmall(
                        samples[i].ok ? palette.textSecondary : palette.danger,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Text(
                    samples[i].ok ? '${_fmtMs(samples[i].rttMs)} ms' : '—',
                    style: TextStyle(
                      fontSize: AppType.bodyCompact,
                      fontWeight: FontWeight.w700,
                      color: samples[i].ok
                          ? palette.latencyColor(samples[i].rttMs!.round())
                          : palette.textMuted,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
