/// 自建节点 schema：注册表九协议、字段规格大白话、条件显隐与
/// 草稿保留、可见必填、名称唯一、三层校验（含整包编译）、
/// ProxyNode/options 键映射与往返。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/selfbuilt_node_schema.dart';

const String _uuid = '123e4567-e89b-12d3-a456-426614174000';
// 32 字节全零的 base64（REALITY 公钥 / SS2022 密钥形状）。
const String _key32 = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=';
// 16 字节全零的 base64。
const String _key16 = 'AAAAAAAAAAAAAAAAAAAAAA==';

SelfBuiltNodeDraft _filled(ProxyProtocol protocol) {
  final SelfBuiltNodeDraft d = SelfBuiltNodeDraft.blank(protocol);
  d.setText('name', '自建-${protocol.wireName}');
  d.setText('server', 'node.example.com');
  d.setText('uuid', _uuid);
  d.setText('password', 'secret-pass');
  d.setText('username', 'alice');
  return d;
}

SelfBuiltValidationResult _validate(
  SelfBuiltNodeDraft d, {
  Set<String> existingNames = const <String>{},
  ProxyNode? initial,
}) =>
    validateSelfBuiltDraft(d, existingNames: existingNames, initial: initial);

void main() {
  group('注册表', () {
    test('九个协议齐全且顺序固定', () {
      expect(
        SelfBuiltNodeRegistry.protocols.map((p) => p.wireName).toList(),
        <String>[
          'vless',
          'vmess',
          'trojan',
          'shadowsocks',
          'hysteria2',
          'tuic',
          'anytls',
          'socks',
          'http',
        ],
      );
      expect(SelfBuiltNodeRegistry.supports(ProxyProtocol.wireguard), isFalse);
      expect(
        () => SelfBuiltNodeRegistry.specFor(ProxyProtocol.wireguard),
        throwsArgumentError,
      );
    });

    test('每字段有大白话、id 不重复、必填字段存在', () {
      for (final SelfBuiltProtocolSpec spec in SelfBuiltNodeRegistry.specs) {
        final Set<String> ids = <String>{};
        for (final SelfBuiltFieldSpec f in spec.fields) {
          expect(ids.add(f.id), isTrue, reason: '${spec.label} 字段 ${f.id} 重复');
          expect(f.label.trim(), isNotEmpty, reason: '${spec.label}/${f.id}');
          expect(f.help.trim().length, greaterThan(10),
              reason: '${spec.label}/${f.id} 缺大白话说明');
          if (f.kind == SelfBuiltFieldKind.select) {
            expect(f.options, isNotEmpty, reason: '${spec.label}/${f.id}');
            expect(
              f.options.map((o) => o.value).toSet().length,
              f.options.length,
              reason: '${spec.label}/${f.id} 选项重复',
            );
          }
        }
        for (final String id in <String>['name', 'server', 'port']) {
          expect(spec.fieldById(id)?.required, isTrue,
              reason: '${spec.label} 缺必填 $id');
        }
        expect(spec.summary.trim(), isNotEmpty);
      }
    });

    test('TLS 形态：trojan/hy2/tuic/anytls 锁定，ss/socks 无 TLS，http 有 HTTPS 开关', () {
      SelfBuiltProtocolSpec spec(ProxyProtocol p) =>
          SelfBuiltNodeRegistry.specFor(p);
      for (final ProxyProtocol p in <ProxyProtocol>[
        ProxyProtocol.trojan,
        ProxyProtocol.hysteria2,
        ProxyProtocol.tuic,
        ProxyProtocol.anytls,
      ]) {
        expect(spec(p).tlsMode, SelfBuiltTlsMode.mandatory, reason: '$p');
        expect(spec(p).fieldById('tls')?.locked, isTrue, reason: '$p');
      }
      for (final ProxyProtocol p in <ProxyProtocol>[
        ProxyProtocol.shadowsocks,
        ProxyProtocol.socks,
      ]) {
        expect(spec(p).tlsMode, SelfBuiltTlsMode.none, reason: '$p');
        expect(spec(p).fieldById('tls'), isNull, reason: '$p');
      }
      expect(
          spec(ProxyProtocol.http).fieldById('tls')?.label, contains('HTTPS'));
      expect(
          spec(ProxyProtocol.socks)
              .fieldById('version')
              ?.options
              .map((o) => o.value),
          containsAll(<String>['5', '4', '4a']));
    });
  });

  group('九协议最小可用 + 整包编译', () {
    for (final ProxyProtocol protocol in SelfBuiltNodeRegistry.protocols) {
      test('${protocol.wireName} 填最小参数可保存且编译出出站', () {
        final SelfBuiltValidationResult result = _validate(_filled(protocol));
        expect(result.errors, isEmpty,
            reason: result.errors.map((e) => e.message).join('\n'));
        final ProxyNode node = result.node!;
        expect(node.protocol, protocol);
        expect(node.subscriptionId, isNull);
        expect(node.options['manual'], isTrue);
        expect(node.isCompilableExit, isTrue);
        expect(compileCheckSelfBuiltNode(node), isEmpty);
      });
    }

    test('默认端口与强制 TLS 写进 options', () {
      final ProxyNode trojan = _validate(_filled(ProxyProtocol.trojan)).node!;
      expect(trojan.port, 443);
      expect(trojan.options['tls'], isTrue);
      expect(trojan.options['security'], 'tls');
      final ProxyNode ss = _validate(_filled(ProxyProtocol.shadowsocks)).node!;
      expect(ss.port, 8388);
      expect(ss.method, 'aes-256-gcm');
      expect(ss.options.containsKey('tls'), isFalse);
      final ProxyNode tuic = _validate(_filled(ProxyProtocol.tuic)).node!;
      expect(tuic.options['congestionControl'], 'bbr');
      expect(tuic.options['udpRelayMode'], 'native');
      final ProxyNode vmess = _validate(_filled(ProxyProtocol.vmess)).node!;
      expect(vmess.options['security'], 'auto');
      expect(vmess.options['alterId'], 0);
      expect(vmess.options.containsKey('transportType'), isFalse);
    });

    test('socks 版本与 http HTTPS 开关映射到现有键', () {
      final SelfBuiltNodeDraft socks = _filled(ProxyProtocol.socks)
        ..setText('version', '4a')
        ..setText('username', 'alice');
      final ProxyNode socksNode = _validate(socks).node!;
      expect(socksNode.options['version'], '4a');
      expect(socksNode.options['username'], 'alice');
      expect(socksNode.password, 'secret-pass');

      final SelfBuiltNodeDraft http = _filled(ProxyProtocol.http)
        ..setBool('tls', true)
        ..setText('port', '443')
        ..setText('sni', 'proxy.example.com');
      final ProxyNode httpsNode = _validate(http).node!;
      expect(httpsNode.options['tls'], isTrue);
      expect(httpsNode.options['sni'], 'proxy.example.com');

      // 关掉 HTTPS：整组 TLS 键不残留。
      http.setBool('tls', false);
      final ProxyNode httpNode = _validate(http).node!;
      expect(httpNode.options.containsKey('tls'), isFalse);
      expect(httpNode.options.containsKey('sni'), isFalse);
    });
  });

  group('条件显隐与草稿保留', () {
    test('传输条件组：ws 字段只在 ws/httpupgrade 显示，切走切回保留', () {
      final SelfBuiltNodeDraft d = _filled(ProxyProtocol.vless);
      bool visible(String id) => d.spec.fieldById(id)!.isVisible(d);
      expect(visible('wsPath'), isFalse);
      d.setText('transportType', 'ws');
      d.setText('wsPath', '/my-ws');
      d.setText('wsHost', 'cdn.example.com');
      expect(visible('wsPath'), isTrue);
      expect(visible('grpcServiceName'), isFalse);
      d.setText('transportType', 'grpc');
      d.setText('grpcServiceName', 'GunService');
      expect(visible('wsPath'), isFalse);
      expect(visible('grpcServiceName'), isTrue);
      // 保存 grpc 时不带 ws 的键；草稿里 ws 的值还在。
      final ProxyNode grpcNode = _validate(d).node!;
      expect(grpcNode.options['transportType'], 'grpc');
      expect(grpcNode.options['grpcServiceName'], 'GunService');
      expect(grpcNode.options.containsKey('wsPath'), isFalse);
      d.setText('transportType', 'ws');
      expect(d.text('wsPath'), '/my-ws');
      expect(d.text('wsHost'), 'cdn.example.com');
      final ProxyNode wsNode = _validate(d).node!;
      expect(wsNode.options['wsPath'], '/my-ws');
      expect(wsNode.options.containsKey('grpcServiceName'), isFalse);
    });

    test('TLS/REALITY 条件组：关掉不残留、打开恢复，可见必填只在打开时拦', () {
      final SelfBuiltNodeDraft d = _filled(ProxyProtocol.vless);
      d.setBool('tls', true);
      d.setBool('realityEnabled', true);
      // REALITY 开着但没填公钥：可见必填拦下。
      SelfBuiltValidationResult result = _validate(d);
      expect(result.errorByFieldId.keys, contains('realityPublicKey'));
      d.setText('realityPublicKey', _key32);
      d.setText('sni', 'www.example.com');
      result = _validate(d);
      expect(result.errors, isEmpty,
          reason: result.errors.map((e) => e.message).join('\n'));
      expect(result.node!.options['realityPublicKey'], _key32);
      expect(result.node!.options['security'], 'reality');
      // 关 TLS：reality/sni 整组不写，草稿保留；必填不再拦。
      d.setBool('tls', false);
      result = _validate(d);
      expect(result.errors, isEmpty);
      expect(result.node!.options.containsKey('realityPublicKey'), isFalse);
      expect(result.node!.options.containsKey('sni'), isFalse);
      expect(result.node!.options['security'], 'none');
      d.setBool('tls', true);
      expect(d.text('realityPublicKey'), _key32);
      expect(d.text('sni'), 'www.example.com');
    });

    test('obfs / shadow-tls 条件必填与草稿保留', () {
      final SelfBuiltNodeDraft hy2 = _filled(ProxyProtocol.hysteria2);
      hy2.setText('obfsType', 'salamander');
      expect(_validate(hy2).errorByFieldId.keys, contains('obfsPassword'));
      hy2.setText('obfsPassword', 'obfs-pass');
      final ProxyNode node = _validate(hy2).node!;
      expect(node.options['obfsType'], 'salamander');
      expect(node.options['obfsPassword'], 'obfs-pass');
      hy2.setText('obfsType', '');
      final ProxyNode plain = _validate(hy2).node!;
      expect(plain.options.containsKey('obfsType'), isFalse);
      expect(plain.options.containsKey('obfsPassword'), isFalse);
      expect(hy2.text('obfsPassword'), 'obfs-pass');

      final SelfBuiltNodeDraft ss = _filled(ProxyProtocol.shadowsocks);
      ss.setText('pluginMode', 'shadow-tls');
      expect(_validate(ss).errorByFieldId.keys, contains('shadowTlsHost'));
      ss.setText('shadowTlsHost', 'www.microsoft.com');
      ss.setText('shadowTlsPassword', 'st-pass');
      final ProxyNode ssNode = _validate(ss).node!;
      expect(ssNode.options['shadowTlsHost'], 'www.microsoft.com');
      expect(ssNode.options['shadowTlsVersion'], 3);
      expect(ssNode.options.containsKey('plugin'), isFalse);
    });

    test('flow 只在 TCP+TLS 显示，切 ws 自动停用不残留', () {
      final SelfBuiltNodeDraft d = _filled(ProxyProtocol.vless);
      d.setBool('tls', true);
      d.setText('flow', 'xtls-rprx-vision');
      expect(d.spec.fieldById('flow')!.isVisible(d), isTrue);
      expect(_validate(d).node!.options['flow'], 'xtls-rprx-vision');
      d.setText('transportType', 'ws');
      expect(d.spec.fieldById('flow')!.isVisible(d), isFalse);
      final ProxyNode wsNode = _validate(d).node!;
      expect(wsNode.options.containsKey('flow'), isFalse);
      expect(d.text('flow'), 'xtls-rprx-vision');
    });

    test('切协议保留名称/服务器/凭据，默认端口跟随、改过的端口不动', () {
      final SelfBuiltNodeDraft d = _filled(ProxyProtocol.vless);
      expect(d.text('port'), '443');
      d.switchProtocol(ProxyProtocol.socks);
      expect(d.text('name'), '自建-vless');
      expect(d.text('server'), 'node.example.com');
      expect(d.text('password'), 'secret-pass');
      expect(d.text('port'), '1080');
      expect(d.text('version'), '5');
      d.setText('port', '9999');
      d.switchProtocol(ProxyProtocol.trojan);
      expect(d.text('port'), '9999');
      expect(d.boolean('tls'), isTrue);
    });
  });

  group('名称唯一', () {
    test('重名报错（去空格/不分大小写），编辑同名放行，改成已有名拦下', () {
      final SelfBuiltNodeDraft d = _filled(ProxyProtocol.trojan);
      d.setText('name', ' 香港自建 ');
      SelfBuiltValidationResult result =
          _validate(d, existingNames: <String>{'香港自建'});
      expect(result.errorByFieldId['name'], contains('已经有节点叫'));

      d.setText('name', 'HK-Node');
      result = _validate(d, existingNames: <String>{'hk-node'});
      expect(result.errorByFieldId.keys, contains('name'));

      final ProxyNode initial = _filled(ProxyProtocol.trojan).buildNode();
      final SelfBuiltNodeDraft edit = SelfBuiltNodeDraft.fromNode(initial);
      result = _validate(
        edit,
        existingNames: <String>{initial.name, '别的节点'},
        initial: initial,
      );
      expect(result.errors, isEmpty,
          reason: result.errors.map((e) => e.message).join('\n'));
      edit.setText('name', '别的节点');
      result = _validate(
        edit,
        existingNames: <String>{initial.name, '别的节点'},
        initial: initial,
      );
      expect(result.errorByFieldId.keys, contains('name'));
    });

    test('信息节点式名称被拦', () {
      final SelfBuiltNodeDraft d = _filled(ProxyProtocol.trojan);
      d.setText('name', '剩余流量：100 GB');
      expect(_validate(d).errorByFieldId['name'], contains('信息节点'));
    });
  });

  group('第一层字段校验', () {
    test('必填一次列全', () {
      final SelfBuiltNodeDraft d = SelfBuiltNodeDraft.blank(ProxyProtocol.tuic);
      final SelfBuiltValidationResult result = _validate(d);
      expect(
        result.errorByFieldId.keys,
        containsAll(<String>['name', 'server', 'uuid', 'password']),
      );
      expect(result.node, isNull);
    });

    test('端口/UUID/服务器/地区格式', () {
      final SelfBuiltNodeDraft d = _filled(ProxyProtocol.vless);
      d.setText('port', '70000');
      d.setText('uuid', 'not-a-uuid');
      d.setText('server', 'https://node.example.com:443/path');
      d.setText('region', 'HKG');
      final SelfBuiltValidationResult result = _validate(d);
      expect(
        result.errorByFieldId.keys,
        containsAll(<String>['port', 'uuid', 'server', 'region']),
      );
    });

    test('SS 2022 密码必须是对应长度 base64 密钥', () {
      final SelfBuiltNodeDraft d = _filled(ProxyProtocol.shadowsocks);
      d.setText('method', '2022-blake3-aes-128-gcm');
      expect(_validate(d).errorByFieldId.keys, contains('password'));
      d.setText('password', _key16);
      expect(_validate(d).errors, isEmpty);
      d.setText('method', '2022-blake3-aes-256-gcm');
      expect(_validate(d).errorByFieldId.keys, contains('password'));
      d.setText('password', _key32);
      expect(_validate(d).errors, isEmpty);
    });

    test('REALITY 公钥/Short ID、证书指纹、跳跃端口、请求头格式', () {
      final SelfBuiltNodeDraft d = _filled(ProxyProtocol.vless);
      d.setBool('tls', true);
      d.setBool('realityEnabled', true);
      d.setText('realityPublicKey', 'too-short');
      d.setText('realityShortId', 'xyz');
      SelfBuiltValidationResult result = _validate(d);
      expect(result.errorByFieldId.keys,
          containsAll(<String>['realityPublicKey', 'realityShortId']));

      final SelfBuiltNodeDraft hy2 = _filled(ProxyProtocol.hysteria2);
      hy2.setText('serverPorts', '30000-20000');
      hy2.setText('certPinSha256', 'not-a-pin');
      result = _validate(hy2);
      expect(result.errorByFieldId.keys,
          containsAll(<String>['serverPorts', 'certPinSha256']));
      hy2.setText('serverPorts', '20000-30000, 8443');
      hy2.setText('certPinSha256', 'a' * 64);
      result = _validate(hy2);
      expect(result.errors, isEmpty,
          reason: result.errors.map((e) => e.message).join('\n'));
      expect(result.node!.options['serverPorts'],
          <String>['20000:30000', '8443:8443']);

      final SelfBuiltNodeDraft ws = _filled(ProxyProtocol.vless);
      ws.setText('transportType', 'ws');
      ws.setText('wsHeaders', '没有冒号的一行');
      expect(_validate(ws).errorByFieldId.keys, contains('wsHeaders'));
    });

    test('socks/http 用户名密码必须成对', () {
      final SelfBuiltNodeDraft d = _filled(ProxyProtocol.socks);
      d.setText('password', '');
      d.setText('username', 'alice');
      expect(_validate(d).errorByFieldId.keys, contains('password'));
      d.setText('username', '');
      expect(_validate(d).errors, isEmpty);
    });

    test('下拉当前值不在支持列表时报错', () {
      final SelfBuiltNodeDraft d = _filled(ProxyProtocol.tuic);
      d.setText('congestionControl', 'reno-plus');
      expect(_validate(d).errorByFieldId.keys, contains('congestionControl'));
    });
  });

  group('第二层节点校验', () {
    test('vision + 多路复用冲突、指纹与 CA 证书冲突、Host 重复冲突', () {
      final SelfBuiltNodeDraft d = _filled(ProxyProtocol.vless);
      d.setBool('tls', true);
      d.setText('flow', 'xtls-rprx-vision');
      d.setText('multiplexMode', 'true');
      expect(_validate(d).errorByFieldId.keys, contains('multiplexMode'));
      d.setText('multiplexMode', '');
      d.setText('certPinSha256', 'b' * 64);
      d.setText('tlsCertificate',
          '-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----');
      expect(_validate(d).errorByFieldId.keys, contains('certPinSha256'));

      final SelfBuiltNodeDraft ws = _filled(ProxyProtocol.vless);
      ws.setText('transportType', 'ws');
      ws.setText('wsHost', 'cdn.example.com');
      ws.setText('wsHeaders', 'Host: other.example.com');
      expect(_validate(ws).errorByFieldId.keys, contains('wsHeaders'));
    });

    test('xhttp 节点编辑被拦，切到 ws 后可保存且 xhttp 键清掉', () {
      final ProxyNode xhttp = ProxyNode(
        id: 'x1',
        name: 'xhttp 节点',
        protocol: ProxyProtocol.vless,
        server: 'node.example.com',
        port: 443,
        uuid: _uuid,
        options: <String, dynamic>{
          'transportType': 'xhttp',
          'xhttpPath': '/xh',
          'xhttpHost': 'cdn.example.com',
          'tls': true,
        },
      );
      final SelfBuiltNodeDraft d = SelfBuiltNodeDraft.fromNode(xhttp);
      SelfBuiltValidationResult result = _validate(d, initial: xhttp);
      expect(result.errorByFieldId['transportType'], contains('不支持'));
      d.setText('transportType', 'ws');
      result = _validate(d, initial: xhttp);
      expect(result.errors, isEmpty,
          reason: result.errors.map((e) => e.message).join('\n'));
      expect(result.node!.id, 'x1');
      expect(result.node!.options.containsKey('xhttpPath'), isFalse);
    });

    test('VLESS encryption 残留被明说拦下', () {
      final ProxyNode node = ProxyNode(
        id: 'e1',
        name: '加密节点',
        protocol: ProxyProtocol.vless,
        server: 'node.example.com',
        port: 443,
        uuid: _uuid,
        options: <String, dynamic>{'vlessEncryption': 'mlkem768x25519plus'},
      );
      final SelfBuiltValidationResult result =
          _validate(SelfBuiltNodeDraft.fromNode(node), initial: node);
      expect(
        result.errors.map((e) => e.message).join(),
        contains('VLESS encryption'),
      );
    });
  });

  group('第三层整包编译校验', () {
    test('手造坏节点被编译层拦下', () {
      final ProxyNode badUuid = ProxyNode(
        id: 'b1',
        name: '坏 UUID',
        protocol: ProxyProtocol.vless,
        server: 'node.example.com',
        port: 443,
        uuid: 'not-a-uuid',
      );
      final List<SelfBuiltFieldError> errors =
          compileCheckSelfBuiltNode(badUuid);
      expect(errors, isNotEmpty);
      expect(errors.first.layer, SelfBuiltValidationLayer.compile);

      final ProxyNode info = ProxyNode(
        id: 'b2',
        name: '到期时间：2027-01-01',
        protocol: ProxyProtocol.trojan,
        server: 'node.example.com',
        port: 443,
        password: 'x',
      );
      expect(compileCheckSelfBuiltNode(info), isNotEmpty);
    });

    test('整包配置 JSON 可编码且 selector 指向该节点', () {
      final ProxyNode node = _validate(_filled(ProxyProtocol.trojan)).node!;
      final RoutingProfile profile = RoutingProfile(
        id: 'p',
        name: 'p',
        pools: <ExitPool>[
          ExitPool(
            id: 'pool',
            name: '池',
            nodeIds: <String>[node.id],
            selectorType: SelectorType.manual,
            selectedNodeId: node.id,
          ),
        ],
        finalPoolId: 'pool',
      );
      final CompileResult result =
          compileConfigWithWarnings(profile, <ProxyNode>[node]);
      expect(result.warnings, isEmpty);
      expect(() => jsonEncode(result.config), returnsNormally);
      final List<dynamic> outbounds =
          result.config['outbounds'] as List<dynamic>;
      final Map<dynamic, dynamic> selector = outbounds.firstWhere(
        (dynamic o) => o is Map && o['type'] == 'selector',
      ) as Map<dynamic, dynamic>;
      expect(selector['default'], node.name);
    });
  });

  group('往返映射与保留', () {
    test('复杂 VLESS 节点 fromNode -> buildNode 键不丢', () {
      final ProxyNode original = ProxyNode(
        id: 'keep-id',
        name: '香港自建',
        protocol: ProxyProtocol.vless,
        server: 'hk.example.com',
        port: 8443,
        uuid: _uuid,
        region: 'HK',
        tags: const <String>['自建'],
        subscriptionId: 'sub-x',
        options: <String, dynamic>{
          'tls': true,
          'sni': 'sni.example.com',
          'insecure': false,
          'alpn': <String>['h2', 'http/1.1'],
          'fingerprint': 'chrome',
          'certPinSha256': 'c' * 64,
          'certPinSha256List': <String>['c' * 64, 'd' * 64],
          'transportType': 'ws',
          'wsPath': '/ws-path',
          'wsHost': 'cdn.example.com',
          'wsHeaders': <String, String>{'X-Test': '1'},
          'wsMaxEarlyData': 2048,
          'packetEncoding': 'xudp',
          'multiplexEnabled': true,
          'multiplexProtocol': 'smux',
          'dialerProxy': 'front-node',
          'udp': true,
        },
      );
      final SelfBuiltNodeDraft draft = SelfBuiltNodeDraft.fromNode(original);
      expect(draft.text('insecureMode'), 'false');
      expect(draft.text('multiplexMode'), 'true');
      final SelfBuiltValidationResult result =
          _validate(draft, initial: original);
      expect(result.errors, isEmpty,
          reason: result.errors.map((e) => e.message).join('\n'));
      final ProxyNode rebuilt = result.node!;
      expect(rebuilt.id, 'keep-id');
      expect(rebuilt.tags, <String>['自建']);
      expect(rebuilt.subscriptionId, isNull);
      expect(rebuilt.options['sni'], 'sni.example.com');
      expect(rebuilt.options['insecure'], isFalse);
      expect(rebuilt.options['alpn'], <String>['h2', 'http/1.1']);
      expect(
          rebuilt.options['certPinSha256List'], <String>['c' * 64, 'd' * 64]);
      expect(rebuilt.options['wsPath'], '/ws-path');
      expect(rebuilt.options['wsHeaders'], <String, String>{'X-Test': '1'});
      expect(rebuilt.options['wsMaxEarlyData'], 2048);
      expect(rebuilt.options['packetEncoding'], 'xudp');
      expect(rebuilt.options['multiplexProtocol'], 'smux');
      // 未管理键原样保留。
      expect(rebuilt.options['dialerProxy'], 'front-node');
      expect(rebuilt.options['udp'], isTrue);
      expect(rebuilt.options['manual'], isTrue);
    });

    test('hy2 跳跃端口/obfs、ss 插件往返', () {
      final ProxyNode hy2 = ProxyNode(
        id: 'h1',
        name: 'hy2 自建',
        protocol: ProxyProtocol.hysteria2,
        server: 'hy.example.com',
        port: 443,
        password: 'pw',
        options: <String, dynamic>{
          'tls': true,
          'sni': 'hy.example.com',
          'upMbps': 50,
          'downMbps': 200,
          'serverPorts': <String>['20000:30000'],
          'obfsType': 'salamander',
          'obfsPassword': 'obfs-pw',
        },
      );
      final SelfBuiltNodeDraft draft = SelfBuiltNodeDraft.fromNode(hy2);
      expect(draft.text('serverPorts'), '20000-30000');
      final ProxyNode rebuilt = _validate(draft, initial: hy2).node!;
      expect(rebuilt.options['serverPorts'], <String>['20000:30000']);
      expect(rebuilt.options['upMbps'], 50);
      expect(rebuilt.options['obfsPassword'], 'obfs-pw');

      final ProxyNode ss = ProxyNode(
        id: 's1',
        name: 'ss 自建',
        protocol: ProxyProtocol.shadowsocks,
        server: 'ss.example.com',
        port: 8388,
        password: 'pw',
        method: 'chacha20-ietf-poly1305',
        options: <String, dynamic>{
          'plugin': 'obfs-local',
          'pluginOpts': 'obfs=http;obfs-host=example.com',
        },
      );
      final ProxyNode ssRebuilt =
          _validate(SelfBuiltNodeDraft.fromNode(ss), initial: ss).node!;
      expect(ssRebuilt.options['plugin'], 'obfs-local');
      expect(
          ssRebuilt.options['pluginOpts'], 'obfs=http;obfs-host=example.com');
    });

    test('新建 id 稳定、地区按名称猜、编辑留空地区为未知', () {
      final SelfBuiltNodeDraft d = _filled(ProxyProtocol.trojan);
      d.setText('name', '香港自建');
      final ProxyNode a = _validate(d).node!;
      final ProxyNode b = _validate(d).node!;
      expect(a.id, b.id);
      expect(a.region, 'HK');
      final SelfBuiltNodeDraft edit = SelfBuiltNodeDraft.fromNode(a);
      edit.setText('region', '');
      expect(_validate(edit, initial: a).node!.region, isNull);
    });
  });
}
