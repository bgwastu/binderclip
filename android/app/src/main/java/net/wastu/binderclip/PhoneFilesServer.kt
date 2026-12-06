package net.wastu.binderclip

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileNotFoundException
import java.io.RandomAccessFile
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executor

internal enum class PhoneFilesAccess { ENABLED, DISABLED, DENIED }

/** What the service provides: the user's choice, the storage permission, and the storage itself. */
internal interface PhoneFilesHost {
    fun access(): PhoneFilesAccess
    fun storage(): PhoneStorage
    /** Total and free bytes of the shared storage volume. */
    fun volume(): Pair<Long, Long>
    /** The Mac is listing a folder or reading a file (not just polling attributes); lets the app show it. */
    fun onServed() {}
}

/**
 * Answers one Mac session's `fs_*` requests, one at a time on [executor]. Strictly read-only.
 * Reads stream in 256 KiB frames and pause while the socket's send queue is backed up, so file
 * data never pushes heartbeats or clipboard frames past the session's liveness budget.
 * Never logs paths or names.
 */
internal class PhoneFilesServer(
    private val host: PhoneFilesHost,
    private val executor: Executor,
    private val sendText: (String) -> Boolean,
    private val sendBinary: (ByteArray) -> Boolean,
    private val queuedBytes: () -> Long,
    private val pause: (Long) -> Unit = { Thread.sleep(it) },
    private val nowMs: () -> Long = { android.os.SystemClock.elapsedRealtime() },
) {
    companion object {
        const val MAXIMUM_PENDING = 64
        const val BACKLOG_BYTES = 2L * 1024 * 1024
        const val STALL_TIMEOUT_MS = 10_000L
    }

    private val active = ConcurrentHashMap.newKeySet<String>()
    private val cancelled = ConcurrentHashMap.newKeySet<String>()
    @Volatile private var closed = false

    fun stateMessage(): String =
        JSONObject().put("type", "fs_state").put("enabled", host.access() == PhoneFilesAccess.ENABLED).toString()

    fun close() { closed = true }

    /** Called on the socket thread; the work itself runs on [executor]. */
    fun handle(json: JSONObject) {
        val rid = json.optString("rid").takeIf(FileTransferProtocol::validId) ?: return
        if (json.optString("type") == "fs_cancel") {
            if (rid in active) cancelled.add(rid)
            return
        }
        if (closed) return
        if (active.size >= MAXIMUM_PENDING || !active.add(rid)) { error(rid, "busy"); return }
        executor.execute {
            try {
                if (!closed && rid !in cancelled) serve(rid, json)
            } finally {
                active.remove(rid)
                cancelled.remove(rid)
            }
        }
    }

    private fun serve(rid: String, json: JSONObject) {
        when (host.access()) {
            PhoneFilesAccess.DISABLED -> return error(rid, "disabled")
            PhoneFilesAccess.DENIED -> return error(rid, "denied")
            PhoneFilesAccess.ENABLED -> {}
        }
        val storage = host.storage()
        try {
            when (json.optString("type")) {
                "fs_volume" -> {
                    val (total, free) = host.volume()
                    reply(rid, JSONObject().put("type", "fs_volume_result").put("total", total).put("free", free))
                }
                "fs_stat" -> {
                    val file = resolve(storage, json) ?: return error(rid, "invalid")
                    if (!file.exists()) return error(rid, "notFound")
                    reply(rid, attributes(JSONObject().put("type", "fs_stat_result"), file))
                }
                "fs_list" -> {
                    val directory = resolve(storage, json) ?: return error(rid, "invalid")
                    if (!directory.exists()) return error(rid, "notFound")
                    if (!directory.isDirectory) return error(rid, "notDirectory")
                    host.onServed()
                    list(rid, storage, directory)
                }
                "fs_read" -> { host.onServed(); read(rid, storage, json) }
                else -> error(rid, "invalid")
            }
        } catch (_: FileNotFoundException) {
            error(rid, "notFound")
        } catch (_: SecurityException) {
            error(rid, "denied")
        } catch (_: Exception) {
            error(rid, "io")
        }
    }

    private fun resolve(storage: PhoneStorage, json: JSONObject): File? =
        json.opt("path").let { it as? String }?.let(storage::resolve)

    private fun list(rid: String, storage: PhoneStorage, directory: File) {
        val children = storage.children(directory) ?: return error(rid, "denied")
        val pages = children.chunked(PhoneFilesProtocol.PAGE_ENTRIES).ifEmpty { listOf(emptyList()) }
        for ((index, page) in pages.withIndex()) {
            if (closed || rid in cancelled) return
            val entries = JSONArray()
            for (file in page) entries.put(attributes(JSONObject().put("name", storage.nameOf(file)), file))
            val more = index < pages.lastIndex
            if (!reply(rid, JSONObject().put("type", "fs_list_result").put("entries", entries).put("more", more))) return
        }
    }

    private fun read(rid: String, storage: PhoneStorage, json: JSONObject) {
        val file = resolve(storage, json) ?: return error(rid, "invalid")
        val offset = json.optLong("offset", -1)
        val length = json.optInt("length", -1)
        if (offset < 0 || length !in 1..PhoneFilesProtocol.MAXIMUM_READ_BYTES) return error(rid, "invalid")
        if (!file.exists()) return error(rid, "notFound")
        if (file.isDirectory) return error(rid, "isDirectory")
        RandomAccessFile(file, "r").use { input ->
            val buffer = ByteArray(PhoneFilesProtocol.FRAME_DATA_BYTES)
            var position = offset
            var remaining = length
            if (position < input.length()) input.seek(position) else remaining = 0
            while (remaining > 0) {
                val count = input.read(buffer, 0, minOf(buffer.size, remaining))
                if (count <= 0) break
                if (!waitForRoom(rid)) return
                if (!sendBinary(PhoneFilesProtocol.packFrame(rid, position, buffer, count))) return
                position += count
                remaining -= count
            }
        }
        reply(rid, JSONObject().put("type", "fs_read_done").put("size", file.length()).put("mtime", file.lastModified()))
    }

    /** Waits for the socket to drain below [BACKLOG_BYTES]; false if the read should stop. */
    private fun waitForRoom(rid: String): Boolean {
        val deadline = nowMs() + STALL_TIMEOUT_MS
        while (queuedBytes() > BACKLOG_BYTES) {
            if (closed || rid in cancelled || nowMs() > deadline) return false
            pause(10)
        }
        return !closed && rid !in cancelled
    }

    private fun attributes(json: JSONObject, file: File): JSONObject {
        val directory = file.isDirectory
        return json.put("dir", directory).put("size", if (directory) 0 else file.length()).put("mtime", file.lastModified())
    }

    private fun reply(rid: String, json: JSONObject): Boolean = !closed && sendText(json.put("rid", rid).toString())

    private fun error(rid: String, code: String) {
        reply(rid, JSONObject().put("type", "fs_error").put("code", code))
    }
}
