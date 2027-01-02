package net.wastu.binderclip

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import androidx.core.app.NotificationCompat
import net.wastu.binderclip.shizuku.ShizukuAccess
import net.wastu.binderclip.shizuku.ShizukuStatus

/** Builds and posts BinderClip's own service channels and actionable notifications. */
internal class ServiceNotifications(private val context: Context) {
    private var lastBtEnablePromptMs = 0L

    private val manager: NotificationManager
        get() = context.getSystemService(NotificationManager::class.java)

    fun createChannels() {
        val syncChannel = NotificationChannel(CHANNEL, context.getString(R.string.channel_clipboard_sync), NotificationManager.IMPORTANCE_LOW).apply {
            description = context.getString(R.string.channel_clipboard_sync_desc)
            setShowBadge(false)
        }
        manager.createNotificationChannel(syncChannel)

        // The user can hide the ongoing service without silencing actionable alerts.
        val alerts = NotificationChannel(ALERT_CHANNEL, context.getString(R.string.channel_attention), NotificationManager.IMPORTANCE_LOW).apply {
            setShowBadge(false)
        }
        manager.createNotificationChannel(alerts)

        val urlChannel = NotificationChannel(URL_CHANNEL, context.getString(R.string.channel_browser_links), NotificationManager.IMPORTANCE_DEFAULT).apply {
            description = context.getString(R.string.channel_browser_links_desc)
        }
        manager.createNotificationChannel(urlChannel)
        manager.deleteNotificationChannel("binderclip_files")
    }

    fun ongoingNotification(): Notification {
        val pending = PendingIntent.getActivity(
            context, 0,
            Intent(context, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        return NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_binder_clip)
            .setContentIntent(pending)
            .setOngoing(true)
            .setContentTitle(AppProfile.current.displayName)
            .setSilent(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .build()
    }

    fun notifyOpenUrl(url: String) {
        val viewIntent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
            addCategory(Intent.CATEGORY_BROWSABLE)
            flags = Intent.FLAG_ACTIVITY_NEW_TASK
        }
        val openPending = PendingIntent.getActivity(
            context,
            url.hashCode(),
            viewIntent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val notif = NotificationCompat.Builder(context, URL_CHANNEL)
            .setSmallIcon(R.drawable.ic_binder_clip)
            .setContentTitle(context.getString(R.string.notif_open_link))
            .setContentText(url)
            .setStyle(NotificationCompat.BigTextStyle().bigText(url))
            .setContentIntent(openPending)
            .setAutoCancel(true)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            // The URL is clipboard content: keep it off the lock screen.
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setPublicVersion(
                NotificationCompat.Builder(context, URL_CHANNEL)
                    .setSmallIcon(R.drawable.ic_binder_clip)
                    .setContentTitle(context.getString(R.string.notif_open_link))
                    .build(),
            )
            .build()
        manager.notify(URL_NOTIFICATION_ID, notif)
    }

    fun notifyShizukuPaused() {
        val target = ShizukuAccess.launchIntent(context)?.takeIf { ShizukuAccess.status.value == ShizukuStatus.NotRunning }
            ?: Intent(context, MainActivity::class.java)
        val open = PendingIntent.getActivity(
            context, CAPTURE_PAUSED_NOTIFICATION_ID, target,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val notification = NotificationCompat.Builder(context, ALERT_CHANNEL)
            .setSmallIcon(R.drawable.ic_binder_clip)
            .setContentTitle(context.getString(R.string.capture_paused_title))
            .setContentText(context.getString(R.string.capture_paused_desc))
            .setContentIntent(open)
            .setAutoCancel(true)
            .build()
        manager.notify(CAPTURE_PAUSED_NOTIFICATION_ID, notification)
    }

    fun cancelShizukuPaused() {
        manager.cancel(CAPTURE_PAUSED_NOTIFICATION_ID)
    }

    fun promptBtEnable() {
        val now = System.currentTimeMillis()
        if (now - lastBtEnablePromptMs < 10 * 60_000L) return
        lastBtEnablePromptMs = now
        val intent = Intent(Settings.ACTION_BLUETOOTH_SETTINGS)
        val pending = PendingIntent.getActivity(
            context, 104, intent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val notif = NotificationCompat.Builder(context, ALERT_CHANNEL)
            .setSmallIcon(R.drawable.ic_binder_clip)
            .setContentTitle(context.getString(R.string.notif_bluetooth_fallback_title))
            .setContentText(context.getString(R.string.notif_bluetooth_fallback_desc))
            .setContentIntent(pending)
            .setAutoCancel(true)
            .build()
        manager.notify(BT_ENABLE_NOTIFICATION_ID, notif)
    }

    companion object {
        const val CHANNEL = "binderclip_sync"
        const val ALERT_CHANNEL = "binderclip_attention"
        const val URL_CHANNEL = "binderclip_urls"
        const val NOTIFICATION_ID = 101
        const val URL_NOTIFICATION_ID = 103
        const val CAPTURE_PAUSED_NOTIFICATION_ID = 104
        const val BT_ENABLE_NOTIFICATION_ID = 105
    }
}
