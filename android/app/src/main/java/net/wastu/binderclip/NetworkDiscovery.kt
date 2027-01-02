package net.wastu.binderclip

import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.util.Log
import java.util.concurrent.Executor

/**
 * Discovers the paired Mac over mDNS while disconnected.
 * All state callbacks funnel through [runServiceWork] so the service keeps single-thread ownership.
 */
internal class NetworkDiscovery(
    private val nsdManager: NsdManager,
    private val mainExecutor: Executor,
    private val runServiceWork: (() -> Unit) -> Unit,
    private val onResolved: (NsdServiceInfo) -> Unit,
) {
    private var listener: NsdManager.DiscoveryListener? = null

    fun log(message: String) {
        Log.i("BinderClipNSD", message)
        DiagnosticLog.info(message)
    }

    fun start() {
        stop()
        val discoveryListener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(regType: String) {}
            override fun onServiceFound(service: NsdServiceInfo) {
                if (service.serviceType.trimEnd('.') != AppProfile.current.bonjourType) return
                runCatching {
                    if (Build.VERSION.SDK_INT >= 34) {
                        val infoCallback = object : NsdManager.ServiceInfoCallback {
                            override fun onServiceUpdated(info: NsdServiceInfo) {
                                runCatching { nsdManager.unregisterServiceInfoCallback(this) }
                                runServiceWork { onResolved(info) }
                            }
                            override fun onServiceLost() {}
                            override fun onServiceInfoCallbackRegistrationFailed(errorCode: Int) {}
                            override fun onServiceInfoCallbackUnregistered() {}
                        }
                        nsdManager.registerServiceInfoCallback(service, mainExecutor, infoCallback)
                    } else {
                        val resolveListener = object : NsdManager.ResolveListener {
                            override fun onResolveFailed(serviceInfo: NsdServiceInfo?, errorCode: Int) {}
                            override fun onServiceResolved(info: NsdServiceInfo) {
                                runServiceWork { onResolved(info) }
                            }
                        }
                        @Suppress("DEPRECATION")
                        nsdManager.resolveService(service, resolveListener)
                    }
                }
            }
            override fun onServiceLost(service: NsdServiceInfo) {}
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                DiagnosticLog.info("NSD discovery failed to start (error $errorCode)")
                runServiceWork { listener = null }
            }
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {
                runServiceWork { listener = null }
            }
        }
        listener = discoveryListener
        runCatching {
            nsdManager.discoverServices(AppProfile.current.bonjourType + ".", NsdManager.PROTOCOL_DNS_SD, discoveryListener)
        }.onSuccess { log("NSD discovery started") }
    }

    fun stop() {
        listener?.let {
            runCatching { nsdManager.stopServiceDiscovery(it) }
            listener = null
        }
    }

    /** Discovery is only useful while disconnected; pause it while connected to save battery. */
    fun refresh(hasGroupKey: Boolean, isConnected: Boolean) {
        if (!hasGroupKey || isConnected) {
            if (listener != null) log("NSD paused (paired and connected)")
            stop()
        } else if (listener == null) {
            start()
        }
    }

    companion object {
        /** Bare "host:port" candidates must stay IPv4 (see parseEndpoint); loopback is never advertised. */
        fun resolvedIPv4(info: NsdServiceInfo): String? {
            val hosts = if (Build.VERSION.SDK_INT >= 34) {
                info.hostAddresses.mapNotNull { it.hostAddress }
            } else {
                @Suppress("DEPRECATION")
                listOfNotNull(info.host?.hostAddress)
            }
            return hosts.firstOrNull { it.contains('.') && !it.startsWith("127.") }
        }
    }
}
