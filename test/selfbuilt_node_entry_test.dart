// Self-built node entrances (C 路):
// - add drawer 自建节点 (网页代理 merged in) and single share link
//   -> parsed -> self-built form to核对后再保存；
// - saving lands in manualNodes as a plain ProxyNode;
// - a duplicate name/id is never silently overwritten: the user
//   picks 覆盖已有 / 另存为副本 / 返回修改.
// The form itself (SelfBuiltNodeEditorSheet, A 路) is covered by
// its own tests; here the save glue and link conversion are.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/l10n.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/ui/pages/subscriptions_page.dart'
    show singleShareLinkNodeForSelfBuilt;
import 'package:skylane/ui/widgets/node_detail_sheet.dart';

ProxyNode _node({
  String id = 'm-1',
  String name = '我的节点',
  String server = 'a.example.com',
  int port = 443,
  String? subscriptionId,
  List<String> tags = const <String>[],
}) => ProxyNode(
  id: id,
  name: name,
  protocol: ProxyProtocol.trojan,
  server: server,
  port: port,
  password: 'pw',
  subscriptionId: subscriptionId,
  tags: tags,
);

AppController _controllerWithManual() {
  final AppController controller = AppController();
  controller.state.manualNodes.add(_node());
  controller.state.subscriptions.add(
    Subscription(
      id: 'sub-a',
      name: '测试订阅',
      url: 'https://example.com/sub',
      nodes: <ProxyNode>[
        _node(id: 'sub-1', name: '订阅节点', subscriptionId: 'sub-a'),
      ],
    ),
  );
  return controller;
}

void main() {
  group('single share link -> self-built form initial', () {
    test('one trojan link parses into a pre-filled node', () {
      final ProxyNode? node = singleShareLinkNodeForSelfBuilt(
        'trojan://pw@hk.example.com:8443?sni=hk.example.com#香港自建',
      );
      expect(node, isNotNull);
      expect(node!.protocol, ProxyProtocol.trojan);
      expect(node.server, 'hk.example.com');
      expect(node.port, 8443);
      expect(node.name, '香港自建');
      expect(node.subscriptionId, isNull);
    });

    test('multi-line batch stays on the batch import flow', () {
      expect(
        singleShareLinkNodeForSelfBuilt(
          'trojan://pw@a.example.com:443#A\n'
          'trojan://pw@b.example.com:443#B',
        ),
        isNull,
      );
    });

    test('http(s) subscription URL is not hijacked into a form', () {
      expect(
        singleShareLinkNodeForSelfBuilt('https://example.com/sub?token=x'),
        isNull,
      );
    });

    test('malformed link and forced non-link format fall through', () {
      expect(singleShareLinkNodeForSelfBuilt('trojan://'), isNull);
      expect(
        singleShareLinkNodeForSelfBuilt(
          'trojan://pw@a.example.com:443#A',
          format: ImportFormatChoice.clashYaml,
        ),
        isNull,
      );
      expect(singleShareLinkNodeForSelfBuilt(''), isNull);
      expect(singleShareLinkNodeForSelfBuilt('not a link'), isNull);
    });
  });

  group('self-built save glue', () {
    test('normalize drops subscription owner, pins edit id, keeps tags', () {
      final ProxyNode normalized = normalizeSelfBuiltManualNode(
        _node(id: 'fresh-id', subscriptionId: 'sub-a'),
        forceId: 'm-1',
        fallbackTags: const <String>['keep'],
      );
      expect(normalized.id, 'm-1');
      expect(normalized.subscriptionId, isNull);
      expect(normalized.tags, <String>['keep']);
    });

    test('duplicate is same id or same name, never the edited node', () {
      final List<ProxyNode> manual = <ProxyNode>[_node()];
      expect(
        selfBuiltManualDuplicate(
          manualNodes: manual,
          candidate: _node(id: 'other', name: ' 我的节点 '),
        )?.id,
        'm-1',
      );
      expect(
        selfBuiltManualDuplicate(
          manualNodes: manual,
          candidate: _node(name: '别的名字'),
        )?.id,
        'm-1',
      );
      expect(
        selfBuiltManualDuplicate(
          manualNodes: manual,
          candidate: _node(),
          editingId: 'm-1',
        ),
        isNull,
      );
      expect(
        selfBuiltManualDuplicate(
          manualNodes: manual,
          candidate: _node(id: 'new', name: '新节点'),
        ),
        isNull,
      );
    });

    test('uniquify renames and re-ids until nothing collides', () {
      final ProxyNode copy = uniquifySelfBuiltManualNode(
        _node(),
        usedIds: const <String>{'m-1', 'm-1-2'},
        usedNames: const <String>{'我的节点', '我的节点 副本'},
      );
      expect(copy.id, 'm-1-3');
      expect(copy.name, '我的节点 副本 2');
      expect(copy.server, 'a.example.com');
    });
  });

  group('duplicate resolution dialog', () {
    Future<({ProxyNode? node, bool backToForm})> runResolve(
      WidgetTester tester,
      AppController controller,
      ProxyNode candidate, {
      String? editingId,
      required String tapKey,
    }) async {
      ({ProxyNode? node, bool backToForm})? result;
      await tester.pumpWidget(
        SkyL10n(
          language: SkyLanguage.zhHans,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: Builder(
                builder: (BuildContext context) => TextButton(
                  onPressed: () async {
                    result = await resolveSelfBuiltManualSave(
                      context,
                      controller,
                      candidate,
                      editingId: editingId,
                    );
                  },
                  child: const Text('save'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('save'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pump();
      if (tapKey.isNotEmpty) {
        expect(
          find.byKey(const ValueKey<String>('selfbuilt-duplicate-dialog')),
          findsOneWidget,
        );
        // Nothing has been overwritten just by opening the dialog.
        expect(controller.manualNodes.first.server, 'a.example.com');
        if (editingId != null) {
          expect(
            find.byKey(
                const ValueKey<String>('selfbuilt-duplicate-overwrite')),
            findsNothing,
          );
        }
        await tester.tap(find.byKey(ValueKey<String>(tapKey)));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));
        await tester.pump();
      }
      expect(result, isNotNull);
      return result!;
    }

    testWidgets('另存为副本 keeps both, new node renamed', (
      WidgetTester tester,
    ) async {
      final AppController controller = _controllerWithManual();
      final ({ProxyNode? node, bool backToForm}) r = await runResolve(
        tester,
        controller,
        _node(id: 'm-2', server: 'b.example.com'),
        tapKey: 'selfbuilt-duplicate-copy',
      );
      expect(r.backToForm, isFalse);
      expect(r.node!.id, 'm-2');
      expect(r.node!.name, '我的节点 副本');
      expect(r.node!.server, 'b.example.com');
      expect(controller.manualNodes.single.server, 'a.example.com');
    });

    testWidgets('覆盖已有 replaces exactly the duplicate id', (
      WidgetTester tester,
    ) async {
      final AppController controller = _controllerWithManual();
      final ({ProxyNode? node, bool backToForm}) r = await runResolve(
        tester,
        controller,
        _node(id: 'm-2', server: 'b.example.com'),
        tapKey: 'selfbuilt-duplicate-overwrite',
      );
      expect(r.node!.id, 'm-1');
      expect(r.node!.server, 'b.example.com');
    });

    testWidgets('返回修改 sends the user back to the form, saves nothing', (
      WidgetTester tester,
    ) async {
      final AppController controller = _controllerWithManual();
      final ({ProxyNode? node, bool backToForm}) r = await runResolve(
        tester,
        controller,
        _node(id: 'm-2', server: 'b.example.com'),
        tapKey: 'selfbuilt-duplicate-back',
      );
      expect(r.node, isNull);
      expect(r.backToForm, isTrue);
      expect(controller.manualNodes.single.server, 'a.example.com');
    });

    testWidgets('editing rename onto another node offers no overwrite', (
      WidgetTester tester,
    ) async {
      final AppController controller = _controllerWithManual();
      controller.state.manualNodes.add(
        _node(id: 'm-9', name: '另一个', server: 'c.example.com'),
      );
      final ({ProxyNode? node, bool backToForm}) r = await runResolve(
        tester,
        controller,
        _node(id: 'm-9', name: '我的节点', server: 'c.example.com'),
        editingId: 'm-9',
        tapKey: 'selfbuilt-duplicate-copy',
      );
      expect(
        find.byKey(const ValueKey<String>('selfbuilt-duplicate-overwrite')),
        findsNothing,
      );
      // Saved as a new node; both originals untouched.
      expect(r.node!.id, isNot('m-9'));
      expect(r.node!.id, isNot('m-1'));
      expect(controller.manualNodes.length, 2);
    });

    testWidgets('id collision with a subscription node only re-ids', (
      WidgetTester tester,
    ) async {
      final AppController controller = _controllerWithManual();
      final ({ProxyNode? node, bool backToForm}) r = await runResolve(
        tester,
        controller,
        _node(id: 'sub-1', name: '新自建', server: 'b.example.com'),
        tapKey: '',
      );
      expect(r.node!.id, isNot('sub-1'));
      expect(r.node!.name, '新自建');
      expect(
        find.byKey(const ValueKey<String>('selfbuilt-duplicate-dialog')),
        findsNothing,
      );
    });
  });
}
