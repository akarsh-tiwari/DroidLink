package com.macconnect.app.network

import android.annotation.SuppressLint
import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.p2p.WifiP2pConfig
import android.net.wifi.p2p.WifiP2pManager
import android.os.Looper

/**
 * Passive, OS-driven network state listener (`ConnectivityManager.NetworkCallback`) with
 * routerless Wi-Fi Direct (`WifiP2pManager`) fallback. Never polls or holds wake-locks.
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
        val mgr = p2pManager ?: return
        val ch = p2pChannel ?: mgr.initialize(appContext, Looper.getMainLooper(), null)?.also { p2pChannel = it } ?: return
        try {
            mgr.requestConnectionInfo(ch) { info ->
                if (info?.groupFormed == true && info.groupOwnerAddress != null) {
                    p2pGroupOwnerIp = info.groupOwnerAddress.hostAddress
                    isLocalLinkAvailable = true
                    onLocalNetworkChanged(true, true)
                } else {
                    mgr.createGroup(ch, object : WifiP2pManager.ActionListener {
                        override fun onSuccess() {
                            mgr.requestConnectionInfo(ch) { fresh ->
                                p2pGroupOwnerIp = fresh?.groupOwnerAddress?.hostAddress ?: "192.168.49.1"
                                isLocalLinkAvailable = true
                                onLocalNetworkChanged(true, true)
                            }
                        }
                        override fun onFailure(reason: Int) {}
                    })
                }
            }
        } catch (_: SecurityException) {
        } catch (_: Exception) {
        }
    }

    @SuppressLint("MissingPermission")
    fun stopWifiDirectFallback() {
        val mgr = p2pManager ?: return
        val ch = p2pChannel ?: return
        try {
            mgr.removeGroup(ch, null)
        } catch (_: Exception) {
        }
        p2pGroupOwnerIp = null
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
        val hasLocal = anyTransport || DiscoveryMonitor.findLocalLanIpv4() != null
        val changed = hasLocal != isLocalLinkAvailable
        isLocalLinkAvailable = hasLocal
        if (changed) {
            onLocalNetworkChanged(hasLocal, false)
        }
    }
}
