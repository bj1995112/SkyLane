/*
 * Adapted from SagerNet/sing-box-for-android `bg/PlatformInterfaceWrapper.kt`
 * (https://github.com/SagerNet/sing-box-for-android, 1.15 line,
 * HEAD 39bf57001c4e5567c160b6eda9c0695c69ea5f00, version
 * 1.15.0-beta.7), Copyright (C) 2022 by nekohasekai.
 * Licensed under GPL-3.0; see the LICENSE file in this repository.
 * SkyLane modifications: root/shell/bridge/auto-redirect/neighbor features stubbed off (no root client); findConnectionOwner UID cache and getInterfaces IPv6-zone stripping kept from SkyLane; sendNotification/openTun left to the VPN service.
 * The bundled kernel stays locked to sing-box v1.15.0-beta.6, so
 * only the libbox API subset present in beta.6 is used.
 */
package com.skylane.app.bg

import android.content.Context
import android.content.pm.ApplicationInfo
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Process
import android.system.OsConstants
import io.nekohasekai.libbox.AutoRedirectHandlerRef
import io.nekohasekai.libbox.AutoRedirectSession
import io.nekohasekai.libbox.BridgeOptions
import io.nekohasekai.libbox.BridgeSession
import io.nekohasekai.libbox.ConnectionOwner
import io.nekohasekai.libbox.InterfaceTypeCellular
import io.nekohasekai.libbox.InterfaceTypeEthernet
import io.nekohasekai.libbox.InterfaceTypeOther
import io.nekohasekai.libbox.InterfaceTypeWIFI
import io.nekohasekai.libbox.InterfaceUpdateListenerRef
import io.nekohasekai.libbox.LocalDNSTransport
import io.nekohasekai.libbox.NeighborUpdateListenerRef
import io.nekohasekai.libbox.PlatformInterface
import io.nekohasekai.libbox.PlatformUser
import io.nekohasekai.libbox.ShellSession
import io.nekohasekai.libbox.TunOptions
import io.nekohasekai.libbox.WIFIState
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface as JavaNetworkInterface
import io.nekohasekai.libbox.NetworkInterface as LibboxNetworkInterface

/**
 * Default PlatformInterface implementation (official structure).
 * The VPN service supplies openTun/autoDetectInterfaceControl and
 * notification rendering; everything else lives here.
 */
interface PlatformInterfaceWrapper : PlatformInterface {
    val platformContext: Context
    val networkMonitor: DefaultNetworkMonitor
    val localResolver: LocalResolver
    fun stageLog(message: String, level: String = "info")

    override fun localDNSTransport(): LocalDNSTransport = localResolver

    override fun usePlatformAutoDetectInterfaceControl(): Boolean = true

    override fun autoDetectInterfaceControl(fd: Int) {
    }

    override fun openTun(options: TunOptions): Int {
        error("android: tun inbound requires VPN service")
    }

    override fun startDefaultInterfaceMonitor(listener: InterfaceUpdateListenerRef?) {
        stageLog("startDefaultInterfaceMonitor thread=${Thread.currentThread().name}", "debug")
        networkMonitor.setListener(listener)
    }

    override fun closeDefaultInterfaceMonitor(listener: InterfaceUpdateListenerRef?) {
        stageLog("closeDefaultInterfaceMonitor", "debug")
        // Keep the underlying monitor running (official keeps it
        // for LocalResolver); only detach the core listener.
        networkMonitor.clearListener(listener)
    }

    override fun findConnectionOwner(
        ipProtocol: Int,
        sourceAddress: String,
        sourcePort: Int,
        destinationAddress: String,
        destinationPort: Int,
    ): ConnectionOwner {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            error("android: findConnectionOwner requires Android 10+")
        }
        val connectivity = platformContext.getSystemService(ConnectivityManager::class.java)
        val uid = connectivity.getConnectionOwnerUid(
            ipProtocol,
            InetSocketAddress(sourceAddress, sourcePort),
            InetSocketAddress(destinationAddress, destinationPort),
        )
        if (uid == Process.INVALID_UID) error("android: connection owner not found")
        val packages = packagesForUid(uid)
        return ConnectionOwner(
            userId = uid,
            userName = packages.firstOrNull() ?: "",
            processPath = "",
            processPaths = emptyList(),
            androidPackageNames = packages,
        )
    }

    // Shared system UIDs own dozens of packages; returning them
    // all made every core log line list ~70 package names and
    // cost a PackageManager call per connection. Cache per UID,
    // prefer non-system packages (the ones per-app rules target),
    // cap the list.
    private fun packagesForUid(uid: Int): List<String> {
        synchronized(uidPackagesCache) {
            uidPackagesCache[uid]?.let { return it }
        }
        val all = platformContext.packageManager.getPackagesForUid(uid)
            ?.toList()?.distinct() ?: emptyList()
        val sorted = all.sortedWith(
            compareBy<String> { pkg ->
                try {
                    val info = platformContext.packageManager.getApplicationInfo(pkg, 0)
                    if (info.flags and ApplicationInfo.FLAG_SYSTEM != 0) 1 else 0
                } catch (_: Exception) {
                    1
                }
            }.thenBy { it },
        )
        val capped = sorted.take(8)
        synchronized(uidPackagesCache) {
            if (uidPackagesCache.size > 512) uidPackagesCache.clear()
            uidPackagesCache[uid] = capped
        }
        return capped
    }

    override fun getInterfaces(): List<LibboxNetworkInterface> {
        stageLog("getInterfaces thread=${Thread.currentThread().name}", "debug")
        val connectivity = platformContext.getSystemService(ConnectivityManager::class.java)
        val javaInterfaces = JavaNetworkInterface.getNetworkInterfaces()?.toList() ?: emptyList()
        val result = mutableListOf<LibboxNetworkInterface>()
        for (network in connectivity.allNetworks) {
            val linkProperties = connectivity.getLinkProperties(network) ?: continue
            val capabilities = connectivity.getNetworkCapabilities(network) ?: continue
            val name = linkProperties.interfaceName ?: continue
            val javaInterface = javaInterfaces.find { it.name == name } ?: continue
            val type = when {
                capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ->
                    InterfaceTypeWIFI
                capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) ->
                    InterfaceTypeCellular
                capabilities.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) ->
                    InterfaceTypeEthernet
                else -> InterfaceTypeOther
            }
            var flags = 0
            if (capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)) {
                flags = flags or OsConstants.IFF_UP or OsConstants.IFF_RUNNING
            }
            if (javaInterface.isLoopback) flags = flags or OsConstants.IFF_LOOPBACK
            if (javaInterface.isPointToPoint) flags = flags or OsConstants.IFF_POINTOPOINT
            if (javaInterface.supportsMulticast()) flags = flags or OsConstants.IFF_MULTICAST
            // Strip IPv6 zone ids (%wlan0): core parses addresses
            // with netip.MustParsePrefix, which panics on zones.
            // Official client rebuilds Inet6Address from raw bytes.
            val addresses = javaInterface.interfaceAddresses.map {
                "${stripZone(it.address)}/${it.networkPrefixLength}"
            }
            val dnsServers = linkProperties.dnsServers.map { stripZone(it) }
            val gateways = linkProperties.routes
                .filter { it.destination.prefixLength == 0 }
                .mapNotNull { it.gateway }
                .filterNot { it.isAnyLocalAddress }
                .map { stripZone(it) }
            result.add(
                LibboxNetworkInterface(
                    index = javaInterface.index,
                    mtu = try {
                        javaInterface.mtu
                    } catch (_: Exception) {
                        0
                    },
                    name = name,
                    addresses = addresses,
                    flags = flags,
                    type = type,
                    dnsServer = dnsServers,
                    dnsSearchDomain = linkProperties.domains
                            ?.split(Regex("[,\\s]+"))
                            ?.filter { it.isNotEmpty() }
                            .orEmpty(),
                    gateway = gateways,
                    metered = !capabilities.hasCapability(
                        NetworkCapabilities.NET_CAPABILITY_NOT_METERED,
                    ),
                ),
            )
        }
        if (result.isEmpty()) {
            // Core may block on an empty interface list; enumerate
            // raw non-loopback interfaces as a fallback.
            for (javaInterface in javaInterfaces) {
                try {
                    if (!javaInterface.isUp || javaInterface.isLoopback) continue
                    if (javaInterface.name.startsWith("tun")) continue
                    val addresses = javaInterface.interfaceAddresses.map {
                        "${stripZone(it.address)}/${it.networkPrefixLength}"
                    }
                    if (addresses.isEmpty()) continue
                    result.add(
                        LibboxNetworkInterface(
                            index = javaInterface.index,
                            mtu = try { javaInterface.mtu } catch (_: Exception) { 0 },
                            name = javaInterface.name,
                            addresses = addresses,
                            flags = OsConstants.IFF_UP or OsConstants.IFF_RUNNING,
                            type = InterfaceTypeOther,
                            dnsServer = emptyList(),
                            dnsSearchDomain = emptyList(),
                            gateway = emptyList(),
                            metered = false,
                        ),
                    )
                } catch (_: Exception) {
                }
            }
            stageLog("getInterfaces fallback raw count=${result.size}", "debug")
        }
        stageLog("getInterfaces count=${result.size}", "debug")
        return result
    }

    override fun underNetworkExtension(): Boolean = false

    override fun underAppStore(): Boolean = false

    override fun includeAllNetworks(): Boolean = false

    override fun readWIFIState(): WIFIState {
        // wifi_ssid route rules need the real SSID. Android 10+
        // only reveals it with fine-location (or nearby-wifi on
        // 13+) permission granted and location services on;
        // otherwise SSID is "<unknown ssid>" and rules simply do
        // not match. The UI requests the permission when the user
        // configures a Wi-Fi condition / automation rule.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            try {
                val connectivity =
                    platformContext.getSystemService(ConnectivityManager::class.java)
                val network = networkMonitor.defaultNetwork ?: connectivity.activeNetwork
                val caps = network?.let {
                    connectivity.getNetworkCapabilities(it)
                }
                val wifiInfo = caps?.transportInfo as?
                    android.net.wifi.WifiInfo
                if (wifiInfo != null) {
                    var ssid = wifiInfo.ssid ?: ""
                    if (ssid.startsWith("\"") && ssid.endsWith("\"") &&
                        ssid.length >= 2
                    ) {
                        ssid = ssid.substring(1, ssid.length - 1)
                    }
                    if (ssid.isNotEmpty() && ssid != "<unknown ssid>") {
                        return WIFIState(ssid, wifiInfo.bssid ?: "")
                    }
                }
            } catch (e: Exception) {
                stageLog("readWIFIState transportInfo failed: ${e.message}", "debug")
            }
        }
        val wifi = platformContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            ?: return WIFIState("", "")
        @Suppress("DEPRECATION")
        val info = wifi.connectionInfo ?: return WIFIState("", "")
        var ssid = info.ssid ?: ""
        if (ssid == "<unknown ssid>") return WIFIState("", "")
        if (ssid.startsWith("\"") && ssid.endsWith("\"") && ssid.length >= 2) {
            ssid = ssid.substring(1, ssid.length - 1)
        }
        return WIFIState(ssid, info.bssid ?: "")
    }

    override fun clearDNSCache() {
    }

    override fun startNeighborMonitor(listener: NeighborUpdateListenerRef?) {
        // No-op instead of error: throwing here can fail router
        // Initialize if a neighbor rule is ever present.
        stageLog("startNeighborMonitor: not supported, ignoring", "debug")
    }

    override fun closeNeighborMonitor(listener: NeighborUpdateListenerRef?) {
        try { listener?.close() } catch (_: Throwable) {}
    }

    override fun registerMyInterface(name: String) {
    }

    override fun usePlatformShell(): Boolean = false

    override fun checkPlatformShell() {
        error("android: platform shell not supported")
    }

    override fun openShellSession(
        user: PlatformUser,
        command: String,
        environ: List<String>,
        term: String,
        rows: Int,
        cols: Int,
    ): ShellSession {
        error("android: platform shell not supported")
    }

    override fun lookupUser(username: String): PlatformUser {
        error("android: lookupUser not supported")
    }

    override fun lookupSFTPServer(): String {
        error("android: SFTP server not supported")
    }

    override fun readSystemSSHHostKey(): String {
        error("android: system SSH host key not supported")
    }

    override fun tailscaleHostname(): String = Build.MODEL ?: "SkyLane"

    override fun usePlatformBridge(): Boolean = false

    override fun createBridge(options: BridgeOptions): BridgeSession {
        error("android: platform bridge not supported")
    }

    override fun usePlatformAutoRedirect(): Boolean = false

    override fun createAutoRedirect(
        options: ByteArray,
        handler: AutoRedirectHandlerRef?,
    ): AutoRedirectSession {
        error("android: platform auto-redirect not supported")
    }


    private fun stripZone(address: InetAddress): String =
        address.hostAddress?.substringBefore('%') ?: ""

    companion object {
        private const val TAG = "PlatformInterfaceWrapper"
        // Shared system UIDs own dozens of packages; cache per UID.
        private val uidPackagesCache = mutableMapOf<Int, List<String>>()
    }
}
