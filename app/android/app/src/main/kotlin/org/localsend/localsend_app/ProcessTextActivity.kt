package org.localsend.localsend_app

import android.app.Activity
import android.content.Intent
import android.os.Bundle

/**
 * Trampoline activity for Android's text selection menu (ACTION_PROCESS_TEXT).
 * Converts the selected text into a plain-text ACTION_SEND intent so it reuses
 * MainActivity's existing share_handler pipeline without modifying the source text.
 */
class ProcessTextActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val incomingIntent = intent
        val text = if (incomingIntent?.action == Intent.ACTION_PROCESS_TEXT) {
            incomingIntent.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)?.toString()
        } else {
            null
        }

        if (!text.isNullOrBlank()) {
            val sendIntent = Intent(this, MainActivity::class.java).apply {
                action = Intent.ACTION_SEND
                type = "text/plain"
                putExtra(Intent.EXTRA_TEXT, text)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(sendIntent)
        }

        // Always return RESULT_CANCELED so editable text fields are never overwritten.
        setResult(RESULT_CANCELED)
        finish()
    }
}
