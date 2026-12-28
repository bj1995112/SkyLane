/// WebDAV backup/restore (loopback HTTP server), automation rule
/// evaluation + runner transitions, and per-day traffic buckets.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/automation_engine.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/daily_traffic.dart';
import 'package:skylane/data/webdav_sync.dart';
import 'package:skylane/platform/device_state.dart';
import 'package:skylane/platform/kernel_channel.dart';

AutomationRule rule({
  String id = 'r1',
  String kind = 'wifi',
  String ssid = 'HomeWiFi',
  String start = '08:00',
  String end = '23:00',
  bool chargingWhen = true,
  String action = 'connect',
  bool enabled = true,
}) =>
    AutomationRule(
      id: id,
      name: id,
      kind: kind,
      ssid: ssid,
      startTime: start,
      endTime: end,
      chargingWhen: chargingWhen,
      action: action,
      enabled: enabled,
    );

void main() {
  // EngineController.load touches rootBundle (bundled rule-sets).
  TestWidgetsFlutterBinding.ensureInitialized();

  group('automation evaluation', () {
    final DateTime noon = DateTime(2026, 12, 28, 12);

    test('wifi rule matches exact SSID only', () {
      expect(
        evaluateAutomation(
          <AutomationRule>[rule()],
          noon,
          const DeviceState(ssid: 'HomeWiFi', wifiConnected: true),
        ).action,
        'connect',
      );
      expect(
        evaluateAutomation(
          <AutomationRule>[rule()],
          noon,
          const DeviceState(ssid: 'homewifi', wifiConnected: true),
        ).action,
        isNull,
      );
      // Unknown SSID (no location permission) never matches.
      expect(
        evaluateAutomation(
          <AutomationRule>[rule()],
          noon,
          const DeviceState(wifiConnected: true),
        ).action,
        isNull,
      );
    });

    test('time window incl. overnight wrap and boundaries', () {
      final AutomationRule day =
          rule(kind: 'time', start: '08:00', end: '23:00');
      expect(timeRuleMatches(day, DateTime(2026, 1, 1, 8)), isTrue);
      expect(timeRuleMatches(day, DateTime(2026, 1, 1, 22, 59)), isTrue);
      expect(timeRuleMatches(day, DateTime(2026, 1, 1, 23)), isFalse);
      expect(timeRuleMatches(day, DateTime(2026, 1, 1, 7, 59)), isFalse);
      final AutomationRule night =
          rule(kind: 'time', start: '23:00', end: '07:00');
      expect(timeRuleMatches(night, DateTime(2026, 1, 1, 23, 30)), isTrue);
      expect(timeRuleMatches(night, DateTime(2026, 1, 1, 3)), isTrue);
      expect(timeRuleMatches(night, DateTime(2026, 1, 1, 12)), isFalse);
      final AutomationRule allDay =
          rule(kind: 'time', start: '08:00', end: '08:00');
      expect(timeRuleMatches(allDay, DateTime(2026, 1, 1, 3)), isTrue);
    });

    test('charging rule both polarities; disabled ignored', () {
      expect(
        evaluateAutomation(
          <AutomationRule>[rule(kind: 'charging')],
          noon,
          const DeviceState(charging: true),
        ).action,
        'connect',
      );
      expect(
        evaluateAutomation(
          <AutomationRule>[rule(kind: 'charging', chargingWhen: false)],
          noon,
          const DeviceState(charging: true),
        ).action,
        isNull,
      );
      expect(
        evaluateAutomation(
          <AutomationRule>[rule(enabled: false)],
          noon,
          const DeviceState(ssid: 'HomeWiFi', wifiConnected: true),
        ).action,
        isNull,
      );
    });

    test('disconnect wins when matched rules disagree', () {
      final AutomationDecision decision = evaluateAutomation(
        <AutomationRule>[
          rule(id: 'a', action: 'connect'),
          rule(id: 'b', kind: 'charging', action: 'disconnect'),
        ],
        noon,
        const DeviceState(
            ssid: 'HomeWiFi', wifiConnected: true, charging: true),
      );
      expect(decision.action, 'disconnect');
      expect(decision.matched, hasLength(2));
    });
  });

  group('automation runner', () {
    test('acts on transitions only, does not fight manual toggle', () async {
      bool connected = false;
      int connects = 0;
      int disconnects = 0;
      DeviceState device =
          const DeviceState(ssid: 'HomeWiFi', wifiConnected: true);
      DateTime now = DateTime(2026, 12, 28, 12);
      final AutomationEngine engine = AutomationEngine(
        rules: () => <AutomationRule>[rule(action: 'connect')],
        isConnected: () => connected,
        isBusy: () => false,
        connect: () async {
          connects++;
          connected = true;
          return true;
        },
        disconnect: () async {
          disconnects++;
          connected = false;
        },
        log: (_, __) {},
        deviceState: () async => device,
        clock: () => now,
      );

      await engine.check();
      expect(connects, 1);
      // Same condition again: no re-action.
      await engine.check();
      expect(connects, 1);
      // User manually disconnects: engine must not reconnect while
      // the condition is unchanged.
      connected = false;
      now = now.add(const Duration(minutes: 5));
      await engine.check();
      expect(connects, 1);
      // Condition clears, then matches again -> acts again.
      device = const DeviceState(ssid: 'Cafe', wifiConnected: true);
      await engine.check();
      device = const DeviceState(ssid: 'HomeWiFi', wifiConnected: true);
      now = now.add(const Duration(minutes: 5));
      await engine.check();
      expect(connects, 2);
      expect(disconnects, 0);
    });

    test('cooldown defers flapping action to a later check', () async {
      bool connected = true;
      int disconnects = 0;
      DateTime now = DateTime(2026, 12, 28, 12);
      final AutomationEngine engine = AutomationEngine(
        rules: () => <AutomationRule>[rule(action: 'disconnect')],
        isConnected: () => connected,
        isBusy: () => false,
        connect: () async => true,
        disconnect: () async {
          disconnects++;
          connected = false;
        },
        log: (_, __) {},
        deviceState: () async =>
            const DeviceState(ssid: 'HomeWiFi', wifiConnected: true),
        clock: () => now,
        cooldown: const Duration(seconds: 30),
      );
      await engine.check();
      expect(disconnects, 1);
      // Reconnect manually and force a fresh transition inside the
      // cooldown window: action deferred, not dropped.
      connected = true;
      engine.rulesChanged();
      await Future<void>.delayed(Duration.zero);
      expect(disconnects, 1);
      now = now.add(const Duration(seconds: 31));
      await engine.check();
      expect(disconnects, 2);
    });
  });

  group('daily traffic', () {
    test('series zero-fills and prune keeps retention window', () {
      final Map<String, DailyTraffic> byDay = <String, DailyTraffic>{
        '2026-12-28':
            DailyTraffic(day: '2026-12-28', uplinkBytes: 10, downlinkBytes: 90),
        '2026-09-01': DailyTraffic(day: '2026-09-01', downlinkBytes: 5),
      };
      final List<DailyTraffic> week =
          dailyTrafficSeries(byDay, 7, now: DateTime(2026, 12, 28, 15));
      expect(week, hasLength(7));
      expect(week.first.day, '2026-12-22');
      expect(week.last.totalBytes, 100);
      expect(week[3].totalBytes, 0);
      pruneDailyTraffic(byDay, now: DateTime(2026, 12, 28));
      expect(byDay.containsKey('2026-09-01'), isFalse);
      expect(byDay.containsKey('2026-12-28'), isTrue);
    });

    test('engine accumulates deltas into day buckets and persists', () async {
      DateTime now = DateTime(2026, 12, 28, 23, 59);
      final MemoryEngineStateStore store = MemoryEngineStateStore();
      final EngineController engine =
          EngineController(store: store, clock: () => now);
      await engine.load();
      TrafficStats stats(int up, int down) => TrafficStats(
            uplinkBytes: up,
            downlinkBytes: down,
            uplinkBps: 0,
            downlinkBps: 0,
          );
      engine.debugIngestKernelEvent(KernelTrafficEvent(stats(100, 1000)));
      engine.debugIngestKernelEvent(KernelTrafficEvent(stats(300, 3000)));
      expect(engine.todayTraffic.uplinkBytes, 200);
      expect(engine.todayTraffic.downlinkBytes, 2000);
      // Past midnight: new bucket, yesterday untouched.
      now = DateTime(2026, 12, 29, 0, 1);
      engine.debugIngestKernelEvent(KernelTrafficEvent(stats(400, 4000)));
      expect(engine.dailyTraffic['2026-12-28']!.totalBytes, 2200);
      expect(engine.todayTraffic.totalBytes, 1100);
      expect(engine.insights.todayDownlinkBytes, 1000);
      // Counter reset (kernel restart): negative delta ignored.
      engine.debugIngestKernelEvent(KernelTrafficEvent(stats(10, 10)));
      expect(engine.todayTraffic.totalBytes, 1100);
      // Persisted + restored by a fresh engine on the same store.
      await Future<void>.delayed(Duration.zero);
      final EngineController restored =
          EngineController(store: store, clock: () => now);
      await restored.load();
      expect(restored.dailyTraffic['2026-12-28']!.totalBytes, 2200);
      expect(restored.dailyTrafficLastDays(7).last.totalBytes, 1100);
      engine.dispose();
      restored.dispose();
    });
  });

  group('webdav', () {
    // flutter_test mocks HttpClient by default; these tests talk to
    // a real loopback server, so restore the real implementation.
    setUpAll(() => HttpOverrides.global = null);

    late HttpServer server;
    late Map<String, String> files;
    late List<String> seenAuth;
    bool requireMkcol = false;
    bool parentExists = true;

    setUp(() async {
      files = <String, String>{};
      seenAuth = <String>[];
      requireMkcol = false;
      parentExists = true;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((HttpRequest request) async {
        seenAuth.add(request.headers.value('authorization') ?? '');
        final String path = request.uri.path;
        final String body = await utf8.decoder.bind(request).join();
        void reply(int status, [String text = '']) {
          request.response.statusCode = status;
          request.response.write(text);
          request.response.close();
        }

        if (request.headers.value('authorization') !=
            'Basic ${base64Encode(utf8.encode('me:app-pass'))}') {
          reply(401);
          return;
        }
        switch (request.method) {
          case 'PROPFIND':
            reply(parentExists ? 207 : 404, '<multistatus/>');
          case 'MKCOL':
            parentExists = true;
            reply(201);
          case 'PUT':
            if (requireMkcol && !parentExists) {
              reply(409);
            } else {
              files[path] = body;
              reply(201);
            }
          case 'GET':
            final String? content = files[path];
            if (content == null) {
              reply(404);
            } else {
              reply(200, content);
            }
          case 'HEAD':
            reply(files.containsKey(path) ? 200 : 404);
          default:
            reply(405);
        }
      });
    });

    tearDown(() => server.close(force: true));

    WebDavClient client({String password = 'app-pass'}) => WebDavClient(
          url: 'http://127.0.0.1:${server.port}/dav/me/',
          username: 'me',
          password: password,
        );

    test('file uri resolution', () {
      expect(
        webDavFileUri('https://dav.example.com/files/me/').toString(),
        'https://dav.example.com/files/me/skylane-backup.json',
      );
      expect(
        webDavFileUri('https://dav.example.com/files/me').path,
        '/files/me/skylane-backup.json',
      );
      expect(
        webDavFileUri('https://dav.example.com/a/b.json').path,
        '/a/b.json',
      );
      expect(() => webDavFileUri('dav.example.com'),
          throwsA(isA<WebDavException>()));
      expect(() => webDavFileUri('ftp://x.example.com/'),
          throwsA(isA<WebDavException>()));
    });

    test('test connection, upload, download roundtrip with Basic auth',
        () async {
      final WebDavClient dav = client();
      expect(await dav.testConnection(), contains('暂无备份'));
      await dav.upload('{"hello":1}');
      expect(files['/dav/me/skylane-backup.json'], '{"hello":1}');
      expect(await dav.testConnection(), contains('已有备份'));
      expect(await dav.download(), '{"hello":1}');
      expect(
        seenAuth,
        everyElement('Basic ${base64Encode(utf8.encode('me:app-pass'))}'),
      );
    });

    test('wrong password and missing backup give clear errors', () async {
      expect(
        () => client(password: 'wrong').testConnection(),
        throwsA(predicate((Object e) => e.toString().contains('用户名或密码不正确'))),
      );
      expect(
        () => client().download(),
        throwsA(predicate((Object e) => e.toString().contains('尚无备份文件'))),
      );
    });

    test('upload creates missing parent collection via MKCOL', () async {
      requireMkcol = true;
      parentExists = false;
      await client().upload('{"a":2}');
      expect(files['/dav/me/skylane-backup.json'], '{"a":2}');
    });

    test('backup envelope strips password; restore keeps local target',
        () async {
      final StoredState state = StoredState(
        settings: AppSettings(
          webdavUrl: 'https://dav.example.com/me/',
          webdavUsername: 'me',
          webdavPassword: 'super-secret',
          automationRules: <AutomationRule>[rule(kind: 'charging')],
        ),
      );
      final String json = buildBackupJson(state);
      expect(json.contains('super-secret'), isFalse);
      final StoredState parsed = parseBackupJson(json);
      expect(parsed.settings.webdavPassword, isEmpty);
      expect(parsed.settings.automationRules.single.kind, 'charging');

      // Full loop through the server + controller replaceState.
      final AppController app = AppController(
        store: AppStore(
          directory: await Directory.systemTemp.createTemp('skylane-test'),
        ),
      );
      app.state.settings
        ..webdavUrl = 'http://127.0.0.1:${server.port}/dav/me/'
        ..webdavUsername = 'me'
        ..webdavPassword = 'app-pass';
      await client().upload(json);
      final StoredState downloaded = parseBackupJson(await client().download());
      app.replaceState(downloaded);
      // Local WebDAV credentials survive the restore.
      expect(app.settings.webdavPassword, 'app-pass');
      expect(app.settings.webdavUrl, contains('127.0.0.1'));
      expect(app.settings.automationRules, hasLength(1));
      await app.flushSaves();
    });

    test('parse rejects foreign or future backups', () {
      expect(
          () => parseBackupJson('not json'), throwsA(isA<WebDavException>()));
      expect(
        () => parseBackupJson(
            jsonEncode(<String, dynamic>{'kind': 'other', 'state': {}})),
        throwsA(isA<WebDavException>()),
      );
      expect(
        () => parseBackupJson(jsonEncode(<String, dynamic>{
          'kind': backupKind,
          'version': 99,
          'state': <String, dynamic>{},
        })),
        throwsA(predicate((Object e) => e.toString().contains('升级'))),
      );
      // Bare state document is accepted.
      final StoredState bare =
          parseBackupJson(jsonEncode(StoredState().toJson()));
      expect(bare.subscriptions, isEmpty);
    });
  });

  group('settings persistence shape', () {
    test('automation charging + webdav fields roundtrip, old JSON loads', () {
      final AppSettings settings = AppSettings.fromJson(<String, dynamic>{
        'webdavUrl': 'https://dav.example.com/',
        'automationRules': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'old',
            'name': '旧规则',
            'kind': 'wifi',
            'ssid': 'HomeWiFi',
            'action': 'disconnect',
          },
        ],
      });
      expect(settings.webdavPassword, isEmpty);
      expect(settings.automationRules.single.chargingWhen, isTrue);
      final AppSettings roundtrip = AppSettings.fromJson(
        jsonDecode(jsonEncode(AppSettings(
          webdavPassword: 'pw',
          webdavLastSyncAt: '2026-12-28T12:00:00',
          automationRules: <AutomationRule>[
            rule(kind: 'charging', chargingWhen: false),
          ],
        ).toJson())) as Map<String, dynamic>,
      );
      expect(roundtrip.webdavPassword, 'pw');
      expect(roundtrip.webdavLastSyncAt, '2026-12-28T12:00:00');
      expect(roundtrip.automationRules.single.kind, 'charging');
      expect(roundtrip.automationRules.single.chargingWhen, isFalse);
    });
  });
}
