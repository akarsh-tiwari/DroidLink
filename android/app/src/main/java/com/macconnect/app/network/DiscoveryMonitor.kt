package com.macconnect.app.network

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import com.macconnect.app.protocol.InputGuard
import com.macconnect.app.protocol.WireProtocol
import java.nio.charset.StandardCharsets
import java.util.concurrent.ConcurrentHashMap

data class DiscoveredMacPeer(
    val deviceId: String,
    val name: String,
    val model: String,
    val hostIp: String,
    val controlPort: Int,
    val transferPort: Int,
    val shortFingerprint: String
)

/**
 * Passive mDNS/NSD (`_macconnect._tcp.`) advertiser and peer listener.
 * Releases `WifiManager.MulticastLock` as soon as a trusted session is established (`suspendMulticastBrowse`)
 * so the Wi-Fi radio returns to hardware packet-filtering sleep with near-zero battery draw.
 */
class DiscoveryMonitor(
    context: Context,
    private val localDeviceId: String,
    private val localCertificateFingerprint: String,
    private val onPeersUpdated: (List<DiscoveredMacPeer>) -> Unit
) {
    private val appContext = context.applicationContext
    private val nsdManager = appContext.getSystemService(Context.NSD_SERVICE) as? NsdManager
    private val wifiManager = appContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
    private var multicastLock: WifiManager.MulticastLock? = null

    private var registrationListener: NsdManager.RegistrationListener? = null
    private var discoveryListener: NsdManager.DiscoveryListener? = null
    private val discovered = ConcurrentHashMap<String, DiscoveredMacPeer>()

    fun start(controlPort: Int, transferPort: Int, browsePeers: Boolean = true) {
        stop()
        registerService(controlPort, transferPort)
        if (browsePeers) {
            resumeMulticastBrowse()
        }
    }

    fun resumeMulticastBrowse() {
        if (discoveryListener != null) return
        try {
            if (multicastLock == null) {
                multicastLock = wifiManager?.createMulticastLock("MacConnectMdns")?.apply {
                    setReferenceCounted(false)
                }
            }
            if (multicastLock?.isHeld != true) {
                multicastLock?.acquire()
            }
        } catch (_: Exception) {
        }
        startDiscovery()
    }

    fun suspendMulticastBrowse() {
        discoveryListener?.let {
            try { nsdManager?.stopServiceDiscovery(it) } catch (_: Exception) {}
        }
        discoveryListener = null
        try {
            if (multicastLock?.isHeld == true) multicastLock?.release()
        } catch (_: Exception) {
        }
    }

    fun stop() {
        suspendMulticastBrowse()
        registrationListener?.let {
            try { nsdManager?.unregisterService(it) } catch (_: Exception) {}
        }
        registrationListener = null
        multicastLock = null
        discovered.clear()
    }

    private fun registerService(controlPort: Int, transferPort: Int) {
        val nsd = nsdManager ?: return
        val deviceLabel = InputGuard.sanitizeLabel("${Build.MANUFACTURER} ${Build.MODEL}".trim(), "Android Phone")
        val localIp = findLocalLanIpv4()
        val info = NsdServiceInfo().apply {
            serviceName = "DroidLink-${deviceLabel.take(20)}"
            serviceType = WireProtocol.BONJOUR_SERVICE_TYPE
            port = controlPort
            setAttribute("v", WireProtocol.VERSION.toString())
            setAttribute("id", localDeviceId)
            setAttribute("name", deviceLabel)
            setAttribute("plat", "android")
            setAttribute("model", InputGuard.sanitizeLabel(Build.MODEL ?: "Android", "Android"))
            setAttribute("ws", controlPort.toString())
            setAttribute("xfer", transferPort.toString())
            setAttribute("fp", localCertificateFingerprint.take(16))
            setAttribute("p2p", "1")
            if (localIp != null) setAttribute("ip", localIp)
        }

        val reg = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(serviceInfo: NsdServiceInfo) {}
            override fun onRegistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {}
            override fun onServiceUnregistered(serviceInfo: NsdServiceInfo) {}
            override fun onUnregistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {}
        }
        registrationListener = reg
        try {
            nsd.registerService(info, NsdManager.PROTOCOL_DNS_SD, reg)
        } catch (_: Exception) {
            registrationListener = null
        }
    }

    private fun startDiscovery() {
        val nsd = nsdManager ?: return
        val disc = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(regType: String) {}
            override fun onServiceFound(service: NsdServiceInfo) {
                val st = service.serviceType.lowercase()
                if (!st.contains("_droidlink._tcp") && !st.contains("_macconnect._tcp")) return
                resolveService(service)
            }
            override fun onServiceLost(service: NsdServiceInfo) {
                discovered.entries.removeIf { it.value.name == service.serviceName }
                emitList()
            }
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
        }
        discoveryListener = disc
        try {
            nsd.discoverServices(WireProtocol.BONJOUR_SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, disc)
        } catch (_: Exception) {
            discoveryListener = null
        }
    }

    @Suppress("DEPRECATION")
    private fun resolveService(service: NsdServiceInfo) {
        val nsd = nsdManager ?: return
        try {
            nsd.resolveService(service, object : NsdManager.ResolveListener {
                override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {}
                override fun onServiceResolved(resolved: NsdServiceInfo) = handleResolved(resolved)
            })
        } catch (_: Exception) {
        }
    }

    @Suppress("DEPRECATION")
    private fun handleResolved(resolved: NsdServiceInfo) {
        val attrs = resolved.attributes
        fun txt(key: String): String? = attrs[key]?.let { String(it, StandardCharsets.UTF_8) }

        val id = txt("id")?.takeIf { InputGuard.isSafeIdentifier(it) && it != localDeviceId } ?: return
        val plat = txt("plat").orEmpty()
        if (plat != "macos" && plat != "windows") return

        val resolvedHost = resolved.host?.hostAddress?.removePrefix("::ffff:")
        val txtIp = txt("ip")?.takeIf { InputGuard.isLocalPeerIpv4(it) }
        val hostAddr = when {
            txtIp != null -> txtIp
            resolvedHost != null && InputGuard.isLocalPeerIpv4(resolvedHost) -> resolvedHost
            else -> return
        }

        val wsPort = txt("ws")?.toIntOrNull()?.takeIf { InputGuard.isValidPort(it) } ?: resolved.port
        val xferPort = txt("xfer")?.toIntOrNull()?.takeIf { InputGuard.isValidPort(it) } ?: WireProtocol.DEFAULT_TRANSFER_PORT
        val name = InputGuard.sanitizeLabel(txt("name") ?: resolved.serviceName, "Mac")
        val model = InputGuard.sanitizeLabel(txt("model") ?: "Mac", "Mac")
        val fp = txt("fp").orEmpty()

        discovered[id] = DiscoveredMacPeer(
            deviceId = id,
            name = name,
            model = model,
            hostIp = hostAddr,
            controlPort = wsPort,
            transferPort = xferPort,
            shortFingerprint = fp
        )
        emitList()
    }

    private fun emitList() {
        onPeersUpdated(discovered.values.sortedBy { it.name.lowercase() })
    }

    companion object {
        fun findLocalLanIpv4(): String? {
            return try {
                val ifaces = java.net.NetworkInterface.getNetworkInterfaces() ?: return null
                var candidate: String? = null
                while (ifaces.hasMoreElements()) {
                    val iface = ifaces.nextElement()
                    if (!iface.isUp || iface.isLoopback) continue
                    val addrs = iface.inetAddresses
                    while (addrs.hasMoreElements()) {
                        val addr = addrs.nextElement()
                        val ip = addr.hostAddress ?: continue
                        if (!ip.contains(':') && InputGuard.isLocalPeerIpv4(ip)) {
                            if (iface.name.startsWith("wlan") || iface.name.startsWith("en") || iface.name.startsWith("ap")) {
                                return ip
                            }
                            if (candidate == null) candidate = ip
                        }
                    }
                }
                candidate
            } catch (_: Exception) {
                null
            }
        }
    }
}
