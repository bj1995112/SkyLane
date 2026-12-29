/// Import format design: forced kernel shape, custom field-mapping
/// templates, three-way scope （只节点/节点+出口池/节点+完整策略）
/// and same-name conflict overwrite.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/parsers.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/subscription_service.dart';
import 'temp_dir_cleanup.dart';

const String clashWithGroups = '''
proxies:
  - name: HK 01
    type: ss
    server: hk.example.com
    port: 8388
    cipher: aes-256-gcm
    password: pw1
  - name: JP 01
    type: trojan
    server: jp.example.com
    port: 443
    password: pw2
proxy-groups:
  - name: Proxy
    type: url-test
    proxies: [HK 01, JP 01]
rules:
  - MATCH,Proxy
''';

void main() {
  group('forced format', () {
    test('clash yaml forced parses even without auto sniff', () {
      final r = parseSubscription(
        clashWithGroups,
        format: ImportFormatChoice.clashYaml,
      );
      expect(r.nodes, hasLength(2));
      expect(r.format, 'clash-yaml');
    });

    test('share links forced on yaml auto-corrects with notice', () {
      // Request format is a provider hint, not a hard parse gate:
      // a mismatched payload is corrected, never hard-failed.
      final r = parseSubscription(
        clashWithGroups,
        format: ImportFormatChoice.shareLinks,
      );
      expect(r.nodes, hasLength(2));
      expect(r.format, 'clash-yaml');
      expect(r.notices.single, contains('已按「Clash YAML」解析'));
    });

    test('base64 forced decodes link list', () {
      final body = base64Encode(
        utf8.encode('trojan://pw@a.example.com:443#HK%2001\n'),
      );
      final r = parseSubscription(body, format: ImportFormatChoice.base64);
      expect(r.nodes, hasLength(1));
      expect(r.format, 'base64-links');
    });

    test('base64 forced rejects non-base64 honestly', () {
      final r = parseSubscription(
        '!!!not base64!!!',
        format: ImportFormatChoice.base64,
      );
      expect(r.nodes, isEmpty);
      expect(r.errors.first, contains('Base64'));
    });

    test('sing-box json forced', () {
      final r = parseSubscription(
        '{"outbounds":[{"type":"trojan","tag":"HK 01",'
        '"server":"hk.example.com","server_port":443,"password":"pw"}]}',
        format: ImportFormatChoice.singBoxJson,
      );
      expect(r.nodes, hasLength(1));
    });
  });

  group('custom template', () {
    const template = CustomImportTemplate(
      id: 't1',
      name: '面板',
      listPath: 'data.servers',
      nameField: 'label',
      serverField: 'host',
      portField: 'port',
      protocolField: 'kind',
      uuidField: 'auth.uuid',
      passwordField: 'auth.password',
    );

    test('json field mapping with dot paths', () {
      final r = parseSubscription(
        jsonEncode(<String, dynamic>{
          'data': <String, dynamic>{
            'servers': <Map<String, dynamic>>[
              <String, dynamic>{
                'label': '香港 01',
                'host': 'hk.example.com',
                'port': 443,
                'kind': 'vless',
                'auth': <String, dynamic>{'uuid': 'u-1'},
              },
              <String, dynamic>{'label': '坏条目', 'host': '', 'port': 0},
            ],
          },
        }),
        format: ImportFormatChoice.custom,
        customTemplate: template,
      );
      expect(r.nodes, hasLength(1));
      expect(r.nodes.single.name, '香港 01');
      expect(r.nodes.single.protocol, ProxyProtocol.vless);
      expect(r.nodes.single.uuid, 'u-1');
      expect(r.errors, hasLength(1));
      expect(r.format, 'custom');
    });

    test('yaml root list + default protocol', () {
      const t = CustomImportTemplate(
        id: 't2',
        name: 'yaml',
        defaultProtocol: 'trojan',
      );
      final r = parseSubscription(
        '- name: JP 01\n  server: jp.example.com\n  port: 443\n'
        '  password: pw\n',
        format: ImportFormatChoice.custom,
        customTemplate: t,
      );
      expect(r.nodes, hasLength(1));
      expect(r.nodes.single.protocol, ProxyProtocol.trojan);
    });

    test('missing list path explains itself', () {
      final r = parseSubscription(
        '{"data":{}}',
        format: ImportFormatChoice.custom,
        customTemplate: template,
      );
      expect(r.nodes, isEmpty);
      expect(r.errors.first, contains('data.servers'));
    });

    test('template json round-trip + stored state persistence', () {
      final restored = CustomImportTemplate.fromJson(template.toJson());
      expect(restored.listPath, 'data.servers');
      expect(restored.uuidField, 'auth.uuid');
      final state = StoredState(
        customImportTemplates: <CustomImportTemplate>[template],
      );
      final back = StoredState.fromJson(state.toJson());
      expect(back.customImportTemplates.single.name, '面板');
      // Old JSON without the key still loads.
      expect(StoredState.fromJson(<String, dynamic>{}).customImportTemplates,
          isEmpty);
    });
  });

  group('three-way scope', () {
    test('nodes+pools turns groups into pools, local policies kept', () {
      final parsed = parseSubscription(clashWithGroups);
      final base = RoutingProfile(
        id: 'local',
        name: '本地',
        policies: <FlowPolicy>[
          FlowPolicy(
            id: 'p1',
            name: '本地策略',
            flowClass: FlowClass(id: 'c1', name: '全部'),
            action: const FlowAction.direct(),
          ),
        ],
        pools: <ExitPool>[ExitPool(id: 'pool-local', name: 'Proxy')],
      );
      final outcome = applyImportMode(
        parsed,
        ImportMode.nodesAndPools,
        presetProfile: base,
      );
      expect(outcome.mode, ImportMode.nodesAndPools);
      expect(outcome.profile.policies.single.name, '本地策略');
      // Local pool kept; imported Proxy pool appended with suffix.
      expect(outcome.profile.pools, hasLength(2));
      expect(outcome.profile.pools.last.name, 'Proxy 2');
      expect(outcome.profile.pools.last.nodeIds, hasLength(2));
      expect(
        outcome.profile.pools.last.selectorType,
        SelectorType.auto,
      );
    });
  });

  group('controller conflict overwrite', () {
    test('commit with replace id overwrites same subscription', () async {
      final dir = await Directory.systemTemp.createTemp('skylane-import-');
      addTearDown(() => dir.deleteTemp());
      final controller = AppController(store: AppStore(directory: dir));
      await controller.load();
      const fetched = FetchedSubscription(body: clashWithGroups);
      final parsed = parseSubscription(clashWithGroups);
      controller.commitUrlImport(
        url: 'https://example.com/sub',
        name: '主力',
        scope: ImportScopeNames.nodesOnly,
        fetched: fetched,
        parsed: parsed,
      );
      expect(controller.subscriptions, hasLength(1));
      final String firstId = controller.subscriptions.single.id;
      controller.commitUrlImport(
        url: 'https://example.com/sub',
        name: '主力',
        scope: ImportScopeNames.nodesAndPools,
        fetched: fetched,
        parsed: parseSubscription(clashWithGroups),
        replaceSubscriptionId: firstId,
      );
      expect(controller.subscriptions, hasLength(1));
      expect(controller.subscriptions.single.id, firstId);
      expect(controller.subscriptions.single.nodes, hasLength(2));
      expect(
        controller.state.activeProfile?.pools.any((p) => p.name == 'Proxy'),
        isTrue,
      );
      await controller.flushSaves();
    });

    test('custom template save/delete persists in controller', () async {
      final dir = await Directory.systemTemp.createTemp('skylane-tpl-');
      addTearDown(() => dir.deleteTemp());
      final controller = AppController(store: AppStore(directory: dir));
      await controller.load();
      controller.saveCustomImportTemplate(
        const CustomImportTemplate(id: 'x', name: '我的模板'),
      );
      expect(controller.customImportTemplates.single.name, '我的模板');
      controller.deleteCustomImportTemplate('x');
      expect(controller.customImportTemplates, isEmpty);
      await controller.flushSaves();
    });
  });
}
