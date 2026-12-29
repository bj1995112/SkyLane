/// Subscription template capture: importing nodes+strategy (or a
/// routing template) surfaces a template record in the strategy
/// template list; updates refresh it. Deleting the subscription
/// also removes its imported template/profile (self-heal: a huge
/// imported strategy must not outlive its nodes).
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/parsers.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/subscription_service.dart';
import 'temp_dir_cleanup.dart';

String clash(String group) => '''
proxies:
  - name: HK 01
    type: ss
    server: hk.example.com
    port: 8388
    cipher: aes-256-gcm
    password: pw
proxy-groups:
  - name: $group
    type: select
    proxies: [HK 01]
rules:
  - DOMAIN-SUFFIX,openai.com,$group
  - MATCH,$group
''';

void main() {
  late Directory dir;
  late HttpServer server;
  late String body;
  late String url;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('skylane-tpl-');
    body = clash('Proxy');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    url = 'http://127.0.0.1:${server.port}/sub';
    server.listen((HttpRequest request) {
      request.response.write(body);
      request.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
    await dir.deleteTemp();
  });

  AppController controller() => AppController(
        store: AppStore(directory: dir),
        fetcher:
            SubscriptionFetcher(timeout: const Duration(seconds: 5)),
      );

  test('nodes+strategy import captures a template; update syncs it',
      () async {
    final AppController c = controller();
    await c.load();
    final (FetchedSubscription fetched, ParseResult parsed) =
        await c.previewUrl(url);
    expect(parsed.hasRoutingInfo, isTrue);
    c.commitUrlImport(
      url: url,
      name: '机场 A',
      scope: ImportScopeNames.nodesAndStrategy,
      fetched: fetched,
      parsed: parsed,
    );
    expect(c.subscriptionTemplates, hasLength(1));
    final SubscriptionTemplate template = c.subscriptionTemplates.single;
    expect(template.name, '机场 A');
    expect(template.subscriptionId, c.subscriptions.single.id);
    expect(template.profile.name, '机场 A');
    expect(template.profile.policies, isNotEmpty);
    expect(template.updatedAt, isNotNull);
    // Applied profile carries the template identity (selected state).
    expect(c.state.activeProfile!.id, template.id);
    await c.flushSaves();

    // Persisted across reload.
    final AppController c2 = controller();
    await c2.load();
    expect(c2.subscriptionTemplates, hasLength(1));

    // Subscription update with new strategy refreshes the snapshot.
    body = clash('Streaming');
    await c2.updateSubscription(
      c2.subscriptions.single,
      scope: ImportScopeNames.nodesAndStrategy,
    );
    expect(c2.subscriptionTemplates, hasLength(1));
    expect(
      c2.subscriptionTemplates.single.profile.policies
          .any((p) => p.name.contains('Streaming')),
      isTrue,
    );

    // Rename syncs the template name.
    c2.renameSubscription(c2.subscriptions.single.id, '机场 B');
    expect(c2.subscriptionTemplates.single.name, '机场 B');

    // Deleting the subscription removes its imported template and
    // resets the active profile to the default scene.
    final String templateId = c2.subscriptionTemplates.single.id;
    c2.deleteSubscription(c2.subscriptions.single.id);
    expect(c2.subscriptionTemplates, isEmpty);
    expect(c2.state.activeProfile!.id, isNot(templateId));
  });

  test('nodes-only import captures no template', () async {
    final AppController c = controller();
    await c.load();
    final (FetchedSubscription fetched, ParseResult parsed) =
        await c.previewUrl(url);
    c.commitUrlImport(
      url: url,
      name: '机场 A',
      scope: ImportScopeNames.nodesOnly,
      fetched: fetched,
      parsed: parsed,
    );
    expect(c.subscriptionTemplates, isEmpty);
  });
}
