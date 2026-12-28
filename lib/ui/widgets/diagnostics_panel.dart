/// 工具页顶部诊断区：四图标（链路追踪 / 泄漏检测 / 网络诊断 /
/// 解锁检测）+ 选中面板，形态借鉴参考截图，功能全部自写真实：
///
/// - 链路追踪：真实 DNS 解析计时 + 按实际编译规则判定
///   （复用 match_simulator）+ 出口节点直连握手计时；路径一跳
///   Android 无 traceroute API，如实标注不支持。
/// - 泄漏检测：经本地混合端口 vs 不经混合端口的出口 IP / DNS
///   解析器出口 / IPv6 出口对比；WebRTC 原生无法实测，只报
///   防泄漏开关状态。
/// - 网络诊断：现有网络检测页入口（网卡/DNS/连通性）。
/// - 解锁检测：流媒体服务 HTTP 可达性（可达 ≠ 解锁，明示）。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../../core/compiler.dart';
import '../../core/match_simulator.dart';
import '../../core/models.dart';
import '../../data/app_controller.dart';
import '../../data/net_diagnostics.dart';
import '../../data/node_probe.dart';
import 'common_widgets.dart';

enum _DiagTab { trace, leak, network, unlock }

class DiagnosticsPanel extends StatefulWidget {
  const DiagnosticsPanel({
    super.key,
    required this.engine,
    required this.controller,
    required this.onOpenNetwork,
  });

  final EngineController engine;
  final AppController controller;

  /// Opens the existing 网络检测 page （网络诊断 tab keeps that
  /// functionality instead of duplicating it).
  final VoidCallback onOpenNetwork;

  @override
  State<DiagnosticsPanel> createState() => _DiagnosticsPanelState();
}

class _TraceStep {
  const _TraceStep({
    required this.title,
    required this.detail,
    this.trailing = '',
    this.ok = true,
  });

  final String title;
  final String detail;
  final String trailing;
  final bool ok;
}

class _DiagnosticsPanelState extends State<DiagnosticsPanel> {
  _DiagTab _tab = _DiagTab.trace;

  EngineController get _engine => widget.engine;

  // -- trace state -----------------------------------------------------------
  final TextEditingController _traceController =
      TextEditingController(text: 'openai.com');
  bool _tracing = false;
  List<_TraceStep>? _traceSteps;
  String? _traceError;

  // -- leak state ------------------------------------------------------------
  bool _leakRunning = false;
  List<LeakItem>? _leakItems;
  String? _leakNote;

  // -- unlock state ----------------------------------------------------------
  bool _unlockRunning = false;
  List<(UnlockTarget, FetchResult)>? _unlockResults;

  @override
  void dispose() {
    _traceController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            for (final (_DiagTab tab, IconData icon, String label)
                in <(_DiagTab, IconData, String)>[
              (_DiagTab.trace, Icons.route_outlined, '链路追踪'),
              (_DiagTab.leak, Icons.water_drop_outlined, '泄漏检测'),
              (_DiagTab.network, Icons.monitor_heart_outlined, '网络诊断'),
              (_DiagTab.unlock, Icons.lock_open_outlined, '解锁检测'),
            ])
              Expanded(child: _tabButton(tab, icon, label)),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        Container(
          padding: const EdgeInsets.all(AppSpacing.cardPadding),
          decoration: BoxDecoration(
            color: context.palette.surface,
            borderRadius: BorderRadius.circular(AppRadius.card),
            border: Border.all(color: context.palette.border),
          ),
          child: switch (_tab) {
            _DiagTab.trace => _tracePanel(context),
            _DiagTab.leak => _leakPanel(context),
            _DiagTab.network => _networkPanel(context),
            _DiagTab.unlock => _unlockPanel(context),
          },
        ),
      ],
    );
  }

  Widget _tabButton(_DiagTab tab, IconData icon, String label) {
    final bool selected = _tab == tab;
    final SkyPalette palette = context.palette;
    return InkWell(
      onTap: () => setState(() => _tab = tab),
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: Column(
        children: <Widget>[
          Container(
            width: 62,
            height: 62,
            decoration: BoxDecoration(
              color: selected
                  ? palette.primarySolid.withValues(alpha: 0.14)
                  : palette.surface,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: selected ? palette.primarySolid : palette.border,
                width: selected ? 1.4 : 1,
              ),
            ),
            child: Icon(
              icon,
              size: 28,
              color: selected ? palette.primarySolid : palette.textMuted,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? palette.textPrimary : palette.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _panelHeader(String title, String tag) {
    return Row(
      children: <Widget>[
        Expanded(
          child: Text(
            title,
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
          ),
        ),
        Text(
          tag,
          style: TextStyle(
            fontSize: 12,
            letterSpacing: 1.2,
            color: context.palette.textMuted,
          ),
        ),
      ],
    );
  }

  // -------------------------------------------------------------------------
  // 链路追踪
  // -------------------------------------------------------------------------

  Widget _tracePanel(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _panelHeader('链路追踪', 'TRACE'),
        const SizedBox(height: AppSpacing.md),
        Row(
          children: <Widget>[
            Expanded(
              child: TextField(
                controller: _traceController,
                keyboardType: TextInputType.url,
                autocorrect: false,
                decoration: const InputDecoration(
                  hintText: '输入域名，例如 openai.com',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                onSubmitted: (_) => _runTrace(),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            FilledButton(
              onPressed: _tracing ? null : _runTrace,
              style: FilledButton.styleFrom(
                backgroundColor: context.palette.capsuleSelected,
                foregroundColor: context.palette.capsuleSelectedText,
                padding:
                    const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
              ),
              child: Text(_tracing ? '追踪中…' : '追踪'),
            ),
          ],
        ),
        if (_traceError != null) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          Text(
            _traceError!,
            style: TextStyle(color: context.palette.danger, fontSize: 13),
          ),
        ],
        if (_traceSteps != null) ...<Widget>[
          const SizedBox(height: AppSpacing.lg),
          for (int i = 0; i < _traceSteps!.length; i++)
            _timelineRow(_traceSteps![i], last: i == _traceSteps!.length - 1),
          const SizedBox(height: AppSpacing.sm),
          Text(
            '判定按 TCP 443 / TLS、连接时实际编译的 route.rules 逐条进行；'
            'DNS 为系统解析器实测（已连接时经 TUN，可能是 FakeIP）；'
            '出口握手为直连节点地址的 TCP 建连耗时，不代表经代理延迟。',
            style: AppText.of(context).caption(),
          ),
        ],
      ],
    );
  }

  Widget _timelineRow(_TraceStep step, {required bool last}) {
    final SkyPalette palette = context.palette;
    final Color dot = step.ok ? palette.success : palette.warning;
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Column(
            children: <Widget>[
              Container(
                width: 13,
                height: 13,
                margin: const EdgeInsets.only(top: 3),
                decoration: BoxDecoration(
                  color: dot,
                  shape: BoxShape.circle,
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: dot.withValues(alpha: 0.35),
                      blurRadius: 6,
                    ),
                  ],
                ),
              ),
              if (!last)
                Expanded(
                  child: Container(width: 2, color: palette.border),
                ),
            ],
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: last ? 0 : AppSpacing.lg),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          step.title,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (step.trailing.isNotEmpty)
                        Text(
                          step.trailing,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: dot,
                          ),
                        ),
                    ],
                  ),
                  if (step.detail.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 2),
                    Text(
                      step.detail,
                      style: AppText.of(context).bodySmall(),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _runTrace() async {
    if (_tracing) return;
    final SimInput? parsed = parseSimTarget(_traceController.text);
    if (parsed == null || parsed.domain == null) {
      setState(() {
        _traceError = '请输入完整域名，例如 openai.com';
        _traceSteps = null;
      });
      return;
    }
    final String domain = parsed.domain!;
    setState(() {
      _tracing = true;
      _traceError = null;
    });
    try {
      final bool connected = _engine.connected;
      final RoutingProfile profile = _engine.profile;

      // Real DNS resolution, timed.
      final TimedLookup lookup = await lookupTimed(domain);

      // Routing verdict from the actual compiled rules.
      final SimOutcome outcome = await simulateCompiledConfig(
        _engine.compiledConfigForSimulation(),
        profile,
        SimInput(
          domain: domain,
          port: parsed.port ?? 443,
          network: 'tcp',
          protocol: 'tls',
        ),
      );
      final String outboundTag = outcome.outboundTag;
      final tags = compileTags(profile, _engine.nodes);

      // Map the outbound tag back to pool / policy / node.
      ExitPool? pool;
      for (final ExitPool p in profile.pools) {
        if (tags.poolTags[p.id] == outboundTag) pool = p;
      }
      FlowPolicy? policy;
      if (pool != null) {
        for (final FlowPolicy p in profile.policies) {
          if (p.enabled && p.poolId == pool.id) {
            policy = p;
            break;
          }
        }
      }
      ProxyNode? exitNode;
      String exitHow = '';
      if (pool != null) {
        final String? kernelId = _engine.kernelSelectedNodeId(pool);
        final String? manualId = policy?.selectedNodeId ?? pool.selectedNodeId;
        final List<ProxyNode> members = _engine.poolMembers(pool);
        ProxyNode? byId(String? id) {
          if (id == null) return null;
          for (final ProxyNode n in members) {
            if (n.id == id) return n;
          }
          return null;
        }

        exitNode = byId(kernelId) ?? byId(manualId);
        if (exitNode != null) {
          exitHow = kernelId != null ? '组内选中（内核上报）' : '手动指定';
        } else if (members.isNotEmpty) {
          // No selection reported: show a member for the handshake
          // probe but label it as a sample, not the chosen exit.
          exitNode = members.first;
          exitHow = connected ? '由内核自动选择（以下为成员样本）' : '未连接（以下为成员样本）';
        }
      } else {
        final String? nodeId = tags.tagToNodeId[outboundTag];
        if (nodeId != null) {
          for (final ProxyNode n in _engine.nodes) {
            if (n.id == nodeId) exitNode = n;
          }
          exitHow = '策略直达节点';
        }
      }

      // Exit handshake timing (direct socket, labelled as such).
      HandshakeResult? handshake;
      if (exitNode != null) {
        handshake = isTcpProbeable(exitNode.protocol)
            ? await tcpHandshakeTimed(exitNode.server, exitNode.port)
            : const HandshakeResult(unsupported: true);
      } else if (outboundTag == 'direct' && lookup.firstV4 != null) {
        handshake = await tcpHandshakeTimed(
          lookup.firstV4!,
          parsed.port ?? 443,
        );
      }

      final SimRuleStep? hit = outcome.hit;
      final String classDetail = hit == null
          ? '无策略命中，落到兜底 route.final'
          : '第 ${hit.index + 1} 条规则命中'
              '${hit.detail.isEmpty ? '' : ' · ${hit.detail}'}'
              '${outcome.certain ? '' : '（更靠前有无法判定规则，为候选结果）'}';
      final String policyDetail = switch (outboundTag) {
        'direct' => '本地直连',
        'reject' => '拦截',
        'hijack-dns' => 'DNS 劫持',
        _ => policy != null
            ? '${policy.name} · 分类「${policy.flowClass.name}」'
            : '出口组：${pool?.name ?? outboundTag}',
      };
      final String exitDetail = switch (outboundTag) {
        'direct' => '直连目标 ${lookup.firstV4 ?? domain}:${parsed.port ?? 443}',
        'reject' => '连接将被拒绝，无出口',
        'hijack-dns' => 'DNS 请求由内核接管处理',
        _ => exitNode == null
            ? '出口组无可用成员'
            : '${exitNode.name} · $exitHow\n'
                '${exitNode.server}:${exitNode.port}',
      };

      if (!mounted) return;
      setState(() {
        _tracing = false;
        _traceSteps = <_TraceStep>[
          _TraceStep(
            title: '入站',
            detail: 'TUN · VpnService',
            trailing: connected ? '已连接' : '未连接',
            ok: connected,
          ),
          _TraceStep(
            title: 'DNS',
            detail: lookup.ok
                ? '$domain → ${lookup.addresses.take(3).join('、')}'
                    '${connected ? '（经 TUN 解析）' : ''}'
                : '解析失败：${lookup.error ?? '未知错误'}',
            trailing: lookup.ms != null ? '${lookup.ms} ms' : '',
            ok: lookup.ok,
          ),
          _TraceStep(
            title: '流分类',
            detail: classDetail,
            trailing: outcome.certain ? '确定' : '候选',
            ok: outcome.certain,
          ),
          _TraceStep(
            title: '流策略',
            detail: policyDetail,
            trailing: pool != null ? '出口组：${pool.name}' : '',
          ),
          _TraceStep(
            title: '出口',
            detail: exitDetail,
            trailing: handshake == null
                ? ''
                : handshake.unsupported
                    ? 'UDP 协议无 TCP 握手'
                    : handshake.ok
                        ? '直连握手 ${handshake.ms} ms'
                        : '握手失败 · ${handshake.error}',
            ok: handshake?.ok ?? outboundTag != 'reject',
          ),
          const _TraceStep(
            title: '路径',
            detail: '不支持当前平台（Android 无 traceroute 接口，无法逐跳探测）',
            ok: false,
          ),
        ];
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _tracing = false;
        _traceError = '追踪失败：$e';
      });
    }
  }

  // -------------------------------------------------------------------------
  // 泄漏检测
  // -------------------------------------------------------------------------

  Widget _leakPanel(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _panelHeader('泄漏检测', 'LEAK'),
        const SizedBox(height: AppSpacing.sm),
        Text(
          '对比经本地混合端口（内核路由决定出口）与不经混合端口两条路径的'
          '出口 IP、DNS 解析器出口与 IPv6 出口。已连接时 TUN 可能同时接管'
          '两条路径，结果按实际观测如实标注。',
          style: AppText.of(context).bodySmall(),
        ),
        const SizedBox(height: AppSpacing.md),
        SkyPrimaryButton(
          label: _leakRunning ? '检测中…' : '开始检测',
          onPressed: _leakRunning ? null : _runLeak,
        ),
        if (_leakNote != null) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          Text(_leakNote!, style: AppText.of(context).caption()),
        ],
        if (_leakItems != null) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          for (final LeakItem item in _leakItems!) _leakRow(item),
        ],
      ],
    );
  }

  Widget _leakRow(LeakItem item) {
    final SkyPalette palette = context.palette;
    final (IconData icon, Color color, String label) = switch (item.verdict) {
      LeakVerdict.ok => (Icons.check_circle_outline, palette.success, '正常'),
      LeakVerdict.warn => (Icons.warning_amber_outlined, palette.warning, '注意'),
      LeakVerdict.unknown => (Icons.help_outline, palette.textMuted, '无法判定'),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(icon, size: 20, color: color),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '${item.title} · $label',
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(item.detail, style: AppText.of(context).bodySmall()),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _runLeak() async {
    if (_leakRunning) return;
    final int mixedPort = _engine.profile.mixedPort;
    final bool connected = _engine.connected;
    setState(() {
      _leakRunning = true;
      _leakNote = connected ? null : '当前未连接，以下为本机真实出口基线；连接后再测才能判定泄漏。';
    });
    try {
      final List<FetchResult> results = await Future.wait(<Future<FetchResult>>[
        fetchText(kPublicIpUrl),
        fetchText(kPublicIpUrl, proxyPort: mixedPort),
        fetchText(kEdnsUrl),
        fetchText(kEdnsUrl, proxyPort: mixedPort),
        fetchText(kPublicIp64Url),
        fetchText(kPublicIp64Url, proxyPort: mixedPort),
      ]);
      final ({String ip, String geo})? directDns =
          parseEdnsDns(results[2].body);
      final ({String ip, String geo})? proxyDns = parseEdnsDns(results[3].body);
      if (!mounted) return;
      setState(() {
        _leakRunning = false;
        _leakItems = leakVerdicts(
          connected: connected,
          directIp: parseIpifyIp(results[0].body),
          proxyIp: parseIpifyIp(results[1].body),
          directDns: directDns?.ip,
          proxyDns: proxyDns?.ip,
          directV6: parseIpifyIp(results[4].body),
          proxyV6: parseIpifyIp(results[5].body),
          webrtcProtection: widget.controller.settings.webrtcLeakProtection,
        );
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _leakRunning = false;
        _leakNote = '检测失败：$e';
      });
    }
  }

  // -------------------------------------------------------------------------
  // 网络诊断 / 解锁检测
  // -------------------------------------------------------------------------

  Widget _networkPanel(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _panelHeader('网络诊断', 'DIAGNOSE'),
        const SizedBox(height: AppSpacing.sm),
        Text(
          '网卡接口、DNS 解析与连通性检测，沿用现有网络检测页的真实数据。',
          style: AppText.of(context).bodySmall(),
        ),
        const SizedBox(height: AppSpacing.md),
        SkyPrimaryButton(label: '打开网络检测', onPressed: widget.onOpenNetwork),
      ],
    );
  }

  Widget _unlockPanel(BuildContext context) {
    final int mixedPort = _engine.profile.mixedPort;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _panelHeader('解锁检测', 'UNLOCK'),
        const SizedBox(height: AppSpacing.sm),
        Text(
          _engine.connected
              ? '经本地混合端口（当前出口）请求各服务，只测 HTTP 可达性：'
                  '可达不等于内容解锁，地区判定以服务实际播放为准。'
              : '当前未连接，将以本机直连出口检测；连接后可测代理出口的可达性。'
                  '可达不等于内容解锁。',
          style: AppText.of(context).bodySmall(),
        ),
        const SizedBox(height: AppSpacing.md),
        SkyPrimaryButton(
          label: _unlockRunning ? '检测中…' : '开始检测',
          onPressed: _unlockRunning
              ? null
              : () => _runUnlock(_engine.connected ? mixedPort : 0),
        ),
        if (_unlockResults != null) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          for (final (UnlockTarget target, FetchResult result)
              in _unlockResults!)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.sm),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      target.name,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Text(
                    '${unlockStatusLabel(result)}'
                    '${result.ms != null ? ' · ${result.ms} ms' : ''}',
                    style: AppText.of(context).bodySmall(
                      result.ok &&
                              (result.statusCode ?? 0) >= 200 &&
                              (result.statusCode ?? 0) < 400
                          ? context.palette.success
                          : context.palette.warning,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ],
    );
  }

  Future<void> _runUnlock(int proxyPort) async {
    if (_unlockRunning) return;
    setState(() => _unlockRunning = true);
    try {
      final List<FetchResult> results = await Future.wait(
        kUnlockTargets.map(
          (UnlockTarget t) => fetchText(t.url, proxyPort: proxyPort),
        ),
      );
      if (!mounted) return;
      setState(() {
        _unlockRunning = false;
        _unlockResults = <(UnlockTarget, FetchResult)>[
          for (int i = 0; i < kUnlockTargets.length; i++)
            (kUnlockTargets[i], results[i]),
        ];
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _unlockRunning = false);
      showSkySnackBar(context, '解锁检测失败：$e');
    }
  }
}
