/// 自建节点（手动填写服务器参数的节点）的字段注册表、草稿与校验。
///
/// 借鉴 AsteriskBOX 出站编辑器的结构：协议注册表（registry）+
/// 每协议一份字段规格（field spec：种类 / 必填 / 可选项 / 显示
/// 条件）+ 条件组草稿保留（切走再切回，填过的值还在；保存时只
/// 写当前生效的那一组）+ 只校验看得见的必填项。字段最终映射到
/// 现有的 [ProxyNode] 类型字段与 `options` 键，键名与取值全部
/// 来自 parsers.dart 实际写入、compiler.dart 实际消费的集合，
/// 不发明新键：编译器不消费的字段（例如 HTTP 的 version/path）
/// 这里就不提供，免得填了不生效。
///
/// 保存前三层校验（[validateSelfBuiltDraft]）：
///   1. 字段层：看得见的必填项、格式、取值范围；
///   2. 节点层：名称唯一、跨字段冲突、当前内核不支持的组合、
///      [ProxyNode.isCompilableExit] / [nodeCredentialError]；
///   3. 编译层：把节点放进一个最小出口池，整包跑
///      [validateCompileInputs] + [compileConfigWithWarnings]，
///      任何 error 或「静默降级」warning 都拦下，不让保存出一个
///      内核用不了或会被悄悄改样的节点。
library;

import 'dart:convert' show base64, jsonEncode;

import 'compiler.dart';
import 'models.dart';
import 'parsers.dart' show guessRegion, normalizeServerPorts, stableNodeId;

// ---------------------------------------------------------------------------
// 字段规格（field spec）
// ---------------------------------------------------------------------------

/// 编辑器里一个字段的输入种类。
enum SelfBuiltFieldKind {
  text,
  password,
  integer,
  boolean,
  select,
  textList,
  keyValue,
  multiline,
}

/// 表单分区。顺序即界面顺序；[advanced] 在界面上可折叠。
enum SelfBuiltSection {
  basics('基本信息', '先给节点起个名字，再填服务器地址和端口。'),
  protocol('协议参数', '这个协议连接时要用的凭据和专属设置，照着服务商给的参数填。'),
  tls('加密连接（TLS）', '决定连接外面要不要再套一层加密、证书怎么验。'),
  transport('传输方式', '数据用什么方式送到服务器，要和服务器端的设置一致。'),
  advanced('更多设置', '一般不用改；服务商特别说明时才需要动这里。');

  const SelfBuiltSection(this.title, this.description);

  final String title;
  final String description;
}

/// 显示条件：[fieldId] 的草稿值落在 [values] 里才显示。
/// 布尔字段在草稿里存 'true' / 'false'，所以「关着才显示」
/// 写成 values = {'false'}。
class SelfBuiltFieldCondition {
  const SelfBuiltFieldCondition(this.fieldId, this.values);

  final String fieldId;
  final Set<String> values;

  bool matches(SelfBuiltNodeDraft draft) =>
      values.contains(draft.text(fieldId));
}

/// 下拉选项：[value] 是存进草稿/options 的原值，[label] 是界面
/// 上给人看的话。
class SelfBuiltFieldOption {
  const SelfBuiltFieldOption(this.value, this.label);

  final String value;
  final String label;
}

/// 一个字段的完整规格。界面只按规格渲染，不写协议专属分支。
class SelfBuiltFieldSpec {
  const SelfBuiltFieldSpec({
    required this.id,
    required this.label,
    required this.help,
    required this.section,
    this.kind = SelfBuiltFieldKind.text,
    this.required = false,
    this.options = const <SelfBuiltFieldOption>[],
    this.conditions = const <SelfBuiltFieldCondition>[],
    this.hint,
    this.defaultValue = '',
    this.secret = false,
    this.locked = false,
    this.minValue,
    this.maxValue,
  });

  /// 草稿键。多数与 options 键同名；虚拟字段（tls 开关的
  /// insecureMode、ss 的 pluginMode 等）在 buildNode 时映射。
  final String id;

  /// 界面标签（必填项界面会自动加 *）。
  final String label;

  /// 大白话说明：这项是干什么的、什么时候填、留空会怎样。
  final String help;

  final SelfBuiltSection section;
  final SelfBuiltFieldKind kind;

  /// 必填。只在字段看得见时校验（条件组关着就不拦）。
  final bool required;

  /// select 的可选项。
  final List<SelfBuiltFieldOption> options;

  /// 全部满足才显示；空 = 一直显示。
  final List<SelfBuiltFieldCondition> conditions;

  /// 输入框里的示例占位。
  final String? hint;

  /// 新建草稿时的默认值（布尔存 'true' / 'false'）。
  final String defaultValue;

  /// 凭据类字段：界面默认遮住显示。
  final bool secret;

  /// 锁定不可改（如 Trojan 等协议的 TLS 必须开）。
  final bool locked;

  /// integer 的取值范围（含）。
  final int? minValue;
  final int? maxValue;

  bool isVisible(SelfBuiltNodeDraft draft) =>
      conditions.every((SelfBuiltFieldCondition c) => c.matches(draft));
}

/// 协议的 TLS 形态：没有 / 可选开关 / 必须开（锁定）。
enum SelfBuiltTlsMode { none, optional, mandatory }

/// 一个协议的完整规格：注册表里的一项。
class SelfBuiltProtocolSpec {
  const SelfBuiltProtocolSpec({
    required this.protocol,
    required this.label,
    required this.summary,
    required this.defaultPort,
    required this.tlsMode,
    required this.fields,
  });

  final ProxyProtocol protocol;

  /// 界面上的协议名，如 `VLESS`。
  final String label;

  /// 大白话：这是什么、什么时候选它。
  final String summary;

  final int defaultPort;
  final SelfBuiltTlsMode tlsMode;

  /// 全部字段规格（按分区顺序排列）。
  final List<SelfBuiltFieldSpec> fields;

  SelfBuiltFieldSpec? fieldById(String id) {
    for (final SelfBuiltFieldSpec f in fields) {
      if (f.id == id) return f;
    }
    return null;
  }

  List<SelfBuiltFieldSpec> visibleFields(SelfBuiltNodeDraft draft) =>
      fields.where((SelfBuiltFieldSpec f) => f.isVisible(draft)).toList();

  List<SelfBuiltFieldSpec> visibleFieldsIn(
    SelfBuiltSection section,
    SelfBuiltNodeDraft draft,
  ) =>
      visibleFields(draft)
          .where((SelfBuiltFieldSpec f) => f.section == section)
          .toList();
}

// ---------------------------------------------------------------------------
// 注册表（registry）：九个协议，顺序即界面顺序
// ---------------------------------------------------------------------------

abstract final class SelfBuiltNodeRegistry {
  /// 支持自建的九个协议。
  static const List<ProxyProtocol> protocols = <ProxyProtocol>[
    ProxyProtocol.vless,
    ProxyProtocol.vmess,
    ProxyProtocol.trojan,
    ProxyProtocol.shadowsocks,
    ProxyProtocol.hysteria2,
    ProxyProtocol.tuic,
    ProxyProtocol.anytls,
    ProxyProtocol.socks,
    ProxyProtocol.http,
  ];

  static bool supports(ProxyProtocol protocol) => protocols.contains(protocol);

  static final Map<ProxyProtocol, SelfBuiltProtocolSpec> _cache =
      <ProxyProtocol, SelfBuiltProtocolSpec>{};

  /// 取协议规格；不支持的协议（WireGuard / Hysteria v1 / 未知）
  /// 抛 [ArgumentError]，界面应先用 [supports] 判断并明说。
  static SelfBuiltProtocolSpec specFor(ProxyProtocol protocol) {
    return _cache.putIfAbsent(protocol, () => _createSpec(protocol));
  }

  static List<SelfBuiltProtocolSpec> get specs =>
      protocols.map(specFor).toList();
}

// 常用条件
SelfBuiltFieldCondition _on(String fieldId) =>
    SelfBuiltFieldCondition(fieldId, const <String>{'true'});

SelfBuiltFieldCondition _eq(String fieldId, Set<String> values) =>
    SelfBuiltFieldCondition(fieldId, values);

final List<SelfBuiltFieldCondition> _tlsOn = <SelfBuiltFieldCondition>[
  _on('tls'),
];

SelfBuiltFieldSpec _f(
  String id,
  String label,
  String help, {
  SelfBuiltSection section = SelfBuiltSection.protocol,
  SelfBuiltFieldKind kind = SelfBuiltFieldKind.text,
  bool required = false,
  List<SelfBuiltFieldOption> options = const <SelfBuiltFieldOption>[],
  List<SelfBuiltFieldCondition> conditions = const <SelfBuiltFieldCondition>[],
  String? hint,
  String defaultValue = '',
  bool secret = false,
  bool locked = false,
  int? minValue,
  int? maxValue,
}) =>
    SelfBuiltFieldSpec(
      id: id,
      label: label,
      help: help,
      section: section,
      kind: kind,
      required: required,
      options: options,
      conditions: conditions,
      hint: hint,
      defaultValue: defaultValue,
      secret: secret,
      locked: locked,
      minValue: minValue,
      maxValue: maxValue,
    );

SelfBuiltFieldSpec _select(
  String id,
  String label,
  String help,
  List<SelfBuiltFieldOption> options, {
  SelfBuiltSection section = SelfBuiltSection.protocol,
  bool required = false,
  List<SelfBuiltFieldCondition> conditions = const <SelfBuiltFieldCondition>[],
  String defaultValue = '',
}) =>
    _f(
      id,
      label,
      help,
      section: section,
      kind: SelfBuiltFieldKind.select,
      required: required,
      options: options,
      conditions: conditions,
      defaultValue: defaultValue,
    );

List<SelfBuiltFieldOption> _opts(List<(String, String)> pairs) =>
    pairs.map((p) => SelfBuiltFieldOption(p.$1, p.$2)).toList();

/// 所有协议共用的基本信息字段。
List<SelfBuiltFieldSpec> _basicFields() => <SelfBuiltFieldSpec>[
      _f(
        'name',
        '节点名称',
        '给这个节点起的名字，列表和出口池里都显示它。不能和已有节点重名，'
            '也别起得像「剩余流量」「到期时间」——那种名字会被当成订阅信息节点排除出出口池。',
        section: SelfBuiltSection.basics,
        required: true,
        hint: '例如：家里服务器 / 香港自建',
      ),
      _f(
        'server',
        '服务器地址',
        '服务器的域名或 IP，只填地址本身，不要带 https://、不要带端口和路径。'
            'IPv6 地址直接填，不要加方括号。',
        section: SelfBuiltSection.basics,
        required: true,
        hint: '例如：hk.example.com 或 203.0.113.10',
      ),
      _f(
        'port',
        '端口',
        '服务器上这个协议监听的端口，填 1–65535 的数字，要和服务器端一致。',
        section: SelfBuiltSection.basics,
        kind: SelfBuiltFieldKind.integer,
        required: true,
        minValue: 1,
        maxValue: 65535,
        hint: '例如：443',
      ),
      _f(
        'region',
        '地区代码',
        '两个字母的地区代码（如 HK / JP / US），用来在列表里分组、被出口池按地区挑中。'
            '新建时留空会按名称猜；编辑时留空就是未知地区。',
        section: SelfBuiltSection.basics,
        hint: '例如：HK',
      ),
    ];

SelfBuiltFieldSpec _uuidField() => _f(
      'uuid',
      'UUID',
      '服务器发给你的用户 ID，一串带连字符的十六进制，要完整复制，少一位都连不上。',
      required: true,
      secret: true,
      hint: '例如：123e4567-e89b-12d3-a456-426614174000',
    );

SelfBuiltFieldSpec _passwordField({bool required = true, String? help}) => _f(
      'password',
      '密码',
      help ?? '连接这个节点要用的密码，照服务商给的原样填，不要自己改。',
      kind: SelfBuiltFieldKind.password,
      required: required,
      secret: true,
    );

SelfBuiltFieldSpec _usernameField() => _f(
      'username',
      '用户名',
      '服务器要求登录时填；不需要登录就和密码一起留空。填了用户名就必须同时填密码，反过来也一样。',
      hint: '没有就留空',
    );

SelfBuiltFieldSpec _packetEncodingField() => _select(
      'packetEncoding',
      'UDP 打包方式（packetEncoding）',
      'UDP 流量怎么打包送过去，要和服务器一致。不确定就选「跟随默认」，'
          '只有服务商明确写了 xudp 或 packetaddr 时才改。',
      _opts(const <(String, String)>[
        ('', '跟随默认（不指定）'),
        ('xudp', 'xudp'),
        ('packetaddr', 'packetaddr'),
      ]),
      section: SelfBuiltSection.advanced,
    );

/// TLS 分区主字段。[mandatory] 时开关锁定为开；[allowReality]
/// 的协议多一个 REALITY 开关和它的两个参数。
List<SelfBuiltFieldSpec> _tlsFields({
  required bool mandatory,
  required bool allowReality,
  String switchLabel = '开启 TLS 加密',
  String switchHelp = '在连接外面套一层 TLS 加密。要和服务器一致：服务器开了 TLS 这里就要开，'
      '服务器没开这里开了也连不上。',
}) {
  return <SelfBuiltFieldSpec>[
    _f(
      'tls',
      switchLabel,
      mandatory ? '这个协议本身就靠 TLS 加密，必须开，不能关。下面是证书相关的设置。' : switchHelp,
      section: SelfBuiltSection.tls,
      kind: SelfBuiltFieldKind.boolean,
      defaultValue: mandatory ? 'true' : 'false',
      locked: mandatory,
    ),
    _f(
      'sni',
      'SNI（证书域名）',
      '握手时报给服务器的域名，用来对上证书。留空就用服务器地址；'
          '服务器地址是 IP、或用了 CDN 优选 IP 时，通常要填服务商给的域名。',
      section: SelfBuiltSection.tls,
      conditions: _tlsOn,
      hint: '留空用服务器地址',
    ),
    _f(
      'disableSni',
      '不发送 SNI',
      '握手时不报域名。极少数服务器要求这样；开了以后上面填的 SNI 就不会发出去，'
          '证书也可能对不上。一般保持关闭。',
      section: SelfBuiltSection.tls,
      kind: SelfBuiltFieldKind.boolean,
      conditions: _tlsOn,
      defaultValue: 'false',
    ),
    _select(
      'insecureMode',
      '证书校验',
      '证书对不上时怎么办。「严格校验」最安全；「跳过校验」能连上自签名/过期证书的服务器，'
          '但更容易被中间人冒充，只在服务商明确让开时才选。',
      _opts(const <(String, String)>[
        ('', '跟随全局设置'),
        ('false', '严格校验（推荐）'),
        ('true', '跳过校验（不安全）'),
      ]),
      section: SelfBuiltSection.tls,
      conditions: _tlsOn,
    ),
    if (allowReality) ...<SelfBuiltFieldSpec>[
      _f(
        'realityEnabled',
        '使用 REALITY',
        'REALITY 是把连接伪装成访问正常网站的加密方式，服务器端配了 REALITY 才开，'
            '开了就要填下面的公钥。普通 TLS 节点不要开。',
        section: SelfBuiltSection.tls,
        kind: SelfBuiltFieldKind.boolean,
        conditions: _tlsOn,
        defaultValue: 'false',
      ),
      _f(
        'realityPublicKey',
        'REALITY 公钥',
        '服务器给的 REALITY 公钥（pbk），一串 base64，要完整复制。',
        section: SelfBuiltSection.tls,
        required: true,
        secret: true,
        conditions: <SelfBuiltFieldCondition>[
          _on('tls'),
          _on('realityEnabled')
        ],
        hint: '服务商给的 pbk',
      ),
      _f(
        'realityShortId',
        'REALITY Short ID',
        '服务器给的短 ID（sid），十六进制，可以留空；给了就原样填。',
        section: SelfBuiltSection.tls,
        conditions: <SelfBuiltFieldCondition>[
          _on('tls'),
          _on('realityEnabled')
        ],
        hint: '例如：0123abcd',
      ),
    ],
  ];
}

/// TLS 的高级字段（ALPN / 指纹 / 证书固定 / ECH），进「更多设置」。
List<SelfBuiltFieldSpec> _tlsAdvancedFields() {
  final List<SelfBuiltFieldCondition> echOn = <SelfBuiltFieldCondition>[
    _on('tls'),
    _eq('realityEnabled', const <String>{'false'}),
    _on('echEnabled'),
  ];
  return <SelfBuiltFieldSpec>[
    _f(
      'alpn',
      'ALPN',
      '握手时协商的应用层协议，逗号分隔（如 h2, http/1.1）。留空由内核按传输方式自动选，'
          '一般不用填；填错会导致服务器拒绝连接。',
      section: SelfBuiltSection.advanced,
      kind: SelfBuiltFieldKind.textList,
      conditions: _tlsOn,
      hint: '例如：h2, http/1.1',
    ),
    _select(
      'fingerprint',
      'TLS 指纹伪装（uTLS）',
      '让握手看起来像某个浏览器。REALITY 节点默认用 chrome；普通节点留空即可，'
          '服务商写了 fp 时按它选。',
      _opts(const <(String, String)>[
        ('', '不伪装（REALITY 时默认 chrome）'),
        ('chrome', 'chrome'),
        ('firefox', 'firefox'),
        ('edge', 'edge'),
        ('safari', 'safari'),
        ('ios', 'ios'),
        ('android', 'android'),
        ('360', '360'),
        ('qq', 'qq'),
        ('random', 'random（随机）'),
        ('randomized', 'randomized（随机化）'),
      ]),
      section: SelfBuiltSection.advanced,
      conditions: _tlsOn,
    ),
    _f(
      'certPinSha256',
      '证书指纹固定（pinSHA256）',
      '把服务器证书钉死：只有指纹对得上才连，防冒充。填服务商给的 SHA-256 指纹'
          '（64 位十六进制或 base64），多个用逗号分隔。REALITY 节点不用填。',
      section: SelfBuiltSection.advanced,
      kind: SelfBuiltFieldKind.textList,
      conditions: <SelfBuiltFieldCondition>[
        _on('tls'),
        _eq('realityEnabled', const <String>{'false'}),
      ],
      hint: '没有就留空',
    ),
    _f(
      'tlsCertificate',
      '自带 CA 证书（PEM）',
      '服务器用自签名证书时，把它的 CA 证书整段粘进来，校验就能通过、不用跳过校验。'
          '和上面的指纹固定只能选一个。',
      section: SelfBuiltSection.advanced,
      kind: SelfBuiltFieldKind.multiline,
      conditions: <SelfBuiltFieldCondition>[
        _on('tls'),
        _eq('realityEnabled', const <String>{'false'}),
      ],
      hint: '-----BEGIN CERTIFICATE----- …',
    ),
    _f(
      'echEnabled',
      '使用 ECH',
      'ECH 把握手里的域名也加密起来，防 SNI 被看。服务器支持 ECH 才开；'
          '和 REALITY 不能同时用。',
      section: SelfBuiltSection.advanced,
      kind: SelfBuiltFieldKind.boolean,
      conditions: <SelfBuiltFieldCondition>[
        _on('tls'),
        _eq('realityEnabled', const <String>{'false'}),
      ],
      defaultValue: 'false',
    ),
    _f(
      'echConfig',
      'ECH 配置',
      '服务商给的 ECH 配置（PEM 或 base64）。留空则通过 DNS 查询获取。',
      section: SelfBuiltSection.advanced,
      kind: SelfBuiltFieldKind.multiline,
      conditions: echOn,
      hint: '没有就留空',
    ),
    _f(
      'echQueryServerName',
      'ECH 查询域名',
      '通过 DNS 查 ECH 配置时用的域名，留空用 SNI/服务器地址。',
      section: SelfBuiltSection.advanced,
      conditions: echOn,
      hint: '没有就留空',
    ),
  ];
}

/// 传输方式分区（VMess / VLESS / Trojan）。
List<SelfBuiltFieldSpec> _transportFields() {
  final List<SelfBuiltFieldCondition> wsLike = <SelfBuiltFieldCondition>[
    _eq('transportType', const <String>{'ws', 'httpupgrade'}),
  ];
  final List<SelfBuiltFieldCondition> wsOnly = <SelfBuiltFieldCondition>[
    _eq('transportType', const <String>{'ws'}),
  ];
  final List<SelfBuiltFieldCondition> httpOnly = <SelfBuiltFieldCondition>[
    _eq('transportType', const <String>{'http'}),
  ];
  return <SelfBuiltFieldSpec>[
    _select(
      'transportType',
      '传输方式',
      '数据送到服务器的方式，要和服务器端一致。直连选 TCP；套了 CDN 的节点多半是 '
          'WebSocket 或 HTTPUpgrade；服务商写了 grpc 就选 gRPC。'
          '切换时各方式填过的内容会保留，切回来还在。',
      _opts(const <(String, String)>[
        ('tcp', 'TCP（直连）'),
        ('ws', 'WebSocket'),
        ('grpc', 'gRPC'),
        ('http', 'HTTP（h2）'),
        ('httpupgrade', 'HTTPUpgrade'),
        ('quic', 'QUIC'),
      ]),
      section: SelfBuiltSection.transport,
      defaultValue: 'tcp',
    ),
    _f(
      'wsPath',
      '路径（Path）',
      '请求路径，要和服务器一致，通常以 / 开头。留空按 / 处理。',
      section: SelfBuiltSection.transport,
      conditions: wsLike,
      hint: '例如：/ws',
      defaultValue: '/',
    ),
    _f(
      'wsHost',
      'Host（伪装域名）',
      '请求里报的 Host 域名，套 CDN 时填 CDN 绑定的域名。留空用服务器地址。',
      section: SelfBuiltSection.transport,
      conditions: wsLike,
      hint: '例如：cdn.example.com',
    ),
    _f(
      'grpcServiceName',
      'gRPC 服务名（ServiceName）',
      '服务器端配的 gRPC 服务名，要原样填；服务器没配就留空。',
      section: SelfBuiltSection.transport,
      conditions: <SelfBuiltFieldCondition>[
        _eq('transportType', const <String>{'grpc'}),
      ],
      hint: '例如：GunService',
    ),
    _f(
      'httpPath',
      '路径（Path）',
      'HTTP 请求路径，要和服务器一致，通常以 / 开头。留空按 / 处理。',
      section: SelfBuiltSection.transport,
      conditions: httpOnly,
      hint: '例如：/h2',
      defaultValue: '/',
    ),
    _f(
      'httpHosts',
      'Host 列表（伪装域名）',
      '请求里报的 Host 域名，多个用逗号分隔。留空用服务器地址。',
      section: SelfBuiltSection.transport,
      kind: SelfBuiltFieldKind.textList,
      conditions: httpOnly,
      hint: '例如：cdn1.example.com, cdn2.example.com',
    ),
    _f(
      'wsHeaders',
      '自定义请求头（Headers）',
      '额外带的 HTTP 头，一行一个，格式「名称: 值」。一般不用填；'
          'Host 请填在上面的 Host 框里，不要在这里重复。',
      section: SelfBuiltSection.advanced,
      kind: SelfBuiltFieldKind.keyValue,
      conditions: wsLike,
      hint: '例如：User-Agent: Mozilla/5.0',
    ),
    _f(
      'httpHeaders',
      '自定义请求头（Headers）',
      '额外带的 HTTP 头，一行一个，格式「名称: 值」。一般不用填。',
      section: SelfBuiltSection.advanced,
      kind: SelfBuiltFieldKind.keyValue,
      conditions: httpOnly,
      hint: '例如：User-Agent: Mozilla/5.0',
    ),
    _f(
      'wsMaxEarlyData',
      'WebSocket 提前数据大小',
      '握手时提前塞多少字节数据（ed 参数）。服务商给了数字才填，留空不用。',
      section: SelfBuiltSection.advanced,
      kind: SelfBuiltFieldKind.integer,
      conditions: wsOnly,
      minValue: 0,
      maxValue: 1048576,
      hint: '例如：2048',
    ),
    _f(
      'wsEarlyDataHeader',
      '提前数据请求头名',
      '提前数据放在哪个请求头里，服务商写了才填（如 Sec-WebSocket-Protocol）。',
      section: SelfBuiltSection.advanced,
      conditions: wsOnly,
      hint: '没有就留空',
    ),
  ];
}

/// 多路复用（ss / vmess / vless / trojan 的高级设置）。
List<SelfBuiltFieldSpec> _multiplexFields() => <SelfBuiltFieldSpec>[
      _select(
        'multiplexMode',
        '多路复用（Mux）',
        '把多条连接合并成一条送到服务器，能减少握手，但服务器也要支持。'
            '不确定就跟随全局设置；开了 vision 的 VLESS 不能同时开这个。',
        _opts(const <(String, String)>[
          ('', '跟随全局设置'),
          ('true', '开启'),
          ('false', '关闭'),
        ]),
        section: SelfBuiltSection.advanced,
      ),
      _select(
        'multiplexProtocol',
        '多路复用协议',
        '合并连接用的协议，要和服务器一致；不确定用 h2mux。',
        _opts(const <(String, String)>[
          ('h2mux', 'h2mux'),
          ('smux', 'smux'),
          ('yamux', 'yamux'),
        ]),
        section: SelfBuiltSection.advanced,
        conditions: <SelfBuiltFieldCondition>[_on('multiplexMode')],
        defaultValue: 'h2mux',
      ),
    ];

const List<String> _shadowsocksMethods = <String>[
  '2022-blake3-aes-128-gcm',
  '2022-blake3-aes-256-gcm',
  '2022-blake3-chacha20-poly1305',
  'aes-128-gcm',
  'aes-192-gcm',
  'aes-256-gcm',
  'chacha20-ietf-poly1305',
  'xchacha20-ietf-poly1305',
  'aes-128-ctr',
  'aes-192-ctr',
  'aes-256-ctr',
  'aes-128-cfb',
  'aes-192-cfb',
  'aes-256-cfb',
  'rc4-md5',
  'chacha20-ietf',
  'xchacha20',
  'none',
];

SelfBuiltProtocolSpec _createSpec(ProxyProtocol protocol) {
  switch (protocol) {
    case ProxyProtocol.vless:
      return SelfBuiltProtocolSpec(
        protocol: protocol,
        label: 'VLESS',
        summary: '轻量、快，常配 REALITY 或 TLS+WebSocket。服务商给了 UUID 就多半是它。',
        defaultPort: 443,
        tlsMode: SelfBuiltTlsMode.optional,
        fields: <SelfBuiltFieldSpec>[
          ..._basicFields(),
          _uuidField(),
          _select(
            'flow',
            'Flow（流控）',
            'xtls-rprx-vision 是直连加速模式，只在 TCP+TLS/REALITY 时生效；'
                '切到 WebSocket/gRPC 时会自动停用（填过的值保留，切回 TCP 恢复）。'
                '服务器没开就选「不使用」。',
            _opts(const <(String, String)>[
              ('', '不使用'),
              ('xtls-rprx-vision', 'xtls-rprx-vision'),
              ('xtls-rprx-vision-udp443', 'xtls-rprx-vision-udp443'),
            ]),
            conditions: <SelfBuiltFieldCondition>[
              _eq('transportType', const <String>{'tcp'}),
              _on('tls'),
            ],
          ),
          ..._tlsFields(mandatory: false, allowReality: true),
          ..._transportFields(),
          _packetEncodingField(),
          ..._tlsAdvancedFields(),
          ..._multiplexFields(),
        ],
      );
    case ProxyProtocol.vmess:
      return SelfBuiltProtocolSpec(
        protocol: protocol,
        label: 'VMess',
        summary: '老牌协议，常配 WebSocket+TLS 套 CDN。服务商给了 UUID 和 alterId 就多半是它。',
        defaultPort: 443,
        tlsMode: SelfBuiltTlsMode.optional,
        fields: <SelfBuiltFieldSpec>[
          ..._basicFields(),
          _uuidField(),
          _select(
            'security',
            '加密方式',
            'VMess 本身的加密算法，要和服务器一致；不确定选 auto，内核自己挑。',
            _opts(const <(String, String)>[
              ('auto', 'auto（自动）'),
              ('aes-128-gcm', 'aes-128-gcm'),
              ('chacha20-poly1305', 'chacha20-poly1305'),
              ('none', 'none（不加密）'),
              ('zero', 'zero'),
            ]),
            defaultValue: 'auto',
          ),
          _f(
            'alterId',
            'Alter ID',
            '老版本 VMess 的额外 ID。现在基本都填 0；服务商给了别的数字才改。',
            kind: SelfBuiltFieldKind.integer,
            minValue: 0,
            maxValue: 65535,
            defaultValue: '0',
          ),
          _f(
            'globalPadding',
            '全局填充（globalPadding）',
            '给数据包加随机填充做伪装，服务器开了才开，一般保持关闭。',
            section: SelfBuiltSection.advanced,
            kind: SelfBuiltFieldKind.boolean,
            defaultValue: 'false',
          ),
          _f(
            'authenticatedLength',
            '认证长度（authenticatedLength）',
            '一种防探测的包长处理，服务器开了才开，一般保持关闭。',
            section: SelfBuiltSection.advanced,
            kind: SelfBuiltFieldKind.boolean,
            defaultValue: 'false',
          ),
          ..._tlsFields(mandatory: false, allowReality: true),
          ..._transportFields(),
          _packetEncodingField(),
          ..._tlsAdvancedFields(),
          ..._multiplexFields(),
        ],
      );
    case ProxyProtocol.trojan:
      return SelfBuiltProtocolSpec(
        protocol: protocol,
        label: 'Trojan',
        summary: '把流量伪装成正常 HTTPS，靠密码登录。服务商只给了密码和域名就多半是它。',
        defaultPort: 443,
        tlsMode: SelfBuiltTlsMode.mandatory,
        fields: <SelfBuiltFieldSpec>[
          ..._basicFields(),
          _passwordField(),
          ..._tlsFields(mandatory: true, allowReality: true),
          ..._transportFields(),
          ..._tlsAdvancedFields(),
          ..._multiplexFields(),
        ],
      );
    case ProxyProtocol.shadowsocks:
      return SelfBuiltProtocolSpec(
        protocol: protocol,
        label: 'Shadowsocks',
        summary: '经典轻量协议，靠加密方式+密码。选 2022 开头的方法时，密码必须是服务商给的 base64 密钥。',
        defaultPort: 8388,
        tlsMode: SelfBuiltTlsMode.none,
        fields: <SelfBuiltFieldSpec>[
          ..._basicFields(),
          _select(
            'method',
            '加密方式',
            '要和服务器一致。2022-blake3 开头的是新一代，密码要填服务商给的 base64 密钥，'
                '不能自己编一个普通密码。',
            _opts(<(String, String)>[
              for (final String m in _shadowsocksMethods) (m, m),
            ]),
            required: true,
            defaultValue: 'aes-256-gcm',
          ),
          _passwordField(
            help: '连接密码。加密方式选 2022-blake3 时，这里要填服务商给的 base64 密钥原样。',
          ),
          _select(
            'pluginMode',
            '插件',
            '在 SS 外面再套一层伪装。服务商写了 obfs / v2ray-plugin / shadow-tls 才选，'
                '没写就选「不使用」。切换时各插件填过的内容会保留。',
            _opts(const <(String, String)>[
              ('', '不使用'),
              ('obfs-local', 'obfs-local（简单混淆）'),
              ('v2ray-plugin', 'v2ray-plugin'),
              ('shadow-tls', 'shadow-tls'),
            ]),
            section: SelfBuiltSection.advanced,
          ),
          _f(
            'pluginOpts',
            '插件参数',
            '插件的选项串，照服务商给的原样填，如 obfs=http;obfs-host=example.com。',
            section: SelfBuiltSection.advanced,
            conditions: <SelfBuiltFieldCondition>[
              _eq('pluginMode', const <String>{'obfs-local', 'v2ray-plugin'}),
            ],
            hint: '例如：obfs=http;obfs-host=example.com',
          ),
          _f(
            'shadowTlsHost',
            'ShadowTLS 握手域名',
            'shadow-tls 借来伪装的正常网站域名（如 www.microsoft.com），必填，'
                '要和服务器端配的一致。',
            section: SelfBuiltSection.advanced,
            required: true,
            conditions: <SelfBuiltFieldCondition>[
              _eq('pluginMode', const <String>{'shadow-tls'}),
            ],
            hint: '例如：www.microsoft.com',
          ),
          _f(
            'shadowTlsPassword',
            'ShadowTLS 密码',
            'shadow-tls 这一层的密码（和 SS 密码是两回事），服务器配了才填。',
            section: SelfBuiltSection.advanced,
            kind: SelfBuiltFieldKind.password,
            secret: true,
            conditions: <SelfBuiltFieldCondition>[
              _eq('pluginMode', const <String>{'shadow-tls'}),
            ],
          ),
          _select(
            'shadowTlsVersion',
            'ShadowTLS 版本',
            '要和服务器一致；不确定用 3。',
            _opts(const <(String, String)>[
              ('3', '3'),
              ('2', '2'),
              ('1', '1'),
            ]),
            section: SelfBuiltSection.advanced,
            conditions: <SelfBuiltFieldCondition>[
              _eq('pluginMode', const <String>{'shadow-tls'}),
            ],
            defaultValue: '3',
          ),
          ..._multiplexFields(),
        ],
      );
    case ProxyProtocol.hysteria2:
      return SelfBuiltProtocolSpec(
        protocol: protocol,
        label: 'Hysteria2',
        summary: '走 UDP/QUIC，弱网和丢包环境下快。服务商给了密码、常提「跳跃端口」就多半是它。',
        defaultPort: 443,
        tlsMode: SelfBuiltTlsMode.mandatory,
        fields: <SelfBuiltFieldSpec>[
          ..._basicFields(),
          _passwordField(),
          _f(
            'upMbps',
            '上行带宽（Mbps）',
            '告诉服务器你这边的上行大概多快，填了它会按这个速度发。留空不限制；'
                '填太大了反而容易丢包，按实际宽带填。',
            kind: SelfBuiltFieldKind.integer,
            minValue: 1,
            maxValue: 100000,
            hint: '例如：50',
          ),
          _f(
            'downMbps',
            '下行带宽（Mbps）',
            '告诉服务器你这边的下行大概多快。留空不限制；按实际宽带填。',
            kind: SelfBuiltFieldKind.integer,
            minValue: 1,
            maxValue: 100000,
            hint: '例如：200',
          ),
          _f(
            'serverPorts',
            '跳跃端口',
            '服务器在一批端口之间跳着用（防封端口）。填单个端口或范围，逗号分隔，'
                '如 20000-30000 或 443, 8443。填了以后上面的「端口」会被它代替。',
            kind: SelfBuiltFieldKind.textList,
            hint: '例如：20000-30000',
          ),
          _select(
            'obfsType',
            '混淆（obfs）',
            '给流量再套一层混淆防识别。服务商写了 salamander/gecko 才选，'
                '选了就要填混淆密码。',
            _opts(const <(String, String)>[
              ('', '不使用'),
              ('salamander', 'salamander'),
              ('gecko', 'gecko'),
            ]),
          ),
          _f(
            'obfsPassword',
            '混淆密码',
            '混淆这一层的密码，和节点密码是两回事，照服务商给的填。',
            kind: SelfBuiltFieldKind.password,
            required: true,
            secret: true,
            conditions: <SelfBuiltFieldCondition>[
              _eq('obfsType', const <String>{'salamander', 'gecko'}),
            ],
          ),
          ..._tlsFields(mandatory: true, allowReality: false),
          ..._tlsAdvancedFields(),
        ],
      );
    case ProxyProtocol.tuic:
      return SelfBuiltProtocolSpec(
        protocol: protocol,
        label: 'TUIC',
        summary: '走 UDP/QUIC，靠 UUID+密码登录。服务商同时给了 UUID 和密码就多半是它。',
        defaultPort: 443,
        tlsMode: SelfBuiltTlsMode.mandatory,
        fields: <SelfBuiltFieldSpec>[
          ..._basicFields(),
          _uuidField(),
          _passwordField(),
          _select(
            'congestionControl',
            '拥塞控制',
            '网络堵的时候怎么收发，要和服务器一致；不确定用 bbr。',
            _opts(const <(String, String)>[
              ('bbr', 'bbr'),
              ('cubic', 'cubic'),
              ('new_reno', 'new_reno'),
            ]),
            defaultValue: 'bbr',
          ),
          _select(
            'udpRelayMode',
            'UDP 转发方式',
            'UDP 流量怎么转发，要和服务器一致；不确定用 native。',
            _opts(const <(String, String)>[
              ('native', 'native'),
              ('quic', 'quic'),
            ]),
            defaultValue: 'native',
          ),
          ..._tlsFields(mandatory: true, allowReality: false),
          ..._tlsAdvancedFields(),
        ],
      );
    case ProxyProtocol.anytls:
      return SelfBuiltProtocolSpec(
        protocol: protocol,
        label: 'AnyTLS',
        summary: '把流量套进 TLS，靠密码登录，抗识别。服务商写了 anytls 就选它。',
        defaultPort: 443,
        tlsMode: SelfBuiltTlsMode.mandatory,
        fields: <SelfBuiltFieldSpec>[
          ..._basicFields(),
          _passwordField(),
          ..._tlsFields(mandatory: true, allowReality: false),
          ..._tlsAdvancedFields(),
        ],
      );
    case ProxyProtocol.socks:
      return SelfBuiltProtocolSpec(
        protocol: protocol,
        label: 'SOCKS',
        summary: '通用代理协议，常是自己搭的跳板或局域网代理。版本不确定就选 SOCKS5。',
        defaultPort: 1080,
        tlsMode: SelfBuiltTlsMode.none,
        fields: <SelfBuiltFieldSpec>[
          ..._basicFields(),
          _select(
            'version',
            'SOCKS 版本',
            '要和服务器一致。现在绝大多数是 SOCKS5；老设备/老软件才可能是 4 或 4a。'
                '注意 SOCKS 本身不加密，密码是明文发的。',
            _opts(const <(String, String)>[
              ('5', 'SOCKS5'),
              ('4', 'SOCKS4'),
              ('4a', 'SOCKS4a'),
            ]),
            required: true,
            defaultValue: '5',
          ),
          _usernameField(),
          _passwordField(
            required: false,
            help: '服务器要求登录时填，和用户名成对出现；不需要登录就一起留空。',
          ),
        ],
      );
    case ProxyProtocol.http:
      return SelfBuiltProtocolSpec(
        protocol: protocol,
        label: 'HTTP',
        summary: 'HTTP 代理，常是公司/局域网的网页代理。开了 HTTPS 开关就是加密的 HTTPS 代理。',
        defaultPort: 8080,
        tlsMode: SelfBuiltTlsMode.optional,
        fields: <SelfBuiltFieldSpec>[
          ..._basicFields(),
          _usernameField(),
          _passwordField(
            required: false,
            help: '服务器要求登录时填，和用户名成对出现；不需要登录就一起留空。'
                '没开 HTTPS 时密码是明文发的。',
          ),
          ..._tlsFields(
            mandatory: false,
            allowReality: false,
            switchLabel: '使用 HTTPS（TLS 加密）',
            switchHelp: '打开后先和代理服务器做 TLS 加密再发请求，用户名密码就不会明文跑在路上。'
                '服务器是 https 代理才开；普通 http 代理开了会连不上。'
                '端口还停在默认的 8080 时，打开会自动换成 443。',
          ),
          ..._tlsAdvancedFields(),
        ],
      );
    default:
      throw ArgumentError('自建节点不支持协议 ${protocol.wireName}');
  }
}

// ---------------------------------------------------------------------------
// 草稿（draft）：所有字段值都存字符串，条件组切走不清除
// ---------------------------------------------------------------------------

/// 一次编辑的草稿。值全部以字符串存放（布尔存 'true'/'false'），
/// 这样条件显隐、草稿保留、界面控制器共用同一份状态：
/// 把传输从 ws 切到 grpc 再切回 ws，ws 的路径/Host 还在；
/// 把 TLS 关掉再打开，SNI/REALITY 还在。保存时 [buildNode]
/// 只把当前生效的那一组写进节点，关着的那组不会带进去。
class SelfBuiltNodeDraft {
  SelfBuiltNodeDraft._(this.protocol, this.values);

  ProxyProtocol protocol;

  /// 字段 id -> 草稿值。含当前协议没有的字段（切协议保留）。
  final Map<String, String> values;

  String text(String fieldId) => values[fieldId] ?? '';

  bool boolean(String fieldId) => values[fieldId] == 'true';

  void setText(String fieldId, String value) {
    values[fieldId] = value;
  }

  void setBool(String fieldId, bool value) {
    values[fieldId] = value ? 'true' : 'false';
  }

  SelfBuiltProtocolSpec get spec => SelfBuiltNodeRegistry.specFor(protocol);

  /// 条件字段的通用默认值，保证显隐条件在任何协议下都成立。
  static Map<String, String> _conditionDefaults() => <String, String>{
        'tls': 'false',
        'realityEnabled': 'false',
        'echEnabled': 'false',
        'transportType': 'tcp',
        'pluginMode': '',
        'obfsType': '',
        'multiplexMode': '',
      };

  /// 新建草稿：套用协议规格里的默认值。
  factory SelfBuiltNodeDraft.blank(ProxyProtocol protocol) {
    final SelfBuiltProtocolSpec spec = SelfBuiltNodeRegistry.specFor(protocol);
    final Map<String, String> values = _conditionDefaults();
    for (final SelfBuiltFieldSpec f in spec.fields) {
      values[f.id] = f.defaultValue;
    }
    values['port'] = '${spec.defaultPort}';
    if (spec.tlsMode == SelfBuiltTlsMode.mandatory) values['tls'] = 'true';
    return SelfBuiltNodeDraft._(protocol, values);
  }

  /// 从已有节点还原草稿（编辑）。options 键按 parsers 写入的
  /// 形态读回；虚拟字段（insecureMode / pluginMode /
  /// realityEnabled 等）在这里推导。
  factory SelfBuiltNodeDraft.fromNode(ProxyNode node) {
    final SelfBuiltNodeDraft draft = SelfBuiltNodeDraft.blank(node.protocol);
    final Map<String, String> v = draft.values;
    String opt(String key) => node.optionString(key) ?? '';
    String listText(Object? raw, {bool portRanges = false}) {
      if (raw is List) {
        return raw
            .map((Object? e) {
              String s = '$e'.trim();
              if (portRanges) {
                final RegExpMatch? m = RegExp(r'^(\d+):(\d+)$').firstMatch(s);
                if (m != null) {
                  s = m.group(1) == m.group(2)
                      ? m.group(1)!
                      : '${m.group(1)}-${m.group(2)}';
                }
              }
              return s;
            })
            .where((String s) => s.isNotEmpty)
            .join(', ');
      }
      return raw == null ? '' : '$raw';
    }

    String headersText(String key) {
      final Object? raw = node.options[key];
      if (raw is! Map) return '';
      return raw.entries
          .map((MapEntry<dynamic, dynamic> e) => '${e.key}: ${e.value}')
          .join('\n');
    }

    v['name'] = node.name;
    v['server'] = node.server;
    v['port'] = '${node.port}';
    v['region'] = (node.region ?? '').toUpperCase();
    v['uuid'] = node.uuid ?? '';
    v['password'] = node.password ?? '';
    v['method'] = node.method ?? v['method'] ?? '';
    v['username'] = opt('username');
    v['version'] = opt('version').isEmpty ? '5' : opt('version');

    // 传输：归一化别名；xhttp 等不支持的原样保留，校验会拦并
    // 让用户切到支持的传输（切走后 xhttp 的键保存时清掉）。
    final String transport = opt('transportType').toLowerCase();
    v['transportType'] = switch (transport) {
      '' || 'raw' || 'none' => 'tcp',
      'websocket' => 'ws',
      'h2' => 'http',
      _ => transport,
    };
    v['wsPath'] = opt('wsPath').isEmpty ? '/' : opt('wsPath');
    v['wsHost'] = opt('wsHost');
    v['wsHeaders'] = headersText('wsHeaders');
    v['wsMaxEarlyData'] = node.optionInt('wsMaxEarlyData')?.toString() ?? '';
    v['wsEarlyDataHeader'] = opt('wsEarlyDataHeader');
    v['grpcServiceName'] = opt('grpcServiceName');
    v['httpPath'] = opt('httpPath').isEmpty ? '/' : opt('httpPath');
    final String httpHosts = listText(node.options['httpHosts']);
    v['httpHosts'] = httpHosts.isNotEmpty ? httpHosts : opt('httpHost');
    v['httpHeaders'] = headersText('httpHeaders');
    v['flow'] = opt('flow');
    v['packetEncoding'] = opt('packetEncoding');

    // VMess
    if (node.protocol == ProxyProtocol.vmess) {
      v['security'] = opt('security').isEmpty ? 'auto' : opt('security');
    }
    v['alterId'] = '${node.optionInt('alterId') ?? 0}';
    v['globalPadding'] = '${node.optionBool('globalPadding')}';
    v['authenticatedLength'] = '${node.optionBool('authenticatedLength')}';

    // TLS：编译器里 reality 公钥 / ECH 配置存在也会启用 TLS，
    // 草稿按同一口径推导，免得界面显示关着、实际却开着。
    final bool reality = opt('realityPublicKey').isNotEmpty;
    final bool ech =
        node.optionBool('echEnabled') || opt('echConfig').trim().isNotEmpty;
    final bool tls = draft.spec.tlsMode == SelfBuiltTlsMode.mandatory ||
        node.optionBool('tls') ||
        reality ||
        ech;
    v['tls'] = '$tls';
    v['sni'] = opt('sni');
    v['disableSni'] = '${node.optionBool('disableSni')}';
    v['insecureMode'] = node.options['insecure'] is bool
        ? '${node.optionBool('insecure')}'
        : '';
    v['alpn'] = listText(node.options['alpn']);
    v['fingerprint'] = opt('fingerprint');
    final List<String> pins = <String>[
      if (opt('certPinSha256').isNotEmpty) opt('certPinSha256'),
      if (node.options['certPinSha256List'] is List)
        for (final Object? e in node.options['certPinSha256List'] as List)
          if ('$e'.trim().isNotEmpty) '$e'.trim(),
    ];
    v['certPinSha256'] = pins.toSet().join(', ');
    v['tlsCertificate'] = opt('tlsCertificate');
    v['realityEnabled'] = '$reality';
    v['realityPublicKey'] = opt('realityPublicKey');
    v['realityShortId'] = opt('realityShortId');
    v['echEnabled'] = '$ech';
    v['echConfig'] = opt('echConfig');
    v['echQueryServerName'] = opt('echQueryServerName');

    // SS 插件 / ShadowTLS
    final bool shadowTls = node.options.containsKey('shadowTlsHost') ||
        node.options.containsKey('shadowTlsPassword') ||
        node.options.containsKey('shadowTlsVersion');
    v['pluginMode'] = shadowTls ? 'shadow-tls' : opt('plugin');
    v['pluginOpts'] = opt('pluginOpts');
    v['shadowTlsHost'] = opt('shadowTlsHost');
    v['shadowTlsPassword'] = opt('shadowTlsPassword');
    v['shadowTlsVersion'] = '${node.optionInt('shadowTlsVersion') ?? 3}';

    // Hysteria2 / TUIC
    v['upMbps'] = node.optionInt('upMbps')?.toString() ?? '';
    v['downMbps'] = node.optionInt('downMbps')?.toString() ?? '';
    v['serverPorts'] = listText(node.options['serverPorts'], portRanges: true);
    v['obfsType'] = opt('obfsType');
    v['obfsPassword'] = opt('obfsPassword');
    v['congestionControl'] =
        opt('congestionControl').isEmpty ? 'bbr' : opt('congestionControl');
    v['udpRelayMode'] =
        opt('udpRelayMode').isEmpty ? 'native' : opt('udpRelayMode');

    // 多路复用：没写 = 跟随全局，写了 true/false = 本节点说了算。
    v['multiplexMode'] = node.options['multiplexEnabled'] is bool
        ? '${node.optionBool('multiplexEnabled')}'
        : '';
    v['multiplexProtocol'] =
        opt('multiplexProtocol').isEmpty ? 'h2mux' : opt('multiplexProtocol');
    return draft;
  }

  /// 切协议：名称/服务器/同名字段（密码、UUID、TLS、传输…）
  /// 全部保留；新协议缺的字段补默认值；端口还停在旧协议默认
  /// 值时换成新协议默认，自己改过的端口不动。
  void switchProtocol(ProxyProtocol next) {
    if (next == protocol) return;
    final SelfBuiltProtocolSpec oldSpec = spec;
    final SelfBuiltProtocolSpec newSpec = SelfBuiltNodeRegistry.specFor(next);
    final String port = text('port').trim();
    protocol = next;
    for (final SelfBuiltFieldSpec f in newSpec.fields) {
      values.putIfAbsent(f.id, () => f.defaultValue);
    }
    if (newSpec.tlsMode == SelfBuiltTlsMode.mandatory) {
      values['tls'] = 'true';
    }
    if (port.isEmpty || port == '${oldSpec.defaultPort}') {
      int fallback = newSpec.defaultPort;
      // HTTP 开着 HTTPS 时默认端口是 443，不是 8080。
      if (next == ProxyProtocol.http && boolean('tls')) fallback = 443;
      values['port'] = '$fallback';
    }
  }

  bool get _tlsActive =>
      spec.tlsMode == SelfBuiltTlsMode.mandatory ||
      (spec.tlsMode == SelfBuiltTlsMode.optional && boolean('tls'));

  bool get _realityActive =>
      _tlsActive &&
      boolean('realityEnabled') &&
      (protocol == ProxyProtocol.vless ||
          protocol == ProxyProtocol.vmess ||
          protocol == ProxyProtocol.trojan);

  bool get _echActive => _tlsActive && boolean('echEnabled') && !_realityActive;

  String get _transportActive => (protocol == ProxyProtocol.vless ||
          protocol == ProxyProtocol.vmess ||
          protocol == ProxyProtocol.trojan)
      ? text('transportType').trim().toLowerCase()
      : 'tcp';

  /// 本编辑器管理的 options 键：保存时先全部清掉再按当前生效
  /// 组重写，所以关掉的组不会残留。没列在这里的键（dialerProxy、
  /// udp、ipVersion 等）原样保留，不动用户没在这里改的东西。
  static const Set<String> managedOptionKeys = <String>{
    'manual',
    'username',
    'version',
    'security',
    'alterId',
    'globalPadding',
    'authenticatedLength',
    'flow',
    'packetEncoding',
    'tls',
    'sni',
    'disableSni',
    'insecure',
    'alpn',
    'fingerprint',
    'certPinSha256',
    'certPinSha256List',
    'tlsCertificate',
    'realityPublicKey',
    'realityShortId',
    'realitySpiderX',
    'echEnabled',
    'echConfig',
    'echQueryServerName',
    'transportType',
    'wsPath',
    'wsHost',
    'wsHeaders',
    'wsMaxEarlyData',
    'wsEarlyDataHeader',
    'grpcServiceName',
    'httpPath',
    'httpHost',
    'httpHosts',
    'httpHeaders',
    'xhttpPath',
    'xhttpHost',
    'xhttpMode',
    'xhttpExtra',
    'xhttpHeaders',
    'transportRaw',
    'plugin',
    'pluginOpts',
    'shadowTlsHost',
    'shadowTlsPassword',
    'shadowTlsVersion',
    'upMbps',
    'downMbps',
    'serverPorts',
    'obfsType',
    'obfsPassword',
    'congestionControl',
    'udpRelayMode',
    'multiplexEnabled',
    'multiplexProtocol',
  };

  static Object? _cloneValue(Object? value) {
    if (value is Map) {
      return value.map((Object? k, Object? v) =>
          MapEntry<String, dynamic>(k.toString(), _cloneValue(v)));
    }
    if (value is List) return value.map(_cloneValue).toList();
    return value;
  }

  List<String> _listValue(String fieldId) => text(fieldId)
      .split(RegExp(r'[,\n]'))
      .map((String s) => s.trim())
      .where((String s) => s.isNotEmpty)
      .toList();

  Map<String, String> _headersValue(String fieldId) {
    final Map<String, String> out = <String, String>{};
    for (final String line in text(fieldId).split('\n')) {
      final String trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      final int colon = trimmed.indexOf(':');
      if (colon <= 0) continue;
      out[trimmed.substring(0, colon).trim()] =
          trimmed.substring(colon + 1).trim();
    }
    return out;
  }

  static String _pathValue(String raw) {
    final String p = raw.trim();
    if (p.isEmpty) return '/';
    return p.startsWith('/') ? p : '/$p';
  }

  /// 把草稿组装成 [ProxyNode]。编辑时传 [initial]：id 和标签
  /// 保留、未管理 options 保留；新建时 id 由内容稳定生成。
  /// 返回的节点永远是手动节点（subscriptionId 为空、
  /// options 带 manual 标记，与现有手动添加口径一致）。
  ProxyNode buildNode({ProxyNode? initial}) {
    final Map<String, dynamic> options = <String, dynamic>{
      if (initial != null)
        for (final MapEntry<String, dynamic> e in initial.options.entries)
          if (!managedOptionKeys.contains(e.key)) e.key: _cloneValue(e.value),
      'manual': true,
    };

    final String name = text('name').trim();
    String server = text('server').trim();
    if (server.startsWith('[') && server.endsWith(']')) {
      server = server.substring(1, server.length - 1);
    }
    final int port = int.tryParse(text('port').trim()) ?? 0;
    final String regionRaw = text('region').trim().toUpperCase();
    final String? region = regionRaw.isNotEmpty
        ? regionRaw
        : (initial == null ? guessRegion(name) : null);

    void putText(String key, String value) {
      if (value.trim().isNotEmpty) options[key] = value.trim();
    }

    // 协议专属
    switch (protocol) {
      case ProxyProtocol.vmess:
        options['security'] =
            text('security').trim().isEmpty ? 'auto' : text('security').trim();
        options['alterId'] = int.tryParse(text('alterId').trim()) ?? 0;
        if (boolean('globalPadding')) options['globalPadding'] = true;
        if (boolean('authenticatedLength')) {
          options['authenticatedLength'] = true;
        }
        putText('packetEncoding', text('packetEncoding'));
      case ProxyProtocol.vless:
        // flow 只在 TCP+TLS/REALITY 时写；切到 ws/grpc 自动停用，
        // 草稿里的值保留，切回 TCP 恢复。
        if (_transportActive == 'tcp' && _tlsActive) {
          putText('flow', text('flow'));
        }
        putText('packetEncoding', text('packetEncoding'));
      case ProxyProtocol.shadowsocks:
        final String pluginMode = text('pluginMode').trim();
        if (pluginMode == 'shadow-tls') {
          putText('shadowTlsHost', text('shadowTlsHost'));
          if (text('shadowTlsPassword').isNotEmpty) {
            options['shadowTlsPassword'] = text('shadowTlsPassword');
          }
          options['shadowTlsVersion'] =
              int.tryParse(text('shadowTlsVersion').trim()) ?? 3;
        } else if (pluginMode.isNotEmpty) {
          options['plugin'] = pluginMode;
          putText('pluginOpts', text('pluginOpts'));
        }
      case ProxyProtocol.hysteria2:
        final int? up = int.tryParse(text('upMbps').trim());
        final int? down = int.tryParse(text('downMbps').trim());
        if (up != null && up > 0) options['upMbps'] = up;
        if (down != null && down > 0) options['downMbps'] = down;
        final List<String> ports =
            normalizeServerPorts(_listValue('serverPorts'));
        if (ports.isNotEmpty) options['serverPorts'] = ports;
        if (text('obfsType').trim().isNotEmpty) {
          options['obfsType'] = text('obfsType').trim();
          options['obfsPassword'] = text('obfsPassword');
        }
      case ProxyProtocol.tuic:
        options['congestionControl'] = text('congestionControl').trim().isEmpty
            ? 'bbr'
            : text('congestionControl').trim();
        options['udpRelayMode'] = text('udpRelayMode').trim().isEmpty
            ? 'native'
            : text('udpRelayMode').trim();
      case ProxyProtocol.socks:
        options['version'] =
            text('version').trim().isEmpty ? '5' : text('version').trim();
        putText('username', text('username'));
      case ProxyProtocol.http:
        putText('username', text('username'));
      default:
        break;
    }

    // TLS 组：关着就整组不写（reality 公钥/ECH 配置残留会让
    // 编译器误以为 TLS 开着，所以必须清干净，靠 managed 键保证）。
    if (_tlsActive) {
      options['tls'] = true;
      putText('sni', text('sni'));
      if (boolean('disableSni')) options['disableSni'] = true;
      final String insecureMode = text('insecureMode').trim();
      if (insecureMode == 'true' || insecureMode == 'false') {
        options['insecure'] = insecureMode == 'true';
      }
      final List<String> alpn = _listValue('alpn').toSet().toList();
      if (alpn.isNotEmpty) options['alpn'] = alpn;
      putText('fingerprint', text('fingerprint'));
      if (_realityActive) {
        putText('realityPublicKey', text('realityPublicKey'));
        // parsers 在 reality 时总写 shortId（可为空串），保持一致。
        options['realityShortId'] = text('realityShortId').trim();
      } else {
        final List<String> pins = _listValue('certPinSha256').toSet().toList();
        if (pins.isNotEmpty) {
          options['certPinSha256'] = pins.first;
          if (pins.length > 1) options['certPinSha256List'] = pins;
        }
        if (text('tlsCertificate').trim().isNotEmpty) {
          options['tlsCertificate'] = text('tlsCertificate').trim();
        }
        if (_echActive) {
          options['echEnabled'] = true;
          if (text('echConfig').trim().isNotEmpty) {
            options['echConfig'] = text('echConfig').trim();
          }
          putText('echQueryServerName', text('echQueryServerName'));
        }
      }
    }
    // vless/trojan 的 security 模式串（分享链接/解析口径）。
    if (protocol == ProxyProtocol.vless || protocol == ProxyProtocol.trojan) {
      options['security'] =
          _realityActive ? 'reality' : (_tlsActive ? 'tls' : 'none');
    }

    // 传输组：只写当前选中的那一种。
    final String transport = _transportActive;
    if (transport != 'tcp' && transport.isNotEmpty) {
      options['transportType'] = transport;
      switch (transport) {
        case 'ws':
          options['wsPath'] = _pathValue(text('wsPath'));
          putText('wsHost', text('wsHost'));
          final Map<String, String> headers = _headersValue('wsHeaders');
          if (headers.isNotEmpty) options['wsHeaders'] = headers;
          final int? early = int.tryParse(text('wsMaxEarlyData').trim());
          if (early != null && early > 0) options['wsMaxEarlyData'] = early;
          putText('wsEarlyDataHeader', text('wsEarlyDataHeader'));
        case 'httpupgrade':
          options['wsPath'] = _pathValue(text('wsPath'));
          putText('wsHost', text('wsHost'));
          final Map<String, String> headers = _headersValue('wsHeaders');
          if (headers.isNotEmpty) options['wsHeaders'] = headers;
        case 'grpc':
          options['grpcServiceName'] = text('grpcServiceName').trim();
        case 'http':
          options['httpPath'] = _pathValue(text('httpPath'));
          final List<String> hosts = _listValue('httpHosts');
          if (hosts.isNotEmpty) {
            options['httpHost'] = hosts.first;
            options['httpHosts'] = hosts;
          }
          final Map<String, String> headers = _headersValue('httpHeaders');
          if (headers.isNotEmpty) options['httpHeaders'] = headers;
        default:
          break; // quic 等无参数传输
      }
    }

    // 多路复用
    const Set<ProxyProtocol> muxProtocols = <ProxyProtocol>{
      ProxyProtocol.shadowsocks,
      ProxyProtocol.vmess,
      ProxyProtocol.vless,
      ProxyProtocol.trojan,
    };
    if (muxProtocols.contains(protocol)) {
      final String mode = text('multiplexMode').trim();
      if (mode == 'true' || mode == 'false') {
        options['multiplexEnabled'] = mode == 'true';
        if (mode == 'true') {
          options['multiplexProtocol'] =
              text('multiplexProtocol').trim().isEmpty
                  ? 'h2mux'
                  : text('multiplexProtocol').trim();
        }
      }
    }

    String? orNull(String value) => value.trim().isEmpty ? null : value.trim();
    final bool needsUuid = protocol == ProxyProtocol.vless ||
        protocol == ProxyProtocol.vmess ||
        protocol == ProxyProtocol.tuic;
    final bool needsPassword =
        protocol != ProxyProtocol.vless && protocol != ProxyProtocol.vmess;
    final String id = initial?.id ??
        stableNodeId(
          'selfbuilt|${protocol.wireName}|$name|$server|$port|'
          '${text('uuid').trim()}|${text('password')}|'
          '${text('method').trim()}|${text('username').trim()}',
        );
    return ProxyNode(
      id: id,
      name: name,
      protocol: protocol,
      server: server,
      port: port,
      password: needsPassword && text('password').isNotEmpty
          ? text('password')
          : null,
      uuid: needsUuid ? orNull(text('uuid')) : null,
      method:
          protocol == ProxyProtocol.shadowsocks ? orNull(text('method')) : null,
      region: region,
      tags: initial == null ? <String>[] : List<String>.of(initial.tags),
      options: options,
    );
  }
}

// ---------------------------------------------------------------------------
// 三层校验
// ---------------------------------------------------------------------------

enum SelfBuiltValidationLayer {
  /// 看得见的必填 / 格式 / 取值。
  field,

  /// 名称唯一、跨字段冲突、内核不支持的组合、节点完整性。
  node,

  /// 整包编译（validateCompileInputs + compileConfigWithWarnings）。
  compile,
}

class SelfBuiltFieldError {
  const SelfBuiltFieldError({
    required this.layer,
    required this.message,
    this.fieldId,
  });

  final SelfBuiltValidationLayer layer;

  /// 对应字段（界面把错误挂到该字段下）；null = 整节点的问题。
  final String? fieldId;

  /// 大白话错误：哪错了、怎么改。
  final String message;

  @override
  String toString() => 'SelfBuiltFieldError(${layer.name}, $fieldId, $message)';
}

class SelfBuiltValidationResult {
  const SelfBuiltValidationResult({
    required this.errors,
    required this.warnings,
    this.node,
  });

  final List<SelfBuiltFieldError> errors;

  /// 不拦保存的提醒（如跳过证书校验的风险）。
  final List<String> warnings;

  /// 三层全过才有值，可以直接保存。
  final ProxyNode? node;

  bool get isValid => errors.isEmpty && node != null;

  Map<String, String> get errorByFieldId => <String, String>{
        for (final SelfBuiltFieldError e in errors)
          if (e.fieldId != null) e.fieldId!: e.message,
      };
}

final RegExp _uuidPattern = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-'
  r'[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
);

final RegExp _hostnamePattern = RegExp(
  r'^[A-Za-z0-9_]([A-Za-z0-9_-]*[A-Za-z0-9_])?'
  r'(\.[A-Za-z0-9_]([A-Za-z0-9_-]*[A-Za-z0-9_])?)*$',
);

bool _isHostname(String value) {
  final String v = value.trim();
  return v.isNotEmpty && v.length <= 253 && _hostnamePattern.hasMatch(v);
}

/// host 或 host:port（wsHost / httpHosts 允许带端口）。
bool _isHostWithOptionalPort(String value) {
  final String v = value.trim();
  if (v.isEmpty) return false;
  final int colon = v.lastIndexOf(':');
  if (colon > 0 && !v.contains('::')) {
    final int? port = int.tryParse(v.substring(colon + 1));
    return port != null &&
        port >= 1 &&
        port <= 65535 &&
        _isHostname(v.substring(0, colon));
  }
  return _isHostname(v) || isValidIpAddress(v);
}

int? _base64DecodedLength(String value) {
  String s = value.trim().replaceAll('-', '+').replaceAll('_', '/');
  s = s.replaceAll(RegExp(r'\s'), '');
  final int remainder = s.length % 4;
  if (remainder == 1) return null;
  if (remainder != 0) s = s.padRight(s.length + (4 - remainder), '=');
  try {
    return base64.decode(s).length;
  } catch (_) {
    return null;
  }
}

bool _isCertPin(String value) {
  final String hex = value.trim().replaceAll(RegExp(r'[:\s-]'), '');
  if (RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(hex)) return true;
  return _base64DecodedLength(value) == 32;
}

bool _isEchConfig(String value) {
  final String v = value.trim();
  if (v.contains('BEGIN') && v.toUpperCase().contains('ECH')) return true;
  String s = v.replaceAll(RegExp(r'\s'), '');
  s = s.replaceAll('-', '+').replaceAll('_', '/');
  final int remainder = s.length % 4;
  if (remainder == 1) return false;
  if (remainder != 0) s = s.padRight(s.length + (4 - remainder), '=');
  try {
    final List<int> bytes = base64.decode(s);
    if (bytes.length < 4) return false;
    final int declared = (bytes[0] << 8) | bytes[1];
    return declared == bytes.length - 2 && bytes[2] == 0xfe && bytes[3] == 0x0d;
  } catch (_) {
    return false;
  }
}

/// 名称比较键：去首尾空格 + 不分大小写。
String normalizedSelfBuiltName(String name) => name.trim().toLowerCase();

/// 保存前三层校验。一次把所有问题列全，不让人改一个报一个。
///
/// [existingNames] 是已有节点名集合（新建时传全部，编辑时传
/// 全部或除自己外都行：与 [initial] 同名不算冲突）。
SelfBuiltValidationResult validateSelfBuiltDraft(
  SelfBuiltNodeDraft draft, {
  required Set<String> existingNames,
  ProxyNode? initial,
}) {
  final List<SelfBuiltFieldError> errors = <SelfBuiltFieldError>[];
  final List<String> warnings = <String>[];
  void fieldError(String fieldId, String message) => errors.add(
        SelfBuiltFieldError(
          layer: SelfBuiltValidationLayer.field,
          fieldId: fieldId,
          message: message,
        ),
      );
  void nodeError(String? fieldId, String message) => errors.add(
        SelfBuiltFieldError(
          layer: SelfBuiltValidationLayer.node,
          fieldId: fieldId,
          message: message,
        ),
      );

  final SelfBuiltProtocolSpec spec = draft.spec;
  final List<SelfBuiltFieldSpec> visible = spec.visibleFields(draft);

  // ---- 第一层：看得见的必填 / 格式 / 取值 ------------------------------
  for (final SelfBuiltFieldSpec f in visible) {
    final String raw = draft.text(f.id);
    final String value = raw.trim();
    // 密码不 trim：空格也可能是密码的一部分，只判完全为空。
    final bool blank =
        f.kind == SelfBuiltFieldKind.password ? raw.isEmpty : value.isEmpty;
    if (f.required && blank) {
      fieldError(f.id, '「${f.label}」还没填，这是必填项。');
      continue;
    }
    if (blank) continue;
    switch (f.kind) {
      case SelfBuiltFieldKind.integer:
        final int? n = int.tryParse(value);
        if (n == null) {
          fieldError(f.id, '「${f.label}」要填数字，你填的「$value」不是数字。');
        } else if ((f.minValue != null && n < f.minValue!) ||
            (f.maxValue != null && n > f.maxValue!)) {
          fieldError(
            f.id,
            '「${f.label}」要在 ${f.minValue}–${f.maxValue} 之间，你填的是 $n。',
          );
        }
      case SelfBuiltFieldKind.select:
        if (!f.options.any((SelfBuiltFieldOption o) => o.value == value)) {
          fieldError(
            f.id,
            '「${f.label}」当前值「$value」不在支持列表里，保存前请改成列表里的选项。',
          );
        }
      case SelfBuiltFieldKind.keyValue:
        final Set<String> seenKeys = <String>{};
        for (final String line in raw.split('\n')) {
          final String trimmed = line.trim();
          if (trimmed.isEmpty) continue;
          final int colon = trimmed.indexOf(':');
          if (colon <= 0) {
            fieldError(
              f.id,
              '「${f.label}」有一行格式不对：「$trimmed」，要写成「名称: 值」一行一个。',
            );
            break;
          }
          final String key = trimmed.substring(0, colon).trim().toLowerCase();
          if (!seenKeys.add(key)) {
            fieldError(f.id, '「${f.label}」里「$key」写了两次，留一行就行。');
            break;
          }
        }
      default:
        break;
    }
    // 字段专属格式
    switch (f.id) {
      case 'name':
        if (value.contains('\n') || value.contains('\r')) {
          fieldError(f.id, '节点名称不能换行。');
        }
      case 'server':
        String server = value;
        if (server.startsWith('[') && server.endsWith(']')) {
          server = server.substring(1, server.length - 1);
        }
        if (server.contains('://')) {
          fieldError(f.id, '服务器地址只填域名或 IP，不要带 https:// 这样的前缀。');
        } else if (server.contains('/') || server.contains('@')) {
          fieldError(f.id, '服务器地址只填域名或 IP，不要带路径或账号。');
        } else if (server.contains(RegExp(r'\s'))) {
          fieldError(f.id, '服务器地址里不能有空格。');
        } else if (server.contains(':') && !isValidIpAddress(server)) {
          fieldError(
            f.id,
            '服务器地址里带了冒号：填域名时不要把端口写进来（端口填下面那框）；'
            '填 IPv6 要填完整地址。',
          );
        } else if (!server.contains(':') &&
            !isValidIpAddress(server) &&
            !_isHostname(server)) {
          fieldError(f.id, '「$value」不像域名或 IP，请检查有没有打错字。');
        }
      case 'region':
        if (!RegExp(r'^[A-Za-z]{2}$').hasMatch(value)) {
          fieldError(f.id, '地区代码填两个字母（如 HK / JP），或留空。');
        }
      case 'uuid':
        if (!_uuidPattern.hasMatch(value)) {
          fieldError(f.id, 'UUID 格式不对，要填完整的 UUID（带连字符那一串）。');
        }
      case 'sni':
      case 'shadowTlsHost':
      case 'echQueryServerName':
        if (!_isHostname(value) && !isValidIpAddress(value)) {
          fieldError(f.id, '「${f.label}」要填域名，不要带端口和路径。');
        }
      case 'wsHost':
        if (!_isHostWithOptionalPort(value)) {
          fieldError(f.id, 'Host 要填域名（可带端口），不要带路径。');
        }
      case 'httpHosts':
        for (final String host in draft._listValue('httpHosts')) {
          if (!_isHostWithOptionalPort(host)) {
            fieldError(f.id, 'Host 列表里「$host」不像域名，请检查。');
            break;
          }
        }
      case 'realityPublicKey':
        if (_base64DecodedLength(value) != 32) {
          fieldError(f.id, 'REALITY 公钥不对：应是服务商给的 base64 公钥，请完整复制。');
        }
      case 'realityShortId':
        if (!RegExp(r'^([0-9a-fA-F]{2}){1,8}$').hasMatch(value)) {
          fieldError(f.id, 'Short ID 要填偶数位十六进制（最多 16 位），或留空。');
        }
      case 'certPinSha256':
        for (final String pin in draft._listValue('certPinSha256')) {
          if (!_isCertPin(pin)) {
            fieldError(
              f.id,
              '证书指纹「$pin」格式不对：应是 64 位十六进制或 base64 的 SHA-256。',
            );
            break;
          }
        }
      case 'tlsCertificate':
        if (!value.contains('BEGIN CERTIFICATE')) {
          fieldError(f.id, 'CA 证书要粘完整的 PEM（带 BEGIN CERTIFICATE 那段）。');
        }
      case 'echConfig':
        if (!_isEchConfig(value)) {
          fieldError(f.id, 'ECH 配置格式认不出来，请粘服务商给的 PEM 或 base64 原文。');
        }
      case 'alpn':
        for (final String token in draft._listValue('alpn')) {
          if (token.contains(RegExp(r'\s')) ||
              !RegExp(r"^[A-Za-z0-9!#$%&'*+\-.^_`|~/]+$").hasMatch(token)) {
            fieldError(f.id, 'ALPN 里「$token」格式不对，多个用逗号分隔、不要带空格。');
            break;
          }
        }
      case 'serverPorts':
        final List<String> entries = draft._listValue('serverPorts');
        final List<String> normalized = normalizeServerPorts(entries);
        if (normalized.length != entries.length) {
          fieldError(
            f.id,
            '跳跃端口格式不对：填单个端口或范围、逗号分隔，如 20000-30000 或 443, 8443，'
            '端口要在 1–65535 且范围前小后大。',
          );
        }
      default:
        break;
    }
  }

  // ---- 第二层：名称唯一 / 跨字段 / 不支持组合 -------------------------
  final String name = draft.text('name').trim();
  if (name.isNotEmpty) {
    final String normalized = normalizedSelfBuiltName(name);
    final bool conflicts =
        existingNames.map(normalizedSelfBuiltName).contains(normalized);
    final bool sameAsInitial =
        initial != null && normalizedSelfBuiltName(initial.name) == normalized;
    if (conflicts && !sameAsInitial) {
      nodeError('name', '已经有节点叫「$name」了，换个名字区分一下。');
    }
    if (isInfoNodeName(name)) {
      nodeError(
        'name',
        '这个名字看起来像订阅的流量/到期信息，会被当成信息节点排除出出口池，换个名字。',
      );
    }
  }

  // socks/http 用户名密码成对
  if (draft.protocol == ProxyProtocol.socks ||
      draft.protocol == ProxyProtocol.http) {
    final bool hasUser = draft.text('username').trim().isNotEmpty;
    final bool hasPass = draft.text('password').isNotEmpty;
    if (hasUser != hasPass) {
      nodeError(
        hasUser ? 'password' : 'username',
        '用户名和密码要么都填、要么都留空，只填一个服务器没法登录。',
      );
    }
  }

  // SS 2022 方法的密码必须是对应长度的 base64 密钥
  if (draft.protocol == ProxyProtocol.shadowsocks) {
    final String method = draft.text('method').trim();
    final int? keyBytes = switch (method) {
      '2022-blake3-aes-128-gcm' => 16,
      '2022-blake3-aes-256-gcm' || '2022-blake3-chacha20-poly1305' => 32,
      _ => null,
    };
    if (keyBytes != null &&
        draft.text('password').isNotEmpty &&
        _base64DecodedLength(draft.text('password')) != keyBytes) {
      nodeError(
        'password',
        '加密方式 $method 的密码必须是服务商给的 base64 密钥'
            '（解码后 $keyBytes 字节），普通自编密码用不了。',
      );
    }
    if (method == 'none' || method == 'rc4-md5') {
      warnings.add('加密方式 $method 基本等于没加密，只适合临时测试。');
    }
  }

  // vision flow 与多路复用不能同时开（编译器会悄悄关掉复用）
  final bool flowActive = draft.protocol == ProxyProtocol.vless &&
      draft._transportActive == 'tcp' &&
      draft._tlsActive &&
      draft.text('flow').trim().isNotEmpty;
  if (flowActive && draft.text('multiplexMode').trim() == 'true') {
    nodeError(
      'multiplexMode',
      'xtls-rprx-vision 和多路复用不能同时开，关掉其中一个。',
    );
  }

  // 证书指纹固定与自带 CA 证书冲突（编译器会悄悄忽略指纹）
  if (draft._tlsActive &&
      !draft._realityActive &&
      draft.text('certPinSha256').trim().isNotEmpty &&
      draft.text('tlsCertificate').trim().isNotEmpty) {
    nodeError(
      'certPinSha256',
      '证书指纹固定和自带 CA 证书只能选一个，两个都填内核会冲突。',
    );
  }

  // ws 请求头里的 Host 与 Host 框冲突
  if (draft._transportActive == 'ws' ||
      draft._transportActive == 'httpupgrade') {
    final Map<String, String> headers = draft._headersValue('wsHeaders');
    final String? headerHost = headers.entries
        .where((MapEntry<String, String> e) => e.key.toLowerCase() == 'host')
        .map((MapEntry<String, String> e) => e.value)
        .firstOrNull;
    final String wsHost = draft.text('wsHost').trim();
    if (headerHost != null &&
        wsHost.isNotEmpty &&
        headerHost.toLowerCase() != wsHost.toLowerCase()) {
      nodeError(
        'wsHeaders',
        '请求头里的 Host（$headerHost）和上面 Host 框（$wsHost）不一致，留一处就行。',
      );
    }
  }

  // 传输方式不支持（xhttp 等）：草稿里保留着，保存前必须切走
  const Set<String> supportedTransports = <String>{
    'tcp',
    'ws',
    'grpc',
    'http',
    'httpupgrade',
    'quic',
  };
  if ((draft.protocol == ProxyProtocol.vless ||
          draft.protocol == ProxyProtocol.vmess ||
          draft.protocol == ProxyProtocol.trojan) &&
      !supportedTransports.contains(draft._transportActive)) {
    nodeError(
      'transportType',
      '当前传输方式「${draft._transportActive}」当前内核不支持，这个节点连不上。'
          '请切到 TCP/WebSocket/gRPC 等支持的方式，或换一个节点。',
    );
  }

  // 已有节点带进来、当前内核用不了的残留选项：明说，不悄悄丢
  if (initial != null) {
    final String? vlessEncryption = initial.optionString('vlessEncryption');
    if (draft.protocol == ProxyProtocol.vless &&
        vlessEncryption != null &&
        vlessEncryption.trim().toLowerCase() != 'none') {
      nodeError(
        null,
        '这个节点要求 VLESS encryption，当前内核不支持，保存后也连不上。'
        '请换一个不用 encryption 的节点。',
      );
    }
    final String spiderX =
        (initial.optionString('realitySpiderX') ?? '').trim();
    if (draft._realityActive && spiderX.isNotEmpty && spiderX != '/') {
      nodeError(
        'realityPublicKey',
        '这个节点带 REALITY spiderX 探测路径，当前内核不支持，保存会被忽略。'
            '请确认服务器不依赖它，或换节点。',
      );
    }
    if (initial.isTailscaleEndpoint) {
      nodeError(null, '这是 Tailscale 端点，当前内核未包含该组件，不能在这里编辑保存。');
    }
  }

  // 提醒（不拦保存）
  if (draft._tlsActive && draft.text('insecureMode').trim() == 'true') {
    warnings.add('已选跳过证书校验：能连自签名证书的服务器，但更容易被中间人冒充。');
  }
  if (draft._tlsActive && draft.boolean('disableSni')) {
    warnings.add('已选不发送 SNI：部分服务器会因此拒绝或证书对不上。');
  }
  if ((draft.protocol == ProxyProtocol.vless ||
          draft.protocol == ProxyProtocol.vmess) &&
      !draft._tlsActive) {
    warnings.add('没开 TLS：连接是明文的，只适合内网或临时测试。');
  }
  if (draft.protocol == ProxyProtocol.http && !draft._tlsActive) {
    warnings.add('没开 HTTPS：用户名密码会明文发给代理服务器。');
  }
  if (draft.protocol == ProxyProtocol.vmess &&
      (int.tryParse(draft.text('alterId').trim()) ?? 0) > 0) {
    warnings.add('Alter ID 不是 0：这是老版本 VMess 的用法，确认服务器端也这么配。');
  }

  if (errors.isNotEmpty) {
    return SelfBuiltValidationResult(errors: errors, warnings: warnings);
  }

  // ---- 节点完整性 + 第三层：整包编译 ---------------------------------
  final ProxyNode node = draft.buildNode(initial: initial);
  final String? credentialError = nodeCredentialError(node);
  if (credentialError != null) {
    nodeError(null, '节点参数不完整：$credentialError。');
  } else if (!node.isCompilableExit) {
    nodeError(null, '节点参数不完整，当前内核用不了它，请检查必填项和传输方式。');
  }
  if (errors.isEmpty) {
    errors.addAll(compileCheckSelfBuiltNode(node));
  }
  return SelfBuiltValidationResult(
    errors: errors,
    warnings: warnings,
    node: errors.isEmpty ? node : null,
  );
}

/// 第三层：把 [node] 单独放进一个最小出口池，整包编译校验。
/// 编译器的 error 和「静默降级」warning 都算不过——自建节点
/// 保存下来就应该是内核真能用的，不接受悄悄改样。
List<SelfBuiltFieldError> compileCheckSelfBuiltNode(ProxyNode node) {
  final List<SelfBuiltFieldError> errors = <SelfBuiltFieldError>[];
  void add(String message) => errors.add(
        SelfBuiltFieldError(
          layer: SelfBuiltValidationLayer.compile,
          message: message,
        ),
      );
  if (!node.isUsableExit) {
    add(
      node.isXhttpNode
          ? '整包编译校验没过：xhttp 传输当前内核不支持，节点会被排除出出口池。'
          : node.isTailscaleEndpoint
              ? '整包编译校验没过：Tailscale 端点当前内核未包含该组件。'
              : node.isInfoNode
                  ? '整包编译校验没过：名称像订阅信息节点，会被排除出出口池。'
                  : '整包编译校验没过：协议 ${node.protocol.wireName} 不是可用出口。',
    );
    return errors;
  }
  final RoutingProfile profile = RoutingProfile(
    id: 'selfbuilt-check',
    name: '自建节点校验',
    pools: <ExitPool>[
      ExitPool(
        id: 'selfbuilt-check-pool',
        name: '自建节点校验池',
        nodeIds: <String>[node.id],
        selectorType: SelectorType.manual,
        selectedNodeId: node.id,
      ),
    ],
    finalPoolId: 'selfbuilt-check-pool',
  );
  try {
    for (final CompileIssue issue
        in validateCompileInputs(profile, <ProxyNode>[node])) {
      add('整包编译校验没过：${issue.message}');
    }
    final CompileResult result =
        compileConfigWithWarnings(profile, <ProxyNode>[node]);
    for (final CompileIssue warning in result.warnings) {
      add('整包编译校验没过：${warning.message}');
    }
    // 整包必须 JSON 可编码，且节点真的编译成了出站。
    jsonEncode(result.config);
    final List<dynamic> outbounds =
        (result.config['outbounds'] as List<dynamic>? ?? <dynamic>[]);
    final bool hasOutbound = outbounds.any((dynamic o) =>
        o is Map &&
        o['type'] == node.protocol.wireName &&
        o['server'] == node.server &&
        o['server_port'] == node.port);
    if (!hasOutbound) {
      add('整包编译校验没过：节点没有编译成内核出站，保存后用不了。');
    }
  } catch (e) {
    add('整包编译校验没过：编译时出错（$e）。');
  }
  return errors;
}
