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
import '../../app/l10n.dart';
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

/// 英文界面下的用途说明，与中文版三点一一对应。
const String kLocalPingPurposeSummaryEn =
    'Measure latency, jitter and packet loss to a target '
    '(TCP / UDP / ICMP).';

const List<({String title, String body})> kLocalPingPurposePointsEn =
    <({String title, String body})>[
  (
    title: 'What it does',
    body: 'Sends a few probes to the target you enter and shows how '
        'long each reply takes, how steady it is, and whether any '
        'are lost. You can pick an exit pool, direct, or the actual '
        'route; the result states exactly which route was measured.',
  ),
  (
    title: 'When to use it',
    body: 'Before picking a node for gaming, when a node feels '
        'unstable, or when a service lags and you cannot tell '
        'whether the node or the target itself is at fault.',
  ),
  (
    title: 'How to read the result',
    body: 'Average / min / max show speed, jitter shows steadiness '
        '(smaller is steadier), and packet loss shows what got '
        'dropped. Low latency with high loss is still bad and will '
        'feel laggy.',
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
      appBar: AppBar(
        title: Text(context.pick('LocalPing 延迟检测', 'LocalPing latency check')),
      ),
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

  /// 上一轮请求：结果区口径说明按当前界面语言重算（数据层
  /// [LocalPingResult.basisNote] 是开测时语言的快照）。
  LocalPingRequest? _lastRequest;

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

  List<_ExitChoice> _exitChoices(BuildContext context) {
    final profile = _engine.profile;
    final List<ExitPool> pools = profile.pools;
    String pick(String zh, String en) => context.pick(zh, en);
    if (_protocol == LocalPingProtocol.icmp) {
      return <_ExitChoice>[
        _ExitChoice(
          LocalPingExit.direct(pick('直连（系统 ping）', 'Direct (system ping)')),
          note: pick(
            'ICMP 只能直连测：系统 ping 不经出口池、也不经分流规则',
            'ICMP can only be measured directly: the system ping '
                'bypasses exit pools and routing rules',
          ),
        ),
        for (final ExitPool pool in pools)
          _ExitChoice(LocalPingExit.pool(pool.id, pool.name),
              enabled: false,
              note: pick(
                'ICMP 不支持经出口池测，想测池请改用 TCP / UDP',
                'ICMP cannot go through an exit pool; use TCP / UDP '
                    'to measure a pool',
              )),
        _ExitChoice(
          LocalPingExit.actualRoute(pick('实际路线', 'Actual route')),
          enabled: false,
          note: pick(
            'ICMP 测不了实际路线，想测实际路线请改用 TCP / UDP',
            'ICMP cannot measure the actual route; use TCP / UDP '
                'for that',
          ),
        ),
      ];
    }
    if (_lanSharesMixed) {
      final String reason = pick(
        '局域网共享占用混合端口，探针用户未下发，不可选池 / 内核直连',
        'LAN sharing occupies the mixed port and probe users are '
            'not issued, so pools / core direct cannot be selected',
      );
      return <_ExitChoice>[
        _ExitChoice(
          LocalPingExit.actualRoute(pick('实际路线', 'Actual route')),
          note: pick(
            '局域网共享占用混合端口，只能测当前分流的实际路线',
            'LAN sharing occupies the mixed port, so only the '
                'actual routed path can be measured',
          ),
        ),
        for (final ExitPool pool in pools)
          _ExitChoice(LocalPingExit.pool(pool.id, pool.name),
              enabled: false, note: reason),
        _ExitChoice(LocalPingExit.direct(pick('直连', 'Direct')),
            enabled: false, note: reason),
      ];
    }
    if (!_engine.connected) {
      return <_ExitChoice>[
        _ExitChoice(
          LocalPingExit.direct(
              pick('直连（未连接 · 本机）', 'Direct (not connected · this device)')),
          note: pick(
            '未连接：测的是本机直连，不代表任何出口池',
            'Not connected: this measures this device directly and '
                'does not represent any exit pool',
          ),
        ),
        for (final ExitPool pool in pools)
          _ExitChoice(LocalPingExit.pool(pool.id, pool.name),
              enabled: false,
              note: pick('未连接，无法按出口池测',
                  'Not connected, so exit pools cannot be measured')),
        _ExitChoice(
          LocalPingExit.actualRoute(pick('实际路线', 'Actual route')),
          enabled: false,
          note: pick(
            '未连接，没有实际路线可测（与本机直连相同）',
            'Not connected, so there is no actual route to measure '
                '(same as direct from this device)',
          ),
        ),
      ];
    }
    if (profile.mixedPort <= 0) {
      return <_ExitChoice>[
        _ExitChoice(
          LocalPingExit.direct(
              pick('直连（混合端口关闭 · 本机）', 'Direct (mixed port off · this device)')),
          note: pick(
            '混合端口关闭，无法选池；本应用流量不进 TUN，测得的是本机直连',
            'The mixed port is off, so pools cannot be selected; '
                'this app does not enter the TUN, so this measures '
                'this device directly',
          ),
        ),
        for (final ExitPool pool in pools)
          _ExitChoice(LocalPingExit.pool(pool.id, pool.name),
              enabled: false,
              note: pick('混合端口关闭，无法按出口池测',
                  'The mixed port is off, so exit pools cannot be measured')),
        _ExitChoice(
          LocalPingExit.actualRoute(pick('实际路线', 'Actual route')),
          enabled: false,
          note: pick('混合端口关闭，测不了实际路线',
              'The mixed port is off, so the actual route cannot be measured'),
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
            LocalPingExit.direct(pick('默认出口 · 直连', 'Default exit · direct')))
      else if (finalPool != null)
        _ExitChoice(LocalPingExit.pool(
            finalPool.id,
            pick('默认出口 · ${finalPool.name}',
                'Default exit · ${finalPool.name}'))),
      for (final ExitPool pool in pools)
        if (pool.id != finalPool?.id)
          _ExitChoice(LocalPingExit.pool(pool.id, pool.name)),
      if (!profile.finalDirect)
        _ExitChoice(
            LocalPingExit.direct(pick('直连（内核直连）', 'Direct (core direct)'))),
      _ExitChoice(
        LocalPingExit.actualRoute(
            pick('实际路线（按分流规则）', 'Actual route (routing rules)')),
        note: pick(
          '不指定池，按当前分流规则命中哪条路线测哪条',
          'No pool specified: measures whichever route the current '
              'routing rules match',
        ),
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
    final LocalPingRequest request = LocalPingRequest(
      target: parsed.target!,
      protocol: _protocol,
      exit: choice.exit,
      proxyPort: mixedPort,
      count: _count,
      timeout: Duration(seconds: _timeoutSeconds),
      probeAvailable: connected && mixedPort > 0 && !_lanSharesMixed,
      probeUnavailableReason:
          _lanSharesMixed ? '局域网共享占用混合端口时不可选池 / 内核直连，只能测实际路线' : null,
    );
    _lastRequest = request;
    try {
      final LocalPingResult result = await _runner.run(
        request,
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
    final List<_ExitChoice> choices = _exitChoices(context);
    final _ExitChoice selected = _selectedChoice(choices);
    final bool stacked = MediaQuery.textScalerOf(context).scale(1) > 1.25 ||
        MediaQuery.sizeOf(context).width < 360;
    final int? portValue = int.tryParse(_portController.text.trim());

    final Widget targetField = ProbeDomainField(
      controller: _targetController,
      hintText: context.pick(
          '域名或 IP，如 example.com', 'Domain or IP, e.g. example.com'),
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
        label: _protocol == LocalPingProtocol.icmp
            ? context.pick('端口（ICMP 无）', 'Port (none for ICMP)')
            : context.pick('端口', 'Port'),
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
                context.pick('LocalPing 延迟检测', 'LocalPing latency check'),
                style: AppText.of(context).sectionTitle(),
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        _purposeBox(context),
        const SizedBox(height: AppSpacing.lg),
        _label(context, context.pick('协议', 'Protocol')),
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
        _label(context, context.pick('目标', 'Target')),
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
        _label(context, context.pick('出口', 'Exit')),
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
                      : context.pick('${choice.exit.label}（不可用）',
                          '${choice.exit.label} (unavailable)'),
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
                _label(context, context.pick('次数', 'Attempts')),
                ChoiceChips(
                  options: <String>[
                    for (final int n in const <int>[4, 10, 20])
                      context.pick('$n 次', '$n times'),
                  ],
                  selected: context.pick('$_count 次', '$_count times'),
                  onSelected: _running
                      ? (_) {}
                      : (String value) => setState(
                            () => _count = int.parse(value.split(' ').first),
                          ),
                ),
              ],
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                _label(context, context.pick('单次超时', 'Timeout each')),
                ChoiceChips(
                  options: <String>[
                    for (final int n in const <int>[1, 2, 5])
                      context.pick('$n 秒', '${n}s'),
                  ],
                  selected:
                      context.pick('$_timeoutSeconds 秒', '${_timeoutSeconds}s'),
                  onSelected: _running
                      ? (_) {}
                      : (String value) => setState(
                            () => _timeoutSeconds = int.parse(
                                value.replaceAll(RegExp(r'[^0-9]'), '')),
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
            english: context.l10n.isEnglish,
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
            label: Text(context.pick(
              '取消（已测 ${_liveSamples.length} / $_count 次）',
              'Cancel (${_liveSamples.length} / $_count done)',
            )),
          )
        else
          SkyPrimaryButton(
            label: context.pick('开始检测', 'Start check'),
            icon: Icons.play_arrow_rounded,
            expand: true,
            onPressed: () => unawaited(_start(selected)),
          ),
        if (_error != null) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          _banner(
              context, _localizeDataMessage(context, _error!), palette.danger),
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
                    context.pick(
                        kLocalPingPurposeSummary, kLocalPingPurposeSummaryEn),
                    style: AppText.of(context)
                        .bodySmall(palette.textPrimary)
                        .copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
              ),
              IconButton(
                tooltip: _purposeExpanded
                    ? context.pick('收起用途说明', 'Hide what this does')
                    : context.pick('展开用途说明', 'Show what this does'),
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
                      in (context.l10n.isEnglish
                          ? kLocalPingPurposePointsEn
                          : kLocalPingPurposePoints))
                    Padding(
                      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                      child: Text.rich(
                        TextSpan(
                          children: <InlineSpan>[
                            TextSpan(
                              text: context.pick(
                                  '${point.title}：', '${point.title}: '),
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
    final String lossLabel = result.protocol == LocalPingProtocol.udp
        ? context.pick('无响应率', 'No-response rate')
        : context.pick('丢包率', 'Packet loss');
    final List<({String label, String value, String unit})> cells =
        <({String label, String value, String unit})>[
      (
        label: context.pick('平均', 'Average'),
        value: _fmtMs(stats.avgMs),
        unit: 'ms'
      ),
      (
        label: context.pick('最低', 'Min'),
        value: _fmtMs(stats.minMs),
        unit: 'ms'
      ),
      (
        label: context.pick('最高', 'Max'),
        value: _fmtMs(stats.maxMs),
        unit: 'ms'
      ),
      (
        label: context.pick('抖动', 'Jitter'),
        value: _fmtMs(stats.jitterMs),
        unit: 'ms'
      ),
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
          '${_localizeExitLabel(context, result.exitLabel)}',
          style: AppText.of(context)
              .bodySmall(palette.textPrimary)
              .copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          context.pick(
            '成功 ${stats.received} / 已测 ${stats.sent} 次'
                '${result.cancelled ? '（已取消，未测的不算丢包）' : ''}'
                '${result.resolvedAddress != null ? ' · 实际拨 ${result.resolvedAddress}' : ''}',
            '${stats.received} succeeded / ${stats.sent} attempted'
                '${result.cancelled ? ' (cancelled; unattempted ones do not count as loss)' : ''}'
                '${result.resolvedAddress != null ? ' · dialed ${result.resolvedAddress}' : ''}',
          ),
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
          _basisText(context, result),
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
                  _localizeDataMessage(context, warning),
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
                          ? (samples[i].detail == null
                              ? context.pick('成功', 'OK')
                              : _localizeDataMessage(
                                  context, samples[i].detail!))
                          : (samples[i].error == null
                              ? context.pick('失败', 'Failed')
                              : _localizeDataMessage(
                                  context, samples[i].error!)),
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

  /// 出口展示名本地化：开测时语言与当前界面语言可能不同，
  /// 已知口径标签双向映射，出口池名是用户数据原样保留。
  String _localizeExitLabel(BuildContext context, String label) {
    const Map<String, String> pairs = <String, String>{
      '直连': 'Direct',
      '实际路线': 'Actual route',
      '直连（系统 ping）': 'Direct (system ping)',
      '直连（未连接 · 本机）': 'Direct (not connected · this device)',
      '直连（混合端口关闭 · 本机）': 'Direct (mixed port off · this device)',
      '默认出口 · 直连': 'Default exit · direct',
      '直连（内核直连）': 'Direct (core direct)',
      '实际路线（按分流规则）': 'Actual route (routing rules)',
    };
    if (context.l10n.isEnglish) {
      if (label.startsWith('默认出口 · ')) {
        return 'Default exit · ${label.substring('默认出口 · '.length)}';
      }
      return pairs[label] ?? label;
    }
    if (label.startsWith('Default exit · ')) {
      return '默认出口 · ${label.substring('Default exit · '.length)}';
    }
    for (final MapEntry<String, String> e in pairs.entries) {
      if (e.value == label) return e.key;
    }
    return label;
  }

  /// 结果口径说明按当前界面语言重算；没有上一轮请求时
  /// （理论上不会发生）退回映射数据层快照。
  String _basisText(BuildContext context, LocalPingResult result) {
    final LocalPingRequest? request = _lastRequest;
    if (request == null) {
      return _localizeDataMessage(context, result.basisNote);
    }
    final String label = _localizeExitLabel(context, request.exit.label);
    final LocalPingExit exit = switch (request.exit.kind) {
      LocalPingExitKind.pool => LocalPingExit.pool(request.exit.poolId!, label),
      LocalPingExitKind.direct => LocalPingExit.direct(label),
      LocalPingExitKind.actualRoute => LocalPingExit.actualRoute(label),
    };
    return localPingBasisNote(
      LocalPingRequest(
        target: request.target,
        protocol: request.protocol,
        exit: exit,
        proxyPort: request.proxyPort,
        count: request.count,
        timeout: request.timeout,
        interval: request.interval,
        probeAvailable: request.probeAvailable,
        probeUnavailableReason: request.probeUnavailableReason,
      ),
      english: context.l10n.isEnglish,
    );
  }

  /// 数据层中文消息（解析错误 / 校验 / 样本错误 / 警告 /
  /// 整轮异常）在面板层映射成英文；中文界面原样返回。
  /// 数据层判定口径与中文文案不变，这里只管展示。未收录的
  /// 中文动态文案兜底为英文通用句，宁可少细节也不残留中文；
  /// 纯英文动态内容（如系统错误原文）原样保留。
  String _localizeDataMessage(BuildContext context, String raw) {
    if (!context.l10n.isEnglish) return raw;
    // 样本 detail 可能是「a · b」拼接，逐段映射。
    if (raw.contains(' · ')) {
      return raw
          .split(' · ')
          .map((String part) => _localizeDataMessage(context, part))
          .join(' · ');
    }
    const Map<String, String> exact = <String, String>{
      // 目标解析
      '先填目标域名或 IP': 'Enter a target domain or IP first',
      '目标不要带账号密码': 'Do not include a username or password in the target',
      '目标格式不对：填域名或 IP，不要带空格':
          'Invalid target: enter a domain or IP, with no spaces',
      'IPv6 地址方括号不完整': 'Incomplete brackets in the IPv6 address',
      '目标格式不对': 'Invalid target format',
      '内联端口不是数字': 'The inline port is not a number',
      '目标格式不对：填域名或 IP，如 example.com':
          'Invalid target: enter a domain or IP, e.g. example.com',
      '端口填 1–65535 的数字': 'Port must be a number from 1 to 65535',
      // 校验
      '次数填 1–50': 'Attempts must be from 1 to 50',
      '单次超时填 0.2–10 秒': 'Timeout each must be 0.2–10 seconds',
      'ICMP 不支持经出口池测：系统 ping 只能走直连，无法指定出口池。想测池到目标的延迟请改用 TCP / UDP':
          'ICMP cannot go through an exit pool: the system ping is '
              'direct only and cannot select a pool. Use TCP / UDP '
              'to measure pool-to-target latency',
      'ICMP 测不了实际路线：系统 ping 不经分流规则，只能测直连。想测实际路线请改用 TCP / UDP':
          'ICMP cannot measure the actual route: the system ping '
              'bypasses routing rules and is direct only. Use '
              'TCP / UDP to measure the actual route',
      '未连接或混合端口关闭，无法按出口池测（连上后再测，或测本机直连）':
          'Not connected or the mixed port is off, so exit pools '
              'cannot be measured (connect first, or measure direct '
              'from this device)',
      '局域网共享占用混合端口，探针用户未下发，不可选池 / 内核直连，只能测实际路线':
          'LAN sharing occupies the mixed port and probe users are '
              'not issued, so pools / core direct cannot be '
              'selected; only the actual route can be measured',
      '局域网共享占用混合端口时不可选池 / 内核直连，只能测实际路线':
          'While LAN sharing occupies the mixed port, pools / core '
              'direct cannot be selected; only the actual route can '
              'be measured',
      // SOCKS5 回复 / 样本错误
      '成功': 'Success',
      '出口通用失败': 'General exit failure',
      '规则不允许连接该目标': 'Rules do not allow connecting to this target',
      '网络不可达': 'Network unreachable',
      '主机不可达': 'Host unreachable',
      '连接被拒绝': 'Connection refused',
      'TTL 过期': 'TTL expired',
      '出口不支持该命令': 'Exit does not support this command',
      '出口不支持该地址类型': 'Exit does not support this address type',
      '连接被重置或出口中断': 'Connection reset or exit interrupted',
      '连接被对端关闭': 'Connection closed by the peer',
      '已取消': 'Cancelled',
      '无响应（超时）': 'No response (timed out)',
      'TTL 过期（路由环路或跳数不足）': 'TTL expired (routing loop or hop limit too low)',
      'time<1 ms（按 0.5 ms 计）': 'time<1 ms (counted as 0.5 ms)',
      'UDP 包发送失败': 'Failed to send the UDP packet',
      // 解析 / 混合入站
      '域名解析无结果（本机直连口径）': 'DNS returned no result (direct from this device)',
      '域名解析失败（本机直连口径）：检查目标拼写或本机 DNS':
          'DNS resolution failed (direct from this device): check '
              'the target spelling or this device DNS',
      '域名解析失败（系统 ping 口径）：检查目标拼写或本机 DNS':
          'DNS resolution failed (system ping): check the target '
              'spelling or this device DNS',
      '混合端口未开启，无法经代理测':
          'The mixed port is not open, so measuring via the proxy '
              'is not possible',
      '混合入站 SOCKS5 协商失败：探针用户无法下发，已中止（不冒充选池结果）':
          'Mixed inbound SOCKS5 negotiation failed: probe users '
              'cannot be issued, aborted (not faking a pool result)',
      '混合入站未要求认证，探针用户无法下发，选池结果不可信，已中止':
          'The mixed inbound did not require authentication, so '
              'probe users cannot be issued and a pool result would '
              'not be trustworthy; aborted',
      '探针凭据被混合入站拒绝：内核配置可能已变更，重新连接后再测':
          'Probe credentials were rejected by the mixed inbound: '
              'the core config may have changed; reconnect and retry',
      '混合入站回复不是 SOCKS5': 'The mixed inbound reply is not SOCKS5',
      // UDP / ICMP 整轮
      'UDP ASSOCIATE 超时：所选出口可能不支持 UDP 转发':
          'UDP ASSOCIATE timed out: the selected exit may not '
              'support UDP forwarding',
      'UDP ASSOCIATE 未返回中继端口，无法测 UDP':
          'UDP ASSOCIATE returned no relay port, so UDP cannot be '
              'measured',
      '系统 ping 无权限（ICMP socket 被拒）：请改用 TCP / UDP 测':
          'The system ping has no permission (ICMP socket '
              'rejected): use TCP / UDP instead',
      // 警告
      'UDP 无响应也可能是目标不回包、被防火墙丢弃或出口不支持 UDP 转发，丢包率按「无响应占比」理解，不要当成链路真实丢包':
          'No UDP reply can also mean the target does not reply, a '
              'firewall drops it, or the exit does not support UDP '
              'forwarding; read the loss rate as the no-response '
              'share, not true link packet loss',
      // SOCKS5 报文异常内层
      'SOCKS5 报文截断': 'Truncated SOCKS5 packet',
      'SOCKS5 回复截断': 'Truncated SOCKS5 reply',
      'SOCKS5 UDP 报文截断': 'Truncated SOCKS5 UDP packet',
      'SOCKS5 UDP 分片报文不支持': 'Fragmented SOCKS5 UDP packets are not supported',
      'socket 错误': 'socket error',
    };
    final String? hit = exact[raw];
    if (hit != null) return hit;

    RegExpMatch? m;
    m = RegExp(r'^无响应（([\d.]+) 秒超时）$').firstMatch(raw);
    if (m != null) return 'No response (${m.group(1)}s timeout)';
    m = RegExp(r'^出口返回未知错误（REP=(\d+)）$').firstMatch(raw);
    if (m != null) return 'Exit returned an unknown error (REP=${m.group(1)})';
    m = RegExp(r'^目标不可达（(.+)）$').firstMatch(raw);
    if (m != null) return 'Target unreachable (${m.group(1)})';
    m = RegExp(r'^连不上本地混合入站（127\.0\.0\.1:(\d+)）：内核可能未运行或端口不对$').firstMatch(raw);
    if (m != null) {
      return 'Cannot reach the local mixed inbound '
          '(127.0.0.1:${m.group(1)}): the core may not be running '
          'or the port is wrong';
    }
    m = RegExp(r'^混合入站 SOCKS5 认证方式不支持（METHOD=(\d+)）$').firstMatch(raw);
    if (m != null) {
      return 'Mixed inbound SOCKS5 auth method not supported '
          '(METHOD=${m.group(1)})';
    }
    m = RegExp(r'^混合入站 SOCKS5 回复异常：(.+)$').firstMatch(raw);
    if (m != null) {
      return 'Abnormal mixed inbound SOCKS5 reply: '
          '${_localizeDataMessage(context, m.group(1)!)}';
    }
    m = RegExp(r'^SOCKS5 地址类型不支持：(\d+)$').firstMatch(raw);
    if (m != null) return 'Unsupported SOCKS5 address type: ${m.group(1)}';
    m = RegExp(r'^不是 SOCKS5 回复（VER=(\d+)）$').firstMatch(raw);
    if (m != null) return 'Not a SOCKS5 reply (VER=${m.group(1)})';
    m = RegExp(r'^连接失败（(.+)）$').firstMatch(raw);
    if (m != null) {
      return 'Connection failed '
          '(${_localizeDataMessage(context, m.group(1)!)})';
    }
    m = RegExp(r'^UDP ASSOCIATE 被拒绝（(.+)）：所选出口可能不支持 UDP 转发$').firstMatch(raw);
    if (m != null) {
      return 'UDP ASSOCIATE was refused '
          '(${_localizeDataMessage(context, m.group(1)!)}): the '
          'selected exit may not support UDP forwarding';
    }
    m = RegExp(r'^UDP (\d+) 端口发的是通用载荷，多数服务不回包：无响应不等于丢包，建议改测 53（DNS）$')
        .firstMatch(raw);
    if (m != null) {
      return 'UDP port ${m.group(1)} sends a generic payload and '
          'most services do not reply: no response does not mean '
          'packet loss; try port 53 (DNS) instead';
    }
    m = RegExp(r'^ping 进程以 exit=(-?\d+) 结束，结果按已收到的回复统计$').firstMatch(raw);
    if (m != null) {
      return 'The ping process ended with exit=${m.group(1)}; '
          'results are counted from the replies received';
    }
    m = RegExp(r'^本机 ping 不可用（(.+)）：设备可能不允许调用系统 ping，请改用 TCP / UDP 测$')
        .firstMatch(raw);
    if (m != null) {
      return 'Ping is unavailable on this device (${m.group(1)}): '
          'the device may not allow calling the system ping; use '
          'TCP / UDP instead';
    }
    m = RegExp(r'^系统 ping 未产出可用结果（exit=(-?\d+)(?:：(.+))?），请改用 TCP / UDP 测$')
        .firstMatch(raw);
    if (m != null) {
      final String snippet = m.group(2) == null
          ? ''
          : ': ${_localizeDataMessage(context, m.group(2)!)}';
      return 'The system ping produced no usable result '
          '(exit=${m.group(1)}$snippet); use TCP / UDP instead';
    }
    m = RegExp(r'^检测失败（(.+)），没有测到数据$').firstMatch(raw);
    if (m != null) {
      return 'Check failed (${m.group(1)}); no data was collected';
    }
    // 未收录：含中文则兜底英文通用句，纯英文动态原文保留。
    if (RegExp(r'[\u4e00-\u9fff]').hasMatch(raw)) {
      return 'The check failed and no data was collected.';
    }
    return raw;
  }
}
