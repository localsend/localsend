package org.localsend.localsend_app

import android.os.Handler
import android.os.Looper
import java.io.DataInputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketTimeoutException
import java.util.concurrent.Semaphore
import java.util.concurrent.TimeUnit
import javax.net.SocketFactory
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class WifiAwareProxyTest {
    @Test
    fun backToBackUploadsWaitForDrainingConnections() {
        val loopback = InetAddress.getByName("127.0.0.1")
        val slots = Semaphore(4)
        ServerSocket(0, 4, loopback).use { receiver ->
            receiver.soTimeout = 3000
            val proxy = WifiAwareProxy(
                SocketFactory.getDefault(),
                InetSocketAddress(loopback, receiver.localPort),
                slots,
                4,
                Handler(Looper.getMainLooper()),
            ) { throw AssertionError("Proxy listener failed", it) }
            val sockets = mutableListOf<Socket>()
            fun connect() = Socket(loopback, proxy.port).also { sockets.add(it) }
            fun accept() = receiver.accept().also {
                it.soTimeout = 3000
                sockets.add(it)
            }

            try {
                // Keep a control connection open while each batch uploads in parallel.
                connect()
                accept()
                val previous = List(2) { connect() to accept() }
                for ((sender, peer) in previous) {
                    exchangeFile(sender, peer)
                    sender.close()
                    assertEquals(-1, peer.getInputStream().read())
                }
                // The peer has seen both FINs but has not yet closed its output.
                assertEquals(1, slots.availablePermits())

                val first = connect() to accept()
                val second = connect()
                second.soTimeout = 150
                assertThrows(SocketTimeoutException::class.java) { second.getInputStream().read() }

                previous.forEach { (_, peer) -> peer.close() }
                val next = listOf(first, second to accept())
                next.forEach { (sender, peer) -> exchangeFile(sender, peer) }

                sockets.forEach(Socket::close)
                assertTrue("All four permits should be available again", slots.tryAcquire(4, 3, TimeUnit.SECONDS))
                assertEquals(0, slots.availablePermits())
            } finally {
                proxy.close()
                sockets.forEach(Socket::close)
            }
        }
    }

    private fun exchangeFile(sender: Socket, receiver: Socket) {
        val bytes = ByteArray(16 * 1024) { it.toByte() }
        sender.getOutputStream().write(bytes)
        val received = ByteArray(bytes.size)
        DataInputStream(receiver.getInputStream()).readFully(received)
        assertArrayEquals(bytes, received)
        receiver.getOutputStream().write(1)
        sender.soTimeout = 3000
        assertEquals(1, sender.getInputStream().read())
    }
}
