package org.localsend.localsend_app

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.widget.Toast

/**
 * Exported ACTION_PROCESS_TEXT trampoline that forwards explicitly selected text to the connected
 * LocalSend peer. External callers without EXTRA_PROCESS_TEXT finish immediately without reading
 * the system clipboard.
 */
class ClipboardQuickSendActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val processText = if (intent?.action == Intent.ACTION_PROCESS_TEXT) {
            intent?.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)?.toString()?.trim()
        } else {
            null
        }

        if (processText.isNullOrEmpty()) {
            finish()
            return
        }

        val message = MainActivity.forwardQuickClipboardText(processText)
        Toast.makeText(applicationContext, message, Toast.LENGTH_SHORT).show()
        finish()
    }
}
