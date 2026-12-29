/// 首页「网络」卡片：按所选出口池实测出口 IP + 本地网络。
///
/// 检测请求经本地混合入站发出并带 `probe-<poolId>` 凭据，
/// 编译器把该用户置顶路由到对应出口池（见 core/probe_auth.dart），
/// 所以测到的就是所选池的出口，而不是检测域名被分流规则
/// 命中的那条路线。选择器默认「默认出口」（兜底池 / 直连），
/// 可切换到任意出口池；卡片标注池名与当前节点（节点依据
/// 如实标注：内核当前选择 / 手动固定 / 预计）。
///
/// 泄漏徽章把实测出口与同轮直连基线对比（出口=直连、DNS
/// 解析器=直连、DNS 地区不一致、IPv6 裸奔），判定措辞只用
/// 疑似 / 预计 / 未见迹象，不冒充证明。数据全部实测（见
/// data/network_info.dart）：自身包被排除出 TUN，未连接显示
/// 直连基线并明示。右上角可手动刷新；点出口 IP 复制。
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
  });

  /// Display name, e.g. `默认出口 · Proxy` or the pool name.
  final String name;

  /// Exit pool id; null only for the direct default exit.
  final String? poolId;

  /// Current node of the pool ('' when unknown / direct).
  final String nodeLabel;

  /// How [nodeLabel] was determined （内核当前选择 / 手动固定 /
  /// 预计 · 延迟最低 / 代理链末跳 …), shown verbatim so a
  /// prediction never dresses up as the real current node.
  final String basisLabel;

  final bool isDefault;

  /// The selected exit is meant to be direct, so matching the
  /// direct baseline is expected rather than a leak.
  final bool expectsDirect;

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
  bool _loading = true;
  bool _expanded = false;
  int _generation = 0;
  String? _selectedKey;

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

  Timer? _retestTimer;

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
      .map((NetworkProbeOption o) => '${o.key}:${o.name}:${o.expectsDirect}')
      .join('|');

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
      .map((NetworkProbeOption o) => '${o.key}:${o.name}:${o.expectsDirect}')
      .join('|');

  Future<void> _refresh() async {
    final int gen = ++_generation;
    setState(() => _loading = true);
    final NetworkProbeOption? selected = _selected;
    final NetworkSnapshot snap = await (widget.fetcher?.call(selected) ??
        fetchNetworkSnapshot(
          proxyPort: widget.proxyPort,
          username: widget.probeAvailable
              ? (selected?.probeUsername ?? kLocalProxyUsername)
              : (widget.fallbackUsername ?? kLocalProxyUsername),
          password: widget.probeAvailable
              ? localProxyPassword
              : (widget.fallbackPassword ?? localProxyPassword),
        ));
    if (!mounted || gen != _generation) return;
    setState(() {
      // A failed refresh keeps the last good snapshot on screen
      // (labelled by its 更新时间） instead of blanking the card;
      // only a first-load failure shows the error state. The
      // new round's per-source failure reasons still attach so
      // the expanded detail explains why it failed.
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

  String _subtitle(BuildContext context) {
    if (!widget.connected) {
      return context.pick(
        '未连接，显示直连出口（基线）',
        'Disconnected: direct exit (baseline)',
      );
    }
    if (!widget.probeAvailable) {
      return context.pick(
        '已连接，显示检测请求实际走的出口（当前配置不可选池）',
        'Connected: exit the probe request actually took (pool selection unavailable)',
      );
    }
    return context.pick(
      '已连接，按所选出口池实测',
      'Connected: measured via the selected exit pool',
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

  @override
  Widget build(BuildContext context) {
    final NetworkSnapshot? snap = _snap;
    final ExitIpDetail? exit = snap?.exit;
    final String? freshness = _freshnessLabel(context, snap);
    final NetworkProbeOption? selected = _selected;
    final LeakAssessment? leak = snap == null
        ? null
        : assessExitLeak(
            connected: widget.connected,
            expectsDirect:
                widget.probeAvailable && (selected?.expectsDirect ?? false),
            snapshot: snap,
            ipv6Mode: widget.ipv6Mode,
          );
    return SectionCard(
      title: context.tr('网络'),
      subtitle: _subtitle(context),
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
            const SizedBox(height: AppSpacing.sm),
          ],
          // 实测出口 IP：所选池的实测出口（或直连基线）。
          // Label and freshness both wrap: ellipsising the label
          // (or letting the non-flex freshness overflow) lost
          // text at narrow widths / large text scales, e.g. the
          // English 'Refreshing, showing last result'.
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: Text(
                  context.pick('实测出口 IP', 'Measured exit IP'),
                  style: AppText.of(context).caption(
                    context.palette.textSecondary,
                  ),
                ),
              ),
              if (freshness != null) ...<Widget>[
                const SizedBox(width: AppSpacing.sm),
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
          const SizedBox(height: AppSpacing.xs),
          Row(
            children: <Widget>[
              Icon(
                Icons.public_outlined,
                size: 20,
                color: context.palette.primarySolid,
              ),
              const SizedBox(width: AppSpacing.sm),
              // No maxLines/ellipsis: a full IPv6 exit does not
              // fit one line next to the version chip + copy
              // button, and truncating the headline value hid
              // part of the address (copy alone is not a read
              // path). It wraps instead.
              Expanded(
                child: Text(
                  exit?.ip ?? (_loading ? '检测中…' : '未检测到出口 IP'),
                  style: AppText.of(context).body().copyWith(
                        fontSize: AppType.subtitle,
                        fontWeight: FontWeight.w700,
                        fontFamily: AppFonts.mono,
                      ),
                ),
              ),
              if (exit?.ipVersion != null) ...<Widget>[
                _chip(context, exit!.ipVersion!),
                const SizedBox(width: AppSpacing.xs),
              ],
              if (exit != null)
                IconButton(
                  tooltip: context.tr('复制出口 IP'),
                  onPressed: () => _copy(exit.ip, '出口 IP'),
                  icon: const Icon(Icons.copy_outlined, size: 18),
                ),
            ],
          ),
          if (widget.connected && selected != null) ...<Widget>[
            const SizedBox(height: AppSpacing.xxs),
            Text(
              _exitLabel(context, selected),
              style: AppText.of(context).caption(
                context.palette.textSecondary,
              ),
            ),
          ],
          if (leak != null && widget.connected) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            _leakBadge(context, leak),
          ],
          if (snap?.error != null && !_loading) ...<Widget>[
            const SizedBox(height: AppSpacing.xs),
            Text(snap!.error!, style: AppText.of(context).bodySmall()),
          ],
          const SizedBox(height: AppSpacing.sm),
          _regionRow(context, exit),
          _row(context, '运营商', exit?.isp),
          _row(context, 'ASN', exit?.asn),
          if (_expanded) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            if (leak != null && leak.findings.isNotEmpty) ...<Widget>[
              for (final LeakFinding finding in leak.findings)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxs),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Icon(
                        finding.suspect
                            ? Icons.warning_amber_outlined
                            : Icons.check_circle_outline,
                        size: 16,
                        color: finding.suspect
                            ? context.palette.warning
                            : context.palette.success,
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: Text(
                          finding.detail,
                          style: AppText.of(context).bodySmall(),
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: AppSpacing.sm),
            ],
            _row(context, '直连基线', snap?.baseline?.ip),
            if (snap?.baseline?.error != null)
              _row(context, '基线失败原因', snap!.baseline!.error),
            if (snap != null && snap.geoSourceStatuses.isNotEmpty)
              _row(
                context,
                '地区来源状态',
                snap.geoSourceStatuses
                    .map((GeoSourceStatus s) => s.displayLine)
                    .join('\n'),
              ),
            if (snap?.baseline != null &&
                snap!.baseline!.sourceStatuses.isNotEmpty)
              _row(
                context,
                '基线来源状态',
                snap.baseline!.sourceStatuses
                    .map((GeoSourceStatus s) => s.displayLine)
                    .join('\n'),
              ),
            _row(context, '时区', exit?.timezone),
            _row(
              context,
              'IPv6 出口',
              snap?.ipv6Exit == null ? '未检测到' : '${snap!.ipv6Exit}（IPv6）',
            ),
            _row(
              context,
              'DNS 解析器出口',
              snap?.dnsResolver == null
                  ? null
                  : '${snap!.dnsResolver}'
                      '${snap.dnsGeo == null ? '' : '（${snap.dnsGeo}）'}',
            ),
            _row(
              context,
              '本地网络',
              snap?.primaryInterface == null
                  ? null
                  : '${snap!.primaryInterface!.typeLabel} · '
                      '${snap.primaryInterface!.name}',
            ),
            _row(
              context,
              '本地 IP',
              snap?.primaryInterface?.addresses.join('、'),
            ),
            _row(
              context,
              '检测耗时',
              snap?.elapsedMs == null
                  ? null
                  : '${snap!.elapsedMs} ms'
                      '${exit == null || exit.source.isEmpty ? '' : ' · 来源 ${exit.source}'}',
            ),
          ],
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => setState(() => _expanded = !_expanded),
              icon: Icon(
                _expanded ? Icons.expand_less : Icons.expand_more,
                size: 18,
              ),
              label: Text(_expanded ? '收起详情' : '展开详情'),
            ),
          ),
        ],
      ),
    );
  }

  String _exitLabel(BuildContext context, NetworkProbeOption selected) {
    final String pool = context.pick('检测出口', 'Measured exit');
    final String node = selected.nodeLabel.isEmpty
        ? ''
        : ' · ${context.pick('当前节点', 'Current node')} ${selected.nodeLabel}'
            '${selected.basisLabel.isEmpty ? '' : '（${selected.basisLabel}）'}';
    return '$pool：${selected.name}$node';
  }

  Widget _poolSelector(BuildContext context, NetworkProbeOption? selected) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: <Widget>[
              for (final NetworkProbeOption option in widget.pools) ...<Widget>[
                ChoiceChip(
                  label: Text(option.name),
                  selected: option.key == selected?.key,
                  onSelected: widget.probeAvailable
                      ? (bool chosen) {
                          if (!chosen || option.key == selected?.key) return;
                          setState(() => _selectedKey = option.key);
                          _refresh();
                        }
                      : null,
                ),
                const SizedBox(width: AppSpacing.sm),
              ],
            ],
          ),
        ),
        if (!widget.probeAvailable &&
            widget.probeUnavailableReason != null) ...<Widget>[
          const SizedBox(height: AppSpacing.xs),
          Text(
            widget.probeUnavailableReason!,
            style: AppText.of(context).caption(context.palette.warning),
          ),
        ],
      ],
    );
  }

  Widget _leakBadge(BuildContext context, LeakAssessment leak) {
    final (Color color, IconData icon) = switch (leak.level) {
      LeakBadgeLevel.ok => (context.palette.success, Icons.verified_outlined),
      LeakBadgeLevel.suspect => (
          context.palette.warning,
          Icons.warning_amber_outlined
        ),
      LeakBadgeLevel.unknown => (
          context.palette.textSecondary,
          Icons.help_outline
        ),
      LeakBadgeLevel.expectedDirect => (
          context.palette.primarySolid,
          Icons.arrow_forward_outlined
        ),
    };
    return Row(
      children: <Widget>[
        Flexible(
          child: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
              vertical: AppSpacing.xs,
            ),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppRadius.pill),
              border: Border.all(color: color.withValues(alpha: 0.45)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(icon, size: 16, color: color),
                const SizedBox(width: AppSpacing.xs),
                Flexible(
                  child: Text(
                    leak.headline,
                    style: TextStyle(
                      color: color,
                      fontSize: AppType.label,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        // 无法判定 is usually a failed baseline / exit probe;
        // offer the retry right where the reason is shown
        // (展开详情 lists the per-source causes).
        if (leak.level == LeakBadgeLevel.unknown)
          TextButton(
            onPressed: _loading ? null : _refresh,
            child: const Text('重试'),
          ),
      ],
    );
  }

  /// 出口地区 row: measured geo labelled with when it was
  /// queried (cache hits say so), a failed geo lookup says
  /// 查询失败 with a retry instead of a bare 未知地区.
  Widget _regionRow(BuildContext context, ExitIpDetail? exit) {
    String value;
    bool failed = false;
    if (exit == null) {
      value = _loading ? '检测中…' : '查询失败，可重试';
      failed = !_loading;
    } else if (exit.hasGeo) {
      value = exit.locationLabel;
      final DateTime? at = exit.geoFetchedAt;
      if (at != null) {
        String two(int v) => v.toString().padLeft(2, '0');
        final DateTime today = DateTime.now();
        final bool sameDay = at.year == today.year &&
            at.month == today.month &&
            at.day == today.day;
        final String time =
            '${sameDay ? '' : '${at.month}/${at.day} '}${two(at.hour)}:${two(at.minute)}';
        value += exit.geoFromCache ? '（缓存地区，查询于 $time）' : '（地区查询于 $time）';
      }
    } else {
      value = '地区查询失败，可重试';
      failed = true;
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 104,
            child: Text(
              context.tr('出口地区'),
              style: AppText.of(context).bodySmall(),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: AppText.of(context).body().copyWith(
                    fontSize: AppType.bodyCompact,
                    color: failed ? context.palette.warning : null,
                  ),
            ),
          ),
          if (failed)
            TextButton(
              onPressed: _loading ? null : _refresh,
              child: const Text('重试'),
            ),
        ],
      ),
    );
  }

  Widget _chip(BuildContext context, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.s6,
        vertical: AppSpacing.s1,
      ),
      decoration: BoxDecoration(
        color: context.palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(color: context.palette.border),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: context.palette.textSecondary,
          fontSize: AppType.label,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  Widget _row(BuildContext context, String label, String? value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 104,
            child: Text(
              context.tr(label),
              style: AppText.of(context).bodySmall(),
            ),
          ),
          Expanded(
            child: Text(
              (value == null || value.isEmpty) ? '未知' : value,
              style: AppText.of(context).body().copyWith(
                    fontSize: AppType.bodyCompact,
                  ),
            ),
          ),
        ],
      ),
    );
  }
}
