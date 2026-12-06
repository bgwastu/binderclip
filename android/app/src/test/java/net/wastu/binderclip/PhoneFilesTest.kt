package net.wastu.binderclip

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.nio.ByteBuffer
import java.nio.file.Files
import java.text.Normalizer
import java.util.UUID
import java.util.concurrent.Executor

class PhoneFilesTest {
    @get:Rule val temporary = TemporaryFolder()

    private val rid = "6f1c2f9e-8b1a-4c55-9d1e-0a6e8c2b7f10"

    private fun storageRoot(): File = temporary.newFolder("storage").apply {
        File(this, "DCIM/Camera").mkdirs()
        File(this, "DCIM/Camera/photo.jpg").writeBytes(ByteArray(600 * 1024) { (it % 251).toByte() })
        File(this, "Android/data/com.example").mkdirs()
        File(this, "Android/obb").mkdirs()
        File(this, "Android/media").mkdirs()
        File(this, "notes.txt").writeText("hello")
    }

    // Resolver

    @Test fun resolverStaysInsideTheRootAndSkipsAppFolders() {
        val root = storageRoot()
        val storage = PhoneStorage(root)
        assertEquals(root.canonicalFile, storage.resolve(""))
        assertEquals(File(root, "notes.txt").canonicalFile, storage.resolve("notes.txt"))
        assertNull(storage.resolve(".."))
        assertNull(storage.resolve("DCIM/../.."))
        assertNull(storage.resolve("/etc"))
        assertNull(storage.resolve("DCIM//Camera"))
        assertNull(storage.resolve("a\u0000b"))
        assertNull(storage.resolve("Android/data"))
        assertNull(storage.resolve("Android/data/com.example"))
        assertNull(storage.resolve("Android/obb"))
        assertNotNull(storage.resolve("Android/media"))
        assertEquals(listOf("media"), storage.children(File(root, "Android"))!!.map { it.name })
    }

    @Test fun appFolderExclusionIgnoresCase() {
        val storage = PhoneStorage(storageRoot())
        assertNull(storage.resolve("android/DATA/com.example"))
        assertNull(storage.resolve("ANDROID/Obb"))
    }

    @Test fun symlinksCannotEscapeTheRoot() {
        val root = storageRoot()
        val outside = temporary.newFolder("outside").apply { File(this, "secret.txt").writeText("no") }
        val link = runCatching { Files.createSymbolicLink(File(root, "escape").toPath(), outside.toPath()) }.getOrNull()
        assumeTrue(link != null)
        val storage = PhoneStorage(root)
        assertNull(storage.resolve("escape"))
        assertNull(storage.resolve("escape/secret.txt"))
        assertFalse(storage.children(root)!!.any { it.name == "escape" })
    }

    @Test fun namesStoredDecomposedAreFoundByTheirComposedForm() {
        val root = storageRoot()
        val decomposed = Normalizer.normalize("café.txt", Normalizer.Form.NFD)
        File(root, decomposed).writeText("x")
        val storage = PhoneStorage(root)
        val resolved = storage.resolve("café.txt")
        assertTrue(resolved!!.exists())
        assertEquals("café.txt", storage.nameOf(resolved))
    }

    @Test fun framesCarryTheRequestAndOffset() {
        val frame = PhoneFilesProtocol.packFrame(rid, 1L shl 33, byteArrayOf(1, 2, 3, 4), 3)
        assertTrue(PhoneFilesProtocol.isFrame(frame))
        val buffer = ByteBuffer.wrap(frame)
        buffer.position(4)
        assertEquals(UUID.fromString(rid), UUID(buffer.long, buffer.long))
        assertEquals(1L shl 33, buffer.long)
        assertArrayEquals(byteArrayOf(1, 2, 3), frame.copyOfRange(PhoneFilesProtocol.HEADER_BYTES, frame.size))
        assertThrows(IllegalArgumentException::class.java) { PhoneFilesProtocol.packFrame("nope", 0, ByteArray(1)) }
    }

    // Server

    private class Harness(root: File, var access: PhoneFilesAccess = PhoneFilesAccess.ENABLED, var queued: Long = 0) {
        val texts = mutableListOf<JSONObject>()
        val frames = mutableListOf<ByteArray>()
        val tasks = ArrayDeque<Runnable>()
        var clock = 0L
        var onFrame: () -> Unit = {}
        var served = 0
        val host = object : PhoneFilesHost {
            val storage = PhoneStorage(root)
            override fun access() = access
            override fun storage() = storage
            override fun volume() = 1000L to 400L
            override fun onServed() { served += 1 }
        }
        val server = PhoneFilesServer(host, Executor { tasks.add(it) },
            sendText = { texts.add(JSONObject(it)); true },
            sendBinary = { frames.add(it); onFrame(); true },
            queuedBytes = { queued },
            pause = { clock += it },
            nowMs = { clock })

        fun request(type: String, vararg fields: Pair<String, Any>): Harness {
            val json = JSONObject().put("type", type).put("rid", "6f1c2f9e-8b1a-4c55-9d1e-0a6e8c2b7f10")
            fields.forEach { (key, value) -> json.put(key, value) }
            server.handle(json)
            return this
        }

        fun run(): Harness { while (tasks.isNotEmpty()) tasks.removeFirst().run(); return this }
        fun last(): JSONObject = texts.last()
    }

    @Test fun refusesUntilSharingIsOnAndPermitted() {
        val harness = Harness(storageRoot(), PhoneFilesAccess.DISABLED)
        assertFalse(JSONObject(harness.server.stateMessage()).getBoolean("enabled"))
        assertEquals("disabled", harness.request("fs_list", "path" to "").run().last().getString("code"))
        harness.access = PhoneFilesAccess.DENIED
        assertEquals("denied", harness.request("fs_list", "path" to "").run().last().getString("code"))
        harness.access = PhoneFilesAccess.ENABLED
        assertTrue(JSONObject(harness.server.stateMessage()).getBoolean("enabled"))
        assertEquals("fs_list_result", harness.request("fs_list", "path" to "").run().last().getString("type"))
    }

    @Test fun onlyListingAndReadingCountAsBrowsing() {
        val root = storageRoot()
        File(root, "a.txt").writeText("hello")
        val harness = Harness(root)
        harness.request("fs_volume").run().request("fs_stat", "path" to "a.txt").run()
        assertEquals(0, harness.served)
        harness.request("fs_list", "path" to "").run().request("fs_read", "path" to "a.txt", "offset" to 0, "length" to 5).run()
        assertEquals(2, harness.served)
    }

    @Test fun listsInPagesWithAttributes() {
        val root = storageRoot()
        val many = File(root, "Many").apply { mkdirs() }
        repeat(PhoneFilesProtocol.PAGE_ENTRIES + 3) { File(many, "f$it").writeText("x") }
        val harness = Harness(root).request("fs_list", "path" to "Many").run()
        assertEquals(2, harness.texts.size)
        assertTrue(harness.texts[0].getBoolean("more"))
        assertFalse(harness.texts[1].getBoolean("more"))
        assertEquals(PhoneFilesProtocol.PAGE_ENTRIES + 3, harness.texts.sumOf { it.getJSONArray("entries").length() })
        val entry = harness.texts[0].getJSONArray("entries").getJSONObject(0)
        assertEquals(rid, harness.texts[0].getString("rid"))
        assertFalse(entry.getBoolean("dir"))
        assertEquals(1, entry.getLong("size"))

        val top = Harness(root).request("fs_list", "path" to "").run().last().getJSONArray("entries")
        val names = (0 until top.length()).map { top.getJSONObject(it).getString("name") }.sorted()
        assertEquals(listOf("Android", "DCIM", "Many", "notes.txt"), names)
    }

    @Test fun readStreamsFramesThenReportsSizeAndTime() {
        val root = storageRoot()
        val photo = File(root, "DCIM/Camera/photo.jpg")
        val harness = Harness(root).request("fs_read", "path" to "DCIM/Camera/photo.jpg", "offset" to 1000L, "length" to 400 * 1024).run()
        assertEquals(2, harness.frames.size)
        val data = harness.frames.flatMap { it.copyOfRange(PhoneFilesProtocol.HEADER_BYTES, it.size).toList() }.toByteArray()
        assertArrayEquals(photo.readBytes().copyOfRange(1000, 1000 + 400 * 1024), data)
        assertEquals(1000L + PhoneFilesProtocol.FRAME_DATA_BYTES, ByteBuffer.wrap(harness.frames[1]).getLong(20))
        val done = harness.last()
        assertEquals("fs_read_done", done.getString("type"))
        assertEquals(photo.length(), done.getLong("size"))
        assertEquals(photo.lastModified(), done.getLong("mtime"))
    }

    @Test fun readPastTheEndSendsNoFrames() {
        val harness = Harness(storageRoot()).request("fs_read", "path" to "notes.txt", "offset" to 99L, "length" to 10).run()
        assertTrue(harness.frames.isEmpty())
        assertEquals("fs_read_done", harness.last().getString("type"))
    }

    @Test fun rejectsBadRequests() {
        val root = storageRoot()
        fun code(type: String, vararg fields: Pair<String, Any>) = Harness(root).request(type, *fields).run().last().getString("code")
        assertEquals("invalid", code("fs_stat", "path" to "../etc"))
        assertEquals("invalid", code("fs_read", "path" to "Android/data/com.example"))
        assertEquals("notFound", code("fs_stat", "path" to "missing"))
        assertEquals("notDirectory", code("fs_list", "path" to "notes.txt"))
        assertEquals("isDirectory", code("fs_read", "path" to "DCIM", "offset" to 0L, "length" to 1))
        assertEquals("invalid", code("fs_read", "path" to "notes.txt", "offset" to 0L, "length" to PhoneFilesProtocol.MAXIMUM_READ_BYTES + 1))
        assertEquals("invalid", code("fs_read", "path" to "notes.txt", "offset" to -1L, "length" to 1))
    }

    @Test fun cancelStopsAReadBetweenFrames() {
        val harness = Harness(storageRoot())
        harness.onFrame = { harness.server.handle(JSONObject().put("type", "fs_cancel").put("rid", rid)) }
        harness.request("fs_read", "path" to "DCIM/Camera/photo.jpg", "offset" to 0L, "length" to 600 * 1024).run()
        assertEquals(1, harness.frames.size)
        assertTrue(harness.texts.isEmpty())
    }

    @Test fun aBackedUpSocketPausesThenGivesUp() {
        val harness = Harness(storageRoot(), queued = 10L * 1024 * 1024)
        harness.request("fs_read", "path" to "notes.txt", "offset" to 0L, "length" to 5).run()
        assertTrue(harness.frames.isEmpty())
        assertTrue(harness.clock > PhoneFilesServer.STALL_TIMEOUT_MS)
    }

    @Test fun tooManyPendingRequestsAreBusy() {
        val harness = Harness(storageRoot())
        repeat(PhoneFilesServer.MAXIMUM_PENDING) {
            harness.server.handle(JSONObject().put("type", "fs_volume").put("rid", UUID.randomUUID().toString()))
        }
        harness.request("fs_volume")
        assertEquals("busy", harness.last().getString("code"))
        harness.run()
        val volume = harness.texts.first { it.getString("type") == "fs_volume_result" }
        assertEquals(1000L, volume.getLong("total"))
    }
}
