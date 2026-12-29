/*
 * Adapted from SagerNet/sing-box-for-android `bg/LocalResolver.kt`
 * (https://github.com/SagerNet/sing-box-for-android, 1.15 line,
 * HEAD 39bf57001c4e5567c160b6eda9c0695c69ea5f00, version
 * 1.15.0-beta.7), Copyright (C) 2022 by nekohasekai.
 * Licensed under GPL-3.0; see the LICENSE file in this repository.
 * SkyLane modifications: constructor-injected default-network provider and logger instead of the official Application/DefaultNetworkMonitor singletons; DNS failures return SERVFAIL instead of throwing so box start cannot hang.
 * The bundled kernel stays locked to sing-box v1.15.0-beta.6, so
 * only the libbox API subset present in beta.6 is used.
 */
package com.skylane.app.bg

import android.net.DnsResolver
import android.net.Network
import android.os.Build
import android.os.CancellationSignal
import android.system.ErrnoException
import io.nekohasekai.libbox.LocalDNSExchangeResult
import io.nekohasekai.libbox.LocalDNSLookupResult
import io.nekohasekai.libbox.LocalDNSTransport
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.asExecutor
import kotlinx.coroutines.suspendCancellableCoroutine
import java.net.InetAddress
import kotlin.coroutines.resume

/**
 * Platform local DNS via Android DnsResolver, bound to the
 * underlying (non-VPN) default network. Returning null here left
 * the Go resolver without /etc/resolv.conf on Android; resolving
 * outbound/DNS server domains during box start could then hang
 * before openTun.
 */
class LocalResolver(
    private val networkProvider: () -> Network?,
    private val log: (String) -> Unit,
) : LocalDNSTransport {
    override fun raw(): Boolean = Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q

    override suspend fun exchange(message: ByteArray): LocalDNSExchangeResult {
        log("localDNS exchange bytes=${message.size}")
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            return LocalDNSExchangeResult(message = ByteArray(0), rcode = 2, errno = 0)
        }
        val network = networkProvider() ?: return LocalDNSExchangeResult(message = ByteArray(0), rcode = 2, errno = 0)
        return suspendCancellableCoroutine { continuation ->
            val signal = CancellationSignal()
            continuation.invokeOnCancellation { signal.cancel() }
            val callback = object : DnsResolver.Callback<ByteArray> {
                override fun onAnswer(answer: ByteArray, rcode: Int) {
                    if (!continuation.isActive) return
                    continuation.resume(
                        LocalDNSExchangeResult(
                            message = if (rcode == 0) answer else ByteArray(0),
                            rcode = rcode,
                            errno = 0,
                        ),
                    )
                }
                override fun onError(error: DnsResolver.DnsException) {
                    if (!continuation.isActive) return
                    val cause = error.cause
                    if (cause is ErrnoException) {
                        continuation.resume(
                            LocalDNSExchangeResult(
                                message = ByteArray(0), rcode = 0, errno = cause.errno,
                            ),
                        )
                    } else {
                        continuation.resume(
                            LocalDNSExchangeResult(
                                message = ByteArray(0), rcode = 2, errno = 0,
                            ),
                        )
                    }
                }
            }
            DnsResolver.getInstance().rawQuery(
                network,
                message,
                DnsResolver.FLAG_NO_RETRY,
                Dispatchers.IO.asExecutor(),
                signal,
                callback,
            )
        }
    }

    override suspend fun lookup(network: String, domain: String): LocalDNSLookupResult {
        log("localDNS lookup $network $domain")
        val net = networkProvider() ?: return LocalDNSLookupResult(addresses = emptyList(), rcode = 2, errno = 0)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            return suspendCancellableCoroutine { continuation ->
                val signal = CancellationSignal()
                continuation.invokeOnCancellation { signal.cancel() }
                val callback = object : DnsResolver.Callback<Collection<InetAddress>> {
                    override fun onAnswer(answer: Collection<InetAddress>, rcode: Int) {
                        if (!continuation.isActive) return
                        if (rcode == 0) {
                            // Strip IPv6 zone ids (fe80::1%wlan0): libbox/Go
                            // cannot dial scoped addresses, same rule as
                            // PlatformInterfaceWrapper.getInterfaces.
                            val addresses = answer.mapNotNull {
                                it.hostAddress?.substringBefore('%')
                            }
                            continuation.resume(
                                LocalDNSLookupResult(
                                    addresses = addresses,
                                    rcode = if (addresses.isEmpty()) 3 else 0,
                                    errno = 0,
                                ),
                            )
                        } else {
                            continuation.resume(
                                LocalDNSLookupResult(
                                    addresses = emptyList(), rcode = rcode, errno = 0,
                                ),
                            )
                        }
                    }
                    override fun onError(error: DnsResolver.DnsException) {
                        if (!continuation.isActive) return
                        val cause = error.cause
                        if (cause is ErrnoException) {
                            continuation.resume(
                                LocalDNSLookupResult(
                                    addresses = emptyList(), rcode = 0, errno = cause.errno,
                                ),
                            )
                        } else {
                            continuation.resume(
                                LocalDNSLookupResult(
                                    addresses = emptyList(), rcode = 2, errno = 0,
                                ),
                            )
                        }
                    }
                }
                when {
                    network.endsWith("4") -> DnsResolver.getInstance().query(
                        net, domain, DnsResolver.TYPE_A,
                        DnsResolver.FLAG_NO_RETRY, Dispatchers.IO.asExecutor(),
                        signal, callback,
                    )
                    network.endsWith("6") -> DnsResolver.getInstance().query(
                        net, domain, DnsResolver.TYPE_AAAA,
                        DnsResolver.FLAG_NO_RETRY, Dispatchers.IO.asExecutor(),
                        signal, callback,
                    )
                    else -> DnsResolver.getInstance().query(
                        net, domain,
                        DnsResolver.FLAG_NO_RETRY, Dispatchers.IO.asExecutor(),
                        signal, callback,
                    )
                }
            }
        }
        return suspendCancellableCoroutine { continuation ->
            Dispatchers.IO.asExecutor().execute {
                if (!continuation.isActive) return@execute
                try {
                    val addresses = net.getAllByName(domain).mapNotNull {
                        it.hostAddress?.substringBefore('%')
                    }
                    if (continuation.isActive) {
                        continuation.resume(
                            LocalDNSLookupResult(
                                addresses = addresses,
                                rcode = if (addresses.isEmpty()) 3 else 0,
                                errno = 0,
                            ),
                        )
                    }
                } catch (e: Exception) {
                    log("localDNS lookup failed: ${e.message}")
                    if (continuation.isActive) {
                        continuation.resume(
                            LocalDNSLookupResult(
                                addresses = emptyList(), rcode = 2, errno = 0,
                            ),
                        )
                    }
                }
            }
        }
    }
}
