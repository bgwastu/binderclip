package net.wastu.binderclip

import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.os.Handler
import android.os.Looper
import androidx.core.app.NotificationCompat

/** Stay silent for quick shares. Show no file names, paths or progress history. */
internal class FileNotice(private val context: Context) {
    private val handler = Handler(Looper.getMainLooper())
    private val manager = context.getSystemService(NotificationManager::class.java)
    private val channel = "file_progress"
    private val notice = 108
    private var scheduled = false
    private var shown = false
    private var closed = false
    private val refresh = object : Runnable {
        override fun run() {
            scheduled = false
            val event = FileTransferStore.progress.value ?: return
            if (closed || !event.isBusy || !manager.areNotificationsEnabled()) return
            if (!shown) {
                manager.createNotificationChannel(NotificationChannel(channel, context.getString(R.string.file_progress_channel),
                    NotificationManager.IMPORTANCE_LOW).apply {
                    setSound(null, null)
                    setShowBadge(false)
                    enableVibration(false)
                })
            }
            val notification = NotificationCompat.Builder(context, channel)
                .setSmallIcon(R.drawable.ic_binder_clip)
                .setSilent(true).setOnlyAlertOnce(true).setShowWhen(false)
                .setTimeoutAfter(65000).setOngoing(true)
                .setContentTitle(event.message(context))
                .setProgress(100, event.percent, event.percent == 0)
                .build()
            runCatching { manager.notify(notice, notification) }.onSuccess { shown = true }
        }
    }

    fun update(event: TransferProgress?) {
        handler.post {
            if (closed) return@post
            FileTransferStore.progress.value = event
            if (event?.isBusy != true) {
                handler.removeCallbacks(refresh)
                scheduled = false
                if (shown) manager.cancel(notice)
                shown = false
            } else if (!scheduled) {
                scheduled = true
                handler.postDelayed(refresh, if (shown) 750L else 4000L)
            }
        }
    }

    fun close() {
        closed = true
        handler.removeCallbacksAndMessages(null)
        manager.cancel(notice)
        FileTransferStore.progress.value = null
    }
}
