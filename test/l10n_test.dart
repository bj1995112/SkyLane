/// English language: normalization, dictionary, persistence and
/// shared-widget rendering. Chinese stays the default.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/l10n.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/ui/widgets/common_widgets.dart';
import 'temp_dir_cleanup.dart';

void main() {
  group('SkyLanguage', () {
    test('defaults to Simplified Chinese, en opts in', () {
      expect(SkyLanguage.normalize(null), 'zh-Hans');
      expect(SkyLanguage.normalize('zh-Hans'), 'zh-Hans');
      expect(SkyLanguage.normalize('fr'), 'zh-Hans');
      expect(SkyLanguage.normalize('en'), 'en');
      expect(SkyLanguage.localeOf('en'), const Locale('en'));
      expect(SkyLanguage.localeOf(null).languageCode, 'zh');
    });

    test('settings round-trip, legacy JSON defaults to Chinese', () {
      expect(AppSettings().language, 'zh-Hans');
      expect(
          AppSettings.fromJson(const <String, dynamic>{}).language, 'zh-Hans');
      final AppSettings en = AppSettings(language: 'en');
      expect(AppSettings.fromJson(en.toJson()).language, 'en');
      expect(
        AppSettings.fromJson(const <String, dynamic>{'language': 'xx'})
            .language,
        'zh-Hans',
      );
    });

    test('setLanguage persists through the store', () async {
      final Directory dir =
          await Directory.systemTemp.createTemp('skylane-l10n-');
      addTearDown(() => dir.deleteTemp());
      final AppController controller =
          AppController(store: AppStore(directory: dir));
      expect(controller.settings.language, 'zh-Hans');
      controller.setLanguage('en');
      await controller.flushSaves();
      final StoredState loaded = await AppStore(directory: dir).load();
      expect(loaded.settings.language, 'en');
      controller.setLanguage('bogus');
      expect(controller.settings.language, 'zh-Hans');
    });
  });

  group('SkyL10n rendering', () {
    Widget harness(String language) => MaterialApp(
          theme: AppTheme.light(),
          home: SkyL10n(
            language: language,
            child: const Scaffold(
              body: PageHeader(
                number: '05',
                title: '工具',
                subtitle: '检测、解析、系统状态与偏好设置',
              ),
            ),
          ),
        );

    testWidgets('Chinese by default', (WidgetTester tester) async {
      await tester.pumpWidget(harness('zh-Hans'));
      expect(find.text('工具'), findsOneWidget);
      expect(find.text('Tools'), findsNothing);
    });

    testWidgets('English translates shared labels, falls back safely',
        (WidgetTester tester) async {
      await tester.pumpWidget(harness('en'));
      expect(find.text('Tools'), findsOneWidget);
      expect(
        find.text('Checks, DNS, system status & preferences'),
        findsOneWidget,
      );
      const SkyL10n l10n = SkyL10n(language: 'en', child: SizedBox.shrink());
      expect(l10n.tr('首页'), 'Home');
      expect(l10n.tr('未翻译的长文案'), '未翻译的长文案');
      expect(l10n.pick('中文', 'English'), 'English');
    });
  });
}
