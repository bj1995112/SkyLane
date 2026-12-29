/// STUN / NAT 类型检测面板：选出口（池 / 实际路线 /
/// 本机直连）→ 点开始才测 → 结果与判定依据原样展示，
/// 可同时对比本机直连，分清本地网络还是节点的问题。
///
/// 数据层见 data/stun_nat.dart：选池 / 实际路线经本地
/// 混合入站 SOCKS5 UDP ASSOCIATE 带探针 / 普通用户
/// 实测，直连为本机 UDP socket（本应用排除出 TUN，
/// 真实直连）。局域网共享占混合端口时探针不下发，
/// 选池禁用并明示、只能测实际路线（与网络卡 / 测速
/// 同一口径）；未连接 / 混合端口关闭时只能测本机直连。
/// 本工具只诊断，不自动改选节点 / 池选择。
///
/// 接入（协调者合流时一行）：
/// `StunNatPanel(engine: engine, controller: controller)`
/// 独立成卡放工具页诊断分组；若塞进已有卡片容器，
/// 传 `embedded: true` 去掉自带卡框。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../../app/l10n.dart';
import '../../core/models.dart' show ExitPool;
import '../../data/app_controller.dart';
import '../../data/stun_nat.dart';
import 'common_widgets.dart';
import 'section_card.dart';

class StunNatPanel extends StatefulWidget {
  const StunNatPanel({
    super.key,
    required this.engine,
    required this.controller,
    this.runner,
    this.initialPoolId,
    this.embedded = false,
  });

  final EngineController engine;
  final AppController controller;

  /// 测试注入；生产留空用真传输层。
  final StunNatRunner? runner;

  /// 打开时默认选中的出口池。
  final String? initialPoolId;

  /// true 时不自带卡框（塞进已有容器时用）。
  final bool embedded;

  @override
  State<StunNatPanel> createState() => _StunNatPanelState();
}

class _ExitChoice {
  const _ExitChoice(this.exit, {this.enabled = true, this.note});

  final StunExit exit;
  final bool enabled;

  /// 禁用原因 / 口径说明，显示在选择抽屉与选择器下方。
  final String? note;

  String get key => switch (exit.kind) {
        StunExitKind.pool => 'pool:${exit.poolId}',
        StunExitKind.direct => 'direct',
        StunExitKind.actualRoute => 'actual',
      };
}

class _StunNatPanelState extends State<StunNatPanel> {
  late final StunNatRunner _runner = widget.runner ?? StunNatRunner();

  String? _selectedExitKey;
  bool _compareDirect = true;
  bool _helpExpanded = false;
  bool _running = false;
  StunCancelToken? _cancelToken;
  String? _progressLabel;
  List<StunProbeResult> _results = const <StunProbeResult>[];
  String? _error;

  EngineController get _engine => widget.engine;

  /// 局域网共享是否占用混合端口（与 speedtest_page /
  /// compiler 同一判定：启用 + 凭据完整 + 端口重合）。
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
    super.dispose();
  }

  void _onExternalChange() {
    if (mounted && !_running) setState(() {});
  }

  List<_ExitChoice> _exitChoices(BuildContext context) {
    final profile = _engine.profile;
    final bool connected = _engine.connected;
    final int mixedPort = profile.mixedPort;
    final List<ExitPool> pools = profile.pools;
    final _ExitChoice directChoice = _ExitChoice(
      StunExit.direct(context.pick('直连（本机）', 'Direct (this device)')),
      note: context.pick(
        '本机 UDP 直发，不经内核，测本地网络的 NAT',
        'Local UDP sent directly, bypassing the core; measures the '
            'local network NAT',
      ),
    );
    if (_lanSharesMixed) {
      final String reason = context.pick(
        '局域网共享占用混合端口，探针用户未下发，不可选池',
        'LAN sharing occupies the mixed port and the probe user is not '
            'provisioned, so pools cannot be selected',
      );
      return <_ExitChoice>[
        _ExitChoice(
          StunExit.actualRoute(context.pick('实际路线', 'Actual route')),
          note: context.pick(
            '局域网共享占用混合端口，只能测当前分流的实际路线',
            'LAN sharing occupies the mixed port; only the actual '
                'routed path can be measured',
          ),
        ),
        directChoice,
        for (final ExitPool pool in pools)
          _ExitChoice(StunExit.pool(pool.id, pool.name),
              enabled: false, note: reason),
      ];
    }
    if (!connected) {
      return <_ExitChoice>[
        directChoice,
        for (final ExitPool pool in pools)
          _ExitChoice(StunExit.pool(pool.id, pool.name),
              enabled: false,
              note: context.pick('未连接，无法按出口池检测',
                  'Not connected; cannot measure by exit pool')),
        _ExitChoice(StunExit.actualRoute(context.pick('实际路线', 'Actual route')),
            enabled: false,
            note: context.pick(
                '未连接，没有实际路线可测', 'Not connected; no actual route to measure')),
      ];
    }
    if (mixedPort <= 0) {
      return <_ExitChoice>[
        directChoice,
        for (final ExitPool pool in pools)
          _ExitChoice(StunExit.pool(pool.id, pool.name),
              enabled: false,
              note: context.pick('混合端口关闭，无法按出口池检测',
                  'Mixed port is off; cannot measure by exit pool')),
        _ExitChoice(StunExit.actualRoute(context.pick('实际路线', 'Actual route')),
            enabled: false,
            note: context.pick('混合端口关闭，无法测实际路线',
                'Mixed port is off; cannot measure the actual route')),
      ];
    }
    final ExitPool? finalPool = profile.finalDirect
        ? null
        : (profile.poolById(profile.finalPoolId) ??
            (pools.isEmpty ? null : pools.first));
    return <_ExitChoice>[
      if (profile.finalDirect)
        _ExitChoice(
            StunExit.direct(context.pick(
                '默认出口 · 直连（本机）', 'Default exit · Direct (this device)')),
            note: context.pick(
              '默认出口为直连；此项测本机直连 NAT',
              'The default exit is direct; this measures the local '
                  'direct NAT',
            ))
      else if (finalPool != null)
        _ExitChoice(StunExit.pool(finalPool.id,
            '${context.pick('默认出口', 'Default exit')} · ${finalPool.name}')),
      for (final ExitPool pool in pools)
        if (pool.id != finalPool?.id)
          _ExitChoice(StunExit.pool(pool.id, pool.name)),
      if (!profile.finalDirect) directChoice,
      _ExitChoice(
        StunExit.actualRoute(
            context.pick('实际路线（按分流规则）', 'Actual route (by routing rules)')),
        note: context.pick(
          '不指定池，按当前分流规则命中哪条路线测哪条',
          'No pool pinned; measures whichever route current routing '
              'rules hit',
        ),
      ),
    ];
  }

  /// 出口展示名按当前界面语言渲染：选择项每帧重建已是当前
  /// 语言，但已出结果里存的是检测时的标签，切换语言后靠
  /// 这里映射跟随。池名是用户数据，原样保留。
  String _exitDisplayLabel(BuildContext context, StunExit exit) {
    final String label = exit.label;
    final bool isDefault =
        label.contains('默认出口') || label.contains('Default exit');
    return switch (exit.kind) {
      StunExitKind.direct => isDefault
          ? context.pick('默认出口 · 直连（本机）', 'Default exit · Direct (this device)')
          : context.pick('直连（本机）', 'Direct (this device)'),
      StunExitKind.actualRoute =>
        (label.contains('按分流规则') || label.contains('by routing rules'))
            ? context.pick('实际路线（按分流规则）', 'Actual route (by routing rules)')
            : context.pick('实际路线', 'Actual route'),
      StunExitKind.pool => isDefault
          ? '${context.pick('默认出口', 'Default exit')} · '
              '${label.split('·').last.trim()}'
          : label,
    };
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

  Future<void> _start(BuildContext context, _ExitChoice choice) async {
    // 语言在开始时定格：进度 / 错误 / 结果文案整轮同语言，
    // 不在 await 后再读 context。
    final bool english = context.l10n.isEnglish;
    final bool connected = _engine.connected;
    final int mixedPort = connected ? _engine.profile.mixedPort : 0;
    final bool probeAvailable = connected && mixedPort > 0 && !_lanSharesMixed;
    final StunCancelToken token = StunCancelToken();
    setState(() {
      _running = true;
      _cancelToken = token;
      _progressLabel = null;
      _results = const <StunProbeResult>[];
      _error = null;
    });
    try {
      final List<StunProbeResult> results = <StunProbeResult>[];
      // 先测所选出口，再（可选）测本机直连对比；所选即
      // 直连时不重复测。
      final List<StunExit> legs = <StunExit>[
        choice.exit,
        if (_compareDirect && choice.exit.kind != StunExitKind.direct)
          StunExit.direct(english ? 'Direct (this device)' : '直连（本机）'),
      ];
      for (final StunExit leg in legs) {
        token.throwIfCancelled();
        final StunProbeResult result = await _runner.run(
          StunRequest(
            exit: leg,
            proxyPort: mixedPort,
            probeAvailable: probeAvailable,
            probeUnavailableReason: _lanSharesMixed
                ? (english
                    ? 'Pool measurement is unavailable while LAN sharing '
                        'occupies the mixed port; only the actual route '
                        'can be measured'
                    : '局域网共享占用混合端口时不可选池检测，只能测实际路线')
                : null,
            english: english,
          ),
          cancelToken: token,
          onProgress: (StunProgress p) {
            if (mounted) {
              setState(() => _progressLabel = english
                  ? 'Measuring "${p.exitLabel}" · ${p.serverLabel}…'
                  : '正在测「${p.exitLabel}」· ${p.serverLabel}…');
            }
          },
        );
        results.add(result);
        if (mounted) setState(() => _results = List.of(results));
      }
    } on StunException catch (e) {
      if (mounted) {
        setState(() => _error =
            e.isCancelled ? (english ? 'Cancelled' : '已取消') : e.message);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = english
            ? 'Check failed (${e.runtimeType})'
            : '检测失败（${e.runtimeType}）');
      }
    } finally {
      if (mounted) {
        setState(() {
          _running = false;
          _cancelToken = null;
          _progressLabel = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final List<_ExitChoice> choices = _exitChoices(context);
    final _ExitChoice selected = _selectedChoice(choices);
    final Widget body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _usageHelp(context),
        const SizedBox(height: AppSpacing.md),
        _exitSelector(context, choices, selected),
        if (selected.exit.kind != StunExitKind.direct) ...<Widget>[
          const SizedBox(height: AppSpacing.xs),
          _compareRow(context),
        ],
        const SizedBox(height: AppSpacing.md),
        SkyPrimaryButton(
          label: _running
              ? context.pick('取消检测', 'Cancel check')
              : context.pick('开始检测', 'Start check'),
          icon: _running ? Icons.stop : Icons.radar_outlined,
          expand: true,
          onPressed: _running
              ? () => _cancelToken?.cancel()
              : () => _start(context, selected),
        ),
        if (_running) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          const LinearProgressIndicator(minHeight: 3),
          const SizedBox(height: AppSpacing.sm),
          Text(_progressLabel ?? context.pick('正在准备…', 'Preparing…'),
              style: AppText.of(context).caption()),
        ],
        if (_error != null) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          Text(_error!,
              style: AppText.of(context).bodySmall(context.palette.danger)),
        ],
        if (!_running && _results.isEmpty && _error == null) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          Text(
            context.pick(
              '尚未检测。点「开始检测」后会向公开 STUN 服务器'
                  '（Google / Cloudflare）发 UDP 探测，服务器会看到本次出口 IP；'
                  '请求只含随机编号，不带账号信息。',
              'Not tested yet. Starting sends UDP probes to public STUN '
                  'servers (Google / Cloudflare), which will see this exit IP; '
                  'requests carry only a random ID.',
            ),
            style: AppText.of(context).bodySmall(),
          ),
        ],
        for (final StunProbeResult result in _results) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          _resultCard(context, result),
        ],
        if (_results.length >= 2) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          Text(_compareSummary(context),
              style: AppText.of(context).bodySmall()),
        ],
        const SizedBox(height: AppSpacing.md),
        Text(
          context.pick(
            '判定是「倾向」不是铁证：现代 NAT 分类本就模糊，'
                '全锥 / 受限锥 / 端口受限锥无法靠公开 STUN 服务器可靠区分；'
                '走节点时映射端口变化也可能来自节点为每个目的地新建 UDP 会话。'
                '本工具只诊断，不会自动改选节点。',
            'Verdicts are tendencies, not proof: modern NAT classes are '
                'fuzzy, cone subtypes cannot be told apart via public STUN, '
                'and via a node the mapped port may change due to per-'
                'destination UDP sessions. Diagnosis only; node selection '
                'is never changed automatically.',
          ),
          style: AppText.of(context).caption(),
        ),
      ],
    );
    if (widget.embedded) return body;
    return SectionCard(
      title: context.pick('STUN / NAT 类型检测', 'STUN / NAT type check'),
      subtitle: context.pick(
        'UDP 通不通、NAT 严不严格，按所选出口实测',
        'UDP reachability and NAT strictness via the selected exit',
      ),
      child: body,
    );
  }

  /// 顶部用途说明：常驻一行摘要 + 可展开三点（干什么 /
  /// 什么时候用 / 结果怎么看），怕忘记时不用猜。
  Widget _usageHelp(BuildContext context) {
    final SkyPalette palette = context.palette;
    Widget point(String title, String text) {
      return Padding(
        padding: const EdgeInsets.only(top: AppSpacing.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(title,
                style: TextStyle(
                  fontSize: AppType.bodyCompact,
                  fontWeight: FontWeight.w700,
                  color: palette.textPrimary,
                )),
            const SizedBox(height: AppSpacing.xxs),
            Text(text, style: AppText.of(context).bodySmall()),
          ],
        ),
      );
    }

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
              Icon(Icons.help_outline, size: 18, color: palette.primarySolid),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  context.pick(
                    '看当前出口的 UDP 通不通、NAT 严不严格。'
                        '游戏联机慢、语音视频断、P2P / WireGuard 连不上时，'
                        '先来这里测一下。',
                    'Checks whether UDP works on the current exit and how '
                        'strict the NAT is. Try it when games lag, calls '
                        'drop, or P2P / WireGuard will not connect.',
                  ),
                  style: AppText.of(context).bodySmall(palette.textPrimary),
                ),
              ),
            ],
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 44),
                tapTargetSize: MaterialTapTargetSize.padded,
              ),
              onPressed: () => setState(() => _helpExpanded = !_helpExpanded),
              icon: Icon(
                _helpExpanded ? Icons.expand_less : Icons.expand_more,
                size: 18,
              ),
              label: Text(context.pick(
                _helpExpanded ? '收起说明' : '这是干什么的？',
                _helpExpanded ? 'Hide guide' : 'What is this for?',
              )),
            ),
          ),
          if (_helpExpanded) ...<Widget>[
            point(
              context.pick('① 这是干什么的', '1. What it does'),
              context.pick(
                '向公开 STUN 服务器发 UDP 探测，看服务器眼中你的出口地址'
                    '长什么样，从而判断 UDP 是否可用、NAT 是宽松的锥形'
                    '还是严格的对称型。',
                'Sends UDP probes to public STUN servers and reads back '
                    'how your exit address looks to them, to tell whether '
                    'UDP works and whether the NAT is a lenient cone type '
                    'or a strict symmetric type.',
              ),
            ),
            point(
              context.pick('② 什么时候用它', '2. When to use it'),
              context.pick(
                '游戏联机慢或匹配不到人、语音视频老断、P2P 下载没速度、'
                    'WireGuard 等 UDP 隧道连不上时。',
                'When games lag or cannot matchmake, voice/video calls '
                    'keep dropping, P2P downloads stall, or UDP tunnels '
                    'such as WireGuard will not connect.',
              ),
            ),
            point(
              context.pick('③ 结果怎么看', '3. How to read results'),
              context.pick(
                '先看 UDP 通不通，再看 NAT 类型：锥形类比较宽松，'
                    '对称类更严格、更容易连不上。直连和走节点各测一次对比：'
                    '直连就不行是本地网络的问题；直连行、走节点不行，'
                    '多半是节点不支持 UDP。',
                'First whether UDP works, then the NAT type: cone is '
                    'lenient, symmetric is stricter and breaks connections '
                    'more often. Compare direct vs via-node: direct failing '
                    'points to your local network; direct fine but node '
                    'failing usually means the node lacks UDP support.',
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// 出口选择器：单行 pill + 底部抽屉（候选不平铺，
  /// 形态同 network_card）。
  Widget _exitSelector(
    BuildContext context,
    List<_ExitChoice> choices,
    _ExitChoice selected,
  ) {
    final SkyPalette palette = context.palette;
    final bool enabled = !_running;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(context.pick('测哪个出口', 'Exit to measure'),
            style: AppText.of(context).bodySmall(palette.textSecondary)),
        const SizedBox(height: AppSpacing.xs),
        Semantics(
          button: true,
          label: context.pick('选择检测出口', 'Choose measurement exit'),
          child: InkWell(
            key: const ValueKey<String>('stun-exit-selector'),
            borderRadius: BorderRadius.circular(AppRadius.pill),
            onTap: enabled
                ? () => _showExitSheet(context, choices, selected)
                : null,
            child: Container(
              constraints: const BoxConstraints(minHeight: 44),
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.sm,
              ),
              decoration: BoxDecoration(
                color: palette.surfaceMuted,
                borderRadius: BorderRadius.circular(AppRadius.pill),
                border: Border.all(color: palette.border),
              ),
              child: Row(
                children: <Widget>[
                  Icon(Icons.route_outlined,
                      size: 18,
                      color:
                          enabled ? palette.primarySolid : palette.textMuted),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      _exitDisplayLabel(context, selected.exit),
                      style: AppText.of(context).body().copyWith(
                            fontWeight: FontWeight.w700,
                            color: enabled
                                ? palette.textPrimary
                                : palette.textMuted,
                          ),
                    ),
                  ),
                  Icon(Icons.expand_more,
                      size: 20, color: palette.textSecondary),
                ],
              ),
            ),
          ),
        ),
        if (selected.note != null) ...<Widget>[
          const SizedBox(height: AppSpacing.xs),
          Text(selected.note!, style: AppText.of(context).caption()),
        ],
        // 不可选出口只汇总一行原因，不逐池平铺（池多时
        // 会占满屏）；逐项原因在选择抽屉里看。
        for (final MapEntry<String, int> entry
            in _disabledNoteCounts(choices).entries)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.xs),
            child: Text(
              context.pick(
                '另有 ${entry.value} 个出口不可选：${entry.key}',
                '${entry.value} more exit(s) unavailable: ${entry.key}',
              ),
              style: AppText.of(context).caption(context.palette.warning),
            ),
          ),
      ],
    );
  }

  Map<String, int> _disabledNoteCounts(List<_ExitChoice> choices) {
    final Map<String, int> counts = <String, int>{};
    for (final _ExitChoice choice in choices) {
      if (!choice.enabled && choice.note != null) {
        counts[choice.note!] = (counts[choice.note!] ?? 0) + 1;
      }
    }
    return counts;
  }

  Future<void> _showExitSheet(
    BuildContext context,
    List<_ExitChoice> choices,
    _ExitChoice selected,
  ) async {
    final _ExitChoice? chosen = await showModalBottomSheet<_ExitChoice>(
      context: context,
      showDragHandle: true,
      builder: (BuildContext sheetContext) {
        return SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.page,
                    AppSpacing.xs,
                    AppSpacing.page,
                    AppSpacing.sm,
                  ),
                  child: Text(
                    sheetContext.pick('检测出口', 'Measurement exit'),
                    style: AppText.of(sheetContext).sectionTitle(),
                  ),
                ),
                for (final _ExitChoice choice in choices)
                  ListTile(
                    minTileHeight: 52,
                    enabled: choice.enabled,
                    leading: Icon(
                      choice.key == selected.key
                          ? Icons.check_circle
                          : Icons.circle_outlined,
                      color: choice.key == selected.key
                          ? sheetContext.palette.primarySolid
                          : sheetContext.palette.textMuted,
                    ),
                    title: Text(_exitDisplayLabel(sheetContext, choice.exit)),
                    subtitle: choice.note == null ? null : Text(choice.note!),
                    onTap: choice.enabled
                        ? () => Navigator.of(sheetContext).pop(choice)
                        : null,
                  ),
                const SizedBox(height: AppSpacing.sm),
              ],
            ),
          ),
        );
      },
    );
    if (!mounted || chosen == null) return;
    setState(() => _selectedExitKey = chosen.key);
  }

  Widget _compareRow(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadius.md),
      onTap: _running
          ? null
          : () => setState(() => _compareDirect = !_compareDirect),
      child: Container(
        constraints: const BoxConstraints(minHeight: 44),
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    context.pick(
                        '同时对比本机直连', 'Also measure direct for comparison'),
                    style: AppText.of(context).body().copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                  Text(
                    context.pick(
                      '直连与走节点各测一次，分清本地还是节点的问题',
                      'Direct vs via-node tells local and node issues apart',
                    ),
                    style: AppText.of(context).caption(),
                  ),
                ],
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Switch(
              value: _compareDirect,
              onChanged: _running
                  ? null
                  : (bool v) => setState(() => _compareDirect = v),
            ),
          ],
        ),
      ),
    );
  }

  (String, Color) _verdictStyle(BuildContext context, NatVerdict verdict) {
    final SkyPalette palette = context.palette;
    return switch (verdict) {
      NatVerdict.udpBlocked => (
          context.pick('UDP 不通 / 被拦截', 'UDP blocked'),
          palette.danger,
        ),
      NatVerdict.openNoNat => (
          context.pick('开放 / 无 NAT', 'Open / no NAT'),
          palette.success,
        ),
      NatVerdict.coneLike => (
          context.pick('锥形类倾向（较宽松）', 'Cone-like (lenient)'),
          palette.success,
        ),
      NatVerdict.symmetricLike => (
          context.pick('对称类倾向（较严格）', 'Symmetric-like (strict)'),
          palette.warning,
        ),
      NatVerdict.udpOkUnknown => (
          context.pick('UDP 通，类型无法判定', 'UDP works, type unknown'),
          palette.textSecondary,
        ),
      NatVerdict.inconclusive => (
          context.pick('无法判定', 'Inconclusive'),
          palette.textSecondary,
        ),
    };
  }

  Widget _resultCard(BuildContext context, StunProbeResult result) {
    final SkyPalette palette = context.palette;
    final (String verdictLabel, Color verdictColor) =
        _verdictStyle(context, result.verdict);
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
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              Text(
                _exitDisplayLabel(context, result.exit),
                style: TextStyle(
                  fontSize: AppType.body,
                  fontWeight: FontWeight.w700,
                  color: palette.textPrimary,
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm, vertical: AppSpacing.xxs),
                decoration: BoxDecoration(
                  color: verdictColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                ),
                child: Text(
                  verdictLabel,
                  style: TextStyle(
                    fontSize: AppType.labelLarge,
                    fontWeight: FontWeight.w700,
                    color: verdictColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(result.routeNote, style: AppText.of(context).caption()),
          if (result.primaryMappedEndpoint != null) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Text(
              context.pick('出口映射', 'Mapped endpoint'),
              style: AppText.of(context).caption(),
            ),
            Text(
              result.primaryMappedEndpoint!,
              style: AppText.of(context).mono(size: AppType.body),
            ),
          ],
          if (result.localEndpoint != null) ...<Widget>[
            const SizedBox(height: AppSpacing.xs),
            Text(result.localEndpoint!, style: AppText.of(context).caption()),
          ],
          const SizedBox(height: AppSpacing.sm),
          Text(context.pick('判定依据', 'Basis'),
              style: AppText.of(context).bodySmall(palette.textSecondary)),
          for (final String line in result.basis)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xxs),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text('· ', style: AppText.of(context).bodySmall()),
                  Expanded(
                    child: Text(line, style: AppText.of(context).bodySmall()),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// 两条腿都在时的对比结论（只归纳已测结果，不改选节点）。
  String _compareSummary(BuildContext context) {
    final StunProbeResult primary = _results.first;
    final StunProbeResult direct = _results.last;
    if (!direct.udpWorks && !primary.udpWorks) {
      return context.pick(
        '对比：直连与所选出口 UDP 都不通，先查本地网络 / 运营商是否拦截 UDP。',
        'Comparison: UDP fails both direct and via the selected exit; '
            'first check whether the local network / ISP blocks UDP.',
      );
    }
    if (direct.udpWorks && !primary.udpWorks) {
      return context.pick(
        '对比：本机直连 UDP 正常、所选出口不通，问题多半在节点不支持 UDP 或出口侧拦截，'
            '可换一个支持 UDP 的节点再测（本工具不会自动换）。',
        'Comparison: direct UDP is fine but the selected exit fails; '
            'the node most likely lacks UDP support or blocks it on the '
            'exit side. Try a UDP-capable node (this tool will not '
            'switch for you).',
      );
    }
    if (!direct.udpWorks && primary.udpWorks) {
      return context.pick(
        '对比：本机直连 UDP 不通、所选出口正常，本地网络对 UDP 较严，'
            '走节点反而能绕开。',
        'Comparison: direct UDP fails but the selected exit works; the '
            'local network is strict about UDP and the node route '
            'bypasses it.',
      );
    }
    return context.pick(
      '对比：直连与所选出口 UDP 都通，结合各自 NAT 类型看哪条更宽松。',
      'Comparison: UDP works both direct and via the selected exit; '
          'use each NAT type to see which path is more lenient.',
    );
  }
}
