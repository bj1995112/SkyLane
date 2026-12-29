import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/bundled_rulesets.dart';
import 'package:skylane/core/probe_auth.dart';
import 'package:skylane/core/ruleset_updater.dart';
import 'package:skylane/data/app_store.dart';

// Minimal structurally-valid .srs (one empty default rule).
const List<int> _srs = <int>[
  83,
  82,
  83,
  1,
  120,
  156,
  99,
  100,
  248,
  207,
  0,
  0,
  2,
  6,
  1,
  1
];

Future<HttpServer> _server(
  FutureOr<void> Function(HttpRequest req) handler,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    try {
      await handler(req);
    } catch (_) {
      // Client went away (lost the race): nothing to do.
    }
  });
  return server;
}

void _ok(HttpRequest req, [List<int> bytes = _srs]) {
  req.response.headers.contentLength = bytes.length;
  req.response.add(bytes);
  req.response.close();
}

void main() {
  group('mirror racing download', () {
    test('fast mirror beats slow primary (hedged, not serial)', () async {
      final slow = await _server((req) async {
        await Future<void>.delayed(const Duration(seconds: 3));
        _ok(req);
      });
      final fast = await _server(_ok);
      addTearDown(() async {
        await slow.close(force: true);
        await fast.close(force: true);
      });
      final watch = Stopwatch()..start();
      final result = await downloadBytesRacing(
        'http://127.0.0.1:${slow.port}/geosite-cn.srs',
        candidatesFor: (_) => <String>[
          'http://127.0.0.1:${slow.port}/geosite-cn.srs',
          'http://127.0.0.1:${fast.port}/geosite-cn.srs',
        ],
        hedgeDelay: const Duration(milliseconds: 100),
        timeout: const Duration(seconds: 5),
      );
      expect(result.bytes, _srs);
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
    });

    test('retry rounds with backoff, then success', () async {
      var hits = 0;
      final flaky = await _server((req) {
        hits++;
        if (hits < 3) {
          req.response.statusCode = 503;
          req.response.close();
        } else {
          _ok(req);
        }
      });
      addTearDown(() => flaky.close(force: true));
      final sleeps = <Duration>[];
      final result = await downloadBytesRacing(
        'http://127.0.0.1:${flaky.port}/x.srs',
        candidatesFor: (url) => <String>[url],
        maxRounds: 3,
        sleeper: (d) async => sleeps.add(d),
      );
      expect(result.bytes, _srs);
      expect(hits, 3);
      expect(sleeps.length, 2);
      expect(sleeps[1], greaterThan(sleeps[0])); // exponential
    });

    test('404 from every source is not retried, message is human', () async {
      var hits = 0;
      final missing = await _server((req) {
        hits++;
        req.response.statusCode = 404;
        req.response.close();
      });
      addTearDown(() => missing.close(force: true));
      await expectLater(
        downloadBytesRacing(
          'http://127.0.0.1:${missing.port}/x.srs',
          candidatesFor: (url) => <String>[url],
          maxRounds: 3,
          sleeper: (_) async {},
        ),
        throwsA(isA<StateError>().having(
          (e) => e.message.toString(),
          'message',
          contains('地址不存在'),
        )),
      );
      expect(hits, 1);
    });

    test('invalid content from one mirror falls through to next', () async {
      final html =
          await _server((req) => _ok(req, '<html>blocked</html>'.codeUnits));
      final good = await _server(_ok);
      addTearDown(() async {
        await html.close(force: true);
        await good.close(force: true);
      });
      final result = await downloadBytesRacing(
        'http://127.0.0.1:${html.port}/x.srs',
        candidatesFor: (_) => <String>[
          'http://127.0.0.1:${html.port}/x.srs',
          'http://127.0.0.1:${good.port}/x.srs',
        ],
        validate: (bytes) {
          if (bytes.first != 0x53) {
            throw const FormatException('not srs');
          }
        },
      );
      expect(result.bytes, _srs);
    });

    test('progress reports received bytes', () async {
      final server = await _server(_ok);
      addTearDown(() => server.close(force: true));
      final progress = <(int, int?)>[];
      await downloadBytesRacing(
        'http://127.0.0.1:${server.port}/x.srs',
        candidatesFor: (url) => <String>[url],
        onProgress: (received, total) => progress.add((received, total)),
      );
      expect(progress, isNotEmpty);
      expect(progress.last.$1, _srs.length);
      expect(progress.last.$2, _srs.length);
    });
  });

  group('proxy route', () {
    test('downloads through local mixed port when given', () async {
      String? seenUri;
      final proxy = await _server((req) {
        seenUri = req.uri.toString();
        _ok(req);
      });
      addTearDown(() => proxy.close(force: true));
      final result = await downloadBytesRacing(
        'http://example.com/geosite-cn.srs',
        candidatesFor: (url) => <String>[url],
        proxyPort: proxy.port,
      );
      expect(result.viaProxy, isTrue);
      // HTTP proxy requests carry the absolute URI.
      expect(seenUri, contains('example.com/geosite-cn.srs'));
    });

    test('LAN sharing occupying mixed port: downloads with LAN auth', () async {
      // The mixed inbound then carries only the LAN user; the
      // unified resolver must present it or the download 407s
      // (and silently falls back to direct).
      String? seenAuth;
      final proxy = await _server((req) {
        seenAuth = req.headers.value('proxy-authorization');
        final String expected =
            'Basic ${base64Encode(utf8.encode('lan-user:lan-pass'))}';
        if (seenAuth != expected) {
          req.response.statusCode = 407;
          req.response.headers
              .set('proxy-authenticate', 'Basic realm="sing-box"');
          req.response.close();
          return;
        }
        _ok(req);
      });
      addTearDown(() => proxy.close(force: true));
      registerRunningMixedAuth(
        mixedPort: proxy.port,
        lanUsername: 'lan-user',
        lanPassword: 'lan-pass',
      );
      addTearDown(clearRunningMixedAuth);
      final result = await downloadBytesRacing(
        'http://example.com/geosite-cn.srs',
        candidatesFor: (url) => <String>[url],
        proxyPort: proxy.port,
      );
      expect(result.viaProxy, isTrue);
      expect(result.bytes, _srs);
      expect(seenAuth, isNot(contains(localProxyPassword)));
    });

    test('dead proxy route falls back to direct', () async {
      final direct = await _server(_ok);
      addTearDown(() => direct.close(force: true));
      // Reserve then release a port so nothing listens there.
      final dead = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final deadPort = dead.port;
      await dead.close(force: true);
      final result = await downloadBytesRacing(
        'http://127.0.0.1:${direct.port}/x.srs',
        candidatesFor: (url) => <String>[url],
        proxyPort: deadPort,
        timeout: const Duration(seconds: 3),
        sleeper: (_) async {},
      );
      expect(result.viaProxy, isFalse);
      expect(result.bytes, _srs);
    });
  });

  group('bundled coverage + setting', () {
    test('targets cover preset, source variants and recommended', () {
      final targets = bundledRulesetTargets();
      final tags = targets.map((t) => t.tag).toSet();
      expect(tags.length, targets.length); // unique
      expect(tags, contains('geosite-cn'));
      expect(tags, contains('geoip-cn'));
      expect(tags, contains('geosite-cn@metacubex'));
      expect(tags, contains('geosite-cn@dustinwin'));
      expect(tags, contains('geoip-cn@loyalsoldier'));
      expect(tags, contains('custom-dustin-ads'));
      expect(
        targets.where((t) => t.required).map((t) => t.tag),
        contains('geosite-category-ads-all'),
      );
      // More than the old default-source-only bundle (31 sets).
      expect(targets.length, greaterThan(60));
    });

    test('via-proxy setting defaults on and round-trips', () {
      expect(AppSettings().rulesetDownloadViaProxy, isTrue);
      final restored = AppSettings.fromJson(
        AppSettings(rulesetDownloadViaProxy: false).toJson(),
      );
      expect(restored.rulesetDownloadViaProxy, isFalse);
      expect(AppSettings.fromJson(const {}).rulesetDownloadViaProxy, isTrue);
    });
  });
}
