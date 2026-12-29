/// Pool editor dynamic-conditions / urltest UI (extension batch).
/// Separate file: widget tests mock HttpClient, which would
/// break the real-HTTP subscription tests in extension_batch_test.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/ui/widgets/pool_editor_sheet.dart';

void main() {
  group('pool editor conditions UI', () {
    testWidgets('existing conditions + urltest params edit and save',
        (WidgetTester tester) async {
      PoolEditorResult? result;
      tester.view.physicalSize = const Size(780, 2200);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.reset);
      final ExitPool existing = ExitPool(
        id: 'p',
        name: '条件池',
        regionFilter: <String>['HK'],
        sourceSubscriptionIds: <String>['sub1'],
        protocolFilter: <String>['trojan'],
        nameExcludeKeywords: <String>['IPLC'],
        excludeMultiplierAbove: 1,
        urltestUrl: 'https://example.com/probe',
        urltestIntervalSeconds: 300,
        urltestToleranceMs: 80,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (BuildContext context) => TextButton(
                onPressed: () async {
                  result = await showPoolEditorSheet(
                    context,
                    nodes: const <PoolEditorNode>[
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
                    ],
                    existing: existing,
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
      // Prefilled from the stored pool.
      expect(find.text('来源 · 机场'), findsOneWidget);
      final TextField multiplier = tester.widget<TextField>(
          find.byKey(const ValueKey<String>('pool-editor-multiplier')));
      expect(multiplier.controller!.text, '1');
      // Only 香港 01 is a member (2x excluded by the multiplier cap).
      expect(find.textContaining('保存后池内 1 个节点'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey<String>('pool-editor-multiplier')),
        '3',
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('保存后池内 2 个节点'), findsOneWidget);
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      final ExitPool saved = result!.pool!;
      expect(saved.excludeMultiplierAbove, 3);
      expect(saved.sourceSubscriptionIds, <String>['sub1']);
      expect(saved.protocolFilter, <String>['trojan']);
      expect(saved.nameExcludeKeywords, <String>['IPLC']);
      expect(saved.urltestUrl, 'https://example.com/probe');
      expect(saved.urltestIntervalSeconds, 300);
      expect(saved.urltestToleranceMs, 80);
    });
  });
}
