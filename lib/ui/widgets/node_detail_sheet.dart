import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import '../../core/models.dart' as core;
import '../../data/app_controller.dart';
import '../../data/app_store.dart' show NodeLatency;
import '../../data/node_view.dart' show protocolLabelOf, regionNameOf;
import '../mock_data.dart';
import 'common_widgets.dart';
import 'exit_node_tile.dart' show RegionBadge;

/// Node detail + node edit, shared by every node entrance.
///
/// Why this exists: tapping a node row *selects* the exit in every
/// list （全部 / 分组展开 / 首页池 / 策略选节点 / 搜索）, and the only
/// "edit" that existed was the local overlay （别名 / 地区 / 隐藏） in
/// the proxy page's ⋯ menu — there was no way to see a node's
/// server / port / transport / TLS, and no way to fix a manual
/// node's server or credentials. The row therefore gains a
/// dedicated ⓘ button (see NodePickerRow.onDetailTap) that opens
/// this sheet without disturbing tap-to-select, and this sheet is
/// also where editing lives:
///
/// * Manual nodes （手动添加 / 协议地址导入 / 网页代理 / 端点 — all
///   stored in [AppController.manualNodes]) can be edited for real:
///   saving goes through [AppController.addManualNode] (same id,
///   persisted), the engine's node fingerprint changes and a
///   running kernel hot-reloads, so the edit truly takes effect.
/// * Subscription nodes must NOT be edited in place: a subscription
///   update replaces that subscription's nodes wholesale, so any
///   in-place edit would silently vanish on the next update. The
///   sheet says so in plain words and offers 复制为手动节点再编辑 —
///   the copy is a manual node the user owns, the original keeps
///   following the subscription.
/// * Secrets （密码 / UUID / 私钥 / 令牌类 options) are always masked
///   here; the full subscription URL is never shown.

/// Where a node lives, which decides whether it may be edited.
enum NodeOrigin { manual, subscription, unknown }

/// One labelled line in the detail sheet. [section] is already
/// localised by the builder that produced the field.
class NodeDetailField {
  const NodeDetailField(this.section, this.label, this.value,
      {this.mono = false});

  final String section;
  final String label;
  final String value;
  final bool mono;
}

/// A node resolved against the shared store: the stored record,
/// its overlay-applied view, where it came from and its latency.
class ResolvedNodeDetail {
  const ResolvedNodeDetail({
    required this.stored,
    required this.applied,
    required this.origin,
    required this.sourceName,
    required this.latency,
    required this.hidden,
    required this.sourceEnabled,
  });

  /// The record as persisted (subscription payload / manual list).
  final core.ProxyNode stored;

  /// [stored] with the local overlay （别名 / 地区） applied — what
  /// lists display and the compiler dials.
  final core.ProxyNode applied;
  final NodeOrigin origin;

  /// Subscription name, or 手动添加 for manual nodes.
  final String sourceName;
  final NodeLatency? latency;
  final bool hidden;

  /// False when the owning subscription / 手动添加 is switched off
  /// (the node then stays out of every pool).
  final bool sourceEnabled;

  bool get isManual => origin == NodeOrigin.manual;
}

/// Resolves [node] (a list row) to its stored record, or null when
/// the store no longer holds it (deleted / synthetic row).
ResolvedNodeDetail? resolveNodeDetail(AppController controller, ExitNode node) {
  core.ProxyNode? stored;
  for (final core.ProxyNode n in controller.allNodes) {
    if (n.id == node.id) {
      stored = n;
      break;
    }
  }
  if (stored == null) return null;
  final bool isManual =
      controller.manualNodes.any((core.ProxyNode n) => n.id == node.id);
  core.Subscription? owner;
  if (!isManual) {
    for (final core.Subscription sub in controller.subscriptions) {
      if (sub.nodes.any((core.ProxyNode n) => n.id == node.id)) {
        owner = sub;
        break;
      }
    }
  }
  return ResolvedNodeDetail(
    stored: stored,
    applied: controller.applyNodeOverride(stored),
    origin: isManual
        ? NodeOrigin.manual
        : owner != null
            ? NodeOrigin.subscription
            : NodeOrigin.unknown,
    sourceName: isManual
        ? '手动添加'
        : owner?.name ?? (node.sourceName.isEmpty ? '未知来源' : node.sourceName),
    latency: controller.latencyOf(node.id),
    hidden: controller.isNodeHidden(node.id),
    sourceEnabled: isManual
        ? controller.manualEnabled
        : owner == null
            ? true
            : controller.metaOf(owner.id).enabled,
  );
}

/// Masked rendering of a secret: presence only, never any part of
/// the value (not even a suffix — screenshots get shared).
String maskedSecretLabel(String? value, {bool english = false}) {
  if (value == null || value.trim().isEmpty) {
    return english ? 'Not set' : '未设置';
  }
  return english ? '•••••••• (set, hidden)' : '••••••••（已设置，不显示）';
}

final RegExp _sensitiveOptionKey = RegExp(
  r'password|passwd|uuid|token|secret|private|preshared|credential|auth|key',
  caseSensitive: false,
);

String _fmtDateTime(DateTime at) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${at.year}-${two(at.month)}-${two(at.day)} '
      '${two(at.hour)}:${two(at.minute)}';
}

String _stringifyOption(Object? value) {
  if (value is List) return value.map((Object? e) => '$e').join(', ');
  if (value is Map) return value.keys.map((Object? e) => '$e').join(', ');
  return '$value';
}

/// Builds every detail line for [detail] in display order:
/// 基本信息 / 连接参数 / 测速与健康. Pure so tests can assert the
/// fields and the masking without pumping the sheet.
List<NodeDetailField> buildNodeDetailFields(
  ResolvedNodeDetail detail, {
  bool english = false,
}) {
  String pick(String zh, String en) => english ? en : zh;
  final core.ProxyNode node = detail.applied;
  final String basic = pick('基本信息', 'Basics');
  final String conn = pick('连接参数', 'Connection');
  final String health = pick('测速与健康', 'Latency & health');
  final List<NodeDetailField> fields = <NodeDetailField>[];
  void add(String section, String label, String value, {bool mono = false}) {
    if (value.trim().isEmpty) return;
    fields.add(NodeDetailField(section, label, value, mono: mono));
  }

  // --- 基本信息 -------------------------------------------------
  add(basic, pick('名称', 'Name'), node.name);
  if (detail.stored.name != node.name) {
    add(basic, pick('原始名称', 'Original name'), detail.stored.name);
  }
  add(
    basic,
    pick('协议', 'Protocol'),
    node.isTailscaleEndpoint ? 'Tailscale' : protocolLabelOf(node.protocol),
  );
  final String regionCode = (node.region ?? '').trim().toUpperCase();
  add(
    basic,
    pick('地区', 'Region'),
    regionCode.isEmpty
        ? pick('未知', 'Unknown')
        : '${regionNameOf(regionCode)}（$regionCode）',
  );
  add(
    basic,
    pick('来源', 'Source'),
    switch (detail.origin) {
      NodeOrigin.manual =>
        pick('手动添加（自己维护，可编辑）', 'Manual node (yours, editable)'),
      NodeOrigin.subscription =>
        '${detail.sourceName}${pick('（订阅节点）', ' (subscription)')}',
      NodeOrigin.unknown => detail.sourceName,
    },
  );
  if (node.tags.isNotEmpty) {
    add(basic, pick('标签', 'Tags'), node.tags.join(' · '));
  }

  // --- 连接参数 -------------------------------------------------
  add(conn, pick('服务器', 'Server'), node.server, mono: true);
  add(conn, pick('端口', 'Port'), '${node.port}', mono: true);
  final Set<String> shownOptions = <String>{};
  String? opt(String key) {
    shownOptions.add(key);
    final String? value = node.optionString(key);
    return (value == null || value.trim().isEmpty) ? null : value.trim();
  }

  bool optBool(String key) {
    shownOptions.add(key);
    return node.optionBool(key);
  }

  final String transport = (opt('transportType') ?? '').toLowerCase();
  add(
    conn,
    pick('传输方式', 'Transport'),
    transport.isEmpty || transport == 'none' ? 'TCP' : transport,
    mono: true,
  );
  final String? wsPath = opt('wsPath');
  final String? wsHost = opt('wsHost');
  if (wsPath != null) add(conn, 'WebSocket Path', wsPath, mono: true);
  if (wsHost != null) add(conn, 'WebSocket Host', wsHost, mono: true);
  final String? grpcService = opt('grpcServiceName');
  if (grpcService != null) {
    add(conn, 'gRPC Service', grpcService, mono: true);
  }
  final String? httpHost = opt('httpHost');
  final String? httpPath = opt('httpPath');
  if (httpHost != null) add(conn, 'HTTP Host', httpHost, mono: true);
  if (httpPath != null) add(conn, 'HTTP Path', httpPath, mono: true);
  final String? xhttpHost = opt('xhttpHost');
  final String? xhttpPath = opt('xhttpPath');
  final String? xhttpMode = opt('xhttpMode');
  if (xhttpHost != null) add(conn, 'xhttp Host', xhttpHost, mono: true);
  if (xhttpPath != null) add(conn, 'xhttp Path', xhttpPath, mono: true);
  if (xhttpMode != null) add(conn, 'xhttp Mode', xhttpMode, mono: true);

  final String security = (opt('security') ?? '').toLowerCase();
  final bool tlsOn = optBool('tls') ||
      security == 'tls' ||
      security == 'reality' ||
      node.protocol == core.ProxyProtocol.trojan ||
      node.protocol == core.ProxyProtocol.hysteria2 ||
      node.protocol == core.ProxyProtocol.hysteria ||
      node.protocol == core.ProxyProtocol.anytls ||
      node.protocol == core.ProxyProtocol.tuic;
  final String? realityKey = opt('realityPublicKey');
  final bool reality = security == 'reality' || realityKey != null;
  add(
    conn,
    'TLS',
    reality
        ? 'REALITY'
        : tlsOn
            ? pick('开启', 'On')
            : pick('关闭', 'Off'),
  );
  final String? sni = opt('sni');
  if (sni != null) add(conn, 'SNI', sni, mono: true);
  if (optBool('disableSni')) {
    add(conn, pick('发送 SNI', 'Send SNI'), pick('否（已禁用）', 'No (disabled)'));
  }
  final String? alpn = opt('alpn');
  if (alpn != null) add(conn, 'ALPN', alpn, mono: true);
  final String? fingerprint = opt('fingerprint');
  if (fingerprint != null) {
    add(conn, pick('TLS 指纹', 'TLS fingerprint'), fingerprint, mono: true);
  }
  if (optBool('insecure')) {
    add(
      conn,
      pick('证书校验', 'Certificate check'),
      pick('跳过（不校验，insecure）', 'Skipped (insecure)'),
    );
  }
  if (realityKey != null) {
    add(conn, 'REALITY Public Key',
        maskedSecretLabel(realityKey, english: english),
        mono: true);
  }
  final String? realityShortId = opt('realityShortId');
  if (realityShortId != null) {
    add(conn, 'REALITY Short ID',
        maskedSecretLabel(realityShortId, english: english),
        mono: true);
  }
  final String? flow = opt('flow');
  if (flow != null) add(conn, 'Flow', flow, mono: true);
  if (optBool('echEnabled') || opt('echConfig') != null) {
    add(conn, 'ECH', pick('开启', 'On'));
  }
  shownOptions.add('echConfig');

  if (node.method != null && node.method!.trim().isNotEmpty) {
    add(conn, pick('加密方法', 'Cipher'), node.method!, mono: true);
  }
  final int? alterId = node.optionInt('alterId');
  shownOptions.add('alterId');
  if (alterId != null && alterId != 0) {
    add(conn, 'AlterId', '$alterId', mono: true);
  }
  final String? username = opt('username');
  if (username != null) {
    add(conn, pick('用户名', 'Username'),
        maskedSecretLabel(username, english: english),
        mono: true);
  }
  if (node.password != null && node.password!.trim().isNotEmpty) {
    add(conn, pick('密码', 'Password'),
        maskedSecretLabel(node.password, english: english),
        mono: true);
  }
  if (node.uuid != null && node.uuid!.trim().isNotEmpty) {
    add(conn, 'UUID', maskedSecretLabel(node.uuid, english: english),
        mono: true);
  }
  final String? obfsType = opt('obfsType');
  if (obfsType != null) add(conn, pick('混淆', 'Obfs'), obfsType, mono: true);
  final String? obfsPassword = opt('obfsPassword');
  if (obfsPassword != null) {
    add(conn, pick('混淆密码', 'Obfs password'),
        maskedSecretLabel(obfsPassword, english: english),
        mono: true);
  }
  final String? plugin = opt('plugin');
  if (plugin != null) add(conn, pick('插件', 'Plugin'), plugin, mono: true);
  if (opt('pluginOpts') != null) {
    // Plugin options routinely embed passwords; presence only.
    add(conn, pick('插件参数', 'Plugin options'),
        maskedSecretLabel('set', english: english),
        mono: true);
  }
  final String? shadowTlsHost = opt('shadowTlsHost');
  if (shadowTlsHost != null) {
    add(conn, 'ShadowTLS Host', shadowTlsHost, mono: true);
  }
  final String? shadowTlsPassword = opt('shadowTlsPassword');
  if (shadowTlsPassword != null) {
    add(conn, 'ShadowTLS Password',
        maskedSecretLabel(shadowTlsPassword, english: english),
        mono: true);
  }
  final String? privateKey = opt('privateKey');
  if (privateKey != null) {
    add(conn, pick('私钥', 'Private key'),
        maskedSecretLabel(privateKey, english: english),
        mono: true);
  }
  final String? peerPublicKey = opt('peerPublicKey');
  if (peerPublicKey != null) {
    add(conn, pick('对端公钥', 'Peer public key'),
        maskedSecretLabel(peerPublicKey, english: english),
        mono: true);
  }
  final String? preSharedKey = opt('preSharedKey');
  if (preSharedKey != null) {
    add(conn, pick('预共享密钥', 'Pre-shared key'),
        maskedSecretLabel(preSharedKey, english: english),
        mono: true);
  }
  final Object? localAddress = node.options['localAddress'];
  shownOptions.add('localAddress');
  if (localAddress != null) {
    add(conn, pick('本地地址', 'Local address'), _stringifyOption(localAddress),
        mono: true);
  }
  final int? upMbps = node.optionInt('upMbps');
  final int? downMbps = node.optionInt('downMbps');
  shownOptions.addAll(<String>['upMbps', 'downMbps']);
  if (upMbps != null && upMbps > 0) {
    add(conn, pick('上行带宽', 'Up bandwidth'), '$upMbps Mbps', mono: true);
  }
  if (downMbps != null && downMbps > 0) {
    add(conn, pick('下行带宽', 'Down bandwidth'), '$downMbps Mbps', mono: true);
  }
  for (final String key in const <String>[
    'congestionControl',
    'udpRelayMode',
    'serverPorts',
    'packetEncoding',
    'multiplexProtocol',
    'vlessEncryption',
  ]) {
    final String? value = opt(key);
    if (value != null) add(conn, key, value, mono: true);
  }
  // Anything else the parser kept: show it (masked when the key
  // smells like a credential, header names only for header maps)
  // so no transport/TLS parameter is silently hidden.
  final List<String> rest = node.options.keys
      .where((String k) => !shownOptions.contains(k))
      .toList()
    ..sort();
  for (final String key in rest) {
    final Object? value = node.options[key];
    if (value == null || (value is String && value.trim().isEmpty)) continue;
    if (_sensitiveOptionKey.hasMatch(key) ||
        key.toLowerCase().contains('header')) {
      add(conn, key, maskedSecretLabel('set', english: english), mono: true);
    } else {
      final String text = _stringifyOption(value);
      add(conn, key, text.length > 120 ? '${text.substring(0, 120)}…' : text,
          mono: true);
    }
  }

  // --- 测速与健康 -------------------------------------------------
  final String state = node.isInfoNode && !node.forceUsable
      ? pick(
          '信息节点（订阅公告，不是可用出口）', 'Info node (subscription notice, not an exit)')
      : node.isTailscaleEndpoint
          ? pick('Tailscale 端点，当前内核不支持，已排除出出口池',
              'Tailscale endpoint, unsupported by this core')
          : node.isXhttpNode
              ? pick('xhttp 传输，当前内核不支持，已排除出出口池',
                  'xhttp transport, unsupported by this core')
              : !node.isCompilableExit
                  ? pick('参数不完整，暂时不能用（见上方缺失项）',
                      'Incomplete parameters, not usable yet')
                  : pick('可用', 'Usable');
  add(health, pick('状态', 'Status'), state);
  if (detail.hidden) {
    add(health, pick('可见性', 'Visibility'),
        pick('已隐藏（不进池与选择列表）', 'Hidden (kept out of pools)'));
  }
  if (!detail.sourceEnabled) {
    add(
      health,
      pick('来源开关', 'Source switch'),
      pick('来源已停用，节点不参与选择', 'Source is off; node is not selectable'),
    );
  }
  final NodeLatency? latency = detail.latency;
  if (latency == null || latency.checkedAt == null) {
    add(health, pick('延迟', 'Latency'), pick('未测速', 'Not tested'));
  } else {
    add(
      health,
      pick('延迟', 'Latency'),
      latency.ok
          ? '${latency.latencyMs} ms'
          : (latency.failureLabel ?? pick('未连通', 'Unreachable')),
      mono: true,
    );
    add(health, pick('测速时间', 'Tested at'), _fmtDateTime(latency.checkedAt!),
        mono: true);
    add(
      health,
      pick('测速方式', 'Test method'),
      latency.source == 'urltest'
          ? pick('经代理 urltest', 'Through-proxy urltest')
          : pick('TCP 建连', 'TCP connect'),
    );
    if (latency.averageMs != null) {
      add(health, pick('平均延迟', 'Average'), '${latency.averageMs} ms',
          mono: true);
    }
    if (latency.minMs != null) {
      add(health, pick('最好延迟', 'Best'), '${latency.minMs} ms', mono: true);
    }
    if (latency.jitterMs != null && latency.sampleCount >= 2) {
      add(health, pick('抖动', 'Jitter'), '${latency.jitterMs} ms', mono: true);
    }
    final double? failureRate = latency.failureRate;
    if (failureRate != null && latency.history.length >= 2) {
      add(health, pick('近期失败率', 'Recent failure rate'),
          '${(failureRate * 100).round()}%',
          mono: true);
    }
    final int? smartScore = latency.smartScore;
    if (smartScore != null) {
      add(health, pick('健康评分', 'Health score'), '$smartScore / 100',
          mono: true);
    }
  }
  return fields;
}

/// Editable form values for one manual node. Protocol is shown
/// read-only in the form (changing it would invalidate every
/// credential); everything else mirrors the detail fields, and
/// options the form does not cover are preserved untouched.
class NodeEditDraft {
  const NodeEditDraft({
    required this.name,
    required this.server,
    required this.portText,
    required this.region,
    this.method = '',
    this.username = '',
    this.password = '',
    this.uuid = '',
    this.sni = '',
    this.transportType = '',
    this.wsPath = '',
    this.wsHost = '',
    this.grpcServiceName = '',
    this.flow = '',
    this.insecure = false,
  });

  final String name;
  final String server;
  final String portText;
  final String region;
  final String method;
  final String username;
  final String password;
  final String uuid;
  final String sni;
  final String transportType;
  final String wsPath;
  final String wsHost;
  final String grpcServiceName;
  final String flow;
  final bool insecure;

  factory NodeEditDraft.of(core.ProxyNode node) => NodeEditDraft(
        name: node.name,
        server: node.server,
        portText: '${node.port}',
        region: (node.region ?? '').toUpperCase(),
        method: node.method ?? '',
        username: node.optionString('username') ?? '',
        password: node.password ?? '',
        uuid: node.uuid ?? '',
        sni: node.optionString('sni') ?? '',
        transportType: (node.optionString('transportType') ?? '').toLowerCase(),
        wsPath: node.optionString('wsPath') ?? '',
        wsHost: node.optionString('wsHost') ?? '',
        grpcServiceName: node.optionString('grpcServiceName') ?? '',
        flow: node.optionString('flow') ?? '',
        insecure: node.optionBool('insecure'),
      );
}

final RegExp _uuidPattern = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-'
  r'[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
);

/// Plain-words validation for the edit form; null = saveable.
/// Mirrors the compiler's completeness bar ([core.ProxyNode
/// .isCompilableExit]) so a saved node is never a dead exit.
String? validateNodeEdit(
  core.ProxyProtocol protocol,
  NodeEditDraft draft, {
  bool english = false,
}) {
  String pick(String zh, String en) => english ? en : zh;
  if (draft.name.trim().isEmpty) {
    return pick('名称不能为空', 'Name must not be empty');
  }
  if (draft.server.trim().isEmpty) {
    return pick('服务器不能为空', 'Server must not be empty');
  }
  final int? port = int.tryParse(draft.portText.trim());
  if (port == null || port < 1 || port > 65535) {
    return pick('端口要填 1–65535 的数字', 'Port must be a number from 1 to 65535');
  }
  final String region = draft.region.trim();
  if (region.isNotEmpty && !RegExp(r'^[A-Za-z]{2}$').hasMatch(region)) {
    return pick('地区代码填两个字母（如 HK / JP），或留空',
        'Region is two letters (e.g. HK / JP), or leave it empty');
  }
  bool blank(String v) => v.trim().isEmpty;
  switch (protocol) {
    case core.ProxyProtocol.shadowsocks:
      if (blank(draft.method)) {
        return pick('Shadowsocks 要填加密方法（如 aes-256-gcm）',
            'Shadowsocks needs a cipher (e.g. aes-256-gcm)');
      }
      if (blank(draft.password)) {
        return pick('Shadowsocks 要填密码', 'Shadowsocks needs a password');
      }
    case core.ProxyProtocol.vmess:
    case core.ProxyProtocol.vless:
      if (!_uuidPattern.hasMatch(draft.uuid.trim())) {
        return pick(
            'UUID 格式不对，要填完整的 UUID', 'UUID is malformed; paste the full UUID');
      }
    case core.ProxyProtocol.trojan:
    case core.ProxyProtocol.hysteria2:
    case core.ProxyProtocol.hysteria:
    case core.ProxyProtocol.anytls:
      if (blank(draft.password)) {
        return pick('这个协议要填密码', 'This protocol needs a password');
      }
    case core.ProxyProtocol.tuic:
      if (!_uuidPattern.hasMatch(draft.uuid.trim())) {
        return pick('TUIC 要填完整的 UUID', 'TUIC needs the full UUID');
      }
      if (blank(draft.password)) {
        return pick('TUIC 还要填密码', 'TUIC also needs a password');
      }
    case core.ProxyProtocol.wireguard:
    case core.ProxyProtocol.socks:
    case core.ProxyProtocol.http:
    case core.ProxyProtocol.unknown:
      break;
  }
  return null;
}

Object? _cloneOptionValue(Object? value) {
  if (value is Map) {
    return value.map((Object? k, Object? v) =>
        MapEntry<String, dynamic>(k.toString(), _cloneOptionValue(v)));
  }
  if (value is List) {
    return value.map(_cloneOptionValue).toList();
  }
  return value;
}

Map<String, dynamic> _cloneOptions(Map<String, dynamic> options) =>
    options.map((String k, dynamic v) =>
        MapEntry<String, dynamic>(k, _cloneOptionValue(v)));

/// The manual node that replaces [original] after an edit: same
/// id (pool pins / favorites / latency history keep pointing at
/// it), no subscription owner, uncovered options preserved.
core.ProxyNode buildEditedManualNode(
    core.ProxyNode original, NodeEditDraft draft) {
  final Map<String, dynamic> options = _cloneOptions(original.options);
  void setOption(String key, String value) {
    if (value.trim().isEmpty) {
      options.remove(key);
    } else {
      options[key] = value.trim();
    }
  }

  setOption('username', draft.username);
  setOption('sni', draft.sni);
  final String transport = draft.transportType.trim().toLowerCase();
  if (transport.isEmpty || transport == 'tcp' || transport == 'none') {
    options.remove('transportType');
  } else {
    options['transportType'] = transport;
  }
  setOption('wsPath', draft.wsPath);
  setOption('wsHost', draft.wsHost);
  setOption('grpcServiceName', draft.grpcServiceName);
  setOption('flow', draft.flow);
  if (draft.insecure) {
    options['insecure'] = true;
  } else {
    options.remove('insecure');
  }
  String? orNull(String v) => v.trim().isEmpty ? null : v.trim();
  return core.ProxyNode(
    id: original.id,
    name: draft.name.trim(),
    protocol: original.protocol,
    server: draft.server.trim(),
    port: int.parse(draft.portText.trim()),
    password: orNull(draft.password),
    uuid: orNull(draft.uuid),
    method: orNull(draft.method),
    region: orNull(draft.region.toUpperCase()),
    tags: List<String>.of(original.tags),
    options: options,
  );
}

/// Copies [stored] into the manual list as a node the user owns
/// (new id, 副本 name suffix, no subscription owner) and returns
/// the copy. The subscription original is untouched and keeps
/// following updates.
core.ProxyNode copyNodeAsManual(
    AppController controller, core.ProxyNode stored) {
  final Set<String> usedIds = <String>{
    for (final core.ProxyNode n in controller.allNodes) n.id,
  };
  String id = '${stored.id}-manual-copy';
  int idSuffix = 2;
  while (!usedIds.add(id)) {
    id = '${stored.id}-manual-copy-${idSuffix++}';
  }
  final Set<String> usedNames = <String>{
    for (final core.ProxyNode n in controller.manualNodes) n.name,
  };
  String name = '${stored.name} 副本';
  int nameSuffix = 2;
  while (!usedNames.add(name)) {
    name = '${stored.name} 副本 ${nameSuffix++}';
  }
  final core.ProxyNode copy = core.ProxyNode(
    id: id,
    name: name,
    protocol: stored.protocol,
    server: stored.server,
    port: stored.port,
    password: stored.password,
    uuid: stored.uuid,
    method: stored.method,
    region: stored.region,
    tags: List<String>.of(stored.tags),
    options: _cloneOptions(stored.options),
  );
  controller.addManualNode(copy);
  return copy;
}

/// Opens the detail sheet for [node]. [onConfigChanged] lets the
/// caller nudge the engine after an edit/copy (the controller
/// notify already triggers the engine's fingerprint reload; this
/// is belt-and-braces for callers that already do it elsewhere).
Future<void> showNodeDetailSheet(
  BuildContext context, {
  required AppController controller,
  required ExitNode node,
  VoidCallback? onConfigChanged,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (BuildContext sheetContext) => _NodeDetailSheet(
      controller: controller,
      node: node,
      onConfigChanged: onConfigChanged,
    ),
  );
}

/// Opens the editor for the node [nodeId]. Manual nodes get the
/// real form; subscription nodes are stopped with a plain-words
/// explanation and the copy-as-manual path (never a fake edit
/// that the next subscription update would wipe). Returns true
/// when a manual node was saved (edited or copied-then-edited).
Future<bool> showNodeEditSheet(
  BuildContext context, {
  required AppController controller,
  required ExitNode node,
  VoidCallback? onConfigChanged,
}) async {
  final ResolvedNodeDetail? detail = resolveNodeDetail(controller, node);
  if (detail == null) {
    showSkySnackBar(
      context,
      context.pick('节点数据不存在，无法编辑', 'Node data is gone; cannot edit'),
    );
    return false;
  }
  if (!detail.isManual) {
    final bool? copy = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) => _SubscriptionEditBlockedSheet(
        detail: detail,
      ),
    );
    if (copy != true || !context.mounted) return false;
    final core.ProxyNode copied = copyNodeAsManual(controller, detail.stored);
    onConfigChanged?.call();
    showSkySnackBar(
      context,
      context.pick('已复制为手动节点「${copied.name}」，改这个副本不会被订阅更新冲掉',
          'Copied as manual node "${copied.name}"; subscription updates will not overwrite it'),
    );
    if (!context.mounted) return true;
    return _showManualEditForm(
      context,
      controller: controller,
      stored: copied,
      onConfigChanged: onConfigChanged,
    );
  }
  return _showManualEditForm(
    context,
    controller: controller,
    stored: detail.stored,
    onConfigChanged: onConfigChanged,
  );
}

Future<bool> _showManualEditForm(
  BuildContext context, {
  required AppController controller,
  required core.ProxyNode stored,
  VoidCallback? onConfigChanged,
}) async {
  final bool? saved = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    builder: (BuildContext sheetContext) => _NodeEditSheet(
      controller: controller,
      stored: stored,
      onConfigChanged: onConfigChanged,
    ),
  );
  return saved ?? false;
}

class _SheetFrame extends StatelessWidget {
  const _SheetFrame({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final double bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.88,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.cardPadding,
              AppSpacing.s10,
              AppSpacing.cardPadding,
              AppSpacing.xl,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Center(
                  child: Container(
                    width: 44,
                    height: 5,
                    decoration: BoxDecoration(
                      color: context.palette.borderStrong,
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),
                child,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _NodeDetailSheet extends StatefulWidget {
  const _NodeDetailSheet({
    required this.controller,
    required this.node,
    this.onConfigChanged,
  });

  final AppController controller;
  final ExitNode node;
  final VoidCallback? onConfigChanged;

  @override
  State<_NodeDetailSheet> createState() => _NodeDetailSheetState();
}

class _NodeDetailSheetState extends State<_NodeDetailSheet> {
  late ExitNode _node = widget.node;

  Future<void> _edit() async {
    // The edit button only shows for manual nodes (the copy flow
    // switches _node to the copy first), so the id never changes
    // here; just re-read fresh values after the form closes.
    await showNodeEditSheet(
      context,
      controller: widget.controller,
      node: _node,
      onConfigChanged: widget.onConfigChanged,
    );
    if (mounted) setState(() {});
  }

  Future<void> _copyAsManual(ResolvedNodeDetail detail) async {
    final core.ProxyNode copied =
        copyNodeAsManual(widget.controller, detail.stored);
    widget.onConfigChanged?.call();
    showSkySnackBar(
      context,
      context.pick('已复制为手动节点「${copied.name}」，下面直接改这个副本',
          'Copied as manual node "${copied.name}"; edit the copy below'),
    );
    setState(() {
      _node = ExitNode(
        id: copied.id,
        name: copied.name,
        regionCode: _node.regionCode,
        regionName: _node.regionName,
        city: _node.city,
        protocol: _node.protocol,
        latencyMs: 0,
        jitterMs: 0,
        lossPercent: 0,
        score: 0,
        loadPercent: 0,
        uptimePercent: 0,
        downloadMbps: 0,
        uploadMbps: 0,
        exitIp: copied.server,
        sourceName: '手动添加',
        tags: copied.tags,
        latencyLabel: '未测速',
      );
    });
    await _edit();
  }

  @override
  Widget build(BuildContext context) {
    final ResolvedNodeDetail? detail =
        resolveNodeDetail(widget.controller, _node);
    return _SheetFrame(
      child:
          detail == null ? _missingBody(context) : _detailBody(context, detail),
    );
  }

  Widget _missingBody(BuildContext context) {
    return Column(
      key: const ValueKey<String>('node-detail-sheet'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          context.pick('节点详情', 'Node details'),
          style: AppText.of(context)
              .pageTitle()
              .copyWith(fontSize: AppType.metricLarge),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          context.pick(
            '「${_node.name}」的数据已经不在本地了（可能刚被删除或订阅已更新），'
                '这里只能看到列表里的概要。回列表刷新后再点行尾的 ⓘ 查看。',
            '"${_node.name}" is no longer stored locally (deleted, or the '
                'subscription just updated). Only the list summary is left.',
          ),
          style: AppText.of(context).bodySmall(),
        ),
        const SizedBox(height: AppSpacing.md),
        _fieldRow(context, context.pick('协议', 'Protocol'), _node.protocol),
        _fieldRow(context, context.pick('地区', 'Region'),
            '${_node.regionName}（${_node.regionCode}）'),
        _fieldRow(context, context.pick('来源', 'Source'), _node.sourceName),
        _fieldRow(context, context.pick('延迟', 'Latency'), _node.latencyLabel),
        const SizedBox(height: AppSpacing.lg),
        _closeButton(context),
      ],
    );
  }

  Widget _detailBody(BuildContext context, ResolvedNodeDetail detail) {
    final bool english = context.l10n.isEnglish;
    final List<NodeDetailField> fields =
        buildNodeDetailFields(detail, english: english);
    final List<String> sections = <String>[];
    for (final NodeDetailField f in fields) {
      if (!sections.contains(f.section)) sections.add(f.section);
    }
    return Column(
      key: const ValueKey<String>('node-detail-sheet'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            RegionBadge(code: _node.regionCode),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    context.pick('节点详情', 'Node details'),
                    style: AppText.of(context)
                        .pageTitle()
                        .copyWith(fontSize: AppType.metricLarge),
                  ),
                  const SizedBox(height: AppSpacing.xxs),
                  Text(
                    detail.applied.name,
                    style: AppText.of(context).body().copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                  Text(
                    '${_node.protocol} · ${detail.sourceName}',
                    style: AppText.of(context).bodySmall(),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          context.pick(
            '点节点行是选它做出口；详情在行尾的 ⓘ 里看。'
                '密码、UUID 等敏感信息只打码显示，不会明文出现。',
            'Tapping a row selects the exit; details live behind the ⓘ '
                'at the end of the row. Secrets are always masked.',
          ),
          style: AppText.of(context).caption(),
        ),
        for (final String section in sections) ...<Widget>[
          const SizedBox(height: AppSpacing.lg),
          Text(
            section,
            style: AppText.of(context).sectionTitle().copyWith(
                  fontSize: AppType.title,
                  fontWeight: FontWeight.w700,
                ),
          ),
          const SizedBox(height: AppSpacing.xs),
          for (final NodeDetailField f
              in fields.where((NodeDetailField f) => f.section == section))
            _fieldRow(context, f.label, f.value, mono: f.mono),
        ],
        const SizedBox(height: AppSpacing.lg),
        if (detail.isManual) ...<Widget>[
          Text(
            context.pick(
              '这是手动节点，编辑对它有用：改服务器、端口、密码等保存后立即生效'
                  '（连接中会自动重载），也不会被任何订阅更新冲掉。',
              'This is a manual node, so editing works: changes apply '
                  'immediately (hot-reload while connected) and no '
                  'subscription update can overwrite them.',
            ),
            style: AppText.of(context).bodySmall(),
          ),
          const SizedBox(height: AppSpacing.md),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              key: const ValueKey<String>('node-detail-edit'),
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 48),
              ),
              onPressed: _edit,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const Icon(Icons.edit_outlined, size: 18),
                  const SizedBox(width: AppSpacing.sm),
                  Flexible(
                    child: Text(
                      context.pick('编辑节点', 'Edit node'),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ] else ...<Widget>[
          Text(
            context.pick(
              '这是订阅节点，不能直接改：订阅一更新，节点会被整批换掉，'
                  '直接改的内容会消失。所以这里不提供假编辑——'
                  '想改就先复制为手动节点，改副本，副本归你维护、不会被冲掉；'
                  '原节点继续跟订阅更新。只想改显示名/地区/隐藏，'
                  '用代理页 ⋯ 菜单里的「本地覆盖」，那个不会被更新冲掉。',
              'This is a subscription node and cannot be edited directly: '
                  'the next subscription update replaces its nodes wholesale, '
                  'so edits would vanish. Copy it as a manual node and edit '
                  'the copy instead; the original keeps following the '
                  'subscription. For display name / region / hiding only, '
                  'use Local override in the ⋯ menu on the Proxy tab.',
            ),
            style: AppText.of(context).bodySmall(),
          ),
          const SizedBox(height: AppSpacing.md),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              key: const ValueKey<String>('node-detail-copy-manual'),
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 48),
              ),
              onPressed: () => _copyAsManual(detail),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const Icon(Icons.copy_outlined, size: 18),
                  const SizedBox(width: AppSpacing.sm),
                  Flexible(
                    child: Text(
                      context.pick('复制为手动节点再编辑', 'Copy as manual node to edit'),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: AppSpacing.sm),
        _closeButton(context),
      ],
    );
  }

  Widget _fieldRow(BuildContext context, String label, String value,
      {bool mono = false}) {
    // Label over value, both wrap in full: narrow screens and 2x
    // text must never squeeze the server / SNI into an ellipsis.
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(label, style: AppText.of(context).caption()),
          const SizedBox(height: AppSpacing.xxs),
          SelectableText(
            value,
            style: mono
                ? AppText.of(context).mono(
                    size: 13,
                    color: context.palette.textPrimary,
                    weight: FontWeight.w600,
                  )
                : AppText.of(context).body(),
          ),
        ],
      ),
    );
  }

  Widget _closeButton(BuildContext context) {
    return Center(
      child: TextButton(
        key: const ValueKey<String>('node-detail-close'),
        style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
        onPressed: () => Navigator.of(context).pop(),
        child: Text(
          context.tr('关闭'),
          style: AppText.of(context).body(context.palette.textSecondary),
        ),
      ),
    );
  }
}

class _SubscriptionEditBlockedSheet extends StatelessWidget {
  const _SubscriptionEditBlockedSheet({required this.detail});

  final ResolvedNodeDetail detail;

  @override
  Widget build(BuildContext context) {
    return _SheetFrame(
      child: Column(
        key: const ValueKey<String>('node-edit-blocked-sheet'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            context.pick('订阅节点不能直接编辑', 'Subscription nodes are read-only'),
            style: AppText.of(context)
                .pageTitle()
                .copyWith(fontSize: AppType.metricLarge),
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            context.pick(
              '「${detail.applied.name}」来自订阅「${detail.sourceName}」。'
                  '订阅更新时会整批换掉它的节点，直接改服务器/端口/密码，'
                  '下次更新就没了，所以这里拦下不让改。\n\n'
                  '想改：复制为手动节点再编辑，副本归你维护、不会被冲掉，'
                  '原节点继续跟订阅更新。只想改显示名、地区或隐藏它，'
                  '用「本地覆盖」（代理页节点 ⋯ 菜单里），那个更新不会冲掉。',
              '"${detail.applied.name}" comes from the subscription '
                  '"${detail.sourceName}". Updates replace its nodes '
                  'wholesale, so direct edits would vanish. Copy it as a '
                  'manual node and edit the copy instead. For display '
                  'name / region / hiding, use Local override.',
            ),
            style: AppText.of(context).bodySmall(),
          ),
          const SizedBox(height: AppSpacing.lg),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              key: const ValueKey<String>('node-edit-blocked-copy'),
              style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
              onPressed: () => Navigator.of(context).pop(true),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const Icon(Icons.copy_outlined, size: 18),
                  const SizedBox(width: AppSpacing.sm),
                  Flexible(
                    child: Text(
                      context.pick('复制为手动节点再编辑', 'Copy as manual node to edit'),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Center(
            child: TextButton(
              style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(
                context.tr('取消'),
                style: AppText.of(context).body(context.palette.textSecondary),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _NodeEditSheet extends StatefulWidget {
  const _NodeEditSheet({
    required this.controller,
    required this.stored,
    this.onConfigChanged,
  });

  final AppController controller;
  final core.ProxyNode stored;
  final VoidCallback? onConfigChanged;

  @override
  State<_NodeEditSheet> createState() => _NodeEditSheetState();
}

class _NodeEditSheetState extends State<_NodeEditSheet> {
  late final NodeEditDraft _initial = NodeEditDraft.of(widget.stored);
  late final TextEditingController _name =
      TextEditingController(text: _initial.name);
  late final TextEditingController _server =
      TextEditingController(text: _initial.server);
  late final TextEditingController _port =
      TextEditingController(text: _initial.portText);
  late final TextEditingController _region =
      TextEditingController(text: _initial.region);
  late final TextEditingController _method =
      TextEditingController(text: _initial.method);
  late final TextEditingController _username =
      TextEditingController(text: _initial.username);
  late final TextEditingController _password =
      TextEditingController(text: _initial.password);
  late final TextEditingController _uuid =
      TextEditingController(text: _initial.uuid);
  late final TextEditingController _sni =
      TextEditingController(text: _initial.sni);
  late final TextEditingController _wsPath =
      TextEditingController(text: _initial.wsPath);
  late final TextEditingController _wsHost =
      TextEditingController(text: _initial.wsHost);
  late final TextEditingController _grpcService =
      TextEditingController(text: _initial.grpcServiceName);
  late final TextEditingController _flow =
      TextEditingController(text: _initial.flow);
  late String _transport = _initial.transportType;
  late bool _insecure = _initial.insecure;
  bool _showSecrets = false;
  String? _error;

  core.ProxyProtocol get _protocol => widget.stored.protocol;

  bool get _needsPassword => switch (_protocol) {
        core.ProxyProtocol.shadowsocks ||
        core.ProxyProtocol.trojan ||
        core.ProxyProtocol.hysteria2 ||
        core.ProxyProtocol.hysteria ||
        core.ProxyProtocol.anytls ||
        core.ProxyProtocol.tuic ||
        core.ProxyProtocol.socks ||
        core.ProxyProtocol.http =>
          true,
        _ => false,
      };

  bool get _needsUuid => switch (_protocol) {
        core.ProxyProtocol.vmess ||
        core.ProxyProtocol.vless ||
        core.ProxyProtocol.tuic =>
          true,
        _ => false,
      };

  bool get _transportEditable => switch (_protocol) {
        core.ProxyProtocol.vmess ||
        core.ProxyProtocol.vless ||
        core.ProxyProtocol.trojan =>
          true,
        _ => _initial.transportType.isNotEmpty,
      };

  bool get _tlsEditable => switch (_protocol) {
        core.ProxyProtocol.vmess ||
        core.ProxyProtocol.vless ||
        core.ProxyProtocol.trojan ||
        core.ProxyProtocol.hysteria2 ||
        core.ProxyProtocol.hysteria ||
        core.ProxyProtocol.anytls ||
        core.ProxyProtocol.tuic =>
          true,
        _ => _initial.sni.isNotEmpty || _initial.insecure,
      };

  @override
  void dispose() {
    for (final TextEditingController c in <TextEditingController>[
      _name,
      _server,
      _port,
      _region,
      _method,
      _username,
      _password,
      _uuid,
      _sni,
      _wsPath,
      _wsHost,
      _grpcService,
      _flow,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  NodeEditDraft _draft() => NodeEditDraft(
        name: _name.text,
        server: _server.text,
        portText: _port.text,
        region: _region.text,
        method: _method.text,
        username: _username.text,
        password: _password.text,
        uuid: _uuid.text,
        sni: _sni.text,
        transportType: _transport,
        wsPath: _wsPath.text,
        wsHost: _wsHost.text,
        grpcServiceName: _grpcService.text,
        flow: _flow.text,
        insecure: _insecure,
      );

  void _save() {
    final NodeEditDraft draft = _draft();
    final String? error = validateNodeEdit(
      _protocol,
      draft,
      english: context.l10n.isEnglish,
    );
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    final core.ProxyNode edited = buildEditedManualNode(widget.stored, draft);
    // Same id replaces in place and persists; the engine sees the
    // node fingerprint change and hot-reloads when connected.
    widget.controller.addManualNode(edited);
    // A local alias would keep masking the name just edited; drop
    // only the alias, keep region/hidden/force-usable overrides.
    final core.NodeOverride? override =
        widget.controller.nodeOverrideOf(edited.id);
    if (override != null &&
        override.alias != null &&
        override.alias!.trim().isNotEmpty) {
      widget.controller.setNodeOverride(
        edited.id,
        core.NodeOverride(
          region: override.region,
          forceUsable: override.forceUsable,
          hidden: override.hidden,
        ),
      );
    }
    widget.onConfigChanged?.call();
    showSkySnackBar(
      context,
      context.pick('已保存「${edited.name}」，连接中会自动重载生效',
          'Saved "${edited.name}"; it applies immediately (hot-reload while connected)'),
    );
    Navigator.of(context).pop(true);
  }

  Widget _field(
    String key,
    TextEditingController controller,
    String label, {
    String? hint,
    IconData? icon,
    TextInputType? keyboardType,
    bool obscure = false,
    List<TextInputFormatter>? formatters,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: TextField(
        key: ValueKey<String>(key),
        controller: controller,
        keyboardType: keyboardType,
        obscureText: obscure && !_showSecrets,
        inputFormatters: formatters,
        style: AppText.of(context).body(),
        decoration: skyInputDecoration(
          context,
          label: label,
          hint: hint,
          icon: icon,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final core.NodeOverride? override =
        widget.controller.nodeOverrideOf(widget.stored.id);
    final bool hasAlias =
        override?.alias != null && override!.alias!.trim().isNotEmpty;
    return _SheetFrame(
      child: Column(
        key: const ValueKey<String>('node-edit-sheet'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            context.pick('编辑节点', 'Edit node'),
            style: AppText.of(context)
                .pageTitle()
                .copyWith(fontSize: AppType.metricLarge),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            context.pick(
              '手动节点改完保存立即生效（连接中自动重载），不会被订阅更新冲掉。'
                  '协议不能直接改（改协议等于换一种节点，凭据全对不上），'
                  '要换协议请重新添加一个节点。',
              'Manual node edits apply on save (hot-reload while '
                  'connected) and survive subscription updates. The '
                  'protocol itself cannot change here; add a new node '
                  'for a different protocol.',
            ),
            style: AppText.of(context).bodySmall(),
          ),
          if (hasAlias) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Text(
              context.pick(
                '提醒：这个节点有本地别名「${override.alias}」，保存后会清掉别名，'
                    '列表里显示你在这里填的名称。',
                'Note: this node has a local alias "${override.alias}"; '
                    'saving clears it so the name below is what lists show.',
              ),
              style: AppText.of(context)
                  .bodySmall()
                  .copyWith(color: context.palette.warning),
            ),
          ],
          const SizedBox(height: AppSpacing.lg),
          _field('node-edit-name', _name, context.pick('名称 *', 'Name *'),
              icon: Icons.label_outline),
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: InputDecorator(
              key: const ValueKey<String>('node-edit-protocol'),
              decoration: skyInputDecoration(
                context,
                label: context.pick('协议（不可改）', 'Protocol (fixed)'),
                icon: Icons.lock_outline,
              ),
              child: Text(
                protocolLabelOf(_protocol),
                style: AppText.of(context).body(),
              ),
            ),
          ),
          _field('node-edit-server', _server, context.pick('服务器 *', 'Server *'),
              hint: context.pick('域名或 IP', 'Domain or IP'),
              icon: Icons.dns_outlined,
              keyboardType: TextInputType.url),
          _field(
            'node-edit-port',
            _port,
            context.pick('端口 *', 'Port *'),
            hint: '1–65535',
            icon: Icons.numbers_outlined,
            keyboardType: TextInputType.number,
            formatters: <TextInputFormatter>[
              FilteringTextInputFormatter.digitsOnly,
            ],
          ),
          _field(
              'node-edit-region', _region, context.pick('地区代码', 'Region code'),
              hint: context.pick('如 HK / JP，留空为未知', 'e.g. HK / JP, or empty'),
              icon: Icons.public_outlined),
          if (_protocol == core.ProxyProtocol.shadowsocks)
            _field(
                'node-edit-method', _method, context.pick('加密方法 *', 'Cipher *'),
                hint: 'aes-256-gcm', icon: Icons.enhanced_encryption_outlined),
          if (_protocol == core.ProxyProtocol.socks ||
              _protocol == core.ProxyProtocol.http)
            _field('node-edit-username', _username,
                context.pick('用户名', 'Username'),
                hint: context.pick('没有就留空', 'Leave empty if none'),
                icon: Icons.person_outline),
          if (_needsUuid)
            _field('node-edit-uuid', _uuid, 'UUID *',
                icon: Icons.key_outlined, obscure: true),
          if (_needsPassword)
            _field(
              'node-edit-password',
              _password,
              context.pick(
                _protocol == core.ProxyProtocol.socks ||
                        _protocol == core.ProxyProtocol.http
                    ? '密码'
                    : '密码 *',
                _protocol == core.ProxyProtocol.socks ||
                        _protocol == core.ProxyProtocol.http
                    ? 'Password'
                    : 'Password *',
              ),
              icon: Icons.password_outlined,
              obscure: true,
            ),
          if (_needsUuid || _needsPassword)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                key: const ValueKey<String>('node-edit-toggle-secrets'),
                style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
                onPressed: () => setState(() => _showSecrets = !_showSecrets),
                icon: Icon(
                  _showSecrets
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  size: 17,
                ),
                label: Text(_showSecrets
                    ? context.pick('隐藏凭据', 'Hide secrets')
                    : context.pick('显示凭据', 'Show secrets')),
              ),
            ),
          if (_transportEditable) ...<Widget>[
            Text(context.pick('传输方式', 'Transport'),
                style: AppText.of(context).caption()),
            const SizedBox(height: AppSpacing.xs),
            ChoiceChips(
              options: const <String>[
                'TCP',
                'ws',
                'grpc',
                'http',
                'httpupgrade',
                'quic',
              ],
              selected: _transport.isEmpty ? 'TCP' : _transport,
              onSelected: (String t) =>
                  setState(() => _transport = t == 'TCP' ? '' : t),
            ),
            if (_transport.isNotEmpty &&
                !const <String>{'ws', 'grpc', 'http', 'httpupgrade', 'quic'}
                    .contains(_transport))
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.xs),
                child: Text(
                  context.pick(
                    '当前传输是 $_transport，上面没选中任何一项就是保持原样；'
                        '点一项才会换传输。',
                    'Current transport is $_transport; with nothing '
                        'selected above it stays as-is.',
                  ),
                  style: AppText.of(context).caption(),
                ),
              ),
            const SizedBox(height: AppSpacing.sm),
            if (_transport == 'ws') ...<Widget>[
              _field('node-edit-ws-path', _wsPath, 'WebSocket Path',
                  hint: '/', icon: Icons.route_outlined),
              _field('node-edit-ws-host', _wsHost, 'WebSocket Host',
                  icon: Icons.dns_outlined),
            ],
            if (_transport == 'grpc')
              _field('node-edit-grpc-service', _grpcService, 'gRPC Service',
                  icon: Icons.route_outlined),
          ],
          if (_tlsEditable) ...<Widget>[
            _field('node-edit-sni', _sni, 'SNI',
                hint: context.pick('留空用服务器域名', 'Empty = server domain'),
                icon: Icons.verified_user_outlined),
            if (_protocol == core.ProxyProtocol.vless)
              _field('node-edit-flow', _flow, 'Flow',
                  hint: 'xtls-rprx-vision', icon: Icons.route_outlined),
            SwitchListTile(
              key: const ValueKey<String>('node-edit-insecure'),
              contentPadding: EdgeInsets.zero,
              title: Text(context.pick(
                  '跳过证书校验（insecure）', 'Skip certificate check (insecure)')),
              subtitle: Text(context.pick(
                '只在服务器证书对不上时才开，开了更容易被中间人冒充。',
                'Only when the server certificate does not match; '
                    'it weakens identity checks.',
              )),
              value: _insecure,
              onChanged: (bool v) => setState(() => _insecure = v),
            ),
          ],
          if (_protocol == core.ProxyProtocol.wireguard)
            Text(
              context.pick(
                'WireGuard 的私钥/对端公钥不在这里改（打错一位就连不上），'
                    '要换密钥请重新添加端点；名称、服务器、端口、地区可以改。',
                'WireGuard keys are not edited here (one wrong character '
                    'breaks the tunnel); re-add the endpoint to change '
                    'keys. Name, server, port and region are editable.',
              ),
              style: AppText.of(context).bodySmall(),
            ),
          if (_error != null) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Text(
              _error!,
              key: const ValueKey<String>('node-edit-error'),
              style: AppText.of(context)
                  .bodySmall()
                  .copyWith(color: context.palette.danger),
            ),
          ],
          const SizedBox(height: AppSpacing.lg),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              key: const ValueKey<String>('node-edit-save'),
              style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
              onPressed: _save,
              child: Text(context.pick('保存并生效', 'Save and apply')),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Center(
            child: TextButton(
              style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(
                context.tr('取消'),
                style: AppText.of(context).body(context.palette.textSecondary),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
