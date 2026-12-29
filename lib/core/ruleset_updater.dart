/// Rule-set update interface + implementations.
///
/// The app-level "一键更新规则集" flow is: [RulesetUpdater.check] →
/// [RulesetUpdater.download] → [RulesetUpdater.verify] →
/// [RulesetUpdater.atomicReplace]. [HttpRulesetUpdater] is the real
/// implementation (dart:io HttpClient, no extra dependency): HEAD for
/// the version stamp (ETag, falling back to Last-Modified), GET for
/// the bytes, SRS magic verification, atomic rename into place.
/// Downloads go direct; once the kernel is up the core itself also
/// refreshes remote sets via `download_detour`, this updater exists
/// so first launch / offline starts have a local copy.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;

import 'custom_ruleset.dart' show inspectRulesetBytesAsync;
import 'local_proxy_client.dart';
import 'models.dart';
import 'ruleset_sources.dart'
    show isPathInsideDirectory, mirrorCandidatesFor, sanitizeRulesetTagForFile;
import 'srs_ruleset.dart' show SrsRuleSet;

/// Result of checking whether a rule-set has a newer version upstream.
class RulesetUpdateCheck {
  const RulesetUpdateCheck({
    required this.ref,
    required this.hasUpdate,
    this.remoteVersion,
    this.message,
  });

  final RuleSetRef ref;
  final bool hasUpdate;

  /// Version stamp seen upstream (ETag / Last-Modified / commit), if any.
  final String? remoteVersion;

  /// Human-readable detail for the UI.
  final String? message;
}

/// Abstract rule-set updater. Implementations must guarantee that a
/// failed download/verify never destroys the currently working copy.
abstract class RulesetUpdater {
  /// Checks upstream for a newer copy of [ref] without downloading it.
  Future<RulesetUpdateCheck> check(RuleSetRef ref);

  /// Downloads the raw rule-set bytes for [ref].
  Future<List<int>> download(RuleSetRef ref);

  /// Verifies downloaded [bytes] (format sanity, optional checksum).
  /// Returns false instead of throwing on corrupt data.
  Future<bool> verify(RuleSetRef ref, List<int> bytes);

  /// Atomically replaces the local copy with [bytes] and returns the
  /// updated reference (local [RuleSetRef.path], [RuleSetRef.version]
  /// and [RuleSetRef.updatedAt] filled in).
  Future<RuleSetRef> atomicReplace(
    RuleSetRef ref,
    List<int> bytes, {
    String? version,
    String? source,
  });

  /// Convenience one-tap flow: check → download → verify → replace.
  /// Returns the (possibly unchanged) reference.
  Future<RuleSetRef> update(RuleSetRef ref) async {
    final result = await check(ref);
    if (!result.hasUpdate) return ref;
    final bytes = await download(ref);
    if (!await verify(ref, bytes)) {
      throw StateError('规则集「${ref.displayName ?? ref.tag}」校验失败：'
          '下载到的内容不是有效的规则集');
    }
    // No version stamp: check()'s HEAD stamp may come from a
    // different mirror than the GET bytes, so binding it to
    // this content would lie. HttpRulesetUpdater passes the
    // GET response's own stamp instead.
    return atomicReplace(ref, bytes);
  }
}

/// Local-file side: cache paths, age-based check, magic verification
/// and atomic replace. [HttpRulesetUpdater] adds the network side.
///
/// [directoryPath] is the app-private directory holding cached `.srs`
/// files (provided by the platform layer).
class LocalRulesetUpdater extends RulesetUpdater {
  LocalRulesetUpdater({required this.directoryPath});

  final String directoryPath;

  /// Cache file for [ref]: `.srs` for binary sets, `.json` for
  /// source sets (including YAML / text lists converted on store).
  /// The tag is whitelist-sanitized for the file name, so an
  /// imported tag like `../../x` can never escape [directoryPath].
  String localPathFor(RuleSetRef ref) =>
      '$directoryPath/${sanitizeRulesetTagForFile(ref.tag)}'
      '.${ref.format == 'binary' ? 'srs' : 'json'}';

  /// The on-disk cache path to trust for [ref]: its recorded
  /// [RuleSetRef.path] only when it lies inside [directoryPath]
  /// (imported profiles can carry arbitrary paths), otherwise
  /// the canonical [localPathFor].
  String trustedCachePathFor(RuleSetRef ref) {
    final String? path = ref.path;
    if (path != null &&
        path.isNotEmpty &&
        isPathInsideDirectory(path, directoryPath)) {
      return path;
    }
    return localPathFor(ref);
  }

  @override
  Future<RulesetUpdateCheck> check(RuleSetRef ref) async {
    final file = File(trustedCachePathFor(ref));
    if (!await file.exists()) {
      return RulesetUpdateCheck(
        ref: ref,
        hasUpdate: ref.isRemote,
        message: '本地无缓存',
      );
    }
    if (ref.updateIntervalHours <= 0) {
      return RulesetUpdateCheck(ref: ref, hasUpdate: false);
    }
    final age = DateTime.now().difference(await file.lastModified());
    return RulesetUpdateCheck(
      ref: ref,
      hasUpdate: age.inHours >= ref.updateIntervalHours,
      message: '本地缓存 ${age.inHours} 小时前更新',
    );
  }

  @override
  Future<List<int>> download(RuleSetRef ref) {
    throw UnimplementedError('use HttpRulesetUpdater for network downloads');
  }

  /// Real content validation via [inspectRulesetBytes]: .srs magic,
  /// source-JSON `rules` structure, or a convertible Clash YAML /
  /// text list. HTML error pages and empty bodies fail. The stored
  /// format may end up differing from [RuleSetRef.format] (e.g. a
  /// `.srs` URL serving a text list); [atomicReplace] records the
  /// inspected format.
  @override
  Future<bool> verify(RuleSetRef ref, List<int> bytes) async {
    try {
      final inspection =
          await inspectRulesetBytesAsync(bytes, urlHint: ref.url);
      // .srs magic alone is not enough: a truncated/corrupt
      // binary passes the magic check but makes the kernel
      // refuse to start. Parse the whole structure.
      if (inspection.format == 'binary') {
        SrsRuleSet.parse(inspection.storedBytes);
      }
      return true;
    } on FormatException {
      return false;
    }
  }

  @override
  Future<RuleSetRef> atomicReplace(
    RuleSetRef ref,
    List<int> bytes, {
    String? version,
    String? source,
  }) async {
    // Validate + convert before touching the working copy: YAML /
    // text lists are stored as source JSON, and the inspected
    // format decides the cache extension. A FormatException here
    // leaves the previous copy untouched.
    final inspection = await inspectRulesetBytesAsync(bytes, urlHint: ref.url);
    if (inspection.format == 'binary') {
      // Full structural parse before replacing the working copy:
      // magic-only validation let corrupt .srs caches through to
      // the kernel, which then refused to start.
      SrsRuleSet.parse(inspection.storedBytes);
    }
    final storedRef = ref.copyWith(format: inspection.format);
    final target = File(localPathFor(storedRef));
    // Defence in depth: the sanitized name already guarantees
    // this, but never write outside the cache directory.
    if (!isPathInsideDirectory(target.path, directoryPath)) {
      throw StateError('规则集「${ref.tag}」缓存路径不合法，已拒绝写入');
    }
    await target.parent.create(recursive: true);
    final temp = File('${target.path}.tmp');
    await temp.writeAsBytes(inspection.storedBytes, flush: true);
    await temp.rename(target.path);
    return storedRef.copyWith(
      path: target.path,
      // The stamp describes exactly these bytes or is absent:
      // never inherit the previous copy's stamp, which would
      // make check() skip a real upstream change (or claim one
      // that never landed). contentHash binds the record to the
      // stored bytes for cache validation.
      version: version,
      clearVersion: version == null,
      contentHash: sha256.convert(inspection.storedBytes).toString(),
      updatedAt: DateTime.now(),
      sizeBytes: inspection.sizeBytes,
      lastSource: source ?? ref.lastSource,
      entryCount: inspection.entryCount,
      clearEntryCount: inspection.entryCount == null,
      clearLastError: true,
    );
  }

  /// Validates the cached copy for [ref] without downloading:
  /// containment, existence, and a full parse in its recorded
  /// format. The engine runs this before compiling a local path
  /// into the kernel config.
  Future<RulesetCacheCheck> checkCached(RuleSetRef ref) async {
    final String? path = ref.path;
    if (path == null || path.isEmpty) {
      return RulesetCacheCheck(ref: ref, health: RulesetCacheHealth.noPath);
    }
    if (!isPathInsideDirectory(path, directoryPath)) {
      return RulesetCacheCheck(
        ref: ref,
        health: RulesetCacheHealth.outsideCacheDir,
        error: '本地路径不在规则集缓存目录内',
      );
    }
    final File file = File(path);
    if (!await file.exists()) {
      return RulesetCacheCheck(
        ref: ref,
        health: RulesetCacheHealth.missing,
        error: '缓存文件不存在',
      );
    }
    try {
      final List<int> bytes = await file.readAsBytes();
      // Content binding: a file replaced under the same path
      // (partial sync, another set's bytes, manual tampering)
      // parses fine yet is not the copy the version stamp
      // describes. Reject it so repair re-downloads.
      final String? expectedHash = ref.contentHash;
      if (expectedHash != null &&
          expectedHash.isNotEmpty &&
          sha256.convert(bytes).toString() != expectedHash) {
        return RulesetCacheCheck(
          ref: ref,
          health: RulesetCacheHealth.corrupt,
          error: '缓存内容与记录的校验值不符，已视为损坏',
        );
      }
      final inspection =
          await inspectRulesetBytesAsync(bytes, urlHint: ref.url);
      if (inspection.format != ref.format) {
        return RulesetCacheCheck(
          ref: ref,
          health: RulesetCacheHealth.corrupt,
          error: '缓存格式与记录不符（记录 ${ref.format}，实际 '
              '${inspection.format}）',
        );
      }
      if (inspection.format == 'binary') {
        SrsRuleSet.parse(inspection.storedBytes);
      }
      return RulesetCacheCheck(ref: ref, health: RulesetCacheHealth.ok);
    } on FormatException catch (e) {
      return RulesetCacheCheck(
        ref: ref,
        health: RulesetCacheHealth.corrupt,
        error: e.message,
      );
    } catch (e) {
      return RulesetCacheCheck(
        ref: ref,
        health: RulesetCacheHealth.corrupt,
        error: '缓存文件不可读：$e',
      );
    }
  }

  /// Clears an unusable cache record: returns [ref] with path /
  /// version / size dropped (so the compiler falls back to the
  /// remote URL and the next update re-downloads) and deletes
  /// the file when — and only when — it lies inside the cache
  /// directory. A healthy ref is returned unchanged.
  Future<RuleSetRef> clearUnusableCache(RuleSetRef ref) async {
    final RulesetCacheCheck check = await checkCached(ref);
    if (check.usable || check.health == RulesetCacheHealth.noPath) {
      return ref;
    }
    final String? path = ref.path;
    if (path != null &&
        path.isNotEmpty &&
        isPathInsideDirectory(path, directoryPath)) {
      try {
        await File(path).delete();
      } catch (_) {
        // Already gone / locked: clearing the record is what
        // unblocks startup; the file is overwritten on download.
      }
    }
    return ref.copyWith(
      clearCache: true,
      lastError: '本地缓存不可用（${check.error ?? check.health.name}），'
          '已清除，等待重新下载',
    );
  }
}

/// Health of a rule-set's on-disk cache copy.
enum RulesetCacheHealth {
  /// Cached file exists inside the cache dir and parses.
  ok,

  /// No local path recorded (never downloaded / already cleared).
  noPath,

  /// Recorded path points outside the cache directory (imported
  /// profile): must be dropped, never read or deleted.
  outsideCacheDir,

  /// Recorded path is inside the cache dir but the file is gone.
  missing,

  /// File exists but does not parse as its recorded format:
  /// handing it to the kernel would block startup.
  corrupt,
}

class RulesetCacheCheck {
  const RulesetCacheCheck({
    required this.ref,
    required this.health,
    this.error,
  });

  final RuleSetRef ref;
  final RulesetCacheHealth health;
  final String? error;

  bool get usable => health == RulesetCacheHealth.ok;
}

/// Drops everything an imported rule-set reference must not
/// carry into this install: the local [RuleSetRef.path] (another
/// device's / a hostile profile's file), version stamps and
/// cache metadata. Tag/url/format survive; the set re-downloads
/// into this install's cache directory. Import lanes should run
/// every externally-sourced ref through this.
RuleSetRef sanitizeImportedRulesetRef(RuleSetRef ref) {
  return RuleSetRef(
    tag: ref.tag,
    url: ref.url,
    format: ref.format == 'source' ? 'source' : 'binary',
    updateIntervalHours: ref.updateIntervalHours,
    enabled: ref.enabled,
    sourceId: ref.sourceId,
    displayName: ref.displayName,
    myRecommended: ref.myRecommended,
  );
}

/// Merges batch [results] into [current] by tag, preserving
/// [current]'s order and any refs added/removed while the
/// download ran (results for vanished tags are dropped, never
/// resurrected). Pure: the engine persists the returned list.
List<RuleSetRef> mergeRulesetResults(
  List<RuleSetRef> current,
  List<RulesetUpdateResult> results,
) {
  final Map<String, RuleSetRef> byTag = <String, RuleSetRef>{
    for (final RulesetUpdateResult r in results) r.ref.tag: r.ref,
  };
  return <RuleSetRef>[
    for (final RuleSetRef ref in current) byTag[ref.tag] ?? ref,
  ];
}

/// Outcome of updating one rule-set in a batch.
class RulesetUpdateResult {
  const RulesetUpdateResult({
    required this.ref,
    required this.updated,
    this.error,
  });

  final RuleSetRef ref;
  final bool updated;
  final String? error;
}

/// One failed download attempt, classified for retry decisions and
/// turned into a human sentence at the end.
class _AttemptFailure implements Exception {
  const _AttemptFailure(this.message, {required this.retryable});

  final String message;

  /// False only for definitive answers (404/401/403 from every
  /// source): retrying those just burns time.
  final bool retryable;

  @override
  String toString() => message;
}

/// Hedged race over [uris]: starts the first candidate immediately
/// and each next one [hedgeDelay] later (or at once when a started
/// candidate fails), so a blocked primary costs one hedge delay
/// instead of a full timeout, while a fast primary never spawns
/// mirror traffic at all. First success wins; losing clients are
/// force-closed. Throws the list of failures when all fail.
Future<T> _hedgedRace<T>(
  List<Uri> uris,
  Future<T> Function(Uri uri, void Function(HttpClient) register) attempt, {
  required Duration hedgeDelay,
}) {
  final completer = Completer<T>();
  final clients = <HttpClient>{};
  final failures = <_AttemptFailure>[];
  var started = 0;
  var pending = 0;
  var settled = false;
  Timer? hedgeTimer;

  void closeLosers() {
    hedgeTimer?.cancel();
    for (final client in clients) {
      client.close(force: true);
    }
    clients.clear();
  }

  void startNext() {
    if (settled || started >= uris.length) return;
    final uri = uris[started++];
    pending++;
    hedgeTimer?.cancel();
    if (started < uris.length) {
      hedgeTimer = Timer(hedgeDelay, startNext);
    }
    attempt(uri, clients.add).then((value) {
      pending--;
      if (settled) return;
      settled = true;
      closeLosers();
      completer.complete(value);
    }).catchError((Object e) {
      pending--;
      if (settled) return;
      failures.add(e is _AttemptFailure
          ? e
          : _AttemptFailure(e.toString(), retryable: true));
      if (started < uris.length) {
        // A started candidate died: bring the next mirror in now
        // instead of waiting out the hedge delay.
        startNext();
      } else if (pending == 0) {
        settled = true;
        closeLosers();
        completer.completeError(failures);
      }
    });
  }

  if (uris.isEmpty) {
    return Future<T>.error(
        const <_AttemptFailure>[_AttemptFailure('无可用下载源', retryable: false)]);
  }
  startNext();
  return completer.future;
}

/// Downloads [url] racing its mirror candidates, with retry rounds
/// and exponential backoff. Shared by [HttpRulesetUpdater] and the
/// custom rule-set add/refresh flow so every rule-set download gets
/// the same no-proxy behaviour.
///
/// [proxyPort] > 0 routes through the local mixed inbound first
/// (the "连接时走代理下载" path); if that route fails entirely it
/// falls back to a direct race, and vice versa is never needed
/// because direct is the default route. [validate] may reject the
/// bytes (throwing [FormatException]) to make the race continue to
/// the next mirror instead of accepting a stale/error page.
Future<({List<int> bytes, String host, bool viaProxy, String? stamp})>
    downloadBytesRacing(
  String url, {
  int proxyPort = 0,
  Duration timeout = const Duration(seconds: 30),
  Duration hedgeDelay = const Duration(milliseconds: 700),
  int maxRounds = 2,
  int maxBytes = 64 * 1024 * 1024,
  String userAgent = 'SkyLane/0.1 (sing-box client)',
  List<String> Function(String url)? candidatesFor,
  FutureOr<void> Function(List<int> bytes)? validate,
  void Function(int receivedBytes, int? totalBytes)? onProgress,
  Future<void> Function(Duration)? sleeper,
  HttpClient Function()? clientFactory,
}) async {
  final candidates =
      (candidatesFor ?? mirrorCandidatesFor)(url).map(Uri.parse).toList();
  final routes = <bool>[if (proxyPort > 0) true, false];
  final sleep = sleeper ?? ((d) => Future<void>.delayed(d));
  List<_AttemptFailure> failures = const <_AttemptFailure>[];
  var roundsTried = 0;

  for (final viaProxy in routes) {
    // The proxy route gets one round: if the mixed inbound is dead
    // we want the direct fallback quickly, not after backoff.
    final rounds = viaProxy ? 1 : maxRounds;
    for (var round = 1; round <= rounds; round++) {
      roundsTried++;
      try {
        final result =
            await _hedgedRace<({List<int> bytes, String host, String? stamp})>(
          candidates,
          (uri, register) => _downloadOnce(
            uri,
            register: register,
            viaProxy: viaProxy,
            proxyPort: proxyPort,
            timeout: timeout,
            maxBytes: maxBytes,
            userAgent: userAgent,
            validate: validate,
            onProgress: onProgress,
            clientFactory: clientFactory,
          ),
          hedgeDelay: hedgeDelay,
        );
        return (
          bytes: result.bytes,
          host: result.host,
          viaProxy: viaProxy,
          stamp: result.stamp,
        );
      } on List<_AttemptFailure> catch (e) {
        failures = e;
      }
      final retryable = failures.any((f) => f.retryable);
      if (!retryable || round == rounds) break;
      // Exponential backoff with a per-URL deterministic jitter so
      // a batch of sets does not retry in lockstep.
      final baseMs = 800 * (1 << (round - 1));
      final jitterMs = url.hashCode.abs() % 400;
      await sleep(Duration(milliseconds: baseMs + jitterMs));
    }
  }

  throw StateError(_summarizeFailures(
    failures,
    candidateCount: candidates.length,
    roundsTried: roundsTried,
    triedProxy: proxyPort > 0,
  ));
}

Future<({List<int> bytes, String host, String? stamp})> _downloadOnce(
  Uri uri, {
  required void Function(HttpClient) register,
  required bool viaProxy,
  required int proxyPort,
  required Duration timeout,
  required int maxBytes,
  required String userAgent,
  FutureOr<void> Function(List<int> bytes)? validate,
  void Function(int receivedBytes, int? totalBytes)? onProgress,
  HttpClient Function()? clientFactory,
}) async {
  final client = (clientFactory ?? HttpClient.new)();
  register(client);
  if (viaProxy) {
    // Mixed inbound requires auth (reserved probe users);
    // applyLocalProxy resolves the unified internal credential
    // for the running mode (ordinary local user, or LAN
    // credential when LAN sharing occupies the port) = normal
    // policy routing either way.
    applyLocalProxy(client, port: proxyPort);
  }
  try {
    final request = await client.openUrl('GET', uri).timeout(timeout);
    request.headers.set(HttpHeaders.userAgentHeader, userAgent);
    request.followRedirects = true;
    request.maxRedirects = 5;
    final response = await request.close().timeout(timeout);
    if (response.statusCode != HttpStatus.ok) {
      await response.drain<void>().timeout(timeout);
      throw _AttemptFailure(
        _humanHttpError(response.statusCode),
        retryable: response.statusCode == HttpStatus.tooManyRequests ||
            response.statusCode >= 500,
      );
    }
    // Stamp of the response actually serving these bytes, so the
    // stored version describes this content even when a mirror
    // won the race (a HEAD stamp from another mirror may not).
    final String? stamp = _responseStamp(response);
    final total = response.contentLength > 0 ? response.contentLength : null;
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(timeout)) {
      builder.add(chunk);
      if (builder.length > maxBytes) {
        throw _AttemptFailure(
          '规则集文件过大（超过 ${maxBytes ~/ (1024 * 1024)} MB），已中止下载',
          retryable: false,
        );
      }
      onProgress?.call(builder.length, total);
    }
    final bytes = builder.takeBytes();
    if (bytes.isEmpty) {
      throw _AttemptFailure('${uri.host} 返回了空文件', retryable: true);
    }
    try {
      await validate?.call(bytes);
    } on FormatException catch (e) {
      throw _AttemptFailure('下载到的内容不是规则集：${e.message}', retryable: true);
    }
    return (bytes: bytes, host: uri.host, stamp: stamp);
  } on _AttemptFailure {
    rethrow;
  } catch (e) {
    throw _AttemptFailure(_humanTransportError(e, uri), retryable: true);
  } finally {
    client.close(force: true);
  }
}

/// ETag (unquoted) or Last-Modified of [response], or null.
String? _responseStamp(HttpClientResponse response) {
  final String? etag = response.headers.value(HttpHeaders.etagHeader);
  if (etag != null && etag.isNotEmpty) {
    return etag.replaceAll('"', '').trim();
  }
  return response.headers.value(HttpHeaders.lastModifiedHeader);
}

/// Plain-Chinese reason for an HTTP failure status.
String _humanHttpError(int statusCode) {
  switch (statusCode) {
    case HttpStatus.notFound:
    case HttpStatus.gone:
      return '地址不存在（HTTP $statusCode），请检查链接是否正确，'
          '或文件已被删除 / 改名';
    case HttpStatus.unauthorized:
    case HttpStatus.forbidden:
      return '服务器拒绝访问（HTTP $statusCode），链接可能需要登录'
          '或已过期';
    case HttpStatus.tooManyRequests:
      return '请求太频繁被限流（HTTP 429），稍后再试';
    default:
      if (statusCode >= 500) {
        return '服务器暂时不可用（HTTP $statusCode），稍后重试';
      }
      return '下载失败（HTTP $statusCode）';
  }
}

/// Plain-Chinese reason for a transport-level failure.
String _humanTransportError(Object error, Uri uri) {
  if (error is TimeoutException) {
    return '连接 ${uri.host} 超时，网络可能不通或需要代理';
  }
  if (error is SocketException) {
    return '无法连接 ${uri.host}，请检查网络';
  }
  if (error is StateError) return error.message.toString();
  if (error is HttpException) return '与 ${uri.host} 的连接中断，请重试';
  return '下载失败：$error';
}

/// One human sentence for a fully-failed download: the most useful
/// root cause, how hard we tried, and what to do next.
String _summarizeFailures(
  List<_AttemptFailure> failures, {
  required int candidateCount,
  required int roundsTried,
  required bool triedProxy,
}) {
  if (failures.isEmpty) return '下载失败：无可用下载源';
  // Prefer a definitive answer (404 etc.) over transport noise;
  // otherwise the last failure is the freshest signal.
  final definitive = failures.where((f) => !f.retryable).map((f) => f.message);
  final cause =
      definitive.isNotEmpty ? definitive.first : failures.last.message;
  final tried = <String>[
    if (candidateCount > 1) '已尝试 $candidateCount 个下载源',
    if (roundsTried > 1) '重试 $roundsTried 轮',
    if (triedProxy) '代理与直连都试过',
  ].join('，');
  final hint = definitive.isNotEmpty ? '' : '。可先连接代理再更新，或稍后重试';
  return '$cause${tried.isEmpty ? '' : '（$tried）'}$hint';
}

/// Real network updater on dart:io [HttpClient]: hedged mirror
/// racing + retry/backoff (see [downloadBytesRacing]), so rule-set
/// downloads work without a proxy on networks where the primary
/// raw host is blocked.
class HttpRulesetUpdater extends LocalRulesetUpdater {
  HttpRulesetUpdater({
    required super.directoryPath,
    this.userAgent = 'SkyLane/0.1 (sing-box client)',
    this.timeout = const Duration(seconds: 30),
    this.maxBytes = 64 * 1024 * 1024,
    this.proxyPort = 0,
    this.hedgeDelay = const Duration(milliseconds: 700),
    this.maxRounds = 2,
    HttpClient Function()? clientFactory,
    List<String> Function(String url)? candidatesFor,
    Future<void> Function(Duration)? sleeper,
  })  : _clientFactory = clientFactory ?? HttpClient.new,
        _candidatesFor = candidatesFor ?? mirrorCandidatesFor,
        _sleeper = sleeper;

  final String userAgent;
  final Duration timeout;
  final int maxBytes;

  /// Local mixed inbound port to download through when > 0 (only
  /// passed while connected and the setting is on); a failed proxy
  /// route falls back to direct automatically.
  final int proxyPort;
  final Duration hedgeDelay;
  final int maxRounds;
  final HttpClient Function() _clientFactory;
  final List<String> Function(String url) _candidatesFor;
  final Future<void> Function(Duration)? _sleeper;

  Uri _uriFor(RuleSetRef ref) {
    final url = ref.url;
    if (url == null || url.isEmpty) {
      throw StateError('rule-set ${ref.tag} has no remote URL');
    }
    return Uri.parse(url);
  }

  List<Uri> _candidateUris(RuleSetRef ref) =>
      _candidatesFor(_uriFor(ref).toString()).map(Uri.parse).toList();

  String? _stampOf(HttpClientResponse response) => _responseStamp(response);

  @override
  Future<RulesetUpdateCheck> check(RuleSetRef ref) async {
    if (!ref.isRemote) {
      return RulesetUpdateCheck(
        ref: ref,
        hasUpdate: false,
        message: '本地规则集，无远程源',
      );
    }
    final local = File(trustedCachePathFor(ref));
    final hasLocal = await local.exists();
    // HEAD race over the same mirrors: one blocked host must not
    // serialise 30s timeouts before the update even starts.
    for (final viaProxy in <bool>[if (proxyPort > 0) true, false]) {
      try {
        final stamp = await _hedgedRace<String?>(
          _candidateUris(ref),
          (uri, register) async {
            final client = _clientFactory();
            register(client);
            if (viaProxy) {
              applyLocalProxy(client, port: proxyPort);
            }
            try {
              final request =
                  await client.openUrl('HEAD', uri).timeout(timeout);
              request.headers.set(HttpHeaders.userAgentHeader, userAgent);
              request.followRedirects = true;
              request.maxRedirects = 5;
              final response = await request.close().timeout(timeout);
              await response.drain<void>().timeout(timeout);
              if (response.statusCode != HttpStatus.ok) {
                throw _AttemptFailure(
                  'HTTP ${response.statusCode} (${uri.host})',
                  retryable: response.statusCode >= 500,
                );
              }
              return _stampOf(response);
            } on _AttemptFailure {
              rethrow;
            } catch (e) {
              throw _AttemptFailure(_humanTransportError(e, uri),
                  retryable: true);
            } finally {
              client.close(force: true);
            }
          },
          hedgeDelay: hedgeDelay,
        );
        // Both stamps known: compare them. Either side unknown
        // (bundled copy, stamp-less server): fall back to cache
        // age, otherwise every check would claim an update and
        // re-download identical bytes forever.
        final bool hasUpdate;
        if (!hasLocal) {
          hasUpdate = true;
        } else if (stamp != null && ref.version != null) {
          hasUpdate = stamp != ref.version;
        } else if (ref.updateIntervalHours <= 0) {
          hasUpdate = false;
        } else {
          final Duration age =
              DateTime.now().difference(await local.lastModified());
          hasUpdate = age.inHours >= ref.updateIntervalHours;
        }
        return RulesetUpdateCheck(
          ref: ref,
          hasUpdate: hasUpdate,
          remoteVersion: stamp,
          message: hasUpdate ? '有新版本' : '已是最新',
        );
      } on List<_AttemptFailure> {
        // Try the next route (proxy -> direct), then local fallback.
        continue;
      }
    }
    final fallback = await super.check(ref);
    return RulesetUpdateCheck(
      ref: ref,
      hasUpdate: fallback.hasUpdate,
      message: '网络检查失败，按本地缓存判断',
    );
  }

  @override
  Future<List<int>> download(RuleSetRef ref) async =>
      (await downloadWithSource(ref)).bytes;

  /// Download racing primary + mirrors; reports serving host and
  /// whether the proxy route served it.
  Future<({List<int> bytes, String source, bool viaProxy, String? stamp})>
      downloadWithSource(
    RuleSetRef ref, {
    void Function(int receivedBytes, int? totalBytes)? onProgress,
  }) async {
    try {
      final result = await downloadBytesRacing(
        _uriFor(ref).toString(),
        proxyPort: proxyPort,
        timeout: timeout,
        hedgeDelay: hedgeDelay,
        maxRounds: maxRounds,
        maxBytes: maxBytes,
        userAgent: userAgent,
        candidatesFor: _candidatesFor,
        validate: (bytes) async {
          final inspection =
              await inspectRulesetBytesAsync(bytes, urlHint: ref.url);
          if (inspection.format == 'binary') {
            SrsRuleSet.parse(inspection.storedBytes);
          }
        },
        onProgress: onProgress,
        sleeper: _sleeper,
        clientFactory: _clientFactory,
      );
      return (
        bytes: result.bytes,
        source: result.host,
        viaProxy: result.viaProxy,
        stamp: result.stamp,
      );
    } on StateError catch (e) {
      throw StateError('规则集「${ref.displayName ?? ref.tag}」下载失败：${e.message}');
    }
  }

  @override
  Future<RuleSetRef> update(
    RuleSetRef ref, {
    bool force = false,
    void Function(int receivedBytes, int? totalBytes)? onProgress,
  }) async {
    if (!ref.isRemote) return ref;
    final result = await check(ref);
    final local = File(trustedCachePathFor(ref));
    if (!force && !result.hasUpdate && await local.exists()) {
      return ref.path == local.path ? ref : ref.copyWith(path: local.path);
    }
    final downloaded = await downloadWithSource(ref, onProgress: onProgress);
    return atomicReplace(
      ref,
      downloaded.bytes,
      // GET response's own stamp only: the HEAD stamp may be
      // from a different mirror serving different bytes.
      version: downloaded.stamp,
      source: downloaded.source,
    );
  }

  /// Repairs a broken cache copy: validates it, clears the
  /// record (deleting only inside the cache dir) when unusable,
  /// then force re-downloads when the set is remote. A healthy
  /// cache is returned untouched; a local-only set with a broken
  /// cache comes back cleared with [RuleSetRef.lastError] set.
  Future<RuleSetRef> repairAndRedownload(RuleSetRef ref) async {
    final RulesetCacheCheck check = await checkCached(ref);
    if (check.usable) return ref;
    final RuleSetRef cleared = await clearUnusableCache(ref);
    if (!cleared.isRemote) return cleared;
    return update(cleared, force: true);
  }

  /// Batch update with per-set failure isolation and progress.
  ///
  /// Runs [concurrency] downloads in parallel: sequential updates
  /// meant one blocked mirror multiplied by every set, which could
  /// stall first connect for many minutes. Result order matches
  /// [refs]. [onDownloadProgress] reports per-set byte progress.
  ///
  /// [onMerged] fires once, after every download settled, with
  /// the results already merged into [refs] via
  /// [mergeRulesetResults] — the engine persists that list and
  /// hot-reloads, instead of merging ad hoc at each call site
  /// (which lost updates when a download outlived its budget).
  Future<List<RulesetUpdateResult>> updateAll(
    List<RuleSetRef> refs, {
    bool force = false,
    int concurrency = 6,
    void Function(int done, int total, String tag)? onProgress,
    void Function(String tag, int receivedBytes, int? totalBytes)?
        onDownloadProgress,
    void Function(
      List<RulesetUpdateResult> results,
      List<RuleSetRef> mergedRefs,
    )? onMerged,
  }) async {
    final results = List<RulesetUpdateResult?>.filled(refs.length, null);
    var next = 0;
    var done = 0;
    Future<void> worker() async {
      while (next < refs.length) {
        final index = next++;
        final ref = refs[index];
        onProgress?.call(done, refs.length, ref.tag);
        if (!ref.isRemote) {
          results[index] = RulesetUpdateResult(ref: ref, updated: false);
        } else {
          try {
            final before = ref.version;
            final beforeHash = ref.contentHash;
            final after = await update(
              ref,
              force: force,
              onProgress: onDownloadProgress == null
                  ? null
                  : (received, total) =>
                      onDownloadProgress(ref.tag, received, total),
            );
            results[index] = RulesetUpdateResult(
              ref: after,
              updated: force ||
                  after.version != before ||
                  after.contentHash != beforeHash ||
                  ref.path == null,
            );
          } catch (e) {
            final message =
                e is StateError ? e.message.toString() : e.toString();
            results[index] = RulesetUpdateResult(
              ref: ref.copyWith(lastError: message),
              updated: false,
              error: message,
            );
          }
        }
        done++;
        onProgress?.call(done, refs.length, ref.tag);
      }
    }

    final workers = concurrency.clamp(1, refs.isEmpty ? 1 : refs.length);
    await Future.wait(List.generate(workers, (_) => worker()));
    final List<RulesetUpdateResult> settled =
        results.cast<RulesetUpdateResult>();
    onMerged?.call(settled, mergeRulesetResults(refs, settled));
    return settled;
  }
}
