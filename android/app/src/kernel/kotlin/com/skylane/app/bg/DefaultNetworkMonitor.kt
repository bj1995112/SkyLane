/*
 * Adapted from SagerNet/sing-box-for-android `bg/DefaultNetworkMonitor.kt`
 * (https://github.com/SagerNet/sing-box-for-android, 1.15 line,
 * HEAD 39bf57001c4e5567c160b6eda9c0695c69ea5f00, version
 * 1.15.0-beta.7), Copyright (C) 2022 by nekohasekai.
 * Licensed under GPL-3.0; see the LICENSE file in this repository.
 * SkyLane modifications: instance class with injected Context/logger/underlying-network callback instead of official singletons; keeps SkyLane fallback interface reporting that prevents core start hangs.
 * The bundled kernel stays locked to sing-box v1.15.0-beta.7, so
 * only the libbox API subset present in beta.7 is used.
 */
package com.skylane.app.bg

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import io.nekohasekai.libbox.InterfaceUpdateListenerRef
import java.net.NetworkInterface as JavaNetworkInterface

/**
 * Monitors the underlying (non-VPN) default network independently
 * of the core, started before startOrReloadService so a default
 * network is already known when the core asks (official pattern).
 * registerDefaultNetworkCallback returns the VPN interface itself
 * since Android P, so use registerBestMatchingNetworkCallback
 * (API 31+) / requestNetwork (28-30) with INTERNET+NOT_RESTRICTED,
 * which excludes VPN networks, on a dedicated callback thread.
 */
class DefaultNetworkMonitor(
    private val context: Context,
    private val log: (String, String) -> Unit,
    private val setUnderlyingNetworks: (Array<Network>?) -> Unit,
) {
    @Volatile
    var defaultNetwork: Network? = null
        private set

    fun captureDefaultNetwork(): Network? {
        val connectivity = context.getSystemService(ConnectivityManager::class.java)
        val active = connectivity.activeNetwork
        val caps = active?.let { connectivity.getNetworkCapabilities(it) }
        defaultNetwork = if (caps?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true) {
            connectivity.allNetworks.firstOrNull { network ->
                connectivity.getNetworkCapabilities(network)
                    ?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) != true
            }
        } else {
            active
        }
        log("defaultNetwork=${defaultNetwork}", "debug")
        return defaultNetwork
    }

    // ---- 默认接口监控 ----

    private var interfaceListener: InterfaceUpdateListenerRef? = null
    // Guards listener use vs close (official CloseableLease):
    // callback thread may be mid-update when the core closes.
    private val listenerLock = Any()

    private fun notifyListener(name: String, index: Int) {
        synchronized(listenerLock) {
            try {
                interfaceListener?.updateDefaultInterface(name, index, false, false)
            } catch (e: Throwable) {
                log("updateDefaultInterface failed: ${e.message}", "warn")
            }
        }
    }
    private var networkCallback: ConnectivityManager.NetworkCallback? = null

    private var callbackThread: HandlerThread? = null
    @Volatile private var monitorStarted = false
    @Volatile private var reportedNetwork: Network? = null

    /**
     * Official-client pattern: monitor the underlying (non-VPN)
     * default network independently of the core, started before
     * startOrReloadService. registerDefaultNetworkCallback returns
     * the VPN interface itself since Android P, so use
     * registerBestMatchingNetworkCallback (API 31+) /
     * requestNetwork (28-30) with INTERNET+NOT_RESTRICTED, which
     * excludes VPN networks, on a dedicated callback thread
     * (never the main looper, never the core start thread).
     */
    fun start() {
        if (monitorStarted) return
        monitorStarted = true
        val connectivity = context.getSystemService(ConnectivityManager::class.java)
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                log("networkCallback onAvailable $network", "info")
                defaultNetwork = network
                reportDefaultInterface(network, "onAvailable")
            }
            override fun onCapabilitiesChanged(
                network: Network,
                capabilities: NetworkCapabilities,
            ) {
                log("networkCallback onCapabilitiesChanged $network", "debug")
                reportDefaultInterface(network, "onCapabilitiesChanged")
            }
            override fun onLinkPropertiesChanged(
                network: Network,
                linkProperties: android.net.LinkProperties,
            ) {
                log("networkCallback onLinkPropertiesChanged $network", "debug")
                reportDefaultInterface(network, "onLinkPropertiesChanged")
            }
            override fun onLost(network: Network) {
                log("networkCallback onLost $network", "info")
                if (defaultNetwork == network) defaultNetwork = null
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    setUnderlyingNetworks(null)
                }
                // Official/AirLane: report empty interface on lost
                // instead of leaving the core waiting.
                val listener = interfaceListener
                if (listener != null && reportedNetwork == network) {
                    reportedNetwork = null
                    log("updateDefaultInterface <none> index=-1 source=onLost", "debug")
                    notifyListener("", -1)
                }
                reportFallbackInterface("onLost")
            }
        }
        networkCallback = callback
        val request = NetworkRequest.Builder()
            .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_RESTRICTED)
            .build()
        try {
            when {
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.S -> {
                    val thread = HandlerThread("skylane-network").apply { start() }
                    callbackThread = thread
                    connectivity.registerBestMatchingNetworkCallback(
                        request, callback, Handler(thread.looper),
                    )
                    log("networkMonitor registered bestMatching", "info")
                }
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.P -> {
                    val thread = HandlerThread("skylane-network").apply { start() }
                    callbackThread = thread
                    connectivity.requestNetwork(request, callback, Handler(thread.looper))
                    log("networkMonitor registered requestNetwork", "info")
                }
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.O -> {
                    val thread = HandlerThread("skylane-network").apply { start() }
                    callbackThread = thread
                    connectivity.registerDefaultNetworkCallback(
                        callback, Handler(thread.looper),
                    )
                    log("networkMonitor registered default+handler", "info")
                }
                else -> {
                    connectivity.registerDefaultNetworkCallback(callback)
                    log("networkMonitor registered default", "info")
                }
            }
        } catch (e: Throwable) {
            // Missing CHANGE_NETWORK_STATE etc.: fall back to the
            // default callback so the core still gets updates.
            log("networkMonitor register failed: ${e.message}; fallback default", "warn")
            try {
                connectivity.registerDefaultNetworkCallback(callback)
            } catch (e2: Throwable) {
                log("networkMonitor fallback failed: ${e2.message}", "warn")
            }
        }
    }

    fun stop() {
        if (!monitorStarted) return
        monitorStarted = false
        val connectivity = context.getSystemService(ConnectivityManager::class.java)
        networkCallback?.let {
            try {
                connectivity.unregisterNetworkCallback(it)
            } catch (_: Exception) {
            }
        }
        networkCallback = null
        callbackThread?.quitSafely()
        callbackThread = null
        reportedNetwork = null
        log("networkMonitor stopped", "info")
    }

    fun setListener(listener: InterfaceUpdateListenerRef?) {
        log("startDefaultInterfaceMonitor thread=${Thread.currentThread().name}", "debug")
        interfaceListener = listener
        start()
        // Immediate first report (official setListener does this):
        // the core blocks start until a default interface arrives.
        val connectivity = context.getSystemService(ConnectivityManager::class.java)
        val active = defaultNetwork ?: connectivity.activeNetwork
        log("startDefaultInterfaceMonitor activeNetwork=$active", "debug")
        if (active != null) {
            reportDefaultInterface(active, "initial-active")
        } else {
            reportFallbackInterface("initial-no-active")
        }
    }

    fun clearListener(listener: InterfaceUpdateListenerRef?) {
        log("closeDefaultInterfaceMonitor", "debug")
        // Keep the underlying monitor running (official keeps it
        // for LocalResolver); only detach the core listener.
        synchronized(listenerLock) {
            interfaceListener = null
            reportedNetwork = null
            try { listener?.close() } catch (_: Throwable) {}
        }
    }

    private fun reportDefaultInterface(network: Network, source: String) {
        val listener = interfaceListener ?: run {
            log("reportDefaultInterface($source,$network) skip: no listener", "debug")
            return
        }
        val connectivity = context.getSystemService(ConnectivityManager::class.java)
        val capabilities = connectivity.getNetworkCapabilities(network)
        if (capabilities?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true) {
            log("reportDefaultInterface($source,$network) skip: VPN transport, fallback", "debug")
            reportFallbackInterface("$source-vpn")
            return
        }
        // Official retries: linkProperties/interfaceName can lag
        // onAvailable by a few hundred ms.
        var name: String? = null
        for (attempt in 0 until 10) {
            name = connectivity.getLinkProperties(network)?.interfaceName
            if (name != null) break
            try { Thread.sleep(100) } catch (_: InterruptedException) { break }
        }
        if (name == null) {
            log("reportDefaultInterface($source,$network) skip: no interfaceName after retries, fallback", "debug")
            reportFallbackInterface("$source-no-ifname")
            return
        }
        val index = try {
            JavaNetworkInterface.getByName(name)?.index ?: 0
        } catch (_: Exception) {
            0
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            setUnderlyingNetworks(arrayOf(network))
        }
        defaultNetwork = network
        reportedNetwork = network
        log("updateDefaultInterface $name index=$index source=$source", "debug")
                    notifyListener(name, index)
    }

    /**
     * The core blocks start until a default interface is reported.
     * When the default network is unusable (VPN/stale/no name),
     * scan all networks for a non-VPN one with an interface name,
     * else fall back to a raw Java network interface.
     */
    private fun reportFallbackInterface(reason: String) {
        val listener = interfaceListener ?: run {
            log("reportFallbackInterface($reason) skip: no listener", "debug")
            return
        }
        val connectivity = context.getSystemService(ConnectivityManager::class.java)
        val candidates = connectivity.allNetworks.mapNotNull { network ->
            val caps = connectivity.getNetworkCapabilities(network) ?: return@mapNotNull null
            if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) return@mapNotNull null
            val name = connectivity.getLinkProperties(network)?.interfaceName
                ?: return@mapNotNull null
            val score = (if (caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)) 2 else 0) +
                (if (caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)) 1 else 0)
            Triple(network, name, score)
        }.sortedByDescending { it.third }
        log(
            "reportFallbackInterface($reason) candidates=" +
                candidates.joinToString { "${it.second}@${it.first}" },
            "debug",
        )
        val best = candidates.firstOrNull()
        if (best != null) {
            // Avoid recursion: report directly.
            val (network, name, _) = best
            val caps = connectivity.getNetworkCapabilities(network)
            val index = try {
                JavaNetworkInterface.getByName(name)?.index ?: 0
            } catch (_: Exception) {
                0
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                setUnderlyingNetworks(arrayOf(network))
            }
            defaultNetwork = network
            reportedNetwork = network
            log("updateDefaultInterface $name index=$index source=fallback-$reason", "debug")
                    notifyListener(name, index)
            return
        }
        // Last resort: raw interface enumeration (wlan0/rmnet*/...).
        val javaInterfaces = try {
            JavaNetworkInterface.getNetworkInterfaces()?.toList() ?: emptyList()
        } catch (_: Exception) {
            emptyList()
        }
        val raw = javaInterfaces
            .filter { iface ->
                try {
                    iface.isUp && !iface.isLoopback &&
                        iface.interfaceAddresses.isNotEmpty() &&
                        !iface.name.startsWith("tun") && !iface.name.startsWith("ppp")
                } catch (_: Exception) {
                    false
                }
            }
            .sortedBy { iface ->
                when {
                    iface.name.startsWith("wlan") -> 0
                    iface.name.startsWith("rmnet") || iface.name.startsWith("ccmni") -> 1
                    iface.name.startsWith("eth") -> 2
                    else -> 3
                }
            }
            .firstOrNull()
        if (raw != null) {
            log(
                "updateDefaultInterface ${raw.name} index=${raw.index} " +
                    "source=raw-fallback-$reason",
                "debug",
            )
                    notifyListener(raw.name, raw.index)
        } else {
            log("reportFallbackInterface($reason): no usable interface found", "warn")
        }
    }

}
