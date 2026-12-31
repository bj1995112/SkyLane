/// 首页「网络出口」卡片：借鉴 Bettbox 模块化首页 Widget 的
/// 紧凑形态，只常驻用户每天要看的三件事——所选出口池、
/// IPv4 / IPv6 出口与地区。泄漏判定细节、来源状态、本地
/// 网络等诊断信息不再堆在首页，统一留在工具页泄漏检测 /
/// 网络诊断（同一套判定，见 data/network_info.dart 的
/// assessExitLeak 与 data/net_diagnostics.dart）；首页只在
/// 疑似泄漏 / 预计拦截 / 无法判定等需要行动时用一行状态
/// 提醒，不冒充证明。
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
/// 断开 / 探针不可用时旧快照清空，不把旧池出口挂到新
/// 池名下；同池刷新失败保留上次结果并标注。点 IP 行主体
/// 打开出口详情底部抽屉（可切换 IPv4 / IPv6，风险与主机名
/// 只在打开抽屉时经所选池查询，见 data/exit_detail_risk.dart），
/// 行内复制按钮保留原复制交互，右上角手动刷新。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import '../../core/probe_auth.dart';
import '../../data/exit_detail_risk.dart';
import '../../data/geo_names_zh.dart';
import '../../data/network_info.dart';
import 'section_card.dart';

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

  /// Display name, e.g. `默认出口 · Proxy` or the pool name.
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

/// Injectable detail-sheet lookups for tests; production
/// routes them through the selected pool (see
/// data/exit_detail_risk.dart).
typedef ExitRiskFetcher = Future<ExitRiskDetail> Function(String ip);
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
    this.fetcher,
    this.riskFetcher,
    this.hostnameFetcher,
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

  /// Injectable for tests; receives the selected option.
  final Future<NetworkSnapshot> Function(NetworkProbeOption? selected)? fetcher;

  /// Injectable for tests; called only when the detail sheet
  /// is opened / switched to a stack with a measured IP.
  final ExitRiskFetcher? riskFetcher;
  final ExitHostnameFetcher? hostnameFetcher;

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
    _refresh();
  }

  @override
  void dispose() {
    _retestTimer?.cancel();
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
      '${selected?.effectiveExpectsBlock}';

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
    if (oldWidget.connected != widget.connected ||
        oldWidget.proxyPort != widget.proxyPort ||
        oldWidget.refreshKey != widget.refreshKey ||
        oldWidget.probeAvailable != widget.probeAvailable ||
        oldWidget.ipv6Mode != widget.ipv6Mode ||
        _poolsSignatureOf(oldWidget) != _poolsSignature) {
      _refresh();
      // Node switches hot-reload the kernel asynchronously; the
      // first probe can still exit via the old node, so retest
      // once the reload has had time to land.
      _retestTimer?.cancel();
      if (widget.connected) {
        _retestTimer = Timer(const Duration(seconds: 3), () {
          if (mounted) _refresh();
        });
      }
    }
  }

  String _poolsSignatureOf(NetworkCard card) => card.pools
      .map((NetworkProbeOption o) =>
          '${o.key}:${o.name}:${o.expectsDirect}:${o.effectiveExpectsBlock}')
      .join('|');

  Future<void> _refresh() async {
    final int gen = ++_generation;
    final NetworkProbeOption? selected = _selected;
    final String context = _contextOf(selected);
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
    });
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
    return SectionCard(
      title: context.pick('网络出口', 'Network exit'),
      accentColor: context.palette.primarySolid,
      trailing: IconButton(
        tooltip: context.tr('刷新网络信息'),
        onPressed: _loading ? null : _refresh,
        icon: _loading
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.refresh, size: 20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (widget.connected && widget.pools.isNotEmpty) ...<Widget>[
            _poolSelector(context, selected),
            const SizedBox(height: AppSpacing.md),
          ],
          _exitRow(context,
              ipv6: false,
              state: v4,
              snap: snap,
              selected: selected,
              leak: leak),
          const SizedBox(height: AppSpacing.sm),
          _exitRow(context,
              ipv6: true,
              state: v6,
              snap: snap,
              selected: selected,
              leak: leak),
          const SizedBox(height: AppSpacing.md),
          _footer(context, snap, leak),
        ],
      ),
    );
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
    final Widget row = Container(
      constraints: const BoxConstraints(minHeight: 44),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: context.palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: context.palette.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          Container(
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
              style: TextStyle(
                color: context.palette.primarySolid,
                fontSize: AppType.label,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  state.ip,
                  style: AppText.of(context).body().copyWith(
                        fontSize: AppType.bodyStrong,
                        fontWeight: FontWeight.w700,
                        fontFamily: hasIp ? AppFonts.mono : null,
                        color: state.failed
                            ? context.palette.warning
                            : context.palette.textPrimary,
                      ),
                ),
                const SizedBox(height: AppSpacing.xxs),
                Text(
                  state.detail,
                  style: AppText.of(context).bodySmall().copyWith(
                        color: state.failed
                            ? context.palette.warning
                            : context.palette.textSecondary,
                      ),
                ),
              ],
            ),
          ),
          if (hasIp)
            IconButton(
              key:
                  ValueKey<String>('network-exit-copy-${family.toLowerCase()}'),
              tooltip: context.pick('复制 $family 出口 IP', 'Copy $family exit IP'),
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              padding: EdgeInsets.zero,
              onPressed: () => _copy(state.ip, '$family 出口 IP'),
              icon: Icon(
                Icons.copy_outlined,
                size: 18,
                color: context.palette.textSecondary,
              ),
            ),
          Icon(
            Icons.chevron_right,
            size: 20,
            color: context.palette.textSecondary,
          ),
        ],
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
  /// Risk / hostname lookups start only now (and on stack
  /// switch inside the sheet), routed via the same selected
  /// pool as the exit measurement.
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
        riskFetcher: widget.riskFetcher ??
            (String ip) => exitDetailRiskResolver.fetchRisk(ip, get: get),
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
                color: context.palette.surfaceMuted,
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
    _refresh();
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
    final bool showRetry = !_loading &&
        (snap?.error != null ||
            leak?.level == LeakBadgeLevel.unknown ||
            (snap?.exit != null && !snap!.exit!.hasGeo) ||
            (snap?.ipv6ExitDetail != null && !snap!.ipv6ExitDetail!.hasGeo));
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
            if (showRetry)
              TextButton(
                style: TextButton.styleFrom(
                  minimumSize: const Size(44, 44),
                  tapTargetSize: MaterialTapTargetSize.padded,
                ),
                onPressed: _refresh,
                child: Text(context.pick('重试', 'Retry')),
              ),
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
    return context.pick('更新于 $time', 'Updated $time');
  }
}

/// Exit-detail bottom sheet: one stack at a time (switchable
/// IPv4 / IPv6, opening on the tapped stack), showing only
/// measured data — IP, region, ASN / ISP, timezone, hostname,
/// selected pool + node + basis, leak verdict, data source and
/// update time — plus the on-demand ipquery risk block.
/// Anything not measured reads 未知； there are no blacklist /
/// proxy-protocol rows because no compliant source backs them
/// (see data/exit_detail_risk.dart). Risk and hostname are
/// queried when the sheet opens / switches to a stack with a
/// measured IP (cached per IP in the data layer), never on
/// card refresh and never retried on close.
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
    required this.riskFetcher,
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
  final ExitRiskFetcher riskFetcher;
  final ExitHostnameFetcher hostnameFetcher;

  @override
  State<_ExitDetailSheet> createState() => _ExitDetailSheetState();
}

class _ExitDetailSheetState extends State<_ExitDetailSheet> {
  late bool _ipv6 = widget.initialIpv6;

  /// One in-flight / settled lookup per IP for this sheet
  /// session, so switching back and forth never re-queries
  /// (the data layer's per-IP cache covers reopening).
  final Map<String, Future<ExitRiskDetail>> _riskByIp =
      <String, Future<ExitRiskDetail>>{};
  final Map<String, Future<ExitHostnameDetail>> _hostByIp =
      <String, Future<ExitHostnameDetail>>{};

  ExitIpDetail? get _detail => _ipv6 ? widget.v6Detail : widget.v4Detail;
  ({String ip, String detail, bool failed}) get _state =>
      _ipv6 ? widget.v6State : widget.v4State;
  String get _family => _ipv6 ? 'IPv6' : 'IPv4';

  @override
  void initState() {
    super.initState();
    _ensureLookups(_detail?.ip);
  }

  void _ensureLookups(String? ip) {
    if (ip == null || ip.isEmpty) return;
    _riskByIp[ip] ??= widget
        .riskFetcher(ip)
        .catchError((Object _) => ExitRiskDetail(ip: ip, errorKind: 'network'));
    _hostByIp[ip] ??= widget.hostnameFetcher(ip).catchError(
        (Object _) => ExitHostnameDetail(ip: ip, errorKind: 'network'));
  }

  void _switch(bool ipv6) {
    if (ipv6 == _ipv6) return;
    setState(() => _ipv6 = ipv6);
    _ensureLookups(_detail?.ip);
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
            crossAxisAlignment: CrossAxisAlignment.start,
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
              ..._basicRows(context, detail, chinese, unknown),
              const SizedBox(height: AppSpacing.md),
              _sectionTitle(
                  context, context.pick('风险（ipquery）', 'Risk (ipquery)')),
              if (ip == null)
                _detailRow(
                  context,
                  context.pick('风险', 'Risk'),
                  context.pick('未知（无 $_family 出口，未查询）',
                      'Unknown (no $_family exit, not queried)'),
                )
              else
                FutureBuilder<ExitRiskDetail>(
                  future: _riskByIp[ip],
                  builder: (BuildContext context,
                      AsyncSnapshot<ExitRiskDetail> snap) {
                    if (!snap.hasData) {
                      return _detailRow(
                        context,
                        context.pick('风险', 'Risk'),
                        context.pick('查询中…', 'Checking…'),
                      );
                    }
                    return _riskRows(context, snap.data!, chinese, unknown);
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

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
                    : context.palette.surfaceMuted,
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

    return Row(
      children: <Widget>[
        option(false),
        const SizedBox(width: AppSpacing.sm),
        option(true),
      ],
    );
  }

  Widget _sectionTitle(BuildContext context, String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
      child: Text(
        title,
        style: AppText.of(context).body().copyWith(
              fontWeight: FontWeight.w700,
              color: context.palette.primarySolid,
            ),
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
    final LeakAssessment? leak = widget.leak;
    return <Widget>[
      _sectionTitle(context, context.pick('出口信息', 'Exit information')),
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
      _detailRow(
        context,
        context.pick('泄漏判定', 'Leak check'),
        leak?.headline ?? unknown,
      ),
      if (leak != null)
        for (final LeakFinding finding in leak.findings)
          Padding(
            padding: const EdgeInsets.only(
                left: 96 + AppSpacing.sm, bottom: AppSpacing.xs),
            child: Text(
              '· ${finding.detail}',
              style: AppText.of(context).bodySmall().copyWith(
                    color: finding.suspect
                        ? context.palette.warning
                        : context.palette.textSecondary,
                  ),
            ),
          ),
      _detailRow(context, context.pick('数据来源', 'Data source'), sourceValue),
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

  Widget _riskRows(
    BuildContext context,
    ExitRiskDetail risk,
    bool chinese,
    String unknown,
  ) {
    if (!risk.ok) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _detailRow(
            context,
            context.pick('风险', 'Risk'),
            '$unknown（${_failureLabel(context, risk.errorKind, risk.statusCode)}）',
          ),
          Padding(
            padding: const EdgeInsets.only(
                left: 96 + AppSpacing.sm, bottom: AppSpacing.xs),
            child: Text(
              context.pick(
                '来源 ipquery.io；查询失败不作推断，稍后重新打开详情可重试',
                'Source: ipquery.io; a failed lookup is not inferred, '
                    'reopen the details to retry',
              ),
              style: AppText.of(context).caption(),
            ),
          ),
        ],
      );
    }
    String flag(bool? v) => v == null
        ? unknown
        : v
            ? context.pick('是', 'Yes')
            : context.pick('未检出', 'Not detected');
    final List<ExitRiskTag> tags = risk.derivedTags;
    final String typeValue = tags.isEmpty
        ? unknown
        : tags.map((ExitRiskTag t) => _tagLabel(context, t)).join(' · ');
    final String scoreValue =
        risk.riskScore == null ? unknown : _formatScore(risk.riskScore!);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _detailRow(
          context,
          context.pick('类型', 'Type'),
          '$typeValue'
          '${context.pick('（按 ipquery 标记派生）', ' (derived from ipquery flags)')}',
        ),
        _detailRow(context, context.pick('风险分', 'Risk score'), scoreValue),
        Padding(
          padding: const EdgeInsets.only(
              left: 96 + AppSpacing.sm, bottom: AppSpacing.xs),
          child: Text(
            context.pick(
              'ipquery 风险分，非概率；0 不代表住宅/干净，机房单独不加分',
              'ipquery risk score, not a probability; 0 does not mean '
                  'residential / clean, datacenter alone adds nothing',
            ),
            style: AppText.of(context).caption(),
          ),
        ),
        _detailRow(
            context, context.pick('机房', 'Datacenter'), flag(risk.isDatacenter)),
        _detailRow(context, 'VPN', flag(risk.isVpn)),
        _detailRow(
            context, context.pick('公开代理', 'Public proxy'), flag(risk.isProxy)),
        _detailRow(context, 'Tor', flag(risk.isTor)),
        _detailRow(
            context, context.pick('移动网络', 'Mobile'), flag(risk.isMobile)),
        Padding(
          padding: const EdgeInsets.only(
              left: 96 + AppSpacing.sm, bottom: AppSpacing.xs),
          child: Text(
            '${_sourceLine(context, 'ipquery.io', risk.fetchedAt, risk.fromCache)}'
            '${context.pick('；「未检出」只是 ipquery 未命中，不代表干净', '; "not detected" only means ipquery did not flag it')}',
            style: AppText.of(context).caption(),
          ),
        ),
      ],
    );
  }

  String _tagLabel(BuildContext context, ExitRiskTag tag) => switch (tag) {
        ExitRiskTag.tor => 'Tor',
        ExitRiskTag.vpn => 'VPN',
        ExitRiskTag.publicProxy => context.pick('公开代理', 'Public proxy'),
        ExitRiskTag.datacenter => context.pick('机房', 'Datacenter'),
        ExitRiskTag.mobile => context.pick('移动', 'Mobile'),
        ExitRiskTag.noneDetected => context.pick('未检出', 'None detected'),
      };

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

  String _formatScore(num score) =>
      score == score.roundToDouble() ? '${score.toInt()}' : '$score';

  String _formatTime(DateTime at) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${at.year}-${two(at.month)}-${two(at.day)} '
        '${two(at.hour)}:${two(at.minute)}:${two(at.second)}';
  }
}
