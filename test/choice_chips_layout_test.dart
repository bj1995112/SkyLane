import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/l10n.dart';
import 'package:skylane/ui/widgets/common_widgets.dart';

void main() {
  testWidgets('pool sort chips stay compact on one row at 320px',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: SkyL10n(
          language: 'zh-Hans',
          child: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: <Widget>[
                  ChoiceChips(
                    options: const <String>['延迟', '名称', '地区'],
                    selected: '地区',
                    onSelected: (_) {},
                  ),
                  const Spacer(),
                  const Text('收藏置顶'),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    final List<Offset> tops = <Offset>[
      for (final String label in <String>['延迟', '名称', '地区'])
        tester.getTopLeft(find.text(label)),
    ];
    expect(tops[0].dy, tops[1].dy);
    expect(tops[1].dy, tops[2].dy);
    for (final String label in <String>['延迟', '名称', '地区']) {
      final Size size = tester.getSize(find.ancestor(
        of: find.text(label),
        matching: find.byType(InkWell),
      ));
      expect(size.width, lessThan(90), reason: '$label chip too wide');
      expect(size.height, lessThanOrEqualTo(48));
    }
    expect(tester.takeException(), isNull);
  });
}
