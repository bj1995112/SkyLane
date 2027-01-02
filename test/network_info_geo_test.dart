import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/data/network_info.dart';

/// Fake HTTP layer keyed by URL substring; records every URL
/// hit so cache tests can prove geo providers were not
/// re-queried.
class FakeHttp {
  FakeHttp(this.handlers);

  final Map<String, Future<NetworkHttpResult> Function()> handlers;
  final List<String> hits = <String>[];
  final Map<String, Duration> timeoutByUrl = <String, Duration>{};

  Future<NetworkHttpResult> call(String url,
      {Duration timeout = const Duration(seconds: 5)}) {
    hits.add(url);
    timeoutByUrl[url] = timeout;
    for (final MapEntry<String, Future<NetworkHttpResult> Function()> e
        in handlers.entries) {
      if (url.contains(e.key)) return e.value();
    }
    return Future<NetworkHttpResult>.value(
        const NetworkHttpResult(statusCode: 404, body: ''));
  }

  int hitsContaining(String needle) =>
      hits.where((String u) => u.contains(needle)).length;
}

NetworkHttpResult ok(String body) =>
    NetworkHttpResult(statusCode: 200, body: body);
NetworkHttpResult status(int code) =>
    NetworkHttpResult(statusCode: code, body: '');

const String ipifyBody = '{"ip":"203.0.113.9"}';
const String geoJsBody = '{"ip":"203.0.113.9","country":"Japan",'
    '"country_code":"JP","region":"Tokyo","city":"Tokyo",'
    '"timezone":"Asia/Tokyo","asn":2516,'
    '"organization_name":"KDDI","organization":"AS2516 KDDI"}';
const String ipQueryBody = '{"ip":"203.0.113.9",'
    '"isp":{"asn":"AS2516","org":"KDDI","isp":"KDDI"},'
    '"location":{"country":"Japan","country_code":"JP",'
    '"state":"Tokyo","city":"Tokyo","timezone":"Asia/Tokyo"}}';
const String countryIsBody = '{"ip":"203.0.113.9","country":"JP",'
    '"city":"Tokyo","subdivision":"Tokyo",'
    '"asn":{"number":2516,"organization":"KDDI"},'
    '"location":{"time_zone":"Asia/Tokyo"}}';
const String whoBody = '{"success":true,"ip":"203.0.113.9",'
    '"country":"Japan","region":"Tokyo","city":"Tokyo",'
    '"connection":{"asn":2516,"isp":"KDDI"},'
    '"timezone":{"id":"Asia/Tokyo"}}';
const String freeBody = '{"ipVersion":4,"ipAddress":"203.0.113.9",'
    '"countryName":"Japan","countryCode":"JP","regionName":"Tokyo",'
    '"cityName":"Tokyo","asn":"2516","asnOrganization":"KDDI",'
    '"timeZones":["Asia/Tokyo"],"isProxy":true}';
const String traceBody = 'fl=1\nip=203.0.113.9\nloc=HK\nwarp=off\n';

void main() {
  final DateTime t0 = DateTime(2026, 12, 30, 1, 0);

  test('parseFreeIpApi extracts geo, asn, timezone; rejects garbage', () {
    final ExitIpDetail? d = parseFreeIpApi(freeBody);
    expect(d?.ip, '203.0.113.9');
    expect(d?.country, 'Japan');
    expect(d?.countryCode, 'JP');
    expect(d?.city, 'Tokyo');
    expect(d?.asn, 'AS2516');
    expect(d?.isp, 'KDDI');
    expect(d?.timezone, 'Asia/Tokyo');
    expect(d?.source, 'freeipapi.com');
    // Private / unknown: location fields null -> IP-only detail.
    final ExitIpDetail? priv = parseFreeIpApi(
        '{"ipAddress":"192.168.1.1","countryName":null,"cityName":null}');
    expect(priv?.ip, '192.168.1.1');
    expect(priv?.hasGeo, isFalse);
    expect(parseFreeIpApi('not json'), isNull);
    expect(parseFreeIpApi('{}'), isNull);
    // Free tier endpoint shape (paid /api/json form must not creep in).
    expect(freeIpApiUrl(), 'https://free.freeipapi.com/api/v1/json');
    expect(freeIpApiUrl('1.2.3.4'),
        'https://free.freeipapi.com/api/v1/json/1.2.3.4');
    expect(freeIpApiUrl('2001:db8::9'),
        'https://free.freeipapi.com/api/v1/json/2001%3Adb8%3A%3A9');
  });

  test('parseGeoJs extracts geo/asn/timezone, drops unknown sentinels', () {
    final ExitIpDetail? d = parseGeoJs(geoJsBody);
    expect(d?.ip, '203.0.113.9');
    expect(d?.country, 'Japan');
    expect(d?.countryCode, 'JP');
    expect(d?.region, 'Tokyo');
    expect(d?.city, 'Tokyo');
    expect(d?.asn, 'AS2516');
    expect(d?.isp, 'KDDI');
    expect(d?.timezone, 'Asia/Tokyo');
    expect(d?.source, 'geojs.io');
    // Documented unknowns: asn 64512 / organization_name
    // "Unknown" must not surface as real values.
    final ExitIpDetail? unknown = parseGeoJs('{"ip":"203.0.113.9",'
        '"country_code":"HK","asn":64512,'
        '"organization_name":"Unknown",'
        '"organization":"AS64512 Unknown"}');
    expect(unknown?.country, 'Hong Kong');
    expect(unknown?.asn, isNull);
    expect(unknown?.isp, isNull);
    // Array-wrapped (?ip= query form) tolerated; garbage rejected.
    expect(parseGeoJs('[$geoJsBody]')?.country, 'Japan');
    expect(parseGeoJs('not json'), isNull);
    expect(parseGeoJs('{}'), isNull);
    expect(geoJsUrl(), 'https://ipv4.geojs.io/v1/ip/geo.json');
    expect(geoJsUrl('1.2.3.4'), 'https://get.geojs.io/v1/ip/geo/1.2.3.4.json');
    // IPv6 by-IP: colons percent-encoded into one path segment.
    expect(geoJsUrl('2001:db8::9'),
        'https://get.geojs.io/v1/ip/geo/2001%3Adb8%3A%3A9.json');
  });

  test('parseIpQuery nested + flat shapes, URL forms', () {
    final ExitIpDetail? d = parseIpQuery(ipQueryBody);
    expect(d?.ip, '203.0.113.9');
    expect(d?.country, 'Japan');
    expect(d?.countryCode, 'JP');
    expect(d?.region, 'Tokyo');
    expect(d?.city, 'Tokyo');
    expect(d?.asn, 'AS2516');
    expect(d?.isp, 'KDDI');
    expect(d?.timezone, 'Asia/Tokyo');
    expect(d?.source, 'ipquery.io');
    // Flat variant + bare ASN + country code only.
    final ExitIpDetail? flat = parseIpQuery('{"ip":"203.0.113.9",'
        '"asn":2516,"org":"KDDI","country_code":"JP",'
        '"state":"Tokyo","city":"Tokyo"}');
    expect(flat?.country, 'Japan');
    expect(flat?.asn, 'AS2516');
    expect(flat?.isp, 'KDDI');
    expect(parseIpQuery('not json'), isNull);
    expect(parseIpQuery('{}'), isNull);
    expect(ipQueryUrl(), 'https://api.ipquery.io/?format=json');
    expect(ipQueryUrl('1.2.3.4'), 'https://api.ipquery.io/1.2.3.4?format=json');
    expect(ipQueryUrl('2001:db8::9'),
        'https://api.ipquery.io/2001%3Adb8%3A%3A9?format=json');
  });

  test('parseCountryIs maps ISO code, tolerates subdivision shapes', () {
    final ExitIpDetail? d = parseCountryIs(countryIsBody);
    expect(d?.country, 'Japan');
    expect(d?.countryCode, 'JP');
    expect(d?.region, 'Tokyo');
    expect(d?.city, 'Tokyo');
    expect(d?.asn, 'AS2516');
    expect(d?.isp, 'KDDI');
    expect(d?.timezone, 'Asia/Tokyo');
    expect(d?.source, 'country.is');
    // Subdivision as {name} / {code} objects; unknown country
    // code is kept as the code instead of guessing a name.
    expect(
      parseCountryIs('{"ip":"1.2.3.4","country":"HK",'
              '"subdivision":{"name":"Kowloon"}}')
          ?.region,
      'Kowloon',
    );
    expect(
      parseCountryIs('{"ip":"1.2.3.4","country":"HK",'
              '"subdivision":{"code":"KLN"}}')
          ?.country,
      'Hong Kong',
    );
    expect(parseCountryIs('{"ip":"1.2.3.4","country":"ZZ"}')?.country, 'ZZ');
    expect(parseCountryIs('garbage'), isNull);
    expect(countryIsUrl(),
        'https://api.country.is/?fields=city,subdivision,asn,location');
    expect(countryIsUrl('1.2.3.4'),
        'https://api.country.is/1.2.3.4?fields=city,subdivision,asn,location');
    expect(
        countryIsUrl('2001:db8::9'),
        'https://api.country.is/2001%3Adb8%3A%3A9'
        '?fields=city,subdivision,asn,location');
  });

  test('parseCloudflareTrace country, XX/T1 are IP-only', () {
    final ExitIpDetail? d = parseCloudflareTrace(traceBody);
    expect(d?.ip, '203.0.113.9');
    expect(d?.country, 'Hong Kong');
    expect(d?.countryCode, 'HK');
    expect(d?.source, 'cloudflare.com');
    expect(d?.hasGeo, isTrue);
    for (final String loc in <String>['XX', 'T1']) {
      final ExitIpDetail? noGeo =
          parseCloudflareTrace('ip=203.0.113.9\nloc=$loc\n');
      expect(noGeo?.ip, '203.0.113.9');
      expect(noGeo?.hasGeo, isFalse, reason: 'loc=$loc carries no country');
    }
    expect(parseCloudflareTrace('loc=HK\n'), isNull);
    expect(parseCloudflareTrace('garbage'), isNull);
    expect(cloudflareTraceUrl, 'https://www.cloudflare.com/cdn-cgi/trace');
  });

  test('cache hit: same exit IP does not re-hit geo providers', () async {
    final ExitGeoCache cache = ExitGeoCache();
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api.ipify.org': () async => ok(ipifyBody),
      'geojs.io': () async => ok(geoJsBody),
      'ipquery.io': () async => ok(ipQueryBody),
    });
    final ExitIpDetail? first =
        await resolveExitDetail(get: http.call, cache: cache, now: () => t0);
    expect(first?.country, 'Japan');
    expect(first?.source, 'geojs.io');
    expect(first?.geoFromCache, isFalse);
    expect(first?.geoFetchedAt, t0);
    expect(http.hitsContaining('geojs.io'), 1);
    expect(http.hitsContaining('ipquery.io'), 0);

    final ExitIpDetail? second = await resolveExitDetail(
      get: http.call,
      cache: cache,
      now: () => t0.add(const Duration(days: 6)),
    );
    expect(second?.country, 'Japan');
    expect(second?.geoFromCache, isTrue);
    expect(second?.geoFetchedAt, t0);
    expect(http.hitsContaining('geojs.io'), 1,
        reason: 'cached geo must not re-query geojs.io');
    expect(http.hitsContaining('country.is'), 0);
    expect(
      second!.sourceStatuses.any((GeoSourceStatus s) =>
          s.source == '本地缓存' && s.ok && s.label.contains('7 天')),
      isTrue,
    );

    // Past the 7-day TTL the geo is queried again.
    final ExitIpDetail? third = await resolveExitDetail(
      get: http.call,
      cache: cache,
      now: () => t0.add(const Duration(days: 8)),
    );
    expect(third?.geoFromCache, isFalse);
    expect(http.hitsContaining('geojs.io'), 2);
  });

  test('7-day TTL boundary: exactly 7 days hits, just past misses', () {
    final ExitGeoCache cache = ExitGeoCache();
    cache.store(
      ExitIpDetail(
          ip: '203.0.113.9',
          country: 'Japan',
          city: 'Tokyo',
          source: 'ipquery.io',
          geoFetchedAt: t0),
      t0,
    );
    expect(cache.lookup('203.0.113.9', t0.add(const Duration(days: 7))),
        isNotNull);
    expect(
        cache.lookup(
            '203.0.113.9', t0.add(const Duration(days: 7, seconds: 1))),
        isNull);
  });

  test('fast geojs success never starts later sources', () async {
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api.ipify.org': () async => ok(ipifyBody),
      'geojs.io': () async => ok(geoJsBody),
      'ipquery.io': () async => ok(ipQueryBody),
      'country.is': () async => ok(countryIsBody),
      'freeipapi': () async => ok(freeBody),
      'ipwho.is': () async => ok(whoBody),
      'ipinfo.io': () async => ok('{"ip":"203.0.113.9","country":"JP"}'),
      'cloudflare.com': () async => ok(traceBody),
    });
    final ExitIpDetail? d = await resolveExitDetail(
      get: http.call,
      cache: ExitGeoCache(),
      now: () => t0,
      raceDelay: const Duration(milliseconds: 50),
    );
    expect(d?.source, 'geojs.io');
    // Later sources in particular must stay untouched while
    // the first source (GeoJS) answers.
    for (final String later in <String>[
      'ipquery.io',
      'country.is',
      'freeipapi',
      'ipwho.is',
      'ipinfo.io',
      'cloudflare.com',
    ]) {
      expect(http.hitsContaining(later), 0, reason: '$later not started');
    }
    expect(
      d!.sourceStatuses.map((GeoSourceStatus s) => s.source),
      <String>['api.ipify.org', 'geojs.io'],
    );
  });

  test('geojs 429 auto-switches to ipquery.io', () async {
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api.ipify.org': () async => ok(ipifyBody),
      'geojs.io': () async => status(429),
      'ipquery.io': () async => ok(ipQueryBody),
      'country.is': () async => ok(countryIsBody),
      'freeipapi': () async => ok(freeBody),
    });
    final ExitIpDetail? d = await resolveExitDetail(
      get: http.call,
      cache: ExitGeoCache(),
      now: () => t0,
      raceDelay: const Duration(milliseconds: 50),
    );
    expect(d?.source, 'ipquery.io');
    expect(d?.country, 'Japan');
    expect(http.hitsContaining('country.is'), 0);
    expect(http.hitsContaining('freeipapi'), 0);
    final Map<String, GeoSourceStatus> bySource = <String, GeoSourceStatus>{
      for (final GeoSourceStatus s in d!.sourceStatuses) s.source: s,
    };
    expect(bySource['geojs.io']?.statusCode, 429);
    expect(bySource['ipquery.io']?.ok, isTrue);
  });

  test('hedged race: slow geojs, ipquery.io joins and wins', () async {
    final Completer<NetworkHttpResult> geoGate = Completer<NetworkHttpResult>();
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api.ipify.org': () async => ok(ipifyBody),
      'geojs.io': () => geoGate.future,
      'ipquery.io': () async => ok(ipQueryBody),
      'country.is': () async => ok(countryIsBody),
      'freeipapi': () async => ok(freeBody),
    });
    final ExitIpDetail? d = await resolveExitDetail(
      get: http.call,
      cache: ExitGeoCache(),
      now: () => t0,
      // 50ms: enough slack for the instant winner to be
      // processed before the next hedge arms on a loaded CI
      // host (10ms flaked: country.is joined before the win
      // landed and the zero-hit assertions failed).
      raceDelay: const Duration(milliseconds: 50),
    );
    expect(d?.source, 'ipquery.io');
    expect(d?.country, 'Japan');
    expect(http.hitsContaining('ipquery.io'), 1);
    expect(http.hits, contains(ipQueryUrl('203.0.113.9')));
    expect(http.hitsContaining('country.is'), 0);
    expect(http.hitsContaining('freeipapi'), 0);
    geoGate.complete(ok(geoJsBody)); // release the loser
  });

  test('429 cooldown: next round skips the source, expires after 20min',
      () async {
    final ExitGeoCache cache = ExitGeoCache();
    bool geoRateLimited = true;
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api.ipify.org': () async => ok(ipifyBody),
      'geojs.io': () async => geoRateLimited ? status(429) : ok(geoJsBody),
      'ipquery.io': () async => status(500),
      'country.is': () async => status(500),
      'freeipapi': () async => status(500),
      'ipwho.is': () async => status(500),
      'cloudflare.com': () async => ok('ip=203.0.113.9\nloc=XX\n'),
    });
    // Round 1: geojs 429s, everything else fails too, so no
    // geo is cached and round 2 must race again.
    final ExitIpDetail? first = await resolveExitDetail(
      get: http.call,
      cache: cache,
      now: () => t0,
      raceDelay: const Duration(milliseconds: 1),
    );
    expect(first?.hasGeo, isFalse);
    expect(http.hitsContaining('geojs.io'), 1);

    // Round 2 within the 20-minute minute-tier cooldown: geojs
    // would succeed now but must be skipped with a visible
    // cooldown status.
    geoRateLimited = false;
    final ExitIpDetail? second = await resolveExitDetail(
      get: http.call,
      cache: cache,
      now: () => t0.add(const Duration(minutes: 10)),
      raceDelay: const Duration(milliseconds: 1),
    );
    expect(second?.hasGeo, isFalse);
    expect(http.hitsContaining('geojs.io'), 1,
        reason: 'cooled-down source must not be re-hit');
    final GeoSourceStatus? cooled = second!.sourceStatuses
        .where((GeoSourceStatus s) => s.source == 'geojs.io')
        .firstOrNull;
    expect(cooled?.errorKind, 'cooldown');
    expect(cooled?.label, contains('429 冷却中，已跳过'));

    // After the 20-minute cooldown the source is tried again
    // (no cache clear needed: nothing was ever cached).
    final ExitIpDetail? third = await resolveExitDetail(
      get: http.call,
      cache: cache,
      now: () => t0.add(const Duration(minutes: 21)),
      raceDelay: const Duration(milliseconds: 1),
    );
    expect(third?.source, 'geojs.io');
    expect(http.hitsContaining('geojs.io'), 2);
  });

  test('degraded round keeps cached geo and exposes 429 reasons', () async {
    final ExitGeoCache cache = ExitGeoCache();
    cache.store(
      ExitIpDetail(
          ip: '203.0.113.9',
          country: 'Japan',
          city: 'Tokyo',
          source: 'ipquery.io',
          geoFetchedAt: t0),
      t0,
    );
    // ipify fails so the cache short-circuit cannot fire; the
    // self-query race 429s / reveals the IP only, and the
    // degraded result merges the cached geo back in.
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api.ipify.org': () async => status(429),
      'geojs.io': () async => status(429),
      'ipquery.io': () async => status(429),
      'country.is': () async => status(429),
      'freeipapi': () async => status(429),
      'ipwho.is': () async => status(429),
      'ipinfo.io': () async => ok('{"ip":"203.0.113.9"}'),
      'cloudflare.com': () async => ok('ip=203.0.113.9\nloc=XX\n'),
    });
    final ExitIpDetail? d = await resolveExitDetail(
      get: http.call,
      cache: cache,
      now: () => t0.add(const Duration(hours: 1)),
      raceDelay: const Duration(milliseconds: 1),
    );
    expect(d?.ip, '203.0.113.9');
    expect(d?.country, 'Japan',
        reason: 'degraded result must not overwrite cached geo');
    expect(d?.geoFromCache, isTrue);
    expect(d?.geoFetchedAt, t0);
    final Map<String, GeoSourceStatus> bySource = <String, GeoSourceStatus>{
      for (final GeoSourceStatus s in d!.sourceStatuses) s.source: s,
    };
    for (final String src in <String>[
      'geojs.io',
      'ipquery.io',
      'country.is',
      'freeipapi.com',
      'ipwho.is',
    ]) {
      expect(bySource[src]?.statusCode, 429, reason: src);
      expect(bySource[src]?.label, contains('HTTP 429'), reason: src);
    }
    expect(bySource['cloudflare.com']?.errorKind, 'noGeo');
    expect(bySource.containsKey('ipinfo.io'), isFalse,
        reason: 'ipinfo.io source was removed');
    expect(http.hitsContaining('ipinfo.io'), 0);
  });

  test('all sources fail: null detail, every reason reported', () async {
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api.ipify.org': () async =>
          const NetworkHttpResult(errorKind: 'timeout'),
      'geojs.io': () async => status(429),
      'ipquery.io': () async => status(429),
      'country.is': () async => ok('garbage'),
      'freeipapi': () async => const NetworkHttpResult(errorKind: 'network'),
      'ipwho.is': () async => status(429),
      'ipinfo.io': () async => ok('{"ip":"203.0.113.9","country":"JP"}'),
      'cloudflare.com': () async =>
          const NetworkHttpResult(errorKind: 'network'),
    });
    List<GeoSourceStatus> reported = const <GeoSourceStatus>[];
    final ExitIpDetail? d = await resolveExitDetail(
      get: http.call,
      cache: ExitGeoCache(),
      now: () => t0,
      raceDelay: const Duration(milliseconds: 1),
      onStatuses: (List<GeoSourceStatus> s) => reported = s,
    );
    expect(d, isNull);
    expect(reported.length, 7); // ipify + six geo sources
    expect(
      reported.map((GeoSourceStatus s) => s.source),
      <String>[
        'api.ipify.org',
        'geojs.io',
        'ipquery.io',
        'freeipapi.com',
        'country.is',
        'ipwho.is',
        'cloudflare.com',
      ],
    );
    expect(
      reported.map((GeoSourceStatus s) => s.displayLine).join('；'),
      allOf(contains('超时'), contains('HTTP 429'), contains('网络错误'),
          contains('响应无法解析')),
    );
  });

  test('cloudflare trace is the country-level last resort', () async {
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api.ipify.org': () async => ok(ipifyBody),
      'geojs.io': () async => status(429),
      'ipquery.io': () async => status(429),
      'country.is': () async => status(429),
      'freeipapi': () async => const NetworkHttpResult(errorKind: 'timeout'),
      'ipwho.is': () async => status(429),
      'ipinfo.io': () async => status(429),
      'cloudflare.com': () async => ok(traceBody),
    });
    final ExitIpDetail? d = await resolveExitDetail(
      get: http.call,
      cache: ExitGeoCache(),
      now: () => t0,
      raceDelay: const Duration(milliseconds: 1),
    );
    expect(d?.source, 'cloudflare.com');
    expect(d?.country, 'Hong Kong');
    expect(d?.ip, '203.0.113.9');
  });

  test('trace IP mismatch is rejected, never attributed to the exit', () async {
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api.ipify.org': () async => ok(ipifyBody),
      'geojs.io': () async => status(500),
      'ipquery.io': () async => status(500),
      'country.is': () async => status(500),
      'freeipapi': () async => status(500),
      'ipwho.is': () async => status(500),
      'ipinfo.io': () async => status(500),
      // Trace self-query left via a different node.
      'cloudflare.com': () async => ok('ip=198.51.100.7\nloc=HK\n'),
    });
    final ExitIpDetail? d = await resolveExitDetail(
      get: http.call,
      cache: ExitGeoCache(),
      now: () => t0,
      raceDelay: const Duration(milliseconds: 1),
    );
    expect(d?.ip, '203.0.113.9');
    expect(d?.country, isNull);
    expect(d?.hasGeo, isFalse);
    final GeoSourceStatus? cf = d!.sourceStatuses
        .where((GeoSourceStatus s) => s.source == 'cloudflare.com')
        .firstOrNull;
    expect(cf?.errorKind, 'mismatch');
    expect(cf?.label, contains('不一致'));
  });

  test('trace adopted when the exit IP is still unknown', () async {
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api.ipify.org': () async => status(500),
      'geojs.io': () async => status(500),
      'ipquery.io': () async => status(500),
      'country.is': () async => status(500),
      'freeipapi': () async => status(500),
      'ipwho.is': () async => status(500),
      'ipinfo.io': () async => status(500),
      'cloudflare.com': () async => ok('ip=198.51.100.7\nloc=JP\n'),
    });
    final ExitIpDetail? d = await resolveExitDetail(
      get: http.call,
      cache: ExitGeoCache(),
      now: () => t0,
      raceDelay: const Duration(milliseconds: 1),
    );
    expect(d?.ip, '198.51.100.7');
    expect(d?.country, 'Japan');
    expect(d?.source, 'cloudflare.com');
  });

  test('slow ipify: geo self-query starts after hedge and wins', () async {
    final Completer<NetworkHttpResult> ipifyGate =
        Completer<NetworkHttpResult>();
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api.ipify.org': () => ipifyGate.future,
      'geojs.io': () async => ok(geoJsBody),
      'ipquery.io': () async => ok(ipQueryBody),
    });
    final ExitIpDetail? d = await resolveExitDetail(
      get: http.call,
      cache: ExitGeoCache(),
      now: () => t0,
      raceDelay: const Duration(milliseconds: 50),
    );
    expect(d?.country, 'Japan');
    expect(d?.source, 'geojs.io');
    expect(http.hits, contains(geoJsUrl()));
    ipifyGate.complete(ok(ipifyBody));
  });

  test('cache persists to disk: entries + cooldown survive reload', () async {
    final Directory dir =
        await Directory.systemTemp.createTemp('skylane_geo_cache_test');
    addTearDown(() => dir.delete(recursive: true));
    final File file = File('${dir.path}/exit_geo_cache.json');

    final ExitGeoCache first = ExitGeoCache(file: file);
    first.store(
      ExitIpDetail(
        ip: '203.0.113.9',
        country: 'Japan',
        region: 'Tokyo',
        city: 'Tokyo',
        isp: 'KDDI',
        asn: 'AS2516',
        timezone: 'Asia/Tokyo',
        source: 'ipquery.io',
        geoFetchedAt: t0,
      ),
      t0,
    );
    first.recordRateLimit('ipwho.is', '203.0.113.9', t0);
    first.recordRateLimit('geojs.io', 'exit:self', t0);
    await first.flush();
    expect(await file.exists(), isTrue);

    final ExitGeoCache reloaded = ExitGeoCache(file: file);
    // Load while both cooldowns are still live (geojs 20min,
    // ipwho 18h); the geo entry itself is read back 3 days later.
    await reloaded.load(t0.add(const Duration(minutes: 10)));
    final ExitIpDetail? hit =
        reloaded.lookup('203.0.113.9', t0.add(const Duration(days: 3)));
    expect(hit?.country, 'Japan');
    expect(hit?.city, 'Tokyo');
    expect(hit?.asn, 'AS2516');
    expect(hit?.source, 'ipquery.io');
    expect(hit?.geoFetchedAt, t0);
    expect(hit?.geoFromCache, isTrue);
    expect(
        reloaded.isCoolingDown(
            'ipwho.is', '203.0.113.9', t0.add(const Duration(hours: 1))),
        isTrue);
    expect(
        reloaded.isCoolingDown(
            'geojs.io', 'exit:self', t0.add(const Duration(minutes: 10))),
        isTrue);
    expect(
        reloaded.isCoolingDown(
            'geojs.io', 'exit:self', t0.add(const Duration(minutes: 21))),
        isFalse,
        reason: 'minute-tier cooldown is 20 minutes, not hours');
    expect(
        reloaded.isCoolingDown(
            'ipwho.is', '203.0.113.9', t0.add(const Duration(hours: 7))),
        isTrue,
        reason: 'daily-quota cooldown outlasts the old 6h');
    expect(
        reloaded.isCoolingDown(
            'ipwho.is', '203.0.113.9', t0.add(const Duration(hours: 19))),
        isFalse);

    // Expired entries are dropped on load.
    final ExitGeoCache stale = ExitGeoCache(file: file);
    await stale.load(t0.add(const Duration(days: 8)));
    expect(stale.length, 0);
  });

  test('corrupt cache file loads as empty instead of crashing', () async {
    final Directory dir =
        await Directory.systemTemp.createTemp('skylane_geo_cache_bad');
    addTearDown(() => dir.delete(recursive: true));
    final File file = File('${dir.path}/exit_geo_cache.json');
    await file.writeAsString('{"entries":[{"ip":123},42],"cooldowns":"x"}');
    final ExitGeoCache cache = ExitGeoCache(file: file);
    await cache.load(t0);
    expect(cache.length, 0);
    await file.writeAsString('not json at all');
    await cache.load(t0);
    expect(cache.length, 0);
    // And it can still store + persist afterwards.
    cache.store(
      ExitIpDetail(
          ip: '203.0.113.9',
          country: 'Japan',
          source: 'ipquery.io',
          geoFetchedAt: t0),
      t0,
    );
    await cache.flush();
    final ExitGeoCache reloaded = ExitGeoCache(file: file);
    await reloaded.load(t0);
    expect(reloaded.lookup('203.0.113.9', t0)?.country, 'Japan');
  });

  test('baseline is IP-only: ipify -> geojs ip.json, no geo providers',
      () async {
    final ExitGeoCache cache = ExitGeoCache();
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api6.ipify.org': () async => ok('{"ip":"2001:db8::7"}'),
      'api.ipify.org': () async => status(429),
      'geojs.io/v1/ip.json': () async => ok('{"ip":"198.51.100.7"}'),
      'ipquery.io': () async =>
          ok(ipQueryBody.replaceAll('203.0.113.9', '198.51.100.7')),
      'country.is': () async =>
          ok(countryIsBody.replaceAll('203.0.113.9', '198.51.100.7')),
      'freeipapi': () async =>
          ok(freeBody.replaceAll('203.0.113.9', '198.51.100.7')),
      'ipwho.is': () async =>
          ok(whoBody.replaceAll('203.0.113.9', '198.51.100.7')),
    });
    final DirectBaseline b = await resolveDirectBaseline(
      get: http.call,
      cache: cache,
      now: () => t0,
    );
    expect(b.ip, '198.51.100.7');
    expect(b.ipv6, '2001:db8::7');
    expect(b.error, isNull);
    expect(
      b.sourceStatuses.map((GeoSourceStatus s) => s.source),
      <String>['api.ipify.org', 'geojs.io'],
    );
    expect(b.sourceStatuses.first.label, contains('HTTP 429'));
    expect(http.hits, contains(geoJsIpOnlyUrl));
    // The real address must not be exposed to geo providers,
    // and no baseline geo may be cached.
    for (final String geo in <String>[
      'ipquery.io',
      'country.is',
      'freeipapi',
      'ipwho.is',
      'geo.json',
    ]) {
      expect(http.hitsContaining(geo), 0, reason: '$geo not queried');
    }
    expect(cache.length, 0);
  });

  test('baseline falls back to cloudflare trace IP, country ignored', () async {
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api6.ipify.org': () async => status(503),
      'api.ipify.org': () async => status(500),
      'geojs.io/v1/ip.json': () async =>
          const NetworkHttpResult(errorKind: 'timeout'),
      'cloudflare.com': () async => ok('ip=198.51.100.7\nloc=JP\n'),
    });
    final DirectBaseline b = await resolveDirectBaseline(
      get: http.call,
      cache: ExitGeoCache(),
      now: () => t0,
    );
    expect(b.ip, '198.51.100.7');
    expect(b.error, isNull);
    expect(
      b.sourceStatuses.map((GeoSourceStatus s) => s.source),
      <String>['api.ipify.org', 'geojs.io', 'cloudflare.com'],
    );
  });

  test(
      'baseline all fail: error carries per-source reasons, leak '
      'finding repeats them', () async {
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api6.ipify.org': () async => status(503),
      'api.ipify.org': () async => status(429),
      'geojs.io/v1/ip.json': () async => status(429),
      'cloudflare.com': () async =>
          const NetworkHttpResult(errorKind: 'network'),
    });
    final DirectBaseline b = await resolveDirectBaseline(
      get: http.call,
      cache: ExitGeoCache(),
      now: () => t0,
    );
    expect(b.ip, isNull);
    expect(b.error, contains('api.ipify.org：HTTP 429'));
    expect(b.error, contains('geojs.io：HTTP 429'));
    expect(b.error, contains('cloudflare.com：网络错误'));
    expect(b.error, isNot(contains('ipquery.io')));
    expect(b.error, isNot(contains('ipwho.is')));

    final LeakAssessment a = assessExitLeak(
      connected: true,
      expectsDirect: false,
      snapshot: NetworkSnapshot(
        exit: const ExitIpDetail(ip: '203.0.113.9', country: 'Japan'),
        baseline: b,
      ),
    );
    expect(a.level, LeakBadgeLevel.unknown);
    expect(
      a.findings.any((LeakFinding f) => f.detail.contains('HTTP 429')),
      isTrue,
    );
  });

  test('ipv6 exit: api6 failure auto-switches to ipv6.geojs', () async {
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api6.ipify.org': () async => status(503),
      'ipv6.geojs.io': () async => ok('{"ip":"2001:db8::9"}'),
    });
    expect(await resolveIpv6Exit(get: http.call), '2001:db8::9');
  });

  test('ipv6 exit: an IPv4 answer is rejected, next source wins', () async {
    // Regression: the old dual-stack api64 probe under
    // prefer_ipv4 answered with the IPv4 exit and the card
    // showed 未检测到 on IPv6-capable nodes.
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api6.ipify.org': () async => ok('{"ip":"203.0.113.9"}'),
      'ipv6.geojs.io': () async => ok('{"ip":"2001:db8::10"}'),
    });
    expect(await resolveIpv6Exit(get: http.call), '2001:db8::10');
  });

  test('ipv6 exit: all sources fail -> null (honestly no v6)', () async {
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api6.ipify.org': () async =>
          const NetworkHttpResult(errorKind: 'network'),
      'ipv6.geojs.io': () async =>
          const NetworkHttpResult(errorKind: 'timeout'),
    });
    expect(await resolveIpv6Exit(get: http.call), isNull);
  });

  const String v6GeoJsBody = '{"ip":"2001:db8::9","country":"Netherlands",'
      '"country_code":"NL","region":"North Holland","city":"Amsterdam",'
      '"timezone":"Europe/Amsterdam","asn":64500,'
      '"organization_name":"Example Telecom",'
      '"organization":"AS64500 Example Telecom"}';

  test('ipv6 geo: probed address really queried by-IP, then cached', () async {
    final ExitGeoCache cache = ExitGeoCache();
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api6.ipify.org': () async => ok('{"ip":"2001:db8::9"}'),
      'get.geojs.io': () async => ok(v6GeoJsBody),
      'ipquery.io': () async => ok(ipQueryBody),
    });
    final ExitIpDetail? d = await resolveIpv6ExitDetail(
      get: http.call,
      cache: cache,
      now: () => t0,
      raceDelay: const Duration(milliseconds: 10),
    );
    expect(d?.ip, '2001:db8::9');
    expect(d?.country, 'Netherlands');
    expect(d?.city, 'Amsterdam');
    expect(d?.asn, 'AS64500');
    expect(d?.source, 'geojs.io');
    expect(d?.geoFromCache, isFalse);
    // By-IP endpoint for the IPv6 address itself (encoded),
    // GeoJS first; later sources never started.
    expect(http.hits, contains(geoJsUrl('2001:db8::9')));
    expect(http.hitsContaining('ipquery.io'), 0);

    // Complete geo: 7-day cache, no provider re-hit.
    final ExitIpDetail? second = await resolveIpv6ExitDetail(
      get: http.call,
      cache: cache,
      now: () => t0.add(const Duration(days: 6)),
      raceDelay: const Duration(milliseconds: 10),
    );
    expect(second?.country, 'Netherlands');
    expect(second?.geoFromCache, isTrue);
    expect(http.hitsContaining('get.geojs.io'), 1,
        reason: 'cached IPv6 geo must not re-query geojs.io');
    expect(
      second!.sourceStatuses.any((GeoSourceStatus st) =>
          st.source == '本地缓存' && st.ok && st.label.contains('7 天')),
      isTrue,
    );
  });

  test('ipv6 geo: country-only result cached 3h, then retried', () async {
    final ExitGeoCache cache = ExitGeoCache();
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api6.ipify.org': () async => ok('{"ip":"2001:db8::9"}'),
      'get.geojs.io': () async =>
          ok('{"ip":"2001:db8::9","country":"Netherlands",'
              '"country_code":"NL"}'),
    });
    Future<ExitIpDetail?> at(DateTime now) => resolveIpv6ExitDetail(
          get: http.call,
          cache: cache,
          now: () => now,
          raceDelay: const Duration(milliseconds: 10),
        );
    expect((await at(t0))?.isCompleteGeo, isFalse);
    final ExitIpDetail? hit = await at(t0.add(const Duration(hours: 2)));
    expect(hit?.geoFromCache, isTrue);
    expect(http.hitsContaining('get.geojs.io'), 1);
    final ExitIpDetail? retry = await at(t0.add(const Duration(hours: 4)));
    expect(retry?.geoFromCache, isFalse);
    expect(http.hitsContaining('get.geojs.io'), 2,
        reason: 'provisional IPv6 geo expires after 3 hours');
  });

  test('ipv6 geo failure: IP-only, honest statuses, no IPv4 region borrowed',
      () async {
    final ExitGeoCache cache = ExitGeoCache();
    // Known complete IPv4 geo in the same cache must not leak
    // into the IPv6 detail.
    cache.store(
      ExitIpDetail(
          ip: '203.0.113.9',
          country: 'Japan',
          city: 'Tokyo',
          source: 'geojs.io',
          geoFetchedAt: t0),
      t0,
    );
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api6.ipify.org': () async => ok('{"ip":"2001:db8::9"}'),
      'get.geojs.io': () async => status(429),
      'ipquery.io': () async => status(500),
      'freeipapi': () async => status(500),
      'country.is': () async => status(500),
      'ipwho.is': () async => status(500),
      // Trace self-query egresses via IPv4: its country must
      // not be attributed to the IPv6 exit.
      'cloudflare.com': () async => ok(traceBody),
    });
    List<GeoSourceStatus> statuses = const <GeoSourceStatus>[];
    final ExitIpDetail? d = await resolveIpv6ExitDetail(
      get: http.call,
      cache: cache,
      now: () => t0,
      raceDelay: const Duration(milliseconds: 10),
      onStatuses: (List<GeoSourceStatus> st) => statuses = st,
    );
    expect(d?.ip, '2001:db8::9');
    expect(d?.hasGeo, isFalse);
    expect(d?.country, isNull, reason: 'no borrowed IPv4/trace region');
    final Map<String, GeoSourceStatus> bySource = <String, GeoSourceStatus>{
      for (final GeoSourceStatus st in statuses) st.source: st,
    };
    expect(bySource['geojs.io']?.statusCode, 429);
    expect(bySource['cloudflare.com']?.errorKind, 'mismatch');
    // 429 cooldown bucketed by the IPv6 address, not the IPv4 exit.
    expect(cache.isCoolingDown('geojs.io', '2001:db8::9', t0), isTrue);
    expect(cache.isCoolingDown('geojs.io', '203.0.113.9', t0), isFalse);
  });

  test('ipv6 geo: expanded-form answer normalised to probed address', () async {
    final ExitGeoCache cache = ExitGeoCache();
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api6.ipify.org': () async => ok('{"ip":"2001:db8::9"}'),
      'get.geojs.io': () async =>
          ok('{"ip":"2001:0db8:0000:0000:0000:0000:0000:0009",'
              '"country":"Netherlands","city":"Amsterdam"}'),
    });
    final ExitIpDetail? d = await resolveIpv6ExitDetail(
      get: http.call,
      cache: cache,
      now: () => t0,
      raceDelay: const Duration(milliseconds: 10),
    );
    expect(d?.ip, '2001:db8::9');
    expect(d?.country, 'Netherlands');
    expect(cache.lookup('2001:db8::9', t0)?.country, 'Netherlands',
        reason: 'cache keyed by the probed form, not the expanded one');
  });

  test('ipv6 geo: answer for a different address is rejected', () async {
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api6.ipify.org': () async => ok('{"ip":"2001:db8::9"}'),
      'get.geojs.io': () async =>
          ok('{"ip":"2001:db8::99","country":"Japan","city":"Tokyo"}'),
      'ipquery.io': () async =>
          ok('{"ip":"2001:db8::9","location":{"country":"Netherlands",'
              '"city":"Amsterdam"}}'),
    });
    final ExitIpDetail? d = await resolveIpv6ExitDetail(
      get: http.call,
      cache: ExitGeoCache(),
      now: () => t0,
      raceDelay: const Duration(milliseconds: 10),
    );
    expect(d?.source, 'ipquery.io');
    expect(d?.country, 'Netherlands');
    expect(
      d!.sourceStatuses.any((GeoSourceStatus st) =>
          st.source == 'geojs.io' && st.errorKind == 'mismatch'),
      isTrue,
    );
  });

  test('ipv6 geo: no IPv6 exit -> null, no geo provider hit', () async {
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api6.ipify.org': () async =>
          const NetworkHttpResult(errorKind: 'network'),
      'ipv6.geojs.io': () async =>
          const NetworkHttpResult(errorKind: 'timeout'),
      'get.geojs.io': () async => ok(v6GeoJsBody),
    });
    expect(
      await resolveIpv6ExitDetail(
        get: http.call,
        cache: ExitGeoCache(),
        now: () => t0,
        raceDelay: const Duration(milliseconds: 10),
      ),
      isNull,
    );
    expect(http.hitsContaining('get.geojs.io'), 0);
  });

  test('provisional country-level geo: 3h TTL, then fuller source retried',
      () async {
    // Quality grading itself.
    expect(const ExitIpDetail(ip: '1.2.3.4', country: 'Japan').isCompleteGeo,
        isFalse);
    expect(
        const ExitIpDetail(ip: '1.2.3.4', country: 'Japan', city: 'Tokyo')
            .isCompleteGeo,
        isTrue);
    expect(
        const ExitIpDetail(ip: '1.2.3.4', asn: 'AS2516', isp: 'KDDI')
            .isCompleteGeo,
        isTrue);
    expect(const ExitIpDetail(ip: '1.2.3.4', asn: 'AS2516').isCompleteGeo,
        isFalse);

    final ExitGeoCache unit = ExitGeoCache();
    unit.store(
      ExitIpDetail(
          ip: '203.0.113.9',
          country: 'Hong Kong',
          source: 'cloudflare.com',
          geoFetchedAt: t0),
      t0,
    );
    expect(
        unit.lookup(
            '203.0.113.9', t0.add(const Duration(hours: 2, minutes: 59))),
        isNotNull);
    expect(
        unit.lookup(
            '203.0.113.9', t0.add(const Duration(hours: 3, minutes: 1))),
        isNull,
        reason: 'country-level provisional must not stick for 7 days');

    // A provisional store never evicts known complete geo.
    final ExitGeoCache guard = ExitGeoCache();
    guard.store(
      ExitIpDetail(
          ip: '203.0.113.9',
          country: 'Japan',
          city: 'Tokyo',
          source: 'geojs.io',
          geoFetchedAt: t0),
      t0,
    );
    guard.store(
      ExitIpDetail(
          ip: '203.0.113.9',
          country: 'Hong Kong',
          source: 'cloudflare.com',
          geoFetchedAt: t0.add(const Duration(hours: 1))),
      t0.add(const Duration(hours: 1)),
    );
    expect(guard.lookup('203.0.113.9', t0.add(const Duration(days: 1)))?.city,
        'Tokyo');

    // Integration: cloudflare country-only wins round 1, is
    // served from cache at +2h, and at +4h the race runs again
    // and a fuller geojs answer replaces it.
    final ExitGeoCache cache = ExitGeoCache();
    bool geoOk = false;
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api.ipify.org': () async => ok(ipifyBody),
      'geojs.io': () async => geoOk ? ok(geoJsBody) : status(500),
      'ipquery.io': () async => status(500),
      'freeipapi': () async => status(500),
      'country.is': () async => status(500),
      'ipwho.is': () async => status(500),
      'cloudflare.com': () async => ok(traceBody),
    });
    final ExitIpDetail? first = await resolveExitDetail(
      get: http.call,
      cache: cache,
      now: () => t0,
      raceDelay: const Duration(milliseconds: 1),
    );
    expect(first?.source, 'cloudflare.com');
    expect(first?.country, 'Hong Kong');
    expect(first?.city, isNull);
    final int geoHitsAfterFirst = http.hitsContaining('geojs.io');

    final ExitIpDetail? second = await resolveExitDetail(
      get: http.call,
      cache: cache,
      now: () => t0.add(const Duration(hours: 2)),
      raceDelay: const Duration(milliseconds: 1),
    );
    expect(second?.geoFromCache, isTrue);
    expect(http.hitsContaining('geojs.io'), geoHitsAfterFirst,
        reason: 'provisional cache still valid at +2h');

    geoOk = true;
    final ExitIpDetail? third = await resolveExitDetail(
      get: http.call,
      cache: cache,
      now: () => t0.add(const Duration(hours: 4)),
      raceDelay: const Duration(milliseconds: 1),
    );
    expect(third?.source, 'geojs.io');
    expect(third?.city, 'Tokyo');
    expect(third?.geoFromCache, isFalse);
    expect(http.hitsContaining('geojs.io'), geoHitsAfterFirst + 1);
  });

  test('single-flight: concurrent same-requester calls merge into one round',
      () async {
    final Completer<NetworkHttpResult> geoGate = Completer<NetworkHttpResult>();
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api.ipify.org': () async => ok(ipifyBody),
      'geojs.io': () => geoGate.future,
      'ipquery.io': () async => ok(ipQueryBody),
    });
    int statusCallbacks = 0;
    final ExitGeoCache cache = ExitGeoCache();
    final Future<ExitIpDetail?> a = resolveExitDetail(
      get: http.call,
      cache: cache,
      now: () => t0,
      raceDelay: const Duration(milliseconds: 50),
      onStatuses: (_) => statusCallbacks++,
    );
    final Future<ExitIpDetail?> b = resolveExitDetail(
      get: http.call,
      cache: cache,
      now: () => t0,
      raceDelay: const Duration(milliseconds: 50),
      onStatuses: (_) => statusCallbacks++,
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(http.hitsContaining('api.ipify.org'), 1);
    expect(http.hitsContaining('geojs.io'), 1);
    geoGate.complete(ok(geoJsBody));
    final List<ExitIpDetail?> both =
        await Future.wait(<Future<ExitIpDetail?>>[a, b]);
    expect(both[0]?.source, 'geojs.io');
    expect(both[1]?.source, 'geojs.io');
    expect(statusCallbacks, 2,
        reason: 'each merged caller still gets its onStatuses');
  });

  test('single-flight: different requester keys never merge', () async {
    final Completer<NetworkHttpResult> geoGate = Completer<NetworkHttpResult>();
    final ExitGeoCache cache = ExitGeoCache();
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api.ipify.org': () async => ok(ipifyBody),
      'geojs.io': () => geoGate.future,
    });
    final Future<ExitIpDetail?> a = resolveExitDetail(
      get: http.call,
      cache: cache,
      now: () => t0,
      requesterKey: 'exit:probe-pool-a',
    );
    final Future<ExitIpDetail?> b = resolveExitDetail(
      get: http.call,
      cache: cache,
      now: () => t0,
      requesterKey: 'exit:probe-pool-b',
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(http.hitsContaining('geojs.io'), 2,
        reason: 'different pools measure different exits');
    geoGate.complete(ok(geoJsBody));
    await Future.wait(<Future<ExitIpDetail?>>[a, b]);
  });

  test('daily-quota source never hedge-fires while minute tier is in flight',
      () async {
    final Map<String, Completer<NetworkHttpResult>> gates =
        <String, Completer<NetworkHttpResult>>{
      'geojs.io': Completer<NetworkHttpResult>(),
      'ipquery.io': Completer<NetworkHttpResult>(),
      'freeipapi': Completer<NetworkHttpResult>(),
      'country.is': Completer<NetworkHttpResult>(),
    };
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api.ipify.org': () async => ok(ipifyBody),
      for (final MapEntry<String, Completer<NetworkHttpResult>> e
          in gates.entries)
        e.key: () => e.value.future,
      'ipwho.is': () async => ok(whoBody),
      'cloudflare.com': () async => ok(traceBody),
    });
    final Future<ExitIpDetail?> round = resolveExitDetail(
      get: http.call,
      cache: ExitGeoCache(),
      now: () => t0,
      raceDelay: const Duration(milliseconds: 5),
    );
    // Wait until every minute-tier hedge has fired. Poll
    // instead of a fixed sleep: on a loaded CI host the 5ms
    // hedge timers can lag well past any fixed window
    // (80ms flaked in CI), while the condition itself is
    // what this test actually asserts.
    final Stopwatch hedgeWait = Stopwatch()..start();
    while (gates.keys.any((String m) => http.hitsContaining(m) == 0) &&
        hedgeWait.elapsed < const Duration(seconds: 10)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    for (final String minute in gates.keys) {
      expect(http.hitsContaining(minute), 1, reason: '$minute hedged in');
    }
    expect(http.hitsContaining('ipwho.is'), 0,
        reason: 'daily quota must not burn while minute tier may still win');
    expect(http.hitsContaining('cloudflare.com'), 0);
    // Only once every minute-tier source has actually failed
    // may the daily-quota source start.
    for (final Completer<NetworkHttpResult> gate in gates.values) {
      gate.complete(status(500));
    }
    final ExitIpDetail? d = await round;
    expect(d?.source, 'ipwho.is');
    expect(http.hitsContaining('ipwho.is'), 1);
    expect(http.hitsContaining('cloudflare.com'), 0,
        reason: 'trace stays last resort behind ipwho');
  });

  test('source order: freeipapi before country.is, ipinfo gone, 5s timeout',
      () async {
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api.ipify.org': () async => ok(ipifyBody),
      'geojs.io': () async => status(500),
      'ipquery.io': () async => status(500),
      'freeipapi': () async => status(500),
      'country.is': () async => status(500),
      'ipwho.is': () async => status(500),
      'ipinfo.io': () async => ok('{"ip":"203.0.113.9","country":"JP"}'),
      'cloudflare.com': () async => ok('ip=203.0.113.9\nloc=XX\n'),
    });
    final ExitIpDetail? d = await resolveExitDetail(
      get: http.call,
      cache: ExitGeoCache(),
      now: () => t0,
      raceDelay: const Duration(milliseconds: 1),
    );
    expect(
      d!.sourceStatuses.map((GeoSourceStatus s) => s.source),
      <String>[
        'api.ipify.org',
        'geojs.io',
        'ipquery.io',
        'freeipapi.com',
        'country.is',
        'ipwho.is',
        'cloudflare.com',
      ],
    );
    expect(http.hitsContaining('ipinfo.io'), 0);
    expect(http.timeoutByUrl[freeIpApiUrl('203.0.113.9')],
        const Duration(seconds: 5),
        reason: 'freeipapi timeout widened from 3.5s to 5s');
  });

  test('late loser is discarded: its 429 records no cooldown', () async {
    final Completer<NetworkHttpResult> geoGate = Completer<NetworkHttpResult>();
    final ExitGeoCache cache = ExitGeoCache();
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api.ipify.org': () async => ok(ipifyBody),
      'geojs.io': () => geoGate.future,
      'ipquery.io': () async => ok(ipQueryBody),
    });
    final ExitIpDetail? d = await resolveExitDetail(
      get: http.call,
      cache: cache,
      now: () => t0,
      raceDelay: const Duration(milliseconds: 5),
    );
    expect(d?.source, 'ipquery.io');
    geoGate.complete(status(429));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(cache.isCoolingDown('geojs.io', '203.0.113.9', t0), isFalse,
        reason: 'a discarded loser must not cool the source');
  });

  test('cooldown buckets, per-source durations, Retry-After clamping', () {
    final ExitGeoCache cache = ExitGeoCache();
    cache.recordRateLimit('geojs.io', '203.0.113.9', t0);
    expect(cache.isCoolingDown('geojs.io', '203.0.113.9', t0), isTrue);
    expect(cache.isCoolingDown('geojs.io', '198.51.100.7', t0), isFalse,
        reason: 'another exit IP is a different bucket');
    expect(cache.isCoolingDown('geojs.io', 'baseline:direct', t0), isFalse,
        reason: 'baseline bucket is separate from the exit pool');
    expect(cache.isCoolingDown('geojs.io', 'exit:self', t0), isFalse);
    // Minute tier: 20 minutes.
    expect(
        cache.isCoolingDown(
            'geojs.io', '203.0.113.9', t0.add(const Duration(minutes: 19))),
        isTrue);
    expect(
        cache.isCoolingDown(
            'geojs.io', '203.0.113.9', t0.add(const Duration(minutes: 21))),
        isFalse);
    // Daily quota: 18 hours.
    cache.recordRateLimit('ipwho.is', '203.0.113.9', t0);
    expect(
        cache.isCoolingDown(
            'ipwho.is', '203.0.113.9', t0.add(const Duration(hours: 17))),
        isTrue);
    expect(
        cache.isCoolingDown(
            'ipwho.is', '203.0.113.9', t0.add(const Duration(hours: 19))),
        isFalse);
    // Retry-After honoured, capped at 2h for minute tier.
    cache.recordRateLimit('ipquery.io', '203.0.113.9', t0,
        retryAfter: const Duration(hours: 9));
    expect(
        cache.isCoolingDown(
            'ipquery.io', '203.0.113.9', t0.add(const Duration(hours: 1))),
        isTrue);
    expect(
        cache.isCoolingDown('ipquery.io', '203.0.113.9',
            t0.add(const Duration(hours: 2, minutes: 1))),
        isFalse);
    // Retry-After capped at 24h for the daily-quota source.
    cache.recordRateLimit('ipwho.is', '198.51.100.7', t0,
        retryAfter: const Duration(days: 7));
    expect(
        cache.isCoolingDown(
            'ipwho.is', '198.51.100.7', t0.add(const Duration(hours: 23))),
        isTrue);
    expect(
        cache.isCoolingDown(
            'ipwho.is', '198.51.100.7', t0.add(const Duration(hours: 25))),
        isFalse);
    // Retry-After: 0 floored to 1 minute, no immediate re-hit.
    cache.recordRateLimit('country.is', '203.0.113.9', t0,
        retryAfter: Duration.zero);
    expect(
        cache.isCoolingDown(
            'country.is', '203.0.113.9', t0.add(const Duration(seconds: 30))),
        isTrue);
    expect(
        cache.isCoolingDown(
            'country.is', '203.0.113.9', t0.add(const Duration(seconds: 61))),
        isFalse);

    expect(parseRetryAfterHeader('120', t0), const Duration(minutes: 2));
    expect(parseRetryAfterHeader(null, t0), isNull);
    expect(parseRetryAfterHeader('garbage', t0), isNull);
    final Duration? byDate = parseRetryAfterHeader(
        HttpDate.format(t0.add(const Duration(seconds: 90)).toUtc()), t0);
    expect(byDate, isNotNull);
    expect(byDate!.inSeconds, inInclusiveRange(85, 95));
  });

  test('Retry-After from a 429 response extends the cooldown', () async {
    final ExitGeoCache cache = ExitGeoCache();
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api.ipify.org': () async => ok(ipifyBody),
      'geojs.io': () async => const NetworkHttpResult(
          statusCode: 429, body: '', retryAfter: Duration(hours: 2)),
      'ipquery.io': () async => status(500),
      'freeipapi': () async => status(500),
      'country.is': () async => status(500),
      'ipwho.is': () async => status(500),
      'cloudflare.com': () async => ok('ip=203.0.113.9\nloc=XX\n'),
    });
    await resolveExitDetail(
      get: http.call,
      cache: cache,
      now: () => t0,
      raceDelay: const Duration(milliseconds: 1),
    );
    expect(http.hitsContaining('geojs.io'), 1);
    // +30min: the default 20min cooldown would have expired,
    // the server-provided 2h has not.
    final ExitIpDetail? second = await resolveExitDetail(
      get: http.call,
      cache: cache,
      now: () => t0.add(const Duration(minutes: 30)),
      raceDelay: const Duration(milliseconds: 1),
    );
    expect(http.hitsContaining('geojs.io'), 1);
    expect(
      second!.sourceStatuses
          .where((GeoSourceStatus s) => s.source == 'geojs.io')
          .firstOrNull
          ?.errorKind,
      'cooldown',
    );
  });

  test('baseline 429 cooldown does not cool the exit pool sources', () async {
    final ExitGeoCache cache = ExitGeoCache();
    bool exitPhase = false;
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api6.ipify.org': () async => status(503),
      'api.ipify.org': () async => exitPhase ? ok(ipifyBody) : status(429),
      'geojs.io/v1/ip.json': () async => status(429),
      'geojs.io/v1/ip/geo': () async => ok(geoJsBody),
      'cloudflare.com': () async => ok('ip=198.51.100.7\nloc=JP\n'),
    });
    final DirectBaseline b = await resolveDirectBaseline(
      get: http.call,
      cache: cache,
      now: () => t0,
    );
    expect(b.ip, '198.51.100.7');
    exitPhase = true;
    final ExitIpDetail? d = await resolveExitDetail(
      get: http.call,
      cache: cache,
      now: () => t0.add(const Duration(minutes: 1)),
      raceDelay: const Duration(milliseconds: 1),
    );
    expect(d?.source, 'geojs.io',
        reason: 'baseline bucket cooldown must not skip exit geojs');
    expect(d?.city, 'Tokyo');
  });

  test('baseline cached 5 minutes, single-flight merged', () async {
    final ExitGeoCache cache = ExitGeoCache();
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api6.ipify.org': () async => status(503),
      'api.ipify.org': () async => ok('{"ip":"198.51.100.7"}'),
    });
    final DirectBaseline first = await resolveDirectBaseline(
        get: http.call, cache: cache, now: () => t0);
    expect(first.ip, '198.51.100.7');
    final DirectBaseline second = await resolveDirectBaseline(
        get: http.call,
        cache: cache,
        now: () => t0.add(const Duration(minutes: 4)));
    expect(second.ip, '198.51.100.7');
    expect(http.hitsContaining('api.ipify.org'), 1,
        reason: 'baseline reused within 5 minutes');
    await resolveDirectBaseline(
        get: http.call,
        cache: cache,
        now: () => t0.add(const Duration(minutes: 6)));
    expect(http.hitsContaining('api.ipify.org'), 2,
        reason: 'baseline re-measured after 5 minutes');

    // Concurrent baseline calls merge into one round.
    final Completer<NetworkHttpResult> ipifyGate =
        Completer<NetworkHttpResult>();
    final FakeHttp slow =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api6.ipify.org': () async => status(503),
      'api.ipify.org': () => ipifyGate.future,
    });
    final ExitGeoCache slowCache = ExitGeoCache();
    final Future<DirectBaseline> a =
        resolveDirectBaseline(get: slow.call, cache: slowCache, now: () => t0);
    final Future<DirectBaseline> b =
        resolveDirectBaseline(get: slow.call, cache: slowCache, now: () => t0);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(slow.hitsContaining('api.ipify.org'), 1);
    ipifyGate.complete(ok('{"ip":"198.51.100.7"}'));
    final List<DirectBaseline> both =
        await Future.wait(<Future<DirectBaseline>>[a, b]);
    expect(both[0].ip, '198.51.100.7');
    expect(both[1].ip, '198.51.100.7');
  });

  test('clearAll wipes entries, cooldowns and the disk file', () async {
    final Directory dir =
        await Directory.systemTemp.createTemp('skylane_geo_cache_clear');
    addTearDown(() => dir.delete(recursive: true));
    final File file = File('${dir.path}/exit_geo_cache.json');
    final ExitGeoCache cache = ExitGeoCache(file: file);
    cache.store(
      ExitIpDetail(
          ip: '203.0.113.9',
          country: 'Japan',
          city: 'Tokyo',
          source: 'geojs.io',
          geoFetchedAt: t0),
      t0,
    );
    cache.recordRateLimit('ipwho.is', '203.0.113.9', t0);
    await cache.flush();
    expect(await file.exists(), isTrue);

    await cache.clearAll();
    expect(cache.length, 0);
    expect(cache.lookup('203.0.113.9', t0), isNull);
    expect(cache.isCoolingDown('ipwho.is', '203.0.113.9', t0), isFalse);
    expect(await file.exists(), isFalse,
        reason: 'persisted cache file deleted, not just memory');
    expect(await File('${file.path}.tmp').exists(), isFalse);

    final ExitGeoCache reloaded = ExitGeoCache(file: file);
    await reloaded.load(t0);
    expect(reloaded.length, 0);
    // And the cache still works afterwards.
    cache.store(
      ExitIpDetail(
          ip: '203.0.113.9',
          country: 'Japan',
          city: 'Tokyo',
          source: 'geojs.io',
          geoFetchedAt: t0),
      t0,
    );
    await cache.flush();
    expect(await file.exists(), isTrue);
    expect(cache.lookup('203.0.113.9', t0)?.city, 'Tokyo');
  });
}
