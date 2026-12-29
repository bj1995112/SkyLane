/// Pointing a dart:io [HttpClient] at the local mixed inbound.
///
/// The mixed inbound requires authentication since the compiler
/// emits reserved users on it (see probe_auth.dart), so every
/// internal client that proxies through 127.0.0.1:mixedPort must
/// present a credential: [kLocalProxyUsername] for ordinary
/// traffic (normal policy routing), or a `probe-<poolId>` user
/// to measure one exit pool. Which password that is — copyable
/// local, internal probe, or the LAN credential when LAN
/// sharing occupies the mixed port — is decided in exactly one
/// place, [resolveInternalProxyCredential]; callers only say
/// which user they mean. Subscription fetch, rule-set download,
/// diagnostics and the network card all come through here, so
/// they cannot drift apart per caller again (under LAN sharing
/// only the network card used to adapt and the rest got 407).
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
/// [username] (default: ordinary local traffic). The password
/// is resolved by [resolveInternalProxyCredential] for the
/// running kernel's mode; [password] is only an explicit
/// fallback for non-probe users (e.g. a caller-supplied LAN
/// credential) and is ignored for probe users, whose password
/// is internal-only. A non-positive [port] means direct: no
/// proxy, no credentials.
void applyLocalProxy(
  HttpClient client, {
  required int port,
  String username = kLocalProxyUsername,
  String? password,
}) {
  final InternalProxyCredential? credential = resolveInternalProxyCredential(
    port: port,
    username: username,
    explicitPassword: password,
  );
  if (credential == null) {
    client.findProxy = (Uri _) => 'DIRECT';
    return;
  }
  client.findProxy = (Uri _) => 'PROXY 127.0.0.1:$port';
  client.addProxyCredentials(
    '127.0.0.1',
    port,
    '',
    HttpClientBasicCredentials(credential.username, credential.password),
  );
}
