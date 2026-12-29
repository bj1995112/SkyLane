/// 带宽测速页：选出口（出口池 / 直连 / 实际路线）→ 选源 →
/// 明示耗流量与数据去向 → 用户点开始才测（不自动跑）。
///
/// 数据层见 data/bandwidth_speedtest.dart：经本地混合入站带
/// `probe-<poolId>` / `probe-__direct__` 测所选出口；局域网
/// 共享占混合端口时探针不下发，选池诚实禁用、只能测实际
/// 路线；未连接只能测本机直连并明示。历史保留最近 10 次。
///
/// 入口在工具页「诊断与测速」组。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../../app/l10n.dart';
import '../../core/models.dart' show ExitPool;
import '../../data/app_controller.dart';
import '../../data/bandwidth_speedtest.dart';
import '../widgets/common_widgets.dart';
import '../widgets/section_card.dart';

class SpeedtestPage extends StatefulWidget {
  const SpeedtestPage({
    super.key,
    required this.engine,
    this.controller,
    this.runner,
    this.historyStore,
    this.initialPoolId,
    this.onResult,
  });

  final EngineController engine;

  /// 提供局域网共享设置（判断探针是否可用）；没有时按未占用处理。
  final AppController? controller;

  /// 测试注入；生产留空用真传输层。
  final BandwidthSpeedtestRunner? runner;
  final SpeedtestHistoryStore? historyStore;

  /// 打开时默认选中的出口池。
  final String? initialPoolId;

  /// 每次测完回调。
  final void Function(SpeedtestResult result)? onResult;

  /// 带 Scaffold 的路由，工具页直接 push。
  static Route<void> route({
    required EngineController engine,
    AppController? controller,
    String? initialPoolId,
    void Function(SpeedtestResult result)? onResult,
  }) {
    return MaterialPageRoute<void>(
      builder: (BuildContext context) => Scaffold(
        body: SpeedtestPage(
          engine: engine,
          controller: controller,
          initialPoolId: initialPoolId,
          onResult: onResult,
        ),
      ),
    );
  }

  @override
  State<SpeedtestPage> createState() => _SpeedtestPageState();
}

class _ExitChoice {
  const _ExitChoice(this.exit, {this.enabled = true, this.note});

  final SpeedtestExit exit;
  final bool enabled;

  /// 禁用原因 / 口径说明，显示在选项下。
  final String? note;

  String get key => switch (exit.kind) {
        SpeedtestExitKind.pool => 'pool:${exit.poolId}',
        SpeedtestExitKind.direct => 'direct',
        SpeedtestExitKind.actualRoute => 'actual',
      };
}

class _SpeedtestPageState extends State<SpeedtestPage> {
  late final BandwidthSpeedtestRunner _runner = widget.runner ??
      BandwidthSpeedtestRunner(historyStore: widget.historyStore);
  final TextEditingController _customUrlController = TextEditingController();

  String? _selectedExitKey;
  SpeedtestSourceKind _sourceKind = SpeedtestSourceKind.mlabNdt7;
  bool _saver = false;
  bool _running = false;
  SpeedtestCancelToken? _cancelToken;
  SpeedtestProgress? _progress;
  SpeedtestResult? _result;
  String? _error;
  List<SpeedtestResult> _history = const <SpeedtestResult>[];

  EngineController get _engine => widget.engine;

  bool get _lanSharesMixed {
    final settings = widget.controller?.settings;
    if (settings == null) return false;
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
    widget.controller?.addListener(_onExternalChange);
    _loadHistoryAndCustomUrl();
  }

  @override
  void dispose() {
    _cancelToken?.cancel();
    _engine.removeListener(_onExternalChange);
    widget.controller?.removeListener(_onExternalChange);
    _customUrlController.dispose();
    super.dispose();
  }

  void _onExternalChange() {
    if (mounted && !_running) setState(() {});
  }

  Future<SpeedtestHistoryStore> _store() async =>
      widget.historyStore ??
      _runner.historyStore ??
      await defaultSpeedtestHistoryStore();

  Future<void> _loadHistoryAndCustomUrl() async {
    try {
      final SpeedtestHistoryStore store = await _store();
      final List<SpeedtestResult> history = await store.load();
      final String? customUrl = await store.loadCustomSourceUrl();
      if (!mounted) return;
      setState(() {
        _history = history;
        if (customUrl != null && _customUrlController.text.isEmpty) {
          _customUrlController.text = customUrl;
        }
      });
    } catch (_) {
      // 历史读失败不挡测速。
    }
  }

  List<_ExitChoice> _exitChoices() {
    final profile = _engine.profile;
    final bool connected = _engine.connected;
    final int mixedPort = profile.mixedPort;
    final List<ExitPool> pools = profile.pools;
    if (_lanSharesMixed) {
      const String reason = '局域网共享占用混合端口，探针用户未下发，不可选池 / 直连';
      return <_ExitChoice>[
        const _ExitChoice(
          SpeedtestExit.actualRoute('实际路线'),
          note: '局域网共享占用混合端口，只能测当前分流的实际路线',
        ),
        for (final ExitPool pool in pools)
          _ExitChoice(SpeedtestExit.pool(pool.id, pool.name),
              enabled: false, note: reason),
        const _ExitChoice(SpeedtestExit.direct(), enabled: false, note: reason),
      ];
    }
    if (!connected) {
      return <_ExitChoice>[
        const _ExitChoice(
          SpeedtestExit.direct('直连（未连接 · 本机）'),
          note: '未连接：测的是本机直连带宽，不代表任何出口池',
        ),
        for (final ExitPool pool in pools)
          _ExitChoice(SpeedtestExit.pool(pool.id, pool.name),
              enabled: false, note: '未连接，无法按出口池测速'),
      ];
    }
    if (mixedPort <= 0) {
      return <_ExitChoice>[
        const _ExitChoice(
          SpeedtestExit.direct('直连（混合端口关闭 · 本机实测）'),
          note: '混合端口关闭，无法选池；本应用流量不进 TUN，测得的是本机直连',
        ),
        for (final ExitPool pool in pools)
          _ExitChoice(SpeedtestExit.pool(pool.id, pool.name),
              enabled: false, note: '混合端口关闭，无法按出口池测速'),
      ];
    }
    final ExitPool? finalPool = profile.finalDirect
        ? null
        : (profile.poolById(profile.finalPoolId) ??
            (pools.isEmpty ? null : pools.first));
    return <_ExitChoice>[
      if (profile.finalDirect)
        const _ExitChoice(SpeedtestExit.direct('默认出口 · 直连'))
      else if (finalPool != null)
        _ExitChoice(
            SpeedtestExit.pool(finalPool.id, '默认出口 · ${finalPool.name}')),
      for (final ExitPool pool in pools)
        if (pool.id != finalPool?.id)
          _ExitChoice(SpeedtestExit.pool(pool.id, pool.name)),
      if (!profile.finalDirect)
        const _ExitChoice(SpeedtestExit.direct('直连（内核直连）')),
      const _ExitChoice(
        SpeedtestExit.actualRoute('实际路线（按分流规则）'),
        note: '不指定池，按当前分流规则命中哪条路线测哪条',
      ),
    ];
  }

  _ExitChoice _selectedChoice(List<_ExitChoice> choices) {
    for (final _ExitChoice choice in choices) {
      if (choice.key == _selectedExitKey && choice.enabled) return choice;
    }
    if (widget.initialPoolId != null) {
      for (final _ExitChoice choice in choices) {
        if (choice.exit.poolId == widget.initialPoolId && choice.enabled) {
          return choice;
        }
      }
    }
    return choices.firstWhere((_ExitChoice c) => c.enabled,
        orElse: () => choices.first);
  }

  Future<void> _start(_ExitChoice choice) async {
    final SpeedtestSource source;
    if (_sourceKind == SpeedtestSourceKind.mlabNdt7) {
      source = const SpeedtestSource.mlab();
    } else {
      final Uri? base = parseLibreSpeedBaseUrl(_customUrlController.text);
      if (base == null) {
        setState(() => _error =
            '自定义后端地址不合法：填 LibreSpeed 后端目录，如 https://speed.example.com/backend/');
        return;
      }
      source = SpeedtestSource.libreSpeed(base);
      unawaited((await _store())
          .saveCustomSourceUrl(_customUrlController.text.trim()));
    }
    final bool connected = _engine.connected;
    final int mixedPort = connected ? _engine.profile.mixedPort : 0;
    final SpeedtestCancelToken token = SpeedtestCancelToken();
    setState(() {
      _running = true;
      _cancelToken = token;
      _progress = null;
      _result = null;
      _error = null;
    });
    try {
      final SpeedtestResult result = await _runner.run(
        SpeedtestRequest(
          exit: choice.exit,
          source: source,
          proxyPort: mixedPort,
          probeAvailable: connected && mixedPort > 0 && !_lanSharesMixed,
          probeUnavailableReason:
              _lanSharesMixed ? '局域网共享占用混合端口时不可选池 / 直连测速，只能测实际路线' : null,
          options: _saver ? SpeedtestOptions.saver : SpeedtestOptions.standard,
        ),
        cancelToken: token,
        onProgress: (SpeedtestProgress p) {
          if (mounted) setState(() => _progress = p);
        },
      );
      if (!mounted) return;
      setState(() => _result = result);
      widget.onResult?.call(result);
      await _loadHistoryAndCustomUrl();
    } on SpeedtestException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.isCancelled ? '已取消，未记录本次结果' : e.message);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '测速失败（${e.runtimeType}），未记录本次结果');
    } finally {
      if (mounted) {
        setState(() {
          _running = false;
          _cancelToken = null;
        });
      }
    }
  }

  String _phaseLabel(SpeedtestPhase phase) => switch (phase) {
        SpeedtestPhase.locating => '分配测速服务器…',
        SpeedtestPhase.latency => '测延迟…',
        SpeedtestPhase.download => '测下载…',
        SpeedtestPhase.upload => '测上传…',
        SpeedtestPhase.done => '完成',
      };

  String _latencyBasisLabel(String? basis) => switch (basis) {
        'tcp-rtt' => 'TCP RTT（服务器回报）',
        'http-rtt' => 'HTTP 往返',
        'handshake' => '建连耗时（含 TLS，偏大）',
        _ => '',
      };

  @override
  Widget build(BuildContext context) {
    final List<_ExitChoice> choices = _exitChoices();
    final _ExitChoice selected = _selectedChoice(choices);
    final SpeedtestOptions options =
        _saver ? SpeedtestOptions.saver : SpeedtestOptions.standard;
    return ListView(
      padding: EdgeInsets.fromLTRB(
        AppSpacing.page,
        AppSpacing.page,
        AppSpacing.page,
        AppSpacing.pageBottom + MediaQuery.viewPaddingOf(context).bottom,
      ),
      children: <Widget>[
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const Icon(Icons.chevron_left, size: 20),
            label: Text(context.tr('返回')),
          ),
        ),
        PageHeader(
          number: '',
          title: context.pick('带宽测速', 'Bandwidth test'),
          subtitle: context.pick(
            '真实下载 / 上传 / 延迟，按所选出口实测',
            'Real download / upload / latency via the selected exit',
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        SectionCard(
          title: context.pick('这个工具是干什么的', 'What this tool does'),
          child: Text(
            context.pick(
              '① 干什么：真跑数据测所选出口的下载 / 上传带宽（Mbps）、延迟和抖动，不是只测节点延迟。\n'
              '② 什么时候用：换节点前后对比快慢、怀疑节点限速、看视频卡顿时。测速真耗流量，开始前会明示上限，可取消。\n'
              '③ 结果怎么看：下载 / 上传越大越快，延迟和抖动越小越稳；和历史记录对比，同一出口多次结果接近才可信。',
              '1) What: measures real download / upload bandwidth (Mbps), latency and jitter via the selected exit.\n'
              '2) When: comparing nodes or checking for throttling. It uses real data; the cap is shown before starting and it can be cancelled.\n'
              '3) Reading: higher Mbps is faster; lower latency and jitter is steadier. Compare with history.',
            ),
            style: AppText.of(context).body(),
          ),
        ),
        const SizedBox(height: AppSpacing.cardGap),
        _metricsCard(context),
        const SizedBox(height: AppSpacing.cardGap),
        SectionCard(
          title: context.pick('测哪个出口', 'Exit to measure'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.sm,
                children: <Widget>[
                  for (final _ExitChoice choice in choices)
                    ChoiceChip(
                      label: Text(choice.exit.label),
                      selected: choice.key == selected.key,
                      onSelected: (!_running && choice.enabled)
                          ? (_) => setState(() => _selectedExitKey = choice.key)
                          : null,
                    ),
                ],
              ),
              if (selected.note != null) ...<Widget>[
                const SizedBox(height: AppSpacing.sm),
                Text(selected.note!,
                    style:
                        AppText.of(context).bodySmall(context.palette.warning)),
              ],
              for (final _ExitChoice choice in choices)
                if (!choice.enabled && choice.note != null)
                  Padding(
                    padding: const EdgeInsets.only(top: AppSpacing.xs),
                    child: Text(
                      '${choice.exit.label}：${choice.note}',
                      style: AppText.of(context).caption(),
                    ),
                  ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.cardGap),
        SectionCard(
          title: context.pick('测速源', 'Test source'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Wrap(
                spacing: AppSpacing.sm,
                children: <Widget>[
                  ChoiceChip(
                    label: const Text('M-Lab NDT7'),
                    selected: _sourceKind == SpeedtestSourceKind.mlabNdt7,
                    onSelected: _running
                        ? null
                        : (_) => setState(
                            () => _sourceKind = SpeedtestSourceKind.mlabNdt7),
                  ),
                  ChoiceChip(
                    label: Text(context.pick('自定义后端', 'Custom backend')),
                    selected:
                        _sourceKind == SpeedtestSourceKind.libreSpeedCustom,
                    onSelected: _running
                        ? null
                        : (_) => setState(() =>
                            _sourceKind = SpeedtestSourceKind.libreSpeedCustom),
                  ),
                  ChoiceChip(
                    label: Text(context.pick('省流（3 秒）', 'Saver (3s)')),
                    selected: _saver,
                    onSelected: _running
                        ? null
                        : (_) => setState(() => _saver = !_saver),
                  ),
                ],
              ),
              if (_sourceKind ==
                  SpeedtestSourceKind.libreSpeedCustom) ...<Widget>[
                const SizedBox(height: AppSpacing.sm),
                TextField(
                  controller: _customUrlController,
                  enabled: !_running,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  decoration: InputDecoration(
                    labelText: context.pick(
                        'LibreSpeed 后端地址', 'LibreSpeed backend URL'),
                    hintText: 'https://speed.example.com/backend/',
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  context.pick(
                    '填你自己的 LibreSpeed 后端（自建 / 局域网均可，填站点根会自动试 backend/ 子目录）。数据只发往该后端；http 明文地址仅建议局域网内使用。',
                    'Your own LibreSpeed backend. Data goes only there; plain http is for LAN use.',
                  ),
                  style: AppText.of(context).caption(),
                ),
              ],
              const SizedBox(height: AppSpacing.sm),
              Text(
                '${context.pick('耗流量明示', 'Data use')}：${options.trafficHint}。',
                style: AppText.of(context).bodySmall(context.palette.warning),
              ),
              if (_sourceKind == SpeedtestSourceKind.mlabNdt7) ...<Widget>[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  context.pick(
                    'M-Lab 是开放测量平台：本次测量（含出口 IP）会被收入其公开数据集。点「开始测速」即表示知情同意；不接受请改用自定义后端。',
                    'M-Lab is an open measurement platform: this test (incl. exit IP) joins its public dataset. Starting means informed consent.',
                  ),
                  style: AppText.of(context).caption(),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: () async {
                      await Clipboard.setData(
                          const ClipboardData(text: kMlabDevelopUrl));
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                              content: Text(context.pick(
                                  '已复制 M-Lab 政策链接', 'Policy link copied'))),
                        );
                      }
                    },
                    icon: const Icon(Icons.link, size: 16),
                    label: const Text(kMlabDevelopUrl),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.cardGap),
        FilledButton.icon(
          onPressed:
              _running ? () => _cancelToken?.cancel() : () => _start(selected),
          icon: Icon(_running ? Icons.stop : Icons.speed),
          label: Text(_running
              ? context.pick('取消测速', 'Cancel')
              : context.pick('开始测速', 'Start test')),
        ),
        if (_error != null) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          Text(_error!,
              style: AppText.of(context).bodySmall(context.palette.danger)),
        ],
        const SizedBox(height: AppSpacing.cardGap),
        SectionCard(
          title: context.pick('最近测速（保留 10 次）', 'Recent tests (last 10)'),
          trailing: _history.isEmpty
              ? null
              : TextButton(
                  onPressed: _running
                      ? null
                      : () async {
                          await _runner.clearHistory();
                          await _loadHistoryAndCustomUrl();
                        },
                  child: Text(context.pick('清空', 'Clear')),
                ),
          child: _history.isEmpty
              ? Text(
                  context.pick('还没有测速记录', 'No tests yet'),
                  style: AppText.of(context).bodySmall(),
                )
              : Column(
                  children: <Widget>[
                    for (final SpeedtestResult r in _history)
                      Padding(
                        padding:
                            const EdgeInsets.symmetric(vertical: AppSpacing.xs),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(
                                    '${_timeLabel(r.startedAt)} · ${r.exitLabel}',
                                    style: AppText.of(context).body(),
                                  ),
                                  Text(
                                    '${r.sourceLabel}'
                                    '${r.serverLabel == null ? '' : ' · ${r.serverLabel}'}'
                                    '${r.isPartial ? ' · 部分失败' : ''}',
                                    style: AppText.of(context).caption(),
                                  ),
                                ],
                              ),
                            ),
                            Text(
                              '↓ ${formatSpeedtestMbps(r.downloadMbps)}  '
                              '↑ ${formatSpeedtestMbps(r.uploadMbps)} Mbps\n'
                              '${r.latencyMs == null ? '延迟 —' : '延迟 ${r.latencyMs!.toStringAsFixed(0)} ms'}',
                              textAlign: TextAlign.right,
                              style: AppText.of(context).mono(size: 12),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
        ),
      ],
    );
  }

  String _timeLabel(DateTime at) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${at.month}/${at.day} ${two(at.hour)}:${two(at.minute)}';
  }

  Widget _metricsCard(BuildContext context) {
    final SpeedtestProgress? p = _progress;
    final SpeedtestResult? r = _result;
    final double? down = r?.downloadMbps ?? p?.downloadMbps;
    final double? up = r?.uploadMbps ?? p?.uploadMbps;
    final double? latency = r?.latencyMs ?? p?.latencyMs;
    final double? jitter = r?.jitterMs ?? p?.jitterMs;
    final String? server = r?.serverLabel ?? p?.serverLabel;
    Widget metric(String label, String value, String unit) {
      return Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(label, style: AppText.of(context).caption()),
            const SizedBox(height: AppSpacing.xxs),
            Text.rich(
              TextSpan(children: <InlineSpan>[
                TextSpan(
                  text: value,
                  style: AppText.of(context)
                      .mono(size: AppType.metricLarge, weight: FontWeight.w700),
                ),
                TextSpan(text: ' $unit', style: AppText.of(context).caption()),
              ]),
            ),
          ],
        ),
      );
    }

    return SectionCard(
      title: _running && p != null
          ? _phaseLabel(p.phase)
          : (r != null
              ? context.pick('本次结果', 'Result')
              : context.pick('尚未测速', 'Not tested yet')),
      subtitle:
          server == null ? null : '${context.pick('服务器', 'Server')}：$server',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(children: <Widget>[
            metric(context.pick('下载', 'Download'), formatSpeedtestMbps(down),
                'Mbps'),
            metric(
                context.pick('上传', 'Upload'), formatSpeedtestMbps(up), 'Mbps'),
          ]),
          const SizedBox(height: AppSpacing.md),
          Row(children: <Widget>[
            metric(
              context.pick('延迟', 'Latency'),
              latency == null ? '—' : latency.toStringAsFixed(0),
              'ms',
            ),
            metric(
              context.pick('抖动', 'Jitter'),
              jitter == null ? '—' : jitter.toStringAsFixed(1),
              'ms',
            ),
          ]),
          if (_running && p != null) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            const LinearProgressIndicator(),
            const SizedBox(height: AppSpacing.xs),
            Text(
              '已传输 ↓ ${formatSpeedtestBytes(p.bytesDown)} · '
              '↑ ${formatSpeedtestBytes(p.bytesUp)}',
              style: AppText.of(context).caption(),
            ),
          ],
          if (r != null) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Text(
              '${r.exitLabel} · ${r.sourceLabel} · '
              '传输 ↓ ${formatSpeedtestBytes(r.bytesDown)} / '
              '↑ ${formatSpeedtestBytes(r.bytesUp)}'
              '${r.latencyBasis == null ? '' : ' · 延迟口径：${_latencyBasisLabel(r.latencyBasis)}'}',
              style: AppText.of(context).caption(),
            ),
            for (final String e in r.partialErrors)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.xs),
                child: Text(e,
                    style:
                        AppText.of(context).bodySmall(context.palette.warning)),
              ),
          ],
        ],
      ),
    );
  }
}

void unawaited(Future<void> future) {
  future.catchError((Object _) {});
}
