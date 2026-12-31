// Node detail viewing + node edit usefulness:
// - detail opens from the row-tail ⓘ without swallowing tap-to-select,
//   shows server/port/transport/TLS/latency/source/health, secrets masked;
// - manual nodes edit for real through AppController.addManualNode;
// - subscription nodes are blocked from direct edit (an update would
//   wipe it) and offered copy-as-manual instead.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/l10n.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart'
    show NodeLatency, NodeLatencySample;
import 'package:skylane/data/node_view.dart' show exitNodeOf;
import 'package:skylane/ui/mock_data.dart';
import 'package:skylane/ui/widgets/exit_node_tile.dart';
import 'package:skylane/ui/widgets/node_detail_sheet.dart';
import 'package:skylane/ui/widgets/node_picker.dart';

const String _secretPassword = 'super-secret-password-123';
const String _secretUuid = '123e4567-e89b-12d3-a456-426614174000';

ProxyNode _manualNode() => ProxyNode(
      id: 'manual-1',
      name: '我的手动节点',
      protocol: ProxyProtocol.vless,
      server: 'manual.example.com',
      port: 443,
      uuid: _secretUuid,
      region: 'JP',
      options: <String, dynamic>{
        'transportType': 'ws',
        'wsPath': '/ws-path',
        'wsHost': 'cdn.example.com',
        'sni': 'sni.example.com',
        'flow': 'xtls-rprx-vision',
        'customKeep': 'keep-me',
      },
    );

ProxyNode _subNode() => ProxyNode(
      id: 'sub-1',
      name: '香港订阅节点',
      protocol: ProxyProtocol.trojan,
      server: 'hk.example.com',
      port: 8443,
      password: _secretPassword,
      region: 'HK',
      subscriptionId: 'sub-a',
      options: <String, dynamic>{
        'sni': 'hk-sni.example.com',
        'alpn': 'h2,http/1.1',
        'wsHeaders': <String, dynamic>{'Authorization': 'Bearer token-xyz'},
      },
    );

AppController _controller() {
  final AppController controller = AppController();
  controller.state.manualNodes.add(_manualNode());
  controller.state.subscriptions.add(
    Subscription(
      id: 'sub-a',
      name: '测试订阅',
      url: 'https://example.com/sub?token=do-not-show',
      nodes: <ProxyNode>[_subNode()],
    ),
  );
  controller.state.nodeLatencies['sub-1'] = NodeLatency(
    latencyMs: 88,
    checkedAt: DateTime(2026, 12, 31, 7, 30),
    source: 'urltest',
    history: <NodeLatencySample>[
      NodeLatencySample(
        checkedAt: DateTime(2026, 12, 31, 7, 0),
        latencyMs: 120,
        source: 'urltest',
      ),
      NodeLatencySample(
        checkedAt: DateTime(2026, 12, 31, 7, 30),
        latencyMs: 88,
        source: 'urltest',
      ),
    ],
  );
  return controller;
}

ExitNode _exitOf(AppController controller, String id) {
  for (final ProxyNode n in controller.allNodes) {
    if (n.id == id) {
      return exitNodeOf(
        controller.applyNodeOverride(n),
        sourceName: id == 'manual-1' ? '手动添加' : '测试订阅',
        latency: controller.latencyOf(id),
      );
    }
  }
  throw StateError('missing $id');
}

Widget _app(Widget home, {bool english = false, double textScale = 1}) {
  return SkyL10n(
    language: english ? SkyLanguage.english : SkyLanguage.zhHans,
    child: MaterialApp(
      theme: AppTheme.light(),
      builder: (BuildContext context, Widget? child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(body: home),
    ),
  );
}

Future<void> _expireSnackBar(WidgetTester tester) async {
  // Save/copy confirmations are SnackBars with a 2.4s timer; let
  // it expire so the test does not end with a pending timer.
  await tester.pump(const Duration(milliseconds: 2600));
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump();
}

/// Lets a bottom-sheet entrance/exit animation actually finish.
///
/// A single `pump(500ms)` is NOT enough: it produces one frame
/// 500ms later, and that frame is the animation ticker's first
/// tick (elapsed = 0), so the sheet is still fully off-screen
/// (entrance) or still present (exit) when the next assertion
/// runs. Pump one frame to start the ticker, one long frame to
/// run it past the 250ms sheet animation, and one more so a
/// finished exit route is removed from the tree.
Future<void> _settleSheet(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 450));
  await tester.pump();
}

Future<void> _scrollTo(WidgetTester tester, Finder finder) async {
  // Sheets are SingleChildScrollViews (every child built), so
  // ensureVisible can scroll either direction to the target.
  // Centre the target in the viewport (alignment 0.5) instead of
  // pinning it to an edge, where a tap can land on the clipped
  // fold of the sheet.
  await Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump();
}

/// Scrolls [finder] into the sheet viewport and taps it.
///
/// Unfocus first: after enterText the focused field keeps
/// bringing itself back into view, which fights the scroll to
/// the save button and leaves the button clipped below the
/// viewport fold (tap hits only the scrollable, nothing saves).
Future<void> _tapInSheet(WidgetTester tester, Finder finder) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pump();
  await _scrollTo(tester, finder);
  await tester.tap(finder);
}

void main() {
  group('detail fields', () {
    test('subscription node: full fields, secrets and sub URL masked', () {
      final AppController controller = _controller();
      final ResolvedNodeDetail detail =
          resolveNodeDetail(controller, _exitOf(controller, 'sub-1'))!;
      expect(detail.origin, NodeOrigin.subscription);
      expect(detail.sourceName, '测试订阅');
      final List<NodeDetailField> fields = buildNodeDetailFields(detail);
      final String all =
          fields.map((NodeDetailField f) => '${f.label}=${f.value}').join('\n');
      expect(all, contains('香港订阅节点'));
      expect(all, contains('Trojan'));
      expect(all, contains('中国香港（HK）'));
      expect(all, contains('hk.example.com'));
      expect(all, contains('8443'));
      expect(all, contains('TCP'));
      expect(all, contains('hk-sni.example.com'));
      expect(all, contains('h2,http/1.1'));
      expect(all, contains('88 ms'));
      expect(all, contains('2026-12-31 07:30'));
      expect(all, contains('经代理 urltest'));
      expect(all, contains('可用'));
      expect(all, contains('已设置，不显示'));
      // Nothing sensitive leaks: password, header token, sub URL/token.
      expect(all, isNot(contains(_secretPassword)));
      expect(all, isNot(contains('token-xyz')));
      expect(all, isNot(contains('do-not-show')));
      expect(all, isNot(contains('example.com/sub')));
    });

    test('manual node: ws transport + flow, uuid masked', () {
      final AppController controller = _controller();
      final ResolvedNodeDetail detail =
          resolveNodeDetail(controller, _exitOf(controller, 'manual-1'))!;
      expect(detail.origin, NodeOrigin.manual);
      final String all = buildNodeDetailFields(detail)
          .map((NodeDetailField f) => '${f.label}=${f.value}')
          .join('\n');
      expect(all, contains('VLESS'));
      expect(all, contains('manual.example.com'));
      expect(all, contains('ws'));
      expect(all, contains('/ws-path'));
      expect(all, contains('cdn.example.com'));
      expect(all, contains('xtls-rprx-vision'));
      expect(all, contains('手动添加（自己维护，可编辑）'));
      expect(all, contains('未测速'));
      expect(all, isNot(contains(_secretUuid)));
    });

    test('maskedSecretLabel never reveals any part', () {
      expect(maskedSecretLabel(null), '未设置');
      expect(maskedSecretLabel(''), '未设置');
      expect(maskedSecretLabel(_secretPassword), isNot(contains('secret')));
      expect(maskedSecretLabel(_secretPassword, english: true),
          contains('hidden'));
    });
  });

  group('edit validation + build', () {
    test('port / name / server / region / credentials are checked', () {
      NodeEditDraft draft({
        String name = 'n',
        String server = 's.example.com',
        String port = '443',
        String region = 'HK',
        String password = 'pw',
        String uuid = _secretUuid,
        String method = 'aes-256-gcm',
      }) =>
          NodeEditDraft(
            name: name,
            server: server,
            portText: port,
            region: region,
            password: password,
            uuid: uuid,
            method: method,
          );
      expect(validateNodeEdit(ProxyProtocol.trojan, draft()), isNull);
      expect(validateNodeEdit(ProxyProtocol.trojan, draft(name: ' ')),
          contains('名称'));
      expect(validateNodeEdit(ProxyProtocol.trojan, draft(server: '')),
          contains('服务器'));
      expect(validateNodeEdit(ProxyProtocol.trojan, draft(port: '0')),
          contains('端口'));
      expect(validateNodeEdit(ProxyProtocol.trojan, draft(port: '70000')),
          contains('端口'));
      expect(validateNodeEdit(ProxyProtocol.trojan, draft(port: 'abc')),
          contains('端口'));
      expect(validateNodeEdit(ProxyProtocol.trojan, draft(region: 'HKG')),
          contains('地区'));
      expect(validateNodeEdit(ProxyProtocol.trojan, draft(password: '')),
          contains('密码'));
      expect(validateNodeEdit(ProxyProtocol.vless, draft(uuid: 'nope')),
          contains('UUID'));
      expect(validateNodeEdit(ProxyProtocol.shadowsocks, draft(method: '')),
          contains('加密方法'));
      expect(validateNodeEdit(ProxyProtocol.tuic, draft(password: '')),
          contains('密码'));
      // Socks/http credentials are optional.
      expect(
        validateNodeEdit(
            ProxyProtocol.socks, draft(password: '', uuid: '', method: '')),
        isNull,
      );
    });

    test('edited node keeps id + uncovered options, drops subscription', () {
      final ProxyNode edited = buildEditedManualNode(
        _subNode(),
        const NodeEditDraft(
          name: '改名',
          server: 'new.example.com',
          portText: '2053',
          region: 'jp',
          password: 'new-pw',
          sni: 'new-sni.example.com',
        ),
      );
      expect(edited.id, 'sub-1');
      expect(edited.subscriptionId, isNull);
      expect(edited.server, 'new.example.com');
      expect(edited.port, 2053);
      expect(edited.region, 'JP');
      expect(edited.password, 'new-pw');
      expect(edited.optionString('sni'), 'new-sni.example.com');
      expect(edited.options['wsHeaders'], isNotNull);
    });

    test('copy as manual: new owned node, original untouched', () {
      final AppController controller = _controller();
      final ProxyNode copy = copyNodeAsManual(
          controller, controller.subscriptions.single.nodes.single);
      expect(copy.id, isNot('sub-1'));
      expect(copy.subscriptionId, isNull);
      expect(copy.name, contains('副本'));
      expect(
          controller.manualNodes.any((ProxyNode n) => n.id == copy.id), isTrue);
      final ProxyNode original = controller.subscriptions.single.nodes.single;
      expect(original.server, 'hk.example.com');
      expect(original.subscriptionId, 'sub-a');
      // Second copy uniquifies instead of colliding.
      final ProxyNode copy2 = copyNodeAsManual(controller, original);
      expect(copy2.id, isNot(copy.id));
      expect(copy2.name, isNot(copy.name));
    });
  });

  testWidgets('picker: ⓘ opens detail, row tap still selects',
      (WidgetTester tester) async {
    final AppController controller = _controller();
    String? picked;
    await tester.pumpWidget(_app(
      NodePickerList(
        nodes: <ExitNode>[
          _exitOf(controller, 'sub-1'),
          _exitOf(controller, 'manual-1'),
        ],
        selectedId: null,
        controller: controller,
        onSelected: (String id) => picked = id,
      ),
    ));
    await tester.pump(const Duration(milliseconds: 300));

    // Detail button must not select.
    await tester.tap(find.byKey(const ValueKey<String>('node-detail-sub-1')));
    await _settleSheet(tester);
    expect(picked, isNull);
    expect(find.byKey(const ValueKey<String>('node-detail-sheet')),
        findsOneWidget);
    expect(find.text('节点详情'), findsOneWidget);
    expect(find.text('hk.example.com'), findsOneWidget);
    expect(find.textContaining(_secretPassword), findsNothing);

    await _tapInSheet(
        tester, find.byKey(const ValueKey<String>('node-detail-close')));
    await _settleSheet(tester);
    expect(
        find.byKey(const ValueKey<String>('node-detail-sheet')), findsNothing);

    // Row tap still selects (detail entry did not swallow it).
    await tester.tap(find.text('香港订阅节点').last);
    await tester.pump(const Duration(milliseconds: 300));
    expect(picked, 'sub-1');
  });

  testWidgets('manual node: edit saves for real, bad port is blocked',
      (WidgetTester tester) async {
    final AppController controller = _controller();
    await tester.pumpWidget(_app(
      Builder(
        builder: (BuildContext context) => TextButton(
          onPressed: () => showNodeDetailSheet(
            context,
            controller: controller,
            node: _exitOf(controller, 'manual-1'),
          ),
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await _settleSheet(tester);
    await _scrollTo(
        tester, find.byKey(const ValueKey<String>('node-detail-edit')));
    expect(find.textContaining('编辑对它有用'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('node-detail-edit')));
    await _settleSheet(tester);
    expect(
        find.byKey(const ValueKey<String>('node-edit-sheet')), findsOneWidget);

    // Invalid port: blocked inline, nothing saved.
    await _scrollTo(
        tester, find.byKey(const ValueKey<String>('node-edit-port')));
    await tester.enterText(
        find.byKey(const ValueKey<String>('node-edit-port')), '70000');
    await _tapInSheet(
        tester, find.byKey(const ValueKey<String>('node-edit-save')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(
        find.byKey(const ValueKey<String>('node-edit-error')), findsOneWidget);
    expect(controller.manualNodes.single.port, 443);

    // Fix port + server, save: store really changes, same id.
    await _scrollTo(
        tester, find.byKey(const ValueKey<String>('node-edit-port')));
    await tester.enterText(
        find.byKey(const ValueKey<String>('node-edit-port')), '2053');
    await _scrollTo(
        tester, find.byKey(const ValueKey<String>('node-edit-server')));
    await tester.enterText(
        find.byKey(const ValueKey<String>('node-edit-server')),
        'new-manual.example.com');
    await _tapInSheet(
        tester, find.byKey(const ValueKey<String>('node-edit-save')));
    await _settleSheet(tester);
    expect(find.byKey(const ValueKey<String>('node-edit-sheet')), findsNothing);
    final ProxyNode saved = controller.manualNodes.single;
    expect(saved.id, 'manual-1');
    expect(saved.port, 2053);
    expect(saved.server, 'new-manual.example.com');
    expect(saved.uuid, _secretUuid);
    expect(saved.options['customKeep'], 'keep-me');
    // Detail sheet underneath re-reads the fresh values.
    expect(find.text('new-manual.example.com'), findsOneWidget);
    await _expireSnackBar(tester);
  });

  testWidgets('subscription node: no direct edit, copy-then-edit works',
      (WidgetTester tester) async {
    final AppController controller = _controller();
    await tester.pumpWidget(_app(
      Builder(
        builder: (BuildContext context) => TextButton(
          onPressed: () => showNodeDetailSheet(
            context,
            controller: controller,
            node: _exitOf(controller, 'sub-1'),
          ),
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await _settleSheet(tester);
    await _scrollTo(
        tester, find.byKey(const ValueKey<String>('node-detail-copy-manual')));
    // Plain-words reason, and no fake direct-edit button.
    expect(find.textContaining('不能直接改'), findsWidgets);
    expect(
        find.byKey(const ValueKey<String>('node-detail-edit')), findsNothing);

    await tester
        .tap(find.byKey(const ValueKey<String>('node-detail-copy-manual')));
    await _settleSheet(tester);
    // Copy created and its editor opens straight away.
    expect(
        find.byKey(const ValueKey<String>('node-edit-sheet')), findsOneWidget);
    expect(controller.manualNodes.length, 2);
    final ProxyNode copy =
        controller.manualNodes.firstWhere((ProxyNode n) => n.id != 'manual-1');
    expect(copy.subscriptionId, isNull);

    await _scrollTo(
        tester, find.byKey(const ValueKey<String>('node-edit-port')));
    await tester.enterText(
        find.byKey(const ValueKey<String>('node-edit-port')), '9443');
    await _tapInSheet(
        tester, find.byKey(const ValueKey<String>('node-edit-save')));
    await _settleSheet(tester);
    final ProxyNode savedCopy =
        controller.manualNodes.firstWhere((ProxyNode n) => n.id == copy.id);
    expect(savedCopy.port, 9443);
    // Subscription original untouched (update-safe).
    expect(controller.subscriptions.single.nodes.single.port, 8443);
    await _expireSnackBar(tester);
  });

  testWidgets('direct edit entry blocks subscription node with copy path',
      (WidgetTester tester) async {
    final AppController controller = _controller();
    await tester.pumpWidget(_app(
      Builder(
        builder: (BuildContext context) => TextButton(
          onPressed: () => showNodeEditSheet(
            context,
            controller: controller,
            node: _exitOf(controller, 'sub-1'),
          ),
          child: const Text('edit'),
        ),
      ),
    ));
    await tester.tap(find.text('edit'));
    await _settleSheet(tester);
    expect(find.byKey(const ValueKey<String>('node-edit-blocked-sheet')),
        findsOneWidget);
    expect(find.textContaining('订阅节点不能直接编辑'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('node-edit-sheet')), findsNothing);
    await _tapInSheet(
        tester, find.byKey(const ValueKey<String>('node-edit-blocked-copy')));
    await _settleSheet(tester);
    expect(
        find.byKey(const ValueKey<String>('node-edit-sheet')), findsOneWidget);
    expect(controller.manualNodes.length, 2);
    await _expireSnackBar(tester);
  });

  testWidgets('ExitNodeTile ⓘ does not select', (WidgetTester tester) async {
    final AppController controller = _controller();
    int taps = 0;
    int details = 0;
    await tester.pumpWidget(_app(
      ExitNodeTile(
        node: _exitOf(controller, 'sub-1'),
        selected: false,
        onTap: () => taps++,
        onDetailTap: () => details++,
      ),
    ));
    await tester.tap(find.byKey(const ValueKey<String>('node-detail-sub-1')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(details, 1);
    expect(taps, 0);
    await tester.tap(find.text('香港订阅节点'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(taps, 1);
  });

  testWidgets('narrow + 2x text + English: scroll sheet, then tap copy',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final AppController controller = _controller();
    await tester.pumpWidget(_app(
      Builder(
        builder: (BuildContext context) => TextButton(
          onPressed: () => showNodeDetailSheet(
            context,
            controller: controller,
            node: _exitOf(controller, 'sub-1'),
          ),
          child: const Text('open'),
        ),
      ),
      english: true,
      textScale: 2,
    ));
    await tester.tap(find.text('open'));
    await _settleSheet(tester);
    expect(find.text('Node details'), findsOneWidget);
    expect(find.text('hk.example.com'), findsOneWidget);
    expect(tester.takeException(), isNull);
    final Finder copyButton =
        find.byKey(const ValueKey<String>('node-detail-copy-manual'));
    await _scrollTo(tester, copyButton);
    expect(find.text('Copy as manual node to edit'), findsOneWidget);
    await tester.tap(copyButton);
    await _settleSheet(tester);
    expect(
        find.byKey(const ValueKey<String>('node-edit-sheet')), findsOneWidget);
    expect(tester.takeException(), isNull);
    // Save is reachable by scrolling the form too.
    final Finder saveButton =
        find.byKey(const ValueKey<String>('node-edit-save'));
    await _tapInSheet(tester, saveButton);
    await _settleSheet(tester);
    expect(find.byKey(const ValueKey<String>('node-edit-sheet')), findsNothing);
    expect(controller.manualNodes.length, 2);
    await _expireSnackBar(tester);
  });
}
