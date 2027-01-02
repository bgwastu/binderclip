package net.wastu.binderclip

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ClipboardGuardsTest {
    @Test
    fun secretGuardDetectsTokensKeysAndLuhnCardsOnly() {
        assertTrue(ClipboardSecretGuard.containsSecret("-----BEGIN OPENSSH PRIVATE KEY-----"))
        assertTrue(ClipboardSecretGuard.containsSecret("token=ghp_" + "a".repeat(36)))
        assertTrue(ClipboardSecretGuard.containsSecret("AKIAIOSFODNN7EXAMPLE"))
        assertTrue(ClipboardSecretGuard.containsSecret("sk-" + "x".repeat(24)))
        assertTrue(ClipboardSecretGuard.containsSecret("4111 1111 1111 1111"))
        assertFalse(ClipboardSecretGuard.containsSecret("4111 1111 1111 1112"))
        assertFalse(ClipboardSecretGuard.containsSecret("hello@example.com"))
        assertFalse(ClipboardSecretGuard.containsSecret("+6281234567890"))
    }

    @Test
    fun linkCleanerStripsTrackingAndUnwrapsYouTube() {
        assertEquals(
            "Check https://x.com/user/status/123!",
            LinkCleaner.cleanText("Check https://x.com/user/status/123?s=20&t=abc!"),
        )
        assertEquals(
            "https://example.com/page?keep=1",
            LinkCleaner.cleanText("https://example.com/page?utm_source=x&keep=1&fbclid=zzz"),
        )
        assertEquals(
            "https://www.instagram.com/p/abc123/?img_index=2",
            LinkCleaner.cleanText("https://www.instagram.com/p/abc123/?igsh=xyz&img_index=2"),
        )
        assertEquals(
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
            LinkCleaner.cleanUrl("https://www.youtube.com/attribution_link?u=%2Fwatch%3Fv%3DdQw4w9WgXcQ%26si%3Dabc"),
        )
    }

    @Test
    fun imageMetadataScrubberStripsPngTextAndJpegExif() {
        fun chunk(type: String, payload: ByteArray): ByteArray {
            val len = payload.size
            return byteArrayOf(
                ((len ushr 24) and 0xff).toByte(),
                ((len ushr 16) and 0xff).toByte(),
                ((len ushr 8) and 0xff).toByte(),
                (len and 0xff).toByte(),
            ) + type.toByteArray(Charsets.US_ASCII) + payload + ByteArray(4)
        }
        val png = byteArrayOf(-119, 80, 78, 71, 13, 10, 26, 10) +
            chunk("IHDR", byteArrayOf(0, 0, 0, 1, 0, 0, 0, 1, 8, 2, 0, 0, 0)) +
            chunk("tEXt", "Author\u0000Secret".toByteArray(Charsets.US_ASCII)) +
            chunk("IEND", byteArrayOf())
        val cleanedPng = ImageMetadataScrubber.scrub(png, "image/png")
        val pngText = String(cleanedPng, Charsets.ISO_8859_1)
        assertFalse(pngText.contains("tEXt"))
        assertTrue(pngText.contains("IHDR"))
        assertTrue(pngText.contains("IEND"))

        val app1 = byteArrayOf(0xff.toByte(), 0xe1.toByte(), 0x00, 0x08) + "Exif\u0000\u0000".toByteArray(Charsets.US_ASCII)
        val jpeg = byteArrayOf(0xff.toByte(), 0xd8.toByte()) + app1 + byteArrayOf(0xff.toByte(), 0xd9.toByte())
        val cleanedJpeg = ImageMetadataScrubber.scrub(jpeg, "image/jpeg")
        assertArrayEquals(byteArrayOf(0xff.toByte(), 0xd8.toByte(), 0xff.toByte(), 0xd9.toByte()), cleanedJpeg)
    }
}
