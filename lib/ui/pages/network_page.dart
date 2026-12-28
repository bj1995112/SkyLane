import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../../platform/kernel_channel.dart';
import '../widgets/common_widgets.dart';
import 'settings_page.dart';

/// 网络检测 — real local network information and probes.
///
/// Replaces the old mock exit-grouping page: everything shown here
/// comes from the OS (`dart:io` interfaces / resolver / sockets) or
/// from the live engine/profile. Nothing is simulated; a probe that
/// cannot run says why.
class NetworkPage extends StatefulWidget {
  const NetworkPage({super.key, required this.engine});

  final EngineController engine;

  @override
  State<NetworkPage> createState() => _NetworkPageState();
}

class _NetworkPageState extends State<NetworkPage> {
  EngineController get _engine => widget.engine;

  final TextEditingController _domainController =
      TextEditingController(text: 'www.example.com');

  List<NetworkInterface>? _interfaces;
  String? _interfacesError;
  bool _loadingInterfaces = false;

  bool _probing = false;
  String? _lookupResult;
  String? _tcpResult;
  String? _mixedResult;

  @override
  void initState() {
    super.initState();
    _engine.addListener(_onChanged);
    _loadInterfaces();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _engine.removeListener(_onChanged);
    _domainController.dispose();
    super.dispose();
  }

  Future<void> _loadInterfaces() async {
    if (_loadingInterfaces) return;
    setState(() => _loadingInterfaces = true);
    try {
      final List<NetworkInterface> list = await NetworkInterface.list(
        includeLoopback: true,
        includeLinkLocal: true,
      ).timeout(const Duration(seconds: 8));
      if (!mounted) return;
      setState(() {
        _interfaces = list;
        _interfacesError = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _interfacesError = '读取网卡失败：$e');
    } finally {
      if (mounted) setState(() => _loadingInterfaces = false);
    }
  }

  String get _domain {
    String value = _domainController.text.trim().toLowerCase();
    value = value
        .replaceFirst(RegExp(r'^https?://'), '')
        .split('/')
        .first
        .split(':')
        .first;
    return value;
  }

  /// DNS lookup through the system resolver (which the TUN captures
  /// while connected, so the answer reflects the tunnel path then).
  Future<void> _runLookup() async {
    final String domain = _domain;
    if (domain.isEmpty) {
      showSkySnackBar(context, '先输入要检测的域名');
      return;
    }
    setState(() {
      _probing = true;
      _lookupResult = '解析中…';
    });
    final Stopwatch watch = Stopwatch()..start();
    try {
      final List<InternetAddress> addresses =
          await InternetAddress.lookup(domain)
              .timeout(const Duration(seconds: 8));
      watch.stop();
      if (!mounted) return;
      setState(() {
        _lookupResult = addresses.isEmpty
            ? '无解析结果 · ${watch.elapsedMilliseconds} ms'
            : '${addresses.map((InternetAddress a) => a.address).join('、')}'
                ' · ${watch.elapsedMilliseconds} ms';
      });
    } catch (e) {
      watch.stop();
      if (!mounted) return;
      setState(
          () => _lookupResult = '解析失败（${watch.elapsedMilliseconds} ms）：$e');
    } finally {
      if (mounted) setState(() => _probing = false);
    }
  }

  /// TCP connect timing to `domain:443` — a reachability probe, not
  /// a through-proxy latency measurement.
  Future<void> _runTcp() async {
    final String domain = _domain;
    if (domain.isEmpty) {
      showSkySnackBar(context, '先输入要检测的域名');
      return;
    }
    setState(() {
      _probing = true;
      _tcpResult = '连接中…';
    });
    final Stopwatch watch = Stopwatch()..start();
    Socket? socket;
    try {
      socket = await Socket.connect(
        domain,
        443,
        timeout: const Duration(seconds: 6),
      );
      watch.stop();
      if (!mounted) return;
      setState(() {
        _tcpResult = 'TCP 443 可达 · 建连 ${watch.elapsedMilliseconds} ms'
            '（${socket!.remoteAddress.address}）';
      });
    } catch (e) {
      watch.stop();
      if (!mounted) return;
      setState(
        () => _tcpResult = 'TCP 443 不可达（${watch.elapsedMilliseconds} ms）：$e',
      );
    } finally {
      socket?.destroy();
      if (mounted) setState(() => _probing = false);
    }
  }

  /// Whether the local mixed inbound is actually listening.
  Future<void> _runMixedCheck() async {
    final int port = _engine.profile.mixedPort;
    if (port <= 0) {
      setState(() => _mixedResult = '混合入站已关闭（端口为 0）');
      return;
    }
    setState(() {
      _probing = true;
      _mixedResult = '检测中…';
    });
    Socket? socket;
    try {
      socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        port,
        timeout: const Duration(seconds: 3),
      );
      if (!mounted) return;
      setState(() => _mixedResult = '127.0.0.1:$port 正在监听');
    } catch (_) {
      if (!mounted) return;
      setState(
        () => _mixedResult = '127.0.0.1:$port 未监听'
            '${_engine.connected ? '（内核运行中却未监听，请到设置 → 日志中心查看）' : '（内核未连接时属正常）'}',
      );
    } finally {
      socket?.destroy();
      if (mounted) setState(() => _probing = false);
    }
  }

  String _kernelStateLabel() {
    return switch (_engine.kernelState) {
      KernelState.running => '运行中',
      KernelState.starting => '启动中',
      KernelState.stopping => '停止中',
      KernelState.error => '异常',
      KernelState.stopped => _engine.kernelAvailable ? '已停止' : '未集成',
    };
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  @override
  Widget build(BuildContext context) {
    final profile = _engine.profile;
    final insights = _engine.insights;
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.page,
        AppSpacing.page,
        AppSpacing.page,
        110,
      ),
      children: <Widget>[
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const Icon(Icons.chevron_left, size: 20),
            label: const Text(
              '返回',
              style: TextStyle(
                fontFamily: AppFonts.ui,
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
            style: TextButton.styleFrom(
              foregroundColor: AppColors.accentBlue,
              padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
            ),
          ),
        ),
        const PageHeader(
          number: '05',
          title: '网络检测',
          subtitle: '本机网卡、解析与连通性，均为真实探测结果',
        ),
        const SkyGroupTitle('当前连接'),
        SkyGroupCard(
          children: <Widget>[
            SkyRow(
              icon: Icons.vpn_lock_outlined,
              color:
                  _engine.connected ? SkyTileColors.green : SkyTileColors.slate,
              title: '内核状态',
              subtitle: _engine.kernelVersion == null
                  ? '当前构建未集成内核'
                  : 'sing-box ${_engine.kernelVersion}',
              trailing: Text(
                _kernelStateLabel(),
                style: AppText.of(context).bodySmall(
                  _engine.connected
                      ? AppColors.success
                      : context.palette.textMuted,
                ),
              ),
            ),
            SkyRow(
              icon: Icons.alt_route_outlined,
              color: SkyTileColors.teal,
              title: '当前方案',
              subtitle:
                  '${profile.name} · TUN ${profile.tunEnabled ? '开' : '关'}'
                  ' · 端口 ${profile.mixedPort > 0 ? profile.mixedPort : '关'}'
                  ' · ${_engine.nodes.length} 节点',
            ),
            SkyRow(
              icon: Icons.dns_outlined,
              color: SkyTileColors.blue,
              title: 'DNS 配置',
              subtitle: '境外 ${profile.dns.remoteServer} · '
                  '国内 ${profile.dns.directServer}',
              trailing: Text(
                'FakeIP ${profile.dns.fakeIpEnabled ? '开' : '关'}',
                style: AppText.of(context).bodySmall(
                  context.palette.textSecondary,
                ),
              ),
            ),
            SkyRow(
              icon: Icons.swap_vert_outlined,
              color: SkyTileColors.purple,
              title: '本次会话流量',
              subtitle: _engine.connected
                  ? '已连接 ${formatDuration(insights.connectedSeconds)}'
                  : '未连接时显示上次会话累计',
              trailing: Text(
                '↓ ${_formatBytes(insights.sessionDownlinkBytes)}'
                '  ↑ ${_formatBytes(insights.sessionUplinkBytes)}',
                style: AppText.of(context).mono(size: 12),
              ),
            ),
            SkyRow(
              icon: Icons.settings_input_component_outlined,
              color: SkyTileColors.orange,
              title: '混合入站监听',
              subtitle: _mixedResult ?? '点按检测 127.0.0.1 端口是否在监听',
              onTap: _probing ? null : _runMixedCheck,
            ),
          ],
        ),
        const SkyGroupTitle('域名探测'),
        SkyGroupCard(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
              child: TextField(
                controller: _domainController,
                keyboardType: TextInputType.url,
                autocorrect: false,
                style: AppText.of(context).mono(size: 14),
                decoration: skyOutlineInputDecoration(
                  context,
                  hint: '域名，如 www.example.com',
                  icon: Icons.public_outlined,
                  fill: context.palette.background,
                ),
              ),
            ),
            SkyRow(
              icon: Icons.travel_explore_outlined,
              color: SkyTileColors.teal,
              title: 'DNS 解析',
              subtitle: _lookupResult ?? '经系统解析器查询 · TUN 时走隧道',
              onTap: _probing ? null : _runLookup,
            ),
            SkyRow(
              icon: Icons.cable_outlined,
              color: SkyTileColors.blue,
              title: 'TCP 443 连通性',
              subtitle: _tcpResult ?? '直连建连耗时，不代表经代理延迟',
              onTap: _probing ? null : _runTcp,
            ),
          ],
        ),
        SkyGroupTitle(
          _loadingInterfaces ? '本机网卡（读取中…）' : '本机网卡',
        ),
        SkyGroupCard(children: _interfaceRows()),
        const SizedBox(height: AppSpacing.cardGap),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: _loadingInterfaces ? null : _loadInterfaces,
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('刷新网卡信息'),
            style: OutlinedButton.styleFrom(
              foregroundColor: context.palette.textSecondary,
              side: BorderSide(color: context.palette.borderStrong),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadius.pill),
              ),
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _interfaceRows() {
    if (_interfacesError != null) {
      return <Widget>[
        SkyRow(
          icon: Icons.error_outline,
          color: SkyTileColors.orange,
          title: '网卡信息不可用',
          subtitle: _interfacesError,
        ),
      ];
    }
    final List<NetworkInterface>? list = _interfaces;
    if (list == null) {
      return const <Widget>[
        SkyRow(
          icon: Icons.hourglass_empty,
          color: SkyTileColors.slate,
          title: '正在读取…',
        ),
      ];
    }
    if (list.isEmpty) {
      return const <Widget>[
        SkyRow(
          icon: Icons.lan_outlined,
          color: SkyTileColors.slate,
          title: '未发现网卡',
          subtitle: '系统未返回任何网络接口',
        ),
      ];
    }
    return list.map((NetworkInterface iface) {
      final String addresses = iface.addresses.isEmpty
          ? '无地址'
          : iface.addresses
              .map(
                (InternetAddress a) =>
                    '${a.address}${a.isLoopback ? '（回环）' : ''}',
              )
              .join('、');
      return SkyRow(
        icon: Icons.lan_outlined,
        color: SkyTileColors.teal,
        title: iface.name,
        subtitle: addresses,
      );
    }).toList();
  }
}
