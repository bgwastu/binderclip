package net.wastu.binderclip

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class NotificationProtocolTest {
    @Test fun clipsOversizedNotificationFields() {
        val longTitle = "T".repeat(NotificationLimits.MAX_TITLE_LENGTH + 50)
        val longText = "B".repeat(NotificationLimits.MAX_TEXT_LENGTH + 100)
        val messages = (1..10).map { SyncedMessage("Alice", "msg-$it", it.toLong()) }
        val actions = (1..6).map {
            SyncedAction(
                id = "%032x".format(it),
                title = "Action $it",
                isReply = it == 1,
                replyPlaceholder = "Reply here",
                choices = listOf("a", "b", "c", "d", "e"),
            )
        }
        val item = SyncedNotification(
            key = "k1",
            groupKey = "g1",
            packageName = "com.example.chat",
            appName = "Chat",
            iconHash = "0123456789abcdef",
            postTime = 1234L,
            title = longTitle,
            text = longText,
            messages = messages,
            isConversation = true,
            actions = actions,
        )
        val json = item.toJson()
        assertEquals(NotificationLimits.MAX_TITLE_LENGTH, json.getString("title").length)
        assertEquals(NotificationLimits.MAX_TEXT_LENGTH, json.getString("text").length)
        assertEquals(NotificationLimits.MAX_MESSAGES, json.getJSONArray("messages").length())
        assertEquals("msg-10", json.getJSONArray("messages").getJSONObject(5).getString("text"))
        assertEquals(NotificationLimits.MAX_ACTIONS, json.getJSONArray("actions").length())
        assertEquals(NotificationLimits.MAX_CHOICES, json.getJSONArray("actions").getJSONObject(0).getJSONArray("choices").length())
    }

    @Test fun filterExcludesSelfOngoingLocalMutedAndGroupedSummary() {
        val own = "net.wastu.binderclip"
        assertFalse(NotificationFilter.shouldMirror(own, own, 0, null, false, "Hi", "There", 0, emptySet()))
        assertFalse(NotificationFilter.shouldMirror(own, "com.app", 0, null, false, "Hi", "There", 0, setOf("com.app")))
        assertFalse(NotificationFilter.shouldMirror(own, "com.app", 0x02, null, false, "Hi", "There", 0, emptySet())) // ongoing
        assertFalse(NotificationFilter.shouldMirror(own, "com.app", 0x20, null, false, "Hi", "There", 0, emptySet())) // no clear
        assertFalse(NotificationFilter.shouldMirror(own, "com.app", 0x100, null, false, "Hi", "There", 0, emptySet())) // local only
        assertFalse(NotificationFilter.shouldMirror(own, "com.app", 0x200, null, true, "Hi", "There", 0, emptySet())) // summary with children
        assertTrue(NotificationFilter.shouldMirror(own, "com.app", 0x200, null, false, "Hi", "There", 0, emptySet())) // standalone summary
        assertFalse(NotificationFilter.shouldMirror(own, "com.app", 0, "service", false, "Hi", "There", 0, emptySet()))
        assertFalse(NotificationFilter.shouldMirror(own, "com.app", 0, null, false, "", "", 0, emptySet()))
        assertTrue(NotificationFilter.shouldMirror(own, "com.app", 0, "msg", false, "Alice", "Hey", 1, emptySet()))
    }

    @Test fun requestGuardDeduplicatesAndRateLimits() {
        val guard = NotificationRequestGuard(maxRecent = 3, minIntervalMs = 200L)
        val id1 = "a".repeat(32)
        val id2 = "b".repeat(32)
        val id3 = "c".repeat(32)
        val id4 = "d".repeat(32)
        assertFalse(guard.accept("bad", 0L, rateLimited = false))
        assertTrue(guard.accept(id1, 0L, rateLimited = true))
        assertFalse(guard.accept(id1, 1_000L, rateLimited = true))
        assertEquals(NotificationRequestGuard.Decision.DUPLICATE, guard.evaluate(id1, 1_000L, rateLimited = true))
        assertFalse(guard.accept(id2, 50L, rateLimited = true))
        assertEquals(NotificationRequestGuard.Decision.RATE_LIMITED, guard.evaluate(id2, 50L, rateLimited = true))
        assertTrue(guard.accept(id2, 50L, rateLimited = false)) // dismiss exempt from rate limit
        assertTrue(guard.accept(id3, 250L, rateLimited = true))
        assertTrue(guard.accept(id4, 500L, rateLimited = true))
        assertTrue(guard.accept(id1, 800L, rateLimited = true)) // evicted from 3-entry ring
    }

    @Test fun parsesIconHashesAndDismissAllKeysStrictly() {
        val req = JSONObject().put("hashes", JSONArray(listOf("0123456789abcdef", "INVALID", "0123456789abcdef", "fedcba9876543210")))
        assertEquals(listOf("0123456789abcdef", "fedcba9876543210"), NotificationFrames.parseIconHashes(req))

        val dismiss = JSONObject().put("keys", JSONArray(listOf("k1", "", "k1", "x".repeat(600), "k2")))
        assertEquals(listOf("k1", "k2"), NotificationFrames.parseDismissAllKeys(dismiss))

        assertNull(NotificationFrames.validReplyText(""))
        assertNull(NotificationFrames.validReplyText("a".repeat(NotificationLimits.MAX_REPLY_UTF8_BYTES + 1)))
        assertNotNull(NotificationFrames.validReplyText("Hello"))
    }
}
