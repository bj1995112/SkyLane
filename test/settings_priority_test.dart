/// 设置优先项回归：端口冲突统一校验（混合/局域网/Clash/SOCKS/HTTP
/// 编辑与开启、推荐值）、非法局域网端口不静默回退、混合端口
/// 0=关闭后果、定时应用全部池立即到期先确认、一键应用分开报
/// 覆盖/写死跟随、恢复默认/恢复推荐全局网址明示未测通、
/// 英文 Restore recommended settings。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/app/l10n.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/ui/pages/settings_page.dart';

RoutingProfile _poolsProfile() => RoutingProfile(
      id: 'p-url',
      name: '网址场景',
      finalPoolId: 'pool-a',
      pools: <ExitPool>[
        ExitPool(
          id: 'pool-a',
          name: 'A',
          nodeIds: const <String>['hk'],
          selectorType: SelectorType.manual,
          selectedNodeId: 'hk',
          urltestUrl: 'https://pool.example.com/generate_204',
        ),
        ExitPool(
          id: 'pool-b',
          name: 'B',
          nodeIds: const <String>['jp'],
          selectorType: SelectorType.auto,
          urltestUrl: kDefaultProbeUrl,
        ),
        ExitPool(
          id: 'pool-c',
          name: 'C',
          nodeIds: const <String>['us'],
          selectorType: SelectorType.smart,
        ),
      ],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<(AppController, EngineController)> pumpSettings(
    WidgetTester tester, {
    void Function(AppSettings settings)? tune,
    void Function(EngineController engine)? tuneEngine,
    String language = SkyLanguage.zhHans,
    DateTime Function()? clock,
  }) async {
    tester.view.physicalSize = const Size(390, 12000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final AppController controller = AppController();
    tune?.call(controller.settings);
    final EngineController engine = EngineController(
      app: controller,
      store: MemoryEngineStateStore(),
      clock: clock,
      probeUrlTester: (String url) async => (ok: true, error: null),
    );
    addTearDown(engine.dispose);
    tuneEngine?.call(engine);
    await tester.pumpWidget(
      SkyL10n(
        language: language,
        child: MaterialApp(
          home: Scaffold(
            body: SettingsPage(engine: engine, controller: controller),
          ),
        ),
      ),
    );
    await tester.pump();
    return (controller, engine);
  }

  Future<void> expandGroup(WidgetTester tester, String title) async {
    final Finder header = find.text(title).first;
    await tester.ensureVisible(header);
    await tester.pump();
    await tester.tap(header);
    await tester.pump();
  }

  Finder rowField(String title) => find.descendant(
        of: find.ancestor(
          of: find.text(title),
          matching: find.byType(SkyRow),
        ),
        matching: find.byType(TextField),
      );

  Future<void> submitField(
    WidgetTester tester,
    String title,
    String value,
  ) async {
    final Finder field = rowField(title);
    expect(field, findsOneWidget, reason: '$title 输入框');
    await tester.ensureVisible(field);
    await tester.pump();
    await tester.enterText(field, value);
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> tapRow(WidgetTester tester, String title) async {
    final Finder row = find.text(title).first;
    await tester.ensureVisible(row);
    await tester.pump();
    await tester.tap(row);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    final Finder finder = find.byKey(ValueKey<String>(key));
    expect(finder, findsOneWidget, reason: key);
    await tester.ensureVisible(finder);
    await tester.pump();
    await tester.tap(finder);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> openRecommended(WidgetTester tester, String group) async {
    await tapKey(tester, 'recommended-$group');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('recommended-confirm')),
        findsOneWidget,
        reason: '$group diff 预览');
  }

  Future<void> confirmRecommended(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey<String>('recommended-confirm')));
    await tester.pump();
    // Let the undo snackbar expire so it cannot cover later taps.
    await tester.pump(const Duration(seconds: 7));
    await tester.pumpAndSettle();
  }

  Future<void> openProbeUrlActions(WidgetTester tester) async {
    await expandGroup(tester, '测速规则');
    await tapKey(tester, 'probe-row-全局测速网址');
  }

  group('端口冲突统一校验', () {
    testWidgets('混合端口不得与局域网/Clash/SOCKS/HTTP 相同，0=关闭有说明',
        (tester) async {
      final (_, EngineController engine) = await pumpSettings(
        tester,
        tune: (AppSettings s) => s
          ..lanShareEnabled = true
          ..lanPort = 7891
          ..lanUsername = 'me'
          ..lanPassword = 'secret-lan'
          ..clashApiEnabled = true
          ..clashApiPort = 9090
          ..socksInboundPort = 1082
          ..httpInboundPort = 1083,
        tuneEngine: (EngineController e) =>
            e.setProfile(e.profile.copyWith(mixedPort: 7890)),
      );
      await expandGroup(tester, 'TUN');
      expect(find.textContaining('0=关闭'), findsOneWidget);
      expect(find.textContaining('经出口测通测速网址'), findsOneWidget);

      for (final (String value, String clash) in <(String, String)>[
        ('7891', '局域网端口'),
        ('9090', 'Clash API 端口'),
        ('1082', 'SOCKS 入站端口'),
        ('1083', 'HTTP 入站端口'),
      ]) {
        await submitField(tester, '混合入站端口', value);
        expect(find.text('混合入站端口与$clash相同，未保存'), findsOneWidget,
            reason: value);
        expect(engine.profile.mixedPort, 7890, reason: value);
      }

      await submitField(tester, '混合入站端口', '0');
      expect(engine.profile.mixedPort, 0);
      expect(find.textContaining('混合入站已关闭'), findsOneWidget);
    });

    testWidgets('局域网端口非法不静默回退，开启与改端口都查冲突，关闭时可先改',
        (tester) async {
      final (AppController controller, _) = await pumpSettings(
        tester,
        tune: (AppSettings s) => s
          ..lanShareEnabled = false
          ..lanPort = 7890
          ..clashApiEnabled = true
          ..clashApiPort = 9090
          ..socksInboundPort = 1082
          ..httpInboundPort = 1083,
        tuneEngine: (EngineController e) =>
            e.setProfile(e.profile.copyWith(mixedPort: 7890)),
      );
      final AppSettings s = controller.settings;
      await expandGroup(tester, '连接');
      // Port row is reachable while sharing is off.
      expect(rowField('局域网端口'), findsOneWidget);
      expect(find.textContaining('关闭时可先改端口'), findsOneWidget);

      // Default LAN port collides with the mixed port: enabling
      // is blocked instead of silently sharing the listener.
      await tapRow(tester, '允许局域网连接');
      expect(s.lanShareEnabled, isFalse);
      expect(find.textContaining('与混合入站端口相同，未开启'), findsOneWidget);

      // Illegal values are rejected as-is, never clamped/fallen
      // back while claiming 已保存.
      for (final String value in <String>['70000', 'abc', '0']) {
        await submitField(tester, '局域网端口', value);
        expect(find.text('局域网端口需为 1–65535 的整数，未保存'), findsOneWidget,
            reason: value);
        expect(find.textContaining('局域网端口已保存'), findsNothing,
            reason: value);
        expect(s.lanPort, 7890, reason: value);
        expect(s.lanShareEnabled, isFalse, reason: value);
      }

      for (final (String value, String clash) in <(String, String)>[
        ('7890', '混合入站端口'),
        ('9090', 'Clash API 端口'),
        ('1082', 'SOCKS 入站端口'),
        ('1083', 'HTTP 入站端口'),
      ]) {
        await submitField(tester, '局域网端口', value);
        expect(find.text('局域网端口与$clash相同，未保存'), findsOneWidget,
            reason: value);
        expect(s.lanPort, 7890, reason: value);
      }

      await submitField(tester, '局域网端口', '7891');
      expect(s.lanPort, 7891);
      expect(s.lanShareEnabled, isFalse);
      expect(find.text('局域网端口已保存，开启局域网时生效'), findsOneWidget);

      await tapRow(tester, '允许局域网连接');
      expect(s.lanShareEnabled, isTrue);

      // While on, editing into a collision is rejected too.
      await submitField(tester, '局域网端口', '7890');
      expect(find.text('局域网端口与混合入站端口相同，未保存'), findsOneWidget);
      expect(s.lanPort, 7891);
    });

    testWidgets('开启 Clash API 查冲突，端口行关闭时常显可先改', (tester) async {
      final (AppController controller, _) = await pumpSettings(
        tester,
        tune: (AppSettings s) => s
          ..lanShareEnabled = true
          ..lanPort = 7891
          ..lanUsername = 'me'
          ..lanPassword = 'secret-lan'
          ..clashApiEnabled = false
          ..clashApiPort = 7890
          ..socksInboundPort = 1082
          ..httpInboundPort = 1083,
        tuneEngine: (EngineController e) =>
            e.setProfile(e.profile.copyWith(mixedPort: 7890)),
      );
      final AppSettings s = controller.settings;
      await expandGroup(tester, '内核高级');
      expect(rowField('Clash API 端口'), findsOneWidget);

      await tapRow(tester, 'Clash API 兼容');
      expect(find.text('开启 Clash API？'), findsNothing);
      expect(s.clashApiEnabled, isFalse);
      expect(find.textContaining('Clash API 端口与混合入站端口相同，未开启'),
          findsOneWidget);

      for (final (String value, String clash) in <(String, String)>[
        ('7891', '局域网端口'),
        ('1082', 'SOCKS 入站端口'),
        ('1083', 'HTTP 入站端口'),
      ]) {
        await submitField(tester, 'Clash API 端口', value);
        expect(find.text('Clash API 端口与$clash相同，未保存'), findsOneWidget,
            reason: value);
        expect(s.clashApiPort, 7890, reason: value);
      }
      await submitField(tester, 'Clash API 端口', '70000');
      expect(find.text('Clash API 端口需为 1–65535 的整数，未保存'), findsOneWidget);
      expect(s.clashApiPort, 7890);

      await submitField(tester, 'Clash API 端口', '9090');
      expect(s.clashApiPort, 9090);
      expect(s.clashApiEnabled, isFalse);

      await tapRow(tester, 'Clash API 兼容');
      await tester.pumpAndSettle();
      expect(find.text('开启 Clash API？'), findsOneWidget);
      await tester.tap(find.text('开启'));
      await tester.pump();
      expect(s.clashApiEnabled, isTrue);
      expect(s.clashApiPort, 9090);
    });

    testWidgets('SOCKS/HTTP 入站不得与混合/局域网/Clash/彼此相同', (tester) async {
      final (AppController controller, _) = await pumpSettings(
        tester,
        tune: (AppSettings s) => s
          ..lanShareEnabled = true
          ..lanPort = 7891
          ..lanUsername = 'me'
          ..lanPassword = 'secret-lan'
          ..clashApiEnabled = true
          ..clashApiPort = 9090
          ..socksInboundPort = 0
          ..httpInboundPort = 1083,
        tuneEngine: (EngineController e) =>
            e.setProfile(e.profile.copyWith(mixedPort: 7890)),
      );
      final AppSettings s = controller.settings;
      await expandGroup(tester, '内核高级');

      for (final (String value, String clash) in <(String, String)>[
        ('7890', '混合入站端口'),
        ('7891', '局域网端口'),
        ('9090', 'Clash API 端口'),
        ('1083', 'HTTP 入站端口'),
      ]) {
        await submitField(tester, 'SOCKS 入站端口', value);
        expect(find.text('端口与$clash相同，未保存'), findsOneWidget,
            reason: value);
        expect(s.socksInboundPort, 0, reason: value);
      }
      await submitField(tester, 'SOCKS 入站端口', '1082');
      expect(s.socksInboundPort, 1082);

      await submitField(tester, 'HTTP 入站端口', '1082');
      expect(find.text('端口与SOCKS 入站端口相同，未保存'), findsOneWidget);
      expect(s.httpInboundPort, 1083);
    });
  });

  group('推荐值端口不冲突', () {
    testWidgets('连接推荐：7890 被占时局域网端口保持当前', (tester) async {
      final (AppController controller, _) = await pumpSettings(
        tester,
        tune: (AppSettings s) => s
          ..autoConnectOnBoot = true
          ..lanShareEnabled = false
          ..lanPort = 1080
          ..socksInboundPort = 7890,
        tuneEngine: (EngineController e) =>
            e.setProfile(e.profile.copyWith(mixedPort: 1081)),
      );
      await openRecommended(tester, '连接');
      expect(find.textContaining('局域网端口：1080 → 7890'), findsNothing);
      await confirmRecommended(tester);
      expect(controller.settings.lanPort, 1080);
      expect(controller.settings.lanShareEnabled, isFalse);
    });

    testWidgets('TUN 推荐：7890 被局域网占时混合端口保持当前', (tester) async {
      final (_, EngineController engine) = await pumpSettings(
        tester,
        tune: (AppSettings s) => s
          ..lanShareEnabled = true
          ..lanPort = 7890
          ..lanUsername = 'me'
          ..lanPassword = 'secret-lan'
          ..tunMtu = 1500,
        tuneEngine: (EngineController e) =>
            e.setProfile(e.profile.copyWith(mixedPort: 1081)),
      );
      await openRecommended(tester, 'TUN');
      expect(find.textContaining('混合入站端口：1081 → 7890'), findsNothing);
      await confirmRecommended(tester);
      expect(engine.profile.mixedPort, 1081);
    });

    testWidgets('内核高级推荐：9090 被 SOCKS 占时 Clash 端口保持当前',
        (tester) async {
      final (AppController controller, _) = await pumpSettings(
        tester,
        tune: (AppSettings s) => s
          ..clashApiEnabled = true
          ..clashApiPort = 9999
          ..socksInboundPort = 9090,
        tuneEngine: (EngineController e) =>
            e.setProfile(e.profile.copyWith(mixedPort: 7890)),
      );
      await openRecommended(tester, '内核高级');
      expect(find.textContaining('Clash API 端口：9999 → 9090'), findsNothing);
      await confirmRecommended(tester);
      expect(controller.settings.clashApiPort, 9999);
      expect(controller.settings.clashApiEnabled, isFalse);
      expect(controller.settings.socksInboundPort, 0);
    });

    testWidgets('一键全部推荐：预览按组顺序模拟，混合端口恢复且预览一致',
        (tester) async {
      final (AppController controller, EngineController engine) =
          await pumpSettings(
        tester,
        tune: (AppSettings s) => s
          ..lanShareEnabled = true
          ..lanPort = 7890
          ..lanUsername = 'me'
          ..lanPassword = 'secret-lan'
          ..tunMtu = 1500,
        tuneEngine: (EngineController e) =>
            e.setProfile(e.profile.copyWith(mixedPort: 1081)),
      );
      await tapKey(tester, 'recommended-all');
      await tester.pumpAndSettle();
      // 连接组先关局域网，TUN 组混合端口可恢复 7890，预览必须
      // 明示这一改动，应用结果与预览一致。
      expect(find.textContaining('混合入站端口：1081 → 7890'), findsOneWidget);
      await confirmRecommended(tester);
      expect(controller.settings.lanShareEnabled, isFalse);
      expect(engine.profile.mixedPort, 7890);
    });
  });

  group('定时应用全部池', () {
    test('预览拆分覆盖/写死跟随，到期判断与周期一致', () async {
      DateTime now = DateTime(2026, 1, 1);
      final AppController controller = AppController();
      final EngineController engine = EngineController(
        app: controller,
        store: MemoryEngineStateStore(),
        clock: () => now,
      );
      addTearDown(engine.dispose);
      engine.setProfile(_poolsProfile());

      final preview = engine.probeUrlApplyPreview;
      expect(preview.overwriteOwn, 1);
      expect(preview.pinFollowing, 1);
      expect(preview.alreadySame, 1);
      expect(preview.willCover, 2);
      expect(preview.total, 3);
      expect(engine.probeUrlScheduleWouldApplyImmediately(0), isFalse);
      expect(engine.probeUrlScheduleWouldApplyImmediately(7), isTrue,
          reason: '从未应用 = 立即到期');

      final result = engine.applyGlobalProbeUrlToAllPools();
      expect(result.overwrittenOwn, 1);
      expect(result.pinnedFollowing, 1);
      expect(result.alreadySame, 1);
      expect(engine.probeUrlScheduleWouldApplyImmediately(7), isFalse);

      now = now.add(const Duration(days: 7));
      expect(engine.probeUrlScheduleWouldApplyImmediately(7), isTrue);
      expect(engine.probeUrlScheduleWouldApplyImmediately(30), isFalse);
    });

    testWidgets('首次开启立即到期先确认，取消不开启不覆盖，确认才应用',
        (tester) async {
      final (_, EngineController engine) = await pumpSettings(
        tester,
        tuneEngine: (EngineController e) => e.setProfile(_poolsProfile()),
      );
      await openProbeUrlActions(tester);
      expect(find.textContaining('跟随全局的池会被写死'), findsOneWidget);

      await tapKey(tester, 'probe-url-schedule-7');
      await tester.pumpAndSettle();
      expect(find.textContaining('开启定时应用（每周）并立即应用'), findsOneWidget);
      expect(find.textContaining('覆盖自带网址 1 池'), findsOneWidget);
      expect(find.textContaining('写死跟随全局 1 池'), findsOneWidget);
      expect(find.textContaining('已相同 1 池'), findsOneWidget);
      expect(engine.probeUrlApplyIntervalDays, 0);
      expect(engine.profile.pools[0].urltestUrl,
          'https://pool.example.com/generate_204');
      expect(engine.profile.pools[2].urltestUrl, isNull);

      await tapKey(tester, 'probe-url-schedule-cancel');
      await tester.pumpAndSettle();
      expect(engine.probeUrlApplyIntervalDays, 0);
      expect(engine.profile.pools[0].urltestUrl,
          'https://pool.example.com/generate_204');
      expect(engine.probeUrlLastAppliedAt, isNull);

      await tapKey(tester, 'probe-url-schedule-7');
      await tester.pumpAndSettle();
      await tapKey(tester, 'probe-url-schedule-confirm');
      await tester.pumpAndSettle();
      expect(engine.probeUrlApplyIntervalDays, 7);
      expect(
        engine.profile.pools.every((p) => p.urltestUrl == kDefaultProbeUrl),
        isTrue,
      );
      expect(engine.probeUrlLastAppliedAt, isNotNull);
      expect(find.textContaining('定时应用已开启并立即应用'), findsOneWidget);

      // Not due for the longer period: changing applies directly,
      // no immediate-apply confirmation.
      await tapKey(tester, 'probe-url-schedule-30');
      await tester.pumpAndSettle();
      expect(find.textContaining('并立即应用？'), findsNothing);
      expect(engine.probeUrlApplyIntervalDays, 30);
    });

    testWidgets('改周期立即到期先确认', (tester) async {
      DateTime now = DateTime(2026, 1, 1);
      final (_, EngineController engine) = await pumpSettings(
        tester,
        clock: () => now,
        tuneEngine: (EngineController e) => e.setProfile(_poolsProfile()),
      );
      // Stamp a last apply, restore differing pools, turn the
      // weekly schedule on while not due, then let it expire.
      engine.applyGlobalProbeUrlToAllPools();
      engine.setProfile(_poolsProfile());
      engine.setProbeUrlApplyIntervalDays(7);
      await tester.pump();
      expect(engine.profile.pools[0].urltestUrl,
          'https://pool.example.com/generate_204');
      now = now.add(const Duration(days: 8));

      await openProbeUrlActions(tester);
      await tapKey(tester, 'probe-url-schedule-1');
      await tester.pumpAndSettle();
      expect(find.textContaining('开启定时应用（每天）并立即应用'), findsOneWidget);
      expect(find.textContaining('距上次应用已到期'), findsOneWidget);
      expect(find.textContaining('覆盖自带网址 1 池'), findsOneWidget);
      expect(find.textContaining('写死跟随全局 1 池'), findsOneWidget);
      expect(engine.probeUrlApplyIntervalDays, 7);

      await tapKey(tester, 'probe-url-schedule-cancel');
      await tester.pumpAndSettle();
      expect(engine.probeUrlApplyIntervalDays, 7);
      expect(engine.profile.pools[0].urltestUrl,
          'https://pool.example.com/generate_204');

      await tapKey(tester, 'probe-url-schedule-1');
      await tester.pumpAndSettle();
      await tapKey(tester, 'probe-url-schedule-confirm');
      await tester.pumpAndSettle();
      expect(engine.probeUrlApplyIntervalDays, 1);
      expect(
        engine.profile.pools.every((p) => p.urltestUrl == kDefaultProbeUrl),
        isTrue,
      );
    });

    testWidgets('一键应用弹窗分开报覆盖/写死跟随数', (tester) async {
      final (_, EngineController engine) = await pumpSettings(
        tester,
        tuneEngine: (EngineController e) => e.setProfile(_poolsProfile()),
      );
      await openProbeUrlActions(tester);
      await tapKey(tester, 'probe-url-apply-all');
      await tester.pumpAndSettle();
      expect(find.textContaining('覆盖自带网址 1 池'), findsOneWidget);
      expect(find.textContaining('写死跟随全局 1 池'), findsOneWidget);
      expect(find.textContaining('已相同 1 池'), findsOneWidget);

      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(engine.profile.pools[0].urltestUrl,
          'https://pool.example.com/generate_204');

      await tapKey(tester, 'probe-url-apply-all');
      await tester.pumpAndSettle();
      await tapKey(tester, 'probe-url-apply-confirm');
      await tester.pumpAndSettle();
      expect(
        engine.profile.pools.every((p) => p.urltestUrl == kDefaultProbeUrl),
        isTrue,
      );
      expect(find.textContaining('已应用：覆盖自带网址 1 池'), findsOneWidget);
      expect(find.textContaining('写死跟随全局 1 池'), findsOneWidget);
    });
  });

  group('全局网址恢复明示未测通', () {
    testWidgets('恢复默认说明未测通', (tester) async {
      final (AppController controller, _) = await pumpSettings(
        tester,
        tune: (AppSettings s) =>
            s.probeUrl = 'https://example.com/generate_204',
      );
      await openProbeUrlActions(tester);
      await tapKey(tester, 'probe-url-restore-default');
      expect(controller.settings.probeUrl, kDefaultProbeUrl);
      expect(find.textContaining('已恢复默认网址（未测通'), findsOneWidget);
    });

    testWidgets('恢复推荐与一键全部推荐预览说明全局网址未测通', (tester) async {
      await pumpSettings(
        tester,
        tune: (AppSettings s) => s
          ..probeUrl = 'https://example.com/generate_204'
          ..urltestIntervalMinutes = 5,
      );
      await openRecommended(tester, '测速规则');
      expect(find.textContaining('全局测速网址将恢复为默认网址，未测通'),
          findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      await tapKey(tester, 'recommended-all');
      await tester.pumpAndSettle();
      expect(find.textContaining('全局测速网址将恢复为默认网址，未测通'),
          findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
    });
  });

  group('英文恢复推荐', () {
    testWidgets('按钮与标题为 Restore recommended settings', (tester) async {
      await pumpSettings(
        tester,
        language: SkyLanguage.english,
        tune: (AppSettings s) => s.tlsSkipVerify = true,
      );
      expect(find.text('Restore recommended settings'), findsNWidgets(12));
      expect(find.text('Recommended'), findsNothing);

      await openRecommended(tester, 'TLS');
      expect(find.text('Restore recommended settings · TLS'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    });

    testWidgets('DNS 抽屉恢复推荐标题同为 Restore recommended settings',
        (tester) async {
      tester.view.physicalSize = const Size(390, 12000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final AppController controller = AppController();
      final EngineController engine = EngineController(
        app: controller,
        store: MemoryEngineStateStore(),
      );
      addTearDown(engine.dispose);
      engine.setProfile(engine.profile.copyWith(
        dns: engine.profile.dns
            .copyWith(remoteServer: 'https://example.com/dns-query'),
      ));
      await tester.pumpWidget(
        SkyL10n(
          language: SkyLanguage.english,
          child: MaterialApp(
            home: Scaffold(
              body: DnsSettingsDrawer(engine: engine, controller: controller),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Restore recommended settings'), findsWidgets);
      await openRecommended(tester, 'DNS 服务器');
      expect(find.text('Restore recommended settings · DNS 服务器'),
          findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    });
  });
}
