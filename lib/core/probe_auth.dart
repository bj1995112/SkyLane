/// Reserved usernames on the loopback proxy inbounds.
///
/// sing-box only populates route-rule `auth_user` for an
/// authenticated SOCKS/HTTP client, and a non-empty inbound
/// `users` list makes authentication mandatory for *every*
/// client of that inbound (official mixed-inbound docs: "No
/// authentication required if empty"). The compiler therefore
/// emits, on the loopback mixed inbound only:
///
/// - [kLocalProxyUsername]: ordinary local-proxy traffic —
///   the app's own (subscription fetch via proxy, rule-set
///   download, leak/unlock diagnostics) and external apps the
///   user hands the copyable credential to. No route rule
///   matches it, so it follows normal policy routing exactly
///   as the previously unauthenticated traffic did.
/// - `probe-<poolId>` per exit pool, plus [kProbeDirectUsername]:
///   network-card exit measurement. Top route rules pin each
///   probe user to that pool's outbound (or direct), so the
///   measured exit is the selected pool's, not whatever policy
///   routing would have picked for the probe domain.
///
/// The two groups use *different* passwords. [localProxyPassword]
/// is the copyable one (settings page shows/copies only this);
/// [probePassword] is internal-only — never displayed, never
/// copied. sing-box's inbound authenticator validates the
/// username+password *pair* against the `users` list, so holding
/// the copyable password does not let an external app re-badge
/// itself as `probe-<poolId>` / `probe-__direct__` to force a
/// pool or a direct exit: that pair simply is not in the list.
/// (They shared one password before this split, which made the
/// copyable credential a pool-selection credential too.)
///
/// The extra loopback SOCKS/HTTP inbounds carry the same user
/// list, so no loopback proxy port is usable without a
/// credential: another app on the device can no longer silently
/// ride the tunnel (or pick an exit pool) through any of them.
///
/// Both passwords are random, never fixed public constants:
/// generated with [Random.secure] when first needed in this
/// process and rotated together by the engine on every
/// app-initiated connect, so each kernel start from the app gets
/// fresh credentials. Internal clients and the compiler read
/// the same process-wide values, which is what keeps them in
/// sync across hot reloads. The one start path that does not
/// recompile — boot recovery / QS tile / shortcut resuming the
/// last-known-good config without Flutter — reuses the passwords
/// embedded in that saved config; when the app later opens and
/// adopts the running kernel, the engine reads both passwords
/// back from the native saved config and adopts them here
/// ([adoptLocalProxyCredentials]) instead of forcing a reload.
/// A saved config from before the split carries one shared
/// password for every user; adopting it sets both values to
/// that password so the app still matches the running kernel,
/// and the next app-initiated connect rotates them apart.
///
/// Neither password may be emitted on an inbound reachable from
/// the LAN — when LAN sharing widens the mixed inbound to
/// 0.0.0.0 the compiler omits these users (and their rules)
/// entirely, so the local credentials cannot bypass LAN auth.
/// In that configuration internal traffic through the mixed
/// port must present the LAN credential instead; every internal
/// client resolves its credential through
/// [resolveInternalProxyCredential], which knows the running
/// kernel's mode (registered by the engine when a start/reload
/// is accepted or a kernel is adopted), so subscription fetch,
/// rule-set download, diagnostics, the health probe and the
/// network card all authenticate the same way instead of each
/// caller guessing (only the network card used to adapt, the
/// rest got 407 under LAN sharing).
library;

import 'dart:convert';
import 'dart:math';

/// Username for ordinary local-proxy traffic (the app's own and
/// external apps given the copyable credential).
const String kLocalProxyUsername = 'skylane-local';

/// Prefix of the per-pool measurement usernames.
const String kProbeUsernamePrefix = 'probe-';

/// Username that measures the direct exit through the kernel.
const String kProbeDirectUsername = 'probe-__direct__';

/// Measurement username pinned to exit pool [poolId].
String probeUsernameForPool(String poolId) => '$kProbeUsernamePrefix$poolId';

/// Measurement username pinned to one rule's manual exit
/// （规则手动指定节点）: the compiler routes it to that policy's
/// own selector outbound, so a directed fault probe measures
/// exactly the node the rule pins — not whatever the shared pool
/// currently selects. A pool literally id'd `policy-<policyId>`
/// would collide with this name; the compiler de-duplicates
/// usernames (pool first) and the engine then falls back to a
/// direct TCP probe for that rule instead of measuring the pool.
String probeUsernameForPolicy(String policyId) =>
    '${kProbeUsernamePrefix}policy-$policyId';

/// Whether [username] is a reserved measurement username
/// (per-pool probe or the direct probe). The match simulator
/// uses this: simulated app traffic is never authenticated as a
/// probe user, so probe rules are a definite miss there.
bool isProbeUsername(String username) =>
    username.startsWith(kProbeUsernamePrefix);

/// A fresh random password: 24 bytes from [Random.secure],
/// base64url without padding (32 chars, URL/Basic-auth safe and
/// well under the SOCKS5 255-byte credential limit). Shared by
/// the local-proxy credentials and auto-generated LAN / Clash
/// API secrets — never derive a password from a timestamp.
String generateRandomPassword() {
  final Random rng = Random.secure();
  final List<int> bytes = List<int>.generate(24, (_) => rng.nextInt(256));
  return base64UrlEncode(bytes).replaceAll('=', '');
}

String? _localProxyPassword;
String? _probePassword;

/// Current copyable password for [kLocalProxyUsername]. This is
/// the only local credential the settings page may show/copy.
/// Generated on first read in this process; the engine rotates
/// it (with [probePassword]) on each app-initiated connect and
/// adopts the saved-config value when taking over a kernel
/// started without Flutter (see library doc).
String get localProxyPassword =>
    _localProxyPassword ??= generateRandomPassword();

/// Current internal-only password for every probe user
/// (`probe-<poolId>`, [kProbeDirectUsername]). Never displayed
/// or copied anywhere in the UI: whoever holds it can pick an
/// exit pool, so it stays inside the app. Rotated and adopted
/// together with [localProxyPassword], always to a different
/// value on rotation.
String get probePassword => _probePassword ??= generateRandomPassword();

/// Replace both passwords with fresh, mutually different random
/// ones and return the copyable local one. Called by the engine
/// before compiling a connect, so the config handed to the
/// kernel and every internal client agree on the new
/// credentials — rotating only one would leave the other stale
/// against the new kernel users.
String rotateLocalProxyCredentials() {
  _localProxyPassword = generateRandomPassword();
  do {
    _probePassword = generateRandomPassword();
  } while (_probePassword == _localProxyPassword);
  return _localProxyPassword!;
}

/// Legacy name for [rotateLocalProxyCredentials]: rotation has
/// always been "fresh credential for this kernel start", which
/// now covers both passwords.
String rotateLocalProxyPassword() => rotateLocalProxyCredentials();

/// Adopt the passwords embedded in the last-known-good config a
/// boot/tile/shortcut start resumed. Empty/null values are
/// ignored per-field: an adopted kernel whose saved config
/// carries no local user on the mixed port (LAN-widened) may
/// still carry both on the loopback SOCKS/HTTP inbounds, and a
/// config with no reserved users at all must not blank the
/// credentials other inbounds use.
///
/// Migration: a pre-split saved config has a local password but
/// no distinct probe password (every user shared one). When
/// [probePassword] is absent but [localPassword] is present,
/// the probe value adopts the same password — that is what the
/// running kernel actually checks, so pool measurement keeps
/// working instead of failing auth until the next reconnect;
/// the next rotation separates them.
void adoptLocalProxyCredentials({
  String? localPassword,
  String? probePassword,
}) {
  final bool hasLocal = localPassword != null && localPassword.isNotEmpty;
  final bool hasProbe = probePassword != null && probePassword.isNotEmpty;
  if (hasLocal) _localProxyPassword = localPassword;
  if (hasProbe) {
    _probePassword = probePassword;
  } else if (hasLocal) {
    // Legacy single-credential config (see doc above).
    _probePassword = localPassword;
  }
}

/// Adopt a single saved-config password (the pre-split readback
/// shape). Equivalent to [adoptLocalProxyCredentials] with only
/// the local value, including the legacy probe migration.
void adoptLocalProxyPassword(String? password) =>
    adoptLocalProxyCredentials(localPassword: password);

/// Test seam: pin (or with null, reset) the copyable password
/// so compiler/client tests can assert exact credentials.
void debugSetLocalProxyPassword(String? password) {
  _localProxyPassword = password;
}

/// Test seam: pin (or with null, reset) the probe password.
void debugSetProbePassword(String? password) {
  _probePassword = password;
}

// ---------------------------------------------------------------------------
// Unified internal credential resolution
// ---------------------------------------------------------------------------

/// A resolved username+password pair for internal traffic
/// through the local mixed inbound.
class InternalProxyCredential {
  const InternalProxyCredential(this.username, this.password);

  final String username;
  final String password;

  @override
  String toString() => 'InternalProxyCredential($username, ***)';
}

/// The running kernel's mixed-inbound auth mode, as registered
/// by the engine. [lanUsername]/[lanPassword] are non-null only
/// when LAN sharing widened that port: the compiler then emits
/// only the LAN user there (no reserved local/probe users), so
/// internal traffic must present the LAN credential.
class _RunningMixedAuth {
  const _RunningMixedAuth(this.mixedPort, this.lanUsername, this.lanPassword);

  final int mixedPort;
  final String? lanUsername;
  final String? lanPassword;

  bool get lanSharesMixed =>
      lanUsername != null &&
      lanUsername!.isNotEmpty &&
      lanPassword != null &&
      lanPassword!.isNotEmpty;
}

_RunningMixedAuth? _runningMixedAuth;

/// Record the auth mode of the kernel config the engine just
/// handed to the kernel (accepted start / hot reload) or
/// adopted. [lanUsername]/[lanPassword] must be the LAN
/// credential only when LAN sharing occupies [mixedPort];
/// pass nulls for the loopback reserved-users mode. This is
/// the single source internal clients resolve against — it
/// tracks the *running* config, not merely the desired
/// settings, so a rejected reload keeps resolving against the
/// config still in force.
void registerRunningMixedAuth({
  required int mixedPort,
  String? lanUsername,
  String? lanPassword,
}) {
  _runningMixedAuth = _RunningMixedAuth(
    mixedPort,
    lanUsername?.trim(),
    lanPassword,
  );
}

/// [registerRunningMixedAuth] from settings-shaped inputs,
/// mirroring the compiler's LAN decision exactly: LAN sharing
/// occupies the mixed port only when enabled, the credentials
/// are complete (incomplete credentials fail closed — no LAN
/// listener, mixed stays loopback), and the ports coincide.
void registerMixedAuthFromSettings({
  required int mixedPort,
  required bool lanShareEnabled,
  required int lanPort,
  required String lanUsername,
  required String lanPassword,
}) {
  final bool lanSharesMixed = lanShareEnabled &&
      lanUsername.trim().isNotEmpty &&
      lanPassword.isNotEmpty &&
      lanPort >= 1 &&
      lanPort <= 65535 &&
      mixedPort > 0 &&
      lanPort == mixedPort;
  registerRunningMixedAuth(
    mixedPort: mixedPort,
    lanUsername: lanSharesMixed ? lanUsername.trim() : null,
    lanPassword: lanSharesMixed ? lanPassword : null,
  );
}

/// Forget the running-kernel mode (kernel stopped/errored), so
/// a stale LAN credential is not presented to whatever might
/// later listen on the port. Resolution falls back to the
/// loopback reserved credentials.
void clearRunningMixedAuth() {
  _runningMixedAuth = null;
}

/// Whether LAN sharing currently occupies [port] per the
/// registered running config (probe users are not issued
/// there). Display code may use this, but credential
/// resolution below already accounts for it.
bool lanSharesMixedPort(int port) {
  final _RunningMixedAuth? auth = _runningMixedAuth;
  return auth != null && auth.mixedPort == port && auth.lanSharesMixed;
}

/// The one entry point every internal client uses to
/// authenticate to the local mixed inbound on [port]:
/// subscription fetch via proxy, rule-set download,
/// diagnostics, the SOCKS health probe and the network card.
///
/// - [port] <= 0: null (direct, no proxy credential).
/// - LAN sharing occupies [port] in the running config: the
///   LAN credential, whatever [username] was requested — probe
///   users are not issued there, so a probe request degrades to
///   ordinary LAN-authenticated traffic (actual route) instead
///   of failing with 407; pool selection being unavailable in
///   that mode is the display layer's call.
/// - A probe [username]: [probePassword]. An [explicitPassword]
///   is deliberately ignored here — callers historically passed
///   the copyable [localProxyPassword] for probe users, and
///   honouring it would both break auth after the split and
///   blur the separation this file exists to enforce.
/// - [kLocalProxyUsername] (the default): [localProxyPassword],
///   unless [explicitPassword] is given.
/// - Any other [username] with an [explicitPassword]: as given
///   (e.g. a caller-supplied LAN fallback before the engine has
///   registered the running mode); without one, the local
///   password, matching the historical default.
InternalProxyCredential? resolveInternalProxyCredential({
  required int port,
  String username = kLocalProxyUsername,
  String? explicitPassword,
}) {
  if (port <= 0) return null;
  final _RunningMixedAuth? auth = _runningMixedAuth;
  if (auth != null && auth.mixedPort == port && auth.lanSharesMixed) {
    return InternalProxyCredential(auth.lanUsername!, auth.lanPassword!);
  }
  if (isProbeUsername(username)) {
    return InternalProxyCredential(username, probePassword);
  }
  return InternalProxyCredential(
    username,
    explicitPassword ?? localProxyPassword,
  );
}
