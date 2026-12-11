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
import android.net.LinkProperties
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
import android.os.SystemClock
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.ServerSocket
import java.net.Socket
import java.nio.ByteBuffer
import java.security.SecureRandom
import java.util.concurrent.Executors
import java.util.concurrent.Semaphore
import java.util.concurrent.TimeUnit
import javax.net.SocketFactory

/** Discovers LocalSend peers and keeps their Android Aware networks alive while in use. */
@TargetApi(29)
internal class WifiAwareController(private val activity: Activity, messenger: BinaryMessenger) {
    companion object {
        const val PERMISSION_REQUEST = 5
        private const val SERVICE = "localsend-aware-v2"
        private const val TAG = "LocalSendWifiAware"
        private const val MAX_PATHS_PER_ROLE = 8
        private const val MAX_CONNECTIONS_PER_PATH = 4
        private const val MAX_DISCOVERED_PEERS = 32
        private const val CONNECT: Byte = 1
        private const val READY: Byte = 2
        private const val TCP = 6
        private const val NETWORK_REQUEST_TIMEOUT_MS = 10_000
        private const val PROXY_SETUP_TIMEOUT_MS = 15_000L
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
    private val initiatedPaths = mutableMapOf<PeerHandle, Path>()
    private val acceptedPaths = mutableMapOf<PeerHandle, Path>()
    private val advertisedKeys = linkedMapOf<PeerHandle, String>()
    private val pending = mutableMapOf<PeerHandle, Int>()
    private var nextMessage = 0
    // Each initiated or accepted path gets its own share of the total.
    private val socketSlots = Semaphore(2 * MAX_PATHS_PER_ROLE * MAX_CONNECTIONS_PER_PATH)
    // Registrations carry the interface name captured at accept, even if
    // Android has since reused its index for another interface.
    private val awareInterfaces = mutableSetOf<String>()

    private val availability = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) = reconnect()
    }

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "supported" -> result.success(isSupported)
                "shouldSkipScopedRegistration" -> result.success(
                    shouldSkipScopedRegistration(call.argument<String>("interface"), call.argument<Int>("scope")),
                )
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
    private fun shouldSkipScopedRegistration(name: String?, scope: Int?): Boolean {
        if (name == null || scope == null || scope <= 0) return true
        if (name in awareInterfaces) return true
        // A reused scope cannot route back to the original sender.
        if (runCatching { NetworkInterface.getByIndex(scope)?.name }.getOrNull() != name) return true
        if (!isSupported) return false
        val awareNetwork = connectivity.allNetworks.any { network ->
            connectivity.getNetworkCapabilities(network)?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI_AWARE) == true &&
                connectivity.getLinkProperties(network)?.interfaceName == name
        }
        if (awareNetwork) awareInterfaces.add(name)
        return awareNetwork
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
        (initiatedPaths.values + acceptedPaths.values).forEach(Path::close)
        initiatedPaths.clear()
        acceptedPaths.clear()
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
                        val key = ByteArray(16).also(SecureRandom()::nextBytes)
                            .joinToString("") { "%02x".format(it) }
                        publish(session, serverPort, key, epoch)
                        subscribe(session, key, epoch)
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
    private fun publish(aware: WifiAwareSession, serverPort: Int, key: String, epoch: Int) {
        // The advertised passphrase coordinates the link. HTTPS authenticates peers.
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
                if (message.size != 1 + Int.SIZE_BYTES + Short.SIZE_BYTES || message[0] != CONNECT) return
                val request = ByteBuffer.wrap(message, 1, message.size - 1)
                val requestId = request.int
                val peerPort = request.short.toUShort().toInt()
                if (peerPort == 0) return
                val session = publisher ?: return
                if (peer !in acceptedPaths) {
                    if (acceptedPaths.size >= MAX_PATHS_PER_ROLE) return
                    if (!requestPath(acceptedPaths, session, peer, key, serverPort, peerPort)) return
                }
                val response = ByteBuffer.allocate(1 + Int.SIZE_BYTES).put(READY).putInt(requestId).array()
                session.sendMessage(peer, nextMessage++, response)
            }
        }, handler)
    }

    @SuppressLint("MissingPermission")
    private fun subscribe(aware: WifiAwareSession, localKey: String, epoch: Int) {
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
                // Only one peer initiates the path. TCP can run in both directions on it.
                if (!serviceKeyPattern.matches(key) || localKey >= key) return
                rememberPeer(peer, key)
                fillPathSlots()
            }

            override fun onServiceLost(peer: PeerHandle, reason: Int) {
                if (generation != epoch) return
                advertisedKeys.remove(peer)
                pending.remove(peer)
                // A live data path can outlast discovery. onLost owns its lifetime.
                if (initiatedPaths[peer]?.proxy == null) initiatedPaths.remove(peer)?.close()
                fillPathSlots()
            }

            override fun onMessageReceived(peer: PeerHandle, message: ByteArray) {
                if (generation != epoch) return
                if (message.size != 1 + Int.SIZE_BYTES || message[0] != READY) return
                val requestId = ByteBuffer.wrap(message, 1, Int.SIZE_BYTES).int
                if (pending[peer] != requestId) return
                pending.remove(peer)
                val key = advertisedKeys[peer] ?: return
                val session = subscriber ?: return
                if (!requestPath(initiatedPaths, session, peer, key)) {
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
            val evicted = advertisedKeys.keys.firstOrNull { it !in initiatedPaths && it !in pending } ?: return
            advertisedKeys.remove(evicted)
        } else if (previous != null && previous != key) {
            pending.remove(peer)
            initiatedPaths.remove(peer)?.close()
            publishEndpoints()
        }
        advertisedKeys[peer] = key
    }

    private fun fillPathSlots() = advertisedKeys.keys.forEach(::connect)

    private fun connect(peer: PeerHandle) {
        val session = subscriber ?: return
        val serverPort = port ?: return
        if (peer in initiatedPaths || peer in pending || peer !in advertisedKeys ||
            initiatedPaths.size + pending.size >= MAX_PATHS_PER_ROLE) return
        val messageId = nextMessage++
        pending[peer] = messageId
        val epoch = generation
        val request = ByteBuffer.allocate(1 + Int.SIZE_BYTES + Short.SIZE_BYTES)
            .put(CONNECT).putInt(messageId).putShort(serverPort.toShort()).array()
        session.sendMessage(peer, messageId, request)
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
        paths: MutableMap<PeerHandle, Path>, session: DiscoverySession, peer: PeerHandle, key: String,
        serverPort: Int? = null, peerPort: Int? = null,
    ): Boolean {
        val specifier = WifiAwareNetworkSpecifier.Builder(session, peer).setPskPassphrase(key)
        // Android only lets the publisher advertise its port in the specifier.
        if (serverPort != null) specifier.setPort(serverPort).setTransportProtocol(TCP)
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI_AWARE)
            .setNetworkSpecifier(specifier.build())
            .build()

        val path = Path(paths, peer, peerPort)
        paths[peer] = path
        return try {
            connectivity.requestNetwork(request, path, handler, NETWORK_REQUEST_TIMEOUT_MS)
            path.awaitProxy()
            true
        } catch (e: RuntimeException) {
            paths.remove(peer)
            path.close()
            Log.w(TAG, "Could not request Wi-Fi Aware network", e)
            false
        }
    }

    private inner class Path(
        private val paths: MutableMap<PeerHandle, Path>,
        private val peer: PeerHandle,
        private val initiatorPort: Int?,
    ) : ConnectivityManager.NetworkCallback() {
        var proxy: WifiAwareProxy? = null
            private set

        // requestNetwork stops timing out once the network is available,
        // even if it never supplies the information needed to dial the peer.
        private val proxyDeadline = Runnable { if (proxy == null) lost() }

        fun awaitProxy() {
            handler.postDelayed(proxyDeadline, PROXY_SETUP_TIMEOUT_MS)
        }

        override fun onLinkPropertiesChanged(network: Network, properties: LinkProperties) {
            if (paths[peer] !== this) return
            properties.interfaceName?.let(awareInterfaces::add)
        }

        override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
            if (paths[peer] !== this || proxy != null) return
            val info = capabilities.transportInfo as? WifiAwareNetworkInfo ?: return
            val address = info.peerIpv6Addr ?: return
            val remotePort = initiatorPort ?: info.port.takeIf { it in 1..65535 && info.transportProtocol == TCP } ?: return
            address.scopedInterface?.let { awareInterfaces.add(it.name) }
            try {
                proxy = WifiAwareProxy(
                    network.socketFactory, InetSocketAddress(address, remotePort), socketSlots, MAX_CONNECTIONS_PER_PATH, handler,
                ) { error ->
                    handler.post {
                        if (paths[peer] === this) {
                            Log.w(TAG, "Wi-Fi Aware proxy listener failed", error)
                            lost()
                        }
                    }
                }
                handler.removeCallbacks(proxyDeadline)
                publishEndpoints()
            } catch (e: IOException) {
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
            publishEndpoints()
            // The initiator retries when its request fails or its network is lost.
            if (initiatorPort == null) retryPeer(peer, generation)
        }

        fun close() {
            handler.removeCallbacks(proxyDeadline)
            proxy?.close()
            runCatching { connectivity.unregisterNetworkCallback(this) }
        }
    }

    private fun publishEndpoints() {
        channel.invokeMethod("endpoints", (initiatedPaths.values + acceptedPaths.values).mapNotNull { it.proxy?.port })
    }
}

/** Binds outgoing sockets to their Aware network without changing the process's default route. */
internal class WifiAwareProxy(
    private val socketFactory: SocketFactory,
    private val remote: InetSocketAddress,
    private val slots: Semaphore,
    maxConnections: Int,
    private val handler: Handler,
    private val onListenerFailure: (IOException) -> Unit,
) {
    private val listener = ServerSocket(0, 0, InetAddress.getByName("127.0.0.1"))
    private val executor = Executors.newCachedThreadPool()
    private val pathSlots = Semaphore(maxConnections)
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
            } catch (error: IOException) {
                listenerFailed(error)
            }
        }
    }

    @Synchronized
    private fun listenerFailed(error: IOException) {
        if (closed) return
        close()
        onListenerFailure(error)
    }

    private fun accept(local: Socket) {
        if (!track(local)) {
            closeSocket(local)
            return
        }
        val started = try {
            startConnection(local)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            false
        }
        if (!started) {
            untrack(local)
            closeSocket(local)
        }
    }

    private fun startConnection(local: Socket): Boolean {
        // Queue at most one accepted socket per path while earlier connections drain.
        // The listener waits without holding the lock or a shared permit.
        if (!pathSlots.tryAcquire(1, TimeUnit.SECONDS)) return false
        synchronized(this) {
            if (!closed && slots.tryAcquire()) {
                executor.execute { connect(local) }
                return true
            }
        }
        pathSlots.release()
        return false
    }

    private fun connect(local: Socket) {
        try {
            socketFactory.createSocket().use { peer ->
                if (!track(peer)) return
                try {
                    peer.connect(remote, 5000)
                    val bridge = TcpBridge(local, peer, handler)
                    try {
                        val request = executor.submit { bridge.copy(local, peer) }
                        bridge.copy(peer, local)
                        request.get()
                    } finally {
                        bridge.close()
                    }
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
            pathSlots.release()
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

/** Forwards TCP half-closes and releases sockets that stop making progress. */
private class TcpBridge(
    private val local: Socket,
    private val peer: Socket,
    private val handler: Handler,
) {
    companion object {
        private const val INITIAL_IDLE_TIMEOUT_MS = 15_000L
        private const val OPEN_IDLE_TIMEOUT_MS = 900_000L
        private const val DRAIN_IDLE_TIMEOUT_MS = 120_000L
    }

    private val openedAt = SystemClock.uptimeMillis()
    @Volatile private var lastProgress = -1L
    private var drainStartedAt = -1L
    private var closed = false
    private val checkIdle = Runnable { checkProgress() }

    init {
        handler.postDelayed(checkIdle, INITIAL_IDLE_TIMEOUT_MS)
    }

    fun copy(source: Socket, destination: Socket) {
        try {
            val input = source.getInputStream()
            val output = destination.getOutputStream()
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val size = input.read(buffer)
                if (size == -1) break
                output.write(buffer, 0, size)
                lastProgress = SystemClock.uptimeMillis()
            }
            destination.shutdownOutput()
            beginDrain()
        } catch (_: IOException) {
            close()
        }
    }

    @Synchronized
    private fun beginDrain() {
        if (closed || drainStartedAt >= 0) return
        drainStartedAt = SystemClock.uptimeMillis()
        handler.removeCallbacks(checkIdle)
        handler.postDelayed(checkIdle, DRAIN_IDLE_TIMEOUT_MS)
    }

    @Synchronized
    private fun checkProgress() {
        if (closed) return
        val progress = lastProgress
        val deadline = when {
            drainStartedAt >= 0 -> maxOf(drainStartedAt, progress) + DRAIN_IDLE_TIMEOUT_MS
            // Once traffic has flowed, allow time for recipient approval.
            progress >= 0 -> progress + OPEN_IDLE_TIMEOUT_MS
            else -> openedAt + INITIAL_IDLE_TIMEOUT_MS
        }
        val remaining = deadline - SystemClock.uptimeMillis()
        if (remaining <= 0) {
            close()
        } else {
            handler.removeCallbacks(checkIdle)
            handler.postDelayed(checkIdle, remaining)
        }
    }

    @Synchronized
    fun close() {
        if (closed) return
        closed = true
        handler.removeCallbacks(checkIdle)
        runCatching { local.close() }
        runCatching { peer.close() }
    }
}
