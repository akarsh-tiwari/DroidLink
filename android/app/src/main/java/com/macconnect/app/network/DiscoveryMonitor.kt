package com.macconnect.app.network

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import com.macconnect.app.protocol.InputGuard
import com.macconnect.app.protocol.UdpDiscoveryBeacon
import com.macconnect.app.protocol.WireProtocol
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.nio.charset.StandardCharsets
import java.util.ArrayDeque
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

data class DiscoveredMacPeer(
    val deviceId: String,
    val name: String,
    val model: String,
    val hostIp: String,
    val controlPort: Int,
    val transferPort: Int,
    val shortFingerprint: String,
    val transportHint: String = "Wi-Fi"
)

/**
 * Dual-engine local peer discovery combining Android NSD (`_droidlink._tcp.`) with a lightweight
 * UDP Subnet Beacon (`255.255.255.255:47923` + directed subnet broadcast) for Zero-QR 1-Tap Nearby Pairing.
 * Serializes `NsdManager.resolveService` calls to prevent Android `FAILURE_ALREADY_ACTIVE` drops.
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

    private val mdnsPeers = ConcurrentHashMap<String, DiscoveredMacPeer>()
    private val udpPeers = ConcurrentHashMap<String, Pair<DiscoveredMacPeer, Long>>()

    private val resolveLock = Any()
    private val resolveQueue = ArrayDeque<NsdServiceInfo>()
    private var isResolving = false

    private val udpScheduler = Executors.newSingleThreadScheduledExecutor { r ->
        Thread(r, "dl-udp-beacon").apply { isDaemon = true }
    }
    @Volatile private var udpSocket: DatagramSocket? = null
    @Volatile private var udpReaderThread: Thread? = null
    private var beaconTask: ScheduledFuture<*>? = null

    @Volatile private var currentControlPort: Int = WireProtocol.DEFAULT_CONTROL_PORT
    @Volatile private var currentTransferPort: Int = WireProtocol.DEFAULT_TRANSFER_PORT

    fun start(controlPort: Int, transferPort: Int, browsePeers: Boolean = true) {
        stop()
        currentControlPort = controlPort
        currentTransferPort = transferPort
        registerService(controlPort, transferPort)
        startUdpBeaconEngine()
        if (browsePeers) {
            resumeMulticastBrowse()
        }
    }

    fun broadcastNow() {
        udpScheduler.execute { sendUdpBeaconPacket() }
    }

    fun resumeMulticastBrowse() {
        startUdpBeaconEngine()
        broadcastNow()
        if (discoveryListener != null) return
        try {
            if (multicastLock == null) {
                multicastLock = wifiManager?.createMulticastLock("DroidLinkMdns")?.apply {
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
        synchronized(resolveLock) {
            resolveQueue.clear()
            isResolving = false
        }
        try {
            if (multicastLock?.isHeld == true) multicastLock?.release()
        } catch (_: Exception) {
        }
    }

    fun stop() {
        suspendMulticastBrowse()
        stopUdpBeaconEngine()
        registrationListener?.let {
            try { nsdManager?.unregisterService(it) } catch (_: Exception) {}
        }
        registrationListener = null
        multicastLock = null
        mdnsPeers.clear()
        udpPeers.clear()
    }

    // MARK: Engine 1 — NSD / mDNS (`_droidlink._tcp.`)

    private fun registerService(controlPort: Int, transferPort: Int) {
        val nsd = nsdManager ?: return
        val deviceLabel = InputGuard.sanitizeLabel("${Build.MANUFACTURER} ${Build.MODEL}".trim(), "Android Phone")
        val localIp = findLocalLanIpv4()
        val bandLabel = detectLocalTransportHint()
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
            setAttribute("fp", localCertificateFingerprint.take(16).uppercase())
            setAttribute("p2p", "1")
            setAttribute("band", bandLabel)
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
                enqueueResolve(service)
            }
            override fun onServiceLost(service: NsdServiceInfo) {
                mdnsPeers.entries.removeIf { it.value.name == service.serviceName }
                emitMergedList()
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

    private fun enqueueResolve(service: NsdServiceInfo) {
        synchronized(resolveLock) {
            resolveQueue.addLast(service)
            if (!isResolving) {
                isResolving = true
                pumpNextResolveLocked()
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun pumpNextResolveLocked() {
        val next = resolveQueue.pollFirst()
        if (next == null) {
            isResolving = false
            return
        }
        val nsd = nsdManager ?: run {
            isResolving = false
            return
        }
        try {
            nsd.resolveService(next, object : NsdManager.ResolveListener {
                override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                    synchronized(resolveLock) { pumpNextResolveLocked() }
                }
                override fun onServiceResolved(resolved: NsdServiceInfo) {
                    handleResolved(resolved)
                    synchronized(resolveLock) { pumpNextResolveLocked() }
                }
            })
        } catch (_: Exception) {
            synchronized(resolveLock) { pumpNextResolveLocked() }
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
        val fp = txt("fp").orEmpty().uppercase()
        val hint = txt("band")?.takeIf { it.isNotBlank() } ?: detectLocalTransportHint()

        mdnsPeers[id] = DiscoveredMacPeer(
            deviceId = id,
            name = name,
            model = model,
            hostIp = hostAddr,
            controlPort = wsPort,
            transferPort = xferPort,
            shortFingerprint = fp,
            transportHint = InputGuard.sanitizeLabel(hint, "Wi-Fi")
        )
        emitMergedList()
    }

    // MARK: Engine 2 — UDP Subnet Beacon (`0.0.0.0:47923`)

    private fun startUdpBeaconEngine() {
        if (udpSocket != null) return
        val sock = try {
            DatagramSocket(null).apply {
                reuseAddress = true
                broadcast = true
                bind(InetSocketAddress("0.0.0.0", WireProtocol.UDP_BEACON_PORT))
            }
        } catch (_: Exception) {
            return
        }
        udpSocket = sock

        val reader = Thread({
            val buf = ByteArray(2048)
            while (udpSocket === sock && !sock.isClosed) {
                val packet = DatagramPacket(buf, buf.size)
                try {
                    sock.receive(packet)
                    val json = String(packet.data, packet.offset, packet.length, StandardCharsets.UTF_8)
                    val senderIp = packet.address?.hostAddress?.removePrefix("::ffff:")
                    handleUdpBeaconJson(json, senderIp)
                } catch (_: Exception) {
                    if (sock.isClosed) break
                }
            }
        }, "dl-udp-rx").apply { isDaemon = true }
        udpReaderThread = reader
        reader.start()

        beaconTask?.cancel(false)
        beaconTask = udpScheduler.scheduleAtFixedRate({
            sendUdpBeaconPacket()
            pruneStaleUdpPeers()
        }, 250L, 3_000L, TimeUnit.MILLISECONDS)
    }

    private fun stopUdpBeaconEngine() {
        beaconTask?.cancel(false)
        beaconTask = null
        val sock = udpSocket
        udpSocket = null
        try { sock?.close() } catch (_: Exception) {}
        udpReaderThread = null
    }

    private fun sendUdpBeaconPacket() {
        val sock = udpSocket ?: return
        if (sock.isClosed) return
        val localIp = findLocalLanIpv4() ?: return
        val deviceLabel = InputGuard.sanitizeLabel("${Build.MANUFACTURER} ${Build.MODEL}".trim(), "Android Phone")
        val beacon = UdpDiscoveryBeacon(
            id = localDeviceId,
            name = deviceLabel,
            plat = "android",
            model = InputGuard.sanitizeLabel(Build.MODEL ?: "Android", "Android"),
            ip = localIp,
            ws = currentControlPort,
            xfer = currentTransferPort,
            fp = localCertificateFingerprint.take(16).uppercase(),
            band = detectLocalTransportHint()
        )
        val payload = WireProtocol.gson.toJson(beacon).toByteArray(StandardCharsets.UTF_8)
        if (payload.size > 1024) return

        for (bcast in findSubnetBroadcastAddresses()) {
            try {
                val target = InetAddress.getByName(bcast)
                val pkt = DatagramPacket(payload, payload.size, target, WireProtocol.UDP_BEACON_PORT)
                sock.send(pkt)
            } catch (_: Exception) {
            }
        }
    }

    private fun handleUdpBeaconJson(rawJson: String, senderIp: String?) {
        if (rawJson.length > 1500) return
        val beacon = try {
            WireProtocol.gson.fromJson(rawJson, UdpDiscoveryBeacon::class.java)
        } catch (_: Exception) {
            null
        } ?: return

        if (beacon.t != "dl_beacon") return
        if (beacon.plat != "macos" && beacon.plat != "windows") return
        if (!InputGuard.isSafeIdentifier(beacon.id) || beacon.id == localDeviceId) return
        if (!InputGuard.isValidPort(beacon.ws) || !InputGuard.isValidPort(beacon.xfer)) return

        val validIp = when {
            senderIp != null && InputGuard.isLocalPeerIpv4(senderIp) -> senderIp
            InputGuard.isLocalPeerIpv4(beacon.ip) -> beacon.ip
            else -> return
        }

        val peer = DiscoveredMacPeer(
            deviceId = beacon.id,
            name = InputGuard.sanitizeLabel(beacon.name, "Mac"),
            model = InputGuard.sanitizeLabel(beacon.model, "Mac"),
            hostIp = validIp,
            controlPort = beacon.ws,
            transferPort = beacon.xfer,
            shortFingerprint = beacon.fp.take(64).uppercase(),
            transportHint = InputGuard.sanitizeLabel(beacon.band ?: detectLocalTransportHint(), "Wi-Fi")
        )
        val prev = udpPeers.put(beacon.id, peer to System.currentTimeMillis())
        if (prev?.first != peer) {
            emitMergedList()
        }
    }

    private fun pruneStaleUdpPeers() {
        val cutoff = System.currentTimeMillis() - 16_000L
        val removed = udpPeers.entries.removeIf { it.value.second < cutoff }
        if (removed) emitMergedList()
    }

    private fun emitMergedList() {
        val merged = HashMap<String, DiscoveredMacPeer>(mdnsPeers)
        for ((id, entry) in udpPeers) {
            val existing = merged[id]
            if (existing == null) {
                merged[id] = entry.first
            } else if (existing.shortFingerprint.isEmpty() && entry.first.shortFingerprint.isNotEmpty()) {
                merged[id] = existing.copy(shortFingerprint = entry.first.shortFingerprint)
            }
        }
        onPeersUpdated(merged.values.sortedBy { it.name.lowercase() })
    }

    @Suppress("DEPRECATION")
    private fun detectLocalTransportHint(): String {
        try {
            val ifaces = NetworkInterface.getNetworkInterfaces()
            while (ifaces != null && ifaces.hasMoreElements()) {
                val iface = ifaces.nextElement()
                if (iface.isUp && !iface.isLoopback && (iface.name.startsWith("ap") || iface.name.contains("swlan"))) {
                    val hasIpv4 = iface.inetAddresses.toList().any { it is Inet4Address && InputGuard.isLocalPeerIpv4(it.hostAddress.orEmpty()) }
                    if (hasIpv4) return "Hotspot"
                }
            }
            val freq = wifiManager?.connectionInfo?.frequency ?: 0
            if (freq >= 4900) return "Wi-Fi 5GHz"
            if (freq in 2400..2500) return "Wi-Fi 2.4GHz"
        } catch (_: Exception) {
        }
        return "Wi-Fi"
    }

    companion object {
        fun findLocalLanIpv4(): String? {
            return try {
                val ifaces = NetworkInterface.getNetworkInterfaces() ?: return null
                var candidate: String? = null
                while (ifaces.hasMoreElements()) {
                    val iface = ifaces.nextElement()
                    if (!iface.isUp || iface.isLoopback) continue
                    val addrs = iface.inetAddresses
                    while (addrs.hasMoreElements()) {
                        val addr = addrs.nextElement()
                        val ip = addr.hostAddress ?: continue
                        if (!ip.contains(':') && InputGuard.isLocalPeerIpv4(ip)) {
                            if (iface.name.startsWith("wlan") || iface.name.startsWith("en") || iface.name.startsWith("ap") || iface.name.contains("swlan")) {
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

        fun findSubnetBroadcastAddresses(): List<String> {
            val out = LinkedHashSet<String>()
            try {
                val ifaces = NetworkInterface.getNetworkInterfaces()
                while (ifaces != null && ifaces.hasMoreElements()) {
                    val iface = ifaces.nextElement()
                    if (!iface.isUp || iface.isLoopback) continue
                    for (ia in iface.interfaceAddresses) {
                        val bcast = ia.broadcast?.hostAddress
                        if (!bcast.isNullOrBlank() && !bcast.contains(':')) {
                            out.add(bcast)
                        }
                    }
                }
            } catch (_: Exception) {
            }
            out.add("255.255.255.255")
            return out.toList()
        }
    }
}
