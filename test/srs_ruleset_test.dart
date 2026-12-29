import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/match_simulator.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/ruleset_match.dart';
import 'package:skylane/core/srs_ruleset.dart';
import 'temp_dir_cleanup.dart';

// ---------------------------------------------------------------------------
// Minimal .srs writer mirroring the kernel format, so fixtures are
// real binary rule-sets (succinct-trie domain matcher included),
// not mocks of the parser.
// ---------------------------------------------------------------------------

List<int> _uvarint(int value) {
  final List<int> out = <int>[];
  int v = value;
  while (v >= 0x80) {
    out.add((v & 0x7f) | 0x80);
    v >>= 7;
  }
  out.add(v);
  return out;
}

List<int> _reversed(String domain) {
  final List<List<int>> runes = <List<int>>[
    for (final int r in domain.runes) utf8.encode(String.fromCharCode(r)),
  ];
  return <int>[for (final List<int> r in runes.reversed) ...r];
}

/// Succinct set bytes for sorted reversed keys (kernel layout:
/// version byte, leaves, label bitmap, labels).
List<int> _succinctSet(List<List<int>> keys) {
  final List<List<int>> sorted = List<List<int>>.of(keys)
    ..sort((List<int> a, List<int> b) {
      for (int i = 0; i < a.length && i < b.length; i++) {
        if (a[i] != b[i]) return a[i] - b[i];
      }
      return a.length - b.length;
    });
  final List<int> leaves = <int>[];
  final List<int> labelBitmap = <int>[];
  final List<int> labels = <int>[];
  void setBit(List<int> bitmap, int index) {
    while (index >> 6 >= bitmap.length) {
      bitmap.add(0);
    }
    bitmap[index >> 6] |= 1 << (index & 63);
  }

  int labelIndex = 0;
  final List<(int, int, int)> queue = <(int, int, int)>[
    (0, sorted.length, 0),
  ];
  for (int i = 0; i < queue.length; i++) {
    var (int start, int end, int col) = queue[i];
    if (col == sorted[start].length) {
      start++;
      setBit(leaves, i);
    }
    int j = start;
    while (j < end) {
      final int from = j;
      while (j < end && sorted[j][col] == sorted[from][col]) {
        j++;
      }
      queue.add((from, j, col + 1));
      labels.add(sorted[from][col]);
      labelIndex++; // 0 bit
    }
    setBit(labelBitmap, labelIndex);
    labelIndex++;
  }
  List<int> uint64Slice(List<int> words) => <int>[
        ..._uvarint(words.length),
        for (final int w in words)
          for (int shift = 56; shift >= 0; shift -= 8) (w >> shift) & 0xff,
      ];
  return <int>[
    0, // matcher version
    ...uint64Slice(leaves),
    ...uint64Slice(labelBitmap),
    ..._uvarint(labels.length),
    ...labels,
  ];
}

/// Domain matcher item payload: exact domains + suffixes
/// (suffix = root-label entry, kernel non-legacy form).
List<int> _domainMatcher({
  List<String> domains = const <String>[],
  List<String> suffixes = const <String>[],
}) {
  return _succinctSet(<List<int>>[
    for (final String d in domains) _reversed(d),
    for (final String s in suffixes) _reversed('\n$s'),
  ]);
}

List<int> _stringSlice(List<String> values) => <int>[
      ..._uvarint(values.length),
      for (final String v in values) ...<int>[
        ..._uvarint(utf8.encode(v).length),
        ...utf8.encode(v),
      ],
    ];

List<int> _ipSet(List<(List<int>, List<int>)> ranges) => <int>[
      1, // ip set version
      for (int shift = 56; shift >= 0; shift -= 8)
        (ranges.length >> shift) & 0xff,
      for (final (List<int> from, List<int> to) in ranges) ...<int>[
        ..._uvarint(from.length),
        ...from,
        ..._uvarint(to.length),
        ...to,
      ],
    ];

/// One default rule from raw item bytes, plus invert flag.
List<int> _defaultRule(List<List<int>> items, {bool invert = false}) => <int>[
      0,
      for (final List<int> item in items) ...item,
      0xff,
      invert ? 1 : 0,
    ];

List<int> _srs(List<List<int>> rules, {int version = 1}) {
  final List<int> plain = <int>[
    ..._uvarint(rules.length),
    for (final List<int> rule in rules) ...rule,
  ];
  return <int>[0x53, 0x52, 0x53, version, ...ZLibEncoder().convert(plain)];
}

List<int> _geositeCn() => _srs(<List<int>>[
      _defaultRule(<List<int>>[
        <int>[
          2,
          ..._domainMatcher(suffixes: <String>['bilibili.com', 'qq.com']),
        ],
      ]),
    ]);

List<int> _adsAll() => _srs(<List<int>>[
      _defaultRule(<List<int>>[
        <int>[
          2,
          ..._domainMatcher(suffixes: <String>['doubleclick.net']),
        ],
        <int>[
          3,
          ..._stringSlice(<String>['adservice'])
        ],
      ]),
    ]);

List<int> _geoipCn() => _srs(<List<int>>[
      _defaultRule(<List<int>>[
        <int>[
          6,
          ..._ipSet(<(List<int>, List<int>)>[
            (<int>[1, 2, 3, 0], <int>[1, 2, 3, 255]),
            (
              <int>[0x24, 0x09, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
              <int>[
                0x24, 0x09, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, //
                0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
              ],
            ),
          ]),
        ],
      ]),
    ]);

void main() {
  group('SrsRuleSet.parse + evaluate', () {
    test('geosite suffix hits subdomains, misses foreign domains', () {
      final SrsRuleSet set = SrsRuleSet.parse(_geositeCn());
      expect(set.evaluate(domain: 'www.bilibili.com').$1, SrsVerdict.hit);
      expect(set.evaluate(domain: 'bilibili.com').$1, SrsVerdict.hit);
      expect(set.evaluate(domain: 'chat.openai.com').$1, SrsVerdict.miss);
      // Suffix boundary: not a subdomain of bilibili.com.
      expect(set.evaluate(domain: 'notbilibili.com').$1, SrsVerdict.miss);
      expect(set.evaluate(domain: 'bilibili.com.evil.com').$1, SrsVerdict.miss);
    });

    test('legacy suffix form (exact + prefix entry) hits subdomains', () {
      // Real SagerNet geosite sets use the legacy encoding: an
      // exact entry plus a '\r.<suffix>' prefix entry per suffix.
      final SrsRuleSet set = SrsRuleSet.parse(_srs(<List<int>>[
        _defaultRule(<List<int>>[
          <int>[
            2,
            ..._succinctSet(<List<int>>[
              _reversed('openai.com'),
              _reversed('\r.openai.com'),
            ]),
            4,
            ..._stringSlice(<String>[r'^chatgpt-.*']),
          ],
        ]),
      ]));
      expect(set.evaluate(domain: 'chat.openai.com').$1, SrsVerdict.hit);
      expect(set.evaluate(domain: 'openai.com').$1, SrsVerdict.hit);
      expect(set.evaluate(domain: 'notopenai.com').$1, SrsVerdict.miss);
      expect(set.evaluate(domain: 'www.bilibili.com').$1, SrsVerdict.miss);
    });

    test('exact domain does not match subdomains', () {
      final SrsRuleSet set = SrsRuleSet.parse(_srs(<List<int>>[
        _defaultRule(<List<int>>[
          <int>[
            2,
            ..._domainMatcher(domains: <String>['example.com'])
          ],
        ]),
      ]));
      expect(set.evaluate(domain: 'example.com').$1, SrsVerdict.hit);
      expect(set.evaluate(domain: 'www.example.com').$1, SrsVerdict.miss);
    });

    test('ads set: matcher/keyword are one OR domain group', () {
      // Kernel semantics: domain matcher, keyword and regex in one
      // rule are a single OR group (real geosite sets carry
      // matcher + regex together). Either matching hits.
      final SrsRuleSet both = SrsRuleSet.parse(_adsAll());
      expect(both.evaluate(domain: 'ads.doubleclick.net').$1, SrsVerdict.hit);
      expect(both.evaluate(domain: 'adservice.example.com').$1, SrsVerdict.hit);
      expect(both.evaluate(domain: 'www.bilibili.com').$1, SrsVerdict.miss);
      final SrsRuleSet either = SrsRuleSet.parse(_srs(<List<int>>[
        _defaultRule(<List<int>>[
          <int>[
            2,
            ..._domainMatcher(suffixes: <String>['doubleclick.net']),
          ],
        ]),
        _defaultRule(<List<int>>[
          <int>[
            3,
            ..._stringSlice(<String>['adservice'])
          ],
        ]),
      ]));
      expect(either.evaluate(domain: 'ads.doubleclick.net').$1, SrsVerdict.hit);
      expect(
          either.evaluate(domain: 'adservice.example.com').$1, SrsVerdict.hit);
      expect(either.evaluate(domain: 'www.bilibili.com').$1, SrsVerdict.miss);
    });

    test('geoip ranges hit/miss by IP, unknown for bare domain', () {
      final SrsRuleSet set = SrsRuleSet.parse(_geoipCn());
      expect(set.evaluate(ip: '1.2.3.4').$1, SrsVerdict.hit);
      expect(set.evaluate(ip: '8.8.8.8').$1, SrsVerdict.miss);
      expect(set.evaluate(ip: '2409:8c20::1').$1, SrsVerdict.hit);
      expect(set.evaluate(domain: 'chat.openai.com').$1, SrsVerdict.unknown);
    });

    test('logical or + invert', () {
      final List<int> logical = <int>[
        1, // logical
        1, // or
        ..._uvarint(2),
        ..._defaultRule(<List<int>>[
          <int>[
            3,
            ..._stringSlice(<String>['openai'])
          ],
        ]),
        ..._defaultRule(<List<int>>[
          <int>[
            4,
            ..._stringSlice(<String>[r'^api\..*\.com$'])
          ],
        ]),
        0, // invert
      ];
      final SrsRuleSet set = SrsRuleSet.parse(_srs(<List<int>>[logical]));
      expect(set.evaluate(domain: 'chat.openai.com').$1, SrsVerdict.hit);
      expect(set.evaluate(domain: 'api.example.com').$1, SrsVerdict.hit);
      expect(set.evaluate(domain: 'www.bilibili.com').$1, SrsVerdict.miss);

      final SrsRuleSet inverted = SrsRuleSet.parse(_srs(<List<int>>[
        _defaultRule(
          <List<int>>[
            <int>[
              3,
              ..._stringSlice(<String>['openai'])
            ],
          ],
          invert: true,
        ),
      ]));
      expect(inverted.evaluate(domain: 'chat.openai.com').$1, SrsVerdict.miss);
      expect(inverted.evaluate(domain: 'www.bilibili.com').$1, SrsVerdict.hit);
    });

    test('adguard matcher suffix rule', () {
      // ||ads.example.com^ => root label + domain, reversed.
      final SrsRuleSet set = SrsRuleSet.parse(_srs(<List<int>>[
        _defaultRule(<List<int>>[
          <int>[
            16,
            ..._succinctSet(<List<int>>[_reversed('\nads.example.com')]),
          ],
        ]),
      ], version: 2));
      expect(set.evaluate(domain: 'ads.example.com').$1, SrsVerdict.hit);
      expect(set.evaluate(domain: 'x.ads.example.com').$1, SrsVerdict.hit);
      expect(set.evaluate(domain: 'example.com').$1, SrsVerdict.miss);
    });

    test('undecidable fields stay unknown, corrupt input throws', () {
      final SrsRuleSet portOnly = SrsRuleSet.parse(_srs(<List<int>>[
        _defaultRule(<List<int>>[
          <int>[9, ..._uvarint(1), 0x03, 0xbb], // port 443
        ]),
      ]));
      expect(
          portOnly.evaluate(domain: 'chat.openai.com').$1, SrsVerdict.unknown);

      expect(() => SrsRuleSet.parse(<int>[1, 2, 3]), throwsFormatException);
      expect(
        () => SrsRuleSet.parse(<int>[
          0x53,
          0x52,
          0x53,
          99,
          ...ZLibEncoder().convert(<int>[0])
        ]),
        throwsFormatException,
      );
      final List<int> truncated = _geositeCn().sublist(0, 12);
      expect(() => SrsRuleSet.parse(truncated), throwsFormatException);
    });
  });

  group('cached .srs through matchTargetInCachedRuleset', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('skylane-srs-test');
    });
    tearDown(() async {
      await dir.deleteTemp();
    });

    Future<RuleSetRef> writeSet(String tag, List<int> bytes) async {
      final File file = File('${dir.path}/$tag.srs');
      await file.writeAsBytes(bytes);
      return RuleSetRef(tag: tag, path: file.path, format: 'binary');
    }

    test('binary cache decides definitely (screenshot scenario)', () async {
      final RuleSetRef cn = await writeSet('geosite-cn', _geositeCn());
      final RuleSetRef ads =
          await writeSet('geosite-category-ads-all', _adsAll());
      final RuleSetRef geoip = await writeSet('geoip-cn', _geoipCn());

      // chat.openai.com: definite miss on both geosite sets
      // (previously "二进制无法解析" unknown on all three).
      expect(
        (await matchTargetInCachedRuleset(cn, domain: 'chat.openai.com'))
            .verdict,
        RulesetVerdict.miss,
      );
      expect(
        (await matchTargetInCachedRuleset(ads, domain: 'chat.openai.com'))
            .verdict,
        RulesetVerdict.miss,
      );
      // www.bilibili.com hits geosite-cn; ads host hits ads set
      // only via its keyword rule shape — here matcher+keyword AND,
      // so use the set-level verdicts as parsed.
      expect(
        (await matchTargetInCachedRuleset(cn, domain: 'www.bilibili.com'))
            .verdict,
        RulesetVerdict.hit,
      );
      expect(
        (await matchTargetInCachedRuleset(geoip, ip: '1.2.3.4')).verdict,
        RulesetVerdict.hit,
      );
      // Bare domain against geoip stays honestly unknown.
      expect(
        (await matchTargetInCachedRuleset(geoip, domain: 'chat.openai.com'))
            .verdict,
        RulesetVerdict.unknown,
      );
    });

    test('simulator: bilibili hits CN direct, openai falls to final', () async {
      final RuleSetRef cn = await writeSet('geosite-cn', _geositeCn());
      final RoutingProfile profile = RoutingProfile(
        id: 'test',
        name: 'test',
        pools: <ExitPool>[
          ExitPool(
            id: 'pool-1',
            name: '代理池',
            nodeIds: const <String>['n1'],
            selectorType: SelectorType.manual,
            selectedNodeId: 'n1',
          ),
        ],
        ruleSets: <RuleSetRef>[cn],
        policies: <FlowPolicy>[
          FlowPolicy(
            id: 'policy-cn',
            name: '国内直连',
            flowClass: FlowClass(
              id: 'class-cn',
              name: '国内',
              ruleSetTags: const <String>['geosite-cn'],
            ),
            action: const FlowAction.direct(),
          ),
          FlowPolicy(
            id: 'policy-final',
            name: '兜底',
            flowClass: FlowClass(id: 'class-final', name: '全部'),
            poolId: 'pool-1',
          ),
        ],
        finalPoolId: 'pool-1',
      );
      final Map<String, dynamic> config = compileConfig(
        profile,
        <ProxyNode>[
          ProxyNode(
            id: 'n1',
            name: '节点一',
            protocol: ProxyProtocol.vless,
            server: 'example.com',
            port: 443,
            uuid: '00000000-0000-4000-8000-000000000001',
          ),
        ],
      );

      final SimOutcome bili = await simulateCompiledConfig(
        config,
        profile,
        const SimInput(domain: 'www.bilibili.com'),
      );
      expect(bili.hit, isNotNull);
      expect(bili.outboundTag, 'direct');
      expect(bili.binaryRulesets, isEmpty);

      final SimOutcome openai = await simulateCompiledConfig(
        config,
        profile,
        const SimInput(domain: 'chat.openai.com'),
      );
      // geosite-cn definitely missed, so no rule-set blocks the
      // verdict; only the private-IP rule (needs resolved IP)
      // may keep it a candidate.
      expect(openai.binaryRulesets, isEmpty);
      expect(
        openai.steps
            .where((SimRuleStep s) => s.rule['rule_set'] != null)
            .every((SimRuleStep s) => s.verdict == RulesetVerdict.miss),
        isTrue,
      );
    });
  });
}
