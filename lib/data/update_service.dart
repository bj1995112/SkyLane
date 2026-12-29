/// App update check + APK download against GitHub Releases.
///
/// Check is real (api.github.com latest release); download streams
/// the release APK asset to a local file with progress, verifies
/// its SHA-256 against the release's checksum (the asset `digest`
/// from the GitHub API and/or the `<apk>.sha256` asset CI
/// publishes), and only then hands it to the caller for the
/// platform installer (KernelChannel.installApk / FileProvider).
/// A release with no checksum, or bytes that do not match it, are
/// refused (fail-closed): the partial file is deleted and nothing
/// reaches the installer. Newness is decided by versionCode when
/// the release notes carry one (CI writes it there), falling back
/// to the versionName comparison. Nothing here pretends a failed
/// check means "already latest": failures surface as
/// [UpdateCheckResult.error] text for the UI to show verbatim.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../app/app_config.dart';

/// One downloadable APK asset of a release.
class ApkAsset {
  const ApkAsset({
    required this.name,
    required this.url,
    required this.size,
    this.sha256Digest,
    this.sha256Url,
  });

  final String name;
  final String url;

  /// Bytes, 0 when the release metadata does not say.
  final int size;

  /// Expected SHA-256 (lowercase hex) from the GitHub asset
  /// `digest` field, when the API provides one.
  final String? sha256Digest;

  /// Download URL of the matching `<name>.sha256` release asset,
  /// when the release publishes one (CI always does).
  final String? sha256Url;

  /// True when some checksum source exists to verify against.
  bool get hasChecksum =>
      (sha256Digest != null && sha256Digest!.isNotEmpty) ||
      (sha256Url != null && sha256Url!.isNotEmpty);
}

class UpdateInfo {
  const UpdateInfo({
    required this.tag,
    required this.htmlUrl,
    required this.isNewer,
    this.apk,
    this.notes = '',
    this.remoteVersionCode,
  });

  final String tag;
  final String? htmlUrl;
  final bool isNewer;
  final ApkAsset? apk;
  final String notes;

  /// versionCode parsed from the release notes (CI writes
  /// `versionCode N` there), null when the notes do not carry one.
  final int? remoteVersionCode;
}

class UpdateCheckResult {
  const UpdateCheckResult({this.info, this.error});

  final UpdateInfo? info;

  /// Human-readable failure (404 / HTTP / network), null on success.
  final String? error;

  bool get ok => info != null;

  /// One-line summary persisted as lastUpdateCheckResult.
  String get summary {
    final UpdateInfo? i = info;
    if (i == null) return error ?? '检查失败';
    if (i.isNewer) {
      final String code = i.remoteVersionCode == null
          ? ''
          : '，versionCode ${i.remoteVersionCode}';
      return '发现新版本 ${i.tag}$code（当前 ${AppConfig.versionLabel}）';
    }
    return '已是最新版本（最新发布 ${i.tag}）';
  }
}

/// Numeric semver-ish comparison; `v1.2.3-custom.1` vs `0.1.0`.
/// Pre-release suffixes are ignored beyond the numeric core, which
/// matches how SkyLane tags its releases.
bool isNewerVersion(String tag, String current) {
  List<int> parse(String v) {
    final String core =
        v.trim().replaceFirst(RegExp(r'^v'), '').split('-').first;
    return core
        .split('.')
        .map((String p) =>
            int.tryParse(p.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0)
        .toList();
  }

  final List<int> a = parse(tag);
  final List<int> b = parse(current);
  for (int i = 0; i < a.length || i < b.length; i++) {
    final int x = i < a.length ? a[i] : 0;
    final int y = i < b.length ? b[i] : 0;
    if (x != y) return x > y;
  }
  return false;
}

/// Extracts the remote versionCode from release [notes]. CI writes
/// `SkyLane vX.Y.Z（versionName X.Y.Z，versionCode N）`; tolerate
/// `versionCode: N` / `versionCode=N` spellings too. Null when the
/// notes carry no usable value.
int? parseRemoteVersionCode(String notes) {
  final RegExpMatch? m =
      RegExp(r'versionCode\s*[:=：]?\s*(\d+)', caseSensitive: false)
          .firstMatch(notes);
  if (m == null) return null;
  final int? code = int.tryParse(m.group(1)!);
  return (code == null || code <= 0) ? null : code;
}

/// Whether a release is an installable update. When the remote
/// versionCode is known it is authoritative (Android refuses a
/// lower-or-equal code no matter what the versionName says, and a
/// same-name re-release with a higher code IS an update); without
/// it, fall back to the versionName comparison.
bool isNewerRelease(
  String tag,
  String currentVersion, {
  int? remoteVersionCode,
  int currentBuildNumber = AppConfig.buildNumber,
}) {
  if (remoteVersionCode != null) {
    return remoteVersionCode > currentBuildNumber;
  }
  return isNewerVersion(tag, currentVersion);
}

/// Parses a `sha256sum`-style checksum file body
/// (`<hex>  <file name>` per line, or a bare hex digest). When
/// [expectedFileName] is given, a line naming a different file is
/// ignored, so a multi-file checksum list cannot pin the wrong
/// bytes. Returns lowercase hex, or null when nothing usable.
String? parseSha256File(String text, {String? expectedFileName}) {
  final RegExp hexRe = RegExp(r'\b([0-9a-fA-F]{64})\b');
  for (final String rawLine in text.split(RegExp(r'\r?\n'))) {
    final String line = rawLine.trim();
    if (line.isEmpty) continue;
    final RegExpMatch? m = hexRe.firstMatch(line);
    if (m == null) continue;
    if (expectedFileName != null) {
      final String rest = line.substring(m.end).trim();
      // A named line must name our file (allow the `*name` binary
      // marker and a leading path); a bare digest line is fine.
      if (rest.isNotEmpty) {
        final String named =
            rest.replaceFirst(RegExp(r'^\*'), '').split('/').last;
        if (named != expectedFileName) continue;
      }
    }
    return m.group(1)!.toLowerCase();
  }
  return null;
}

/// Normalises a GitHub asset `digest` value (`sha256:<hex>`) to
/// lowercase hex; null when absent or malformed.
String? parseAssetDigest(Object? digest) {
  final String value = digest?.toString().trim() ?? '';
  final RegExpMatch? m =
      RegExp(r'^sha256:([0-9a-fA-F]{64})$').firstMatch(value);
  return m?.group(1)?.toLowerCase();
}

/// Picks the APK asset to install: prefers an arm64 release APK,
/// then any arm64 APK, then any `.apk`. The matching
/// `<name>.sha256` asset and the GitHub `digest` field ride along
/// for download verification. Null when the release has no APK
/// asset (download then falls back to the release page).
ApkAsset? pickApkAsset(List<dynamic> assets) {
  final List<ApkAsset> apks = <ApkAsset>[];
  final Map<String, String> checksumUrls = <String, String>{};
  for (final Object? raw in assets) {
    if (raw is! Map) continue;
    final Map<String, dynamic> asset =
        raw.map((k, v) => MapEntry<String, dynamic>(k.toString(), v));
    final String name = asset['name']?.toString() ?? '';
    final String url = asset['browser_download_url']?.toString() ?? '';
    if (name.isEmpty || url.isEmpty) continue;
    if (name.toLowerCase().endsWith('.apk.sha256')) {
      checksumUrls[name.substring(0, name.length - '.sha256'.length)] = url;
      continue;
    }
    if (!name.toLowerCase().endsWith('.apk')) continue;
    apks.add(ApkAsset(
      name: name,
      url: url,
      size: (asset['size'] as num?)?.toInt() ?? 0,
      sha256Digest: parseAssetDigest(asset['digest']),
    ));
  }
  if (apks.isEmpty) return null;
  int score(ApkAsset a) {
    final String n = a.name.toLowerCase();
    int s = 0;
    if (n.contains('arm64')) s += 4;
    if (n.contains('release')) s += 2;
    if (n.contains('debug')) s -= 2;
    if (n.contains('x86')) s -= 4;
    // A verifiable asset beats an unverifiable twin: download is
    // fail-closed without a checksum.
    if (a.sha256Digest != null || checksumUrls.containsKey(a.name)) s += 1;
    return s;
  }

  apks.sort((ApkAsset a, ApkAsset b) => score(b).compareTo(score(a)));
  final ApkAsset picked = apks.first;
  return ApkAsset(
    name: picked.name,
    url: picked.url,
    size: picked.size,
    sha256Digest: picked.sha256Digest,
    sha256Url: checksumUrls[picked.name],
  );
}

/// Parses a GitHub `releases/latest` JSON body. Split out for tests.
UpdateInfo parseReleaseJson(
  Map<String, dynamic> json, {
  String currentVersion = AppConfig.version,
  int currentBuildNumber = AppConfig.buildNumber,
}) {
  final String tag = json['tag_name']?.toString() ?? '';
  final Object? assets = json['assets'];
  final String notes = json['body']?.toString() ?? '';
  final int? remoteVersionCode = parseRemoteVersionCode(notes);
  return UpdateInfo(
    tag: tag,
    htmlUrl: json['html_url']?.toString(),
    isNewer: tag.isNotEmpty &&
        isNewerRelease(
          tag,
          currentVersion,
          remoteVersionCode: remoteVersionCode,
          currentBuildNumber: currentBuildNumber,
        ),
    apk: assets is List ? pickApkAsset(assets) : null,
    notes: notes,
    remoteVersionCode: remoteVersionCode,
  );
}

class UpdateService {
  UpdateService({HttpClient Function()? clientFactory})
      : _clientFactory = clientFactory ?? HttpClient.new;

  final HttpClient Function() _clientFactory;

  static final Uri latestReleaseUri = Uri.https(
    'api.github.com',
    '/repos/bj1995112/SkyLane/releases/latest',
  );

  Future<UpdateCheckResult> checkLatest() async {
    final HttpClient client = _clientFactory()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final HttpClientRequest request = await client
          .getUrl(latestReleaseUri)
          .timeout(const Duration(seconds: 12));
      request.headers
          .set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      request.headers.set(
        HttpHeaders.userAgentHeader,
        'SkyLane/${AppConfig.version}',
      );
      final HttpClientResponse response =
          await request.close().timeout(const Duration(seconds: 12));
      final String body = await response.transform(utf8.decoder).join();
      if (response.statusCode == 404) {
        return const UpdateCheckResult(
          error: '未找到发布信息（仓库可能暂无 Release 或不可公开访问）',
        );
      }
      if (response.statusCode != 200) {
        return UpdateCheckResult(error: '检查失败：HTTP ${response.statusCode}');
      }
      final Object? decoded = jsonDecode(body);
      if (decoded is! Map) {
        return const UpdateCheckResult(error: '发布信息不完整（无法解析）');
      }
      final UpdateInfo info = parseReleaseJson(
        decoded.map((k, v) => MapEntry<String, dynamic>(k.toString(), v)),
      );
      if (info.tag.isEmpty) {
        return const UpdateCheckResult(error: '发布信息不完整（缺少版本号）');
      }
      return UpdateCheckResult(info: info);
    } catch (e) {
      return UpdateCheckResult(error: '检查失败：网络错误（$e）');
    } finally {
      client.close(force: true);
    }
  }

  /// Downloads [asset] into [directory] (created if needed),
  /// reporting 0..1 progress (null fraction when size unknown).
  /// Writes to a `.part` file and renames only after the size and
  /// SHA-256 both verify, so a killed or tampered download never
  /// leaves an APK the installer would accept. Fail-closed: no
  /// checksum source (asset digest / `.sha256` asset), a checksum
  /// fetch failure, or a digest mismatch all refuse the download.
  /// Throws on HTTP/network/size/checksum mismatch; caller shows
  /// the error.
  Future<File> downloadApk(
    ApkAsset asset,
    Directory directory, {
    void Function(double? fraction, int receivedBytes)? onProgress,
  }) async {
    await directory.create(recursive: true);
    final String safeName =
        asset.name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final File part = File('${directory.path}/$safeName.part');
    final File target = File('${directory.path}/$safeName');
    final HttpClient client = _clientFactory()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final String expectedSha256 = await _resolveExpectedSha256(asset, client);
      final HttpClientRequest request =
          await client.getUrl(Uri.parse(asset.url));
      request.headers.set(
        HttpHeaders.userAgentHeader,
        'SkyLane/${AppConfig.version}',
      );
      // GitHub asset URLs redirect to signed storage; HttpClient
      // follows GET redirects by default.
      final HttpClientResponse response = await request.close();
      if (response.statusCode != 200) {
        throw HttpException('下载失败：HTTP ${response.statusCode}');
      }
      final int total = asset.size > 0 ? asset.size : response.contentLength;
      int received = 0;
      Digest? downloadedDigest;
      final ByteConversionSink hashSink = sha256.startChunkedConversion(
        ChunkedConversionSink<Digest>.withCallback(
          (List<Digest> digests) => downloadedDigest = digests.single,
        ),
      );
      final IOSink sink = part.openWrite();
      try {
        await for (final List<int> chunk in response) {
          sink.add(chunk);
          hashSink.add(chunk);
          received += chunk.length;
          onProgress?.call(
            total > 0 ? (received / total).clamp(0.0, 1.0).toDouble() : null,
            received,
          );
        }
        await sink.flush();
      } finally {
        await sink.close();
        hashSink.close();
      }
      if (asset.size > 0 && received != asset.size) {
        throw HttpException(
          '下载不完整：收到 $received 字节，应为 ${asset.size} 字节',
        );
      }
      final String actualSha256 = downloadedDigest?.toString() ?? '';
      if (actualSha256 != expectedSha256) {
        throw HttpException(
          'SHA-256 校验失败：下载文件与发布校验值不一致，已拒绝安装'
          '（期望 $expectedSha256，实际 $actualSha256）',
        );
      }
      if (await target.exists()) await target.delete();
      return await part.rename(target.path);
    } catch (_) {
      try {
        if (await part.exists()) await part.delete();
      } catch (_) {}
      rethrow;
    } finally {
      client.close(force: true);
    }
  }

  /// Expected SHA-256 for [asset]: the GitHub asset digest when
  /// present, otherwise the published `.sha256` file. When both
  /// exist they must agree. Throws (refusing the download) when
  /// neither exists or the checksum file cannot be fetched/parsed.
  Future<String> _resolveExpectedSha256(
    ApkAsset asset,
    HttpClient client,
  ) async {
    String? fromFile;
    final String? sha256Url = asset.sha256Url;
    if (sha256Url != null && sha256Url.isNotEmpty) {
      final HttpClientRequest request =
          await client.getUrl(Uri.parse(sha256Url));
      request.headers.set(
        HttpHeaders.userAgentHeader,
        'SkyLane/${AppConfig.version}',
      );
      final HttpClientResponse response = await request.close();
      final String body = await response.transform(utf8.decoder).join();
      if (response.statusCode != 200) {
        throw HttpException(
          '获取 SHA-256 校验文件失败：HTTP ${response.statusCode}，已拒绝下载安装',
        );
      }
      fromFile = parseSha256File(body, expectedFileName: asset.name);
      if (fromFile == null) {
        throw const HttpException(
          'SHA-256 校验文件内容无法解析，已拒绝下载安装',
        );
      }
    }
    final String? digest = asset.sha256Digest?.toLowerCase();
    if (digest != null &&
        digest.isNotEmpty &&
        fromFile != null &&
        digest != fromFile) {
      throw const HttpException(
        '发布校验信息不一致（资产 digest 与 .sha256 文件不同），已拒绝下载安装',
      );
    }
    final String? expected =
        (digest != null && digest.isNotEmpty) ? digest : fromFile;
    if (expected == null) {
      throw const HttpException(
        '该发布没有 SHA-256 校验信息，已拒绝应用内下载安装；'
        '请到发布页核对校验值后手动安装',
      );
    }
    return expected;
  }
}
