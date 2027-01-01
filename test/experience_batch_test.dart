/// 体验批 + 英文小项：状态色 palette 对比度、洞察 chip/电源/导航
/// 语义与 44dp、减动效、入口收敛、设置搜索定位到行（双语）、
/// 恢复推荐 diff 预览/偏离标记、语言跟随系统、QS/快捷方式/通知
/// 原生接线（源码断言；Kotlin 编译由 CI 验证）。
library;

import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/app/l10n.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'package:skylane/ui/pages/dashboard_page.dart';
import 'package:skylane/ui/pages/insights_page.dart';
import 'package:skylane/ui/pages/settings_page.dart';
import 'package:skylane/ui/pages/tools_page.dart';
import 'package:skylane/ui/widgets/numbered_nav_item.dart';

double _contrast(Color a, Color b) {
  final double la = a.computeLuminance();
  final double lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

void main() {
  group('palette status contrast', () {
    test('status colours pass WCAG AA on card + canvas in every theme', () {
      final List<SkyPalette> palettes = <SkyPalette>[
        SkyPalette.light,
        SkyPalette.dark,
        SkyPalette.indigoNight,
        SkyPalette.forest,
        SkyPalette.fromSeed(const Color(0xFF7C3AED)),
        SkyPalette.fromSeed(const Color(0xFFEA580C)),
      ];
      for (final SkyPalette palette in palettes) {
        // Card surface (alpha-blended over canvas for dark themes).
        final Color card =
            Color.alphaBlend(palette.surface, palette.background);
        for (final Color status in <Color>[
          palette.success,
          palette.warning,
          palette.danger,
        ]) {
          expect(_contrast(status, card), greaterThanOrEqualTo(4.5),
              reason: '$status on card $card');
          expect(
              _contrast(status, palette.background), greaterThanOrEqualTo(4.5),
              reason: '$status on canvas ${palette.background}');
        }
        // Latency/score helpers route through the same tones.
        expect(palette.latencyColor(10), palette.success);
        expect(palette.latencyColor(500), palette.danger);
        expect(palette.scoreColor(95), palette.success);
        expect(palette.scoreColor(10), palette.danger);
      }
    });

    test('no UI code uses the legacy shared status constants', () {
      final RegExp legacy = RegExp(
          r'AppColors\.(success|warning|danger|latencyColor|scoreColor|lossColor)\b');
      for (final File file in Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((File f) => f.path.endsWith('.dart'))) {
        if (file.path.endsWith('app_theme.dart')) continue;
        expect(legacy.hasMatch(file.readAsStringSync()), isFalse,
            reason: '${file.path} must use context.palette status colours');
      }
    });
  });

  group('language follow-system', () {
    test('resolve: system follows platform, explicit wins', () {
      expect(SkyLanguage.normalize('system'), 'system');
      expect(
          SkyLanguage.resolve('system', const Locale('zh', 'CN')), 'zh-Hans');
      expect(SkyLanguage.resolve('system', const Locale('en', 'US')), 'en');
      expect(SkyLanguage.resolve('system', const Locale('fr')), 'en');
      expect(SkyLanguage.resolve('en', const Locale('zh')), 'en');
      expect(SkyLanguage.resolve('zh-Hans', const Locale('en')), 'zh-Hans');
      expect(SkyLanguage.localeOf('system', const Locale('en')),
          const Locale('en'));
    });

    test('system persists through settings JSON + setLanguage', () {
      final AppSettings settings = AppSettings(language: 'system');
      expect(AppSettings.fromJson(settings.toJson()).language, 'system');
      final AppController controller = AppController();
      controller.setLanguage('system');
      expect(controller.settings.language, 'system');
      controller.setLanguage('bogus');
      expect(controller.settings.language, 'zh-Hans');
    });
  });

  group('reduced motion', () {
    testWidgets('AppMotion.effective zeroes under disableAnimations',
        (WidgetTester tester) async {
      late Duration normal;
      late Duration reduced;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (BuildContext context) {
              normal = AppMotion.effective(context, AppMotion.standard);
              return MediaQuery(
                data: MediaQuery.of(context).copyWith(disableAnimations: true),
                child: Builder(
                  builder: (BuildContext inner) {
                    reduced = AppMotion.effective(inner, AppMotion.standard);
                    expect(inner.reduceMotion, isTrue);
                    return const SizedBox.shrink();
                  },
                ),
              );
            },
          ),
        ),
      );
      expect(normal, AppMotion.standard);
      expect(reduced, Duration.zero);
    });
  });

  group('semantics', () {
    testWidgets('nav item announces current page', (tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Column(
              children: <Widget>[
                NumberedNavItem(
                  number: '01',
                  label: '首页',
                  icon: Icons.home_outlined,
                  selected: true,
                  onTap: () {},
                ),
                NumberedNavItem(
                  number: '04',
                  label: '洞察',
                  icon: Icons.insights_outlined,
                  selected: false,
                  onTap: () {},
                ),
              ],
            ),
          ),
        ),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('首页')),
        matchesSemantics(
          label: '首页',
          isButton: true,
          isSelected: true,
          hasSelectedState: true,
          hasTapAction: true,
        ),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('洞察')),
        matchesSemantics(
          label: '洞察',
          isButton: true,
          isSelected: false,
          hasSelectedState: true,
          hasTapAction: true,
        ),
      );
      handle.dispose();
    });

    testWidgets('power button is a toggled switch-like button', (tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      tester.view.physicalSize = const Size(390, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final AppController controller = AppController();
      final EngineController engine =
          EngineController(app: controller, store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      controller.setHomeConnectionCollapsed(false);
      int toggles = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: DashboardPage(
              engine: engine,
              controller: controller,
              exits: const [],
              selectedExit: null,
              onToggleConnection: () async => toggles++,
              onExitSelected: (_) {},
            ),
          ),
        ),
      );
      await tester.pump();
      final Finder power = find.bySemanticsLabel('连接');
      expect(power, findsOneWidget);
      expect(
        tester.getSemantics(power),
        matchesSemantics(
          label: '连接',
          isButton: true,
          hasToggledState: true,
          isToggled: false,
          hasTapAction: true,
        ),
      );
      // Semantic tap action really toggles.
      tester.semantics.tap(find.semantics.byLabel('连接'));
      await tester.pump();
      expect(toggles, 1);
      await tester.pump(const Duration(seconds: 6));
      handle.dispose();
    });

    testWidgets('insights filter chips: semantics + 44dp target',
        (tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      tester.view.physicalSize = const Size(900, 2600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final EngineController engine =
          EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      final String poolName = engine.profile.pools.first.name;
      engine.debugIngestKernelEvent(
        KernelConnectionsEvent(<KernelConnectionEvent>[
          KernelConnectionEvent(
            type: 0,
            id: 'a',
            uplinkDelta: 10,
            downlinkDelta: 20,
            outbound: poolName,
            outboundType: 'selector',
            rule: '',
            domain: 'a.example.com',
            destination: 'a.example.com:443',
            network: 'tcp',
          ),
        ]),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(body: InsightsPage(engine: engine)),
        ),
      );
      await tester.pump();
      // 现在卡默认折叠：展开看完整内容（外部跳转已展开时不误折）。
      if (find
          .byKey(const ValueKey<String>('insights-now-summary'))
          .evaluate()
          .isNotEmpty) {
        await tester
            .tap(find.byKey(const ValueKey<String>('insights-now-fold')));
        await tester.pump();
      }
      await tester.tap(find.text('连接 1'));
      await tester.pump();
      // Filters are collapsed by default behind a summary row
      // that still shows the current route/sort.
      expect(find.textContaining('筛选：全部去向'), findsOneWidget);
      expect(find.bySemanticsLabel('全部去向'), findsNothing);
      await tester.tap(find.textContaining('筛选：全部去向'));
      await tester.pump();
      final Finder chip = find.bySemanticsLabel('全部去向');
      expect(chip, findsOneWidget);
      expect(
        tester.getSemantics(chip),
        matchesSemantics(
          label: '全部去向',
          isButton: true,
          isSelected: true,
          hasSelectedState: true,
          hasTapAction: true,
        ),
      );
      expect(tester.getSize(chip).height, greaterThanOrEqualTo(44));
      // Chip shrink-wraps its label instead of stretching across
      // the whole Wrap row.
      expect(tester.getSize(chip).width, lessThan(200));
      final Finder tcp = find.bySemanticsLabel('TCP');
      expect(tester.getSize(tcp).height, greaterThanOrEqualTo(44));
      tester.semantics.tap(find.semantics.byLabel('TCP'));
      await tester.pump();
      expect(
        tester.getSemantics(find.bySemanticsLabel('TCP')),
        matchesSemantics(
          label: 'TCP',
          isButton: true,
          isSelected: true,
          hasSelectedState: true,
          hasTapAction: true,
        ),
      );
      handle.dispose();
    });
  });

  group('settings search locate + recommended diff', () {
    Future<(AppController, EngineController)> pumpSettings(
      WidgetTester tester, {
      Size size = const Size(390, 900),
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final AppController controller = AppController();
      final EngineController engine =
          EngineController(app: controller, store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SettingsPage(engine: engine, controller: controller),
          ),
        ),
      );
      await tester.pump();
      return (controller, engine);
    }

    testWidgets('English query finds row, tap locates + highlights it',
        (tester) async {
      await pumpSettings(tester);
      await tester.enterText(find.byType(TextField).first, 'log level');
      await tester.pump();
      final Finder result =
          find.byKey(const ValueKey<String>('settings-locate-日志级别'));
      expect(result, findsOneWidget);
      await tester.tap(result);
      await tester.pumpAndSettle();
      // The exact row is on screen (scrolled into view).
      expect(find.text('日志级别'), findsWidgets);
      final Rect rowRect = tester.getRect(find.text('日志级别').last);
      expect(rowRect.top, greaterThanOrEqualTo(0));
      expect(rowRect.bottom, lessThanOrEqualTo(900));
    });

    testWidgets('Chinese query also matches English-titled rows',
        (tester) async {
      await pumpSettings(tester);
      await tester.enterText(find.byType(TextField).first, '证书');
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('settings-locate-TLS 全局指纹')),
        findsOneWidget,
      );
      await tester.enterText(find.byType(TextField).first, 'certificate');
      await tester.pump();
      // Fingerprint row keywords carry the English term too via
      // group keywords; the TLS group stays visible.
      expect(find.text('TLS'), findsWidgets);
    });

    testWidgets('diff preview: cancel keeps values, confirm applies',
        (tester) async {
      final (AppController controller, EngineController engine) =
          await pumpSettings(tester, size: const Size(390, 4000));
      controller.updateSettings((AppSettings s) => s.tunMtu = 1500);
      await tester.pump();
      // Deviation marker on the TUN group header.
      expect(find.textContaining('偏离推荐'), findsWidgets);
      final Finder button =
          find.byKey(const ValueKey<String>('recommended-TUN'));
      await tester.ensureVisible(button);
      await tester.pump();
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.textContaining('TUN MTU：1500 → 9000'), findsOneWidget);
      // Cancel: nothing changes.
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(controller.settings.tunMtu, 1500);
      // Confirm: applies.
      await tester.tap(button);
      await tester.pumpAndSettle();
      await tester
          .tap(find.byKey(const ValueKey<String>('recommended-confirm')));
      await tester.pump();
      expect(controller.settings.tunMtu, 9000);
      expect(engine.profile.tunEnabled, isTrue);
      await tester.pump(const Duration(seconds: 7));
      await tester.pumpAndSettle();
    });

    testWidgets('already-recommended group says so, no dialog', (tester) async {
      await pumpSettings(tester, size: const Size(390, 4000));
      final Finder button =
          find.byKey(const ValueKey<String>('recommended-内核'));
      await tester.ensureVisible(button);
      await tester.pump();
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey<String>('recommended-confirm')),
          findsNothing);
      expect(find.textContaining('已是推荐'), findsWidgets);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    });
  });

  group('entry convergence', () {
    testWidgets('tools has no duplicate DNS entry; settings keeps it',
        (tester) async {
      tester.view.physicalSize = const Size(390, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final AppController controller = AppController();
      final EngineController engine =
          EngineController(app: controller, store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: ToolsPage(engine: engine, controller: controller),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('DNS 设置'), findsNothing);
      // 工具页全折叠：展开后入口才出现。
      expect(find.text('网络诊断'), findsNothing);
      await tester.tap(find.byKey(const ValueKey<String>('tools-group-diag')));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('网络诊断'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey<String>('tools-group-prefs')));
      await tester.pump(const Duration(milliseconds: 300));
      // Language row offers follow-system.
      expect(find.text('语言'), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SettingsPage(engine: engine, controller: controller),
          ),
        ),
      );
      await tester.pump();
      await tester.enterText(find.byType(TextField).first, 'dns');
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('settings-locate-DNS 设置')),
        findsOneWidget,
      );
    });
  });

  group('native wiring (source assertions)', () {
    String read(String path) => File(path).readAsStringSync();

    test('QS tile + shortcuts + toggle activity declared', () {
      final String manifest = read('android/app/src/main/AndroidManifest.xml');
      expect(manifest, contains('SkyLaneTileService'));
      expect(manifest, contains('BIND_QUICK_SETTINGS_TILE'));
      expect(manifest, contains('ToggleActivity'));
      // ToggleActivity must stay unexported: any app starting it
      // directly would silently toggle the VPN. The static
      // shortcut still works (system dispatches it as the
      // publishing package), so exported=true is never needed.
      final int toggleStart = manifest.indexOf('.ToggleActivity');
      final String toggleDecl =
          manifest.substring(toggleStart, toggleStart + 400);
      expect(toggleDecl, contains('android:exported="false"'));
      expect(manifest, contains('android.app.shortcuts'));
      final String shortcuts =
          read('android/app/src/main/res/xml/shortcuts.xml');
      expect(shortcuts, contains('ToggleActivity'));
      expect(shortcuts, contains('skylane_launch_action'));
      final String tile = read(
          'android/app/src/main/kotlin/com/skylane/app/SkyLaneTileService.kt');
      expect(tile, contains('VpnToggle.toggle'));
      expect(tile, contains('STATE_ACTIVE'));
    });

    test('notification carries exit/mode/rate/chronometer/actions', () {
      final String service = read(
          'android/app/src/kernel/kotlin/com/skylane/app/SkyLaneVpnService.kt');
      expect(service, contains('EXTRA_EXIT_NAME'));
      expect(service, contains('setUsesChronometer(true)'));
      expect(service, contains('formatRate(KernelState.downlinkBps)'));
      expect(service, contains('"断开"'));
      expect(service, contains('"打开"'));
      expect(service, contains('updateNotification()'));
    });

    test('engine labels feed the notification', () {
      final AppController controller = AppController();
      final EngineController engine =
          EngineController(app: controller, store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      expect(engine.notificationModeLabel, contains('规则'));
      expect(engine.notificationExitLabel, isNotEmpty);
    });
  });
}
