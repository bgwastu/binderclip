package net.wastu.binderclip

import android.app.ActivityOptions
import android.app.PendingIntent
import android.app.RemoteInput
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import androidx.core.app.NotificationManagerCompat
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import org.json.JSONObject

/**
 * In-process bridge connecting [NotificationSyncService] (system-bound) and [BinderClipService]
 * (transport owner). Notification content is kept strictly in memory and never logged.
 */
internal object NotificationBridge {
    private val lock = Any()
    @Volatile private var listener: NotificationSyncService? = null
    private var sender: ((JSONObject) -> Boolean)? = null
    private val guard = NotificationRequestGuard()
    private val active = LinkedHashMap<String, ExtractedNotification>()
    private val debounceExecutor = Executors.newSingleThreadScheduledExecutor { r ->
        Thread(r, "binderclip-notif").apply { isDaemon = true }
    }
    private val pendingUpserts = HashMap<String, ScheduledFuture<*>>()

    fun isPermissionGranted(context: Context): Boolean =
        runCatching {
            NotificationManagerCompat.getEnabledListenerPackages(context).contains(context.packageName)
        }.getOrDefault(false)

    fun attachTransport(send: (JSONObject) -> Boolean) {
        synchronized(lock) { sender = send }
    }

    fun detachTransport() {
        synchronized(lock) {
            sender = null
            guard.reset()
        }
    }

    fun attachListener(service: NotificationSyncService) {
        synchronized(lock) { listener = service }
        pushStateAndSnapshot(service)
    }

    fun detachListener(service: NotificationSyncService) {
        val emitClear: Boolean
        synchronized(lock) {
            if (listener !== service) return
            listener = null
            active.clear()
            pendingUpserts.values.forEach { it.cancel(false) }
            pendingUpserts.clear()
            guard.reset()
            NotificationExtractor.clearIconCache()
            emitClear = sender != null
        }
        if (emitClear) {
            send(NotificationFrames.clear())
            send(NotificationFrames.state(enabled = DeviceStore(service).notificationSyncEnabled, permissionGranted = false))
        }
    }

    fun onPeerConnected(context: Context) {
        val store = DeviceStore(context)
        val granted = isPermissionGranted(context)
        val enabled = store.notificationSyncEnabled
        send(NotificationFrames.state(enabled = enabled, permissionGranted = granted))
        if (enabled && granted) {
            listener?.let { pushSnapshot(it) }
        }
    }

    fun onSettingChanged(context: Context) {
        val store = DeviceStore(context)
        val granted = isPermissionGranted(context)
        val enabled = store.notificationSyncEnabled
        send(NotificationFrames.state(enabled = enabled, permissionGranted = granted))
        if (enabled && granted) {
            listener?.let { pushSnapshot(it) }
        } else {
            synchronized(lock) {
                active.clear()
                pendingUpserts.values.forEach { it.cancel(false) }
                pendingUpserts.clear()
            }
            send(NotificationFrames.clear())
        }
    }

    fun onNotificationPosted(service: NotificationSyncService, sbn: StatusBarNotification) {
        val store = DeviceStore(service)
        if (!store.notificationSyncEnabled || store.groupKey == null) return
        val key = sbn.key ?: return
        synchronized(lock) {
            pendingUpserts.remove(key)?.cancel(false)
            pendingUpserts[key] = debounceExecutor.schedule({
                handlePostedDebounced(service, key)
            }, 200L, TimeUnit.MILLISECONDS)
        }
    }

    fun onNotificationRemoved(service: NotificationSyncService, sbn: StatusBarNotification) {
        val key = sbn.key ?: return
        val removed: Boolean
        synchronized(lock) {
            pendingUpserts.remove(key)?.cancel(false)
            removed = active.remove(key) != null
        }
        if (removed) send(NotificationFrames.removed(key))
    }

    fun handleIncoming(context: Context, type: String, json: JSONObject) {
        val store = DeviceStore(context)
        if (store.groupKey == null) return
        when (type) {
            "notif_icon_request" -> {
                for (hash in NotificationFrames.parseIconHashes(json)) {
                    val png = NotificationExtractor.getCachedIcon(hash) ?: continue
                    send(NotificationFrames.icon(hash, png))
                }
            }
            "notif_open" -> {
                val requestId = NotificationFrames.validRequestId(json.optString("requestId")) ?: return
                val key = NotificationFrames.validKey(json.optString("key")) ?: return
                when (guard.evaluate(requestId, SystemClock.elapsedRealtime(), rateLimited = true)) {
                    NotificationRequestGuard.Decision.DUPLICATE -> return
                    NotificationRequestGuard.Decision.RATE_LIMITED -> {
                        send(NotificationFrames.result(requestId, key, NotificationActionStatus.FAILED))
                        return
                    }
                    NotificationRequestGuard.Decision.ACCEPTED -> Unit
                }
                val status = executeOpen(context, store, key)
                send(NotificationFrames.result(requestId, key, status))
            }
            "notif_action" -> {
                val requestId = NotificationFrames.validRequestId(json.optString("requestId")) ?: return
                val key = NotificationFrames.validKey(json.optString("key")) ?: return
                val actionId = NotificationFrames.validActionId(json.optString("actionId")) ?: return
                when (guard.evaluate(requestId, SystemClock.elapsedRealtime(), rateLimited = true)) {
                    NotificationRequestGuard.Decision.DUPLICATE -> return
                    NotificationRequestGuard.Decision.RATE_LIMITED -> {
                        send(NotificationFrames.result(requestId, key, NotificationActionStatus.FAILED))
                        return
                    }
                    NotificationRequestGuard.Decision.ACCEPTED -> Unit
                }
                val status = executeAction(context, store, key, actionId, replyText = null)
                send(NotificationFrames.result(requestId, key, status))
            }
            "notif_reply" -> {
                val requestId = NotificationFrames.validRequestId(json.optString("requestId")) ?: return
                val key = NotificationFrames.validKey(json.optString("key")) ?: return
                val actionId = NotificationFrames.validActionId(json.optString("actionId")) ?: return
                val replyText = NotificationFrames.validReplyText(json.optString("text")) ?: run {
                    send(NotificationFrames.result(requestId, key, NotificationActionStatus.FAILED))
                    return
                }
                when (guard.evaluate(requestId, SystemClock.elapsedRealtime(), rateLimited = true)) {
                    NotificationRequestGuard.Decision.DUPLICATE -> return
                    NotificationRequestGuard.Decision.RATE_LIMITED -> {
                        send(NotificationFrames.result(requestId, key, NotificationActionStatus.FAILED))
                        return
                    }
                    NotificationRequestGuard.Decision.ACCEPTED -> Unit
                }
                val status = executeAction(context, store, key, actionId, replyText = replyText)
                send(NotificationFrames.result(requestId, key, status))
            }
            "notif_dismiss" -> {
                val requestId = NotificationFrames.validRequestId(json.optString("requestId")) ?: return
                val key = NotificationFrames.validKey(json.optString("key")) ?: return
                if (!guard.accept(requestId, SystemClock.elapsedRealtime(), rateLimited = false)) return
                val status = executeDismiss(store, key)
                send(NotificationFrames.result(requestId, key, status))
            }
            "notif_dismiss_all" -> {
                val requestId = NotificationFrames.validRequestId(json.optString("requestId")) ?: return
                if (!guard.accept(requestId, SystemClock.elapsedRealtime(), rateLimited = false)) return
                val keys = NotificationFrames.parseDismissAllKeys(json)
                val status = executeDismissAll(store, keys)
                send(NotificationFrames.result(requestId, null, status))
            }
        }
    }

    private fun pushStateAndSnapshot(service: NotificationSyncService) {
        val store = DeviceStore(service)
        val enabled = store.notificationSyncEnabled
        send(NotificationFrames.state(enabled = enabled, permissionGranted = true))
        if (enabled && store.groupKey != null) {
            pushSnapshot(service)
        }
    }

    private fun pushSnapshot(service: NotificationSyncService) {
        val store = DeviceStore(service)
        if (!store.notificationSyncEnabled || store.groupKey == null) return
        val sbns = runCatching { service.activeNotifications.orEmpty().toList() }.getOrDefault(emptyList())
        val childrenByGroup = computeGroupsWithChildren(sbns)
        val muted = store.notificationMutedPackages
        val extracted = sbns.mapNotNull { sbn ->
            NotificationExtractor.extract(
                context = service,
                sbn = sbn,
                hasChildrenInGroup = sbn.groupKey != null && sbn.groupKey in childrenByGroup,
                mutedPackages = muted,
            )
        }.sortedByDescending { it.item.postTime }.take(NotificationLimits.MAX_SNAPSHOT_ITEMS)

        synchronized(lock) {
            active.clear()
            extracted.forEach { active[it.item.key] = it }
        }
        DiagnosticLog.info("Synced notification snapshot (count=${extracted.size})")
        send(NotificationFrames.snapshot(extracted.map { it.item }))
    }

    private fun handlePostedDebounced(service: NotificationSyncService, key: String) {
        val store = DeviceStore(service)
        if (!store.notificationSyncEnabled || store.groupKey == null) return
        val sbns = runCatching { service.activeNotifications.orEmpty().toList() }.getOrDefault(emptyList())
        val target = sbns.firstOrNull { it.key == key }
        if (target == null) {
            synchronized(lock) { active.remove(key) }
            send(NotificationFrames.removed(key))
            return
        }
        val childrenByGroup = computeGroupsWithChildren(sbns)
        val extracted = NotificationExtractor.extract(
            context = service,
            sbn = target,
            hasChildrenInGroup = target.groupKey != null && target.groupKey in childrenByGroup,
            mutedPackages = store.notificationMutedPackages,
        )
        val item = synchronized(lock) {
            pendingUpserts.remove(key)
            if (extracted == null) {
                val existed = active.remove(key) != null
                if (existed) send(NotificationFrames.removed(key))
                return
            }
            active[key] = extracted
            extracted.item
        }
        send(NotificationFrames.upsert(item))
    }

    private fun computeGroupsWithChildren(sbns: List<StatusBarNotification>): Set<String> {
        val groups = HashSet<String>()
        for (sbn in sbns) {
            val isSummary = (sbn.notification.flags and android.app.Notification.FLAG_GROUP_SUMMARY) != 0
            if (!isSummary && sbn.groupKey != null) groups.add(sbn.groupKey)
        }
        return groups
    }

    private fun executeOpen(context: Context, store: DeviceStore, key: String): NotificationActionStatus {
        if (!store.notificationSyncEnabled) return NotificationActionStatus.DENIED
        val intent = synchronized(lock) { active[key]?.contentIntent } ?: return NotificationActionStatus.UNAVAILABLE
        return try {
            intent.send(context, 0, null, null, null, null, balOptionsBundle())
            DiagnosticLog.info("Notification open dispatched")
            NotificationActionStatus.OK
        } catch (_: PendingIntent.CanceledException) {
            NotificationActionStatus.CANCELED
        } catch (_: SecurityException) {
            NotificationActionStatus.DENIED
        } catch (_: Exception) {
            NotificationActionStatus.FAILED
        }
    }

    private fun executeAction(
        context: Context,
        store: DeviceStore,
        key: String,
        actionId: String,
        replyText: String?,
    ): NotificationActionStatus {
        if (!store.notificationSyncEnabled) return NotificationActionStatus.DENIED
        val cached = synchronized(lock) { active[key]?.actions?.get(actionId) } ?: return NotificationActionStatus.UNAVAILABLE
        return try {
            val fillInIntent: Intent? = if (replyText != null) {
                val remoteInputs = cached.remoteInputs ?: return NotificationActionStatus.UNAVAILABLE
                Intent().apply {
                    addFlags(Intent.FLAG_RECEIVER_FOREGROUND)
                    val results = Bundle().apply {
                        for (input in remoteInputs) putCharSequence(input.resultKey, replyText)
                    }
                    RemoteInput.addResultsToIntent(remoteInputs, this, results)
                    RemoteInput.setResultsSource(this, RemoteInput.SOURCE_FREE_FORM_INPUT)
                }
            } else {
                null
            }
            cached.pendingIntent.send(context, 0, fillInIntent, null, null, null, balOptionsBundle())
            DiagnosticLog.info(if (replyText != null) "Notification reply dispatched" else "Notification action dispatched")
            NotificationActionStatus.OK
        } catch (_: PendingIntent.CanceledException) {
            NotificationActionStatus.CANCELED
        } catch (_: SecurityException) {
            NotificationActionStatus.DENIED
        } catch (_: Exception) {
            NotificationActionStatus.FAILED
        }
    }

    private fun executeDismiss(store: DeviceStore, key: String): NotificationActionStatus {
        if (!store.notificationSyncEnabled) return NotificationActionStatus.DENIED
        val service = synchronized(lock) {
            val entry = active[key] ?: return NotificationActionStatus.UNAVAILABLE
            if (!entry.item.canDismiss) return NotificationActionStatus.DENIED
            listener
        } ?: return NotificationActionStatus.UNAVAILABLE
        return runCatching {
            service.cancelNotification(key)
            NotificationActionStatus.OK
        }.getOrDefault(NotificationActionStatus.FAILED)
    }

    private fun executeDismissAll(store: DeviceStore, requestedKeys: List<String>): NotificationActionStatus {
        if (!store.notificationSyncEnabled) return NotificationActionStatus.DENIED
        val (service, targets) = synchronized(lock) {
            val svc = listener ?: return NotificationActionStatus.UNAVAILABLE
            val allowed = if (requestedKeys.isNotEmpty()) {
                requestedKeys.filter { active[it]?.item?.canDismiss == true }
            } else {
                active.values.filter { it.item.canDismiss }.map { it.item.key }
            }
            svc to allowed
        }
        return runCatching {
            targets.forEach { service.cancelNotification(it) }
            DiagnosticLog.info("Dismissed synced notifications (count=${targets.size})")
            NotificationActionStatus.OK
        }.getOrDefault(NotificationActionStatus.FAILED)
    }

    private fun balOptionsBundle(): Bundle? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) return null
        val options = ActivityOptions.makeBasic()
        if (Build.VERSION.SDK_INT >= 36) {
            options.setPendingIntentBackgroundActivityStartMode(
                ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOW_ALWAYS
            )
        } else {
            @Suppress("DEPRECATION")
            options.setPendingIntentBackgroundActivityStartMode(
                ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED
            )
        }
        return options.toBundle()
    }

    private fun send(payload: JSONObject): Boolean {
        val fn = synchronized(lock) { sender } ?: return false
        return runCatching { fn(payload) }.getOrDefault(false)
    }
}

class NotificationSyncService : NotificationListenerService() {
    override fun onListenerConnected() {
        super.onListenerConnected()
        NotificationBridge.attachListener(this)
    }

    override fun onListenerDisconnected() {
        NotificationBridge.detachListener(this)
        super.onListenerDisconnected()
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        sbn ?: return
        NotificationBridge.onNotificationPosted(this, sbn)
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification?) {
        sbn ?: return
        NotificationBridge.onNotificationRemoved(this, sbn)
    }
}
