package net.wastu.binderclip

import java.util.UUID

internal val controlId = Regex("[0-9a-f]{32}")

enum class MacLockState { UNKNOWN, DENIED, UNLOCKED, LOCKING, LOCKED }

/** Only a response to the latest live query can enable the button. */
internal class LockControl {
    var state = MacLockState.UNKNOWN
        private set
    var pending: String? = null
        private set
    private var validUntil = 0L

    fun reset() {
        pending = null
        state = MacLockState.UNKNOWN
    }

    fun begin(lock: Boolean, now: Long, periodic: Boolean = false): String? {
        if (state == MacLockState.LOCKING) return null
        if (lock && (state != MacLockState.UNLOCKED || now >= validUntil)) return null
        // A routine refresh needn't flash "unavailable" while the last answer is still fresh.
        if (lock) state = MacLockState.LOCKING
        else if (!periodic || now >= validUntil) state = MacLockState.UNKNOWN
        return UUID.randomUUID().toString().replace("-", "").also { pending = it }
    }

    fun receive(value: String, now: Long): Boolean {
        val id = pending ?: return false
        if (!value.startsWith("$id,")) return false
        state = when (value.substringAfter(',')) {
            "locked" -> MacLockState.LOCKED
            "unlocked" -> if (state == MacLockState.LOCKING) return false else MacLockState.UNLOCKED
            "denied" -> MacLockState.DENIED
            "unknown", "failed" -> MacLockState.UNKNOWN
            else -> return false
        }
        pending = null
        validUntil = now + 30_000
        return true
    }
}

internal class RingRequests {
    private val retired = linkedSetOf<String>()
    var active: String? = null
        private set
    private var lastStart = -3000L

    fun start(id: String, now: Long): Boolean {
        if (!controlId.matches(id) || id in retired || active != null || now - lastStart < 3000) return false
        lastStart = now
        active = id
        return true
    }

    fun stop(id: String): Boolean {
        if (!controlId.matches(id)) return false
        retired.add(id)
        if (retired.size > 64) retired.remove(retired.first())
        if (active != id) return false
        active = null
        return true
    }
}
