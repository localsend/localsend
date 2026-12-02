package org.localsend.localsend_app

import android.Manifest
import android.annotation.SuppressLint
import android.annotation.TargetApi
import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.aware.AttachCallback
import android.net.wifi.aware.DiscoverySession
import android.net.wifi.aware.DiscoverySessionCallback
import android.net.wifi.aware.PeerHandle
import android.net.wifi.aware.PublishConfig
import android.net.wifi.aware.PublishDiscoverySession
import android.net.wifi.aware.SubscribeConfig
import android.net.wifi.aware.SubscribeDiscoverySession
import android.net.wifi.aware.WifiAwareManager
import android.net.wifi.aware.WifiAwareNetworkInfo
import android.net.wifi.aware.WifiAwareNetworkSpecifier
import android.net.wifi.aware.WifiAwareSession
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.ServerSocket
import java.net.Socket
import java.nio.ByteBuffer
import java.security.SecureRandom
import java.util.concurrent.Executors
import java.util.concurrent.Semaphore

/** Discovers LocalSend peers and keeps their Android Aware networks alive while in use. */
@TargetApi(29)
internal class WifiAwareController(private val activity: Activity, messenger: BinaryMessenger) {
    companion object {
        const val PERMISSION_REQUEST = 5
        private const val SERVICE = "localsend-aware-v1"
        private const val TAG = "LocalSendWifiAware"
        private const val MAX_PATHS_PER_ROLE = 8
        private const val MAX_DISCOVERED_PEERS = 32
        private const val CONNECT: Byte = 1
        private const val READY: Byte = 2
        private val serviceKeyPattern = Regex("[0-9a-f]{32}")
    }

    private val channel = MethodChannel(messenger, "org.localsend/wifi_aware")
    private val handler = Handler(Looper.getMainLooper())
    private val manager = activity.getSystemService(WifiAwareManager::class.java)
    private val connectivity = activity.getSystemService(ConnectivityManager::class.java)
    private val permissions: Array<String>
        get() = if (Build.VERSION.SDK_INT >= 33) {
            arrayOf(Manifest.permission.NEARBY_WIFI_DEVICES)
        } else {
            arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION)
        }
    private val isSupported: Boolean
        get() = Build.VERSION.SDK_INT >= 29 && manager != null &&
            activity.packageManager.hasSystemFeature(PackageManager.FEATURE_WIFI_AWARE)

    private var permissionResult: MethodChannel.Result? = null
    private var port: Int? = null
    private var receiverRegistered = false
    private var generation = 0
    private var retryEpoch: Int? = null
    private var lastStatus: String? = null
    private var aware: WifiAwareSession? = null
    private var publisher: PublishDiscoverySession? = null
    private var subscriber: SubscribeDiscoverySession? = null
    private val outgoing = mutableMapOf<PeerHandle, Path>()
    private val incoming = mutableMapOf<PeerHandle, Path>()
    private val advertisedKeys = linkedMapOf<PeerHandle, String>()
    private val pending = mutableMapOf<PeerHandle, Int>()
    private var nextMessage = 0
    private val socketSlots = Semaphore(40)

    private val availability = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) = reconnect()
    }

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "supported" -> result.success(isSupported)
                "isAwareInterface" -> result.success(isAwareInterface(call.argument<Int>("scope")))
                "requestAccess" -> when {
                    !isSupported -> result.success(false)
                    activity.checkSelfPermission(permissions.first()) == PackageManager.PERMISSION_GRANTED -> result.success(true)
                    permissionResult != null -> result.success(false)
                    else -> {
                        permissionResult = result
                        activity.requestPermissions(permissions, PERMISSION_REQUEST)
                    }
                }
                "start" -> {
                    val requestedPort = call.argument<Int>("port")
                    if (!isSupported || requestedPort == null || requestedPort !in 1..65535 ||
                        activity.checkSelfPermission(permissions.first()) != PackageManager.PERMISSION_GRANTED
                    ) {
                        result.success(false)
                    } else {
                        start(requestedPort)
                        result.success(true)
                    }
                }
                "stop" -> {
                    stop()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun isAwareInterface(scope: Int?): Boolean {
        if (!isSupported || scope == null || scope <= 0) return false
        val name = runCatching { NetworkInterface.getByIndex(scope)?.name }.getOrNull() ?: return false
        return connectivity.allNetworks.any { network ->
            connectivity.getNetworkCapabilities(network)?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI_AWARE) == true &&
                connectivity.getLinkProperties(network)?.interfaceName == name
        }
    }

    fun onPermissionResult(granted: Boolean) {
        val result = permissionResult
        permissionResult = null
        result?.success(granted)
    }

    fun dispose() {
        stop()
        onPermissionResult(false)
        channel.setMethodCallHandler(null)
    }

    @SuppressLint("UnspecifiedRegisterReceiverFlag")
    private fun start(serverPort: Int) {
        if (port == serverPort) return
        port = serverPort
        lastStatus = null
        if (!receiverRegistered) {
            val filter = IntentFilter(WifiAwareManager.ACTION_WIFI_AWARE_STATE_CHANGED)
            if (Build.VERSION.SDK_INT >= 33) {
                activity.registerReceiver(availability, filter, Context.RECEIVER_EXPORTED)
            } else {
                activity.registerReceiver(availability, filter)
            }
            receiverRegistered = true
        }
        reconnect()
    }

    private fun stop() {
        port = null
        if (receiverRegistered) {
            activity.unregisterReceiver(availability)
            receiverRegistered = false
        }
        closeSessions()
    }

    private fun closeSessions() {
        generation++
        (outgoing.values + incoming.values).forEach(Path::close)
        outgoing.clear()
        incoming.clear()
        pending.clear()
        advertisedKeys.clear()
        publisher?.close()
        publisher = null
        subscriber?.close()
        subscriber = null
        aware?.close()
        aware = null
        publishEndpoints()
    }

    @SuppressLint("MissingPermission")
    private fun reconnect() {
        closeSessions()
        val serverPort = port ?: return
        val manager = manager?.takeIf { it.isAvailable }
        if (manager == null) {
            reportStatus("unavailable")
            return
        }
        reportStatus("waiting")
        val epoch = generation
        try {
            manager.attach(object : AttachCallback() {
                override fun onAttached(session: WifiAwareSession) {
                    if (generation != epoch) {
                        session.close()
                        return
                    }
                    aware = session
                    try {
                        publish(session, serverPort, epoch)
                        subscribe(session, epoch)
                    } catch (e: SecurityException) {
                        Log.w(TAG, "Wi-Fi Aware access was revoked", e)
                        closeSessions()
                        reportStatus("unavailable")
                    }
                }

                override fun onAttachFailed() = retry(epoch)
            }, handler)
        } catch (e: SecurityException) {
            Log.w(TAG, "Wi-Fi Aware access was revoked", e)
            reportStatus("unavailable")
        }
    }

    private fun retry(epoch: Int) {
        if (generation != epoch || retryEpoch == epoch) return
        retryEpoch = epoch
        reportStatus("unavailable")
        handler.postDelayed({ if (generation == epoch) reconnect() }, 5000)
    }

    private fun reportStatus(status: String) {
        if (port == null || lastStatus == status) return
        lastStatus = status
        channel.invokeMethod("status", status)
    }

    private fun reportReady() {
        if (publisher != null && subscriber != null && retryEpoch != generation) reportStatus("ready")
    }

    @SuppressLint("MissingPermission")
    private fun publish(aware: WifiAwareSession, serverPort: Int, epoch: Int) {
        // This credential coordinates the NDP. HTTPS provides LocalSend's peer identity.
        val key = ByteArray(16).also(SecureRandom()::nextBytes).joinToString("") { "%02x".format(it) }
        val config = PublishConfig.Builder().setServiceName(SERVICE).setServiceSpecificInfo(key.toByteArray()).build()
        aware.publish(config, object : DiscoverySessionCallback() {
            override fun onPublishStarted(session: PublishDiscoverySession) {
                if (generation == epoch) {
                    publisher = session
                    reportReady()
                } else {
                    session.close()
                }
            }

            override fun onSessionConfigFailed() = retry(epoch)
            override fun onSessionTerminated() = retry(epoch)

            override fun onMessageReceived(peer: PeerHandle, message: ByteArray) {
                if (generation != epoch) return
                val requestId = decodeMessage(message, CONNECT) ?: return
                val session = publisher ?: return
                if (peer !in incoming) {
                    if (incoming.size >= MAX_PATHS_PER_ROLE) return
                    if (!requestPath(incoming, session, peer, key, serverPort)) return
                }
                session.sendMessage(peer, nextMessage++, encodeMessage(READY, requestId))
            }
        }, handler)
    }

    @SuppressLint("MissingPermission")
    private fun subscribe(aware: WifiAwareSession, epoch: Int) {
        val config = SubscribeConfig.Builder()
            .setServiceName(SERVICE)
            .setSubscribeType(SubscribeConfig.SUBSCRIBE_TYPE_ACTIVE)
            .build()
        aware.subscribe(config, object : DiscoverySessionCallback() {
            override fun onSubscribeStarted(session: SubscribeDiscoverySession) {
                if (generation == epoch) {
                    subscriber = session
                    reportReady()
                } else {
                    session.close()
                }
            }

            override fun onSessionConfigFailed() = retry(epoch)
            override fun onSessionTerminated() = retry(epoch)

            override fun onServiceDiscovered(peer: PeerHandle, info: ByteArray, matchFilter: List<ByteArray>) {
                if (generation != epoch || info.size != 32) return
                val key = info.toString(Charsets.US_ASCII)
                if (!serviceKeyPattern.matches(key)) return
                rememberPeer(peer, key)
                fillPathSlots()
            }

            override fun onServiceLost(peer: PeerHandle, reason: Int) {
                if (generation != epoch) return
                advertisedKeys.remove(peer)
                pending.remove(peer)
                // A live data path can outlast discovery. onLost owns its lifetime.
                if (outgoing[peer]?.proxy == null) outgoing.remove(peer)?.close()
                fillPathSlots()
            }

            override fun onMessageReceived(peer: PeerHandle, message: ByteArray) {
                if (generation != epoch) return
                val requestId = decodeMessage(message, READY) ?: return
                if (pending[peer] != requestId) return
                pending.remove(peer)
                val key = advertisedKeys[peer] ?: return
                val session = subscriber ?: return
                if (!requestPath(outgoing, session, peer, key, null)) {
                    retryPeer(peer, epoch)
                }
            }
        }, handler)
    }

    private fun rememberPeer(peer: PeerHandle, key: String) {
        val previous = advertisedKeys[peer]
        if (previous == null && advertisedKeys.size >= MAX_DISCOVERED_PEERS) {
            // API 29 and 30 never report service loss. Old candidates must
            // not block discovery of new peers on those versions.
            val evicted = advertisedKeys.keys.firstOrNull { it !in outgoing && it !in pending } ?: return
            advertisedKeys.remove(evicted)
        } else if (previous != null && previous != key) {
            pending.remove(peer)
            outgoing.remove(peer)?.close()
            publishEndpoints()
        }
        advertisedKeys[peer] = key
    }

    private fun fillPathSlots() = advertisedKeys.keys.forEach(::connect)

    private fun connect(peer: PeerHandle) {
        val session = subscriber ?: return
        if (peer in outgoing || peer in pending || peer !in advertisedKeys ||
            outgoing.size + pending.size >= MAX_PATHS_PER_ROLE) return
        val messageId = nextMessage++
        pending[peer] = messageId
        val epoch = generation
        session.sendMessage(peer, messageId, encodeMessage(CONNECT, messageId))
        handler.postDelayed({
            if (generation == epoch && pending[peer] == messageId) {
                pending.remove(peer)
                retryPeer(peer, epoch)
            }
        }, 5000)
    }

    private fun retryPeer(peer: PeerHandle, epoch: Int) {
        advertisedKeys.remove(peer)?.let { advertisedKeys[peer] = it }
        handler.postDelayed({ if (generation == epoch) fillPathSlots() }, 1000)
    }

    @SuppressLint("MissingPermission")
    private fun requestPath(
        paths: MutableMap<PeerHandle, Path>, session: DiscoverySession, peer: PeerHandle, key: String, serverPort: Int?,
    ): Boolean {
        val specifier = WifiAwareNetworkSpecifier.Builder(session, peer).setPskPassphrase(key)
        if (serverPort != null) specifier.setPort(serverPort).setTransportProtocol(6)
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI_AWARE)
            .setNetworkSpecifier(specifier.build())
            .build()

        val path = Path(paths, peer, subscriberPath = serverPort == null)
        paths[peer] = path
        return try {
            connectivity.requestNetwork(request, path, handler, 10000)
            true
        } catch (e: RuntimeException) {
            paths.remove(peer)
            Log.w(TAG, "Could not request Wi-Fi Aware network", e)
            false
        }
    }

    private inner class Path(
        private val paths: MutableMap<PeerHandle, Path>,
        private val peer: PeerHandle,
        private val subscriberPath: Boolean,
    ) : ConnectivityManager.NetworkCallback() {
        var proxy: WifiAwareProxy? = null
            private set

        override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
            if (!subscriberPath || paths[peer] !== this || proxy != null) return
            val info = capabilities.transportInfo as? WifiAwareNetworkInfo ?: return
            val address = info.peerIpv6Addr ?: return
            if (info.port !in 1..65535 || info.transportProtocol != 6) return
            try {
                proxy = WifiAwareProxy(network, InetSocketAddress(address, info.port), socketSlots)
                publishEndpoints()
            } catch (e: java.io.IOException) {
                Log.w(TAG, "Could not bind Wi-Fi Aware proxy", e)
                lost()
            }
        }

        override fun onUnavailable() = lost()
        override fun onLost(network: Network) = lost()

        private fun lost() {
            if (paths[peer] !== this) return
            paths.remove(peer)
            close()
            if (subscriberPath) {
                publishEndpoints()
                retryPeer(peer, generation)
            }
        }

        fun close() {
            proxy?.close()
            runCatching { connectivity.unregisterNetworkCallback(this) }
        }
    }

    private fun encodeMessage(kind: Byte, requestId: Int): ByteArray =
        ByteBuffer.allocate(1 + Int.SIZE_BYTES).put(kind).putInt(requestId).array()

    private fun decodeMessage(message: ByteArray, kind: Byte): Int? {
        if (message.size != 1 + Int.SIZE_BYTES || message[0] != kind) return null
        return ByteBuffer.wrap(message, 1, Int.SIZE_BYTES).int
    }

    private fun publishEndpoints() {
        channel.invokeMethod("endpoints", outgoing.values.mapNotNull { it.proxy?.port })
    }
}

/** Binds outgoing sockets to their Aware network without changing the process's default route. */
private class WifiAwareProxy(
    private val network: Network,
    private val remote: InetSocketAddress,
    private val slots: Semaphore,
) {
    private val listener = ServerSocket().apply { bind(InetSocketAddress(InetAddress.getByName("127.0.0.1"), 0)) }
    private val executor = Executors.newCachedThreadPool()
    private val sockets = mutableSetOf<Socket>()
    private var closed = false
    val port: Int get() = listener.localPort

    init {
        executor.execute {
            try {
                while (!listener.isClosed) {
                    val local = listener.accept()
                    accept(local)
                }
            } catch (_: java.io.IOException) {
                close()
            }
        }
    }

    @Synchronized
    private fun accept(local: Socket) {
        if (closed || !slots.tryAcquire()) {
            closeSocket(local)
            return
        }
        sockets.add(local)
        executor.execute { connect(local) }
    }

    private fun connect(local: Socket) {
        try {
            network.socketFactory.createSocket().use { peer ->
                if (!track(peer)) return
                try {
                    peer.connect(remote, 5000)
                    val request = executor.submit { pipe(local, peer) }
                    pipe(peer, local)
                    request.get()
                } finally {
                    untrack(peer)
                }
            }
        } catch (_: Exception) {
            // Closing the link aborts any pending connection or socket I/O.
        } finally {
            untrack(local)
            closeSocket(local)
            slots.release()
        }
    }

    private fun pipe(source: Socket, destination: Socket) {
        try {
            source.getInputStream().copyTo(destination.getOutputStream(), 64 * 1024)
            destination.shutdownOutput()
        } catch (_: java.io.IOException) {
            closeSocket(source)
            closeSocket(destination)
        }
    }

    @Synchronized
    private fun track(socket: Socket): Boolean = !closed && sockets.add(socket)

    @Synchronized
    private fun untrack(socket: Socket) {
        sockets.remove(socket)
    }

    @Synchronized
    fun close() {
        if (closed) return
        closed = true
        runCatching { listener.close() }
        sockets.forEach(::closeSocket)
        sockets.clear()
        executor.shutdown()
    }

    private fun closeSocket(socket: Socket) {
        runCatching { socket.close() }
    }
}
