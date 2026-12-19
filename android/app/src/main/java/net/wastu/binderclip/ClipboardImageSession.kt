package net.wastu.binderclip

import org.json.JSONObject
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

/** Serialized on the image executor. No persistent copies or file destinations. */
internal class ClipboardImageSession(
    private val executor: ScheduledExecutorService,
    private val sendText: (JSONObject) -> Boolean,
    private val sendBinary: (ByteArray) -> Boolean,
    private val disconnect: () -> Unit,
    private val onOrderedImage: (ImagePayload, ClipboardStamp?) -> Unit,
) {
    private data class Incoming(val id: String, val mime: String, val hash: String,
        val stamp: ClipboardStamp?, val bytes: ByteArray, var received: Int = 0)

    private var incoming: Incoming? = null
    private var outgoing: ImagePayload? = null
    private var pending: Pair<ImagePayload, ClipboardStamp?>? = null
    private var offset = 0
    private var deadline: ScheduledFuture<*>? = null

    fun close() {
        deadline?.cancel(false)
        incoming = null
        outgoing = null
        pending = null
    }

    private fun waitForReply() {
        deadline?.cancel(false)
        deadline = executor.schedule({ disconnect() }, 30, TimeUnit.SECONDS)
    }

    private fun control(type: String, id: String, offset: Int? = null) {
        if (!sendText(JSONObject().put("type", type).put("id", id).put("offset", offset))) disconnect()
    }

    fun send(image: ImagePayload, stamp: ClipboardStamp?) {
        if (outgoing != null) {
            pending = image to stamp
            return
        }
        outgoing = image
        offset = 0
        val offer = JSONObject().put("type", "transfer_offer").put("id", image.id)
            .put("kind", "image").put("name", "image").put("mimeType", image.mimeType)
            .put("size", image.data.size).put("sha256", image.sha256)
        stamp?.let { offer.put("clipboard", it.putInto(JSONObject())) }
        if (sendText(offer)) waitForReply() else disconnect()
    }

    fun handle(json: JSONObject) {
        try {
            val id = json.getString("id")
            require(ImageFrames.validId(id))
            when (val type = json.getString("type")) {
                "transfer_offer" -> {
                    if (incoming != null || json.optString("kind") != "image") return control("transfer_cancel", id)
                    val size = json.get("size")
                    require(size is Int && size in 1..ImagePayload.MAXIMUM_BYTES)
                    val mime = json.getString("mimeType")
                    val hash = json.getString("sha256")
                    require(mime in ImagePayload.ALLOWED_MIME_TYPES && hash.length == 64)
                    val stamp = if (json.has("clipboard")) requireNotNull(ClipboardStamp.parse(json.getJSONObject("clipboard"))) else null
                    require(stamp == null || stamp.kind == "image" && stamp.hash == hash)
                    incoming = Incoming(id, mime, hash, stamp, ByteArray(size))
                    control("transfer_ack", id, 0)
                }
                "transfer_ack" -> {
                    val image = outgoing?.takeIf { it.id == id } ?: return
                    if (json.get("offset") != offset || offset >= image.data.size) return
                    val end = minOf(image.data.size, offset + ImageFrames.CHUNK_BYTES)
                    val packet = ImageFrames.packChunk(id, offset.toLong(), image.data.copyOfRange(offset, end))
                    offset = end
                    if (sendBinary(packet)) waitForReply() else disconnect()
                }
                "transfer_done", "transfer_cancel" -> {
                    if (type == "transfer_cancel" && incoming?.id == id) incoming = null
                    if (outgoing?.id != id) return
                    deadline?.cancel(false)
                    outgoing = null
                    pending?.let { pending = null; send(it.first, it.second) }
                }
            }
        } catch (_: Exception) { close(); disconnect() }
    }

    fun handleChunk(packet: ByteArray) {
        try {
            val meta = requireNotNull(incoming)
            val (id, start, part) = ImageFrames.unpackChunk(packet)
            require(id == meta.id && start == meta.received.toLong())
            require(part.size == minOf(ImageFrames.CHUNK_BYTES, meta.bytes.size - meta.received))
            part.copyInto(meta.bytes, meta.received)
            meta.received += part.size
            if (meta.received < meta.bytes.size) return control("transfer_ack", id, meta.received)
            incoming = null
            val image = ImagePayload(id, meta.mime, meta.bytes)
            require(image.sha256 == meta.hash)
            onOrderedImage(image, meta.stamp)
            control("transfer_done", id)
        } catch (_: Exception) { close(); disconnect() }
    }
}
