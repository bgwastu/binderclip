package net.wastu.binderclip

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SharePayloadTest {

    @Test
    fun urlPatternMatchesStandardWebUrls() {
        val urls = listOf(
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
            "https://youtu.be/dQw4w9WgXcQ",
            "http://example.com/page?id=123",
            "https://github.com/wastu/binderclip"
        )
        for (url in urls) {
            assertTrue("Expected $url to be classified as web URL", WebLinks.isWebUrl(url))
        }
    }

    @Test
    fun malformedOrAnnotatedLinksStayAsText() {
        for (text in listOf("https://", "https://example.com\nA page title", "http://example.com extra", "file:///tmp/photo")) {
            assertFalse("Expected ordinary text: $text", WebLinks.isWebUrl(text))
        }
        assertTrue(WebLinks.isWebUrl("HTTPS://example.com/path?x=1#section"))
    }

    @Test
    fun browserTabThumbnailIsNotSentAsAFile() {
        // Chrome: EXTRA_TEXT holds the link, type is text/plain, and the clip data holds a thumbnail.
        assertEquals(emptyList<String>(), sharedStreams(emptyList(), listOf("thumbnail"), "text/plain", hasExtraText = true))
    }

    @Test
    fun filesAreStillSentAsFiles() {
        val file = listOf("file")
        assertEquals(file, sharedStreams(file, file, "image/png", hasExtraText = false))
        assertEquals("caption with a photo", file, sharedStreams(emptyList(), file, "image/png", hasExtraText = true))
        assertEquals("text file with a caption", file, sharedStreams(file, file, "text/plain", hasExtraText = true))
        assertEquals("text file in clip data only", file, sharedStreams(emptyList(), file, "text/plain", hasExtraText = false))
    }
}
