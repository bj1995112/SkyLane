/// Subscription request-format behaviour: User-Agent dispatch,
/// trial-parse cascade, sequential UA fallback, header metadata.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/parsers.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/subscription_service.dart';
import 'temp_dir_cleanup.dart';

const String clashYaml = '''
mixed-port: 7890
proxies:
  - name: HK 01
    type: trojan
    server: hk.example.com
    port: 443
    password: pw
proxy-groups:
  - name: Proxy
    type: select
    proxies: [HK 01]
rules:
  - MATCH,Proxy
''';

const String singBoxJson = '{"outbounds":[{"type":"trojan","tag":"JP 01",'
    '"server":"jp.example.com","server_port":443,"password":"pw"},'
    '{"type":"selector","tag":"Proxy","outbounds":["JP 01"]}],'
    '"route":{"rules":[],"final":"Proxy"}}';

void main() {
  group('trial-parse cascade', () {
    test('forced sing-box on Clash YAML auto-corrects with notice', () {
      final ParseResult r = parseSubscription(
        clashYaml,
        format: ImportFormatChoice.singBoxJson,
      );
      expect(r.nodes, hasLength(1));
      expect(r.format, 'clash-yaml');
      expect(r.notices.single, contains('已按「Clash YAML」解析'));
      expect(r.errors.join(), isNot(contains('FormatException')));
    });

    test('quoted keys and anchors still parse', () {
      final ParseResult r = parseSubscription('''
"proxies": &nodes
  - name: HK 01
    type: trojan
    server: hk.example.com
    port: 443
    password: pw
''');
      expect(r.nodes, hasLength(1));
      expect(r.format, 'clash-yaml');
    });

    test('unrecognisable payload error is human, no raw exception', () {
      final ParseResult r = parseSubscription(
        'mixed-port: [unclosed',
        format: ImportFormatChoice.singBoxJson,
      );
      expect(r.nodes, isEmpty);
      expect(r.errors.join(), isNot(contains('FormatException')));
      expect(r.errors.join(), isNot(contains('invalid JSON')));
    });
  });

  group('UA presets', () {
    test('each preset carries exactly one family marker', () {
      final String clash =
          SubscriptionFetcher.userAgentFor(ImportFormatChoice.auto);
      expect(clash, contains('meta'));
      expect(clash, isNot(contains('sing-box')));
      final String singBox =
          SubscriptionFetcher.userAgentFor(ImportFormatChoice.singBoxJson);
      expect(singBox, contains('sing-box'));
      expect(singBox, isNot(contains('meta')));
      final String generic =
          SubscriptionFetcher.userAgentFor(ImportFormatChoice.base64);
      expect(generic, isNot(contains('meta')));
      expect(generic, isNot(contains('sing-box')));
    });
  });

  group('fetch dispatch + fallback + metadata', () {
    late Directory dir;
    late HttpServer server;
    late String subUrl;
    final List<String> seenUserAgents = <String>[];
    String? seenAuthorization;
    void Function(HttpRequest request)? handler;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('skylane-ua-');
      seenUserAgents.clear();
      seenAuthorization = null;
      handler = null;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      subUrl = 'http://127.0.0.1:${server.port}/sub';
      server.listen((HttpRequest request) {
        seenUserAgents
            .add(request.headers.value(HttpHeaders.userAgentHeader) ?? '');
        seenAuthorization =
            request.headers.value(HttpHeaders.authorizationHeader);
        handler!(request);
      });
    });

    tearDown(() async {
      await server.close(force: true);
      await dir.deleteTemp();
    });

    AppController controller() => AppController(
          store: AppStore(directory: dir),
          fetcher: SubscriptionFetcher(timeout: const Duration(seconds: 5)),
        );

    test('sing-box request format sends sing-box UA and is remembered',
        () async {
      handler = (HttpRequest request) {
        final String ua =
            request.headers.value(HttpHeaders.userAgentHeader) ?? '';
        request.response
            .write(ua.contains('sing-box') ? singBoxJson : clashYaml);
        request.response.close();
      };
      final AppController c = controller();
      await c.load();
      final (FetchedSubscription fetched, ParseResult parsed) =
          await c.previewUrl(
        subUrl,
        format: ImportFormatChoice.singBoxJson,
      );
      expect(seenUserAgents.single, contains('sing-box'));
      expect(parsed.format, 'singbox-json');
      expect(parsed.nodes.single.name, 'JP 01');
      c.commitUrlImport(
        url: subUrl,
        name: '机场',
        scope: ImportScopeNames.nodesOnly,
        fetched: fetched,
        parsed: parsed,
      );
      expect(
        c.subscriptions.single.requestFormat,
        ImportFormatChoice.singBoxJson,
      );
      // Update reuses the remembered format/UA.
      seenUserAgents.clear();
      await c.updateSubscription(
        c.subscriptions.single,
        scope: ImportScopeNames.nodesOnly,
      );
      expect(seenUserAgents.single, contains('sing-box'));
      expect(c.subscriptions.single.nodes.single.name, 'JP 01');
    });

    test('403 on first UA falls back sequentially and remembers', () async {
      handler = (HttpRequest request) {
        final String ua =
            request.headers.value(HttpHeaders.userAgentHeader) ?? '';
        if (ua.contains('meta')) {
          request.response.statusCode = HttpStatus.forbidden;
        } else {
          request.response.write(singBoxJson);
        }
        request.response.close();
      };
      final AppController c = controller();
      await c.load();
      final (FetchedSubscription fetched, ParseResult parsed) =
          await c.previewUrl(subUrl);
      expect(seenUserAgents, hasLength(2));
      expect(seenUserAgents.first, contains('meta'));
      expect(seenUserAgents.last, contains('sing-box'));
      expect(parsed.nodes, hasLength(1));
      expect(parsed.notices.single, contains('已改用'));
      expect(fetched.effectiveFormat, ImportFormatChoice.singBoxJson);
      c.commitUrlImport(
        url: subUrl,
        name: '机场',
        scope: ImportScopeNames.nodesOnly,
        fetched: fetched,
        parsed: parsed,
      );
      expect(
        c.subscriptions.single.requestFormat,
        ImportFormatChoice.singBoxJson,
      );
    });

    test('HTML on first UA falls back to generic links', () async {
      handler = (HttpRequest request) {
        final String ua =
            request.headers.value(HttpHeaders.userAgentHeader) ?? '';
        if (ua.contains('v2rayNG')) {
          request.response.write(
            base64Encode(utf8.encode('trojan://pw@hk.example.com:443#HK%2001')),
          );
        } else {
          request.response.write('<html><body>login</body></html>');
        }
        request.response.close();
      };
      final AppController c = controller();
      await c.load();
      final (FetchedSubscription fetched, ParseResult parsed) =
          await c.previewUrl(subUrl);
      expect(seenUserAgents, hasLength(3));
      expect(parsed.nodes, hasLength(1));
      expect(fetched.effectiveFormat, ImportFormatChoice.base64);
    });

    test('header metadata is captured and persisted', () async {
      handler = (HttpRequest request) {
        request.response.headers
          ..set('subscription-userinfo',
              'upload=1; download=2; total=100; expire=1893456000')
          ..set('profile-update-interval', '6')
          ..set('profile-web-page-url', 'https://provider.example.com')
          ..set('content-disposition',
              "attachment; filename*=UTF-8''%E4%B8%BB%E5%8A%9B.yaml")
          ..contentType = ContentType('text', 'yaml');
        request.response.write(clashYaml);
        request.response.close();
      };
      final AppController c = controller();
      await c.load();
      final (FetchedSubscription fetched, ParseResult parsed) =
          await c.previewUrl(subUrl);
      expect(fetched.profileUpdateIntervalHours, 6);
      expect(fetched.profileWebPageUrl, 'https://provider.example.com');
      expect(fetched.fileName, '主力.yaml');
      expect(fetched.contentType, contains('text/yaml'));
      c.commitUrlImport(
        url: subUrl,
        name: '',
        scope: ImportScopeNames.nodesOnly,
        fetched: fetched,
        parsed: parsed,
      );
      // Filename stem becomes the display name; provider interval
      // replaces the generic daily default.
      expect(c.subscriptions.single.name, '主力');
      expect(c.subscriptions.single.updateIntervalHours, 6);
      final SubscriptionMeta meta = c.metaOf(c.subscriptions.single.id);
      expect(meta.profileWebPageUrl, 'https://provider.example.com');
      expect(meta.profileUpdateIntervalHours, 6);
      expect(meta.sourceFileName, '主力.yaml');
      await c.flushSaves();
      final AppController c2 = controller();
      await c2.load();
      expect(
        c2.metaOf(c2.subscriptions.single.id).profileWebPageUrl,
        'https://provider.example.com',
      );
      expect(
        c2.subscriptions.single.requestFormat,
        ImportFormatChoice.auto,
      );
    });

    test('URL credentials become Basic Auth; custom UA remembered', () async {
      handler = (HttpRequest request) {
        request.response.write(clashYaml);
        request.response.close();
      };
      final AppController c = controller();
      await c.load();
      final String credUrl = 'http://user:pass@127.0.0.1:${server.port}/sub';
      final (FetchedSubscription fetched, ParseResult parsed) =
          await c.previewUrl(credUrl, userAgent: 'MyClient/9.9');
      expect(seenUserAgents.single, 'MyClient/9.9');
      expect(
        seenAuthorization,
        'Basic ${base64Encode(utf8.encode('user:pass'))}',
      );
      c.commitUrlImport(
        url: credUrl,
        name: '机场',
        scope: ImportScopeNames.nodesOnly,
        fetched: fetched,
        parsed: parsed,
      );
      expect(c.subscriptions.single.userAgent, 'MyClient/9.9');
    });
  });
}
