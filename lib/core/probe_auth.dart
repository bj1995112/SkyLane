/// Reserved usernames on the loopback proxy inbounds.
///
/// sing-box only populates route-rule `auth_user` for an
/// authenticated SOCKS/HTTP client, and a non-empty inbound
/// `users` list makes authentication mandatory for *every*
/// client of that inbound (official mixed-inbound docs: "No
/// authentication required if empty"). The compiler therefore
/// emits, on the loopback mixed inbound only:
///
/// - [kLocalProxyUsername]: the app's own ordinary local-proxy
///   traffic (subscription fetch via proxy, rule-set download,
///   leak/unlock diagnostics). No route rule matches it, so it
///   follows normal policy routing exactly as the previously
///   unauthenticated traffic did.
/// - `probe-<poolId>` per exit pool, plus [kProbeDirectUsername]:
///   network-card exit measurement. Top route rules pin each
///   probe user to that pool's outbound (or direct), so the
///   measured exit is the selected pool's, not whatever policy
///   routing would have picked for the probe domain.
///
/// The extra loopback SOCKS/HTTP inbounds carry the same user
/// list, so no loopback proxy port is usable without the
/// credential: another app on the device can no longer silently
/// ride the tunnel (or pick an exit pool) through any of them.
///
/// The password ([localProxyPassword]) is random, never a fixed
/// public constant: generated with [Random.secure] when first
/// needed in this process and rotated by the engine on every
/// app-initiated connect, so each kernel start from the app gets
/// a fresh credential. Internal clients and the compiler read
/// the same process-wide value, which is what keeps them in
/// sync across hot reloads. The one start path that does not
/// recompile — boot recovery / QS tile / shortcut resuming the
/// last-known-good config without Flutter — reuses the password
/// embedded in that saved config; when the app later opens and
/// adopts the running kernel, the engine reads that password
/// back from the native saved config and adopts it here
/// ([adoptLocalProxyPassword]) instead of forcing a reload.
///
/// It must never be emitted on an inbound reachable from the
/// LAN — when LAN sharing widens the mixed inbound to 0.0.0.0
/// the compiler omits these users (and their rules) entirely,
/// so the local credential cannot bypass LAN auth.
library;

import 'dart:convert';
import 'dart:math';

/// Username for the app's ordinary local-proxy traffic.
const String kLocalProxyUsername = 'skylane-local';

/// Prefix of the per-pool measurement usernames.
const String kProbeUsernamePrefix = 'probe-';

/// Username that measures the direct exit through the kernel.
const String kProbeDirectUsername = 'probe-__direct__';

/// Measurement username pinned to exit pool [poolId].
String probeUsernameForPool(String poolId) => '$kProbeUsernamePrefix$poolId';

/// Whether [username] is a reserved measurement username
/// (per-pool probe or the direct probe). The match simulator
/// uses this: simulated app traffic is never authenticated as a
/// probe user, so probe rules are a definite miss there.
bool isProbeUsername(String username) =>
    username.startsWith(kProbeUsernamePrefix);

/// A fresh random password: 24 bytes from [Random.secure],
/// base64url without padding (32 chars, URL/Basic-auth safe and
/// well under the SOCKS5 255-byte credential limit). Shared by
/// the local-proxy credential and auto-generated LAN / Clash
/// API secrets — never derive a password from a timestamp.
String generateRandomPassword() {
  final Random rng = Random.secure();
  final List<int> bytes = List<int>.generate(24, (_) => rng.nextInt(256));
  return base64UrlEncode(bytes).replaceAll('=', '');
}

String? _localProxyPassword;

/// Current password for [kLocalProxyUsername] and every probe
/// user. Generated on first read in this process; the engine
/// rotates it on each app-initiated connect and adopts the
/// saved-config value when taking over a kernel started
/// without Flutter (see library doc).
String get localProxyPassword =>
    _localProxyPassword ??= generateRandomPassword();

/// Replace the current password with a fresh random one and
/// return it. Called by the engine before compiling a connect,
/// so the config handed to the kernel and every internal
/// client agree on the new credential.
String rotateLocalProxyPassword() =>
    _localProxyPassword = generateRandomPassword();

/// Adopt [password] as the current credential (the value
/// embedded in the last-known-good config a boot/tile/shortcut
/// start resumed). Empty values are ignored: an adopted kernel
/// whose saved config carries no local user (LAN-widened mixed
/// port) must not blank the credential other inbounds use.
void adoptLocalProxyPassword(String? password) {
  if (password != null && password.isNotEmpty) {
    _localProxyPassword = password;
  }
}

/// Test seam: pin (or with null, reset) the current password so
/// compiler/client tests can assert exact credentials.
void debugSetLocalProxyPassword(String? password) {
  _localProxyPassword = password;
}
