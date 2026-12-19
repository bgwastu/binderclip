package net.wastu.binderclip

import android.content.Intent
import android.os.Bundle
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.core.content.ContextCompat

class ShareReceiverActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val store = DeviceStore(applicationContext)
        val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
            ?: intent.clipData?.takeIf { it.itemCount == 1 }?.getItemAt(0)?.text?.toString()
        val result = when {
            store.peer == null || store.groupKey == null -> R.string.tile_not_paired
            intent.action != Intent.ACTION_SEND || intent.type?.startsWith("text/") != true ||
                intent.hasExtra(Intent.EXTRA_STREAM) || text.isNullOrBlank() -> R.string.share_error_unsupported
            !store.enqueueShare(text) -> R.string.share_error_queue_full
            else -> {
                ContextCompat.startForegroundService(this, Intent(this, BinderClipService::class.java)
                    .setAction(BinderClipService.ACTION_SEND_SHARED))
                R.string.share_queued
            }
        }
        Toast.makeText(this, result, Toast.LENGTH_SHORT).show()
        finish()
    }
}
