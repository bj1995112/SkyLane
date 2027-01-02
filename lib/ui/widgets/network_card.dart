/// 首页「网络出口」卡片（浅色定版 A+B）：奶油淡紫渐变卡，
/// 常驻纯净度进度圆环、地区 / ASN / 本池当前节点、机房扣分
/// 与泄漏 / 数据源标签、VPN / 代理 / Tor 命中、IPv4 / IPv6
/// 两行（地区 + 复制）、各数据源状态与更新时间 / 保留时长。
///
/// 纯净度来自多源风险报告（data/exit_risk.dart：默认无 key
/// 三家投票，填了 ipapi.is key 自动加入补字段；结果按 IP
/// 缓存 3 天、失败源冷却，见该文件口径）。测到出口 IP 后
/// 经所选池探针凭据查询，与出口测量同一条路线；同一 IP
/// 不重复查（解析器缓存），换池 / 换出口旧分数立即清掉，
/// 不把旧 IP 的分数挂到新出口名下。未检出只说未检出，
/// 证据不足不给分，泄漏标签只按 assessExitLeak 判定说
/// 未见泄漏迹象 / 疑似 / 部分未测，不冒充证明。
///
/// 检测请求经本地混合入站发出并带 `probe-<poolId>` 凭据，
/// 编译器把该用户置顶路由到对应出口池（见
/// core/probe_auth.dart），所以测到的就是所选池的出口，
/// 而不是检测域名被分流规则命中的那条路线。选择器默认
/// 「默认出口」（默认出口池 / 直连），点开底部抽屉可切换到
/// 任意出口池，抽屉内标注当前节点与判定依据（内核当前
/// 选择 / 手动固定 / 预计），预计不冒充真实当前节点。
///
/// 数据全部实测（见 data/network_info.dart）：自身包被
/// 排除出 TUN，未连接显示直连基线并明示；混合端口关闭
/// 时不可选池、明示直连实测且不作泄漏判定。跨池 /
/// 断开 / 探针不可用时旧快照清空。点 IP 行主体打开出口
/// 详情底部抽屉（IPv4 / IPv6 页签，浅色三卡：出口信息 /
/// 风险纯净度进度条 + 全字段 / 泄漏判定；主机名只在打开
/// 抽屉时经所选池查询，见 data/exit_detail_risk.dart），
/// 行内复制按钮保留原复制交互，右上角手动刷新。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import '../../core/probe_auth.dart';
import '../../data/exit_detail_risk.dart';
import '../../data/exit_probe_cache.dart';
import '../../data/exit_risk.dart';
import '../../data/exit_risk_keys.dart';
import '../../data/geo_names_zh.dart';
import '../../data/home_cards.dart';
import '../../data/network_info.dart';
import 'card_system.dart';
import 'exit_risk_report_view.dart';
import 'home_card_style_menu.dart'
    show HomeCardSummaryTiles, homeCardContentPadding;

/// One selectable measurement exit on the network card: the
/// default exit (default pool or direct) or one exit pool.
class NetworkProbeOption {
  const NetworkProbeOption({
    required this.name,
    this.poolId,
    this.nodeLabel = '',
    this.basisLabel = '',
    this.isDefault = false,
    this.expectsDirect = false,
    this.expectsBlock = false,
  });

  /// Display name, e.g. `默认出口 · 兜底池` or the pool name.
  final String name;

  /// Exit pool id; null only for the direct default exit.
  final String? poolId;

  /// Current node of the pool ('' when unknown / direct).
  final String nodeLabel;

  /// How [nodeLabel] was determined （内核当前选择 / 手动固定 /
  /// 预计 · 延迟最低 / 代理链末跳 …), shown verbatim in the
  /// selector sheet so a prediction never dresses up as the
  /// real current node.
  final String basisLabel;

  final bool isDefault;

  /// The selected exit is meant to be direct, so matching the
  /// direct baseline is expected rather than a leak.
  final bool expectsDirect;

  /// The selected exit is meant to block (REJECT member), so
  /// measuring no exit is 预计拦截 · 非泄漏， not a failure.
  final bool expectsBlock;

  /// Block expectation, also recognised from the node label
  /// the dashboard currently emits for a manual REJECT pick
  /// (`拦截（REJECT）`) until it passes [expectsBlock] itself.
  bool get effectiveExpectsBlock =>
      expectsBlock || nodeLabel.contains('REJECT');

  String get key => isDefault ? '__default__' : (poolId ?? name);

  /// Mixed-inbound username that pins measurement to this exit.
  String get probeUsername =>
      poolId == null ? kProbeDirectUsername : probeUsernameForPool(poolId!);
}

/// Injectable lookups for tests; production routes them
/// through the selected pool. The risk report is the
/// multi-source purity report (data/exit_risk.dart); the
/// hostname lookup runs only when the detail sheet opens
/// (data/exit_detail_risk.dart).
typedef ExitRiskReportFetcher = Future<ExitRiskReport> Function(String ip,
    {bool force});
typedef ExitHostnameFetcher = Future<ExitHostnameDetail> Function(String ip);

class NetworkCard extends StatefulWidget {
  const NetworkCard({
    super.key,
    required this.connected,
    this.proxyPort = 0,
    this.refreshKey = '',
    this.pools = const <NetworkProbeOption>[],
    this.probeAvailable = true,
    this.probeUnavailableReason,
    this.fallbackUsername,
    this.fallbackPassword,
    this.ipv6Mode = 'tunnel',
    this.exitRiskSources = const <String>[],
    this.fetcher,
    this.riskReportFetcher,
    this.hostnameFetcher,
    this.style,
    this.collapsed = false,
    this.onExpansionChanged,
    this.collapsedStyle = HomeCardCollapsedStyle.line,
    this.expandedStyle = HomeCardExpandedStyle.standard,
    this.styleButton,
  });

  final bool connected;

  /// Local mixed inbound port while connected (0 = direct).
  final int proxyPort;

  /// Changes when any pool's current exit / mode / binding
  /// changes (including kernel-internal auto switches), so the
  /// card re-measures instead of showing the previous exit.
  final String refreshKey;

  /// Selectable exits, default exit first. Empty hides the
  /// selector (measurement follows normal routing).
  final List<NetworkProbeOption> pools;

  /// False when per-pool probing cannot work in the current
  /// configuration (LAN sharing widened the mixed port, where
  /// probe users are deliberately not emitted). The selector
  /// is disabled and measurement falls back to normal routing
  /// with [fallbackUsername] / [fallbackPassword] if given.
  final bool probeAvailable;
  final String? probeUnavailableReason;
  final String? fallbackUsername;
  final String? fallbackPassword;

  /// Settings IPv6 three-state, for honest leak wording.
  final String ipv6Mode;

  /// Settings 出口风险检测勾选的数据源 id（AppSettings.
  /// exitRiskSources）。空 = 默认无 key 三家；ipapi 勾选且
  /// 已填 key 时作为第四家加入（与工具页同一口径）。
  final List<String> exitRiskSources;

  /// Injectable for tests; receives the selected option.
  final Future<NetworkSnapshot> Function(NetworkProbeOption? selected)? fetcher;

  /// Injectable for tests; called with the measured main
  /// exit IP (and from the detail sheet for the other stack
  /// / a manual re-check). Production queries the default
  /// checked sources (default three, plus ipapi.is when
  /// checked and a key is saved).
  final ExitRiskReportFetcher? riskReportFetcher;
  final ExitHostnameFetcher? hostnameFetcher;

  /// Home-scope card appearance; null keeps the built-in
  /// cream-lavender shell (isolated tests).
  final ResolvedCardStyle? style;

  /// Folded: title row + summary only, measurement continues.
  final bool collapsed;
  final ValueChanged<bool>? onExpansionChanged;

  /// Folded summary layout （单行摘要 / 信息小格） and expanded
  /// density （标准 / 紧凑）, from the home style menu.
  final HomeCardCollapsedStyle collapsedStyle;
  final HomeCardExpandedStyle expandedStyle;

  /// Unified home-card style button, shown left of the fold
  /// capsule (refresh stays left of it). Null in isolated
  /// tests that do not wire the menu.
  final Widget? styleButton;

  @override
  State<NetworkCard> createState() => _NetworkCardState();
}

class _NetworkCardState extends State<NetworkCard> {
  NetworkSnapshot? _snap;

  /// Measurement context [_snap] was taken under (connection /
  /// mixed port / probe availability / selected pool +
  /// expectation). A snapshot is only ever shown under the
  /// context that produced it: switching pool, disconnecting
  /// or losing probe availability clears it instead of hanging
  /// the old pool's exit under the new pool's name (and
  /// re-judging old data with the new pool's parameters).
  /// Only a same-context refresh failure may keep it, labelled
  /// 上次结果.
  String? _snapContext;
  bool _loading = true;
  int _generation = 0;
  String? _selectedKey;
  Timer? _retestTimer;

  /// Multi-source purity report for [_reportIp] (the measured
  /// main exit). Cleared the moment the exit IP changes so a
  /// previous exit's score never hangs under a new exit.
  ExitRiskReport? _report;
  String? _reportIp;
  bool _riskLoading = false;
  int _riskGeneration = 0;

  /// Timeout timers for the risk fetch, cancelled on
  /// dispose so a hung key-store / disk cache can neither
  /// spin the ring forever nor outlive the card.
  final Set<Timer> _riskTimers = <Timer>{};

  /// [future] or null after [limit], whichever first.
  Future<T?> _raceTimeout<T>(Future<T> future, Duration limit) {
    final Completer<T?> completer = Completer<T?>();
    late final Timer timer;
    timer = Timer(limit, () {
      _riskTimers.remove(timer);
      if (!completer.isCompleted) completer.complete(null);
    });
    _riskTimers.add(timer);
    future.then((T value) {
      timer.cancel();
      _riskTimers.remove(timer);
      if (!completer.isCompleted) completer.complete(value);
    }, onError: (Object _) {
      timer.cancel();
      _riskTimers.remove(timer);
      if (!completer.isCompleted) completer.complete(null);
    });
    return completer.future;
  }

  NetworkProbeOption? get _selected {
    for (final NetworkProbeOption option in widget.pools) {
      if (option.key == _selectedKey) return option;
    }
    for (final NetworkProbeOption option in widget.pools) {
      if (option.isDefault) return option;
    }
    return widget.pools.isEmpty ? null : widget.pools.first;
  }

  @override
  void initState() {
    super.initState();
    // 首页懒加载列表滑走即销毁本卡、滑回重挂：先恢复上次
    // 所选池，再走保留缓存（时长内不重测，见
    // data/exit_probe_cache.dart），而不是每次滑动都检测。
    _selectedKey = ExitProbeSnapshotCache.peekSelectedKey;
    _refresh();
  }

  @override
  void dispose() {
    _retestTimer?.cancel();
    for (final Timer timer in _riskTimers) {
      timer.cancel();
    }
    _riskTimers.clear();
    super.dispose();
  }

  // Node labels are excluded: they change with latency ticks,
  // and re-measuring on every label change would spam the
  // probe endpoints. Kernel selection changes already arrive
  // via refreshKey.
  String get _poolsSignature => widget.pools
      .map((NetworkProbeOption o) =>
          '${o.key}:${o.name}:${o.expectsDirect}:${o.effectiveExpectsBlock}')
      .join('|');

  /// Mixed port closed while connected: per-pool probing is
  /// impossible and the snapshot is a direct measurement, so
  /// the selector is disabled and no pool verdict is drawn
  /// (same treatment as LAN sharing occupying the port).
  bool get _mixedClosed => widget.connected && widget.proxyPort <= 0;

  bool get _probeUsable => widget.probeAvailable && !_mixedClosed;

  /// Measurement credential for [selected]: the pool's probe
  /// user when per-pool probing works, else the fallback
  /// (LAN) credential on the actual route. The detail sheet's
  /// risk / hostname lookups use the exact same route as the
  /// exit measurement, so they observe the selected pool.
  String _measureUsername(NetworkProbeOption? selected) => _probeUsable
      ? (selected?.probeUsername ?? kLocalProxyUsername)
      : (widget.fallbackUsername ?? kLocalProxyUsername);

  String get _measurePassword => _probeUsable
      ? localProxyPassword
      : (widget.fallbackPassword ?? localProxyPassword);

  String _contextOf(NetworkProbeOption? selected) =>
      '${widget.connected}:${widget.proxyPort}:$_probeUsable:'
      '${selected?.key}:${selected?.poolId}:'
      '${selected?.expectsDirect}:'
      '${selected?.effectiveExpectsBlock}:'
      // 测量来源不同（测试注入的 fetcher）不共用保留缓存。
      '${identityHashCode(widget.fetcher)}';

  @override
  void didUpdateWidget(NetworkCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A selected pool that disappeared (profile/scene switch)
    // falls back to the default exit instead of measuring a
    // pool that no longer exists.
    if (_selectedKey != null &&
        !widget.pools.any((NetworkProbeOption o) => o.key == _selectedKey)) {
      _selectedKey = null;
    }
    if (sanitizeExitRiskSourceIds(oldWidget.exitRiskSources).join(',') !=
        sanitizeExitRiskSourceIds(widget.exitRiskSources).join(',')) {
      // 设置里改了勾选：只按新源集合重查当前出口的风险
      // 报告，不重测出口本身。
      _ensureRiskReport(_snap?.exit?.ip, _selected, force: true);
    }
    if (oldWidget.connected != widget.connected ||
        oldWidget.proxyPort != widget.proxyPort ||
        oldWidget.refreshKey != widget.refreshKey ||
        oldWidget.probeAvailable != widget.probeAvailable ||
        oldWidget.ipv6Mode != widget.ipv6Mode ||
        _poolsSignatureOf(oldWidget) != _poolsSignature) {
      // 保留时长内且出口未变（refreshKey 未变）时 _refresh
      // 直接用缓存不发请求；refreshKey 变化（内核换节点等）
      // 或上下文变化才真测。手动模式只认手动刷新/切池。
      _refresh();
      // Node switches hot-reload the kernel asynchronously; the
      // first probe can still exit via the old node, so retest
      // once the reload has had time to land. 手动模式不自动
      // 复测（用户明确选了手动刷新才测）。
      _retestTimer?.cancel();
      if (widget.connected &&
          oldWidget.refreshKey != widget.refreshKey &&
          !ExitProbeRetention.manualOnly) {
        _retestTimer = Timer(const Duration(seconds: 3), () {
          if (mounted) _refresh(force: true);
        });
      }
    }
  }

  String _poolsSignatureOf(NetworkCard card) => card.pools
      .map((NetworkProbeOption o) =>
          '${o.key}:${o.name}:${o.expectsDirect}:${o.effectiveExpectsBlock}')
      .join('|');

  /// [force] = 手动刷新/重试/切池：无视保留缓存真测。
  /// 非 force 时先查保留缓存（时长内同上下文同 refreshKey
  /// 直接显示缓存 + 更新时间，不发请求）。
  Future<void> _refresh({bool force = false}) async {
    final NetworkProbeOption? selected = _selected;
    final String context = _contextOf(selected);
    if (!force) {
      final ExitProbeCacheEntry? cached = ExitProbeSnapshotCache.usable(
        context: context,
        refreshKey: widget.refreshKey,
      );
      if (cached != null) {
        _generation++;
        if (mounted) {
          setState(() {
            _snap = cached.snapshot;
            _snapContext = context;
            _loading = false;
          });
        } else {
          _snap = cached.snapshot;
          _snapContext = context;
          _loading = false;
        }
        _ensureRiskReport(cached.snapshot.exit?.ip, selected);
        return;
      }
    }
    final int gen = ++_generation;
    setState(() {
      _loading = true;
      // Cross-pool / disconnect / probe-availability change:
      // the old snapshot belongs to another measurement and
      // must not stay on screen under the new pool's name
      // while (or after) the new round fails — an empty,
      // blocking or unreachable pool shows its own failure,
      // not the previous pool's exit.
      if (_snapContext != context) {
        _snap = null;
        _snapContext = null;
        _report = null;
        _reportIp = null;
        _riskLoading = false;
        _riskGeneration++;
      }
    });
    final NetworkSnapshot snap = await (widget.fetcher?.call(selected) ??
        fetchNetworkSnapshot(
          proxyPort: widget.proxyPort,
          username: _measureUsername(selected),
          password: _measurePassword,
        ));
    if (!mounted || gen != _generation) return;
    setState(() {
      _snapContext = context;
      // A failed refresh keeps the last good snapshot on screen
      // (labelled 上次结果 / by its 更新时间） instead of blanking
      // the card — but only within the same measurement
      // context: the clear above already dropped any snapshot
      // from another pool / connection state, so what remains
      // here is same-pool. Only a first-load failure shows the
      // error state.
      final ExitIpDetail? oldExit = _snap?.exit;
      if (snap.exit == null && oldExit != null) {
        _snap = _snap!.copyWith(
          error: snap.error == null ? null : '本轮刷新失败：${snap.error}（显示上次结果）',
          geoSourceStatuses: snap.geoSourceStatuses,
        );
      } else {
        // Degraded IP-only rounds for the same exit (either
        // family) must not blank geo the previous round
        // already measured (the data-layer cache normally
        // merges this already; this covers an expired /
        // cleared cache). IPv6 geo merges only from the old
        // IPv6 detail for the same address — never IPv4 geo.
        NetworkSnapshot merged = snap;
        if (snap.exit != null &&
            oldExit != null &&
            !snap.exit!.hasGeo &&
            oldExit.hasGeo &&
            snap.exit!.ip == oldExit.ip) {
          merged = merged.copyWith(exit: snap.exit!.mergeGeoFrom(oldExit));
        }
        final ExitIpDetail? oldV6 = _snap?.ipv6ExitDetail;
        final ExitIpDetail? newV6 = snap.ipv6ExitDetail;
        if (newV6 != null &&
            oldV6 != null &&
            !newV6.hasGeo &&
            oldV6.hasGeo &&
            newV6.ip == oldV6.ip) {
          merged = merged.copyWith(ipv6ExitDetail: newV6.mergeGeoFrom(oldV6));
        }
        _snap = merged;
      }
      _loading = false;
      // 写入保留缓存：滑走再滑回时长内直接显示这一份。
      if (_snap != null) {
        ExitProbeSnapshotCache.store(ExitProbeCacheEntry(
          context: context,
          refreshKey: widget.refreshKey,
          snapshot: _snap!,
          selectedKey: selected?.key,
        ));
      }
    });
    _ensureRiskReport(_snap?.exit?.ip, selected);
  }

  /// Fetch (or reuse) the purity report for the measured
  /// main exit [ip], routed via the same selected pool as
  /// the exit measurement. Same IP is never re-queried here
  /// (the resolver's per-IP cache covers reopening / sliding
  /// back); a changed IP clears the old report first.
  void _ensureRiskReport(String? ip, NetworkProbeOption? selected,
      {bool force = false}) {
    if (ip == null || ip.isEmpty) return;
    if (_reportIp == ip && (_report != null || _riskLoading) && !force) {
      return;
    }
    final int gen = ++_riskGeneration;
    if (mounted) {
      setState(() {
        if (_reportIp != ip) _report = null;
        _reportIp = ip;
        _riskLoading = true;
      });
    } else {
      if (_reportIp != ip) _report = null;
      _reportIp = ip;
      _riskLoading = true;
    }
    _fetchRiskReport(ip, selected, force: force).then((ExitRiskReport r) {
      if (!mounted || gen != _riskGeneration || _reportIp != ip) return;
      setState(() {
        _report = r;
        _riskLoading = false;
      });
    }).catchError((Object _) {
      if (!mounted || gen != _riskGeneration || _reportIp != ip) return;
      setState(() => _riskLoading = false);
    });
  }

  Future<ExitRiskReport> _fetchRiskReport(
    String ip,
    NetworkProbeOption? selected, {
    bool force = false,
  }) async {
    final ExitRiskReportFetcher? injected = widget.riskReportFetcher;
    if (injected != null) return injected(ip, force: force);
    // 跟随设置勾选（空 = 默认无 key 三家）；ipapi 勾选后
    // 读 key 加入补字段（与工具页 exit_risk_panel 同一
    // 口径，字段进详情对应区见 exit_risk_report_view.dart）。
    // key 读取与整轮查询都带超时兜底：安全存储/磁盘缓存
    // 卡住时降级/超时报告，不让圆环无限转圈。
    final List<String> sourceIds =
        sanitizeExitRiskSourceIds(widget.exitRiskSources);
    final String? key = sourceIds.contains('ipapi')
        ? await _raceTimeout<String?>(
            exitRiskKeyStore.read(ExitRiskKeyKind.ipapi),
            const Duration(seconds: 2))
        : null;
    final ExitRiskReport? report = await _raceTimeout(
      exitRiskResolver.check(
        ip,
        enabledSourceIds: sourceIds,
        get: proxiedRiskHttpGet(
          proxyPort: widget.proxyPort,
          username: _measureUsername(selected),
          password: _measurePassword,
        ),
        ipapiKey: key,
        forceRefresh: force,
      ),
      const Duration(seconds: 15),
    );
    if (report != null) return report;
    {
      final List<ExitRiskSourceAnswer> sources = <ExitRiskSourceAnswer>[
        for (final String id in sourceIds)
          ExitRiskSourceAnswer(
            sourceId: id,
            sourceLabel: kExitRiskSourcePresets
                .firstWhere((ExitRiskSourcePreset p) => p.id == id)
                .label,
            errorKind: 'timeout',
          ),
      ];
      return ExitRiskReport(
        ip: ip,
        sources: sources,
        votes: voteSignals(sources),
        deductions: const <ExitRiskDeduction>[],
        fetchedAt: DateTime.now(),
        scoreBlockedReason: '证据不足：查询超时',
        configuredSourceIds: sourceIds,
      );
    }
  }

  Future<void> _copy(String value, String label) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('已复制$label：$value'),
        duration: const Duration(milliseconds: 2400),
        persist: false,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final NetworkSnapshot? snap = _snap;
    final ExitIpDetail? exit = snap?.exit;
    final NetworkProbeOption? selected = _selected;
    final LeakAssessment? leak = snap == null
        ? null
        : assessExitLeak(
            connected: widget.connected,
            expectsDirect: _probeUsable && (selected?.expectsDirect ?? false),
            expectsBlock:
                _probeUsable && (selected?.effectiveExpectsBlock ?? false),
            measuredViaPool: !_mixedClosed,
            poolSelected: widget.probeAvailable,
            snapshot: snap,
            ipv6Mode: widget.ipv6Mode,
            chinese: !context.l10n.isEnglish,
          );
    final ({String ip, String detail, bool failed}) v4 =
        _familyState(context, exit, snap, selected, ipv6: false);
    final ({String ip, String detail, bool failed}) v6 =
        _familyState(context, exit, snap, selected, ipv6: true);
    final SkyPalette palette = context.palette;
    // The one refresh entry: a capsule at the right end of
    // the pool-selector row when expanded, and the summary's
    // primary action when collapsed. Failure retry is the
    // same action, merged here — no second button in the
    // footer, none in the title row.
    final Widget refresh = FilledButton.tonal(
      key: const ValueKey<String>('network-refresh-capsule'),
      onPressed: _loading ? null : () => _refresh(force: true),
      child: _loading
          ? const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Text(context.pick('刷新', 'Refresh')),
    );
    // Expanded density: compact truly tightens section gaps
    // (and the card inset below); content and entries stay.
    final double gap = AppSpacing.md * widget.expandedStyle.gapFactor;
    final double smallGap = AppSpacing.sm * widget.expandedStyle.gapFactor;
    final Widget body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              child: widget.connected && widget.pools.isNotEmpty
                  ? _poolSelector(context, selected)
                  : const SizedBox.shrink(),
            ),
          ],
        ),
        SizedBox(height: gap),
        _hero(context, exit, selected, leak),
        SizedBox(height: gap),
        _exitRow(context,
            ipv6: false, state: v4, snap: snap, selected: selected, leak: leak),
        SizedBox(height: smallGap),
        _exitRow(context,
            ipv6: true, state: v6, snap: snap, selected: selected, leak: leak),
        if (_report != null) ...<Widget>[
          SizedBox(height: gap),
          ExitRiskHitChips(report: _report!),
          SizedBox(height: smallGap),
          ExitRiskSourceChips(report: _report!),
        ] else if (_riskLoading) ...<Widget>[
          SizedBox(height: gap),
          Text(
            context.pick(
                '纯净度检测中（多源查询等齐合并）…', 'Checking purity across sources…'),
            style: AppText.of(context).caption(),
          ),
        ],
        SizedBox(height: gap),
        _footer(context, snap, leak),
      ],
    );
    // Folded summary: at most four facts, one per field —
    // 地区（国家）/ IP / 纯净度 / 所选池名. 省市、ASN、节点
    // 与「默认出口」前缀都是展开明细，不进摘要；没有的
    // 事实不占位（不写待测格）。
    final bool chinese = !context.l10n.isEnglish;
    final String? region = exit == null || !exit.hasGeo
        ? null
        : geoCountryDisplay(
              country: exit.country,
              countryCode: exit.countryCode,
              chinese: chinese,
            ) ??
            exit.locationLabelFor(chinese: chinese).split(' · ').first;
    final String summaryIp = v4.ip.isNotEmpty ? v4.ip : v6.ip;
    final String summaryIpLabel = v4.ip.isNotEmpty ? 'IPv4' : 'IPv6';
    final String? selectedPoolName = selected == null
        ? null
        : selected.name
            .replaceFirst('默认出口 · ', '')
            .replaceFirst('Default exit · ', '');
    final List<(String, String)> summaryFacts = <(String, String)>[
      if (region != null && region.isNotEmpty)
        (context.pick('地区', 'Region'), region),
      if (summaryIp.isNotEmpty) (summaryIpLabel, summaryIp),
      if (_report?.score != null)
        (
          context.pick('纯净度', 'Purity'),
          '${_report!.score}',
        ),
      if (selectedPoolName != null && selectedPoolName.isNotEmpty)
        (context.pick('所选池', 'Selected pool'), selectedPoolName),
    ];
    final String summary = <String>[
      for (final (String label, String value) in summaryFacts)
        label == context.pick('纯净度', 'Purity') ? '$label $value' : value,
    ].join(' · ');
    if (widget.style != null) {
      // Standard template: left info (title + summary), right
      // rail palette+expand then refresh primary action;
      // expanded body full width below, rail unmoved.
      return SkyCard(
        key: const ValueKey<String>('home-network-card'),
        style: widget.style!,
        ignoreFixedHeight: true,
        collapsedSummary: const SizedBox.shrink(),
        contentPadding: homeCardContentPadding(widget.expandedStyle),
        child: SkyCardTemplate(
          hideSummaryWhenExpanded: true,
          title: context.pick('网络出口', 'Network exit'),
          foldKey: const ValueKey<String>('home-network-fold'),
          gap: widget.style!.railGap,
          palette: widget.styleButton,
          expanded: !widget.collapsed,
          onExpansionChanged: widget.onExpansionChanged,
          primaryAction: refresh,
          summaryWidget: widget.collapsedStyle ==
                      HomeCardCollapsedStyle.tiles &&
                  summaryFacts.isNotEmpty
              ? HomeCardSummaryTiles(
                  key: const ValueKey<String>('home-network-collapsed-tiles'),
                  items: summaryFacts,
                )
              : Text(
                  summary.isEmpty
                      ? context.pick('出口待测', 'Exit pending')
                      : summary,
                  style: AppText.of(context).bodySmall(),
                ),
          child: body,
        ),
      );
    }
    // No style (isolated tests): built-in cream-lavender shell,
    // palette-derived so dark themes stay readable.
    final Color cream = palette.surfaceElevated;
    final Color lavender = Color.alphaBlend(
        palette.primaryGradientStart.withValues(alpha: 0.22), cream);
    final Color lavenderDeep = Color.alphaBlend(
        palette.primaryGradientStart.withValues(alpha: 0.38), cream);
    return Container(
      key: const ValueKey<String>('network-card-gradient'),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[cream, lavender, lavenderDeep],
          stops: const <double>[0, 0.55, 1],
        ),
        borderRadius: BorderRadius.circular(AppRadius.card),
        border: Border.all(color: palette.border),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: palette.shadowColor,
            blurRadius: 24,
            offset: const Offset(0, 8),
            spreadRadius: -14,
          ),
        ],
      ),
      padding: const EdgeInsets.all(AppSpacing.cardPadding),
      child: SkyCardTemplate(
        hideSummaryWhenExpanded: true,
        title: context.pick('网络出口', 'Network exit'),
        leading: Container(
          width: 3,
          height: 18,
          decoration: BoxDecoration(
            color: palette.primarySolid,
            borderRadius: BorderRadius.circular(AppRadius.pill),
          ),
        ),
        summary: <Widget>[
          Text(
              summary.isEmpty ? context.pick('出口待测', 'Exit pending') : summary),
        ],
        primaryAction: refresh,
        child: body,
      ),
    );
  }

  /// Hero：纯净度圆环 + 地区 / ASN / 节点 + 标签（机房扣分 /
  /// 泄漏 / 数据源数）。窄屏或大字号时圆环与文字上下排，
  /// 标签自动换行，不挤压截断。
  Widget _hero(
    BuildContext context,
    ExitIpDetail? exit,
    NetworkProbeOption? selected,
    LeakAssessment? leak,
  ) {
    final ExitRiskReport? report = _report;
    final bool chinese = !context.l10n.isEnglish;
    final String region = exit == null
        ? context.pick('地区待测', 'Region pending')
        : exit.hasGeo
            ? exit.locationLabelFor(chinese: chinese)
            : context.pick('未知地区', 'Unknown region');
    final List<String> asnParts = <String>[
      if (exit?.asn != null && exit!.asn!.isNotEmpty) exit.asn!,
      if (exit?.isp != null && exit!.isp!.isNotEmpty) exit.isp!,
    ];
    final String node = !widget.connected
        ? context.pick('直连基线（未连接）', 'Direct baseline')
        : _mixedClosed
            ? context.pick('直连实测（混合端口关闭）', 'Direct (mixed port closed)')
            : (selected?.nodeLabel.isNotEmpty ?? false)
                ? '${context.pick('本池当前节点', 'Current node')} '
                    '${selected!.nodeLabel}'
                    '${selected.basisLabel.isEmpty ? '' : '（${selected.basisLabel}）'}'
                : context.pick('本池当前节点 未知', 'Current node unknown');
    final Widget ring = PurityRing(
      key: const ValueKey<String>('network-purity-ring'),
      score: report?.score,
      loading: _riskLoading || _loading,
    );
    final Widget info = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          region,
          style: AppText.of(context).body().copyWith(
                fontSize: AppType.bodyStrong,
                fontWeight: FontWeight.w700,
              ),
        ),
        if (asnParts.isNotEmpty) ...<Widget>[
          const SizedBox(height: AppSpacing.xxs),
          Text(asnParts.join(' · '), style: AppText.of(context).bodySmall()),
        ],
        const SizedBox(height: AppSpacing.xxs),
        Text(node, style: AppText.of(context).bodySmall()),
        const SizedBox(height: AppSpacing.sm),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: <Widget>[
            ..._heroTags(context, report, leak),
          ],
        ),
        if (report != null && report.score == null) ...<Widget>[
          const SizedBox(height: AppSpacing.xs),
          Text(
            report.scoreBlockedReason ??
                context.pick('证据不足，不给分', 'Not enough evidence'),
            style: AppText.of(context).caption(context.palette.warning),
          ),
        ],
      ],
    );
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double textScale = MediaQuery.textScalerOf(context).scale(1);
        if (constraints.maxWidth < 270 || textScale > 1.3) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              ring,
              const SizedBox(height: AppSpacing.md),
              info,
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            ring,
            const SizedBox(width: AppSpacing.lg),
            Expanded(child: info),
          ],
        );
      },
    );
  }

  /// Hero 标签：机房扣分（有扣分项才显示并带分值）、泄漏
  /// 判定、数据源数（x源 · y/x 查到）。没测到的不编标签。
  List<Widget> _heroTags(
    BuildContext context,
    ExitRiskReport? report,
    LeakAssessment? leak,
  ) {
    final List<Widget> tags = <Widget>[];
    if (report != null) {
      for (final ExitRiskDeduction d in report.deductions) {
        if (d.label.contains('机房')) {
          tags.add(RiskTagChip(
            label: context.pick('机房扣分 ${d.points}', 'Datacenter ${d.points}'),
            color: context.palette.warning,
          ));
        }
      }
      final int configured = report.configuredSourceIds.length;
      if (configured > 0) {
        tags.add(RiskTagChip(
          label: context.pick(
              '$configured源 · ${report.answeredSources}/$configured 查到'
                  '${report.fromCache ? ' · 缓存' : ''}',
              '$configured sources · ${report.answeredSources}/$configured'
                  '${report.fromCache ? ' · cached' : ''}'),
          color: report.allAnswered
              ? context.palette.primarySolid
              : context.palette.warning,
        ));
      }
    }
    if (widget.connected && leak != null) {
      final (String label, Color color) = switch (leak.level) {
        LeakBadgeLevel.ok => (
            context.pick('未见泄漏迹象', 'No leak signs seen'),
            context.palette.success,
          ),
        LeakBadgeLevel.partial => (
            context.pick('部分未测到', 'Partly unmeasured'),
            context.palette.textSecondary,
          ),
        LeakBadgeLevel.suspect => (
            context.pick('疑似泄漏', 'Possible leak'),
            context.palette.warning,
          ),
        LeakBadgeLevel.expectedDirect => (
            context.pick('预计直连', 'Expected direct'),
            context.palette.primarySolid,
          ),
        LeakBadgeLevel.expectedBlock => (
            context.pick('预计拦截 · 非泄漏', 'Expected block'),
            context.palette.primarySolid,
          ),
        LeakBadgeLevel.unknown => (
            context.pick('泄漏无法判定', 'Leak unknown'),
            context.palette.textMuted,
          ),
      };
      tags.add(RiskTagChip(label: label, color: color));
    }
    return tags;
  }

  /// One family's resident state: the measured IP (or an honest
  /// absence) plus its region line. Region is shown only as far
  /// as it was actually measured — the IPv6 exit's region is
  /// queried for its own address (same geo race / cache as
  /// IPv4, via the selected pool) and never borrowed from the
  /// IPv4 exit; a failed query says 地区查询失败，可刷新重试，
  /// and a snapshot with no IPv6 detail at all honestly says
  /// 地区未查询. IPv6 absence stays three-way:
  /// 无出口 / 探针失败 / 未测， never one blanket 未检测到.
  ({String ip, String detail, bool failed}) _familyState(
    BuildContext context,
    ExitIpDetail? exit,
    NetworkSnapshot? snap,
    NetworkProbeOption? selected, {
    required bool ipv6,
  }) {
    final bool expectsBlock =
        _probeUsable && (selected?.effectiveExpectsBlock ?? false);
    final bool exitIsV6 = exit?.ip.contains(':') ?? false;
    final String family = ipv6 ? 'IPv6' : 'IPv4';

    String regionOf(ExitIpDetail detail) {
      if (!detail.hasGeo) {
        return context.pick(
            '地区查询失败，可刷新重试', 'Region lookup failed, refresh to retry');
      }
      final List<String> parts = <String>[
        // Country / region / city follow the UI language
        // (Chinese maps, English keeps provider text); ISP and
        // ASN below always stay verbatim.
        detail.locationLabelFor(chinese: !context.l10n.isEnglish),
        if (detail.isp != null && detail.isp!.isNotEmpty) detail.isp!,
        if (detail.asn != null && detail.asn!.isNotEmpty) detail.asn!,
      ];
      return parts.join(' · ');
    }

    // This family is the measured main exit.
    if (exit != null && exitIsV6 == ipv6) {
      return (ip: exit.ip, detail: regionOf(exit), failed: !exit.hasGeo);
    }
    // The other family is the main exit; this one was still
    // probed on its own (IPv6-only endpoint) when IPv6, with
    // its region queried for the IPv6 address itself.
    if (ipv6 && snap?.ipv6Exit != null) {
      final ExitIpDetail? v6Detail = snap!.ipv6ExitDetail;
      if (v6Detail == null) {
        // Snapshot without an IPv6 geo round behind it: say so
        // instead of borrowing the IPv4 region.
        return (
          ip: snap.ipv6Exit!,
          detail: context.pick('地区未查询', 'Region not queried'),
          failed: false,
        );
      }
      return (
        ip: snap.ipv6Exit!,
        detail: regionOf(v6Detail),
        failed: !v6Detail.hasGeo,
      );
    }
    if (exit != null && ipv6) {
      // Exit probe succeeded but the IPv6-only probe returned
      // nothing: no IPv6 egress on this path this round.
      return (
        ip: context.pick('无 IPv6 出口', 'No IPv6 exit'),
        detail: !widget.connected
            ? context.pick('直连基线未测到', 'Not seen on direct baseline')
            : _mixedClosed
                ? context.pick(
                    '直连未测到，未按所选池测',
                    'Not seen direct; pool not measured',
                  )
                : context.pick('本轮探针未返回', 'Probe returned nothing'),
        failed: false,
      );
    }
    if (exit != null) {
      return (
        ip: context.pick('未测到', 'Not measured'),
        detail: context.pick(
          '主出口为 IPv6',
          'Main exit is IPv6',
        ),
        failed: false,
      );
    }
    if (_loading) {
      return (
        ip: context.pick('检测中…', 'Checking…'),
        detail: context.pick('正在查询出口与地区', 'Querying exit and region'),
        failed: false,
      );
    }
    if (expectsBlock) {
      return (
        ip: context.pick('预计拦截', 'Expected block'),
        detail: context.pick(
          '无 $family 出口 · 非泄漏',
          'No $family exit · not a leak',
        ),
        failed: false,
      );
    }
    if (snap == null) {
      return (
        ip: context.pick('未测', 'Not measured'),
        detail: context.pick('尚未检测', 'Not checked yet'),
        failed: false,
      );
    }
    // The whole probe round failed: absence says nothing about
    // egress, so this is a probe failure, not "no exit".
    return (
      ip: context.pick('未检测到', 'Not detected'),
      detail: context.pick('探针失败，可刷新重试', 'Probe failed, refresh to retry'),
      failed: true,
    );
  }

  /// Compact inset row: family badge, IP + region, copy button,
  /// chevron. Tapping the row body opens the exit-detail sheet
  /// on this stack; the copy button keeps the original
  /// tap-to-copy interaction without opening the sheet. Long
  /// IPv6 addresses wrap in full instead of ellipsising (copy
  /// alone is not a read path).
  Widget _exitRow(
    BuildContext context, {
    required bool ipv6,
    required ({String ip, String detail, bool failed}) state,
    required NetworkSnapshot? snap,
    required NetworkProbeOption? selected,
    required LeakAssessment? leak,
  }) {
    final String family = ipv6 ? 'IPv6' : 'IPv4';
    final bool hasIp = state.ip.contains('.') || state.ip.contains(':');
    final Widget badge = Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: context.palette.primarySolid.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Text(
        family,
        textAlign: TextAlign.center,
        style: TextStyle(
          color: context.palette.primarySolid,
          fontSize: AppType.label,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
    final Widget ipText = Text(
      state.ip,
      style: AppText.of(context).body().copyWith(
            fontSize: AppType.bodyStrong,
            fontWeight: FontWeight.w700,
            fontFamily: hasIp ? AppFonts.mono : null,
            color: state.failed
                ? context.palette.warning
                : context.palette.textPrimary,
          ),
    );
    final Widget detailText = Text(
      state.detail,
      style: AppText.of(context).bodySmall().copyWith(
            color: state.failed
                ? context.palette.warning
                : context.palette.textSecondary,
          ),
    );
    final Widget? copyButton = !hasIp
        ? null
        : IconButton(
            key: ValueKey<String>('network-exit-copy-${family.toLowerCase()}'),
            tooltip: context.pick('复制 $family 出口 IP', 'Copy $family exit IP'),
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            padding: EdgeInsets.zero,
            onPressed: () => _copy(state.ip, '$family 出口 IP'),
            icon: Icon(
              Icons.copy_outlined,
              size: 18,
              color: context.palette.textSecondary,
            ),
          );
    final Widget chevron = Icon(
      Icons.chevron_right,
      size: 20,
      color: context.palette.textSecondary,
    );
    final Widget row = Container(
      constraints: const BoxConstraints(minHeight: 44),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        // 渐变卡上的浅色内嵌行（定版 A+B）。
        color: context.palette.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: context.palette.border),
      ),
      // 流式卡展开区在右侧开关旁只有窄流区（320px+2x
      // 字号时约 150px）：徽标+复制+箭头是固定宽，再
      // 横排会溢出。窄时改上下排——徽标/复制/箭头一行
      // （徽标可缩可换行），IP 与地区整宽在下换行，
      // 不截断、不溢出，复制触控仍 44。
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          if (constraints.maxWidth < 200) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: <Widget>[
                    Flexible(child: badge),
                    const Spacer(),
                    if (copyButton != null) copyButton,
                    chevron,
                  ],
                ),
                const SizedBox(height: AppSpacing.xs),
                ipText,
                const SizedBox(height: AppSpacing.xxs),
                detailText,
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              badge,
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    ipText,
                    const SizedBox(height: AppSpacing.xxs),
                    detailText,
                  ],
                ),
              ),
              if (copyButton != null) copyButton,
              chevron,
            ],
          );
        },
      ),
    );
    return Semantics(
      button: true,
      label: context.pick('查看 $family 出口详情', 'View $family exit details'),
      child: InkWell(
        key: ValueKey<String>('network-exit-row-${family.toLowerCase()}'),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        onTap: () => _openExitDetail(
          context,
          ipv6: ipv6,
          snap: snap,
          selected: selected,
          leak: leak,
        ),
        child: row,
      ),
    );
  }

  /// Measured detail for one stack, or null when that stack
  /// has no measured exit this round. The IPv6 detail is its
  /// own queried region, never the IPv4 exit's.
  ExitIpDetail? _detailFor(bool ipv6, NetworkSnapshot? snap) {
    final ExitIpDetail? exit = snap?.exit;
    if (exit != null && exit.ip.contains(':') == ipv6) return exit;
    if (ipv6) {
      if (snap?.ipv6ExitDetail != null) return snap!.ipv6ExitDetail;
      if (snap?.ipv6Exit != null) {
        return ExitIpDetail(ip: snap!.ipv6Exit!);
      }
    }
    return null;
  }

  /// Open the exit-detail bottom sheet on the tapped stack.
  /// The hostname lookup starts only now (and on stack switch
  /// inside the sheet); the risk report reuses the card's
  /// measured report for the main exit and queries the other
  /// stack on switch, all via the same selected pool.
  Future<void> _openExitDetail(
    BuildContext context, {
    required bool ipv6,
    required NetworkSnapshot? snap,
    required NetworkProbeOption? selected,
    required LeakAssessment? leak,
  }) {
    final NetworkHttpGet get = proxiedNetworkHttpGet(
      proxyPort: widget.proxyPort,
      username: _measureUsername(selected),
      password: _measurePassword,
    );
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (BuildContext sheetContext) => _ExitDetailSheet(
        initialIpv6: ipv6,
        v4Detail: _detailFor(false, snap),
        v6Detail: _detailFor(true, snap),
        v4State: _familyState(context, snap?.exit, snap, selected, ipv6: false),
        v6State: _familyState(context, snap?.exit, snap, selected, ipv6: true),
        snapshot: snap,
        selected: selected,
        connected: widget.connected,
        probeUsable: _probeUsable,
        mixedClosed: _mixedClosed,
        probeAvailable: widget.probeAvailable,
        leak: leak,
        riskReportFetcher: (String ip, {bool force = false}) =>
            _fetchRiskReport(ip, selected, force: force),
        initialReport: _report,
        initialReportIp: _reportIp,
        hostnameFetcher: widget.hostnameFetcher ??
            (String ip) => exitDetailRiskResolver.fetchHostname(ip, get: get),
      ),
    );
  }

  /// Compact pool selector: one pill row naming the measured
  /// pool; the full list (with current node + basis) lives in
  /// a bottom sheet instead of a resident chip strip.
  Widget _poolSelector(BuildContext context, NetworkProbeOption? selected) {
    final bool enabled = _probeUsable;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Semantics(
          button: true,
          enabled: enabled,
          label: context.pick('选择检测出口池', 'Choose measurement pool'),
          child: InkWell(
            key: const ValueKey<String>('network-pool-selector'),
            borderRadius: BorderRadius.circular(AppRadius.pill),
            onTap: enabled ? () => _showPoolSheet(context, selected) : null,
            child: Container(
              constraints: const BoxConstraints(minHeight: 44),
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.sm,
              ),
              decoration: BoxDecoration(
                color: context.palette.surface,
                borderRadius: BorderRadius.circular(AppRadius.pill),
                border: Border.all(color: context.palette.border),
              ),
              child: Row(
                children: <Widget>[
                  Icon(
                    Icons.route_outlined,
                    size: 18,
                    color: enabled
                        ? context.palette.primarySolid
                        : context.palette.textMuted,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      selected?.name ?? context.pick('默认出口', 'Default exit'),
                      style: AppText.of(context).body().copyWith(
                            fontWeight: FontWeight.w700,
                            color: enabled
                                ? context.palette.textPrimary
                                : context.palette.textMuted,
                          ),
                    ),
                  ),
                  Icon(
                    Icons.expand_more,
                    size: 20,
                    color: context.palette.textSecondary,
                  ),
                ],
              ),
            ),
          ),
        ),
        if (!enabled &&
            (_mixedClosed ||
                widget.probeUnavailableReason != null)) ...<Widget>[
          const SizedBox(height: AppSpacing.xs),
          Text(
            _mixedClosed
                ? context.pick(
                    '混合端口已关闭，不可选池检测；显示直连出口（未按所选池实测）',
                    'Mixed port closed: showing direct exit (pool not measured)',
                  )
                : widget.probeUnavailableReason!,
            style: AppText.of(context).caption(context.palette.warning),
          ),
        ],
      ],
    );
  }

  Future<void> _showPoolSheet(
    BuildContext context,
    NetworkProbeOption? selected,
  ) async {
    final NetworkProbeOption? chosen =
        await showModalBottomSheet<NetworkProbeOption>(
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
                    sheetContext.pick('检测出口池', 'Measurement pool'),
                    style: AppText.of(sheetContext).sectionTitle(),
                  ),
                ),
                for (final NetworkProbeOption option in widget.pools)
                  ListTile(
                    minTileHeight: 52,
                    leading: Icon(
                      option.key == selected?.key
                          ? Icons.check_circle
                          : Icons.circle_outlined,
                      color: option.key == selected?.key
                          ? sheetContext.palette.primarySolid
                          : sheetContext.palette.textMuted,
                    ),
                    title: Text(option.name),
                    subtitle: option.nodeLabel.isEmpty
                        ? null
                        : Text(
                            '${sheetContext.pick('本池当前节点', 'This pool\'s current node')} '
                            '${option.nodeLabel}'
                            '${option.basisLabel.isEmpty ? '' : '（${option.basisLabel}）'}',
                          ),
                    onTap: () => Navigator.of(sheetContext).pop(option),
                  ),
                const SizedBox(height: AppSpacing.sm),
              ],
            ),
          ),
        );
      },
    );
    if (!mounted || chosen == null || chosen.key == _selected?.key) return;
    setState(() => _selectedKey = chosen.key);
    // 切池是用户主动动作：无视保留缓存，按新池真测。
    _refresh(force: true);
  }

  /// One-line footer: measurement scope / actionable status on
  /// the left, freshness on the right. Routine "all clear"
  /// verdicts stay quiet (the scope line says how it was
  /// measured); suspect / unknown / expected states surface.
  Widget _footer(
    BuildContext context,
    NetworkSnapshot? snap,
    LeakAssessment? leak,
  ) {
    final (String status, Color color, IconData icon) =
        _statusLine(context, leak);
    final String? freshness = _freshnessLabel(context, snap);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Icon(icon, size: 16, color: color),
            const SizedBox(width: AppSpacing.xs),
            Expanded(
              child: Text(
                status,
                style: AppText.of(context).caption(color),
              ),
            ),
            if (freshness != null) ...<Widget>[
              const SizedBox(width: AppSpacing.sm),
              // Flexible so a large text scale wraps the
              // freshness label instead of overflowing the row.
              Flexible(
                child: Text(
                  freshness,
                  textAlign: TextAlign.right,
                  style: AppText.of(context).caption(),
                ),
              ),
            ],
          ],
        ),
        if (snap?.error != null && !_loading) ...<Widget>[
          const SizedBox(height: AppSpacing.xs),
          Text(
            snap!.error!,
            style: AppText.of(context)
                .bodySmall()
                .copyWith(color: context.palette.warning),
          ),
        ],
      ],
    );
  }

  (String, Color, IconData) _statusLine(
    BuildContext context,
    LeakAssessment? leak,
  ) {
    final SkyPalette palette = context.palette;
    if (!widget.connected) {
      return (
        context.pick('未连接 · 直连出口（基线）', 'Disconnected · direct exit'),
        palette.textSecondary,
        Icons.link_off_outlined,
      );
    }
    if (_mixedClosed) {
      return (
        context.pick(
          '混合端口关闭 · 直连实测，未作泄漏判定',
          'Mixed port closed · direct, no leak verdict',
        ),
        palette.warning,
        Icons.info_outline,
      );
    }
    if (leak?.level == LeakBadgeLevel.suspect) {
      return (
        context.pick(
          '疑似泄漏 · 详情见工具页泄漏检测',
          'Possible leak · see Tools leak check',
        ),
        palette.warning,
        Icons.warning_amber_outlined,
      );
    }
    if (leak?.level == LeakBadgeLevel.expectedBlock) {
      return (
        context.pick('预计拦截 · 非泄漏', 'Expected block · not a leak'),
        palette.primarySolid,
        Icons.block_outlined,
      );
    }
    if (leak?.level == LeakBadgeLevel.expectedDirect) {
      return (
        context.pick('预计直连', 'Expected direct'),
        palette.primarySolid,
        Icons.arrow_forward_outlined,
      );
    }
    if (leak?.level == LeakBadgeLevel.unknown && !_loading) {
      return (
        context.pick('无法判定 · 基线或出口未测到', 'Cannot tell · probe missing'),
        palette.textSecondary,
        Icons.help_outline,
      );
    }
    if (!widget.probeAvailable) {
      return (
        context.pick(
          '实际路线实测 · 当前配置不可选池',
          'Actual route measured · pool selection unavailable',
        ),
        palette.textSecondary,
        Icons.route_outlined,
      );
    }
    return (
      context.pick('所选池实测', 'Measured via selected pool'),
      palette.success,
      Icons.verified_outlined,
    );
  }

  String? _freshnessLabel(BuildContext context, NetworkSnapshot? snap) {
    final DateTime? at = snap?.fetchedAt;
    if (_loading && snap?.exit != null) {
      return context.pick('刷新中，显示上次结果', 'Refreshing, showing last result');
    }
    if (at == null) return null;
    String two(int v) => v.toString().padLeft(2, '0');
    final String time = '${two(at.hour)}:${two(at.minute)}:${two(at.second)}';
    final String retention = ExitProbeRetention.label(
        ExitProbeRetention.minutes,
        english: context.l10n.isEnglish);
    return context.pick(
        '更新于 $time · 保留 $retention', 'Updated $time · kept $retention');
  }
}

/// Exit-detail bottom sheet （浅色定版三卡）: IPv4 / IPv6
/// 页签切换（打开在点开的那一栈），三张浅色卡——出口信息
/// （IP / 地区 / ASN / 运营商 / 时区 / 主机名 / 所选池 /
/// 节点 / 依据 / 数据来源与各源状态 / 更新时间）、风险与
/// 纯净度（进度条 + 多源报告全字段分区，填了 ipapi.is key
/// 的字段自动进对应区）、泄漏判定（未见迹象绿卡）。只展示
/// 实测数据，没测到的读未知 / 暂时没查到；没有黑名单 /
/// 代理协议行（无合规来源支撑，见 data/exit_detail_risk.dart
/// 与 data/exit_risk.dart 口径）。主机名在打开 / 切栈时经
/// 所选池查询（按 IP 缓存），关抽屉不重试。
class _ExitDetailSheet extends StatefulWidget {
  const _ExitDetailSheet({
    required this.initialIpv6,
    required this.v4Detail,
    required this.v6Detail,
    required this.v4State,
    required this.v6State,
    required this.snapshot,
    required this.selected,
    required this.connected,
    required this.probeUsable,
    required this.mixedClosed,
    required this.probeAvailable,
    required this.leak,
    required this.riskReportFetcher,
    required this.initialReport,
    required this.initialReportIp,
    required this.hostnameFetcher,
  });

  final bool initialIpv6;
  final ExitIpDetail? v4Detail;
  final ExitIpDetail? v6Detail;
  final ({String ip, String detail, bool failed}) v4State;
  final ({String ip, String detail, bool failed}) v6State;
  final NetworkSnapshot? snapshot;
  final NetworkProbeOption? selected;
  final bool connected;
  final bool probeUsable;
  final bool mixedClosed;
  final bool probeAvailable;
  final LeakAssessment? leak;
  final ExitRiskReportFetcher riskReportFetcher;

  /// Card's already-measured report for the main exit, so
  /// opening the sheet on that stack does not re-query.
  final ExitRiskReport? initialReport;
  final String? initialReportIp;
  final ExitHostnameFetcher hostnameFetcher;

  @override
  State<_ExitDetailSheet> createState() => _ExitDetailSheetState();
}

class _ExitDetailSheetState extends State<_ExitDetailSheet> {
  late bool _ipv6 = widget.initialIpv6;

  /// One in-flight / settled lookup per IP for this sheet
  /// session, so switching back and forth never re-queries
  /// (the data layer's per-IP cache covers reopening).
  final Map<String, Future<ExitRiskReport>> _riskByIp =
      <String, Future<ExitRiskReport>>{};
  final Map<String, Future<ExitHostnameDetail>> _hostByIp =
      <String, Future<ExitHostnameDetail>>{};
  bool _rechecking = false;

  ExitIpDetail? get _detail => _ipv6 ? widget.v6Detail : widget.v4Detail;
  ({String ip, String detail, bool failed}) get _state =>
      _ipv6 ? widget.v6State : widget.v4State;
  String get _family => _ipv6 ? 'IPv6' : 'IPv4';

  @override
  void initState() {
    super.initState();
    final ExitRiskReport? initial = widget.initialReport;
    final String? initialIp = widget.initialReportIp;
    if (initial != null && initialIp != null) {
      _riskByIp[initialIp] = Future<ExitRiskReport>.value(initial);
    }
    _ensureLookups(_detail?.ip);
  }

  void _ensureLookups(String? ip) {
    if (ip == null || ip.isEmpty) return;
    _riskByIp[ip] ??= widget.riskReportFetcher(ip);
    _hostByIp[ip] ??= widget.hostnameFetcher(ip).catchError(
        (Object _) => ExitHostnameDetail(ip: ip, errorKind: 'network'));
  }

  void _switch(bool ipv6) {
    if (ipv6 == _ipv6) return;
    setState(() => _ipv6 = ipv6);
    _ensureLookups(_detail?.ip);
  }

  /// 重新检测（绕过缓存）：只重查当前栈风险报告。
  Future<void> _recheck(String ip) async {
    setState(() => _rechecking = true);
    final Future<ExitRiskReport> future =
        widget.riskReportFetcher(ip, force: true);
    _riskByIp[ip] = future;
    try {
      await future;
    } catch (_) {
      // FutureBuilder 展示失败态，不在这里吞掉重查入口。
    }
    if (mounted) setState(() => _rechecking = false);
  }

  Future<void> _copy(String value, String label) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content:
            Text(context.pick('已复制$label：$value', 'Copied $label: $value')),
        duration: const Duration(milliseconds: 2400),
        persist: false,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool chinese = !context.l10n.isEnglish;
    final String unknown = context.pick('未知', 'Unknown');
    final ExitIpDetail? detail = _detail;
    final String? ip = detail?.ip;
    final double maxHeight = MediaQuery.sizeOf(context).height * 0.92;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: SingleChildScrollView(
          key: const ValueKey<String>('exit-detail-scroll'),
          padding: EdgeInsets.fromLTRB(
            AppSpacing.page,
            AppSpacing.xs,
            AppSpacing.page,
            AppSpacing.page + MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      context.pick('网络出口详情', 'Network exit details'),
                      style: AppText.of(context).sectionTitle(),
                    ),
                  ),
                  IconButton(
                    tooltip: context.pick('关闭', 'Close'),
                    constraints:
                        const BoxConstraints(minWidth: 44, minHeight: 44),
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close, size: 20),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              _stackSwitch(context),
              const SizedBox(height: AppSpacing.md),
              DetailLightCard(
                key: const ValueKey<String>('exit-detail-card-exit'),
                title: context.pick('出口信息', 'Exit information'),
                icon: Icons.public_outlined,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: _basicRows(context, detail, chinese, unknown),
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              DetailLightCard(
                key: const ValueKey<String>('exit-detail-card-risk'),
                title: context.pick('风险与纯净度', 'Risk & purity'),
                icon: Icons.shield_outlined,
                child: _riskCard(context, ip, unknown),
              ),
              const SizedBox(height: AppSpacing.md),
              LeakVerdictCard(
                key: const ValueKey<String>('exit-detail-card-leak'),
                leak: widget.leak,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// IPv4 / IPv6 页签：胶囊轨道，选中为实心主色。
  Widget _stackSwitch(BuildContext context) {
    Widget option(bool ipv6) {
      final bool selected = _ipv6 == ipv6;
      final String family = ipv6 ? 'IPv6' : 'IPv4';
      return Expanded(
        child: Semantics(
          button: true,
          selected: selected,
          label: context.pick('$family 详情', '$family details'),
          child: InkWell(
            key: ValueKey<String>('exit-detail-switch-${family.toLowerCase()}'),
            borderRadius: BorderRadius.circular(AppRadius.pill),
            onTap: () => _switch(ipv6),
            child: Container(
              constraints: const BoxConstraints(minHeight: 48),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md, vertical: AppSpacing.sm),
              decoration: BoxDecoration(
                color: selected
                    ? context.palette.primarySolid
                    : context.palette.surface,
                borderRadius: BorderRadius.circular(AppRadius.pill),
                border: Border.all(color: context.palette.border),
              ),
              child: Text(
                family,
                style: AppText.of(context).body().copyWith(
                      fontWeight: FontWeight.w700,
                      color: selected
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
          option(false),
          const SizedBox(width: AppSpacing.sm),
          option(true),
        ],
      ),
    );
  }

  /// Label / value row; values wrap in full (no ellipsis) so
  /// small screens and large text stay readable by scrolling.
  Widget _detailRow(
    BuildContext context,
    String label,
    String value, {
    bool mono = false,
    String? copyValue,
    String? copyLabel,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 96,
            child: Text(
              label,
              style: AppText.of(context).bodySmall().copyWith(
                    color: context.palette.textSecondary,
                    fontWeight: FontWeight.w600,
                  ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              value,
              style: AppText.of(context).body().copyWith(
                    fontFamily: mono ? AppFonts.mono : null,
                  ),
            ),
          ),
          if (copyValue != null)
            IconButton(
              key: const ValueKey<String>('exit-detail-copy-ip'),
              tooltip:
                  context.pick('复制 $_family 出口 IP', 'Copy $_family exit IP'),
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              padding: EdgeInsets.zero,
              onPressed: () => _copy(copyValue, copyLabel ?? '$_family 出口 IP'),
              icon: Icon(
                Icons.copy_outlined,
                size: 18,
                color: context.palette.textSecondary,
              ),
            ),
        ],
      ),
    );
  }

  List<Widget> _basicRows(
    BuildContext context,
    ExitIpDetail? detail,
    bool chinese,
    String unknown,
  ) {
    final String? ip = detail?.ip;
    final String? code = detail == null
        ? null
        : normalizeCountryCode(detail.countryCode) ??
            geoCountryCodeForName(detail.country);
    final String? countryName = detail == null
        ? null
        : geoCountryDisplay(
            country: detail.country,
            countryCode: code,
            chinese: chinese,
          );
    final String countryValue = countryName == null
        ? unknown
        : '${_flagEmoji(code)}${_flagEmoji(code).isEmpty ? '' : ' '}'
            '$countryName${code == null ? '' : '（$code）'}';
    final NetworkProbeOption? selected = widget.selected;
    final String poolValue = !widget.connected
        ? context.pick('直连基线（未连接）', 'Direct baseline (disconnected)')
        : widget.mixedClosed
            ? context.pick('直连实测（混合端口关闭，未按所选池）',
                'Direct (mixed port closed, pool not measured)')
            : !widget.probeAvailable
                ? context.pick('实际路线（当前配置不可选池）',
                    'Actual route (pool selection unavailable)')
                : (selected?.name ?? context.pick('默认出口', 'Default exit'));
    final bool nodeKnown = widget.connected &&
        widget.probeUsable &&
        (selected?.nodeLabel.isNotEmpty ?? false);
    final DateTime? updatedAt =
        detail?.geoFetchedAt ?? widget.snapshot?.fetchedAt;
    final String sourceValue = (detail?.source.isNotEmpty ?? false)
        ? '${detail!.source}'
            '${detail.geoFromCache ? context.pick('（本地缓存）', ' (cached)') : ''}'
        : unknown;
    // 本栈地区查询的各源状态（成功/超时/冷却…），全展示。
    final List<GeoSourceStatus> geoStatuses = <GeoSourceStatus>[
      if (detail != null) ...detail.sourceStatuses,
      if ((detail?.sourceStatuses.isEmpty ?? true) && widget.snapshot != null)
        ...(_ipv6
            ? widget.snapshot!.ipv6GeoSourceStatuses
            : widget.snapshot!.geoSourceStatuses),
    ];
    return <Widget>[
      if (ip == null)
        _detailRow(
          context,
          context.pick('出口 IP', 'Exit IP'),
          '${_state.ip} · ${_state.detail}',
        )
      else
        _detailRow(
          context,
          context.pick('出口 IP', 'Exit IP'),
          ip,
          mono: true,
          copyValue: ip,
        ),
      _detailRow(
          context, context.pick('国家/地区', 'Country / region'), countryValue),
      _detailRow(context, context.pick('省份', 'Province / state'),
          _placeValue(detail?.region, code, chinese, unknown)),
      _detailRow(context, context.pick('城市', 'City'),
          _placeValue(detail?.city, code, chinese, unknown)),
      _detailRow(context, context.pick('归属 ASN', 'ASN'),
          _orUnknown(detail?.asn, unknown),
          mono: detail?.asn != null),
      _detailRow(context, context.pick('运营商', 'ISP / organization'),
          _orUnknown(detail?.isp, unknown)),
      _detailRow(context, context.pick('时区', 'Timezone'),
          _orUnknown(detail?.timezone, unknown)),
      _hostnameRow(context, ip, unknown),
      _detailRow(context, context.pick('所选池', 'Selected pool'), poolValue),
      _detailRow(
        context,
        context.pick('本池当前节点', 'This pool\'s current node'),
        nodeKnown ? selected!.nodeLabel : unknown,
      ),
      _detailRow(
        context,
        context.pick('判定依据', 'Basis'),
        nodeKnown && selected!.basisLabel.isNotEmpty
            ? selected.basisLabel
            : unknown,
      ),
      _detailRow(context, context.pick('数据来源', 'Data source'), sourceValue),
      if (geoStatuses.isNotEmpty)
        _detailRow(
          context,
          context.pick('来源状态', 'Source status'),
          geoStatuses.map((GeoSourceStatus st) => st.displayLine).join('\n'),
        ),
      _detailRow(
        context,
        context.pick('更新时间', 'Updated'),
        updatedAt == null ? unknown : _formatTime(updatedAt),
      ),
    ];
  }

  Widget _hostnameRow(BuildContext context, String? ip, String unknown) {
    final String label = context.pick('主机名', 'Hostname');
    if (ip == null) {
      return _detailRow(
        context,
        label,
        context.pick(
            '未知（无 $_family 出口，未查询）', 'Unknown (no $_family exit, not queried)'),
      );
    }
    return FutureBuilder<ExitHostnameDetail>(
      future: _hostByIp[ip],
      builder: (BuildContext context, AsyncSnapshot<ExitHostnameDetail> snap) {
        if (!snap.hasData) {
          return _detailRow(context, label, context.pick('查询中…', 'Checking…'));
        }
        final ExitHostnameDetail host = snap.data!;
        final String value = host.hostname ??
            (host.noRecord
                ? context.pick('未知（无 PTR 记录）', 'Unknown (no PTR record)')
                : '$unknown（${_failureLabel(context, host.errorKind, host.statusCode)}）');
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            _detailRow(context, label, value, mono: host.hostname != null),
            Padding(
              padding: const EdgeInsets.only(
                  left: 96 + AppSpacing.sm, bottom: AppSpacing.xs),
              child: Text(
                _sourceLine(
                    context, 'geojs.io PTR', host.fetchedAt, host.fromCache),
                style: AppText.of(context).caption(),
              ),
            ),
          ],
        );
      },
    );
  }

  /// 风险卡内容：纯净度进度条 + 命中标签 + 全字段分区 +
  /// 来源状态与重新检测。无出口不查询、明示未知。
  Widget _riskCard(BuildContext context, String? ip, String unknown) {
    if (ip == null) {
      return _detailRow(
        context,
        context.pick('风险', 'Risk'),
        context.pick(
            '未知（无 $_family 出口，未查询）', 'Unknown (no $_family exit, not queried)'),
      );
    }
    return FutureBuilder<ExitRiskReport>(
      future: _riskByIp[ip],
      builder: (BuildContext context, AsyncSnapshot<ExitRiskReport> snap) {
        if (snap.hasError) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _detailRow(
                context,
                context.pick('风险', 'Risk'),
                context.pick(
                    '未知（查询失败，不作推断）', 'Unknown (lookup failed, not inferred)'),
              ),
              _recheckButton(context, ip),
            ],
          );
        }
        if (!snap.hasData) {
          return _detailRow(
            context,
            context.pick('风险', 'Risk'),
            context.pick('查询中…（多源等齐合并）', 'Checking…'),
          );
        }
        final ExitRiskReport report = snap.data!;
        final bool hasIpapi = report.configuredSourceIds.contains('ipapi');
        return Column(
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
              '${_sourceLine(context, report.configuredSourceIds.join(' + '), report.fetchedAt, report.fromCache)}'
              '${hasIpapi ? '' : context.pick('；填 ipapi.is 免费 key 后自动加入，补 VPN 服务商/滥用分等字段', '; add an ipapi.is key to fill more fields')}'
              '${context.pick('；「未检出」只是这几家没查到，不代表干净', '; "not detected" only means these sources did not flag it')}',
              style: AppText.of(context).caption(),
            ),
            _recheckButton(context, ip),
          ],
        );
      },
    );
  }

  Widget _recheckButton(BuildContext context, String ip) {
    return Align(
      alignment: Alignment.centerRight,
      child: TextButton.icon(
        key: const ValueKey<String>('exit-detail-risk-recheck'),
        style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
        onPressed: _rechecking ? null : () => _recheck(ip),
        icon: const Icon(Icons.refresh, size: 16),
        label: Text(_rechecking
            ? context.pick('检测中…', 'Checking…')
            : context.pick('重新检测（绕过缓存）', 'Re-check')),
      ),
    );
  }

  /// Province / city: Chinese UI shows the provider's English
  /// text plus the Chinese mapping when one is listed
  /// （未收录只英文）; English UI keeps the provider text.
  String _placeValue(String? raw, String? code, bool chinese, String unknown) {
    final String text = raw?.trim() ?? '';
    if (text.isEmpty) return unknown;
    if (!chinese) return text;
    final String? mapped =
        geoPlaceDisplay(text, countryCode: code, chinese: true);
    if (mapped == null || mapped == text) return text;
    return '$text（$mapped）';
  }

  String _orUnknown(String? value, String unknown) {
    final String text = value?.trim() ?? '';
    return text.isEmpty ? unknown : text;
  }

  /// Regional-indicator flag emoji from an ISO alpha-2 code;
  /// empty when the code is unknown (no invented flag).
  String _flagEmoji(String? code) {
    final String? normalized = normalizeCountryCode(code);
    if (normalized == null) return '';
    return String.fromCharCodes(
        normalized.codeUnits.map((int c) => 0x1F1E6 + c - 0x41));
  }

  String _failureLabel(
      BuildContext context, String? errorKind, int? statusCode) {
    if (!context.l10n.isEnglish) {
      return GeoSourceStatus(
        source: '',
        ok: false,
        statusCode: statusCode,
        errorKind: errorKind,
      ).label;
    }
    return switch (errorKind) {
      'timeout' => 'timed out',
      'network' => 'network error',
      'tls' => 'TLS error',
      'parse' => 'unparseable response',
      'cooldown' => 'rate-limit cooldown, not re-queried',
      'mismatch' => 'answered for a different IP, rejected',
      'http' when statusCode == 429 => 'HTTP 429 rate limited',
      'http' => 'HTTP ${statusCode ?? '?'}',
      _ => 'lookup failed',
    };
  }

  String _sourceLine(
      BuildContext context, String source, DateTime? at, bool fromCache) {
    final String cache = fromCache ? context.pick('（本地缓存）', ' (cached)') : '';
    if (at == null) {
      return context.pick('来源 $source$cache', 'Source: $source$cache');
    }
    return context.pick('来源 $source · 查询于 ${_formatTime(at)}$cache',
        'Source: $source · checked ${_formatTime(at)}$cache');
  }

  String _formatTime(DateTime at) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${at.year}-${two(at.month)}-${two(at.day)} '
        '${two(at.hour)}:${two(at.minute)}:${two(at.second)}';
  }
}
