/// 首页「网络」卡片：实测出口 IP + 各出口池当前出口 + 本地网络。
///
/// 分流下不存在单一出口：不同应用/域名命中不同策略、走不同
/// 出口池。所以卡片分两层如实显示——
/// 1. 实测出口 IP：经本地混合入站发出的检测请求只走它命中
///    的那一条路线，IP 只代表那条路线，标注 IPv4/IPv6 与
///    更新时间，不冒充所有池的出口；
/// 2. 各池当前出口：每个在用出口池一行（池名、选择模式、
///    当前节点、判定依据、被哪些策略使用）。自动/智能池的
///    当前节点来自内核 group 报告，内核内部切换后 refreshKey
///    随之变化并重测，不再显示旧出口。
///
/// 数据全部实测（见 data/network_info.dart）：自身包被排除出
/// TUN，连接时请求改经本地混合入站发出；未连接显示直连
/// 基线并明示。右上角可手动刷新；点出口 IP 复制。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import '../../data/network_info.dart';
import 'section_card.dart';

/// One in-use exit as shown in the per-pool list. Built by the
/// dashboard from the live profile + kernel selections; this
/// widget only renders it.
class PoolExitInfo {
  const PoolExitInfo({
    required this.poolName,
    required this.modeLabel,
    required this.nodeLabel,
    this.basisLabel = '',
    this.usageLabel = '',
    this.isFinal = false,
    this.isDirect = false,
  });

  /// Exit pool name （直连 pseudo-exit uses 直连）.
  final String poolName;

  /// 自动 / 智能 / 手动 / 故障转移 / 负载均衡 / 代理链 / 直连.
  final String modeLabel;

  /// Current node name, or 直连 / 拦截 / 由内核自动选择 / 暂无成员.
  final String nodeLabel;

  /// How [nodeLabel] was determined: 内核当前选择 / 手动固定 /
  /// 预计 · 延迟最低 / 代理链末跳 … plus region · protocol.
  final String basisLabel;

  /// Which enabled policies route here (policy names, app-rule
  /// count, 默认出口）, so the user can tell which apps use it.
  final String usageLabel;

  /// This pool is route.final （未匹配流量的默认出口）.
  final bool isFinal;

  /// Direct pseudo-exit (final-direct or direct policies).
  final bool isDirect;
}

class NetworkCard extends StatefulWidget {
  const NetworkCard({
    super.key,
    required this.connected,
    this.proxyPort = 0,
    this.refreshKey = '',
    this.poolExits = const <PoolExitInfo>[],
    this.fetcher,
  });

  final bool connected;

  /// Local mixed inbound port while connected (0 = direct).
  final int proxyPort;

  /// Changes when any pool's current exit / mode / binding
  /// changes (including kernel-internal auto switches), so the
  /// card re-measures instead of showing the previous exit.
  final String refreshKey;

  /// Every exit currently in use, one row each. Empty hides the
  /// per-pool section (single-exit / legacy callers).
  final List<PoolExitInfo> poolExits;

  /// Injectable for tests; defaults to the real snapshot fetch
  /// through [proxyPort].
  final Future<NetworkSnapshot> Function()? fetcher;

  @override
  State<NetworkCard> createState() => _NetworkCardState();
}

class _NetworkCardState extends State<NetworkCard> {
  NetworkSnapshot? _snap;
  bool _loading = true;
  bool _expanded = false;
  bool _poolsExpanded = false;
  int _generation = 0;

  /// Rows shown before 展开全部； imported profiles can carry
  /// dozens of pools and the home card must stay scannable.
  static const int _poolRowCap = 6;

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

  @override
  void didUpdateWidget(NetworkCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.connected != widget.connected ||
        oldWidget.proxyPort != widget.proxyPort ||
        oldWidget.refreshKey != widget.refreshKey) {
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

  Future<void> _refresh() async {
    final int gen = ++_generation;
    setState(() => _loading = true);
    final NetworkSnapshot snap = await (widget.fetcher ??
        () => fetchNetworkSnapshot(proxyPort: widget.proxyPort))();
    if (!mounted || gen != _generation) return;
    setState(() {
      // A failed refresh keeps the last good snapshot on screen
      // (labelled by its 更新时间） instead of blanking the card;
      // only a first-load failure shows the error state.
      if (snap.exit != null || _snap?.exit == null) {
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
    final int pools = widget.poolExits.length;
    if (!widget.connected) {
      return context.pick(
        pools > 1 ? '未连接，显示直连基线；下方为连接后各池出口' : '未连接，显示直连出口（基线）',
        pools > 1
            ? 'Disconnected: direct baseline; pool exits below apply once connected'
            : 'Disconnected: direct exit (baseline)',
      );
    }
    if (pools > 1) {
      return context.pick(
        '不同应用走不同出口池 · 共 $pools 个在用出口',
        'Apps route via different pools · $pools exits in use',
      );
    }
    return context.pick('已连接，显示实际代理出口', 'Connected: actual proxy exit');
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
          // 实测出口 IP：只代表检测域名命中的那条路线。
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  widget.connected && widget.poolExits.length > 1
                      ? context.pick('实测出口 IP（检测域名所走路线）',
                          'Measured exit IP (probe route only)')
                      : context.pick('实测出口 IP', 'Measured exit IP'),
                  style: AppText.of(context).caption(
                    context.palette.textSecondary,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (freshness != null)
                Text(freshness, style: AppText.of(context).caption()),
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
              Expanded(
                child: Text(
                  exit?.ip ?? (_loading ? '检测中…' : '未检测到出口 IP'),
                  style: AppText.of(context).body().copyWith(
                        fontSize: AppType.subtitle,
                        fontWeight: FontWeight.w700,
                        fontFamily: AppFonts.mono,
                      ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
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
          if (snap?.error != null && !_loading) ...<Widget>[
            const SizedBox(height: AppSpacing.xs),
            Text(snap!.error!, style: AppText.of(context).bodySmall()),
          ],
          const SizedBox(height: AppSpacing.sm),
          _row(context, '出口地区', exit?.locationLabel),
          _row(context, '运营商', exit?.isp),
          _row(context, 'ASN', exit?.asn),
          if (widget.poolExits.isNotEmpty) ...<Widget>[
            const SizedBox(height: AppSpacing.md),
            Divider(height: 1, color: context.palette.border),
            const SizedBox(height: AppSpacing.sm),
            Text(
              context.pick(
                widget.connected ? '各池当前出口' : '连接后各池出口',
                widget.connected
                    ? 'Current exit per pool'
                    : 'Pool exits once connected',
              ),
              style: AppText.of(context)
                  .caption(context.palette.textSecondary)
                  .copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: AppSpacing.xs),
            for (final PoolExitInfo info in _visiblePools)
              _poolRow(context, info),
            if (widget.poolExits.length > _poolRowCap)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () =>
                      setState(() => _poolsExpanded = !_poolsExpanded),
                  icon: Icon(
                    _poolsExpanded ? Icons.expand_less : Icons.expand_more,
                    size: 18,
                  ),
                  label: Text(_poolsExpanded
                      ? context.pick('收起出口列表', 'Show fewer exits')
                      : context.pick('展开全部 ${widget.poolExits.length} 个出口',
                          'Show all ${widget.poolExits.length} exits')),
                ),
              ),
            Text(
              context.pick(
                '实测 IP 只代表检测域名命中的路线；每个池以当前节点为准，'
                    '自动池切换节点后这里会跟着更新。',
                'The measured IP covers only the probe route; each pool '
                    'shows its current node and follows auto switches.',
              ),
              style: AppText.of(context).caption(),
            ),
          ],
          if (_expanded) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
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

  List<PoolExitInfo> get _visiblePools => _poolsExpanded
      ? widget.poolExits
      : widget.poolExits.take(_poolRowCap).toList();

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

  Widget _poolRow(BuildContext context, PoolExitInfo info) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Container(
            width: 4,
            height: 40,
            decoration: BoxDecoration(
              color: info.isDirect
                  ? context.palette.textMuted
                  : context.palette.primarySolid
                      .withValues(alpha: info.isFinal ? 1 : 0.55),
              borderRadius: BorderRadius.circular(AppRadius.pill),
            ),
          ),
          const SizedBox(width: AppSpacing.s10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Flexible(
                      child: Text(
                        info.poolName,
                        style: AppText.of(context)
                            .body(context.palette.textPrimary)
                            .copyWith(fontWeight: FontWeight.w700),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.s6),
                    _chip(context, info.modeLabel),
                    if (info.isFinal) ...<Widget>[
                      const SizedBox(width: AppSpacing.s6),
                      Text(
                        context.pick('默认出口', 'Default'),
                        style: TextStyle(
                          color: AppColors.success,
                          fontSize: AppType.label,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: AppSpacing.xxs),
                Text(
                  info.nodeLabel,
                  style: AppText.of(context)
                      .bodySmall(context.palette.textPrimary),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                if (info.basisLabel.isNotEmpty || info.usageLabel.isNotEmpty)
                  Text(
                    <String>[
                      if (info.basisLabel.isNotEmpty) info.basisLabel,
                      if (info.usageLabel.isNotEmpty) info.usageLabel,
                    ].join(' · '),
                    style: AppText.of(context).caption(),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          ),
        ],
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
