/// Pointing a dart:io [HttpClient] at the local mixed inbound.
///
/// The mixed inbound requires authentication since the compiler
/// emits reserved users on it (see probe_auth.dart), so every
/// internal client that proxies through 127.0.0.1:mixedPort must
/// present a username: [kLocalProxyUsername] for ordinary
/// traffic (normal policy routing), or a `probe-<poolId>` user
/// to measure one exit pool.
///
/// Mechanism, verified against a local auth-requiring proxy:
/// `findProxy` returns the plain `PROXY 127.0.0.1:<port>` line
/// and [HttpClient.addProxyCredentials] with an empty realm
/// makes Dart send `Proxy-Authorization: Basic ...`
/// pre-emptively, in plain GETs and in the CONNECT tunnel for
/// HTTPS alike. Embedding `user:pass@` in the findProxy line
/// also works, but pool ids are not guaranteed URL-safe, so the
/// credentials API is the one used everywhere.
library;

import 'dart:io';

import 'probe_auth.dart';

/// Routes [client] through the mixed inbound on [port] as
/// [username] (default: ordinary local traffic). [password]
/// defaults to the current random [localProxyPassword] — the
/// same value the compiler embedded in the running config;
/// callers pass it explicitly only for the LAN credentials in
/// the LAN-shares-mixed-port configuration. A non-positive
/// [port] means direct: no proxy, no credentials.
void applyLocalProxy(
  HttpClient client, {
  required int port,
  String username = kLocalProxyUsername,
  String? password,
}) {
  if (port <= 0) {
    client.findProxy = (Uri _) => 'DIRECT';
    return;
  }
  client.findProxy = (Uri _) => 'PROXY 127.0.0.1:$port';
  client.addProxyCredentials(
    '127.0.0.1',
    port,
    '',
    HttpClientBasicCredentials(username, password ?? localProxyPassword),
  );
}
