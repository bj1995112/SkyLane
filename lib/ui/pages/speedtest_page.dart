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

  /// 当前阶段开始时刻与本次选项，用于下载 / 上传进度条。
  DateTime? _phaseStartedAt;
  SpeedtestOptions _activeOptions = SpeedtestOptions.standard;
  Timer? _progressTicker;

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
    _progressTicker?.cancel();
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

  List<_ExitChoice> _exitChoices(BuildContext context) {
    final profile = _engine.profile;
    final bool connected = _engine.connected;
    final int mixedPort = profile.mixedPort;
    final List<ExitPool> pools = profile.pools;
    if (_lanSharesMixed) {
      final String reason = context.pick('局域网共享占用混合端口，探针用户未下发，不可选池 / 直连',
          'LAN sharing uses the mixed port; pool/direct probes are unavailable');
      return <_ExitChoice>[
        _ExitChoice(
          SpeedtestExit.actualRoute(context.pick('实际路线', 'Actual route')),
          note: context.pick('局域网共享占用混合端口，只能测当前分流的实际路线',
              'LAN sharing uses the mixed port; only the actual routed path can be tested'),
        ),
        for (final ExitPool pool in pools)
          _ExitChoice(SpeedtestExit.pool(pool.id, pool.name),
              enabled: false, note: reason),
        _ExitChoice(SpeedtestExit.direct(context.pick('直连', 'Direct')),
            enabled: false, note: reason),
      ];
    }
    if (!connected) {
      return <_ExitChoice>[
        _ExitChoice(
          SpeedtestExit.direct(
              context.pick('直连（未连接 · 本机）', 'Direct (offline · this device)')),
          note: context.pick('未连接：测的是本机直连带宽，不代表任何出口池',
              'Offline: this measures the device direct link, not any pool'),
        ),
        for (final ExitPool pool in pools)
          _ExitChoice(SpeedtestExit.pool(pool.id, pool.name),
              enabled: false,
              note: context.pick(
                  '未连接，无法按出口池测速', 'Offline: pool testing unavailable')),
      ];
    }
    if (mixedPort <= 0) {
      return <_ExitChoice>[
        _ExitChoice(
          SpeedtestExit.direct(context.pick(
              '直连（混合端口关闭 · 本机实测）', 'Direct (mixed port off · this device)')),
          note: context.pick('混合端口关闭，无法选池；本应用流量不进 TUN，测得的是本机直连',
              'Mixed port off: pools unavailable; this measures the device direct link'),
        ),
        for (final ExitPool pool in pools)
          _ExitChoice(SpeedtestExit.pool(pool.id, pool.name),
              enabled: false,
              note: context.pick('混合端口关闭，无法按出口池测速',
                  'Mixed port off: pool testing unavailable')),
      ];
    }
    final ExitPool? finalPool = profile.finalDirect
        ? null
        : (profile.poolById(profile.finalPoolId) ??
            (pools.isEmpty ? null : pools.first));
    return <_ExitChoice>[
      if (profile.finalDirect)
        _ExitChoice(SpeedtestExit.direct(
            context.pick('默认出口 · 直连', 'Default exit · Direct')))
      else if (finalPool != null)
        _ExitChoice(SpeedtestExit.pool(finalPool.id,
            '${context.pick('默认出口', 'Default exit')} · ${finalPool.name}')),
      for (final ExitPool pool in pools)
        if (pool.id != finalPool?.id)
          _ExitChoice(SpeedtestExit.pool(pool.id, pool.name)),
      if (!profile.finalDirect)
        _ExitChoice(SpeedtestExit.direct(
            context.pick('直连（内核直连）', 'Direct (kernel direct)'))),
      _ExitChoice(
        SpeedtestExit.actualRoute(
            context.pick('实际路线（按分流规则）', 'Actual route (by rules)')),
        note: context.pick('不指定池，按当前分流规则命中哪条路线测哪条',
            'No pool pinned; follows current routing rules'),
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
        setState(() => _error = context.pick(
            '自定义后端地址不合法：填 LibreSpeed 后端目录，如 https://speed.example.com/backend/',
            'Invalid custom backend URL, e.g. https://speed.example.com/backend/'));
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
      _phaseStartedAt = DateTime.now();
      _activeOptions =
          _saver ? SpeedtestOptions.saver : SpeedtestOptions.standard;
    });
    _progressTicker?.cancel();
    _progressTicker = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (mounted && _running) setState(() {});
    });
    try {
      final SpeedtestResult result = await _runner.run(
        SpeedtestRequest(
          exit: choice.exit,
          source: source,
          proxyPort: mixedPort,
          probeAvailable: connected && mixedPort > 0 && !_lanSharesMixed,
          probeUnavailableReason: _lanSharesMixed
              ? context.pick('局域网共享占用混合端口时不可选池 / 直连测速，只能测实际路线',
                  'LAN sharing uses the mixed port; only actual route can be tested')
              : null,
          options: _saver ? SpeedtestOptions.saver : SpeedtestOptions.standard,
        ),
        cancelToken: token,
        onProgress: (SpeedtestProgress p) {
          if (!mounted) return;
          setState(() {
            if (_progress?.phase != p.phase) {
              _phaseStartedAt = DateTime.now();
            }
            _progress = p;
          });
        },
      );
      if (!mounted) return;
      setState(() => _result = result);
      widget.onResult?.call(result);
      await _loadHistoryAndCustomUrl();
    } on SpeedtestException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.isCancelled
          ? context.pick('已取消，未记录本次结果', 'Cancelled; nothing recorded')
          : e.message);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = context.pick('测速失败，请重试或换测速源，未记录本次结果',
          'Test failed; retry or change source. Nothing recorded'));
    } finally {
      _progressTicker?.cancel();
      _progressTicker = null;
      if (mounted) {
        setState(() {
          _running = false;
          _cancelToken = null;
        });
      }
    }
  }

  String _phaseLabel(BuildContext context, SpeedtestPhase phase) =>
      switch (phase) {
        SpeedtestPhase.locating =>
          context.pick('分配测速服务器…', 'Finding a test server…'),
        SpeedtestPhase.latency => context.pick('测延迟…', 'Measuring latency…'),
        SpeedtestPhase.download =>
          context.pick('下载测速中…', 'Measuring download…'),
        SpeedtestPhase.upload => context.pick('上传测速中…', 'Measuring upload…'),
        SpeedtestPhase.done => context.pick('完成', 'Done'),
      };

  /// 下载 / 上传阶段的确定进度；分配与延迟阶段返回 null（不定进度）。
  double? _phaseFraction() {
    final SpeedtestProgress? p = _progress;
    final DateTime? started = _phaseStartedAt;
    if (!_running || p == null || started == null) return null;
    final Duration total = switch (p.phase) {
      SpeedtestPhase.download => _activeOptions.downloadDuration,
      SpeedtestPhase.upload => _activeOptions.uploadDuration,
      _ => Duration.zero,
    };
    if (total == Duration.zero) return null;
    final double fraction = DateTime.now().difference(started).inMilliseconds /
        total.inMilliseconds;
    return fraction.clamp(0.02, 0.98);
  }

  String _latencyBasisLabel(
          BuildContext context, String? basis, SpeedtestExitKind exitKind) =>
      switch (basis) {
        // 服务器 TCP_INFO MinRTT 是「测速出口 ↔ 服务器」的
        // 往返：经出口池测时出口在节点处，不含手机到节点那
        // 一段、数字会比节点延迟小；直连测时没有节点，出口
        // 就是本机，再说「出口节点…不含手机到节点」是错的
        // （真机直连截图即此文案）。实际路线按分流可能经
        // 节点也可能直连，用「测速出口」一词两边都成立。
        'tcp-rtt' when exitKind == SpeedtestExitKind.direct => context.pick(
            '本机到测速服务器的 TCP RTT（服务器回报，直连口径）',
            'TCP RTT from this device to test server (server-reported, direct)',
          ),
        'tcp-rtt' => context.pick(
            '测速出口到测速服务器的 TCP RTT（服务器回报，经节点时不含手机到节点那一段）',
            'TCP RTT from test exit to test server (server-reported; via a node it excludes phone-to-node)',
          ),
        'http-rtt' => context.pick('HTTP 往返', 'HTTP round trip'),
        'handshake' =>
          context.pick('建连耗时（含 TLS，偏大）', 'Handshake time (incl. TLS)'),
        _ => '',
      };

  Future<void> _showPurpose(BuildContext context) {
    return showDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.card),
        ),
        title: Text(dialogContext.pick('这个工具是干什么的', 'What this tool does')),
        content: SingleChildScrollView(
          child: Text(
            dialogContext.pick(
              '① 干什么：真跑数据测所选出口的下载 / 上传带宽（Mbps）、延迟和抖动，不是只测节点延迟。\n\n'
                  '② 什么时候用：换节点前后对比快慢、怀疑节点限速、看视频卡顿时。测速真耗流量，开始前会明示上限，可取消。\n\n'
                  '③ 结果怎么看：下载 / 上传越大越快，延迟和抖动越小越稳；和历史记录对比，同一出口多次结果接近才可信。这是单条连接的测速（NDT7 官方口径），多线程测速软件数字通常更高、不可直接比；下载低于上传多半是线路 / 节点下行真实不对称，不一定是测错。经节点测时延迟是出口节点到测速服务器的往返、不含手机到节点那一段，会比节点延迟小；直连测时延迟是本机到测速服务器的往返。省流（3 秒）爬坡占比大、结果偏低，只适合粗看。',
              '1) What: measures real download / upload bandwidth (Mbps), latency and jitter via the selected exit.\n\n'
                  '2) When: comparing nodes or checking for throttling. It uses real data; the cap is shown before starting and it can be cancelled.\n\n'
                  '3) Reading: higher Mbps is faster; lower latency and jitter is steadier. Compare with history. This is a single-connection test (official NDT7 basis); multi-thread speed tests usually read higher and are not directly comparable. Download below upload usually reflects real downlink asymmetry. Via a node, latency is exit-node-to-server RTT excluding phone-to-node; direct, it is device-to-server RTT. Saver (3s) reads low and is only a rough check.',
            ),
            style: AppText.of(dialogContext).body(),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(dialogContext.pick('知道了', 'Got it')),
          ),
        ],
      ),
    );
  }

  /// 单选胶囊：选中黑底白字带勾；长标签在卡宽内折行不溢出。
  Widget _capsule(
    BuildContext context, {
    required String label,
    required bool selected,
    required bool enabled,
    required VoidCallback? onTap,
  }) {
    final double maxWidth = MediaQuery.sizeOf(context).width -
        AppSpacing.page * 2 -
        AppSpacing.cardPadding * 2;
    final Color foreground = selected
        ? context.palette.capsuleSelectedText
        : (enabled ? context.palette.textPrimary : context.palette.textMuted);
    return Semantics(
      button: true,
      selected: selected,
      enabled: enabled,
      label: label,
      child: Material(
        color: selected
            ? context.palette.capsuleSelected
            : context.palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: InkWell(
          onTap: enabled ? onTap : null,
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: Container(
            constraints: BoxConstraints(minHeight: 44, maxWidth: maxWidth),
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.lg,
              vertical: AppSpacing.s10,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (selected) ...<Widget>[
                  Icon(Icons.check, size: 16, color: foreground),
                  const SizedBox(width: AppSpacing.s6),
                ],
                Flexible(
                  child: Text(
                    label,
                    style: AppText.of(context).body(foreground).copyWith(
                          fontWeight:
                              selected ? FontWeight.w700 : FontWeight.w400,
                        ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _trafficHint(BuildContext context, SpeedtestOptions options) {
    final int perDirection =
        (options.maxBytesPerDirection / 1024 / 1024).round();
    return context.pick(
      '耗流量明示：每方向最长 ${options.downloadDuration.inSeconds} 秒、最多约 $perDirection MB，上下行合计最多约 ${perDirection * 2} MB',
      'Data use: up to ${options.downloadDuration.inSeconds}s and ~$perDirection MB per direction, ~${perDirection * 2} MB total',
    );
  }

  @override
  Widget build(BuildContext context) {
    final List<_ExitChoice> choices = _exitChoices(context);
    final _ExitChoice selected = _selectedChoice(choices);
    final SpeedtestOptions options =
        _saver ? SpeedtestOptions.saver : SpeedtestOptions.standard;
    final Set<String> disabledReasons = <String>{
      for (final _ExitChoice choice in choices)
        if (!choice.enabled && choice.note != null) choice.note!,
    };
    return ListView(
      padding: EdgeInsets.fromLTRB(
        AppSpacing.page,
        AppSpacing.md,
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
          trailing: IconButton(
            tooltip: context.pick('这个工具是干什么的', 'What this tool does'),
            onPressed: () => _showPurpose(context),
            icon: const Icon(Icons.info_outline),
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          context.pick(
            '换节点对比、怀疑限速时用 · 真耗流量，开始前看上限',
            'Compare nodes or check throttling · uses real data, cap shown first',
          ),
          style: AppText.of(context).caption(),
        ),
        const SizedBox(height: AppSpacing.md),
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
                    _capsule(
                      context,
                      label: choice.exit.label,
                      selected: choice.key == selected.key,
                      enabled: choice.enabled && !_running,
                      onTap: () =>
                          setState(() => _selectedExitKey = choice.key),
                    ),
                ],
              ),
              if (selected.note != null) ...<Widget>[
                const SizedBox(height: AppSpacing.sm),
                Text(selected.note!,
                    style:
                        AppText.of(context).bodySmall(context.palette.warning)),
              ],
              for (final String reason in disabledReasons)
                if (reason != selected.note)
                  Padding(
                    padding: const EdgeInsets.only(top: AppSpacing.xs),
                    child: Text(
                      '${context.pick('不可选', 'Unavailable')}：$reason',
                      style: AppText.of(context).caption(),
                    ),
                  ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: <Widget>[
            _capsule(
              context,
              label: 'M-Lab NDT7',
              selected: _sourceKind == SpeedtestSourceKind.mlabNdt7,
              enabled: !_running,
              onTap: () =>
                  setState(() => _sourceKind = SpeedtestSourceKind.mlabNdt7),
            ),
            _capsule(
              context,
              label: context.pick('自定义后端', 'Custom backend'),
              selected: _sourceKind == SpeedtestSourceKind.libreSpeedCustom,
              enabled: !_running,
              onTap: () => setState(
                  () => _sourceKind = SpeedtestSourceKind.libreSpeedCustom),
            ),
            _capsule(
              context,
              label: context.pick('省流（3 秒）', 'Saver (3s)'),
              selected: _saver,
              enabled: !_running,
              onTap: () => setState(() => _saver = !_saver),
            ),
          ],
        ),
        if (_sourceKind == SpeedtestSourceKind.libreSpeedCustom) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          TextField(
            controller: _customUrlController,
            enabled: !_running,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: InputDecoration(
              labelText:
                  context.pick('LibreSpeed 后端地址', 'LibreSpeed backend URL'),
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
        const SizedBox(height: AppSpacing.md),
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 220, maxWidth: 360),
            child: SizedBox(
              width: MediaQuery.sizeOf(context).width * 0.78,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: context.palette.capsuleSelected,
                  foregroundColor: context.palette.capsuleSelectedText,
                  minimumSize: const Size(0, 56),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                  textStyle: const TextStyle(
                    fontFamily: AppFonts.ui,
                    fontFamilyFallback: AppFonts.uiFallback,
                    fontSize: AppType.subtitle,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                onPressed: _running
                    ? () => _cancelToken?.cancel()
                    : () => _start(selected),
                icon: Icon(_running ? Icons.stop : Icons.speed),
                label: Text(_running
                    ? context.pick('取消测速', 'Cancel')
                    : context.pick('开始测速', 'Start test')),
              ),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          _trafficHint(context, options),
          textAlign: TextAlign.center,
          style: AppText.of(context).bodySmall(context.palette.warning),
        ),
        if (_sourceKind == SpeedtestSourceKind.mlabNdt7) ...<Widget>[
          const SizedBox(height: AppSpacing.xs),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: Text(
                  context.pick(
                    'M-Lab 是开放测量平台：本次测量（含出口 IP）会被收入其公开数据集。点「开始测速」即表示知情同意；不接受请改用自定义后端。',
                    'M-Lab is an open measurement platform: this test (incl. exit IP) joins its public dataset. Starting means informed consent.',
                  ),
                  style: AppText.of(context).caption(),
                ),
              ),
              IconButton(
                tooltip: context.pick('复制 M-Lab 政策链接', 'Copy policy link'),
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
                icon: const Icon(Icons.link, size: 18),
              ),
            ],
          ),
        ],
        if (_error != null) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          Text(
            _error!,
            textAlign: TextAlign.center,
            style: AppText.of(context).bodySmall(context.palette.danger),
          ),
        ],
        const SizedBox(height: AppSpacing.cardGap),
        _metricsCard(context, selected),
        const SizedBox(height: AppSpacing.cardGap),
        _historyCard(context),
      ],
    );
  }

  String _timeLabel(DateTime at) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${at.month}/${at.day} ${two(at.hour)}:${two(at.minute)}';
  }

  Widget _historyCard(BuildContext context) {
    return SectionCard(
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
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                for (int i = 0; i < _history.length; i++) ...<Widget>[
                  if (i > 0) const Divider(height: AppSpacing.lg),
                  Text(
                    '${_timeLabel(_history[i].startedAt)} · ${_history[i].exitLabel}',
                    style: AppText.of(context).body(),
                  ),
                  Text(
                    '${_history[i].sourceLabel}'
                    '${_history[i].serverLabel == null ? '' : ' · ${_history[i].serverLabel}'}'
                    '${_history[i].isPartial ? ' · ${context.pick('部分失败', 'Partial failure')}' : ''}',
                    style: AppText.of(context).caption(),
                  ),
                  const SizedBox(height: AppSpacing.xxs),
                  Text(
                    '↓ ${formatSpeedtestMbps(_history[i].downloadMbps)}  '
                    '↑ ${formatSpeedtestMbps(_history[i].uploadMbps)} Mbps · '
                    '${_history[i].latencyMs == null ? '${context.pick('延迟', 'Latency')} —' : '${context.pick('延迟', 'Latency')} ${_history[i].latencyMs!.toStringAsFixed(0)} ms'}',
                    style: AppText.of(context).mono(size: 12),
                  ),
                ],
              ],
            ),
    );
  }

  Widget _metricsCard(BuildContext context, _ExitChoice selected) {
    final SpeedtestProgress? p = _progress;
    final SpeedtestResult? r = _result;
    final double? down = r?.downloadMbps ?? p?.downloadMbps;
    final double? up = r?.uploadMbps ?? p?.uploadMbps;
    final double? latency = r?.latencyMs ?? p?.latencyMs;
    final double? jitter = r?.jitterMs ?? p?.jitterMs;
    final String? server = r?.serverLabel ?? p?.serverLabel;
    final String exitLabel = r?.exitLabel ?? selected.exit.label;
    Widget bigMetric(String label, String value) {
      return Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(label, style: AppText.of(context).caption()),
            const SizedBox(height: AppSpacing.xxs),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text.rich(
                TextSpan(children: <InlineSpan>[
                  TextSpan(
                    text: value,
                    style: AppText.of(context).mono(
                        size: AppType.metricXLarge, weight: FontWeight.w700),
                  ),
                  TextSpan(text: ' Mbps', style: AppText.of(context).caption()),
                ]),
              ),
            ),
          ],
        ),
      );
    }

    Widget smallMetric(String label, String value) {
      return Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(label, style: AppText.of(context).caption()),
            const SizedBox(height: AppSpacing.xxs),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text.rich(
                TextSpan(children: <InlineSpan>[
                  TextSpan(
                    text: value,
                    style: AppText.of(context).mono(
                        size: AppType.bodyStrong, weight: FontWeight.w700),
                  ),
                  TextSpan(text: ' ms', style: AppText.of(context).caption()),
                ]),
              ),
            ),
          ],
        ),
      );
    }

    return SectionCard(
      title: _running && p != null
          ? _phaseLabel(context, p.phase)
          : (r != null
              ? context.pick('本次结果', 'Result')
              : context.pick('尚未测速', 'Not tested yet')),
      subtitle: server == null
          ? exitLabel
          : '$exitLabel · ${context.pick('服务器', 'Server')}：$server',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(children: <Widget>[
            bigMetric(
                context.pick('下载', 'Download'), formatSpeedtestMbps(down)),
            const SizedBox(width: AppSpacing.md),
            bigMetric(context.pick('上传', 'Upload'), formatSpeedtestMbps(up)),
          ]),
          const SizedBox(height: AppSpacing.md),
          Row(children: <Widget>[
            smallMetric(
              context.pick('延迟', 'Latency'),
              latency == null ? '—' : latency.toStringAsFixed(0),
            ),
            const SizedBox(width: AppSpacing.md),
            smallMetric(
              context.pick('抖动', 'Jitter'),
              jitter == null ? '—' : jitter.toStringAsFixed(1),
            ),
          ]),
          if (r?.latencyBasis != null) ...<Widget>[
            const SizedBox(height: AppSpacing.xs),
            Text(
              '${context.pick('延迟口径', 'Latency basis')}：${_latencyBasisLabel(context, r!.latencyBasis, r.exitKind)}',
              style: AppText.of(context).caption(),
            ),
          ],
          if (_running && p != null) ...<Widget>[
            const SizedBox(height: AppSpacing.md),
            LinearProgressIndicator(value: _phaseFraction()),
            const SizedBox(height: AppSpacing.xs),
            Text(
              '${_phaseLabel(context, p.phase)} '
              '${context.pick('已传输', 'Transferred')} ↓ ${formatSpeedtestBytes(p.bytesDown)} · '
              '↑ ${formatSpeedtestBytes(p.bytesUp)}',
              style: AppText.of(context).caption(),
            ),
          ],
          if (r != null) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Text(
              '${r.sourceLabel} · '
              '${context.pick('传输', 'Transferred')} ↓ ${formatSpeedtestBytes(r.bytesDown)} / '
              '↑ ${formatSpeedtestBytes(r.bytesUp)}',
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
