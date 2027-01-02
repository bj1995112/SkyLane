/// Pool editor filter-conditions UI plus the restored
/// per-pool probe URL: input + 清空跟随全局 + save-time
/// real-request check (injected tester here; the real GET is
/// covered in pool_probe_url_test). Conditions re-check only
/// hits; with 「自动加入新节点」 on (existing dynamic pools)
/// saving stores the conditions so future matching nodes
/// join automatically. Interval/tolerance inputs stay gone
/// (global per mode). Also the import probe-URL diff dialog
/// （逐个覆盖/跳过）.
/// Separate file: widget tests mock HttpClient, which would
/// break the real-HTTP subscription tests in extension_batch_test.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart' show PoolProbeUrlDiff;
import 'package:skylane/core/models.dart';
import 'package:skylane/ui/widgets/pool_editor_sheet.dart';
import 'package:skylane/ui/widgets/probe_url_diff_dialog.dart';

const String globalUrl = 'https://global.example.com/generate_204';
const String poolUrl = 'https://pool.example.com/generate_204';

const List<PoolEditorNode> editorNodes = <PoolEditorNode>[
  PoolEditorNode(
    id: 'a',
    name: '香港 01',
    regionCode: 'HK',
    protocolLabel: 'Trojan',
    sourceName: '机场',
    sourceId: 'sub1',
    protocolWire: 'trojan',
  ),
  PoolEditorNode(
    id: 'b',
    name: '香港 2x',
    regionCode: 'HK',
    protocolLabel: 'Trojan',
    sourceName: '机场',
    sourceId: 'sub1',
    protocolWire: 'trojan',
  ),
];

void main() {
  group('pool editor conditions UI', () {
    Future<PoolEditorResult? Function()> openEditor(
      WidgetTester tester, {
      required ExitPool existing,
      PoolProbeUrlTester? probeUrlTester,
    }) async {
      PoolEditorResult? result;
      tester.view.physicalSize = const Size(780, 2400);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (BuildContext context) => TextButton(
                onPressed: () async {
                  result = await showPoolEditorSheet(
                    context,
                    nodes: editorNodes,
                    existing: existing,
                    globalProbeUrl: globalUrl,
                    probeUrlTester: probeUrlTester,
                  );
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      return () => result;
    }

    testWidgets('conditions edit and save; url input back, no interval fields',
        (WidgetTester tester) async {
      int checks = 0;
      final PoolEditorResult? Function() result = await openEditor(
        tester,
        existing: ExitPool(
          id: 'p',
          name: '条件池',
          regionFilter: <String>['HK'],
          sourceSubscriptionIds: <String>['sub1'],
          protocolFilter: <String>['trojan'],
          nameExcludeKeywords: <String>['IPLC'],
          excludeMultiplierAbove: 1,
        ),
        probeUrlTester: (String url) async {
          checks++;
          return (ok: true, error: null);
        },
      );
      // Conditions restored; the filter is collapsed but the
      // selected-condition tags stay visible, switch on.
      expect(find.text('地区·中国香港 HK'), findsOneWidget);
      expect(find.text('来源·机场'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('node-template-tag-region-HK')),
        findsOneWidget,
      );
      expect(find.textContaining('动态模式'), findsOneWidget);
      expect(
        find.text('走向：本机 → 本池按测速选出的节点（当前选中 香港 01）→ 目标'),
        findsOneWidget,
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey<String>('node-template-filter-toggle')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
          find.byKey(const ValueKey<String>('node-template-filter-toggle')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<Switch>(
                find.byKey(const ValueKey<String>('node-template-auto-join')))
            .value,
        isTrue,
      );
      final TextField multiplier = tester.widget<TextField>(
          find.byKey(const ValueKey<String>('node-template-multiplier')));
      expect(multiplier.controller!.text, '1');
      // Per-pool probe URL input is back (empty = follow the
      // global URL named in the hint); interval/tolerance are
      // still global-only, no inputs.
      final Finder urlField =
          find.byKey(const ValueKey<String>('pool-editor-urltest-url'));
      expect(urlField, findsOneWidget);
      expect(tester.widget<TextField>(urlField).controller!.text, '');
      expect(find.textContaining('留空跟随全局：$globalUrl'), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('pool-editor-urltest-interval')),
          findsNothing);
      expect(
          find.byKey(const ValueKey<String>('pool-editor-urltest-tolerance')),
          findsNothing);
      // Only 香港 01 is checked (2x excluded by the multiplier cap).
      expect(find.textContaining('已勾选 1 个节点'), findsOneWidget);
      await tester.ensureVisible(
        find.byKey(const ValueKey<String>('node-template-multiplier')),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey<String>('node-template-multiplier')),
        '3',
      );
      await tester.pumpAndSettle();
      // Editing a condition re-checks only the hits.
      expect(find.textContaining('已勾选 2 个节点'), findsOneWidget);
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      final ExitPool saved = result()!.pool!;
      // Auto-join on: conditions saved, not flattened to ids.
      expect(saved.excludeMultiplierAbove, 3);
      expect(saved.regionFilter, <String>['HK']);
      expect(saved.sourceSubscriptionIds, <String>['sub1']);
      expect(saved.protocolFilter, <String>['trojan']);
      expect(saved.nameExcludeKeywords, <String>['IPLC']);
      expect(saved.nodeIds, isEmpty);
      expect(saved.excludedNodeIds, isEmpty);
      // Empty URL follows global and is never checked.
      expect(saved.urltestUrl, isNull);
      expect(saved.toJson().containsKey('urltestUrl'), isFalse);
      expect(checks, 0);
    });

    testWidgets('filled URL is checked for real before saving',
        (WidgetTester tester) async {
      final List<String> checked = <String>[];
      final PoolEditorResult? Function() result = await openEditor(
        tester,
        existing: ExitPool(id: 'p', name: '池', includeAll: true),
        probeUrlTester: (String url) async {
          checked.add(url);
          return (ok: true, error: null);
        },
      );
      await tester.enterText(
        find.byKey(const ValueKey<String>('pool-editor-urltest-url')),
        poolUrl,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(checked, <String>[poolUrl]);
      expect(result()!.pool!.urltestUrl, poolUrl);
      // Membership untouched: the dynamic definition survives.
      expect(result()!.pool!.includeAll, isTrue);
      expect(result()!.pool!.nodeIds, isEmpty);
    });

    testWidgets('unreachable URL blocks saving and says so; clear then saves',
        (WidgetTester tester) async {
      int checks = 0;
      final PoolEditorResult? Function() result = await openEditor(
        tester,
        existing: ExitPool(
          id: 'p',
          name: '池',
          includeAll: true,
          urltestUrl: poolUrl,
        ),
        probeUrlTester: (String url) async {
          checks++;
          return (ok: false, error: 'HTTP 500');
        },
      );
      // Prefilled with the pool's own URL.
      final Finder urlField =
          find.byKey(const ValueKey<String>('pool-editor-urltest-url'));
      expect(tester.widget<TextField>(urlField).controller!.text, poolUrl);
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      // Sheet stays open, nothing saved, reason spelled out.
      expect(result(), isNull);
      expect(find.textContaining('测不通，未保存：HTTP 500'), findsOneWidget);
      expect(checks, 1);
      // 清空跟随全局 empties the field; saving then skips the
      // check entirely and stores follow-global.
      await tester
          .tap(find.byKey(const ValueKey<String>('pool-editor-urltest-clear')));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(urlField).controller!.text, '');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(result()!.pool!.urltestUrl, isNull);
      expect(checks, 1);
    });

    testWidgets('malformed URL is rejected without a request',
        (WidgetTester tester) async {
      int checks = 0;
      final PoolEditorResult? Function() result = await openEditor(
        tester,
        existing: ExitPool(id: 'p', name: '池', includeAll: true),
        probeUrlTester: (String url) async {
          checks++;
          return (ok: true, error: null);
        },
      );
      await tester.enterText(
        find.byKey(const ValueKey<String>('pool-editor-urltest-url')),
        'not a url',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(result(), isNull);
      expect(find.textContaining('格式不对'), findsOneWidget);
      expect(checks, 0);
    });
  });

  group('import probe-url diff dialog', () {
    const List<PoolProbeUrlDiff> diffs = <PoolProbeUrlDiff>[
      (
        poolId: 'p1',
        poolName: 'Proxy',
        poolUrl: poolUrl,
        globalUrl: globalUrl,
      ),
      (
        poolId: 'p2',
        poolName: 'Streaming',
        poolUrl: 'https://stream.example.com/generate_204',
        globalUrl: globalUrl,
      ),
    ];

    Future<void> pumpDialog(
      WidgetTester tester, {
      required void Function(String, {required bool overwrite}) onResolve,
      required void Function(Set<String>) onDone,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (BuildContext context) => TextButton(
                onPressed: () async {
                  onDone(await showProbeUrlDiffDialog(
                    context,
                    diffs: diffs,
                    onResolve: onResolve,
                  ));
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
    }

    testWidgets('per-pool overwrite/skip resolves each entry',
        (WidgetTester tester) async {
      final Map<String, bool> resolved = <String, bool>{};
      Set<String>? done;
      await pumpDialog(
        tester,
        onResolve: (String id, {required bool overwrite}) =>
            resolved[id] = overwrite,
        onDone: (Set<String> ids) => done = ids,
      );
      // Both pools listed with their own URL and the global one.
      expect(find.text('Proxy'), findsOneWidget);
      expect(find.text('Streaming'), findsOneWidget);
      expect(find.textContaining(poolUrl), findsOneWidget);
      expect(find.textContaining(globalUrl), findsOneWidget);
      // Overwrite p1 only; p2 stays skip (the default).
      await tester
          .tap(find.byKey(const ValueKey<String>('probe-diff-overwrite-p1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey<String>('probe-diff-apply')));
      await tester.pumpAndSettle();
      expect(resolved, <String, bool>{'p1': true, 'p2': false});
      expect(done, <String>{'p1'});
    });

    testWidgets('dismiss resolves all as skip (kept as imported)',
        (WidgetTester tester) async {
      final Map<String, bool> resolved = <String, bool>{};
      Set<String>? done;
      await pumpDialog(
        tester,
        onResolve: (String id, {required bool overwrite}) =>
            resolved[id] = overwrite,
        onDone: (Set<String> ids) => done = ids,
      );
      await tester
          .tap(find.byKey(const ValueKey<String>('probe-diff-dismiss')));
      await tester.pumpAndSettle();
      expect(resolved, <String, bool>{'p1': false, 'p2': false});
      expect(done, isEmpty);
    });
  });
}
