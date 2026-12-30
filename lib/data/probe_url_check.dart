/// Real-request reachability check for a candidate per-pool
/// probe URL （保存前测通）: a plain GET from this device, no
/// proxy plumbing of our own (when the VPN is connected the
/// request rides the TUN like any app traffic). 2xx/3xx after
/// redirects counts as reachable; anything else is reported
/// with a plain-Chinese reason and the caller must not save.
library;

import 'dart:async';
import 'dart:io';

import '../core/models.dart' show ExitPool;

/// Result of [checkProbeUrlReachable]: [ok] true, or [error]
/// saying why not （格式不对 / HTTP 状态 / 超时 / 连不上）.
typedef ProbeUrlCheckResult = ({bool ok, String? error});

/// GETs [url] for real. [clientFactory] is injectable for
/// tests; production uses a plain [HttpClient].
Future<ProbeUrlCheckResult> checkProbeUrlReachable(
  String url, {
  Duration timeout = const Duration(seconds: 8),
  HttpClient Function()? clientFactory,
}) async {
  final String target = url.trim();
  if (!ExitPool.isValidProbeUrl(target)) {
    return (ok: false, error: '网址格式不对，需 http(s) 开头的完整网址');
  }
  final HttpClient client = (clientFactory ?? HttpClient.new)()
    ..connectionTimeout = timeout;
  try {
    final HttpClientRequest request =
        await client.getUrl(Uri.parse(target)).timeout(timeout);
    request.headers.set(HttpHeaders.userAgentHeader, 'SkyLane probe check');
    final HttpClientResponse response = await request.close().timeout(timeout);
    // Drain only a bounded prefix: a probe URL should answer
    // tiny (204), and a user pasting a full web page must not
    // make the save gate download it all.
    int drained = 0;
    await for (final List<int> chunk in response.timeout(timeout)) {
      drained += chunk.length;
      if (drained > 64 * 1024) break;
    }
    if (response.statusCode >= 200 && response.statusCode < 400) {
      return (ok: true, error: null);
    }
    return (ok: false, error: 'HTTP ${response.statusCode}');
  } on TimeoutException {
    return (ok: false, error: '请求超时（${timeout.inSeconds} 秒）');
  } on HandshakeException {
    return (ok: false, error: 'TLS 握手失败（证书或协议问题）');
  } on SocketException catch (e) {
    final String raw = e.message.toLowerCase();
    return (
      ok: false,
      error: raw.contains('timed out') || raw.contains('timeout')
          ? '请求超时（${timeout.inSeconds} 秒）'
          : '连不上（${e.message}）',
    );
  } catch (e) {
    final String raw = '$e'.toLowerCase();
    return (
      ok: false,
      error: raw.contains('timed out') || raw.contains('timeout')
          ? '请求超时（${timeout.inSeconds} 秒）'
          : '无法连接',
    );
  } finally {
    client.close(force: true);
  }
}
