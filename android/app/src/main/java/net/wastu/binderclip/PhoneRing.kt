package net.wastu.binderclip

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.media.RingtoneManager
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.core.app.NotificationCompat

/** Main-thread ownership keeps player callbacks, timeout, notification and teardown ordered. */
internal class PhoneRing(
    private val context: Context,
    private val changed: (String?, String?) -> Unit,
) {
    private val requests = RingRequests()
    private val main = Handler(Looper.getMainLooper())
    private val audio = context.getSystemService(AudioManager::class.java)
    private val notifications = context.getSystemService(NotificationManager::class.java)
    private var player: MediaPlayer? = null
    private var focus: AudioFocusRequest? = null
    private val notice = 106
    private val channel = "phone_ring"

    fun start(id: String) {
        if (!controlId.matches(id)) return
        if (!requests.start(id, SystemClock.elapsedRealtime())) {
            if (requests.active != id) {
                requests.stop(id)
                changed(requests.active, "$id,failed")
            }
            return
        }
        main.postDelayed({ stop(id) }, 60_000)
        runCatching {
            check(audio.getStreamVolume(AudioManager.STREAM_ALARM) > 0)
            val attributes = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build()
            val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                .setAudioAttributes(attributes).setOnAudioFocusChangeListener({ change ->
                    if (change < 0) stop(id)
                }, main).build()
            focus = request
            check(audio.requestAudioFocus(request) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED)
            val tone = MediaPlayer()
            player = tone
            // Keep the local cutoff running even if the display is asleep during playback.
            tone.setWakeMode(context, android.os.PowerManager.PARTIAL_WAKE_LOCK)
            tone.setAudioAttributes(attributes)
            tone.setDataSource(context, RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM))
            tone.isLooping = true
            tone.setOnErrorListener { _, _, _ -> stop(id, failed = true); true }
            tone.setOnPreparedListener {
                if (player !== it) return@setOnPreparedListener
                runCatching {
                    it.setVolume(0.25f, 0.25f)
                    it.start()
                    check(it.isPlaying)
                    for (step in 1..3) main.postDelayed({
                        if (player === it) {
                            val level = (step + 1) / 4f
                            it.setVolume(level, level)
                        }
                    }, step * 1000L)
                    changed(id, "$id,ringing")
                }.onFailure { stop(id, failed = true) }
            }
            showStop(id)
            changed(id, null)
            tone.prepareAsync()
        }.onFailure { stop(id, failed = true) }
    }

    fun stop(id: String, failed: Boolean = false, report: Boolean = true) {
        if (!controlId.matches(id)) return
        if (requests.stop(id)) {
            main.removeCallbacksAndMessages(null)
            player?.release()
            player = null
            focus?.let { audio.abandonAudioFocusRequest(it) }
            focus = null
            notifications.cancel(notice)
        }
        val result = when {
            !report -> null
            failed -> "$id,failed"
            else -> "$id,stopped"
        }
        changed(requests.active, result)
    }

    fun clear() {
        requests.active?.let { stop(it, report = false) }
        notifications.cancel(notice)
    }

    private fun showStop(id: String) {
        notifications.createNotificationChannel(NotificationChannel(channel, context.getString(R.string.phone_ringing),
            NotificationManager.IMPORTANCE_HIGH).apply { setSound(null, null) })
        if (!notifications.areNotificationsEnabled()) return
        val intent = Intent(context, BinderClipService::class.java)
            .setAction(BinderClipService.ACTION_STOP_RING).setIdentifier(id)
        val stop = PendingIntent.getService(context, notice, intent, PendingIntent.FLAG_IMMUTABLE)
        notifications.notify(notice, NotificationCompat.Builder(context, channel)
            .setSmallIcon(R.drawable.ic_binder_clip).setContentTitle(context.getString(R.string.phone_ringing))
            .setOngoing(true).setSilent(true).setCategory(NotificationCompat.CATEGORY_ALARM)
            .addAction(0, context.getString(R.string.stop_ring), stop).build())
    }
}
