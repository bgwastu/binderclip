package net.wastu.binderclip

import java.nio.ByteBuffer
import java.util.UUID
internal object ImageFrames {
    const val CAPABILITY = "chunkedTransfers"
    const val VERSION = 1
    const val CHUNK_BYTES = 512 * 1024
    const val HEADER_BYTES = 48
    private val magic = byteArrayOf(0x42, 0x43, 0x54, 0x31)

    fun validId(id: String): Boolean = runCatching { UUID.fromString(id).toString() == id }.getOrDefault(false)
    fun isChunk(data: ByteArray): Boolean = data.size >= 4 && data.copyOfRange(0, 4).contentEquals(magic)
    fun packChunk(id: String, offset: Long, data: ByteArray): ByteArray {
        require(validId(id) && offset >= 0 && data.size in 1..CHUNK_BYTES)
        return ByteBuffer.allocate(HEADER_BYTES + data.size).put(magic).put(id.toByteArray(Charsets.US_ASCII))
            .putLong(offset).put(data).array()
    }
    fun unpackChunk(packet: ByteArray): Triple<String, Long, ByteArray> {
        require(isChunk(packet) && packet.size in (HEADER_BYTES + 1)..(HEADER_BYTES + CHUNK_BYTES))
        val buffer = ByteBuffer.wrap(packet)
        buffer.position(4)
        val id = ByteArray(36).also(buffer::get).toString(Charsets.US_ASCII)
        val offset = buffer.long
        require(validId(id) && offset >= 0)
        return Triple(id, offset, ByteArray(buffer.remaining()).also(buffer::get))
    }
}
