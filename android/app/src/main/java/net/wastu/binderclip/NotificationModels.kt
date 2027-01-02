package net.wastu.binderclip

import org.json.JSONArray
import org.json.JSONObject

internal object NotificationLimits {
    const val CAPABILITY = "notifications"
    const val MAX_SNAPSHOT_ITEMS = 50
    const val MAX_KEY_LENGTH = 512
    const val MAX_PACKAGE_LENGTH = 256
    const val MAX_APP_NAME_LENGTH = 128
    const val MAX_TITLE_LENGTH = 256
    const val MAX_TEXT_LENGTH = 2_000
    const val MAX_SUB_TEXT_LENGTH = 128
    const val MAX_MESSAGES = 6
    const val MAX_MESSAGE_TEXT_LENGTH = 500
    const val MAX_SENDER_LENGTH = 128
    const val MAX_ACTIONS = 4
    const val MAX_ACTION_TITLE_LENGTH = 64
    const val MAX_REPLY_PLACEHOLDER_LENGTH = 128
    const val MAX_CHOICES = 4
    const val MAX_CHOICE_LENGTH = 64
    const val MAX_REPLY_UTF8_BYTES = 4_096
    const val MAX_ICON_BYTES = 49_152
    const val MAX_ICON_REQUEST_HASHES = 16
    const val MAX_DISMISS_ALL_KEYS = 100
    const val ICON_PX = 96

    val ICON_HASH = Regex("^[0-9a-f]{16}$")
    val REQUEST_ID = Regex("^[0-9a-f]{32}$")
    val ACTION_ID = Regex("^[0-9a-f]{32}$")

    fun clip(value: String?, maxChars: Int): String {
        if (value.isNullOrEmpty()) return ""
        val clean = value.trim()
        return if (clean.length <= maxChars) clean else clean.take(maxChars)
    }
}

internal data class SyncedMessage(
    val sender: String,
    val text: String,
    val time: Long,
) {
    fun toJson(): JSONObject = JSONObject()
        .put("sender", NotificationLimits.clip(sender, NotificationLimits.MAX_SENDER_LENGTH))
        .put("text", NotificationLimits.clip(text, NotificationLimits.MAX_MESSAGE_TEXT_LENGTH))
        .put("time", maxOf(0L, time))
}

internal data class SyncedAction(
    val id: String,
    val title: String,
    val isReply: Boolean,
    val replyPlaceholder: String = "",
    val choices: List<String> = emptyList(),
    val allowFreeForm: Boolean = true,
) {
    fun toJson(): JSONObject = JSONObject()
        .put("id", id)
        .put("title", NotificationLimits.clip(title, NotificationLimits.MAX_ACTION_TITLE_LENGTH))
        .put("isReply", isReply)
        .apply {
            if (isReply) {
                if (replyPlaceholder.isNotEmpty()) {
                    put("replyPlaceholder", NotificationLimits.clip(replyPlaceholder, NotificationLimits.MAX_REPLY_PLACEHOLDER_LENGTH))
                }
                put("allowFreeForm", allowFreeForm)
                if (choices.isNotEmpty()) {
                    put("choices", JSONArray(choices.take(NotificationLimits.MAX_CHOICES).map {
                        NotificationLimits.clip(it, NotificationLimits.MAX_CHOICE_LENGTH)
                    }))
                }
            }
        }
}

internal data class SyncedNotification(
    val key: String,
    val groupKey: String,
    val packageName: String,
    val appName: String,
    val iconHash: String,
    val postTime: Long,
    val title: String,
    val text: String,
    val subText: String = "",
    val bigText: String = "",
    val messages: List<SyncedMessage> = emptyList(),
    val category: String = "",
    val isConversation: Boolean = false,
    val canDismiss: Boolean = true,
    val hasOpenAction: Boolean = false,
    val actions: List<SyncedAction> = emptyList(),
) {
    fun toJson(): JSONObject = JSONObject()
        .put("key", NotificationLimits.clip(key, NotificationLimits.MAX_KEY_LENGTH))
        .put("groupKey", NotificationLimits.clip(groupKey, NotificationLimits.MAX_KEY_LENGTH))
        .put("packageName", NotificationLimits.clip(packageName, NotificationLimits.MAX_PACKAGE_LENGTH))
        .put("appName", NotificationLimits.clip(appName, NotificationLimits.MAX_APP_NAME_LENGTH))
        .put("iconHash", iconHash)
        .put("postTime", maxOf(0L, postTime))
        .put("title", NotificationLimits.clip(title, NotificationLimits.MAX_TITLE_LENGTH))
        .put("text", NotificationLimits.clip(text, NotificationLimits.MAX_TEXT_LENGTH))
        .apply {
            if (subText.isNotEmpty()) put("subText", NotificationLimits.clip(subText, NotificationLimits.MAX_SUB_TEXT_LENGTH))
            if (bigText.isNotEmpty() && bigText != text) put("bigText", NotificationLimits.clip(bigText, NotificationLimits.MAX_TEXT_LENGTH))
            if (messages.isNotEmpty()) {
                put("messages", JSONArray().also { arr ->
                    messages.takeLast(NotificationLimits.MAX_MESSAGES).forEach { arr.put(it.toJson()) }
                })
            }
            if (category.isNotEmpty()) put("category", category.take(32))
            if (isConversation) put("isConversation", true)
            put("canDismiss", canDismiss)
            put("hasOpenAction", hasOpenAction)
            if (actions.isNotEmpty()) {
                put("actions", JSONArray().also { arr ->
                    actions.take(NotificationLimits.MAX_ACTIONS).forEach { arr.put(it.toJson()) }
                })
            }
        }
}

internal enum class NotificationActionStatus(val wire: String) {
    OK("ok"),
    CANCELED("canceled"),
    UNAVAILABLE("unavailable"),
    DENIED("denied"),
    FAILED("failed"),
}

internal object NotificationFrames {
    fun state(enabled: Boolean, permissionGranted: Boolean): JSONObject = JSONObject()
        .put("type", "notif_state")
        .put("enabled", enabled)
        .put("permissionGranted", permissionGranted)

    fun snapshot(items: List<SyncedNotification>): JSONObject = JSONObject()
        .put("type", "notif_snapshot")
        .put("items", JSONArray().also { arr ->
            items.take(NotificationLimits.MAX_SNAPSHOT_ITEMS).forEach { arr.put(it.toJson()) }
        })

    fun upsert(item: SyncedNotification): JSONObject = JSONObject()
        .put("type", "notif_upsert")
        .put("item", item.toJson())

    fun removed(key: String): JSONObject = JSONObject()
        .put("type", "notif_removed")
        .put("key", NotificationLimits.clip(key, NotificationLimits.MAX_KEY_LENGTH))

    fun clear(): JSONObject = JSONObject().put("type", "notif_clear")

    fun icon(hash: String, pngBase64: String): JSONObject = JSONObject()
        .put("type", "notif_icon")
        .put("hash", hash)
        .put("png", pngBase64)

    fun result(requestId: String, key: String?, status: NotificationActionStatus): JSONObject = JSONObject()
        .put("type", "notif_result")
        .put("requestId", requestId)
        .put("status", status.wire)
        .apply { if (!key.isNullOrEmpty()) put("key", NotificationLimits.clip(key, NotificationLimits.MAX_KEY_LENGTH)) }

    fun validKey(key: String?): String? =
        key?.takeIf { it.isNotEmpty() && it.length <= NotificationLimits.MAX_KEY_LENGTH }

    fun validRequestId(id: String?): String? =
        id?.takeIf { NotificationLimits.REQUEST_ID.matches(it) }

    fun validActionId(id: String?): String? =
        id?.takeIf { NotificationLimits.ACTION_ID.matches(it) }

    fun validReplyText(text: String?): String? {
        if (text.isNullOrEmpty()) return null
        val bytes = text.toByteArray(Charsets.UTF_8)
        if (bytes.isEmpty() || bytes.size > NotificationLimits.MAX_REPLY_UTF8_BYTES) return null
        return text
    }

    fun parseIconHashes(json: JSONObject): List<String> {
        val array = json.optJSONArray("hashes") ?: return emptyList()
        return buildList {
            for (i in 0 until minOf(array.length(), NotificationLimits.MAX_ICON_REQUEST_HASHES)) {
                val hash = array.optString(i)
                if (NotificationLimits.ICON_HASH.matches(hash) && hash !in this) add(hash)
            }
        }
    }

    fun parseDismissAllKeys(json: JSONObject): List<String> {
        val array = json.optJSONArray("keys") ?: return emptyList()
        return buildList {
            for (i in 0 until minOf(array.length(), NotificationLimits.MAX_DISMISS_ALL_KEYS)) {
                val key = validKey(array.optString(i)) ?: continue
                if (key !in this) add(key)
            }
        }
    }
}

/** Deduplicates retried action/reply/dismiss requests and enforces a simple per-action rate limit. */
internal class NotificationRequestGuard(
    private val maxRecent: Int = 64,
    private val minIntervalMs: Long = 250L,
) {
    enum class Decision { ACCEPTED, DUPLICATE, RATE_LIMITED }

    private val seen = linkedSetOf<String>()
    private var lastActionMs = -minIntervalMs

    @Synchronized
    fun evaluate(requestId: String, nowMs: Long, rateLimited: Boolean): Decision {
        if (!NotificationLimits.REQUEST_ID.matches(requestId)) return Decision.DUPLICATE
        if (requestId in seen) return Decision.DUPLICATE
        if (rateLimited && nowMs - lastActionMs < minIntervalMs) return Decision.RATE_LIMITED
        if (rateLimited) lastActionMs = nowMs
        seen.add(requestId)
        while (seen.size > maxRecent) seen.remove(seen.first())
        return Decision.ACCEPTED
    }

    fun accept(requestId: String, nowMs: Long, rateLimited: Boolean): Boolean =
        evaluate(requestId, nowMs, rateLimited) == Decision.ACCEPTED

    @Synchronized
    fun reset() {
        seen.clear()
        lastActionMs = -minIntervalMs
    }
}

/** Pure filter rules for active Android notifications; unit-testable without framework stubs. */
internal object NotificationFilter {
    private const val FLAG_ONGOING_EVENT = 0x00000002
    private const val FLAG_NO_CLEAR = 0x00000020
    private const val FLAG_LOCAL_ONLY = 0x00000100
    private const val FLAG_GROUP_SUMMARY = 0x00000200

    private val skippedCategories = setOf("service", "sys", "transport")

    fun shouldMirror(
        ownPackage: String,
        packageName: String,
        flags: Int,
        category: String?,
        hasChildrenInGroup: Boolean,
        title: String,
        text: String,
        messageCount: Int,
        mutedPackages: Set<String>,
    ): Boolean {
        if (packageName.isBlank() || packageName == ownPackage) return false
        if (packageName in mutedPackages) return false
        if ((flags and FLAG_LOCAL_ONLY) != 0) return false
        if ((flags and FLAG_ONGOING_EVENT) != 0) return false
        if ((flags and FLAG_NO_CLEAR) != 0) return false
        if ((flags and FLAG_GROUP_SUMMARY) != 0 && hasChildrenInGroup) return false
        if (category != null && category in skippedCategories) return false
        if (title.isBlank() && text.isBlank() && messageCount == 0) return false
        return true
    }

    fun isClearable(flags: Int, isClearable: Boolean): Boolean =
        isClearable && (flags and FLAG_ONGOING_EVENT) == 0 && (flags and FLAG_NO_CLEAR) == 0
}
