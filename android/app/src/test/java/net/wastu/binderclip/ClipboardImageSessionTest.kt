package net.wastu.binderclip

import java.util.UUID
import java.util.concurrent.Executors
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class ClipboardImageSessionTest {
    @Test fun roundTripAndRejectFiles() {
        val executor = Executors.newSingleThreadScheduledExecutor()
        val text = ArrayDeque<JSONObject>()
        val packets = ArrayDeque<ByteArray>()
        var delivered: ImagePayload? = null
        var disconnected = false
        val session = ClipboardImageSession(executor, { text.add(it) }, { packets.add(it) },
            { disconnected = true }, { image, _ -> delivered = image })
        try {
            val original = ImagePayload(mimeType = "image/png", data = ByteArray(ImageFrames.CHUNK_BYTES + 117) { it.toByte() })
            session.send(original, null)
            val offer = text.removeFirst()
            session.handle(JSONObject(offer.toString()).put("kind", "file"))
            assertEquals("transfer_cancel", text.removeFirst().getString("type"))
            session.handle(offer)
            repeat(2) {
                val ack = text.removeFirst()
                session.handle(ack)
                session.handle(ack)
                assertEquals(1, packets.size)
                session.handleChunk(packets.removeFirst())
            }
            assertEquals("transfer_done", text.removeFirst().getString("type"))
            assertArrayEquals(original.data, delivered?.data)
            assertFalse(disconnected)
            session.handleChunk(ImageFrames.packChunk(UUID.randomUUID().toString(), 0L, byteArrayOf(1)))
            assertTrue(disconnected)
        } finally {
            session.close()
            executor.shutdownNow()
        }
    }
}
