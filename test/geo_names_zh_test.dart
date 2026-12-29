import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/data/geo_names_zh.dart';
import 'package:skylane/data/net_diagnostics.dart';
import 'package:skylane/data/network_info.dart';

void main() {
  group('country code mapping', () {
    test('covers every ISO alpha-2 code, English and Chinese agree', () {
      expect(geoCountryNamesZh.length, 249);
      expect(geoCountryNamesEn.length, 249);
      expect(geoCountryNamesZh.keys.toSet(), geoCountryNamesEn.keys.toSet());
      for (final String code in geoCountryNamesZh.keys) {
        expect(geoCountryChineseName(code), isNotEmpty, reason: code);
        expect(geoCountryEnglishName(code), isNotEmpty, reason: code);
        // English name reverse-looks-up to its own code (old
        // cache entries carry only the English name).
        expect(geoCountryCodeForName(geoCountryNamesEn[code]), code,
            reason: code);
      }
    });

    test('common and obscure codes', () {
      expect(geoCountryChineseName('JP'), '日本');
      expect(geoCountryChineseName('hk'), '香港');
      expect(geoCountryChineseName('TW'), '台湾');
      expect(geoCountryChineseName('US'), '美国');
      expect(geoCountryChineseName('GB'), '英国');
      expect(geoCountryChineseName('UK'), '英国');
      expect(geoCountryChineseName('BV'), '布韦岛');
      expect(geoCountryChineseName('HM'), '赫德岛和麦克唐纳群岛');
      expect(geoCountryChineseName('SJ'), '斯瓦尔巴和扬马延');
      expect(geoCountryChineseName('TF'), '法属南部领地');
      expect(geoCountryChineseName('UM'), '美国本土外小岛屿');
      expect(geoCountryChineseName('AQ'), '南极洲');
      expect(geoCountryChineseName('SZ'), '埃斯瓦蒂尼');
      expect(geoCountryChineseName('ZZ'), isNull);
      expect(geoCountryChineseName('XX'), isNull);
      expect(geoCountryChineseName('T1'), isNull);
      expect(geoCountryChineseName(null), isNull);
      expect(geoCountryChineseName('Japan'), isNull);
    });

    test('English name / alias reverse lookup', () {
      expect(geoCountryCodeForName('Japan'), 'JP');
      expect(geoCountryCodeForName('United States of America'), 'US');
      expect(geoCountryCodeForName('Korea, Republic of'), 'KR');
      expect(geoCountryCodeForName('Russian Federation'), 'RU');
      expect(geoCountryCodeForName('Viet Nam'), 'VN');
      expect(geoCountryCodeForName('Czech Republic'), 'CZ');
      expect(geoCountryCodeForName('Hong Kong SAR China'), 'HK');
      expect(geoCountryCodeForName('JP'), 'JP');
      expect(geoCountryCodeForName('Atlantis'), isNull);
      expect(geoCountryCodeForName(''), isNull);
      expect(geoCountryCodeForName(null), isNull);
    });
  });

  group('place mapping', () {
    test('required node cities', () {
      const Map<String, String> expected = <String, String>{
        'Osaka': '大阪',
        'Tokyo': '东京',
        'Los Angeles': '洛杉矶',
        'Hong Kong': '香港',
        'Taipei': '台北',
        'Seoul': '首尔',
        'Frankfurt': '法兰克福',
        'London': '伦敦',
        'San Jose': '圣何塞',
        'Seattle': '西雅图',
        'New York': '纽约',
        'Chicago': '芝加哥',
        'Dallas': '达拉斯',
        'Sydney': '悉尼',
        'Mumbai': '孟买',
        'Bangkok': '曼谷',
        'Kuala Lumpur': '吉隆坡',
        'Jakarta': '雅加达',
        'Ho Chi Minh City': '胡志明市',
        'Manila': '马尼拉',
        'Amsterdam': '阿姆斯特丹',
        'Paris': '巴黎',
        'Zurich': '苏黎世',
        'Stockholm': '斯德哥尔摩',
        'Toronto': '多伦多',
        'Vancouver': '温哥华',
        'Sao Paulo': '圣保罗',
        'Singapore': '新加坡',
      };
      expected.forEach((String en, String zh) {
        expect(geoPlaceDisplay(en, chinese: true), zh, reason: en);
      });
    });

    test('diacritics, suffixes and provinces/states', () {
      expect(geoPlaceDisplay('Zürich', chinese: true), '苏黎世');
      expect(geoPlaceDisplay('Ōsaka', chinese: true), '大阪');
      expect(geoPlaceDisplay('São Paulo', chinese: true), '圣保罗');
      expect(geoPlaceDisplay('Osaka Prefecture', chinese: true), '大阪');
      expect(geoPlaceDisplay('Guangdong Province', chinese: true), '广东');
      expect(geoPlaceDisplay('California', chinese: true), '加利福尼亚州');
      expect(geoPlaceDisplay('North Holland', chinese: true), '北荷兰');
      expect(geoPlaceDisplay('Hesse', chinese: true), '黑森');
      expect(geoPlaceDisplay('Ontario', chinese: true), '安大略省');
      expect(geoPlaceDisplay('Kochi', countryCode: 'IN', chinese: true), '科钦');
      expect(geoPlaceDisplay('Kochi', countryCode: 'JP', chinese: true), '高知');
      expect(
          geoPlaceDisplay('Georgia', countryCode: 'US', chinese: true), '佐治亚州');
    });

    test('unlisted places keep provider text, English keeps all', () {
      expect(geoPlaceDisplay('Zxqvville', chinese: true), 'Zxqvville');
      expect(geoPlaceDisplay('Osaka', chinese: false), 'Osaka');
      expect(geoPlaceDisplay('Zürich', chinese: false), 'Zürich');
      expect(geoPlaceDisplay('', chinese: true), isNull);
      expect(geoPlaceDisplay(null, chinese: true), isNull);
    });
  });

  group('location label', () {
    test('Chinese UI: code + city, ISP-style raw parts untouched', () {
      expect(
        geoLocationLabel(
          country: 'Japan',
          countryCode: 'JP',
          region: 'Osaka',
          city: 'Osaka',
          chinese: true,
        ),
        '日本 · 大阪',
      );
      expect(
        geoLocationLabel(
          country: 'United States',
          countryCode: 'US',
          region: 'California',
          city: 'Los Angeles',
          chinese: true,
        ),
        '美国 · 加利福尼亚州 · 洛杉矶',
      );
      // City-state repeating itself collapses to one part.
      expect(
        geoLocationLabel(
          country: 'Singapore',
          countryCode: 'SG',
          region: 'Singapore',
          city: 'Singapore',
          chinese: true,
        ),
        '新加坡',
      );
    });

    test('old cache (English name, no code) still shows Chinese', () {
      expect(
        geoLocationLabel(country: 'Japan', city: 'Osaka', chinese: true),
        '日本 · 大阪',
      );
      expect(
        geoLocationLabel(
            country: 'Netherlands', city: 'Amsterdam', chinese: true),
        '荷兰 · 阿姆斯特丹',
      );
      // Unknown country name falls back to the original text.
      expect(
        geoLocationLabel(country: 'Atlantis', city: 'Osaka', chinese: true),
        'Atlantis · 大阪',
      );
    });

    test('code-only sources and unknown codes', () {
      expect(geoLocationLabel(country: 'HK', chinese: true), '香港');
      expect(geoLocationLabel(country: 'HK', chinese: false), 'Hong Kong');
      expect(geoLocationLabel(country: 'ZZ', chinese: true), 'ZZ');
      expect(geoLocationLabel(country: 'ZZ', chinese: false), 'ZZ');
      expect(geoLocationLabel(countryCode: 'JP', chinese: true), '日本');
      expect(geoLocationLabel(countryCode: 'JP', chinese: false), 'Japan');
      expect(geoLocationLabel(chinese: true), '未知地区');
      expect(
        geoLocationLabel(chinese: false, unknownLabel: 'Unknown region'),
        'Unknown region',
      );
    });

    test('English UI keeps provider text exactly', () {
      expect(
        geoLocationLabel(
          country: 'Japan',
          countryCode: 'JP',
          region: 'Osaka',
          city: 'Osaka',
          chinese: false,
        ),
        'Japan · Osaka',
      );
      expect(
        geoLocationLabel(
          country: 'Germany',
          countryCode: 'DE',
          region: 'Hesse',
          city: 'Frankfurt am Main',
          chinese: false,
        ),
        'Germany · Hesse · Frankfurt am Main',
      );
    });
  });

  group('EDNS free-form label', () {
    test('Chinese maps each part, English and unmapped keep raw', () {
      expect(geoFreeformLabel('Tokyo, Japan', chinese: true), '东京 · 日本');
      expect(
          geoFreeformLabel('Frankfurt, Germany', chinese: true), '法兰克福 · 德国');
      expect(geoFreeformLabel('Shanghai, China', chinese: true), '上海 · 中国');
      expect(geoFreeformLabel('Tokyo, Japan', chinese: false), 'Tokyo, Japan');
      expect(geoFreeformLabel('Zxqvville, Atlantis', chinese: true),
          'Zxqvville, Atlantis');
      expect(geoFreeformLabel('', chinese: true), '');
      expect(geoFreeformLabel(null, chinese: true), '');
    });

    test('leak verdict detail uses the same mapping, verdict unchanged', () {
      List<LeakItem> items(bool chinese) => leakVerdicts(
            connected: true,
            directIp: '198.51.100.7',
            proxyIp: '203.0.113.9',
            directDns: '192.168.1.1',
            proxyDns: '8.8.8.8',
            directDnsGeo: 'Shanghai, China',
            proxyDnsGeo: 'Tokyo, Japan',
            directV6: null,
            proxyV6: '2001:db8::9',
            webrtcProtection: true,
            chinese: chinese,
          );
      final String zh = items(true).map((LeakItem i) => i.detail).join('\n');
      expect(zh, contains('东京 · 日本'));
      expect(zh, contains('上海 · 中国'));
      final String en = items(false).map((LeakItem i) => i.detail).join('\n');
      expect(en, contains('Tokyo, Japan'));
      expect(en, contains('Shanghai, China'));
      expect(items(true).map((LeakItem i) => i.verdict),
          items(false).map((LeakItem i) => i.verdict));
    });
  });

  group('ExitIpDetail display + parsers keep the code', () {
    test('every parser retains countryCode alongside raw country', () {
      expect(
          parseGeoJs('{"ip":"203.0.113.9","country":"Japan",'
                  '"country_code":"JP","region":"Osaka","city":"Osaka"}')
              ?.countryCode,
          'JP');
      expect(
          parseIpQuery('{"ip":"203.0.113.9","location":{"country":"Japan",'
                  '"country_code":"JP","state":"Osaka","city":"Osaka"}}')
              ?.countryCode,
          'JP');
      expect(
          parseFreeIpApi('{"ipAddress":"203.0.113.9","countryName":"Japan",'
                  '"countryCode":"JP","regionName":"Osaka","cityName":"Osaka"}')
              ?.countryCode,
          'JP');
      expect(
          parseIpWho('{"success":true,"ip":"203.0.113.9","country":"Japan",'
                  '"country_code":"JP","region":"Osaka","city":"Osaka"}')
              ?.countryCode,
          'JP');
      expect(
          parseCountryIs('{"ip":"203.0.113.9","country":"JP",'
                  '"city":"Osaka","subdivision":"Osaka"}')
              ?.countryCode,
          'JP');
      expect(
          parseCloudflareTrace('ip=203.0.113.9\nloc=JP\n')?.countryCode, 'JP');
      expect(
          parseIpInfo('{"ip":"203.0.113.9","country":"DE",'
                  '"region":"Hesse","city":"Frankfurt"}')
              ?.countryCode,
          'DE');
    });

    test('IPv6 detail shows Chinese region, English stays English', () {
      const ExitIpDetail v6 = ExitIpDetail(
        ip: '2001:db8::9',
        country: 'Netherlands',
        countryCode: 'NL',
        region: 'North Holland',
        city: 'Amsterdam',
        isp: 'Example Telecom',
        asn: 'AS64500',
      );
      expect(v6.locationLabelFor(chinese: true), '荷兰 · 北荷兰 · 阿姆斯特丹');
      expect(v6.locationLabelFor(chinese: false),
          'Netherlands · North Holland · Amsterdam');
      expect(v6.locationLabel, 'Netherlands · North Holland · Amsterdam');
      // ISP / ASN are never translated by the location label.
      expect(v6.isp, 'Example Telecom');
    });

    test('old cache file without countryCode displays Chinese', () async {
      final Directory dir =
          await Directory.systemTemp.createTemp('skylane_geo_old_cache');
      addTearDown(() => dir.delete(recursive: true));
      final File file = File('${dir.path}/exit_geo_cache.json');
      final DateTime t0 = DateTime(2026, 12, 30, 1);
      await file.writeAsString(
          '{"version":1,"entries":[{"ip":"203.0.113.9","country":"Japan",'
          '"region":"Osaka","city":"Osaka","isp":"Example","asn":"AS64500",'
          '"timezone":"Asia/Tokyo","source":"geojs.io",'
          '"geoFetchedAt":"${t0.toIso8601String()}"}],"cooldowns":[]}');
      final ExitGeoCache cache = ExitGeoCache(file: file);
      await cache.load(t0);
      final ExitIpDetail? hit = cache.lookup('203.0.113.9', t0);
      expect(hit?.countryCode, isNull);
      expect(hit?.country, 'Japan');
      expect(hit?.locationLabelFor(chinese: true), '日本 · 大阪');
      expect(hit?.locationLabelFor(chinese: false), 'Japan · Osaka');
    });

    test('new cache round-trips raw fields + code, no Chinese stored',
        () async {
      final Directory dir =
          await Directory.systemTemp.createTemp('skylane_geo_new_cache');
      addTearDown(() => dir.delete(recursive: true));
      final File file = File('${dir.path}/exit_geo_cache.json');
      final DateTime t0 = DateTime(2026, 12, 30, 1);
      final ExitGeoCache cache = ExitGeoCache(file: file);
      cache.store(
        ExitIpDetail(
          ip: '2001:db8::9',
          country: 'Japan',
          countryCode: 'JP',
          region: 'Osaka',
          city: 'Osaka',
          isp: 'Example',
          asn: 'AS64500',
          source: 'geojs.io',
          geoFetchedAt: t0,
        ),
        t0,
      );
      await cache.flush();
      final String stored = await file.readAsString();
      expect(stored, contains('"countryCode":"JP"'));
      expect(stored, contains('"country":"Japan"'));
      expect(stored, isNot(contains('日本')));
      expect(stored, isNot(contains('大阪')));
      final ExitGeoCache reloaded = ExitGeoCache(file: file);
      await reloaded.load(t0);
      final ExitIpDetail? hit = reloaded.lookup('2001:db8::9', t0);
      expect(hit?.countryCode, 'JP');
      expect(hit?.locationLabelFor(chinese: true), '日本 · 大阪');
      expect(hit?.locationLabelFor(chinese: false), 'Japan · Osaka');
    });
  });
}
