import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import '../../app/engine_controller.dart';
import '../../core/match_simulator.dart';
import '../../core/models.dart' show normalizeDohServerHost;
import '../../data/app_controller.dart';
import '../../data/net_diagnostics.dart';
import '../../platform/kernel_channel.dart';
import '../widgets/common_widgets.dart';
import '../widgets/diagnostics_panel.dart';
import '../widgets/log_center.dart';
import 'settings_page.dart';

/// 网络诊断 — one-tap full diagnosis over real measurements.
///
/// Audit of the previous page: it only offered manual single
/// probes （网卡列表 / 单次 DNS / 单次 TCP 443 / 混合端口监听） with
/// no verdict, no exit-IP, no latency/loss, no rule hit and no
/// leak summary — the user had to interpret raw rows themselves,
/// while trace/leak lived in separate tool panels.
///
/// Redesign: 一键全面诊断 gathers 连接状态 / 节点 / 混合入站 /
/// DNS / 规则命中（actual compiled rules) / 延迟·抖动·丢包
/// (repeated TCP handshakes) / 出口 IP / 泄漏汇总 / 重要错误 /
/// 网卡， turns them into ordered checks with 问题定位 and a
/// real fix entry per problem （连接 / 日志中心 / 设置 / 代理页
/// 提示）, and can copy a plain-text report (no credentials).
/// Everything is measured; a probe that cannot run says why.
class NetworkPage extends StatefulWidget {
  const NetworkPage({
    super.key,
    required this.engine,
    this.controller,
    this.onOpenProxy,
  });

  final EngineController engine;

  /// Optional: enables the 设置 fix entry and WebRTC leak state.
  /// Without it those entries degrade to honest hints.
  final AppController? controller;

  /// Switches to the proxy tab; the 导入节点 fix entry really
  /// navigates when set (popping this page first).
  final VoidCallback? onOpenProxy;

  @override
  State<NetworkPage> createState() => _NetworkPageState();
}

class _NetworkPageState extends State<NetworkPage> {
  EngineController get _engine => widget.engine;

  final TextEditingController _domainController =
      TextEditingController(text: 'www.example.com');

  List<NetworkInterface>? _interfaces;
  String? _interfacesError;

  bool _running = false;
  String _stage = '';
  final List<int?> _liveSamples = <int?>[];
  List<DiagCheck>? _checks;
  DateTime? _ranAt;

  @override
  void initState() {
    super.initState();
    _engine.addListener(_onChanged);
    _loadInterfaces();
  }

  Timer? _rebuildTimer;
  int? _engineSignature;

  /// Connection-state changes rebuild immediately; traffic
  /// cadence events are coalesced to one rebuild per second
  /// (the session-traffic row is the only live number here).
  void _onChanged() {
    final int signature = Object.hash(
      _engine.connected,
      _engine.kernelState,
      identityHashCode(_engine.profile),
      _engine.nodes.length,
    );
    if (signature != _engineSignature) {
      _engineSignature = signature;
      _rebuildTimer?.cancel();
      _rebuildTimer = null;
      if (mounted) setState(() {});
      return;
    }
    if (_rebuildTimer != null) return;
    _rebuildTimer = Timer(const Duration(seconds: 1), () {
      _rebuildTimer = null;
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _rebuildTimer?.cancel();
    _engine.removeListener(_onChanged);
    _domainController.dispose();
    super.dispose();
  }

  Future<void> _loadInterfaces() async {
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

  void _setStage(String stage) {
    if (mounted) setState(() => _stage = stage);
  }

  /// Full diagnosis: probes run in parallel where independent,
  /// each failure is captured as data (never thrown away), then
  /// [buildDiagnosis] turns measurements into verdicts.
  Future<void> _runDiagnosis() async {
    if (_running) return;
    final String domain = _domain.isEmpty ? 'www.example.com' : _domain;
    final bool connected = _engine.connected;
    final int mixedPort = _engine.profile.mixedPort;
    final bool chinese = !context.l10n.isEnglish;
    setState(() {
      _running = true;
      _stage = '正在检测连接与混合入站…';
      _liveSamples.clear();
    });
    try {
      // Mixed inbound listening?
      bool? mixedListening;
      if (mixedPort > 0) {
        Socket? socket;
        try {
          socket = await Socket.connect(
            InternetAddress.loopbackIPv4,
            mixedPort,
            timeout: const Duration(seconds: 3),
          );
          mixedListening = true;
        } catch (_) {
          mixedListening = false;
        } finally {
          socket?.destroy();
        }
      }

      _setStage('正在解析 DNS 并判定规则命中…');
      final TimedLookup lookup = await lookupTimed(domain);
      String? ruleOutbound;
      bool? ruleCertain;
      try {
        final SimOutcome outcome = await simulateCompiledConfig(
          _engine.compiledConfigForSimulation(),
          _engine.profile,
          SimInput(domain: domain, port: 443, network: 'tcp', protocol: 'tls'),
        );
        ruleOutbound = outcome.outboundTag;
        ruleCertain = outcome.certain;
      } catch (_) {
        ruleOutbound = null;
        ruleCertain = null;
      }

      _setStage('正在测延迟、抖动与丢包（5 次握手）…');
      final LatencyStats latency = await probeLatency(
        domain,
        443,
        onSample: (int? sample) {
          if (mounted) setState(() => _liveSamples.add(sample));
        },
      );

      _setStage('正在检测出口 IP 与泄漏…');
      // Same口径 as the tools-page leak panel: the mixed-port
      // path only exists while connected with the port open
      // (otherwise it would repeat the direct path and read as
      // a match), and each EDNS fetch mints a fresh random
      // subdomain so the two resolutions cannot share a cache.
      final bool mixedAvailable = connected && mixedPort > 0;
      // Multi-source public-IP probe per path (same chain as
      // the leak panel / home baseline): one unreachable ipify
      // host must not leave the direct baseline 未测到 forever.
      final List<Object?> fetches =
          await Future.wait<Object?>(<Future<Object?>>[
        fetchPublicIp(),
        if (mixedAvailable) fetchPublicIp(proxyPort: mixedPort),
        fetchText(kEdnsUrl),
        if (mixedAvailable) fetchText(kEdnsUrl, proxyPort: mixedPort),
        fetchPublicIp(ipv6: true),
        if (mixedAvailable) fetchPublicIp(proxyPort: mixedPort, ipv6: true),
      ]);
      final PublicIpProbe directIpProbe = fetches[0] as PublicIpProbe;
      final PublicIpProbe? proxyIpProbe =
          mixedAvailable ? fetches[1] as PublicIpProbe : null;
      final String? directIp = directIpProbe.ip;
      final String? proxyIp = proxyIpProbe?.ip;
      final ({String ip, String geo})? directDns =
          parseEdnsDns((fetches[mixedAvailable ? 2 : 1] as FetchResult).body);
      final ({String ip, String geo})? proxyDns = mixedAvailable
          ? parseEdnsDns((fetches[3] as FetchResult).body)
          : null;
      final PublicIpProbe directV6Probe =
          fetches[mixedAvailable ? 4 : 2] as PublicIpProbe;
      final PublicIpProbe? proxyV6Probe =
          mixedAvailable ? fetches[5] as PublicIpProbe : null;
      final List<LeakItem> leaks = leakVerdicts(
        connected: connected,
        mixedAvailable: mixedAvailable,
        directIp: directIp,
        proxyIp: proxyIp,
        directDns: directDns?.ip,
        proxyDns: proxyDns?.ip,
        directDnsGeo: directDns?.geo,
        proxyDnsGeo: proxyDns?.geo,
        directV6: directV6Probe.ip,
        proxyV6: proxyV6Probe?.ip,
        directIpError: directIpProbe.error,
        proxyIpError: proxyIpProbe?.error,
        directV6Error: directV6Probe.error,
        proxyV6Error: proxyV6Probe?.error,
        ipv6Mode: widget.controller?.settings.ipv6Mode ?? 'tunnel',
        webrtcProtection:
            widget.controller?.settings.webrtcLeakProtection ?? false,
        chinese: chinese,
      );

      if (_interfaces == null && _interfacesError == null) {
        await _loadInterfaces();
      }

      if (!mounted) return;
      setState(() {
        _running = false;
        _stage = '';
        _ranAt = DateTime.now();
        _checks = buildDiagnosis(
          DiagnoseInput(
            connected: connected,
            kernelAvailable: _engine.kernelAvailable,
            nodeCount: _engine.nodes.length,
            mixedListening: mixedListening,
            mixedPort: mixedPort,
            activeConnections: _engine.activeConnections,
            importantErrors: _engine.importantErrorCount,
            domain: domain,
            lookup: lookup,
            latency: latency,
            ruleOutbound: ruleOutbound,
            ruleCertain: ruleCertain,
            directIp: directIp,
            proxyIp: proxyIp,
            directIpError: directIpProbe.error,
            proxyIpError: proxyIpProbe?.error,
            leakItems: leaks,
            interfaceCount: _interfaces?.length,
          ),
        );
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _running = false;
        _stage = '';
      });
      showSkySnackBar(context, '诊断失败：$e');
    }
  }

  Future<void> _copyReport() async {
    final List<DiagCheck>? checks = _checks;
    if (checks == null) return;
    final String time = _ranAt == null
        ? ''
        : ' · ${_ranAt!.hour.toString().padLeft(2, '0')}:'
            '${_ranAt!.minute.toString().padLeft(2, '0')}';
    await Clipboard.setData(
      ClipboardData(
        text: diagnosisReport(
          checks,
          header: 'SkyLane 网络诊断$time · 方案 ${_engine.profile.name}'
              ' · ${_engine.connected ? '已连接' : '未连接'}',
        ),
      ),
    );
    if (mounted) showSkySnackBar(context, '诊断报告已复制（不含节点凭据）');
  }

  void _runFix(DiagCheck check) {
    switch (check.fix) {
      case DiagFix.connect:
        unawaited(_engine.toggleConnection());
      case DiagFix.openLogs:
        unawaited(showLogCenter(context, engine: _engine));
      case DiagFix.openSettings:
        final AppController? controller = widget.controller;
        if (controller == null) {
          showSkySnackBar(context, '请到工具页打开设置调整');
        } else {
          unawaited(
            showSettingsDrawer(
              context,
              engine: _engine,
              controller: controller,
            ),
          );
        }
      case DiagFix.importNodes:
        if (widget.onOpenProxy == null) {
          showSkySnackBar(context, '请到代理页添加订阅或手动节点');
        } else {
          Navigator.of(context).maybePop();
          widget.onOpenProxy!();
        }
      case DiagFix.none:
        break;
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
    final List<DiagCheck>? checks = _checks;
    final int okCount =
        checks?.where((DiagCheck c) => c.status == DiagStatus.ok).length ?? 0;
    final int warnCount =
        checks?.where((DiagCheck c) => c.status == DiagStatus.warn).length ?? 0;
    final int failCount =
        checks?.where((DiagCheck c) => c.status == DiagStatus.fail).length ?? 0;
    return ListView(
      // See dashboard: safe-area inset stacks under the floating
      // nav, so add it on top of pageBottom.
      padding: EdgeInsets.fromLTRB(
        AppSpacing.page,
        AppSpacing.page,
        AppSpacing.page,
        AppSpacing.pageBottom + MediaQuery.viewPaddingOf(context).bottom,
      ),
      children: <Widget>[
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const Icon(Icons.chevron_left, size: 20),
            label: Text(
              context.tr('返回'),
              style: TextStyle(
                fontFamily: AppFonts.ui,
                fontSize: AppType.bodyStrong,
                fontWeight: FontWeight.w600,
              ),
            ),
            style: TextButton.styleFrom(
              foregroundColor: AppColors.accentBlue,
              padding: const EdgeInsets.symmetric(
                  vertical: AppSpacing.xs, horizontal: AppSpacing.xxs),
            ),
          ),
        ),
        const PageHeader(
          number: '05',
          title: '网络诊断',
          subtitle: '一键全面诊断：连接、DNS、出口、延迟、规则与泄漏',
        ),
        // Verdict card: run / progress / summary / copy report.
        Container(
          padding: const EdgeInsets.all(AppSpacing.cardPadding),
          decoration: BoxDecoration(
            color: context.palette.surface,
            borderRadius: BorderRadius.circular(AppRadius.card),
            border: Border.all(color: context.palette.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              // Counts are Flexible so they wrap at narrow widths
              // / large text scales instead of overflowing the
              // row (the title already wraps via Expanded).
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(
                    child: Text(
                      checks == null
                          ? '尚未诊断'
                          : failCount > 0
                              ? '发现 $failCount 项异常'
                              : warnCount > 0
                                  ? '基本正常，$warnCount 项注意'
                                  : '全部正常',
                      style: const TextStyle(
                        fontSize: AppType.bodyLarge,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (checks != null) ...<Widget>[
                    const SizedBox(width: AppSpacing.sm),
                    Flexible(
                      child: Text(
                        '正常 $okCount · 注意 $warnCount · 异常 $failCount',
                        textAlign: TextAlign.right,
                        style: AppText.of(context).caption(),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                _running
                    ? _stage
                    : checks == null
                        ? '真实探测连接状态、DNS、出口 IP、延迟抖动丢包、'
                            '规则命中与泄漏，问题逐项定位并给修复入口。'
                        : '结果为实测数据；直连握手不代表经代理延迟，'
                            '未连接时出口为本机基线。',
                style: AppText.of(context).bodySmall(),
              ),
              if (_running) ...<Widget>[
                const SizedBox(height: AppSpacing.md),
                LinearProgressIndicator(
                  minHeight: 3,
                  value: MediaQuery.of(context).disableAnimations ? null : null,
                ),
                if (_liveSamples.isNotEmpty) ...<Widget>[
                  const SizedBox(height: AppSpacing.md),
                  _liveLatencyBars(),
                ],
              ],
              const SizedBox(height: AppSpacing.md),
              Row(
                children: <Widget>[
                  Expanded(
                    child: SkyPrimaryButton(
                      label: context.tr(_running
                          ? '诊断中…'
                          : checks == null
                              ? '一键全面诊断'
                              : '重新诊断'),
                      onPressed: _running ? null : _runDiagnosis,
                    ),
                  ),
                  if (checks != null) ...<Widget>[
                    const SizedBox(width: AppSpacing.sm),
                    OutlinedButton.icon(
                      onPressed: _running ? null : _copyReport,
                      icon: const Icon(Icons.copy_outlined, size: 18),
                      label: Text(context.tr('复制报告')),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
        const SkyGroupTitle('探测域名'),
        SkyGroupCard(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  ProbeDomainField(
                    controller: _domainController,
                    hintText: '域名，如 www.example.com',
                    style: AppText.of(context).mono(size: 14),
                    customs: widget.controller?.settings.customProbeDomains ??
                        const <String>[],
                    onChanged: (_) => setState(() {}),
                    onAddCustom: (String domain) {
                      widget.controller?.updateSettings((settings) {
                        if (!settings.customProbeDomains.contains(domain)) {
                          settings.customProbeDomains.add(domain);
                        }
                      });
                      setState(() {});
                    },
                    onDeleteCustom: (String domain) {
                      widget.controller?.updateSettings((settings) =>
                          settings.customProbeDomains.remove(domain));
                      setState(() {});
                    },
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    'DNS、规则命中与延迟丢包都针对此域名实测。',
                    style: AppText.of(context).caption(),
                  ),
                ],
              ),
            ),
          ],
        ),
        if (checks != null) ...<Widget>[
          const SkyGroupTitle('诊断结果'),
          SkyGroupCard(
            children: <Widget>[
              for (int i = 0; i < checks.length; i++)
                TweenAnimationBuilder<double>(
                  tween: Tween<double>(begin: 0, end: 1),
                  duration: MediaQuery.of(context).disableAnimations
                      ? Duration.zero
                      : Duration(
                          milliseconds: AppMotion.medium.inMilliseconds +
                              i * AppMotion.staggerStepMs),
                  curve: AppMotion.easeOut,
                  builder: (BuildContext context, double value, Widget? child) {
                    final double t = ((value * (300 + i * 90) - i * 90) / 300)
                        .clamp(0.0, 1.0);
                    return Opacity(
                      opacity: t,
                      child: Transform.translate(
                        offset: Offset(0, (1 - t) * 10),
                        child: child,
                      ),
                    );
                  },
                  child: _checkRow(checks[i]),
                ),
            ],
          ),
        ],
        const SkyGroupTitle('当前连接'),
        SkyGroupCard(
          children: <Widget>[
            SkyRow(
              icon: Icons.vpn_lock_outlined,
              color: _engine.connected
                  ? AppColors.catGreenStrong
                  : AppColors.catSlate,
              title: '内核状态',
              subtitle: _engine.kernelVersionLabel == null
                  ? '当前构建未集成内核'
                  : _engine.kernelVersionLabel!,
              trailing: Text(
                _kernelStateLabel(),
                style: AppText.of(context).bodySmall(
                  _engine.connected
                      ? context.palette.success
                      : context.palette.textMuted,
                ),
              ),
            ),
            SkyRow(
              icon: Icons.alt_route_outlined,
              color: AppColors.catTeal,
              title: '当前方案',
              subtitle:
                  '${profile.name} · TUN ${profile.tunEnabled ? '开' : '关'}'
                  ' · 端口 ${profile.mixedPort > 0 ? profile.mixedPort : '关'}'
                  ' · ${_engine.nodes.length} 节点'
                  ' · 活跃连接 ${_engine.activeConnections}',
            ),
            SkyRow(
              icon: Icons.dns_outlined,
              color: AppColors.catBlue,
              title: 'DNS 配置',
              subtitle:
                  '境外 ${normalizeDohServerHost(profile.dns.remoteServer)} · '
                  '国内 ${normalizeDohServerHost(profile.dns.directServer)}',
              trailing: Text(
                'FakeIP ${profile.dns.fakeIpEnabled ? '开' : '关'}',
                style: AppText.of(context).bodySmall(
                  context.palette.textSecondary,
                ),
              ),
              // Info only: DNS editing entry is converged to
              // 设置 → 防泄漏 → DNS 设置.
            ),
            SkyRow(
              icon: Icons.swap_vert_outlined,
              color: AppColors.catViolet,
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
          ],
        ),
        const SkyGroupTitle('本机网卡'),
        SkyGroupCard(children: _interfaceRows()),
        const SizedBox(height: AppSpacing.cardGap),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: _loadInterfaces,
            icon: const Icon(Icons.refresh, size: 18),
            label: Text(context.tr('刷新网卡信息')),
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

  /// Live latency bars while probing: one bar per handshake
  /// sample, height ∝ ms (capped), failures short red bars.
  Widget _liveLatencyBars() {
    final SkyPalette palette = context.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          '延迟采样 ${_liveSamples.length}/5'
          '${_liveSamples.whereType<int>().isEmpty ? '' : ' · 最新 ${_liveSamples.whereType<int>().last} ms'}',
          style: AppText.of(context).caption(),
        ),
        const SizedBox(height: AppSpacing.sm),
        SizedBox(
          height: 56,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: <Widget>[
              for (int i = 0; i < 5; i++) ...<Widget>[
                if (i > 0) const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: AnimatedContainer(
                    duration: MediaQuery.of(context).disableAnimations
                        ? Duration.zero
                        : AppMotion.pageSwitch,
                    curve: AppMotion.easeOut,
                    height: i >= _liveSamples.length
                        ? 6
                        : _liveSamples[i] == null
                            ? 10
                            : 12 + (_liveSamples[i]!.clamp(0, 500) / 500) * 44,
                    decoration: BoxDecoration(
                      color: i >= _liveSamples.length
                          ? palette.border
                          : _liveSamples[i] == null
                              ? palette.danger
                              : palette.primarySolid,
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(AppRadius.xxs),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _checkRow(DiagCheck check) {
    final SkyPalette palette = context.palette;
    final (IconData icon, Color color, String label) = switch (check.status) {
      DiagStatus.ok => (Icons.check_circle_outline, palette.success, '正常'),
      DiagStatus.warn => (Icons.warning_amber_outlined, palette.warning, '注意'),
      DiagStatus.fail => (Icons.error_outline, palette.danger, '异常'),
      DiagStatus.unknown => (Icons.help_outline, palette.textMuted, '未判定'),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(icon, size: 22, color: color),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '${check.title} · $label',
                  style: const TextStyle(
                    fontSize: AppType.title,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: AppSpacing.xxs),
                Text(check.detail, style: AppText.of(context).bodySmall()),
                if (check.fix != DiagFix.none && check.fixLabel != null) ...[
                  const SizedBox(height: AppSpacing.sm),
                  OutlinedButton(
                    onPressed: () => _runFix(check),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 40),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppRadius.pill),
                      ),
                    ),
                    child: Text(check.fixLabel!),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _interfaceRows() {
    if (_interfacesError != null) {
      return <Widget>[
        SkyRow(
          icon: Icons.error_outline,
          color: AppColors.catOrange,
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
          color: AppColors.catSlate,
          title: '正在读取…',
        ),
      ];
    }
    if (list.isEmpty) {
      return const <Widget>[
        SkyRow(
          icon: Icons.lan_outlined,
          color: AppColors.catSlate,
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
        color: AppColors.catTeal,
        title: iface.name,
        subtitle: addresses,
      );
    }).toList();
  }
}
