/// DNS 追踪 / 解析链诊断的数据层：输入一个域名，逐歩展示它
/// 「怎么解析、最后走哪条路」。每一步都带证据等级，绝不把
/// 推导冒充实测：
///
///  1. 命中的 DNS 规则 / 选用的 DNS 服务器 —— **推导**：按
///     实际编译配置的 `dns.rules`（与内核收到的是同一份）自上
///     而下逐条判定，规则集走与匹配模拟相同的缓存判定
///     （ruleset_match）。缓存缺失 / 条件本地判不了就是
///     「未知」，结果降级为候选，不猜。
///  2. 实测解析结果 —— **实测**，两条路径分开标注：
///     系统解析器（应用实际拿到的答案；已连接时经 TUN 被
///     内核 DNS 接管，可能就是 FakeIP）与所选 DoH 服务器的
///     直接查询（wireformat，绕过内核规则，只验证该服务器
///     本身的应答；远程 DoH 经混合入站的指定池用户发出）。
///     FakeIP / 本地解析器 / 拒绝没有可直查的 DoH，如实标注
///     未实测及原因。
///  3. FakeIP 判定 —— **推导**（基于实测地址与当前配置的
///     FakeIP 网段比对）。
///  4. 最终策略 / 出口池 / 当前节点 —— **推导**：复用
///     match_simulator 对实际编译 `route.rules` 的判定口径，
///     不另造第二套；当前节点只报内核上报 / 手动指定，
///     没有就说未知，不拿成员样本冒充。
///
/// fallback-filter 的 evaluate / match_response 规则取决于
/// 直连解析的回包：先推导，若卡在回包条件上，就实测直连
/// DoH 的应答再带回包重新推导（回包是实测、规则判定仍是
/// 推导，文案分开写）。EDNS 不参与任何判定（它只是节点侧
/// 解析器信息，不是内核 DNS 出口）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../core/compiler.dart' show compileTags;
import '../core/local_proxy_client.dart';
import '../core/match_simulator.dart';
import '../core/models.dart';
import '../core/probe_auth.dart';
import '../core/ruleset_match.dart';
import 'net_diagnostics.dart' show lookupTimed;

/// 证据等级：这一步的结论是怎么来的。
enum DnsTraceEvidence {
  /// 真的发了查询 / 测了，拿到的是实际应答。
  measured('实测'),

  /// 按当前配置与规则推算，内核实际执行可能受缓存、回包等
  /// 本地看不到的因素影响。
  derived('推导'),

  /// 本地判不了 / 没测到，不给结论。
  unknown('未知');

  const DnsTraceEvidence(this.label);
  final String label;
}

/// 解析链的一步（面板逐行渲染）。
class DnsTraceStep {
  const DnsTraceStep({
    required this.title,
    required this.evidence,
    required this.detail,
    this.trailing = '',
    this.ok,
  });

  final String title;
  final DnsTraceEvidence evidence;

  /// 多行说明（`\n` 分行）。
  final String detail;

  /// 右侧短标签（耗时 / 确定 / 候选…）。
  final String trailing;

  /// true 正常、false 异常 / 拒绝、null 中性 / 未知。
  final bool? ok;
}

/// 一次实测解析的应答（系统解析器或 DoH 直查）。
class DnsMeasuredAnswer {
  const DnsMeasuredAnswer({
    this.addresses = const <String>[],
    this.cnames = const <String>[],
    this.ms,
    this.error,
  });

  /// A / AAAA 地址（去重，v4 在前）。
  final List<String> addresses;
  final List<String> cnames;
  final int? ms;

  /// 失败原因（超时 / 拒绝 / HTTP 错误…）；成功为 null。
  final String? error;

  bool get ok => error == null && addresses.isNotEmpty;
}

/// 实测请求：走哪条路径测。
enum DnsMeasureKind {
  /// 系统解析器（InternetAddress.lookup）。
  system,

  /// 直连查询 DoH 服务器（不经代理、不经内核规则）。
  dohDirect,

  /// 经混合入站查询 DoH 服务器（[DnsMeasureRequest.username]
  /// 决定出口：指定池用户或普通用户）。
  dohViaMixed,
}

class DnsMeasureRequest {
  const DnsMeasureRequest({
    required this.kind,
    required this.domain,
    this.serverHost,
    this.serverPath = '/dns-query',
    this.mixedPort = 0,
    this.username,
  });

  final DnsMeasureKind kind;
  final String domain;

  /// DoH 服务器主机（dohDirect / dohViaMixed）。
  final String? serverHost;
  final String serverPath;

  /// 混合入站端口与用户（dohViaMixed）。
  final int mixedPort;
  final String? username;
}

/// 实测解析器，测试注入假实现。失败不抛异常，写进
/// [DnsMeasuredAnswer.error] 诚实呈现。
typedef DnsTraceResolver = Future<DnsMeasuredAnswer> Function(
  DnsMeasureRequest request,
);

/// 规则集判定，默认与匹配模拟同一口径
/// （[matchTargetInCachedRuleset]），测试可注入。
typedef DnsRulesetMatcher = Future<DomainVerdict> Function(
  RuleSetRef ref, {
  String? domain,
  String? ip,
});

/// 编译配置里的一台 DNS 服务器。
class DnsServerInfo {
  const DnsServerInfo({
    required this.tag,
    required this.type,
    this.server,
    this.path,
    this.detour,
  });

  final String tag;

  /// https / local / fakeip / 其它（原样保留）。
  final String type;
  final String? server;
  final String? path;

  /// 出口 detour（远程 DoH 经默认出口池时有值）。
  final String? detour;

  bool get isDoh => type == 'https' && (server ?? '').isNotEmpty;

  /// 人话描述，如「远程 DoH dns.google/dns-query，经出口池
  /// 「默认」发出」。
  String describe(RoutingProfile profile) {
    final String role = switch (tag) {
      'dns-remote' => '远程 DoH',
      'dns-direct' => '直连 DoH',
      'dns-local' => '平台本地解析器',
      'dns-fake' => 'FakeIP 合成地址',
      _ => 'DNS 服务器 $tag',
    };
    final List<String> parts = <String>[role];
    if (isDoh) parts.add('$server${path ?? '/dns-query'}');
    if (type == 'fakeip') {
      parts.add('网段 ${profile.dns.fakeIpInet4Range} / '
          '${profile.dns.fakeIpInet6Range}');
    }
    if (detour != null && detour!.isNotEmpty) {
      parts.add('经出口「$detour」发出');
    } else if (tag == 'dns-remote') {
      parts.add(profile.finalDirect ? '当前直连场景，不经代理发出' : '无 detour');
    } else if (tag == 'dns-direct') {
      parts.add('不经代理、直连发出');
    }
    return parts.join(' · ');
  }
}

/// 一条 DNS 规则的推导判定。
class DnsRuleStep {
  const DnsRuleStep({
    required this.index,
    required this.action,
    required this.serverTag,
    required this.verdict,
    required this.detail,
  });

  final int index;

  /// route / reject / evaluate / 其它。
  final String action;
  final String? serverTag;
  final RulesetVerdict verdict;
  final String detail;
}

/// 某一种查询类型（A / AAAA）的服务器推导结果。
class DnsDerivation {
  const DnsDerivation({
    required this.queryType,
    required this.steps,
    required this.serverTag,
    required this.rejected,
    required this.certain,
    required this.fallbackPending,
    required this.usedResponseIps,
  });

  final String queryType;
  final List<DnsRuleStep> steps;

  /// 推导选用的服务器 tag；拒绝时为 null（看 [rejected]）。
  final String? serverTag;
  final bool rejected;

  /// 更靠前没有判不了的规则时才是确定结论，否则是候选。
  final bool certain;

  /// 卡在 fallback 回包条件上（evaluate / match_response）：
  /// 实测直连回包后可再推导一次。
  final bool fallbackPending;

  /// 本次推导是否带了实测直连回包判定 match_response。
  final bool usedResponseIps;
}

/// 完整解析链结果。
class DnsTraceResult {
  const DnsTraceResult({
    required this.domain,
    required this.steps,
    required this.derivationA,
    required this.derivationAaaa,
    required this.systemAnswer,
    required this.dohAnswer,
    required this.outcome,
  });

  final String domain;
  final List<DnsTraceStep> steps;
  final DnsDerivation derivationA;
  final DnsDerivation derivationAaaa;
  final DnsMeasuredAnswer systemAnswer;

  /// 所选 DoH 的直查应答；没测（FakeIP / 本地 / 拒绝 /
  /// 未连接等）为 null，原因写在对应步骤里。
  final DnsMeasuredAnswer? dohAnswer;

  /// 匹配模拟判定（策略 / 出口），复用 match_simulator。
  final SimOutcome outcome;
}

/// 用户取消：底层查询可能仍在后台跑完，结果直接丢弃。
class DnsTraceCancelled implements Exception {
  const DnsTraceCancelled();
  @override
  String toString() => '已取消';
}

/// 地址落在哪个 FakeIP 口径里。
enum FakeIpClass {
  /// 在当前配置的 FakeIP 网段内。
  fake,

  /// 不在配置网段内，但在 198.18.0.0/15 基准段内（多半是
  /// 别的代理软件的 FakeIP，或旧配置残留）。
  benchmarkRange,

  /// 真实地址。
  real,
}

FakeIpClass classifyFakeIp(String ip, DnsSettings dns) {
  if (dns.fakeIpEnabled &&
      (ipInCidr(ip, dns.fakeIpInet4Range) ||
          ipInCidr(ip, dns.fakeIpInet6Range))) {
    return FakeIpClass.fake;
  }
  if (ipInCidr(ip, '198.18.0.0/15')) return FakeIpClass.benchmarkRange;
  return FakeIpClass.real;
}

/// 从编译配置读 DNS 服务器表（tag → 信息）。
Map<String, DnsServerInfo> dnsServersOf(Map<String, dynamic> config) {
  final Map<String, dynamic> dns =
      (config['dns'] as Map?)?.cast<String, dynamic>() ??
          const <String, dynamic>{};
  final List<dynamic> servers =
      dns['servers'] as List<dynamic>? ?? const <dynamic>[];
  return <String, DnsServerInfo>{
    for (final Object? raw in servers)
      if (raw is Map)
        raw['tag']?.toString() ?? '': DnsServerInfo(
          tag: raw['tag']?.toString() ?? '',
          type: raw['type']?.toString() ?? '',
          server: raw['server']?.toString(),
          path: raw['path']?.toString(),
          detour: raw['detour']?.toString(),
        ),
  }..remove('');
}

List<String> _strings(Object? v) => switch (v) {
      final List<dynamic> l => l.map((Object? e) => e.toString()).toList(),
      final String s when s.isNotEmpty => <String>[s],
      _ => const <String>[],
    };

bool _suffixMatches(String domain, String suffix) {
  final String s = suffix.toLowerCase().replaceFirst(RegExp(r'^\.'), '');
  return domain == s || domain.endsWith('.$s');
}

/// DNS 规则里本地能判定的字段；出现之外的条件字段时整条
/// 规则判「未知」，不猜内核语义。
const Set<String> _knownDnsRuleFields = <String>{
  'action',
  'server',
  'timeout',
  'no_drop',
  'match_response',
  'invert',
  'query_type',
  'domain',
  'domain_suffix',
  'domain_keyword',
  'domain_regex',
  'rule_set',
  'ip_is_private',
  'ip_cidr',
};

/// 按编译配置的 `dns.rules` 推导 [domain] 的 [queryType]
/// 查询会选哪台服务器。[responseIps] 是实测到的直连回包
/// 地址（fallback 探测的应答），给了才能判 match_response
/// 规则；不给则那类规则是「未知」并置
/// [DnsDerivation.fallbackPending]。
Future<DnsDerivation> deriveDnsServer({
  required Map<String, dynamic> config,
  required RoutingProfile profile,
  required String domain,
  required String queryType,
  List<String>? responseIps,
  DnsRulesetMatcher? rulesetMatcher,
}) async {
  final DnsRulesetMatcher match = rulesetMatcher ?? matchTargetInCachedRuleset;
  final Map<String, dynamic> dns =
      (config['dns'] as Map?)?.cast<String, dynamic>() ??
          const <String, dynamic>{};
  final List<dynamic> rules =
      dns['rules'] as List<dynamic>? ?? const <dynamic>[];
  final String finalTag = dns['final']?.toString() ?? 'dns-remote';
  final Map<String, RuleSetRef> refsByTag = <String, RuleSetRef>{
    for (final RuleSetRef r in profile.ruleSets) r.tag: r,
  };
  final String host = domain.toLowerCase();

  final List<DnsRuleStep> steps = <DnsRuleStep>[];
  bool unknownBefore = false;
  bool fallbackPending = false;

  for (int i = 0; i < rules.length; i++) {
    final Object? raw = rules[i];
    if (raw is! Map) continue;
    final Map<String, dynamic> rule = raw.cast<String, dynamic>();
    final String action = rule['action']?.toString() ?? 'route';
    final String? serverTag = rule['server']?.toString();
    final bool matchResponse = rule['match_response'] == true;

    final (RulesetVerdict verdict, String detail) = await _evalDnsRule(
      rule,
      host: host,
      queryType: queryType,
      matchResponse: matchResponse,
      responseIps: responseIps,
      refsByTag: refsByTag,
      match: match,
    );
    steps.add(DnsRuleStep(
      index: i,
      action: action,
      serverTag: serverTag,
      verdict: verdict,
      detail: detail,
    ));

    if (action == 'evaluate') {
      // 非终局：命中只是先探测一遍直连回包，继续往下判。
      if (verdict == RulesetVerdict.hit && responseIps == null) {
        fallbackPending = true;
      }
      if (verdict == RulesetVerdict.unknown) unknownBefore = true;
      continue;
    }
    if (verdict == RulesetVerdict.hit) {
      return DnsDerivation(
        queryType: queryType,
        steps: steps,
        serverTag: action == 'reject' ? null : serverTag,
        rejected: action == 'reject',
        certain: !unknownBefore,
        fallbackPending: fallbackPending,
        usedResponseIps: responseIps != null,
      );
    }
    if (verdict == RulesetVerdict.unknown) {
      unknownBefore = true;
      if (matchResponse && responseIps == null) fallbackPending = true;
    }
  }
  return DnsDerivation(
    queryType: queryType,
    steps: steps,
    serverTag: finalTag,
    rejected: false,
    certain: !unknownBefore,
    fallbackPending: fallbackPending,
    usedResponseIps: responseIps != null,
  );
}

Future<(RulesetVerdict, String)> _evalDnsRule(
  Map<String, dynamic> rule, {
  required String host,
  required String queryType,
  required bool matchResponse,
  required List<String>? responseIps,
  required Map<String, RuleSetRef> refsByTag,
  required DnsRulesetMatcher match,
}) async {
  // 不认识的条件字段：整条未知，不按「没有这个条件」误判。
  final List<String> foreign = <String>[
    for (final String k in rule.keys)
      if (!_knownDnsRuleFields.contains(k)) k,
  ];
  if (foreign.isNotEmpty) {
    return (
      RulesetVerdict.unknown,
      '含本地无法判定的条件（${foreign.join('、')}）',
    );
  }

  // query_type 桶（与地址桶 AND）。
  RulesetVerdict combined = RulesetVerdict.hit;
  final List<String> details = <String>[];
  final List<String> queryTypes =
      _strings(rule['query_type']).map((String t) => t.toUpperCase()).toList();
  if (queryTypes.isNotEmpty) {
    final bool hit = queryTypes.contains(queryType.toUpperCase());
    combined = combined.and(hit ? RulesetVerdict.hit : RulesetVerdict.miss);
    if (hit) details.add('查询类型 $queryType');
  }

  // 地址桶：域名类 / 规则集 / 回包 IP 类之间 OR（与内核
  // 默认规则的分组一致，见 match_simulator 的口径说明）。
  RulesetVerdict? address;
  void absorb(RulesetVerdict v, String? detail) {
    address = address == null ? v : address!.or(v);
    if (detail != null && detail.isNotEmpty) details.add(detail);
  }

  if (matchResponse && responseIps == null) {
    // 回包条件没有回包就判不了——哪怕域名条件能判，这条
    // 规则的语义也是「看回包」，不拿域名条件顶替。
    absorb(RulesetVerdict.unknown, '取决于直连解析回包（fallback 探测），尚未实测回包');
  } else {
    final List<String> domains = _strings(rule['domain']);
    if (domains.isNotEmpty) {
      final bool hit = domains.any((String d) => host == d.toLowerCase());
      absorb(hit ? RulesetVerdict.hit : RulesetVerdict.miss,
          hit ? '域名精确命中' : null);
    }
    final List<String> suffixes = _strings(rule['domain_suffix']);
    if (suffixes.isNotEmpty) {
      final String? hit =
          suffixes.where((String s) => _suffixMatches(host, s)).firstOrNull;
      absorb(hit != null ? RulesetVerdict.hit : RulesetVerdict.miss,
          hit != null ? '后缀 $hit' : null);
    }
    final List<String> keywords = _strings(rule['domain_keyword']);
    if (keywords.isNotEmpty) {
      final String? hit = keywords
          .where((String k) => host.contains(k.toLowerCase()))
          .firstOrNull;
      absorb(hit != null ? RulesetVerdict.hit : RulesetVerdict.miss,
          hit != null ? '关键词 $hit' : null);
    }
    final List<String> regexes = _strings(rule['domain_regex']);
    if (regexes.isNotEmpty) {
      String? hit;
      bool undecidable = false;
      for (final String r in regexes) {
        try {
          if (RegExp(r).hasMatch(host)) hit ??= r;
        } catch (_) {
          undecidable = true;
        }
      }
      absorb(
        hit != null
            ? RulesetVerdict.hit
            : undecidable
                ? RulesetVerdict.unknown
                : RulesetVerdict.miss,
        hit != null
            ? '正则 $hit'
            : undecidable
                ? '域名正则本地无法编译'
                : null,
      );
    }
    final List<String> ruleSets = _strings(rule['rule_set']);
    if (ruleSets.isNotEmpty) {
      for (final String tag in ruleSets) {
        final RuleSetRef? ref = refsByTag[tag];
        if (ref == null) {
          absorb(RulesetVerdict.unknown, '规则集 $tag 不在当前配置的声明里');
          continue;
        }
        if (matchResponse) {
          // 回包 IP 逐个判：全中 / 全不中才确定，混合未知
          // （与匹配模拟对多地址的口径一致）。
          final List<DomainVerdict> perIp = <DomainVerdict>[
            for (final String ip in responseIps!) await match(ref, ip: ip),
          ];
          if (perIp
              .every((DomainVerdict v) => v.verdict == RulesetVerdict.hit)) {
            absorb(RulesetVerdict.hit, perIp.first.detail);
          } else if (perIp
              .every((DomainVerdict v) => v.verdict == RulesetVerdict.miss)) {
            absorb(RulesetVerdict.miss, null);
          } else {
            absorb(RulesetVerdict.unknown,
                '直连回包 ${responseIps.join('、')} 对规则集 $tag 判定不一致或无法判定');
          }
        } else {
          final DomainVerdict v = await match(ref, domain: host);
          absorb(v.verdict, v.verdict == RulesetVerdict.miss ? null : v.detail);
        }
      }
    }
    if (rule['ip_is_private'] is bool) {
      final bool want = rule['ip_is_private'] as bool;
      final List<String>? ips = matchResponse ? responseIps : null;
      if (ips == null || ips.isEmpty) {
        absorb(RulesetVerdict.unknown, '私有 IP 条件需解析回包，尚未实测');
      } else {
        final List<bool> perIp = <bool>[
          for (final String ip in ips) isPrivateIp(ip) == want,
        ];
        if (perIp.every((bool v) => v)) {
          absorb(RulesetVerdict.hit, '回包为${want ? '私有' : '公网'}地址');
        } else if (perIp.every((bool v) => !v)) {
          absorb(RulesetVerdict.miss, null);
        } else {
          absorb(RulesetVerdict.unknown, '回包私有 / 公网混合');
        }
      }
    }
    final List<String> cidrs = _strings(rule['ip_cidr']);
    if (cidrs.isNotEmpty) {
      final List<String>? ips = matchResponse ? responseIps : null;
      if (ips == null || ips.isEmpty) {
        absorb(RulesetVerdict.unknown, 'IP 段条件需解析回包，尚未实测');
      } else {
        final List<bool> perIp = <bool>[
          for (final String ip in ips) cidrs.any((String c) => ipInCidr(ip, c)),
        ];
        if (perIp.every((bool v) => v)) {
          absorb(RulesetVerdict.hit, '回包命中 IP 段');
        } else if (perIp.every((bool v) => !v)) {
          absorb(RulesetVerdict.miss, null);
        } else {
          absorb(RulesetVerdict.unknown, '回包部分命中 IP 段');
        }
      }
    }
  }

  if (address != null) combined = combined.and(address!);
  if (rule['invert'] == true) combined = combined.inverted;
  return (combined, details.join('；'));
}

// ---------------------------------------------------------------------------
// DoH wireformat（RFC 8484）自写编解码：只查 A / AAAA，解析
// 应答里的 A / AAAA / CNAME。配置的 path 是 /dns-query 这类
// wireformat 端点，不能假设服务器另有 JSON 接口。
// ---------------------------------------------------------------------------

/// 构造一条 DNS 查询报文（RD=1，单 question）。
List<int> buildDnsQuery(String domain, int qtype, int id) {
  final List<int> out = <int>[
    (id >> 8) & 0xff, id & 0xff, // id
    0x01, 0x00, // RD
    0x00, 0x01, // QDCOUNT
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, // AN/NS/AR
  ];
  for (final String label
      in domain.replaceFirst(RegExp(r'\.$'), '').split('.')) {
    final List<int> bytes = utf8.encode(label);
    out.add(bytes.length);
    out.addAll(bytes);
  }
  out.addAll(<int>[0, (qtype >> 8) & 0xff, qtype & 0xff, 0, 1]);
  return out;
}

/// 解析 DNS 应答报文。格式坏掉抛 [FormatException]，调用方
/// 转成诚实的失败原因。
({int rcode, List<String> addresses, List<String> cnames}) parseDnsResponse(
  List<int> bytes,
) {
  if (bytes.length < 12) throw const FormatException('应答太短');
  int u16(int at) {
    if (at + 2 > bytes.length) throw const FormatException('应答截断');
    return (bytes[at] << 8) | bytes[at + 1];
  }

  final int rcode = bytes[3] & 0x0f;
  final int qd = u16(4);
  final int an = u16(6);

  String readName(int at) {
    final List<String> labels = <String>[];
    int pos = at;
    int jumps = 0;
    while (true) {
      if (pos >= bytes.length) throw const FormatException('域名截断');
      final int len = bytes[pos];
      if (len == 0) break;
      if (len & 0xc0 == 0xc0) {
        if (pos + 2 > bytes.length) throw const FormatException('指针截断');
        pos = ((len & 0x3f) << 8) | bytes[pos + 1];
        if (++jumps > 16) throw const FormatException('压缩指针成环');
        continue;
      }
      if (len & 0xc0 != 0 || pos + 1 + len > bytes.length) {
        throw const FormatException('域名标签不合法');
      }
      labels.add(utf8.decode(bytes.sublist(pos + 1, pos + 1 + len),
          allowMalformed: true));
      pos += 1 + len;
    }
    return labels.join('.');
  }

  int skipName(int at) {
    int pos = at;
    while (true) {
      if (pos >= bytes.length) throw const FormatException('域名截断');
      final int len = bytes[pos];
      if (len == 0) return pos + 1;
      if (len & 0xc0 == 0xc0) return pos + 2;
      pos += 1 + len;
    }
  }

  int pos = 12;
  for (int i = 0; i < qd; i++) {
    pos = skipName(pos) + 4;
  }
  final List<String> addresses = <String>[];
  final List<String> cnames = <String>[];
  for (int i = 0; i < an; i++) {
    pos = skipName(pos);
    final int type = u16(pos);
    final int rdlen = u16(pos + 8);
    final int rdata = pos + 10;
    if (rdata + rdlen > bytes.length) {
      throw const FormatException('记录截断');
    }
    if (type == 1 && rdlen == 4) {
      addresses.add(bytes.sublist(rdata, rdata + 4).join('.'));
    } else if (type == 28 && rdlen == 16) {
      addresses.add(_formatIpv6(<int>[
        for (int g = 0; g < 8; g++)
          (bytes[rdata + g * 2] << 8) | bytes[rdata + g * 2 + 1],
      ]));
    } else if (type == 5) {
      cnames.add(readName(rdata));
    }
    pos = rdata + rdlen;
  }
  return (rcode: rcode, addresses: addresses, cnames: cnames);
}

/// IPv6 文本形式（最长零段压缩成 ::；InternetAddress.address
/// 不压缩，展示太长）。
String _formatIpv6(List<int> groups) {
  int bestStart = -1;
  int bestLen = 0;
  int curStart = -1;
  int curLen = 0;
  for (int i = 0; i < 8; i++) {
    if (groups[i] == 0) {
      if (curStart < 0) curStart = i;
      curLen++;
      if (curLen > bestLen) {
        bestStart = curStart;
        bestLen = curLen;
      }
    } else {
      curStart = -1;
      curLen = 0;
    }
  }
  String hex(int g) => g.toRadixString(16);
  if (bestLen < 2) return groups.map(hex).join(':');
  final String head = groups.sublist(0, bestStart).map(hex).join(':');
  final String tail = groups.sublist(bestStart + bestLen).map(hex).join(':');
  return '$head::$tail';
}

String _rcodeLabel(int rcode) => switch (rcode) {
      0 => 'NOERROR',
      2 => 'SERVFAIL（服务器失败）',
      3 => 'NXDOMAIN（域名不存在）',
      5 => 'REFUSED（被拒绝）',
      _ => 'RCODE $rcode',
    };

List<String> _sortedAddresses(Iterable<String> raw) {
  final List<String> out = <String>{...raw}.toList()
    ..sort((String a, String b) {
      final int fa = a.contains(':') ? 1 : 0;
      final int fb = b.contains(':') ? 1 : 0;
      return fa != fb ? fa.compareTo(fb) : a.compareTo(b);
    });
  return out;
}

/// 默认实测解析器：系统解析走与链路追踪相同的 [lookupTimed]；
/// DoH 走 wireformat POST，dohViaMixed 时经混合入站并带指定
/// 用户（凭证口径与其它内部客户端一致，见 local_proxy_client）。
Future<DnsMeasuredAnswer> defaultDnsTraceResolver(
  DnsMeasureRequest request,
) async {
  if (request.kind == DnsMeasureKind.system) {
    final lookup = await lookupTimed(request.domain);
    return DnsMeasuredAnswer(
      addresses: _sortedAddresses(lookup.addresses),
      ms: lookup.ms,
      error: lookup.error,
    );
  }
  final String host = request.serverHost ?? '';
  if (host.isEmpty) {
    return const DnsMeasuredAnswer(error: 'DoH 服务器地址为空，未查询');
  }
  final Stopwatch watch = Stopwatch()..start();
  final HttpClient client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 6);
  try {
    applyLocalProxy(
      client,
      port: request.kind == DnsMeasureKind.dohViaMixed ? request.mixedPort : 0,
      username: request.username ?? kLocalProxyUsername,
    );
    final Uri uri = Uri(
      scheme: 'https',
      host: host,
      path: request.serverPath.isEmpty ? '/dns-query' : request.serverPath,
    );
    final List<String> addresses = <String>[];
    final List<String> cnames = <String>[];
    final List<String> errors = <String>[];
    for (final (String label, int qtype) in <(String, int)>[
      ('A', 1),
      ('AAAA', 28),
    ]) {
      try {
        final HttpClientRequest req =
            await client.postUrl(uri).timeout(const Duration(seconds: 8));
        req.headers.contentType = ContentType('application', 'dns-message');
        req.headers.set(HttpHeaders.acceptHeader, 'application/dns-message');
        req.add(buildDnsQuery(request.domain, qtype, Random().nextInt(0xffff)));
        final HttpClientResponse resp =
            await req.close().timeout(const Duration(seconds: 8));
        final List<int> body = await resp.fold<List<int>>(
            <int>[],
            (List<int> a, List<int> b) =>
                a..addAll(b)).timeout(const Duration(seconds: 8));
        if (resp.statusCode != 200) {
          errors.add('$label 查询 HTTP ${resp.statusCode}');
          continue;
        }
        final parsed = parseDnsResponse(body);
        if (parsed.rcode != 0) {
          errors.add('$label 查询 ${_rcodeLabel(parsed.rcode)}');
          continue;
        }
        addresses.addAll(parsed.addresses);
        cnames.addAll(parsed.cnames);
      } on TimeoutException {
        errors.add('$label 查询超时');
      } catch (e) {
        errors.add('$label 查询失败：$e');
      }
    }
    watch.stop();
    final List<String> sorted = _sortedAddresses(addresses);
    if (sorted.isEmpty) {
      return DnsMeasuredAnswer(
        cnames: <String>{...cnames}.toList(),
        ms: watch.elapsedMilliseconds,
        error: errors.isEmpty ? '服务器无 A/AAAA 应答' : errors.join('；'),
      );
    }
    return DnsMeasuredAnswer(
      addresses: sorted,
      cnames: <String>{...cnames}.toList(),
      ms: watch.elapsedMilliseconds,
      // 一半成功一半失败也要说清，不装全成功。
      error: errors.isEmpty ? null : errors.join('；'),
    );
  } finally {
    client.close(force: true);
  }
}

// ---------------------------------------------------------------------------
// 解析链组装
// ---------------------------------------------------------------------------

String _derivationLine(
  DnsDerivation d,
  Map<String, DnsServerInfo> servers,
  RoutingProfile profile,
) {
  final StringBuffer b = StringBuffer('${d.queryType} 查询 → ');
  if (d.rejected) {
    b.write('拒绝（REFUSED）');
  } else {
    final DnsServerInfo? info = servers[d.serverTag];
    b.write(info == null
        ? '服务器 ${d.serverTag}（不在编译配置的服务器表里）'
        : '${d.serverTag}（${info.describe(profile)}）');
  }
  final DnsRuleStep? hit = d.steps
      .where((DnsRuleStep s) =>
          s.verdict == RulesetVerdict.hit && s.action != 'evaluate')
      .firstOrNull;
  if (hit != null) {
    b.write('\n命中第 ${hit.index + 1} 条 DNS 规则'
        '${hit.detail.isEmpty ? '' : '（${hit.detail}）'}');
  } else {
    b.write('\n无 DNS 规则命中，落到 dns.final');
  }
  if (!d.certain) {
    final List<DnsRuleStep> unknown = d.steps
        .where((DnsRuleStep s) => s.verdict == RulesetVerdict.unknown)
        .toList();
    b.write('\n更靠前的规则 '
        '${unknown.map((DnsRuleStep s) => '#${s.index + 1}').join('、')} '
        '本地无法判定（${unknown.map((DnsRuleStep s) => s.detail).where((String x) => x.isNotEmpty).join('；')}），'
        '所以这是候选结论，不是确定结论');
  }
  if (d.usedResponseIps) {
    b.write('\n其中 fallback 回包条件按实测直连回包判定');
  }
  return b.toString();
}

/// 跑完整条解析链。取消：[isCancelled] 在每步之间检查，
/// 取消后抛 [DnsTraceCancelled]，面板丢弃结果即可。
///
/// [kernelSelectedNodeId] / [poolMembers] 由面板接引擎的
/// 内核上报与池成员；不给则当前节点如实报未知。
Future<DnsTraceResult> runDnsTrace({
  required String domain,
  required Map<String, dynamic> config,
  required RoutingProfile profile,
  required List<ProxyNode> nodes,
  required bool connected,
  DnsTraceResolver? resolver,
  DnsRulesetMatcher? rulesetMatcher,
  bool Function()? isCancelled,
  String? Function(ExitPool pool)? kernelSelectedNodeId,
  List<ProxyNode> Function(ExitPool pool)? poolMembers,
}) async {
  final DnsTraceResolver resolve = resolver ?? defaultDnsTraceResolver;
  void checkCancel() {
    if (isCancelled?.call() ?? false) throw const DnsTraceCancelled();
  }

  final Map<String, DnsServerInfo> servers = dnsServersOf(config);
  final List<DnsTraceStep> steps = <DnsTraceStep>[];

  // ① DNS 规则 / 服务器推导（A 与 AAAA 分开判，规则对两者
  // 经常不同：FakeIP AAAA、AAAA 拒绝等）。
  DnsDerivation derivationA = await deriveDnsServer(
    config: config,
    profile: profile,
    domain: domain,
    queryType: 'A',
    rulesetMatcher: rulesetMatcher,
  );
  checkCancel();
  DnsDerivation derivationAaaa = await deriveDnsServer(
    config: config,
    profile: profile,
    domain: domain,
    queryType: 'AAAA',
    rulesetMatcher: rulesetMatcher,
  );
  checkCancel();

  // fallback 卡在回包上：实测直连 DoH 回包，再带回包重推导。
  // 回包查询本身在下面作为实测步骤展示（若所选就是直连
  // DoH 则复用同一次应答，不重复查）。
  DnsMeasuredAnswer? directProbe;
  String? directProbeNote;
  if (derivationA.fallbackPending) {
    final DnsServerInfo? direct = servers['dns-direct'];
    if (direct != null && direct.isDoh) {
      directProbe = await resolve(DnsMeasureRequest(
        kind: DnsMeasureKind.dohDirect,
        domain: domain,
        serverHost: direct.server,
        serverPath: direct.path ?? '/dns-query',
      ));
      checkCancel();
      if (directProbe.addresses.isNotEmpty) {
        derivationA = await deriveDnsServer(
          config: config,
          profile: profile,
          domain: domain,
          queryType: 'A',
          responseIps: directProbe.addresses,
          rulesetMatcher: rulesetMatcher,
        );
        checkCancel();
      } else {
        directProbeNote = '直连回包实测失败'
            '（${directProbe.error ?? '无应答'}），fallback 条件仍无法判定';
      }
    }
  }

  final bool sameServer = derivationA.rejected == derivationAaaa.rejected &&
      derivationA.serverTag == derivationAaaa.serverTag;
  steps.add(DnsTraceStep(
    title: 'DNS 规则与服务器',
    evidence: DnsTraceEvidence.derived,
    detail: <String>[
      _derivationLine(derivationA, servers, profile),
      if (!sameServer) _derivationLine(derivationAaaa, servers, profile),
      if (sameServer) 'AAAA 查询选同一台服务器',
      '按实际编译配置的 dns.rules 自上而下推导；内核执行时'
          '还受 DNS 缓存影响，这里看不到缓存命中情况',
      if (directProbeNote != null) directProbeNote,
    ].join('\n'),
    trailing: (derivationA.certain && derivationAaaa.certain) ? '确定' : '候选',
    ok: derivationA.rejected ? false : null,
  ));

  // ②a 实测：系统解析器（应用实际拿到的答案）。
  final DnsMeasuredAnswer systemAnswer = await resolve(DnsMeasureRequest(
    kind: DnsMeasureKind.system,
    domain: domain,
  ));
  checkCancel();
  steps.add(DnsTraceStep(
    title: '实测解析 · 系统解析器',
    evidence: DnsTraceEvidence.measured,
    detail: <String>[
      if (systemAnswer.addresses.isNotEmpty)
        '$domain → ${systemAnswer.addresses.join('、')}'
      else
        '解析失败：${systemAnswer.error ?? '无结果'}',
      if (systemAnswer.addresses.isNotEmpty && systemAnswer.error != null)
        '部分失败：${systemAnswer.error}',
      connected
          ? '路径：本应用的系统解析请求经 TUN 被内核 DNS 接管，'
              '这是应用实际会拿到的答案（可能是 FakeIP）'
          : '路径：未连接，走设备系统 DNS 直连解析，'
              '不代表连接后的解析结果',
    ].join('\n'),
    trailing: systemAnswer.ms != null ? '${systemAnswer.ms} ms' : '',
    ok: systemAnswer.addresses.isNotEmpty,
  ));

  // ②b 实测：所选 DoH 服务器直查（A 推导为准）。
  DnsMeasuredAnswer? dohAnswer;
  final DnsServerInfo? chosen =
      derivationA.rejected ? null : servers[derivationA.serverTag];
  if (derivationA.rejected) {
    steps.add(const DnsTraceStep(
      title: '实测解析 · 所选服务器',
      evidence: DnsTraceEvidence.unknown,
      detail: '推导结果是拒绝解析，没有服务器可直查；'
          '系统解析器那一步若也失败，互相印证',
    ));
  } else if (chosen == null || !chosen.isDoh) {
    steps.add(DnsTraceStep(
      title: '实测解析 · 所选服务器',
      evidence: DnsTraceEvidence.unknown,
      detail: switch (chosen?.type) {
        'fakeip' => '所选是 FakeIP 合成地址，没有真实服务器应答可查；'
            '看上一步系统解析拿到的地址是否落在 FakeIP 网段即可印证',
        'local' => '所选是平台本地解析器，应用层没有直查它的接口；'
            '系统解析器那一步就是它的实际应答',
        _ => '所选服务器不是 DoH（type=${chosen?.type ?? '未知'}），'
            '本地没有直查它的方式，未实测',
      },
    ));
  } else if (chosen.tag == 'dns-direct' && directProbe != null) {
    dohAnswer = directProbe;
    steps.add(_dohStep(
      domain: domain,
      answer: dohAnswer,
      pathNote: '路径：直连查询 ${chosen.server}（绕过内核规则，'
          '只验证该服务器本身的应答；与 fallback 回包探测是同一次查询）',
    ));
  } else if (chosen.tag == 'dns-remote' && !connected && !profile.finalDirect) {
    steps.add(DnsTraceStep(
      title: '实测解析 · 所选服务器',
      evidence: DnsTraceEvidence.unknown,
      detail: '所选是远程 DoH ${chosen.server}，连接后经出口池发出；'
          '当前未连接，为避免把查询明文直连发出去冒充远程解析，未实测。'
          '连接后再追踪可经混合入站实测',
    ));
  } else if (chosen.tag == 'dns-remote' &&
      !profile.finalDirect &&
      profile.mixedPort <= 0) {
    steps.add(const DnsTraceStep(
      title: '实测解析 · 所选服务器',
      evidence: DnsTraceEvidence.unknown,
      detail: '混合入站端口未开启，无法经出口池查询远程 DoH，未实测',
    ));
  } else {
    // 直连场景的远程 DoH 本来就不经代理发出（无 detour），
    // 直连查询就是它的真实路径；其余远程 DoH 必须经混合
    // 入站指定池用户，出口才与内核 DNS 的 detour 一致。
    final bool viaMixed = chosen.tag == 'dns-remote' && !profile.finalDirect;
    final ExitPool? finalPool = profile.finalDirect
        ? null
        : profile.poolById(profile.finalPoolId) ??
            (profile.pools.isNotEmpty ? profile.pools.first : null);
    dohAnswer = await resolve(DnsMeasureRequest(
      kind: viaMixed ? DnsMeasureKind.dohViaMixed : DnsMeasureKind.dohDirect,
      domain: domain,
      serverHost: chosen.server,
      serverPath: chosen.path ?? '/dns-query',
      mixedPort: profile.mixedPort,
      username: viaMixed && finalPool != null
          ? probeUsernameForPool(finalPool.id)
          : kLocalProxyUsername,
    ));
    checkCancel();
    steps.add(_dohStep(
      domain: domain,
      answer: dohAnswer,
      pathNote: viaMixed
          ? '路径：经混合入站${finalPool != null ? '指定池「${finalPool.name}」用户' : '普通用户'}'
              '查询 ${chosen.server}，出口与内核 DNS 的 detour 一致；'
              '这是绕过内核 DNS 规则对该服务器的直查，不等于内核本次解析'
          : chosen.tag == 'dns-remote'
              ? '路径：当前是直连场景，远程 DoH 本来就不经代理发出，'
                  '直连查询 ${chosen.server} 就是它的真实路径'
                  '（仍绕过内核 DNS 规则，只验证该服务器本身的应答）'
              : '路径：直连查询 ${chosen.server}（绕过内核规则，'
                  '只验证该服务器本身的应答）',
    ));
  }

  // fallback 回包实测了但所选不是直连 DoH：单独展示回包，
  // 它是上面推导的输入，不能藏起来。
  if (directProbe != null && chosen?.tag != 'dns-direct') {
    steps.add(_dohStep(
      title: '实测解析 · 直连回包（fallback 探测）',
      domain: domain,
      answer: directProbe,
      pathNote: '路径：直连查询 ${servers['dns-direct']?.server}；'
          '内核对未分类域名会先这样探测一遍，回包是国内 / 私有地址'
          '就走直连解析。上面的规则推导已按这份回包判定',
    ));
  }

  // ③ FakeIP 判定（基于实测地址）。
  final List<String> measuredIps = _sortedAddresses(<String>[
    ...systemAnswer.addresses,
    ...?dohAnswer?.addresses,
  ]);
  if (measuredIps.isEmpty) {
    steps.add(const DnsTraceStep(
      title: 'FakeIP 判定',
      evidence: DnsTraceEvidence.unknown,
      detail: '没有实测到任何地址，无法判定是不是 FakeIP',
    ));
  } else {
    final List<String> lines = <String>[
      for (final String ip in measuredIps)
        switch (classifyFakeIp(ip, profile.dns)) {
          FakeIpClass.fake => '$ip：FakeIP（落在当前配置网段 '
              '${ip.contains(':') ? profile.dns.fakeIpInet6Range : profile.dns.fakeIpInet4Range}），'
              '是内核合成地址，真实地址在连接时由内核按域名解析',
          FakeIpClass.benchmarkRange => '$ip：在 198.18.0.0/15 基准段内，但不在当前配置的 '
              'FakeIP 网段里，疑似其它代理的 FakeIP 或旧配置残留',
          FakeIpClass.real => '$ip：真实地址',
        },
    ];
    final bool anyFake = measuredIps.any(
        (String ip) => classifyFakeIp(ip, profile.dns) != FakeIpClass.real);
    steps.add(DnsTraceStep(
      title: 'FakeIP 判定',
      evidence: DnsTraceEvidence.derived,
      detail: lines.join('\n'),
      trailing: anyFake ? '含 FakeIP' : '真实 IP',
    ));
  }

  // ④ 策略 / 出口池 / 当前节点：复用匹配模拟口径。真实地址
  // （系统 + DoH 实测里的非 FakeIP）喂给 IP 类规则；全是
  // FakeIP 时模拟器自己会把 IP 规则留作未知并说明。
  final List<String> realIps = measuredIps
      .where((String ip) => classifyFakeIp(ip, profile.dns) == FakeIpClass.real)
      .toList();
  final SimOutcome outcome = await simulateCompiledConfig(
    config,
    profile,
    SimInput(
      domain: domain,
      port: 443,
      network: 'tcp',
      protocol: 'tls',
      resolvedIps: realIps.isNotEmpty ? realIps : measuredIps,
      dnsMs: systemAnswer.ms,
      dnsError: measuredIps.isEmpty ? systemAnswer.error : null,
    ),
  );
  checkCancel();
  steps.add(_exitStep(
    outcome: outcome,
    profile: profile,
    nodes: nodes,
    connected: connected,
    kernelSelectedNodeId: kernelSelectedNodeId,
    poolMembers: poolMembers,
  ));

  return DnsTraceResult(
    domain: domain,
    steps: steps,
    derivationA: derivationA,
    derivationAaaa: derivationAaaa,
    systemAnswer: systemAnswer,
    dohAnswer: dohAnswer,
    outcome: outcome,
  );
}

DnsTraceStep _dohStep({
  String title = '实测解析 · 所选 DoH 服务器',
  required String domain,
  required DnsMeasuredAnswer answer,
  required String pathNote,
}) {
  return DnsTraceStep(
    title: title,
    evidence: DnsTraceEvidence.measured,
    detail: <String>[
      if (answer.addresses.isNotEmpty)
        '$domain → ${answer.addresses.join('、')}'
      else
        '查询失败：${answer.error ?? '无应答'}',
      if (answer.cnames.isNotEmpty) 'CNAME：${answer.cnames.join('、')}',
      if (answer.addresses.isNotEmpty && answer.error != null)
        '部分失败：${answer.error}',
      pathNote,
    ].join('\n'),
    trailing: answer.ms != null ? '${answer.ms} ms' : '',
    ok: answer.addresses.isNotEmpty,
  );
}

DnsTraceStep _exitStep({
  required SimOutcome outcome,
  required RoutingProfile profile,
  required List<ProxyNode> nodes,
  required bool connected,
  required String? Function(ExitPool pool)? kernelSelectedNodeId,
  required List<ProxyNode> Function(ExitPool pool)? poolMembers,
}) {
  final String outboundTag = outcome.outboundTag;
  final tags = compileTags(profile, nodes);
  ExitPool? pool;
  for (final ExitPool p in profile.pools) {
    if (tags.poolTags[p.id] == outboundTag) pool = p;
  }
  FlowPolicy? policy;
  if (pool != null) {
    for (final FlowPolicy p in profile.policies) {
      if (p.enabled && p.poolId == pool.id) {
        policy = p;
        break;
      }
    }
  }

  final List<String> lines = <String>[];
  final SimRuleStep? hit = outcome.hit;
  lines.add(hit == null
      ? '无路由规则命中，落到兜底 route.final'
      : '命中第 ${hit.index + 1} 条路由规则'
          '${hit.detail.isEmpty ? '' : '（${hit.detail}）'}');
  if (!outcome.certain) {
    lines.add('更靠前有本地无法判定的规则 '
        '${outcome.unknownBefore.map((SimRuleStep s) => '#${s.index + 1}').join('、')}，'
        '真实连接可能先命中它们，这是候选结果');
  }
  lines.addAll(outcome.notes);

  bool? ok;
  switch (outboundTag) {
    case 'direct':
      lines.add('最终出口：直连（不经代理）');
    case 'reject':
      lines.add('最终出口：拦截（连接会被拒绝）');
      ok = false;
    case 'hijack-dns':
      lines.add('最终出口：DNS 劫持（由内核 DNS 模块处理）');
    default:
      if (policy != null) {
        lines.add('策略「${policy.name}」· 分类「${policy.flowClass.name}」');
      }
      if (pool != null) {
        lines.add('出口池「${pool.name}」');
        final List<ProxyNode> members =
            poolMembers?.call(pool) ?? const <ProxyNode>[];
        ProxyNode? byId(String? id) {
          if (id == null) return null;
          for (final ProxyNode n in members) {
            if (n.id == id) return n;
          }
          return null;
        }

        final String? kernelId = kernelSelectedNodeId?.call(pool);
        final ProxyNode? kernelNode = byId(kernelId);
        final ProxyNode? manualNode =
            byId(policy?.selectedNodeId ?? pool.selectedNodeId);
        if (kernelNode != null) {
          lines.add('当前节点：${kernelNode.name}（内核上报的组内选中）');
        } else if (manualNode != null) {
          lines.add('当前节点：${manualNode.name}（手动指定'
              '${connected ? '，内核尚未上报确认' : '，未连接'}）');
        } else if (members.isEmpty) {
          lines.add('当前节点：出口池无可用成员，连接会失败');
          ok = false;
        } else {
          lines.add(connected
              ? '当前节点：由内核在池内自动选择，本地未拿到上报，不猜具体节点'
              : '当前节点：未连接，连接后由内核在池内选择');
        }
      } else {
        final String? nodeId = tags.tagToNodeId[outboundTag];
        ProxyNode? node;
        for (final ProxyNode n in nodes) {
          if (n.id == nodeId) node = n;
        }
        lines.add(node != null
            ? '最终出口：策略直达节点 ${node.name}'
            : '最终出口：$outboundTag（本地无法映射到池 / 节点）');
      }
  }
  lines.add('判定按 TCP 443 / TLS、实际编译的 route.rules 进行，'
      '与匹配模拟同一口径；IP 类规则按上面的实测真实地址判定');
  return DnsTraceStep(
    title: '策略与最终出口',
    evidence: DnsTraceEvidence.derived,
    detail: lines.join('\n'),
    trailing: outcome.certain ? '确定' : '候选',
    ok: ok,
  );
}
