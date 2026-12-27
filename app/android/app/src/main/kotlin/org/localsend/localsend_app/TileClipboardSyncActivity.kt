package org.localsend.localsend_app

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.widget.Toast
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Non-exported translucent activity used strictly by ClipboardTileService to gain temporary window
 * focus and read primary clipboard contents before forwarding to the connected peer.
 */
class TileClipboardSyncActivity : Activity() {
    private val dispatched = AtomicBoolean(false)
    private val completed = AtomicBoolean(false)
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        mainHandler.postDelayed({
            if (!dispatched.get() && completed.compareAndSet(false, true)) {
                finish()
            }
        }, 1200)
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (!hasFocus || !dispatched.compareAndSet(false, true)) {
            return
        }

        // Watchdog in case a clipboard image content provider stalls.
        mainHandler.postDelayed({
            if (completed.compareAndSet(false, true)) {
                Toast.makeText(applicationContext, "Timed out reading clipboard", Toast.LENGTH_SHORT).show()
                finish()
            }
        }, 5000)

        MainActivity.readAndForwardPrimaryClipboard(applicationContext) { message ->
            mainHandler.post {
                if (completed.compareAndSet(false, true)) {
                    Toast.makeText(applicationContext, message, Toast.LENGTH_SHORT).show()
                    finish()
                }
            }
        }
    }
}
