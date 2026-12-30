import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/platform/installed_apps.dart';
import 'package:skylane/ui/widgets/condition_editor.dart';

void main() {
  testWidgets('shared editor: package row uses real single-app picker',
      (WidgetTester tester) async {
    final List<ConditionRow> rows = <ConditionRow>[
      ('package_name', TextEditingController()),
      ('port', TextEditingController(text: '443')),
    ];
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: ConditionRowsEditor(
            rows: rows,
            singleApp: true,
            logic: FlowLogic.and,
            appLoader: () async => const <InstalledApp>[
              InstalledApp(
                  name: 'ChatGPT',
                  packageName: 'com.openai.chatgpt',
                  isSystem: false),
            ],
            onChanged: () {},
          ),
        ),
      ),
    );
    expect(find.textContaining('选择应用（可选'), findsOneWidget);
    expect(find.textContaining('全部命中'), findsOneWidget);
    await tester.tap(find.textContaining('选择应用（可选'));
    await tester.pumpAndSettle();
    expect(find.textContaining('手动添加包名'), findsNothing);
    await tester.tap(find.text('ChatGPT'));
    await tester.pumpAndSettle();
    expect(rows.first.$2.text, 'com.openai.chatgpt');
    expect(find.text('ChatGPT'), findsOneWidget);
    expect(conditionRowValue(rows, 'port'), '443');
  });

  testWidgets('checkable rows: unchecked excluded, note shown, toggle fires',
      (WidgetTester tester) async {
    final List<ConditionRow> rows = <ConditionRow>[
      ('protocol', TextEditingController(text: 'tls')),
    ];
    final Set<String> enabled = <String>{};
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) =>
                ConditionRowsEditor(
              rows: rows,
              allowedTypes: const <String>{'port', 'network', 'protocol'},
              enabledTypes: enabled,
              onToggleType: (String type, bool on) => setState(() {
                if (on) {
                  enabled.add(type);
                } else {
                  enabled.remove(type);
                }
              }),
              typeNotes: const <String, String>{
                'protocol': '规则判定：无法真实伪造嗅探结果',
              },
              onChanged: () {},
            ),
          ),
        ),
      ),
    );
    // Default unchecked: excluded + honesty note.
    expect(find.text('不参与'), findsOneWidget);
    expect(find.textContaining('无法真实伪造'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('trace-check-protocol')));
    await tester.pump();
    expect(enabled, contains('protocol'));
    expect(find.text('参与测试'), findsOneWidget);
    // Value retained while unchecked.
    await tester.tap(find.byKey(const ValueKey('trace-check-protocol')));
    await tester.pump();
    expect(rows.first.$2.text, 'tls');
    expect(find.text('不参与'), findsOneWidget);
  });

  test('trace checked conditions persist with honest defaults', () {
    // Default: domain + app checked; port/network/protocol not.
    expect(AppSettings().traceEnabledConditions, <String>['domain', 'app']);
    final AppSettings restored = AppSettings.fromJson(
      AppSettings(traceEnabledConditions: <String>['app', 'port']).toJson(),
    );
    expect(restored.traceEnabledConditions, <String>['app', 'port']);
    // Old state without the key falls back to defaults.
    expect(AppSettings.fromJson(<String, dynamic>{}).traceEnabledConditions,
        <String>['domain', 'app']);
  });
}
