/// 自建节点编辑器 widget：新建/编辑共用、协议切换、条件显隐、
/// 草稿保留、名称冲突报错、保存返回 ProxyNode。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/l10n.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/ui/widgets/selfbuilt_node_editor.dart';

Widget _app(Widget home) {
  return SkyL10n(
    language: SkyLanguage.zhHans,
    child: MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(body: home),
    ),
  );
}

Future<void> _openSheet(
  WidgetTester tester, {
  ProxyNode? initial,
  Set<String> existingNames = const <String>{},
  required void Function(ProxyNode?) onResult,
}) async {
  await tester.pumpWidget(_app(Builder(
    builder: (BuildContext context) => Center(
      child: FilledButton(
        key: const ValueKey<String>('open-editor'),
        onPressed: () async {
          final ProxyNode? node = await SelfBuiltNodeEditorSheet.show(
            context,
            initial: initial,
            existingNames: existingNames,
          );
          onResult(node);
        },
        child: const Text('打开'),
      ),
    ),
  )));
  await tester.tap(find.byKey(const ValueKey<String>('open-editor')));
  await tester.pumpAndSettle();
  expect(
      find.byKey(const ValueKey<String>('selfbuilt-editor')), findsOneWidget);
}

Future<void> _enter(
  WidgetTester tester,
  String fieldId,
  String value,
) async {
  final Finder finder =
      find.byKey(ValueKey<String>('selfbuilt-field-$fieldId'));
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.enterText(finder, value);
  await tester.pump();
}

Future<void> _tapSave(WidgetTester tester) async {
  final Finder save = find.byKey(const ValueKey<String>('selfbuilt-save'));
  await tester.ensureVisible(save);
  await tester.pumpAndSettle();
  await tester.tap(save);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('新建 Trojan：填必填保存返回节点', (WidgetTester tester) async {
    ProxyNode? result;
    bool called = false;
    await _openSheet(tester, onResult: (ProxyNode? n) {
      result = n;
      called = true;
    });
    // 默认 VLESS，切到 Trojan。
    await tester
        .tap(find.byKey(const ValueKey<String>('selfbuilt-protocol-trojan')));
    await tester.pumpAndSettle();
    expect(find.textContaining('伪装成正常 HTTPS'), findsWidgets);
    await _enter(tester, 'name', '我的 Trojan');
    await _enter(tester, 'server', 'tj.example.com');
    await _enter(tester, 'password', 'secret-pass');
    await _tapSave(tester);
    expect(called, isTrue);
    expect(result, isNotNull);
    expect(result!.protocol, ProxyProtocol.trojan);
    expect(result!.name, '我的 Trojan');
    expect(result!.options['tls'], isTrue);
    expect(result!.options['manual'], isTrue);
  });

  testWidgets('必填没填保存被拦，问题一次列全', (WidgetTester tester) async {
    bool called = false;
    await _openSheet(tester, onResult: (ProxyNode? n) => called = true);
    await _tapSave(tester);
    expect(called, isFalse);
    expect(
        find.byKey(const ValueKey<String>('selfbuilt-errors')), findsOneWidget);
    expect(find.textContaining('还没填'), findsWidgets);
    expect(
        find.byKey(const ValueKey<String>('selfbuilt-editor')), findsOneWidget);
  });

  testWidgets('名称与已有节点冲突报错，改名后可保存', (WidgetTester tester) async {
    ProxyNode? result;
    await _openSheet(
      tester,
      existingNames: const <String>{'香港自建'},
      onResult: (ProxyNode? n) => result = n,
    );
    await tester
        .tap(find.byKey(const ValueKey<String>('selfbuilt-protocol-trojan')));
    await tester.pumpAndSettle();
    await _enter(tester, 'name', '香港自建');
    await _enter(tester, 'server', 'tj.example.com');
    await _enter(tester, 'password', 'secret-pass');
    await _tapSave(tester);
    expect(result, isNull);
    expect(find.textContaining('已经有节点叫'), findsWidgets);
    await _enter(tester, 'name', '香港自建 2');
    await _tapSave(tester);
    expect(result?.name, '香港自建 2');
  });

  testWidgets('条件显隐与草稿保留：ws 路径切 grpc 再切回还在', (WidgetTester tester) async {
    await _openSheet(tester, onResult: (ProxyNode? n) {});
    // 默认 TCP：没有 wsPath 字段。
    expect(find.byKey(const ValueKey<String>('selfbuilt-field-wsPath')),
        findsNothing);
    // 切传输到 ws（下拉）。
    Future<void> selectTransport(String current, String label) async {
      final Finder dropdown = find
          .byKey(ValueKey<String>('selfbuilt-select-transportType-$current'));
      await tester.ensureVisible(dropdown);
      await tester.pumpAndSettle();
      await tester.tap(dropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
    }

    await selectTransport('tcp', 'WebSocket');
    await _enter(tester, 'wsPath', '/my-ws');
    // 切到 grpc 再切回 ws。
    await selectTransport('ws', 'gRPC');
    expect(find.byKey(const ValueKey<String>('selfbuilt-field-wsPath')),
        findsNothing);
    expect(
        find.byKey(const ValueKey<String>('selfbuilt-field-grpcServiceName')),
        findsOneWidget);
    await selectTransport('grpc', 'WebSocket');
    final TextField wsPath = tester.widget<TextField>(
      find.byKey(const ValueKey<String>('selfbuilt-field-wsPath')),
    );
    expect(wsPath.controller!.text, '/my-ws');
  });

  testWidgets('编辑已有节点：预填、同名放行、保存保留 id', (WidgetTester tester) async {
    final ProxyNode initial = ProxyNode(
      id: 'manual-9',
      name: '家里服务器',
      protocol: ProxyProtocol.socks,
      server: '192.168.1.10',
      port: 1080,
      options: <String, dynamic>{'version': '5', 'manual': true},
    );
    ProxyNode? result;
    await _openSheet(
      tester,
      initial: initial,
      existingNames: const <String>{'家里服务器', '别的节点'},
      onResult: (ProxyNode? n) => result = n,
    );
    expect(find.text('编辑自建节点'), findsOneWidget);
    final TextField name = tester.widget<TextField>(
      find.byKey(const ValueKey<String>('selfbuilt-field-name')),
    );
    expect(name.controller!.text, '家里服务器');
    await _enter(tester, 'server', '192.168.1.20');
    await _tapSave(tester);
    expect(result, isNotNull);
    expect(result!.id, 'manual-9');
    expect(result!.server, '192.168.1.20');
    expect(result!.options['version'], '5');
  });

  testWidgets('HTTP 的 HTTPS 开关与 socks 版本字段可见', (WidgetTester tester) async {
    await _openSheet(tester, onResult: (ProxyNode? n) {});
    await tester
        .tap(find.byKey(const ValueKey<String>('selfbuilt-protocol-http')));
    await tester.pumpAndSettle();
    expect(find.textContaining('使用 HTTPS'), findsWidgets);
    // HTTPS 关着时 SNI 不显示。
    expect(find.byKey(const ValueKey<String>('selfbuilt-field-sni')),
        findsNothing);
    final Finder httpsSwitch =
        find.byKey(const ValueKey<String>('selfbuilt-field-tls'));
    await tester.ensureVisible(httpsSwitch);
    await tester.pumpAndSettle();
    await tester.tap(httpsSwitch);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('selfbuilt-field-sni')),
        findsOneWidget);
    // 端口默认 8080 -> 443。
    final TextField port = tester.widget<TextField>(
      find.byKey(const ValueKey<String>('selfbuilt-field-port')),
    );
    expect(port.controller!.text, '443');

    await tester.ensureVisible(
        find.byKey(const ValueKey<String>('selfbuilt-protocol-socks')));
    await tester.pumpAndSettle();
    await tester
        .tap(find.byKey(const ValueKey<String>('selfbuilt-protocol-socks')));
    await tester.pumpAndSettle();
    expect(find.textContaining('SOCKS 版本'), findsWidgets);
  });

  testWidgets('不支持的协议（WireGuard）明说不能编辑', (WidgetTester tester) async {
    final ProxyNode wg = ProxyNode(
      id: 'wg1',
      name: 'WG 端点',
      protocol: ProxyProtocol.wireguard,
      server: 'wg.example.com',
      port: 51820,
      options: <String, dynamic>{
        'privateKey': 'x',
        'peerPublicKey': 'y',
      },
    );
    await _openSheet(tester, initial: wg, onResult: (ProxyNode? n) {});
    expect(find.textContaining('不能在这里编辑'), findsWidgets);
    expect(find.byKey(const ValueKey<String>('selfbuilt-save')), findsNothing);
  });
}
