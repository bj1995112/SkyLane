/// WebDAV backup / restore for the whole local state.
///
/// Transport is plain dart:io [HttpClient] (no extra dependency,
/// same as subscription fetching): PUT uploads the backup JSON,
/// GET downloads it, PROPFIND (Depth: 0) tests the connection.
/// Authentication is HTTP Basic, sent pre-emptively.
///
/// The configured URL may point at a directory
/// (`https://dav.example.com/files/me/`) — the backup then lives at
/// `<url>/skylane-backup.json` — or directly at a `.json` file.
///
/// Backup payload: a small envelope around [StoredState.toJson].
/// The WebDAV password is stripped before upload so the credential
/// never leaves the device inside its own backup; restoring keeps
/// the locally configured WebDAV target (see
/// AppController.replaceState).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'app_store.dart';

class WebDavException implements Exception {
  WebDavException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// True when [rawUrl] is a plain-http WebDAV target. Backup
/// encryption is a later batch; until then plain http means the
/// Basic-auth password and the whole backup (subscription tokens,
/// node credentials) cross the network readable — and a restore
/// can be tampered with in transit — so the UI must warn hard and
/// ask for explicit confirmation before any http transfer.
bool webDavUrlIsPlainHttp(String rawUrl) =>
    Uri.tryParse(rawUrl.trim())?.scheme.toLowerCase() == 'http';

/// Strong-warning copy shown inline and in the confirmation
/// dialog before any plain-http WebDAV transfer.
const String webDavPlainHttpWarning = '当前 WebDAV 地址是 http 明文：用户名密码、备份里的订阅链接与'
    '节点凭据都会以明文传输，同一网络或中间环节可窃听；从云端恢复时'
    '内容也可能被篡改。强烈建议改用 https 地址；仅在完全可信的'
    '局域网内才考虑继续。';

/// Resolves the backup file URL for a user-entered WebDAV [rawUrl].
/// Throws [WebDavException] when the URL is not usable.
Uri webDavFileUri(String rawUrl) {
  final String value = rawUrl.trim();
  final Uri? uri = Uri.tryParse(value);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    throw WebDavException('WebDAV 地址无效：请填写 http(s):// 开头的完整地址');
  }
  if (uri.path.toLowerCase().endsWith('.json')) return uri;
  final String base = uri.path.endsWith('/') ? uri.path : '${uri.path}/';
  return uri.replace(path: '${base}skylane-backup.json');
}

/// Parent collection URL of [fileUri] (for MKCOL / PROPFIND).
Uri webDavParentUri(Uri fileUri) {
  final List<String> segments = List<String>.of(fileUri.pathSegments);
  if (segments.isNotEmpty) segments.removeLast();
  return fileUri.replace(pathSegments: <String>[...segments, '']);
}

class WebDavClient {
  WebDavClient({
    required String url,
    required this.username,
    required this.password,
    this.timeout = const Duration(seconds: 20),
    HttpClient Function()? clientFactory,
  })  : fileUri = webDavFileUri(url),
        _clientFactory = clientFactory ?? HttpClient.new;

  /// Resolved backup file URL.
  final Uri fileUri;
  final String username;
  final String password;
  final Duration timeout;
  final HttpClient Function() _clientFactory;

  String get _authHeader =>
      'Basic ${base64Encode(utf8.encode('$username:$password'))}';

  Future<(int, String)> _request(
    String method,
    Uri uri, {
    String? body,
    Map<String, String> headers = const <String, String>{},
  }) async {
    final HttpClient client = _clientFactory()
      ..connectionTimeout = timeout
      ..userAgent = 'SkyLane/0.1.0 (WebDAV backup)';
    try {
      final HttpClientRequest request =
          await client.openUrl(method, uri).timeout(timeout);
      if (username.isNotEmpty) {
        request.headers.set(HttpHeaders.authorizationHeader, _authHeader);
      }
      headers.forEach(request.headers.set);
      if (body != null) {
        final List<int> bytes = utf8.encode(body);
        request.headers.contentType = ContentType.json;
        request.headers.contentLength = bytes.length;
        request.add(bytes);
      }
      final HttpClientResponse response =
          await request.close().timeout(timeout);
      final String text =
          await response.transform(utf8.decoder).join().timeout(timeout);
      return (response.statusCode, text);
    } on WebDavException {
      rethrow;
    } on TimeoutException {
      throw WebDavException('连接超时（${timeout.inSeconds} 秒）：请检查地址与网络');
    } on SocketException catch (e) {
      throw WebDavException('无法连接服务器：${e.osError?.message ?? e.message}');
    } on HandshakeException {
      throw WebDavException('TLS 握手失败：服务器证书可能有问题');
    } catch (e) {
      throw WebDavException('请求失败：$e');
    } finally {
      client.close(force: true);
    }
  }

  String _statusHint(int status, String action) => switch (status) {
        401 || 403 => '$action失败：用户名或密码不正确（HTTP $status）',
        404 => '$action失败：路径不存在（HTTP 404），请检查地址',
        405 || 501 => '$action失败：服务器不支持 WebDAV 方法（HTTP $status）',
        507 => '$action失败：云端空间不足（HTTP 507）',
        _ => '$action失败：服务器返回 HTTP $status',
      };

  /// PROPFIND on the parent collection; servers that reject
  /// PROPFIND (405/501) fall back to OPTIONS. Returns a human
  /// summary (including whether a backup file already exists when
  /// that can be determined cheaply via HEAD).
  Future<String> testConnection() async {
    final Uri parent = webDavParentUri(fileUri);
    var (status, _) = await _request(
      'PROPFIND',
      parent,
      headers: const <String, String>{'Depth': '0'},
    );
    if (status == 405 || status == 501) {
      (status, _) = await _request('OPTIONS', parent);
    }
    if (status == 401 || status == 403) {
      throw WebDavException(_statusHint(status, '连接测试'));
    }
    if (status < 200 || status >= 300) {
      throw WebDavException(_statusHint(status, '连接测试'));
    }
    // Best-effort: does a backup already exist there?
    try {
      final (int headStatus, _) = await _request('HEAD', fileUri);
      if (headStatus >= 200 && headStatus < 300) {
        return '连接成功，云端已有备份文件';
      }
      if (headStatus == 404) return '连接成功，云端暂无备份文件';
    } catch (_) {
      // The PROPFIND/OPTIONS result already proves connectivity.
    }
    return '连接成功';
  }

  /// PUT the backup JSON. On 409 (parent collection missing) the
  /// parent is created with MKCOL and the PUT retried once.
  Future<void> upload(String json) async {
    var (status, _) = await _request('PUT', fileUri, body: json);
    if (status == 409) {
      final (int mkStatus, _) =
          await _request('MKCOL', webDavParentUri(fileUri));
      if (mkStatus >= 200 && mkStatus < 300 || mkStatus == 405) {
        (status, _) = await _request('PUT', fileUri, body: json);
      }
    }
    if (status < 200 || status >= 300) {
      throw WebDavException(_statusHint(status, '备份上传'));
    }
  }

  /// GET the backup JSON. 404 gets its own message so the UI can
  /// say "先备份一次" instead of a generic failure.
  Future<String> download() async {
    final (int status, String body) = await _request('GET', fileUri);
    if (status == 404) {
      throw WebDavException('云端尚无备份文件：请先在有数据的设备上备份一次');
    }
    if (status < 200 || status >= 300) {
      throw WebDavException(_statusHint(status, '备份下载'));
    }
    if (body.trim().isEmpty) {
      throw WebDavException('云端备份文件为空，无法恢复');
    }
    return body;
  }
}

// ---------------------------------------------------------------------------
// Backup envelope
// ---------------------------------------------------------------------------

const String backupKind = 'skylane-backup';
const int backupVersion = 1;

/// Serialises [state] into the backup envelope. The WebDAV password
/// is removed from the embedded settings; everything else (nodes,
/// subscription URLs, profile, automation rules) is included, so
/// the file is sensitive and the UI warns accordingly.
String buildBackupJson(StoredState state, {DateTime? exportedAt}) {
  final Map<String, dynamic> stateJson = state.toJson();
  // Local recovery aids stay local: the pre-restore snapshot is
  // a whole second copy of the state (local secrets included)
  // and subscription rollbacks duplicate old node credentials.
  stateJson.remove('preRestoreSnapshot');
  stateJson.remove('subscriptionRollbacks');
  final Object? settings = stateJson['settings'];
  if (settings is Map) {
    settings['webdavPassword'] = '';
    settings['clashApiSecret'] = '';
    settings['lanPassword'] = '';
  }
  return jsonEncode(<String, dynamic>{
    'app': 'SkyLane',
    'kind': backupKind,
    'version': backupVersion,
    'exportedAt': (exportedAt ?? DateTime.now()).toIso8601String(),
    'state': stateJson,
  });
}

/// Parses a backup produced by [buildBackupJson]. A bare
/// [StoredState] JSON document (no envelope) is also accepted so a
/// hand-copied state file can be restored. Throws
/// [WebDavException] with a user-facing reason on anything else.
///
/// Corrupt input (truncated file, wrong-typed fields, a section
/// replaced by a string, …) is rejected whole with a Chinese
/// reason: [StoredState.fromJson] is deliberately tolerant for
/// on-disk salvage, but a restore must never silently read a
/// damaged section as empty and then overwrite the live state
/// with it. Nothing is applied by the caller unless this returns.
StoredState parseBackupJson(String text) {
  if (text.length > 64 * 1024 * 1024) {
    throw WebDavException('备份文件过大（超过 64 MB），无法恢复');
  }
  // A UTF-8 BOM (file re-saved by a Windows editor) is not part
  // of the JSON document; jsonDecode would reject the whole file.
  final String source = text.startsWith('\uFEFF') ? text.substring(1) : text;
  if (source.trim().isEmpty) {
    throw WebDavException('备份文件为空，无法恢复');
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(source);
  } catch (_) {
    throw WebDavException('备份文件已损坏或被截断，不是完整的 JSON，无法恢复');
  }
  if (decoded is! Map) {
    throw WebDavException('备份文件格式不正确，无法恢复');
  }
  if (decoded['kind'] == 'skylane-backup-encrypted') {
    throw WebDavException('这是口令加密的备份，请先输入口令解密再恢复');
  }
  final Map<String, dynamic> root =
      decoded.map((k, v) => MapEntry<String, dynamic>(k.toString(), v));
  final Object? inner = root['state'];
  if (inner is Map) {
    if (root['kind'] != backupKind) {
      throw WebDavException('这不是 SkyLane 的备份文件，无法恢复');
    }
    final Object? rawVersion = root['version'];
    final int version;
    if (rawVersion == null) {
      version = 0;
    } else if (rawVersion is num &&
        rawVersion == rawVersion.roundToDouble() &&
        rawVersion >= 0) {
      version = rawVersion.toInt();
    } else {
      throw WebDavException('备份文件版本信息损坏，无法恢复');
    }
    if (version > backupVersion) {
      throw WebDavException('备份版本（v$version）比当前 App 新，请先升级 App');
    }
    return _stateFromBackupDocument(
      inner.map((k, v) => MapEntry<String, dynamic>(k.toString(), v)),
    );
  }
  if (root['kind'] == backupKind) {
    // Our envelope, but the state payload is missing / not an
    // object: damaged, not a foreign file.
    throw WebDavException('备份内容已损坏（缺少状态数据），无法恢复');
  }
  // Bare state document: must at least carry our schema marker.
  if (root.containsKey('schemaVersion') &&
      (root.containsKey('subscriptions') || root.containsKey('settings'))) {
    return _stateFromBackupDocument(root);
  }
  throw WebDavException('备份文件格式不正确，无法恢复');
}

/// Deep shape validation of a backup state document, via
/// [damagedStoredStateSections]: every present section must
/// keep its container and nested field types (subscription
/// nodes, profile policies/pools/rule-sets, template profiles,
/// settings containers, …). Only presence is optional (missing
/// sections keep their tolerant defaults for old backups); a
/// present-but-damaged section means the file is corrupt, and
/// the tolerant reader would silently read it as empty and
/// then overwrite that part of the live state on restore — so
/// the whole backup is refused, naming the damaged section.
void _validateBackupSections(Map<String, dynamic> doc) {
  final List<String> damaged = damagedStoredStateSections(doc);
  if (damaged.isNotEmpty) {
    throw WebDavException(
      '备份内容已损坏（${damaged.first} 字段类型不正确），无法恢复',
    );
  }
}

/// Schema gate + migration chain for a backup's state
/// document: older backups migrate up, newer ones are refused
/// with an upgrade message instead of being half-read.
StoredState _stateFromBackupDocument(Map<String, dynamic> doc) {
  _validateBackupSections(doc);
  try {
    final (Map<String, dynamic> migrated, int _) = migrateStoredStateJson(doc);
    return StoredState.fromJson(migrated);
  } on FutureSchemaException catch (e) {
    throw WebDavException('$e，请先升级 App 再恢复');
  } on FormatException {
    throw WebDavException('备份文件版本信息损坏，无法恢复');
  } on WebDavException {
    rethrow;
  } catch (e) {
    // Wrong-typed nested fields surface as TypeError from the
    // hard casts in settings/model parsing. For a restore that
    // is a damaged file, not a crash: refuse the whole backup
    // in Chinese and leave the live state untouched.
    if (e is OutOfMemoryError) rethrow;
    throw WebDavException('备份内容已损坏（字段类型不正确），无法恢复');
  }
}

/// Short summary of a parsed backup for the restore
/// confirmation, including the active strategy's policy and
/// exit-pool counts (a restore replaces those too, so the
/// confirmation must not hide them behind node counts).
String backupSummary(StoredState state) {
  final int nodes = state.allNodes.length;
  final int policies = state.activeProfile?.policies.length ?? 0;
  final int pools = state.activeProfile?.pools.length ?? 0;
  return '${state.subscriptions.length} 个订阅 · $nodes 个节点 · '
      '$policies 条策略 · $pools 个出口池 · '
      '${state.settings.automationRules.length} 条自动化规则';
}

/// Complete count diff between the live state and a backup
/// about to overwrite it, one line per replaced collection:
/// `订阅：本机 2 → 备份 1（-1）`. The restore confirmation
/// shows this verbatim so shrinking strategy/pools/templates
/// is visible before the user commits, not discovered after.
String backupRestoreDiffSummary(StoredState current, StoredState restored) {
  String line(String label, int before, int after) {
    final int delta = after - before;
    final String signed = delta > 0 ? '+$delta' : '$delta';
    return '$label：本机 $before → 备份 $after（$signed）';
  }

  String profileName(StoredState s) {
    final String? name = s.activeProfile?.name.trim();
    return (name == null || name.isEmpty) ? '无当前策略' : '「$name」';
  }

  return <String>[
    line('订阅', current.subscriptions.length, restored.subscriptions.length),
    line(
      '订阅节点',
      current.subscriptions.fold<int>(0, (int a, s) => a + s.nodes.length),
      restored.subscriptions.fold<int>(0, (int a, s) => a + s.nodes.length),
    ),
    line('手动节点', current.manualNodes.length, restored.manualNodes.length),
    '当前策略：本机${profileName(current)} → 备份${profileName(restored)}',
    line(
      '策略条数',
      current.activeProfile?.policies.length ?? 0,
      restored.activeProfile?.policies.length ?? 0,
    ),
    line(
      '出口池',
      current.activeProfile?.pools.length ?? 0,
      restored.activeProfile?.pools.length ?? 0,
    ),
    line(
      '规则集',
      current.activeProfile?.ruleSets.length ?? 0,
      restored.activeProfile?.ruleSets.length ?? 0,
    ),
    line(
      '自定义规则',
      current.activeProfile?.customRules.length ?? 0,
      restored.activeProfile?.customRules.length ?? 0,
    ),
    line(
      '订阅策略模板',
      current.subscriptionTemplates.length,
      restored.subscriptionTemplates.length,
    ),
    line('我的场景', current.userScenarios.length, restored.userScenarios.length),
    line(
      '自动化规则',
      current.settings.automationRules.length,
      restored.settings.automationRules.length,
    ),
  ].join('\n');
}
