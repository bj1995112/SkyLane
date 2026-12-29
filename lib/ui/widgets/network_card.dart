/// 首页「网络」卡片：只显示实测出口 IP + 本地网络，不再列各池出口。
///
/// 各出口池的当前节点只在「当前出口」卡的「全部路线」里列一处
/// （可点按切池、带延迟）；这里曾经再列一份只读的「各池当前
/// 出口」，两处同屏重复、层级混乱，已删除。分工固定为：
/// 当前出口卡管池与节点（选什么），网络卡管实测结果（实际
/// 从哪出）——实测 IP 只代表检测请求命中的那条路线，副标题
/// 明示，不冒充所有池的出口。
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

class NetworkCard extends StatefulWidget {
  const NetworkCard({
    super.key,
    required this.connected,
    this.proxyPort = 0,
    this.refreshKey = '',
    this.fetcher,
  });

  final bool connected;

  /// Local mixed inbound port while connected (0 = direct).
  final int proxyPort;

  /// Changes when any pool's current exit / mode / binding
  /// changes (including kernel-internal auto switches), so the
  /// card re-measures instead of showing the previous exit.
  final String refreshKey;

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
  int _generation = 0;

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
    // One honest line: the measured IP is the probe route's exit,
    // not every pool's. Per-pool exits live on the 当前出口 card.
    if (!widget.connected) {
      return context.pick(
        '未连接，显示直连出口（基线）',
        'Disconnected: direct exit (baseline)',
      );
    }
    return context.pick(
      '已连接，显示检测请求实际走的出口',
      'Connected: exit the probe request actually took',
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
                  context.pick('实测出口 IP', 'Measured exit IP'),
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
