/// Redaction for exported / copied diagnostic text.
///
/// The diagnostics report claims to contain no subscription URLs,
/// node credentials or LAN credentials, but it appends the recent
/// log verbatim — and kernel/engine log lines can carry exactly
/// those values (a config error echoing an outbound, a fetch
/// failure echoing a subscription URL, an auth failure echoing a
/// credential). Everything leaving the app through the
/// diagnostics export therefore passes through here:
///
///  1. Exact known secrets ([knownSecrets]: subscription URLs,
///     node passwords/UUIDs/keys, LAN/WebDAV/Clash/probe
///     credentials, node server hosts) are replaced wherever they
///     appear, however short.
///  2. Generic credential shapes are stripped even when the value
///     is not in the known list (a since-deleted subscription, a
///     pasted share link in an error): whole URLs of any scheme,
///     `Authorization:` / Bearer / Basic values, `key=value` and
///     JSON `"key": "value"` secrets, UUIDs, and long opaque
///     tokens.
///
/// Ordinary diagnostic content (levels, counts, pool/policy
/// names, error wording) is preserved.
library;

const String kRedacted = '<已隐藏>';
const String kRedactedLink = '<链接已隐藏>';

final RegExp _urlPattern = RegExp(r'[a-zA-Z][a-zA-Z0-9+.-]*://\S+');

final RegExp _authHeaderPattern = RegExp(
  r'(authorization\s*[:=]\s*)(?:bearer|basic|token)?\s*\S+',
  caseSensitive: false,
);

final RegExp _bearerPattern = RegExp(
  r'\b(bearer|basic)\s+[A-Za-z0-9+/=_.\-]{8,}',
  caseSensitive: false,
);

/// `password=...`, `"uuid": "..."`, `密码：...` and friends. The
/// key stays (it tells the reader what kind of value was there);
/// only the value is replaced.
final RegExp _keyValuePattern = RegExp(
  r'''((?:"|')?(?:password|passwd|pwd|uuid|token|secret|auth|pbk|'''
  r'''private[-_ ]?key|pre[-_ ]?shared[-_ ]?key|shadowtls[-_ ]?password|'''
  r'''clash[-_ ]?api[-_ ]?secret|api[-_ ]?key|access[-_ ]?key|'''
  r'''密码|密钥|令牌|私钥)(?:"|')?\s*[:=：]\s*)'''
  r'''(?:"[^"]*"|'[^']*'|[^\s,;，；\]\)}]+)''',
  caseSensitive: false,
);

final RegExp _uuidPattern = RegExp(
  r'\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-'
  r'[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b',
);

/// Long opaque tokens (subscription tokens, base64 keys). 40+
/// chars mirrors sanitizeParseError; shorter known secrets are
/// caught by the exact-match pass.
final RegExp _longTokenPattern = RegExp(r'[A-Za-z0-9+/=_-]{40,}');

/// Redacts [text] for diagnostic export/copy. [knownSecrets] are
/// exact values that must never appear (empty / whitespace-only
/// entries are ignored; longer values are replaced first so a
/// URL is hidden whole before its host substring).
String redactDiagnosticText(
  String text, {
  Iterable<String?> knownSecrets = const <String?>[],
}) {
  String out = text;
  // Exact-match only for values long enough to be unambiguous:
  // a 1-3 char "secret" would redact ordinary log text everywhere
  // it coincidentally appears; labelled occurrences of short
  // values are still caught by the key=value pass below.
  final List<String> secrets = <String>{
    for (final String? secret in knownSecrets)
      if (secret != null && secret.trim().length >= 4) secret.trim(),
  }.toList()
    ..sort((String a, String b) => b.length.compareTo(a.length));
  for (final String secret in secrets) {
    out = out.replaceAll(secret, kRedacted);
    // The same secret URL-encoded (a log line echoing an encoded
    // subscription link) must not survive either.
    final String encoded = Uri.encodeComponent(secret);
    if (encoded != secret) out = out.replaceAll(encoded, kRedacted);
  }
  out = out
      .replaceAll(_urlPattern, kRedactedLink)
      .replaceAllMapped(_authHeaderPattern, (Match m) => '${m[1]}$kRedacted')
      .replaceAllMapped(_bearerPattern, (Match m) => '${m[1]} $kRedacted')
      .replaceAllMapped(_keyValuePattern, (Match m) => '${m[1]}$kRedacted')
      .replaceAll(_uuidPattern, kRedacted)
      .replaceAll(_longTokenPattern, kRedacted);
  return out;
}

/// Collects credential-shaped string values from a node's
/// `options` map (privateKey, peerPublicKey, shadowTlsPassword,
/// obfsPassword, reality keys, plugin opts, ...), recursing into
/// nested maps/lists. Keys are matched by name so a future
/// protocol option carrying a secret is covered without a code
/// change here.
Iterable<String> sensitiveOptionValues(Map<String, dynamic> options) sync* {
  const List<String> markers = <String>[
    'password',
    'passwd',
    'secret',
    'token',
    'privatekey',
    'presharedkey',
    'peerpublickey',
    'realitypublickey',
    'realityshortid',
    'pluginopts',
    'auth',
    'uuid',
  ];
  for (final MapEntry<String, dynamic> entry in options.entries) {
    final String key = entry.key.toLowerCase().replaceAll(RegExp(r'[-_]'), '');
    final bool sensitive = markers.any(key.contains);
    final Object? value = entry.value;
    if (sensitive && value is String && value.trim().isNotEmpty) {
      yield value;
    } else if (value is Map) {
      yield* sensitiveOptionValues(value.cast<String, dynamic>());
    } else if (value is List) {
      for (final Object? item in value) {
        if (item is Map) {
          yield* sensitiveOptionValues(item.cast<String, dynamic>());
        } else if (sensitive && item is String && item.trim().isNotEmpty) {
          yield item;
        }
      }
    }
  }
}
