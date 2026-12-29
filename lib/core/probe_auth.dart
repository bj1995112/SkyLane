/// Reserved usernames on the loopback mixed inbound.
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
/// The password is a fixed, public constant: it is not a
/// security boundary. The mixed inbound listens on loopback, so
/// any local app could already use it as a proxy before this
/// existed; the credential only distinguishes *which* exit a
/// measurement takes. It must never be emitted on an inbound
/// reachable from the LAN — when LAN sharing widens the mixed
/// inbound to 0.0.0.0 the compiler omits these users (and their
/// rules) entirely, so a known password cannot bypass LAN auth.
library;

/// Username for the app's ordinary local-proxy traffic.
const String kLocalProxyUsername = 'skylane-local';

/// Prefix of the per-pool measurement usernames.
const String kProbeUsernamePrefix = 'probe-';

/// Username that measures the direct exit through the kernel.
const String kProbeDirectUsername = 'probe-__direct__';

/// Shared password for [kLocalProxyUsername] and every probe
/// user. Public by design (see library doc); loopback only.
const String kLocalProxyPassword = 'skylane-local-probe';

/// Measurement username pinned to exit pool [poolId].
String probeUsernameForPool(String poolId) => '$kProbeUsernamePrefix$poolId';

/// Whether [username] is a reserved measurement username
/// (per-pool probe or the direct probe). The match simulator
/// uses this: simulated app traffic is never authenticated as a
/// probe user, so probe rules are a definite miss there.
bool isProbeUsername(String username) =>
    username.startsWith(kProbeUsernamePrefix);
