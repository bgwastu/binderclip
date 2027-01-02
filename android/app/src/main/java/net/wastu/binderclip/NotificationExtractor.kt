package net.wastu.binderclip

import android.app.Notification
import android.app.PendingIntent
import android.app.RemoteInput
import android.content.Context
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Drawable
import android.os.Build
import android.service.notification.StatusBarNotification
import android.util.Base64
import androidx.core.app.NotificationCompat
import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import java.util.UUID

internal data class CachedNotificationAction(
    val id: String,
    val postTime: Long,
    val pendingIntent: PendingIntent,
    val remoteInputs: Array<RemoteInput>?,
)

internal data class ExtractedNotification(
    val item: SyncedNotification,
    val contentIntent: PendingIntent?,
    val actions: Map<String, CachedNotificationAction>,
)

internal object NotificationExtractor {
    private const val MAX_ICON_CACHE = 64
    private val iconOrder = ArrayDeque<String>()
    private val iconCache = HashMap<String, String>() // hash -> base64 PNG
    private val packageHashCache = HashMap<String, String>() // packageName -> hash

    @Synchronized
    fun getCachedIcon(hash: String): String? = iconCache[hash]

    @Synchronized
    fun clearIconCache() {
        iconOrder.clear()
        iconCache.clear()
        packageHashCache.clear()
    }

    fun extract(
        context: Context,
        sbn: StatusBarNotification,
        hasChildrenInGroup: Boolean,
        mutedPackages: Set<String>,
    ): ExtractedNotification? {
        val notification = sbn.notification ?: return null
        val extras = notification.extras ?: return null
        val pkg = sbn.packageName ?: return null

        val messagingStyle = runCatching {
            NotificationCompat.MessagingStyle.extractMessagingStyleFromNotification(notification)
        }.getOrNull()

        val messages = messagingStyle?.messages.orEmpty()
            .takeLast(NotificationLimits.MAX_MESSAGES)
            .mapNotNull { msg ->
                val text = msg.text?.toString()?.trim().orEmpty()
                if (text.isEmpty()) null
                else SyncedMessage(
                    sender = msg.person?.name?.toString()?.trim().orEmpty(),
                    text = text,
                    time = msg.timestamp,
                )
            }

        val conversationTitle = messagingStyle?.conversationTitle?.toString()?.trim().orEmpty()
        val rawTitle = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString()?.trim().orEmpty()
        val title = conversationTitle.ifEmpty { rawTitle }
        val text = extras.getCharSequence(Notification.EXTRA_TEXT)?.toString()?.trim().orEmpty()
        val subText = extras.getCharSequence(Notification.EXTRA_SUB_TEXT)?.toString()?.trim().orEmpty()
        val bigTextRaw = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString()?.trim().orEmpty()
        val inboxLines = extras.getCharSequenceArray(Notification.EXTRA_TEXT_LINES)
            ?.mapNotNull { it?.toString()?.trim()?.takeIf { s -> s.isNotEmpty() } }
            ?.take(NotificationLimits.MAX_MESSAGES)
            .orEmpty()
        val bigText = when {
            bigTextRaw.isNotEmpty() -> bigTextRaw
            inboxLines.isNotEmpty() -> inboxLines.joinToString("\n")
            else -> ""
        }

        val bodyPreview = text.ifEmpty { messages.lastOrNull()?.text.orEmpty() }
            .ifEmpty { inboxLines.firstOrNull().orEmpty() }

        if (!NotificationFilter.shouldMirror(
                ownPackage = context.packageName,
                packageName = pkg,
                flags = notification.flags,
                category = notification.category,
                hasChildrenInGroup = hasChildrenInGroup,
                title = title,
                text = bodyPreview,
                messageCount = messages.size,
                mutedPackages = mutedPackages,
            )
        ) {
            return null
        }

        val pm = context.packageManager
        val appInfo = resolveApplicationInfo(pm, pkg, extras)
        val appName = runCatching {
            appInfo?.let { pm.getApplicationLabel(it).toString().trim() }?.takeIf { it.isNotEmpty() }
        }.getOrNull() ?: pkg

        val iconHash = resolveIconHash(context, pm, pkg, appInfo, notification)

        val actionMap = LinkedHashMap<String, CachedNotificationAction>()
        val syncedActions = ArrayList<SyncedAction>()
        notification.actions?.take(NotificationLimits.MAX_ACTIONS)?.forEach { action ->
            val intent = action.actionIntent ?: return@forEach
            val actionTitle = action.title.toString().trim()
            if (actionTitle.isEmpty()) return@forEach
            val remoteInputs = action.remoteInputs
            val hasRemoteInput = !remoteInputs.isNullOrEmpty()
            val firstInput = remoteInputs?.firstOrNull()
            val actionId = UUID.randomUUID().toString().replace("-", "")
            actionMap[actionId] = CachedNotificationAction(
                id = actionId,
                postTime = sbn.postTime,
                pendingIntent = intent,
                remoteInputs = remoteInputs,
            )
            syncedActions.add(
                SyncedAction(
                    id = actionId,
                    title = actionTitle,
                    isReply = hasRemoteInput,
                    replyPlaceholder = firstInput?.label?.toString()?.trim().orEmpty(),
                    choices = firstInput?.choices?.mapNotNull { it?.toString()?.trim()?.takeIf { s -> s.isNotEmpty() } }.orEmpty(),
                    allowFreeForm = firstInput?.allowFreeFormInput ?: true,
                )
            )
        }

        val item = SyncedNotification(
            key = sbn.key,
            groupKey = sbn.groupKey.orEmpty(),
            packageName = pkg,
            appName = appName,
            iconHash = iconHash,
            postTime = sbn.postTime,
            title = title,
            text = bodyPreview,
            subText = subText,
            bigText = bigText,
            messages = messages,
            category = notification.category.orEmpty(),
            isConversation = messagingStyle != null && messages.isNotEmpty(),
            canDismiss = NotificationFilter.isClearable(notification.flags, sbn.isClearable),
            hasOpenAction = notification.contentIntent != null,
            actions = syncedActions,
        )
        return ExtractedNotification(
            item = item,
            contentIntent = notification.contentIntent,
            actions = actionMap,
        )
    }

    private fun resolveApplicationInfo(
        pm: PackageManager,
        pkg: String,
        extras: android.os.Bundle,
    ): ApplicationInfo? {
        runCatching { pm.getApplicationInfo(pkg, 0) }.getOrNull()?.let { return it }
        return runCatching {
            if (Build.VERSION.SDK_INT >= 33) {
                extras.getParcelable("android.appInfo", ApplicationInfo::class.java)
            } else {
                @Suppress("DEPRECATION")
                extras.getParcelable("android.appInfo") as? ApplicationInfo
            }
        }.getOrNull()
    }

    @Synchronized
    private fun resolveIconHash(
        context: Context,
        pm: PackageManager,
        pkg: String,
        appInfo: ApplicationInfo?,
        notification: Notification,
    ): String {
        packageHashCache[pkg]?.let { cachedHash ->
            if (iconCache.containsKey(cachedHash)) return cachedHash
        }
        val drawable = runCatching { appInfo?.loadIcon(pm) }.getOrNull()
            ?: runCatching { pm.getApplicationIcon(pkg) }.getOrNull()
            ?: runCatching { notification.smallIcon?.loadDrawable(context) }.getOrNull()
            ?: return ""

        val png = renderIconPng(drawable) ?: return ""
        val hash = sha256Prefix(png)
        val encoded = Base64.encodeToString(png, Base64.NO_WRAP)
        packageHashCache[pkg] = hash
        iconCache[hash] = encoded
        iconOrder.remove(hash)
        iconOrder.addLast(hash)
        while (iconOrder.size > MAX_ICON_CACHE) {
            val evicted = iconOrder.removeFirst()
            iconCache.remove(evicted)
            packageHashCache.entries.removeAll { it.value == evicted }
        }
        return hash
    }

    private fun renderIconPng(drawable: Drawable): ByteArray? = runCatching {
        val size = NotificationLimits.ICON_PX
        val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        try {
            val canvas = Canvas(bitmap)
            drawable.setBounds(0, 0, size, size)
            drawable.draw(canvas)
            var bytes = compress(bitmap, size)
            if (bytes.size > NotificationLimits.MAX_ICON_BYTES) {
                val smaller = Bitmap.createScaledBitmap(bitmap, 64, 64, true)
                try {
                    bytes = compress(smaller, 64)
                } finally {
                    if (smaller !== bitmap) smaller.recycle()
                }
            }
            bytes.takeIf { it.isNotEmpty() && it.size <= NotificationLimits.MAX_ICON_BYTES }
        } finally {
            bitmap.recycle()
        }
    }.getOrNull()

    private fun compress(bitmap: Bitmap, @Suppress("UNUSED_PARAMETER") size: Int): ByteArray =
        ByteArrayOutputStream().use { out ->
            bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
            out.toByteArray()
        }

    private fun sha256Prefix(bytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
        return buildString(16) {
            for (i in 0 until 8) append("%02x".format(digest[i]))
        }
    }
}
