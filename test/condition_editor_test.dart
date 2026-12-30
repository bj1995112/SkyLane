import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/core/models.dart';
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
}
