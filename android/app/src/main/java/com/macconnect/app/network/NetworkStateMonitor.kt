package com.macconnect.app.network

import android.annotation.SuppressLint
import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.p2p.WifiP2pManager
import android.os.Looper
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

data class WifiDirectCredentials(
    val ssid: String,
    val passphrase: String,
    val groupOwnerIp: String,
    val qrPayload: String,
    val errorMessage: String? = null
)

/**
 * Passive, OS-driven network state listener (`ConnectivityManager.NetworkCallback`) with
 * routerless Wi-Fi Direct (`WifiP2pManager`) fallback and scannable WPA QR credentials.
 */
class NetworkStateMonitor(
    context: Context,
    private val onLocalNetworkChanged: (available: Boolean, isP2pFallback: Boolean) -> Unit
) {
    private val appContext = context.applicationContext
    private val connectivity = appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
    private val p2pManager = appContext.getSystemService(Context.WIFI_P2P_SERVICE) as? WifiP2pManager
    private var p2pChannel: WifiP2pManager.Channel? = null

    @Volatile private var registered = false
    @Volatile var isLocalLinkAvailable: Boolean = false
        private set
    @Volatile var p2pGroupOwnerIp: String? = null
        private set

    private val _wifiDirectCredentials = MutableStateFlow<WifiDirectCredentials?>(null)
    val wifiDirectCredentials: StateFlow<WifiDirectCredentials?> = _wifiDirectCredentials.asStateFlow()

    private val _wifiDirectError = MutableStateFlow<String?>(null)
    val wifiDirectError: StateFlow<String?> = _wifiDirectError.asStateFlow()

    private val callback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) {
            evaluateCurrentLink()
        }

        override fun onCapabilitiesChanged(network: Network, networkCapabilities: NetworkCapabilities) {
            evaluateCurrentLink()
        }

        override fun onLost(network: Network) {
            evaluateCurrentLink()
        }
    }

    fun start() {
        if (registered) return
        val cm = connectivity ?: return
        val req = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .addTransportType(NetworkCapabilities.TRANSPORT_ETHERNET)
            .addTransportType(NetworkCapabilities.TRANSPORT_USB)
            .build()
        try {
            cm.registerNetworkCallback(req, callback)
            registered = true
            evaluateCurrentLink()
        } catch (_: Exception) {
        }
    }

    fun stop() {
        if (registered) {
            try { connectivity?.unregisterNetworkCallback(callback) } catch (_: Exception) {}
            registered = false
        }
        stopWifiDirectFallback()
    }

    @SuppressLint("MissingPermission")
    fun activateWifiDirectFallbackIfRouterless() {
        if (isLocalLinkAvailable) return
        startWifiDirectHotspot(forceWhenWifiConnected = false)
    }

    @SuppressLint("MissingPermission")
    fun startWifiDirectHotspot(forceWhenWifiConnected: Boolean = true) {
        if (!forceWhenWifiConnected && isLocalLinkAvailable) return
        val mgr = p2pManager ?: run {
            _wifiDirectError.value = "Wi-Fi Direct hardware is unavailable on this device"
            return
        }
        val ch = p2pChannel ?: mgr.initialize(appContext, Looper.getMainLooper(), null)?.also { p2pChannel = it } ?: run {
            _wifiDirectError.value = "Could not initialize Wi-Fi Direct channel"
            return
        }
        _wifiDirectError.value = null
        try {
            mgr.requestGroupInfo(ch) { existingGroup ->
                if (existingGroup != null && !existingGroup.networkName.isNullOrBlank()) {
                    publishGroupCredentials(mgr, ch, existingGroup.networkName, existingGroup.passphrase.orEmpty())
                } else {
                    mgr.createGroup(ch, object : WifiP2pManager.ActionListener {
                        override fun onSuccess() {
                            requestFreshGroupCredentials(mgr, ch, attempt = 0)
                        }

                        override fun onFailure(reason: Int) {
                            _wifiDirectError.value = when (reason) {
                                WifiP2pManager.P2P_UNSUPPORTED -> "Wi-Fi Direct is not supported on this device"
                                WifiP2pManager.BUSY -> "Wi-Fi Direct is busy — retry in a few seconds"
                                else -> "Enable Wi-Fi and Nearby Wi-Fi Devices permission to start Wi-Fi Direct (code $reason)"
                            }
                        }
                    })
                }
            }
        } catch (_: SecurityException) {
            _wifiDirectError.value = "Grant Nearby Wi-Fi Devices permission to create a Wi-Fi Direct hotspot"
        } catch (err: Exception) {
            _wifiDirectError.value = err.message ?: "Failed to start Wi-Fi Direct hotspot"
        }
    }

    @SuppressLint("MissingPermission")
    private fun requestFreshGroupCredentials(mgr: WifiP2pManager, ch: WifiP2pManager.Channel, attempt: Int) {
        try {
            mgr.requestGroupInfo(ch) { group ->
                val ssid = group?.networkName.orEmpty()
                val pass = group?.passphrase.orEmpty()
                if (ssid.isNotBlank() && pass.isNotBlank()) {
                    publishGroupCredentials(mgr, ch, ssid, pass)
                } else if (attempt < 5) {
                    android.os.Handler(Looper.getMainLooper()).postDelayed({
                        requestFreshGroupCredentials(mgr, ch, attempt + 1)
                    }, 350L)
                } else {
                    publishGroupCredentials(mgr, ch, ssid.ifBlank { "DIRECT-DroidLink" }, pass)
                }
            }
        } catch (_: SecurityException) {
            _wifiDirectError.value = "Nearby Wi-Fi Devices permission required to read hotspot credentials"
        } catch (_: Exception) {
        }
    }

    @SuppressLint("MissingPermission")
    private fun publishGroupCredentials(
        mgr: WifiP2pManager,
        ch: WifiP2pManager.Channel,
        ssid: String,
        passphrase: String
    ) {
        try {
            mgr.requestConnectionInfo(ch) { info ->
                val ownerIp = info?.groupOwnerAddress?.hostAddress ?: "192.168.49.1"
                p2pGroupOwnerIp = ownerIp
                isLocalLinkAvailable = true
                _wifiDirectError.value = null
                _wifiDirectCredentials.value = WifiDirectCredentials(
                    ssid = ssid,
                    passphrase = passphrase,
                    groupOwnerIp = ownerIp,
                    qrPayload = buildWifiQrPayload(ssid, passphrase)
                )
                onLocalNetworkChanged(true, true)
            }
        } catch (_: Exception) {
            val ownerIp = "192.168.49.1"
            p2pGroupOwnerIp = ownerIp
            isLocalLinkAvailable = true
            _wifiDirectCredentials.value = WifiDirectCredentials(
                ssid = ssid,
                passphrase = passphrase,
                groupOwnerIp = ownerIp,
                qrPayload = buildWifiQrPayload(ssid, passphrase)
            )
            onLocalNetworkChanged(true, true)
        }
    }

    @SuppressLint("MissingPermission")
    fun stopWifiDirectFallback() {
        val mgr = p2pManager
        val ch = p2pChannel
        if (mgr != null && ch != null) {
            try {
                mgr.removeGroup(ch, null)
            } catch (_: Exception) {
            }
        }
        p2pGroupOwnerIp = null
        _wifiDirectCredentials.value = null
        _wifiDirectError.value = null
    }

    @Suppress("DEPRECATION")
    private fun evaluateCurrentLink() {
        val cm = connectivity ?: return
        val anyTransport = try {
            cm.allNetworks.any { net ->
                val caps = cm.getNetworkCapabilities(net)
                caps != null && (
                        caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                        caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) ||
                        caps.hasTransport(NetworkCapabilities.TRANSPORT_USB)
                )
            }
        } catch (_: Exception) {
            false
        }
        val hasLocal = anyTransport || DiscoveryMonitor.findLocalLanIpv4() != null || _wifiDirectCredentials.value != null
        val changed = hasLocal != isLocalLinkAvailable
        isLocalLinkAvailable = hasLocal
        if (changed) {
            onLocalNetworkChanged(hasLocal, _wifiDirectCredentials.value != null)
        }
    }

    companion object {
        fun buildWifiQrPayload(ssid: String, passphrase: String): String {
            val escapedSsid = escapeWifiQrField(ssid)
            val escapedPass = escapeWifiQrField(passphrase)
            return "WIFI:T:WPA;S:$escapedSsid;P:$escapedPass;;"
        }

        internal fun escapeWifiQrField(raw: String): String {
            val sb = StringBuilder(raw.length)
            for (ch in raw) {
                when (ch) {
                    '\\', ';', ',', ':', '"' -> sb.append('\\').append(ch)
                    else -> sb.append(ch)
                }
            }
            return sb.toString()
        }
    }
}
