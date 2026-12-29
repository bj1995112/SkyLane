/// 本地备份（账号与云备份里的「本地优先」）：导出文件命名、与
/// WebDAV 共用信封的往返、以及工具页抽屉里导出/导入按钮的真实
/// 接线（mock SAF 通道：saveTextFile / pickTextFile）。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/local_backup.dart';
import 'package:skylane/data/webdav_sync.dart';
import 'package:skylane/ui/pages/tools_page.dart';

StoredState sampleState() => StoredState(
      subscriptions: <Subscription>[
        Subscription(
          id: 's1',
          name: '机场A',
          url: 'https://example.com/sub?token=abc',
        ),
      ],
      settings: AppSettings(
        webdavUrl: 'https://dav.example.com/me/',
        webdavUsername: 'me',
        webdavPassword: 'super-secret',
        automationRules: <AutomationRule>[
          AutomationRule(id: 'r1', name: '到家断开', ssid: 'HomeWiFi'),
        ],
      ),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('local backup file', () {
    test('file name is timestamped skylane-backup-*.json', () {
      expect(
        localBackupFileName(DateTime(2026, 12, 29, 17, 12, 5)),
        'skylane-backup-20261229-171205.json',
      );
      expect(
        localBackupFileName(DateTime(2027, 1, 2, 3, 4, 5)),
        'skylane-backup-20270102-030405.json',
      );
    });

    test('export envelope round-trips and strips local secrets', () {
      final String json = buildBackupJson(sampleState());
      // 订阅链接在文件里（所以导出前要警告），WebDAV 密码不在。
      expect(json, contains('token=abc'));
      expect(json.contains('super-secret'), isFalse);

      final StoredState parsed = parseBackupJson(json);
      expect(parsed.subscriptions.single.name, '机场A');
      expect(parsed.settings.webdavPassword, isEmpty);
      expect(parsed.settings.automationRules.single.name, '到家断开');
      expect(backupSummary(parsed), contains('1 个订阅'));
    });

    test('import rejects non-backup files with a clear reason', () {
      expect(
        () => parseBackupJson('{"hello":1}'),
        throwsA(predicate((Object e) => e.toString().contains('格式不正确'))),
      );
    });
  });

  testWidgets('账号与云备份抽屉：本地备份导出/导入真接线', (tester) async {
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // 默认 AppStore 在测试里走不到 path_provider、落盘失败被吞，
    // 与其它 widget 测试一致；真目录落盘会让 fake-async 挂死。
    final AppController controller = AppController();
    controller.replaceState(sampleState());
    final EngineController engine =
        EngineController(app: controller, store: MemoryEngineStateStore());
    addTearDown(engine.dispose);

    // Mock SAF 通道：记录导出内容，导入时回一份带标记的备份。
    MethodCall? saveCall;
    final String importJson = buildBackupJson(StoredState(
      subscriptions: <Subscription>[
        Subscription(
          id: 's2',
          name: '导入的机场',
          url: 'https://example.com/other',
        ),
      ],
    ));
    const MethodChannel channel = MethodChannel('com.skylane.app/kernel');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
      switch (call.method) {
        case 'saveTextFile':
          saveCall = call;
          return (call.arguments as Map)['name'];
        case 'pickTextFile':
          return <String, Object?>{
            'name': 'skylane-backup-20261229-171205.json',
            'content': importJson,
          };
        default:
          return null;
      }
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ToolsPage(engine: engine, controller: controller),
        ),
      ),
    );
    await tester.pump();
    await tester.ensureVisible(find.text('账号与云备份'));
    await tester.pump();
    await tester.tap(find.text('账号与云备份'));
    await tester.pumpAndSettle();

    // 「本地优先」不再是孤零零一行字：导出/导入入口就在它下面。
    expect(find.text('本地优先'), findsOneWidget);
    expect(find.text('导出本地备份'), findsOneWidget);
    expect(find.text('导入本地备份'), findsOneWidget);

    // 导出：先警告含凭据，确认后经 SAF 通道写出可解析的备份信封。
    await tester.ensureVisible(find.text('导出本地备份'));
    await tester.tap(find.text('导出本地备份'));
    await tester.pumpAndSettle();
    expect(find.text('导出本地备份？'), findsOneWidget);
    await tester.tap(find.text('选择保存位置'));
    await tester.pumpAndSettle();
    expect(saveCall, isNotNull);
    final Map<dynamic, dynamic> args =
        saveCall!.arguments as Map<dynamic, dynamic>;
    expect(
        args['name'], matches(RegExp(r'^skylane-backup-\d{8}-\d{6}\.json$')));
    final String exported = args['content'] as String;
    expect(exported.contains('super-secret'), isFalse);
    expect(parseBackupJson(exported).subscriptions.single.name, '机场A');
    expect(find.textContaining('本地备份已导出'), findsOneWidget);

    // 导入：选文件 → 覆盖确认 → 状态真被替换，本地 WebDAV 目标保留。
    await tester.ensureVisible(find.text('导入本地备份'));
    await tester.tap(find.text('导入本地备份'));
    await tester.pumpAndSettle();
    expect(find.text('从本地文件恢复？'), findsOneWidget);
    expect(find.textContaining('skylane-backup-20261229-171205.json'),
        findsOneWidget);
    await tester.tap(find.text('覆盖恢复'));
    await tester.pumpAndSettle();
    expect(controller.subscriptions.single.name, '导入的机场');
    expect(controller.settings.webdavPassword, 'super-secret');
    expect(find.textContaining('恢复成功'), findsOneWidget);
  });
}
