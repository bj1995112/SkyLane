/// Binary `.srs` rule-set parser + evaluator, for the match
/// simulator （匹配模拟）.
///
/// Why this exists: every bundled / downloaded preset set is a
/// binary `.srs` (that is what the kernel consumes), so a simulator
/// that only understands source JSON can decide almost nothing —
/// geosite-cn, category-ads-all, geoip-cn all came back "unknown"
/// and every simulation fell through to `route.final` as a mere
/// candidate. Parsing the binary format locally makes the verdict
/// definite and offline: no extra source-JSON download, no second
/// cache to keep in sync, and custom `.srs` sets work too.
///
/// Format (sing-box `common/srs`, versions 1–4):
/// `SRS` magic + 1 version byte + zlib stream of
/// `[uvarint rule_count][rule...]`. A rule is a type byte
/// (0 = default, 1 = logical). A default rule is typed items
/// terminated by `0xFF` + an invert byte; a logical rule is
/// mode (0 = and, 1 = or) + uvarint count + child rules + invert.
///
/// Domain items carry a succinct-trie matcher (reversed-domain
/// keys; `\r` prefix label = suffix match, `\n` root label =
/// suffix-or-exact), IP items carry from/to address ranges, and
/// AdGuard items carry the same trie with `*`/`\b` labels. All
/// three are evaluated here with the kernel's matching semantics.
///
/// Evaluation is three-valued like the source-JSON path: fields
/// the simulator input cannot supply (port, process, Wi-Fi,
/// source IP, query type…) yield [SrsVerdict.unknown], never a
/// guessed miss. Malformed input throws [FormatException]; the
/// caller reports unknown with the reason.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Three-valued outcome, mirroring `RulesetVerdict` in
/// ruleset_match.dart (kept separate to avoid an import cycle).
enum SrsVerdict {
  hit,
  miss,
  unknown;

  SrsVerdict or(SrsVerdict other) {
    if (this == SrsVerdict.hit || other == SrsVerdict.hit) {
      return SrsVerdict.hit;
    }
    if (this == SrsVerdict.miss && other == SrsVerdict.miss) {
      return SrsVerdict.miss;
    }
    return SrsVerdict.unknown;
  }

  SrsVerdict and(SrsVerdict other) {
    if (this == SrsVerdict.miss || other == SrsVerdict.miss) {
      return SrsVerdict.miss;
    }
    if (this == SrsVerdict.hit && other == SrsVerdict.hit) {
      return SrsVerdict.hit;
    }
    return SrsVerdict.unknown;
  }

  SrsVerdict get inverted => switch (this) {
        SrsVerdict.hit => SrsVerdict.miss,
        SrsVerdict.miss => SrsVerdict.hit,
        SrsVerdict.unknown => SrsVerdict.unknown,
      };
}

/// One parsed `.srs` rule-set, ready to evaluate repeatedly.
/// Parsing decompresses and validates the whole structure once;
/// keep the instance around (ruleset_match caches by file stamp).
class SrsRuleSet {
  SrsRuleSet._(this.version, this._rules);

  final int version;
  final List<_SrsRule> _rules;

  int get ruleCount => _rules.length;

  /// Parses [bytes] as a binary rule-set. Throws [FormatException]
  /// on bad magic, unsupported version, truncation, or structural
  /// corruption.
  factory SrsRuleSet.parse(List<int> bytes) {
    if (bytes.length < 5 ||
        bytes[0] != 0x53 || // S
        bytes[1] != 0x52 || // R
        bytes[2] != 0x53) {
      // S
      throw const FormatException('不是有效的 .srs 规则集（魔数不符）');
    }
    final int version = bytes[3];
    if (version < 1 || version > 4) {
      throw FormatException('不支持的 .srs 版本：$version');
    }
    final List<int> plain;
    try {
      plain = ZLibDecoder().convert(bytes.sublist(4));
    } catch (_) {
      throw const FormatException('.srs 内容解压失败，缓存可能已损坏');
    }
    if (plain.length > 256 * 1024 * 1024) {
      throw const FormatException('.srs 解压后体积异常');
    }
    final _Reader reader = _Reader(plain);
    final int count = reader.uvarint();
    if (count > 100000) {
      throw const FormatException('.srs 规则条数异常');
    }
    final List<_SrsRule> rules = <_SrsRule>[
      for (int i = 0; i < count; i++) _readRule(reader, 0),
    ];
    return SrsRuleSet._(version, rules);
  }

  /// Evaluates the set against a domain and/or IP target.
  /// Returns the verdict plus a human-readable reason.
  (SrsVerdict, String) evaluate({String? domain, String? ip}) {
    if (_rules.isEmpty) {
      return (SrsVerdict.miss, '规则集为空');
    }
    try {
      return _evaluate(domain: domain, ip: ip);
    } on FormatException {
      // Trie structure passed parse validation but broke during
      // traversal: report unknown instead of crashing the caller.
      return (SrsVerdict.unknown, '规则集结构损坏，无法判定');
    }
  }

  (SrsVerdict, String) _evaluate({String? domain, String? ip}) {
    SrsVerdict combined = SrsVerdict.miss;
    String? hitDetail;
    for (final _SrsRule rule in _rules) {
      final (SrsVerdict v, String? d) = rule.evaluate(domain: domain, ip: ip);
      if (v == SrsVerdict.hit) hitDetail ??= d;
      combined = combined.or(v);
      if (combined == SrsVerdict.hit) break;
    }
    return switch (combined) {
      SrsVerdict.hit => (combined, hitDetail ?? '域名/IP 规则命中'),
      SrsVerdict.miss => (combined, '未命中'),
      SrsVerdict.unknown => (combined, '含当前输入无法判定的条件'),
    };
  }
}

// ---------------------------------------------------------------------------
// Byte reader (uvarint + big-endian slices, varbin style)
// ---------------------------------------------------------------------------

class _Reader {
  _Reader(List<int> bytes) : _bytes = Uint8List.fromList(bytes);

  final Uint8List _bytes;
  int _pos = 0;

  int get remaining => _bytes.length - _pos;

  int byte() {
    if (_pos >= _bytes.length) {
      throw const FormatException('.srs 内容截断');
    }
    return _bytes[_pos++];
  }

  bool boolean() => byte() != 0;

  int uvarint() {
    int result = 0;
    int shift = 0;
    while (true) {
      final int b = byte();
      result |= (b & 0x7f) << shift;
      if (b & 0x80 == 0) return result;
      shift += 7;
      if (shift > 63) {
        throw const FormatException('.srs 变长整数溢出');
      }
    }
  }

  Uint8List take(int length) {
    if (length < 0 || length > remaining) {
      throw const FormatException('.srs 内容截断');
    }
    final Uint8List out = Uint8List.sublistView(_bytes, _pos, _pos + length);
    _pos += length;
    return out;
  }

  /// varbin slice of uint64: uvarint count + big-endian words.
  /// Words come back as Dart ints (two's complement); bit tests
  /// below are sign-agnostic.
  List<int> uint64Slice() {
    final int count = uvarint();
    if (count > remaining ~/ 8) {
      throw const FormatException('.srs 内容截断');
    }
    final ByteData view = ByteData.sublistView(_bytes, _pos, _pos + count * 8);
    _pos += count * 8;
    return <int>[
      for (int i = 0; i < count; i++) view.getUint64(i * 8, Endian.big),
    ];
  }

  List<int> uint16Slice() {
    final int count = uvarint();
    if (count > remaining ~/ 2) {
      throw const FormatException('.srs 内容截断');
    }
    final ByteData view = ByteData.sublistView(_bytes, _pos, _pos + count * 2);
    _pos += count * 2;
    return <int>[
      for (int i = 0; i < count; i++) view.getUint16(i * 2, Endian.big),
    ];
  }

  Uint8List byteSlice() => take(uvarint());

  List<String> stringSlice() {
    final int count = uvarint();
    if (count > remaining + 1) {
      throw const FormatException('.srs 字符串条数异常');
    }
    return <String>[
      for (int i = 0; i < count; i++) utf8.decode(byteSlice()),
    ];
  }
}

// ---------------------------------------------------------------------------
// Succinct-trie domain matcher
// ---------------------------------------------------------------------------

const int _prefixLabel = 0x0d; // '\r' — suffix match marker
const int _rootLabel = 0x0a; // '\n' — suffix-or-exact marker
const int _anyLabel = 0x2a; // '*' — AdGuard wildcard
const int _suffixLabel = 0x08; // '\b' — AdGuard open end

int _popcount(int word) {
  int w = word;
  int count = 0;
  while (w != 0) {
    w &= w - 1;
    count++;
  }
  return count;
}

/// Compact trie over reversed-domain byte keys, as serialized by
/// sing's domain matcher: a version byte, then leaves bitmap,
/// label bitmap (0 = edge label, 1 = node boundary) and the label
/// bytes. Rank/select indexes are recomputed naively on demand —
/// a simulation does a handful of lookups, not a hot loop.
class _SuccinctSet {
  _SuccinctSet(this._leaves, this._labelBitmap, this._labels);

  final List<int> _leaves;
  final List<int> _labelBitmap;
  final Uint8List _labels;

  factory _SuccinctSet.read(_Reader reader) {
    reader.byte(); // matcher format version (0)
    final List<int> leaves = reader.uint64Slice();
    final List<int> labelBitmap = reader.uint64Slice();
    final Uint8List labels = reader.byteSlice();
    // Structural validation, same invariant the kernel checks:
    // ones = node boundaries, zeros = labels, ones = zeros + 1.
    int ones = 0;
    int lastOne = -1;
    for (int i = 0; i < labelBitmap.length; i++) {
      final int word = labelBitmap[i];
      ones += _popcount(word);
      if (word != 0) {
        int bit = 63;
        while (word & (1 << bit) == 0) {
          bit--;
        }
        lastOne = i * 64 + bit;
      }
    }
    final int zeros = lastOne + 1 - ones;
    if (ones != zeros + 1 || labels.length != zeros) {
      throw const FormatException('.srs 域名匹配器结构损坏');
    }
    return _SuccinctSet(leaves, labelBitmap, labels);
  }

  bool _getBit(List<int> bitmap, int index) {
    final int word = index >> 6;
    if (word < 0 || word >= bitmap.length) return false;
    return bitmap[word] & (1 << (index & 63)) != 0;
  }

  /// Number of 0 bits in the label bitmap before [index].
  int _countZeros(int index) {
    int zeros = 0;
    final int fullWords = index >> 6;
    for (int i = 0; i < fullWords && i < _labelBitmap.length; i++) {
      zeros += 64 - _popcount(_labelBitmap[i]);
    }
    final int rest = index & 63;
    if (rest > 0 && fullWords < _labelBitmap.length) {
      final int mask = (1 << rest) - 1;
      zeros += rest - _popcount(_labelBitmap[fullWords] & mask);
    }
    return zeros;
  }

  /// Position of the [i]-th 1 bit (0-based) in the label bitmap.
  int _selectIthOne(int i) {
    int seen = -1;
    for (int w = 0; w < _labelBitmap.length; w++) {
      final int word = _labelBitmap[w];
      final int ones = _popcount(word);
      // Ones in this word have indices seen+1 .. seen+ones; skip
      // the word only when the target lies strictly past it.
      if (seen + ones < i) {
        seen += ones;
        continue;
      }
      for (int bit = 0; bit < 64; bit++) {
        if (word & (1 << bit) != 0) {
          seen++;
          if (seen == i) return w * 64 + bit;
        }
      }
    }
    throw const FormatException('.srs 域名匹配器结构损坏');
  }

  int _labelAt(int bmIdx, int nodeId) {
    final int at = bmIdx - nodeId;
    if (at < 0 || at >= _labels.length) {
      throw const FormatException('.srs 域名匹配器结构损坏');
    }
    return _labels[at];
  }

  /// Kernel domain-matcher semantics over the reversed key bytes.
  bool matchDomain(List<int> reversedKey) {
    int nodeId = 0;
    int bmIdx = 0;
    for (int i = 0; i < reversedKey.length; i++) {
      final int current = reversedKey[i];
      while (true) {
        if (_getBit(_labelBitmap, bmIdx)) return false;
        final int next = _labelAt(bmIdx, nodeId);
        if (next == _prefixLabel) return true;
        if (next == _rootLabel) {
          final int nextNodeId = _countZeros(bmIdx + 1);
          if (current == 0x2e && _getBit(_leaves, nextNodeId)) {
            return true; // '.' — subdomain of a suffix entry
          }
        }
        if (next == current) break;
        bmIdx++;
      }
      nodeId = _countZeros(bmIdx + 1);
      bmIdx = _selectIthOne(nodeId - 1) + 1;
    }
    if (_getBit(_leaves, nodeId)) return true;
    while (true) {
      if (_getBit(_labelBitmap, bmIdx)) return false;
      final int next = _labelAt(bmIdx, nodeId);
      if (next == _prefixLabel || next == _rootLabel) return true;
      bmIdx++;
    }
  }

  /// AdGuard matcher semantics (wildcards + open ends), recursive
  /// with the kernel's depth cap.
  bool matchAdGuard(List<int> reversedKey) {
    if (_adGuardHas(reversedKey, 0, 0, 0)) return true;
    List<int> key = reversedKey;
    while (true) {
      if (_adGuardHas(<int>[_suffixLabel, ...key], 0, 0, 0)) return true;
      final int idx = key.indexOf(0x2e); // '.'
      if (idx == -1) return false;
      key = key.sublist(idx + 1);
    }
  }

  bool _adGuardHas(List<int> key, int nodeId, int bmIdx, int depth) {
    if (depth > 100) return false;
    for (int i = 0; i < key.length; i++) {
      final int current = key[i];
      while (true) {
        if (_getBit(_labelBitmap, bmIdx)) return false;
        final int next = _labelAt(bmIdx, nodeId);
        if (next == _prefixLabel) return true;
        if (next == _rootLabel) {
          final int nextNodeId = _countZeros(bmIdx + 1);
          if (current == 0x2e && _getBit(_leaves, nextNodeId)) return true;
        }
        if (next == current) break;
        if (next == _anyLabel || next == _suffixLabel) {
          final int nextNodeId = _countZeros(bmIdx + 1);
          final int nextBmIdx = _selectIthOne(nextNodeId - 1) + 1;
          for (int j = i; j <= key.length; j++) {
            if (_adGuardHas(key.sublist(j), nextNodeId, nextBmIdx, depth + 1)) {
              return true;
            }
          }
        }
        bmIdx++;
      }
      nodeId = _countZeros(bmIdx + 1);
      bmIdx = _selectIthOne(nodeId - 1) + 1;
    }
    if (_getBit(_leaves, nodeId)) return true;
    while (true) {
      if (_getBit(_labelBitmap, bmIdx)) return false;
      final int next = _labelAt(bmIdx, nodeId);
      if (next == _prefixLabel || next == _rootLabel || next == _suffixLabel) {
        return true;
      }
      if (next == _anyLabel) {
        final int nextNodeId = _countZeros(bmIdx + 1);
        final int nextBmIdx = _selectIthOne(nextNodeId - 1) + 1;
        return _adGuardHas(const <int>[], nextNodeId, nextBmIdx, depth + 1);
      }
      bmIdx++;
    }
  }
}

/// Reversed-domain key bytes: rune order reversed, UTF-8 bytes
/// inside each rune preserved (same as the kernel).
List<int> _reversedDomainBytes(String domain) {
  final List<List<int>> runes = <List<int>>[
    for (final int rune in domain.runes) utf8.encode(String.fromCharCode(rune)),
  ];
  return <int>[for (final List<int> r in runes.reversed) ...r];
}

// ---------------------------------------------------------------------------
// IP ranges
// ---------------------------------------------------------------------------

class _IpRange {
  const _IpRange(this.from, this.to);

  final Uint8List from;
  final Uint8List to;

  bool contains(List<int> ip) {
    if (ip.length != from.length) return false;
    return _compare(ip, from) >= 0 && _compare(ip, to) <= 0;
  }

  static int _compare(List<int> a, List<int> b) {
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return a[i] < b[i] ? -1 : 1;
    }
    return 0;
  }
}

List<_IpRange> _readIpSet(_Reader reader) {
  final int version = reader.byte();
  if (version != 1) {
    throw FormatException('不支持的 .srs IP 集版本：$version');
  }
  // Range count is a fixed uint64 big-endian here (not uvarint).
  final Uint8List countBytes = reader.take(8);
  final int count = ByteData.sublistView(countBytes).getUint64(0, Endian.big);
  if (count < 0 || count > reader.remaining) {
    throw const FormatException('.srs IP 段条数异常');
  }
  Uint8List readAddr() {
    final int length = reader.uvarint();
    if (length != 4 && length != 16) {
      throw const FormatException('.srs IP 地址长度异常');
    }
    return Uint8List.fromList(reader.take(length));
  }

  return <_IpRange>[
    for (int i = 0; i < count; i++) _IpRange(readAddr(), readAddr()),
  ];
}

void _skipPrefix(_Reader reader) {
  final int length = reader.uvarint();
  if (length != 4 && length != 16) {
    throw const FormatException('.srs 前缀长度异常');
  }
  reader.take(length);
  reader.byte(); // prefix bits
}

// ---------------------------------------------------------------------------
// Rules
// ---------------------------------------------------------------------------

sealed class _SrsRule {
  (SrsVerdict, String?) evaluate({String? domain, String? ip});
}

class _LogicalRule extends _SrsRule {
  _LogicalRule(this.isAnd, this.children, this.invert);

  final bool isAnd;
  final List<_SrsRule> children;
  final bool invert;

  @override
  (SrsVerdict, String?) evaluate({String? domain, String? ip}) {
    SrsVerdict combined = isAnd ? SrsVerdict.hit : SrsVerdict.miss;
    String? hitDetail;
    for (final _SrsRule child in children) {
      final (SrsVerdict v, String? d) = child.evaluate(domain: domain, ip: ip);
      if (v == SrsVerdict.hit) hitDetail ??= d;
      combined = isAnd ? combined.and(v) : combined.or(v);
    }
    final SrsVerdict out = invert ? combined.inverted : combined;
    return (out, out == SrsVerdict.hit ? hitDetail : null);
  }
}

/// One default rule: the address fields (domain matcher /
/// keyword / regex / ip_cidr) OR together in the kernel, and
/// undecidable non-address fields AND with that bucket — same
/// semantics as a source-JSON rule.
class _DefaultRule extends _SrsRule {
  _SuccinctSet? domainMatcher;
  _SuccinctSet? adGuardMatcher;
  List<String> domainKeywords = const <String>[];
  List<String> domainRegexes = const <String>[];
  List<_IpRange>? ipRanges;

  /// Present but not decidable from a domain/IP target alone
  /// (port, process, Wi-Fi, source IP, network, query type…).
  bool hasUndecidable = false;
  bool invert = false;

  @override
  (SrsVerdict, String?) evaluate({String? domain, String? ip}) {
    SrsVerdict address = SrsVerdict.miss;
    String? hitDetail;
    bool anyGroup = false;

    void group(SrsVerdict v, String? detail) {
      anyGroup = true;
      if (v == SrsVerdict.hit) hitDetail ??= detail;
      address = address.or(v);
    }

    final List<int>? key =
        domain == null ? null : _reversedDomainBytes(domain.toLowerCase());

    // Domain matcher / AdGuard / keyword / regex / ip_cidr are
    // ONE address bucket in kernel semantics: any of them
    // matching hits the bucket (geosite sets routinely carry
    // matcher + regex in a single rule). AND-ing them would
    // miss almost everything.
    final bool hasDomainGroup = domainMatcher != null ||
        adGuardMatcher != null ||
        domainKeywords.isNotEmpty ||
        domainRegexes.isNotEmpty;
    if (hasDomainGroup) {
      if (domain == null || key == null) {
        group(SrsVerdict.unknown, null);
      } else {
        String? matched;
        bool undecidable = false;
        if (domainMatcher != null && domainMatcher!.matchDomain(key)) {
          matched ??= '域名/后缀命中 $domain';
        }
        if (adGuardMatcher != null && adGuardMatcher!.matchAdGuard(key)) {
          matched ??= 'AdGuard 域名规则命中 $domain';
        }
        for (final String k in domainKeywords) {
          if (domain.contains(k.toLowerCase())) matched ??= '关键词 $k';
        }
        for (final String pattern in domainRegexes) {
          try {
            if (RegExp(pattern).hasMatch(domain)) {
              matched ??= '正则 $pattern';
            }
          } catch (_) {
            undecidable = true; // RE2-only pattern Dart cannot compile
          }
        }
        group(
          matched != null
              ? SrsVerdict.hit
              : undecidable
                  ? SrsVerdict.unknown
                  : SrsVerdict.miss,
          matched,
        );
      }
    }
    if (ipRanges != null) {
      final List<int>? ipBytes = ip == null ? null : _parseIp(ip);
      if (ipBytes == null) {
        // Bare domain: the resolved IP decides in the kernel
        // (fallback-filter), a domain alone cannot.
        group(SrsVerdict.unknown, null);
      } else {
        final bool hit = ipRanges!.any((_IpRange r) => r.contains(ipBytes));
        group(
          hit ? SrsVerdict.hit : SrsVerdict.miss,
          hit ? 'IP 段命中 $ip' : null,
        );
      }
    }
    SrsVerdict combined = anyGroup ? address : SrsVerdict.unknown;
    if (hasUndecidable) combined = combined.and(SrsVerdict.unknown);

    final SrsVerdict out = invert ? combined.inverted : combined;
    return (out, out == SrsVerdict.hit ? hitDetail : null);
  }
}

/// Minimal IP literal parser (v4 dotted / v6 with `::`), returning
/// address bytes or null. Kept local so this file stays standalone.
List<int>? _parseIp(String ip) {
  final String text = ip.trim().toLowerCase();
  if (!text.contains(':')) {
    final List<String> parts = text.split('.');
    if (parts.length != 4) return null;
    final List<int> out = <int>[];
    for (final String part in parts) {
      final int? v = int.tryParse(part);
      if (v == null || v < 0 || v > 255 || part.isEmpty) return null;
      out.add(v);
    }
    return out;
  }
  String body = text;
  List<int> tail = const <int>[];
  if (body.contains('.')) {
    final int at = body.lastIndexOf(':');
    if (at < 0) return null;
    final List<int>? v4 = _parseIp(body.substring(at + 1));
    if (v4 == null) return null;
    tail = v4;
    body = body.substring(0, at + 1);
    if (body.endsWith(':') && !body.endsWith('::')) {
      body = body.substring(0, body.length - 1);
    }
  }
  final List<String> halves = body.split('::');
  if (halves.length > 2) return null;
  List<int>? groups(String part) {
    if (part.isEmpty) return const <int>[];
    final List<int> out = <int>[];
    for (final String g in part.split(':')) {
      final int? v = int.tryParse(g, radix: 16);
      if (v == null || v < 0 || v > 0xffff || g.isEmpty) return null;
      out.add(v >> 8);
      out.add(v & 0xff);
    }
    return out;
  }

  final List<int>? head = groups(halves[0]);
  final List<int>? rest =
      halves.length == 2 ? groups(halves[1]) : const <int>[];
  if (head == null || rest == null) return null;
  final int known = head.length + rest.length + tail.length;
  if (halves.length == 1 && known != 16) return null;
  if (known > 16) return null;
  return <int>[
    ...head,
    ...List<int>.filled(16 - known, 0),
    ...rest,
    ...tail,
  ];
}

_SrsRule _readRule(_Reader reader, int depth) {
  if (depth > 100) {
    throw const FormatException('.srs 逻辑规则嵌套过深');
  }
  final int type = reader.byte();
  switch (type) {
    case 0:
      return _readDefaultRule(reader);
    case 1:
      final int mode = reader.byte();
      if (mode != 0 && mode != 1) {
        throw FormatException('.srs 逻辑规则模式异常：$mode');
      }
      final int count = reader.uvarint();
      if (count > 100000) {
        throw const FormatException('.srs 逻辑规则条数异常');
      }
      final List<_SrsRule> children = <_SrsRule>[
        for (int i = 0; i < count; i++) _readRule(reader, depth + 1),
      ];
      return _LogicalRule(mode == 0, children, reader.boolean());
    default:
      throw FormatException('.srs 规则类型异常：$type');
  }
}

_DefaultRule _readDefaultRule(_Reader reader) {
  final _DefaultRule rule = _DefaultRule();
  while (true) {
    final int item = reader.byte();
    switch (item) {
      case 0: // query_type []uint16
        reader.uint16Slice();
        rule.hasUndecidable = true;
      case 1: // network []string
        reader.stringSlice();
        rule.hasUndecidable = true;
      case 2: // domain matcher
        rule.domainMatcher = _SuccinctSet.read(reader);
      case 3: // domain_keyword
        rule.domainKeywords = reader.stringSlice();
      case 4: // domain_regex
        rule.domainRegexes = reader.stringSlice();
      case 5: // source_ip_cidr ranges
        _readIpSet(reader);
        rule.hasUndecidable = true;
      case 6: // ip_cidr ranges
        rule.ipRanges = _readIpSet(reader);
      case 7: // source_port []uint16
        reader.uint16Slice();
        rule.hasUndecidable = true;
      case 8: // source_port_range []string
        reader.stringSlice();
        rule.hasUndecidable = true;
      case 9: // port []uint16
        reader.uint16Slice();
        rule.hasUndecidable = true;
      case 10: // port_range []string
        reader.stringSlice();
        rule.hasUndecidable = true;
      case 11: // process_name
        reader.stringSlice();
        rule.hasUndecidable = true;
      case 12: // process_path
        reader.stringSlice();
        rule.hasUndecidable = true;
      case 13: // package_name
        reader.stringSlice();
        rule.hasUndecidable = true;
      case 14: // wifi_ssid
        reader.stringSlice();
        rule.hasUndecidable = true;
      case 15: // wifi_bssid
        reader.stringSlice();
        rule.hasUndecidable = true;
      case 16: // adguard domain matcher
        rule.adGuardMatcher = _SuccinctSet.read(reader);
      case 17: // process_path_regex
        reader.stringSlice();
        rule.hasUndecidable = true;
      case 18: // network_type []uint8
        reader.byteSlice();
        rule.hasUndecidable = true;
      case 19: // network_is_expensive (no payload)
      case 20: // network_is_constrained (no payload)
        rule.hasUndecidable = true;
      case 21: // network_interface_address map
        final int size = reader.uvarint();
        for (int i = 0; i < size; i++) {
          reader.byte(); // interface type key
          final int prefixCount = reader.uvarint();
          for (int j = 0; j < prefixCount; j++) {
            _skipPrefix(reader);
          }
        }
        rule.hasUndecidable = true;
      case 22: // default_interface_address []prefix
        final int prefixCount = reader.uvarint();
        for (int j = 0; j < prefixCount; j++) {
          _skipPrefix(reader);
        }
        rule.hasUndecidable = true;
      case 23: // package_name_regex
        reader.stringSlice();
        rule.hasUndecidable = true;
      case 0xff:
        rule.invert = reader.boolean();
        return rule;
      default:
        throw FormatException('.srs 规则条目类型异常：$item');
    }
  }
}
