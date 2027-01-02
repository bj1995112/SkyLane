/// 设置页推荐收敛：顶部「一键全部推荐」一次应用全部组（diff 预览
/// 确认后一次应用、一次撤销），组头只留小字「恢复推荐」+ 偏离
/// 标记。每组恢复 (main settings + DNS
/// drawer sub-groups) applies that group's recommended defaults
/// through the real save paths, dangerous switches only turn
/// off, secrets/lists survive, and the snackbar undo restores
/// the exact pre-apply values.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/home_cards.dart';
import 'package:skylane/ui/pages/settings_page.dart';
import 'package:skylane/ui/widgets/card_system.dart';

Finder _recommended(String group) =>
    find.byKey(ValueKey<String>('recommended-$group'));

Future<void> _tapRecommended(WidgetTester tester, String group) async {
  final Finder button = _recommended(group);
  expect(button, findsOneWidget, reason: '$group 恢复推荐小字');
  await tester.ensureVisible(button);
  await tester.pump();
  await tester.tap(button);
  await tester.pumpAndSettle();
  // Diff preview first: nothing applies until confirmed.
  final Finder confirm =
      find.byKey(const ValueKey<String>('recommended-confirm'));
  expect(confirm, findsOneWidget, reason: '$group diff 预览');
  await tester.tap(confirm);
  await tester.pump();
  // Applied confirmation with undo is shown; let it expire so it
  // cannot cover the next group's button.
  expect(find.textContaining('已应用推荐设置'), findsOneWidget);
  expect(find.text('撤销'), findsOneWidget);
  await tester.pump(const Duration(seconds: 7));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pumpSettings(
    WidgetTester tester,
    AppController controller,
    EngineController engine,
  ) async {
    tester.view.physicalSize = const Size(390, 12000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsPage(engine: engine, controller: controller),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('每个设置组恢复推荐应用推荐值，危险开关只关不打开', (tester) async {
    final AppController controller = AppController();
    final AppSettings s = controller.settings;
    // Drive every group away from its recommended values.
    s
      ..connectProbeEnabled = false
      ..urltestIntervalMinutes = 5
      ..urltestToleranceMs = 0
      ..smartUrltestIntervalSeconds = 60
      ..smartUrltestToleranceMs = 0
      ..manualFailoverEnabled = false
      ..failoverCheckIntervalSeconds = 60
      ..loadBalanceCheckIntervalSeconds = 60
      ..loadBalanceToleranceMs = 0
      ..probeUrl = 'https://example.com/generate_204'
      ..trafficRefreshSeconds = 10
      ..backgroundTrafficStatsSeconds = 0
      ..homeAnimation = 'stopAfter'
      ..connectionOrbStyle = 'earthRoute'
      ..connectionOrbColor = 0xFF0D9488
      ..connectionOrbSpeedPercent = 150
      ..connectionOrbParticles = false
      ..verboseCoreLogs = true
      ..autoConnectOnBoot = true
      ..killSwitchEnabled = false
      ..lanShareEnabled = true
      ..lanPort = 1080
      ..lanAuthEnabled = true
      ..lanUsername = 'me'
      ..lanPassword = 'secret-lan'
      ..perAppMode = 'exclude'
      ..tunMtu = 1500
      ..dnsLeakProtection = false
      ..ipv6Mode = 'direct'
      ..ipv6LeakProtection = false
      ..webrtcLeakProtection = true
      ..sniffEnabled = false
      ..cacheFileEnabled = false
      ..clashApiEnabled = true
      ..clashApiPort = 9999
      ..clashApiSecret = 'secret-clash'
      ..multiplexEnabled = true
      ..multiplexProtocol = 'smux'
      ..tcpFastOpen = true
      ..udpFragment = true
      ..tlsFragment = 'record'
      ..networkStrategy = 'hybrid'
      ..brutalUpMbps = 100
      ..brutalDownMbps = 200
      ..connectTimeoutSeconds = 9
      ..sniffTimeoutMs = 900
      ..socksInboundPort = 1082
      ..httpInboundPort = 1083
      ..tlsSkipVerify = true
      ..tlsFingerprint = 'chrome'
      ..autoCheckUpdate = false
      ..rulesetAutoUpdate = false
      ..rulesetAutoUpdateIntervalHours = 24
      ..rulesetDownloadViaProxy = false
      ..askImportScope = false;
    s.perAppPackages.add('com.example.bank');
    // 首页每卡折叠/展开样式偏离推荐（右上角样式菜单选择）。
    controller
        .setHomeTrafficCollapsedStyle(HomeTrafficCollapsedStyle.dualRings);
    controller.setHomeCardCollapsedStyle(
        HomeCards.connection, HomeCardCollapsedStyle.connectionF);
    controller.setHomeCardExpandedStyle(
        HomeCards.exit, HomeCardExpandedStyle.compact);
    controller.setHomeCardExpandedStyle(
        HomeCards.network, HomeCardExpandedStyle.compact);
    final EngineController engine =
        EngineController(app: controller, store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    engine.setProfile(engine.profile.copyWith(
      tunEnabled: false,
      mixedPort: 1081,
      blockQuic: true,
      logLevel: 'debug',
    ));

    await pumpSettings(tester, controller, engine);

    // 测速规则 -> 默认值（连接后测开 / 五模式间隔容差 / 默认网址）；
    // 内核日志不在此组，详细日志保持原样（日志组才管）。
    await _tapRecommended(tester, '测速规则');
    expect(s.connectProbeEnabled, isTrue);
    expect(s.urltestIntervalMinutes, 15);
    expect(s.urltestToleranceMs, 50);
    expect(s.smartUrltestIntervalSeconds, 450);
    expect(s.smartUrltestToleranceMs, 100);
    expect(s.manualFailoverEnabled, isTrue);
    expect(s.failoverCheckIntervalSeconds, 120);
    expect(s.loadBalanceCheckIntervalSeconds, 120);
    expect(s.loadBalanceToleranceMs, 50);
    expect(s.probeUrl, kDefaultProbeUrl);
    expect(s.verboseCoreLogs, isTrue);

    // 显示与省电 -> 流量刷新 2s / 后台统计 60s / 动画一直播放 /
    // 连接圆环彩虹粒子 · 默认色 · 1× · 粒子开。
    await _tapRecommended(tester, '显示与省电');
    expect(s.trafficRefreshSeconds, 2);
    expect(s.backgroundTrafficStatsSeconds, 60);
    expect(s.homeAnimation, 'always');
    expect(s.connectionOrbStyle, 'rainbowParticles');
    expect(s.connectionOrbColor, 0xFF5B4BDB);
    expect(s.connectionOrbSpeedPercent, 100);
    expect(s.connectionOrbParticles, isTrue);
    // 首页样式回推荐：流量四格、连接状态主行、其余单行摘要、展开标准。
    expect(controller.homeTrafficCollapsedStyle,
        HomeTrafficCollapsedStyle.fiveTiles);
    expect(controller.homeCardCollapsedStyle(HomeCards.connection),
        HomeCardCollapsedStyle.connectionE);
    expect(controller.homeCardExpandedStyle(HomeCards.exit),
        HomeCardExpandedStyle.standard);
    expect(controller.homeCardExpandedStyle(HomeCards.network),
        HomeCardExpandedStyle.standard);

    // 连接 -> 自连关 / 严格路由开 / 局域网关，凭据保留。
    await _tapRecommended(tester, '连接');
    expect(s.autoConnectOnBoot, isFalse);
    expect(s.killSwitchEnabled, isTrue);
    expect(s.lanShareEnabled, isFalse);
    expect(s.lanPort, 7890);
    // LAN auth is mandatory: recommendation keeps it on even
    // while sharing itself is turned off.
    expect(s.lanAuthEnabled, isTrue);
    expect(s.lanUsername, 'me');
    expect(s.lanPassword, 'secret-lan');

    // 分应用 -> 全部进隧道，已选列表保留。
    await _tapRecommended(tester, '分应用与 Wi-Fi');
    expect(s.perAppMode, 'off');
    expect(s.perAppPackages, <String>['com.example.bank']);

    // TUN -> 开 / MTU 9000（推荐）/ 混合端口默认。
    await _tapRecommended(tester, 'TUN');
    expect(engine.profile.tunEnabled, isTrue);
    expect(s.tunMtu, 9000);
    expect(engine.profile.mixedPort, 7890);

    // 防泄漏 -> 均衡预设（推荐/默认）: DNS+IPv6 进隧道+QUIC 拦截，WebRTC 关。
    s
      ..dnsLeakProtection = false
      ..ipv6Mode = 'direct'
      ..webrtcLeakProtection = true;
    engine.setProfile(engine.profile.copyWith(blockQuic: true));
    await tester.pump();
    await _tapRecommended(tester, '防泄漏');
    expect(s.leakPresetName(engine.profile.blockQuic), 'balanced');
    expect(s.dnsLeakProtection, isTrue);
    expect(s.ipv6Mode, 'tunnel');
    expect(s.webrtcLeakProtection, isFalse);
    expect(engine.profile.blockQuic, isTrue);
    expect(engine.profile.tunEnabled, isTrue);

    // 内核 -> 协议嗅探开。
    s.sniffEnabled = false;
    await tester.pump();
    await _tapRecommended(tester, '内核');
    expect(s.sniffEnabled, isTrue);

    // 内核高级 (starts folded; header button still applies) ->
    // 默认值，Clash API 关且密钥保留，入站全关。
    expect(find.text('内核缓存文件'), findsNothing);
    await _tapRecommended(tester, '内核高级');
    expect(s.cacheFileEnabled, isTrue);
    expect(s.clashApiEnabled, isFalse);
    expect(s.clashApiPort, 9090);
    expect(s.clashApiSecret, 'secret-clash');
    expect(s.multiplexEnabled, isFalse);
    expect(s.multiplexProtocol, 'h2mux');
    expect(s.tcpFastOpen, isFalse);
    expect(s.udpFragment, isFalse);
    expect(s.tlsFragment, '');
    expect(s.networkStrategy, '');
    expect(s.brutalUpMbps, 0);
    expect(s.brutalDownMbps, 0);
    expect(s.connectTimeoutSeconds, 0);
    expect(s.sniffTimeoutMs, 0);
    expect(s.socksInboundPort, 0);
    expect(s.httpInboundPort, 0);

    // 日志 -> Info / 详细关。
    s.verboseCoreLogs = true;
    engine.setProfile(engine.profile.copyWith(logLevel: 'trace'));
    await tester.pump();
    await _tapRecommended(tester, '日志与级别');
    expect(s.verboseCoreLogs, isFalse);
    expect(engine.profile.logLevel, 'info');

    // TLS -> 跳过证书验证关 / 指纹跟随节点。
    await _tapRecommended(tester, 'TLS');
    expect(s.tlsSkipVerify, isFalse);
    expect(s.tlsFingerprint, '');

    // 更新 -> 自动检查开 / 规则集每周（推荐）/ 走代理下载。
    await _tapRecommended(tester, '更新');
    expect(s.autoCheckUpdate, isTrue);
    expect(s.rulesetAutoUpdate, isTrue);
    expect(s.rulesetAutoUpdateIntervalHours, 168);
    expect(s.rulesetDownloadViaProxy, isTrue);

    // 订阅与关于 -> 导入时询问范围开。
    await _tapRecommended(tester, '订阅与关于');
    expect(s.askImportScope, isTrue);
  });

  testWidgets('恢复推荐可撤销，恢复应用前的值', (tester) async {
    final AppController controller = AppController();
    controller.settings
      ..tlsSkipVerify = true
      ..tlsFingerprint = 'firefox'
      ..tunMtu = 1420;
    final EngineController engine =
        EngineController(app: controller, store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    engine.setProfile(engine.profile.copyWith(
      tunEnabled: false,
      mixedPort: 1081,
    ));
    await pumpSettings(tester, controller, engine);

    await tester.ensureVisible(_recommended('TLS'));
    await tester.pump();
    await tester.tap(_recommended('TLS'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('recommended-confirm')));
    await tester.pump();
    expect(controller.settings.tlsSkipVerify, isFalse);
    expect(controller.settings.tlsFingerprint, '');

    // Let the snackbar finish sliding in before tapping undo.
    await tester.pumpAndSettle();
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(controller.settings.tlsSkipVerify, isTrue);
    expect(controller.settings.tlsFingerprint, 'firefox');
    expect(find.textContaining('已撤销'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    // Profile-level values undo too (TUN 开关/端口 + MTU).
    await tester.ensureVisible(_recommended('TUN'));
    await tester.pump();
    await tester.tap(_recommended('TUN'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('recommended-confirm')));
    await tester.pump();
    expect(engine.profile.tunEnabled, isTrue);
    expect(engine.profile.mixedPort, 7890);
    expect(controller.settings.tunMtu, 9000);

    // Let the snackbar finish sliding in before tapping undo.
    await tester.pumpAndSettle();
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(engine.profile.tunEnabled, isFalse);
    expect(engine.profile.mixedPort, 1081);
    expect(controller.settings.tunMtu, 1420);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    // 首页折叠/展开样式：恢复推荐回默认，撤销恢复原选择，
    // 差异预览里逐卡列明。
    controller
        .setHomeTrafficCollapsedStyle(HomeTrafficCollapsedStyle.miniRiver);
    controller.setHomeCardCollapsedStyle(
        HomeCards.network, HomeCardCollapsedStyle.tiles);
    controller.setHomeCardExpandedStyle(
        HomeCards.connection, HomeCardExpandedStyle.compact);
    await tester.pump();
    await tester.ensureVisible(_recommended('显示与省电'));
    await tester.pump();
    await tester.tap(_recommended('显示与省电'));
    await tester.pumpAndSettle();
    expect(find.textContaining('首页流量卡样式'), findsOneWidget);
    expect(find.textContaining('深色迷你河流'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey<String>('recommended-confirm')));
    await tester.pump();
    expect(controller.homeTrafficCollapsedStyle,
        HomeTrafficCollapsedStyle.fiveTiles);
    expect(controller.homeCardCollapsedStyle(HomeCards.network),
        HomeCardCollapsedStyle.line);
    expect(controller.homeCardExpandedStyle(HomeCards.connection),
        HomeCardExpandedStyle.standard);
    await tester.pumpAndSettle();
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(controller.homeTrafficCollapsedStyle,
        HomeTrafficCollapsedStyle.miniRiver);
    expect(controller.homeCardCollapsedStyle(HomeCards.network),
        HomeCardCollapsedStyle.tiles);
    expect(controller.homeCardExpandedStyle(HomeCards.connection),
        HomeCardExpandedStyle.compact);
  });

  testWidgets('DNS 抽屉每组恢复推荐 + 高级组撤销', (tester) async {
    tester.view.physicalSize = const Size(390, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final AppController controller = AppController();
    final AppSettings s = controller.settings;
    s
      ..dnsSegment = 'custom'
      ..dnsRespectRules = false
      ..dnsFallbackFilter = true
      ..dnsLeakProtection = false
      ..dnsReverseMapping = true
      ..dnsOptimisticCache = true
      ..dnsDisableExpire = true
      ..cacheStoreDns = true
      ..dnsCacheCapacity = 4096
      ..dnsEcsSubnet = '1.2.3.0/24'
      ..dnsQueryTimeoutSeconds = 3
      ..nodeDomainResolverDirectDoh = true;
    final EngineController engine =
        EngineController(app: controller, store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    engine.setProfile(engine.profile.copyWith(
      dns: const DnsSettings(
        remoteServer: 'doh.example.com',
        remotePath: '/custom',
        directServer: 'doh.pub',
        directPath: '/custom',
        strategy: 'ipv6_only',
        fakeIpEnabled: false,
      ),
    ));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: <Widget>[
              DnsSettingsDrawer(engine: engine, controller: controller),
            ],
          ),
        ),
      ),
    );
    await tester.pump();

    // 服务器 -> 默认真 DoH + 默认路径，段位回境外。
    await _tapRecommended(tester, 'DNS 服务器');
    expect(engine.profile.dns.remoteServer, kDefaultRemoteDnsServer);
    expect(engine.profile.dns.remotePath, '/dns-query');
    expect(engine.profile.dns.directServer, kDefaultDirectDnsServer);
    expect(engine.profile.dns.directPath, '/dns-query');
    expect(s.dnsSegment, 'remote');

    // 解析策略 -> 优先 IPv4 / FakeIP 开 / 遵循规则 / 回退自动。
    await _tapRecommended(tester, '解析策略');
    expect(engine.profile.dns.strategy, 'prefer_ipv4');
    expect(engine.profile.dns.fakeIpEnabled, isTrue);
    expect(s.dnsRespectRules, isTrue);
    expect(s.dnsFallbackFilter, isNull);

    // 泄漏防护 -> DNS 劫持开。
    await _tapRecommended(tester, 'DNS 泄漏防护');
    expect(s.dnsLeakProtection, isTrue);

    // 高级 -> 全部默认，然后撤销恢复。
    await tester.ensureVisible(_recommended('DNS 高级'));
    await tester.pump();
    await tester.tap(_recommended('DNS 高级'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('recommended-confirm')));
    await tester.pump();
    expect(s.dnsReverseMapping, isFalse);
    expect(s.dnsOptimisticCache, isFalse);
    expect(s.dnsDisableCache, isFalse);
    expect(s.dnsDisableExpire, isFalse);
    expect(s.cacheStoreDns, isFalse);
    expect(s.dnsCacheCapacity, 0);
    expect(s.dnsEcsSubnet, '');
    expect(s.dnsQueryTimeoutSeconds, 0);
    expect(s.nodeDomainResolverDirectDoh, isFalse);

    // Let the snackbar finish sliding in before tapping undo.
    await tester.pumpAndSettle();
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(s.dnsReverseMapping, isTrue);
    expect(s.dnsOptimisticCache, isTrue);
    expect(s.dnsDisableExpire, isTrue);
    expect(s.cacheStoreDns, isTrue);
    expect(s.dnsCacheCapacity, 4096);
    expect(s.dnsEcsSubnet, '1.2.3.0/24');
    expect(s.dnsQueryTimeoutSeconds, 3);
    expect(s.nodeDomainResolverDirectDoh, isTrue);
  });

  testWidgets('顶部一键全部推荐一次应用全部组，一次撤销全恢复', (tester) async {
    final AppController controller = AppController();
    final AppSettings s = controller.settings;
    s
      ..connectProbeEnabled = false
      ..urltestIntervalMinutes = 5
      ..urltestToleranceMs = 0
      ..smartUrltestIntervalSeconds = 60
      ..smartUrltestToleranceMs = 0
      ..manualFailoverEnabled = false
      ..failoverCheckIntervalSeconds = 60
      ..loadBalanceCheckIntervalSeconds = 60
      ..loadBalanceToleranceMs = 0
      ..probeUrl = 'https://example.com/generate_204'
      ..trafficRefreshSeconds = 10
      ..backgroundTrafficStatsSeconds = 0
      ..homeAnimation = 'stopAfter'
      ..connectionOrbStyle = 'glassCloud'
      ..connectionOrbColor = 0xFFDB2777
      ..connectionOrbSpeedPercent = 50
      ..connectionOrbParticles = false
      ..verboseCoreLogs = true
      ..autoConnectOnBoot = true
      ..lanShareEnabled = true
      ..perAppMode = 'exclude'
      ..tunMtu = 1500
      ..dnsLeakProtection = false
      ..ipv6Mode = 'direct'
      ..sniffEnabled = false
      ..clashApiEnabled = true
      ..tlsSkipVerify = true
      ..autoCheckUpdate = false
      ..askImportScope = false
      ..exitProbeRetentionMinutes = 0;
    s.exitRiskSources.add('ipapi');
    final EngineController engine =
        EngineController(app: controller, store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    engine.setProfile(engine.profile.copyWith(
      tunEnabled: false,
      mixedPort: 1081,
      blockQuic: false,
      logLevel: 'debug',
    ));
    await pumpSettings(tester, controller, engine);

    // One prominent top entry; group headers are quiet small text.
    expect(
        find.byKey(const ValueKey<String>('recommended-all')), findsOneWidget);
    expect(find.text('一键全部推荐'), findsOneWidget);
    expect(find.text('恢复推荐'), findsNWidgets(13));
    expect(find.text('一键推荐'), findsNothing);

    await tester.tap(find.byKey(const ValueKey<String>('recommended-all')));
    await tester.pumpAndSettle();
    // Aggregated diff preview across groups before applying.
    expect(find.textContaining('TUN MTU：1500 → 9000'), findsOneWidget);
    // 测速规则 / 显示与省电 diff lines ride the same preview.
    expect(find.textContaining('连接后自动测速：关 → 开'), findsOneWidget);
    expect(
        find.textContaining(
            '全局测速网址：https://example.com/generate_204 → $kDefaultProbeUrl'),
        findsOneWidget);
    expect(find.textContaining('流量刷新：10 秒 → 2 秒'), findsOneWidget);
    expect(
        find.textContaining(
            '出口风险检测数据源：ipquery + iplocate + proxycheck + ipapi → '
            'ipquery + iplocate + proxycheck'),
        findsOneWidget);
    expect(find.textContaining('出口检测保留时长：手动刷新才测 → 1 小时'), findsOneWidget);
    expect(find.textContaining('连接圆环样式：玻璃云球 → 彩虹粒子'), findsOneWidget);
    // The global probe URL reset is not reachability-tested and
    // the preview says so instead of implying verification.
    expect(find.textContaining('全局测速网址将恢复为默认网址，未测通'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('recommended-confirm')));
    await tester.pump();
    expect(find.textContaining('「全部设置」已应用推荐设置'), findsOneWidget);
    expect(s.connectProbeEnabled, isTrue);
    expect(s.urltestIntervalMinutes, 15);
    expect(s.urltestToleranceMs, 50);
    expect(s.smartUrltestIntervalSeconds, 450);
    expect(s.smartUrltestToleranceMs, 100);
    expect(s.manualFailoverEnabled, isTrue);
    expect(s.failoverCheckIntervalSeconds, 120);
    expect(s.loadBalanceCheckIntervalSeconds, 120);
    expect(s.loadBalanceToleranceMs, 50);
    expect(s.probeUrl, kDefaultProbeUrl);
    expect(s.trafficRefreshSeconds, 2);
    expect(s.backgroundTrafficStatsSeconds, 60);
    expect(s.homeAnimation, 'always');
    expect(s.connectionOrbStyle, 'rainbowParticles');
    expect(s.connectionOrbColor, 0xFF5B4BDB);
    expect(s.connectionOrbSpeedPercent, 100);
    expect(s.connectionOrbParticles, isTrue);
    expect(s.verboseCoreLogs, isFalse);
    expect(s.autoConnectOnBoot, isFalse);
    expect(s.lanShareEnabled, isFalse);
    expect(s.perAppMode, 'off');
    expect(s.tunMtu, 9000);
    expect(s.dnsLeakProtection, isTrue);
    expect(s.ipv6Mode, 'tunnel');
    expect(s.sniffEnabled, isTrue);
    expect(s.clashApiEnabled, isFalse);
    expect(s.tlsSkipVerify, isFalse);
    expect(s.autoCheckUpdate, isTrue);
    expect(s.askImportScope, isTrue);
    expect(s.exitRiskSources, <String>['ipquery', 'iplocate', 'proxycheck']);
    expect(s.exitProbeRetentionMinutes, 60);
    expect(engine.profile.tunEnabled, isTrue);
    expect(engine.profile.mixedPort, 7890);
    expect(engine.profile.blockQuic, isTrue);
    expect(engine.profile.logLevel, 'info');

    await tester.pumpAndSettle();
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    // Undo snapshot is complete for the new probe/display fields.
    expect(s.connectProbeEnabled, isFalse);
    expect(s.urltestIntervalMinutes, 5);
    expect(s.urltestToleranceMs, 0);
    expect(s.smartUrltestIntervalSeconds, 60);
    expect(s.smartUrltestToleranceMs, 0);
    expect(s.manualFailoverEnabled, isFalse);
    expect(s.failoverCheckIntervalSeconds, 60);
    expect(s.loadBalanceCheckIntervalSeconds, 60);
    expect(s.loadBalanceToleranceMs, 0);
    expect(s.probeUrl, 'https://example.com/generate_204');
    expect(s.trafficRefreshSeconds, 10);
    expect(s.backgroundTrafficStatsSeconds, 0);
    expect(s.homeAnimation, 'stopAfter');
    expect(s.connectionOrbStyle, 'glassCloud');
    expect(s.connectionOrbColor, 0xFFDB2777);
    expect(s.connectionOrbSpeedPercent, 50);
    expect(s.connectionOrbParticles, isFalse);
    expect(s.verboseCoreLogs, isTrue);
    expect(s.autoConnectOnBoot, isTrue);
    expect(s.lanShareEnabled, isTrue);
    expect(s.perAppMode, 'exclude');
    expect(s.tunMtu, 1500);
    expect(s.dnsLeakProtection, isFalse);
    expect(s.ipv6Mode, 'direct');
    expect(s.sniffEnabled, isFalse);
    expect(s.clashApiEnabled, isTrue);
    expect(s.tlsSkipVerify, isTrue);
    expect(s.autoCheckUpdate, isFalse);
    expect(s.askImportScope, isFalse);
    expect(s.exitRiskSources, contains('ipapi'));
    expect(s.exitProbeRetentionMinutes, 0);
    expect(engine.profile.tunEnabled, isFalse);
    expect(engine.profile.mixedPort, 1081);
    expect(engine.profile.blockQuic, isFalse);
    expect(engine.profile.logLevel, 'debug');
    expect(find.textContaining('已撤销'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  });
  testWidgets('卡片样式/滚动卡登记推荐，旧间距高度四档不登记且可撤销', (tester) async {
    final AppController controller = AppController();
    const CardStyleConfig deviating = CardStyleConfig(
      global: CardStylePatch(
        appearance: CardAppearance.starrySky,
        // 旧停用项存档：不进差异预览，恢复推荐随整包回出厂。
        infoStyle: CardInfoStyle.compact,
        custom: CardCustomStyle(
          railGap: 32,
          adaptiveHeight: false,
          fixedHeight: 140,
          density: CardDensity.spacious,
          badgeShape: CardBadgeShape.square,
          scrollLines: 5,
          scrollEnabled: false,
        ),
      ),
    );
    controller.settings.cardStyleConfig = deviating;
    final EngineController engine =
        EngineController(app: controller, store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    await pumpSettings(tester, controller, engine);

    await tester.ensureVisible(_recommended('显示与省电'));
    await tester.pump();
    await tester.tap(_recommended('显示与省电'));
    await tester.pumpAndSettle();
    // 差异预览登记卡片样式与滚动卡，不登记已停用旧项。
    expect(find.textContaining('卡片样式'), findsWidgets);
    expect(find.textContaining('滚动卡'), findsWidgets);
    expect(find.textContaining('卡片左右间距'), findsNothing);
    expect(find.textContaining('左右间距 14'), findsNothing);
    expect(find.textContaining('固定高度'), findsNothing);
    await tester.tap(find.byKey(const ValueKey<String>('recommended-confirm')));
    await tester.pump();
    expect(controller.settings.cardStyleConfig, CardStyleConfig.factory);
    // 撤销快照整份恢复（含滚动卡偏离值）。
    await tester.pumpAndSettle();
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(controller.settings.cardStyleConfig, deviating);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  });
}
