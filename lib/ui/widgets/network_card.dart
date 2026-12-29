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
/// 「默认出口」（兜底池 / 直连），点开底部抽屉可切换到
/// 任意出口池，抽屉内标注当前节点与判定依据（内核当前
/// 选择 / 手动固定 / 预计），预计不冒充真实当前节点。
///
/// 数据全部实测（见 data/network_info.dart）：自身包被
/// 排除出 TUN，未连接显示直连基线并明示；混合端口关闭
/// 时不可选池、明示直连实测且不作泄漏判定。跨池 /
/// 断开 / 探针不可用时旧快照清空，不把旧池出口挂到新
/// 池名下；同池刷新失败保留上次结果并标注。点 IP 行
/// 复制，右上角手动刷新。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import '../../core/probe_auth.dart';
import '../../data/network_info.dart';
import 'section_card.dart';

/// One selectable measurement exit on the network card: the
/// default exit （兜底池 or direct) or one exit pool.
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

  String _contextOf(NetworkProbeOption? selected) =>
      '${widget.connected}:${widget.proxyPort}:$_probeUsable:'
      '${selected?.key}:${selected?.expectsDirect}:'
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
          username: _probeUsable
              ? (selected?.probeUsername ?? kLocalProxyUsername)
              : (widget.fallbackUsername ?? kLocalProxyUsername),
          password: _probeUsable
              ? localProxyPassword
              : (widget.fallbackPassword ?? localProxyPassword),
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
      } else if (snap.exit != null &&
          oldExit != null &&
          !snap.exit!.hasGeo &&
          oldExit.hasGeo &&
          snap.exit!.ip == oldExit.ip) {
        // Degraded IP-only round for the same exit must not
        // blank geo the previous round already measured (the
        // data-layer cache normally merges this already; this
        // covers an expired / cleared cache).
        _snap = snap.copyWith(exit: snap.exit!.mergeGeoFrom(oldExit));
      } else {
        _snap = snap;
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
          _exitRow(context, 'IPv4', v4),
          const SizedBox(height: AppSpacing.sm),
          _exitRow(context, 'IPv6', v6),
          const SizedBox(height: AppSpacing.md),
          _footer(context, snap, leak),
        ],
      ),
    );
  }

  /// One family's resident state: the measured IP (or an honest
  /// absence) plus its region line. Region is shown only as far
  /// as it was actually measured — a non-main IPv6 exit has no
  /// geo query behind it and says 地区未查询 instead of
  /// borrowing the IPv4 region. IPv6 absence stays three-way:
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
        return context.pick('地区查询失败', 'Region lookup failed');
      }
      final List<String> parts = <String>[
        detail.locationLabel,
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
    // probed on its own (IPv6-only endpoint) when IPv6.
    if (ipv6 && snap?.ipv6Exit != null) {
      return (
        ip: snap!.ipv6Exit!,
        detail: context.pick('地区未查询', 'Region not queried'),
        failed: false,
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

  /// Bettbox-style inset row: family badge, IP + region, copy.
  /// The whole row copies when an IP is present; long IPv6
  /// addresses wrap in full instead of ellipsising (copy alone
  /// is not a read path).
  Widget _exitRow(
    BuildContext context,
    String family,
    ({String ip, String detail, bool failed}) state,
  ) {
    final bool hasIp = state.ip.contains('.') || state.ip.contains(':');
    final Widget row = Container(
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
            Icon(
              Icons.copy_outlined,
              size: 18,
              color: context.palette.textSecondary,
            ),
        ],
      ),
    );
    if (!hasIp) return row;
    return Semantics(
      button: true,
      label: context.pick('复制 $family 出口 IP', 'Copy $family exit IP'),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        onTap: () => _copy(state.ip, '$family 出口 IP'),
        child: row,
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
                            '${sheetContext.pick('当前节点', 'Current node')} '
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
            (snap?.exit != null && !snap!.exit!.hasGeo));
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
              Text(
                freshness,
                textAlign: TextAlign.right,
                style: AppText.of(context).caption(),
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
