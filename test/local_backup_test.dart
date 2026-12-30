/// 本地备份（账号与云备份里的「本地优先」）：导出文件命名、与
/// WebDAV 共用信封的往返、以及工具页抽屉里导出/导入按钮的真实
/// 接线（mock SAF 通道：saveTextFile / pickTextFile）。
library;

import 'dart:convert';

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

    test('损坏的 JSON 一律中文拒绝，不抛原始 TypeError、不静默清空', () {
      final String valid = buildBackupJson(sampleState());
      Map<String, dynamic> envelope() =>
          jsonDecode(valid) as Map<String, dynamic>;

      // 截断 / 空文件 / 根不是对象。
      for (final String bad in <String>[
        valid.substring(0, valid.length ~/ 2),
        '',
        '   \n',
        '[1,2,3]',
        '"skylane"',
        'null',
      ]) {
        expect(() => parseBackupJson(bad), throwsA(isA<WebDavException>()),
            reason: bad);
      }

      // 信封字段类型损坏：version 写成字符串/小数、state 不是对象。
      for (final Object? version in <Object?>['1', 1.5, -1, true]) {
        final Map<String, dynamic> doc = envelope()..['version'] = version;
        expect(
          () => parseBackupJson(jsonEncode(doc)),
          throwsA(predicate((Object e) =>
              e is WebDavException && e.toString().contains('损坏'))),
          reason: 'version=$version',
        );
      }
      final Map<String, dynamic> stateNotMap = envelope()..['state'] = 'oops';
      expect(() => parseBackupJson(jsonEncode(stateNotMap)),
          throwsA(isA<WebDavException>()));

      // 顶层分区类型损坏：以前会被容错读取静默当成空分区，
      // 恢复后等于把本机订阅/设置清空，必须整份拒绝。
      for (final (String, Object?) section in <(String, Object?)>[
        ('subscriptions', 'oops'),
        ('subscriptions', <Object?>[42]),
        ('manualNodes', <String, dynamic>{}),
        ('settings', <Object?>[]),
        ('activeProfile', 'oops'),
        ('favoriteNodeIds', <Object?>[42]),
        ('groupSelections', <String, dynamic>{'g': 42}),
        ('poolFavoriteNodeIds', <String, dynamic>{'p': 'oops'}),
        ('manualEnabled', 'yes'),
      ]) {
        final Map<String, dynamic> doc = envelope();
        (doc['state'] as Map<String, dynamic>)[section.$1] = section.$2;
        expect(
          () => parseBackupJson(jsonEncode(doc)),
          throwsA(predicate((Object e) =>
              e is WebDavException && e.toString().contains('损坏'))),
          reason: section.$1,
        );
      }

      // 嵌套字段类型损坏（AppSettings 的 as num? 强转）同样中文拒绝。
      final Map<String, dynamic> nested = envelope();
      ((nested['state'] as Map<String, dynamic>)['settings']
          as Map<String, dynamic>)['lanPort'] = '7890';
      expect(
        () => parseBackupJson(jsonEncode(nested)),
        throwsA(predicate(
            (Object e) => e is WebDavException && e.toString().contains('损坏'))),
      );
    });

    test('带 BOM 的备份文件（Windows 编辑器存过）仍可导入', () {
      final StoredState parsed =
          parseBackupJson('\uFEFF${buildBackupJson(sampleState())}');
      expect(parsed.subscriptions.single.name, '机场A');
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
    // Restore never adopts secrets from a backup; the password
    // lives on this device only.
    controller.settings.webdavPassword = 'super-secret';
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
    // 第一次选的是截断损坏的备份，之后换成完好文件。
    String pickedContent = importJson.substring(0, importJson.length ~/ 2);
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
            'content': pickedContent,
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
    await tester.tap(find.byKey(const ValueKey<String>('tools-group-prefs')));
    await tester.pump(const Duration(milliseconds: 300));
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

    // 导入损坏文件：中文报错、不弹覆盖确认、本机数据原样保留，
    // 按钮恢复可用（busy 已复位，下面还能再导）。
    await tester.ensureVisible(find.text('导入本地备份'));
    await tester.tap(find.text('导入本地备份'));
    await tester.pumpAndSettle();
    expect(find.text('从本地文件恢复？'), findsNothing);
    expect(find.textContaining('损坏'), findsOneWidget);
    expect(controller.subscriptions.single.name, '机场A');

    // 导入完好文件：选文件 → 覆盖确认 → 状态真被替换，
    // 本地 WebDAV 目标保留。
    pickedContent = importJson;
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
