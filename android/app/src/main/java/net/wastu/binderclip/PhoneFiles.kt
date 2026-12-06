package net.wastu.binderclip

import java.io.File
import java.nio.ByteBuffer
import java.text.Normalizer
import java.util.UUID

/**
 * Read-only browsing of this phone's shared storage by the paired Mac; see the Mac's
 * PhoneFilesProtocol.swift for the message flow. Paths are relative to the storage root,
 * NFC, "/"-separated, and never contain ".", "..", empty components or NUL.
 */
internal object PhoneFilesProtocol {
    const val CAPABILITY = "phoneFiles"
    const val VERSION = 1
    const val HEADER_BYTES = 4 + 16 + 8
    const val FRAME_DATA_BYTES = 256 * 1024
    const val MAXIMUM_READ_BYTES = 4 * 1024 * 1024
    const val PAGE_ENTRIES = 500
    const val MAXIMUM_PATH_BYTES = 4096
    const val MAXIMUM_NAME_BYTES = 255
    val REQUEST_TYPES = setOf("fs_list", "fs_stat", "fs_read", "fs_volume", "fs_cancel")
    private val magic = byteArrayOf(0x42, 0x43, 0x46, 0x32) // BCF2

    fun normalizedName(raw: String): String? {
        val name = Normalizer.normalize(raw, Normalizer.Form.NFC)
        if (name.isEmpty() || name == "." || name == ".." || '/' in name || '\u0000' in name) return null
        return name.takeIf { it.toByteArray(Charsets.UTF_8).size <= MAXIMUM_NAME_BYTES }
    }

    fun validPath(path: String): Boolean {
        if (path.isEmpty()) return true
        if (path.toByteArray(Charsets.UTF_8).size > MAXIMUM_PATH_BYTES) return false
        return path.split('/').all { normalizedName(it) == it }
    }

    fun isFrame(data: ByteArray): Boolean = data.size >= HEADER_BYTES && data.copyOfRange(0, 4).contentEquals(magic)

    fun packFrame(rid: String, offset: Long, data: ByteArray, length: Int = data.size): ByteArray {
        require(FileTransferProtocol.validId(rid) && offset >= 0 && length in 0..FRAME_DATA_BYTES)
        val id = UUID.fromString(rid)
        return ByteBuffer.allocate(HEADER_BYTES + length).put(magic)
            .putLong(id.mostSignificantBits).putLong(id.leastSignificantBits)
            .putLong(offset).put(data, 0, length).array()
    }
}

/**
 * Maps protocol paths onto files below [root], refusing anything that escapes it (including via
 * symlinks) and the per-app folders under Android/data and Android/obb. Shared storage matches names
 * case-insensitively, so that exclusion ignores case.
 */
internal class PhoneStorage(val root: File) {
    private val rootPath: String = root.canonicalPath

    /** The file for [path], or null when the path is invalid or not shareable. It may not exist. */
    fun resolve(path: String): File? {
        if (!PhoneFilesProtocol.validPath(path)) return null
        var current = root
        if (path.isNotEmpty()) {
            for (name in path.split('/')) current = child(current, name)
        }
        val canonical = runCatching { current.canonicalFile }.getOrNull() ?: return null
        val relative = relativePath(canonical) ?: return null
        return canonical.takeUnless { excluded(relative) }
    }

    /** Shareable children of [directory], or null when it cannot be read. */
    fun children(directory: File): List<File>? {
        val files = directory.listFiles() ?: return null
        return files.filter { file ->
            PhoneFilesProtocol.normalizedName(file.name) != null &&
                relativePath(runCatching { file.canonicalFile }.getOrNull() ?: return@filter false)?.let { !excluded(it) } == true
        }
    }

    fun nameOf(file: File): String = Normalizer.normalize(file.name, Normalizer.Form.NFC)

    /** Names arrive as NFC; a file stored under another normalization is still found. */
    private fun child(directory: File, name: String): File {
        val exact = File(directory, name)
        if (exact.exists()) return exact
        val match = directory.list()?.firstOrNull { Normalizer.normalize(it, Normalizer.Form.NFC) == name }
        return if (match != null) File(directory, match) else exact
    }

    private fun relativePath(canonical: File): String? {
        val path = canonical.path
        return when {
            path == rootPath -> ""
            path.startsWith("$rootPath/") -> path.substring(rootPath.length + 1)
            else -> null
        }
    }

    private fun excluded(relative: String): Boolean {
        val parts = relative.lowercase().split('/')
        return parts.size >= 2 && parts[0] == "android" && (parts[1] == "data" || parts[1] == "obb")
    }
}
