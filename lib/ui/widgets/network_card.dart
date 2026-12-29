/// 首页「网络」卡片：出口 IP 详细 + 本地网络。
///
/// 位置：默认布局在「当前出口」之后——先看
/// 走哪个节点，再看实际出口是什么，最后才是快捷入口。卡片可
/// 在编辑模式拖拽/移除，也可从卡片库加回。
///
/// 数据全部实测（见 data/network_info.dart）：自身包被排除出
/// TUN，连接时请求改经本地混合入站发出，显示真实代理出口；
/// 未连接显示直连基线并明示。连接状态或当前出口变化时自动
/// 重测（切换后延迟复测一次，等热重载生效），右上角可手动
/// 刷新；点出口 IP 复制。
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

  /// Changes when the current exit node/mode changes, so the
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
      _snap = snap;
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
    return SectionCard(
      title: context.tr('网络'),
      subtitle: widget.connected ? '已连接，显示实际代理出口' : '未连接，显示直连出口（基线）',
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
          // 出口 IP 大字 + 复制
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
            _row(context, '时区', exit?.timezone),
            _row(context, 'IPv6 出口', snap?.ipv6Exit ?? '未检测到'),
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
