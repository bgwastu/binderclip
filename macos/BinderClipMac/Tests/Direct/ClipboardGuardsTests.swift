import XCTest
@testable import BinderClip

final class ClipboardGuardsTests: XCTestCase {
    func testSecretGuardDetectsTokensKeysAndLuhnCardsOnly() {
        XCTAssertTrue(ClipboardSecretGuard.containsSecret("-----BEGIN OPENSSH PRIVATE KEY-----"))
        XCTAssertTrue(ClipboardSecretGuard.containsSecret("token=ghp_" + String(repeating: "a", count: 36)))
        XCTAssertTrue(ClipboardSecretGuard.containsSecret("AKIAIOSFODNN7EXAMPLE"))
        XCTAssertTrue(ClipboardSecretGuard.containsSecret("sk-" + String(repeating: "x", count: 24)))
        // Standard test card number passing Luhn.
        XCTAssertTrue(ClipboardSecretGuard.containsSecret("4111 1111 1111 1111"))
        // Fails Luhn and plain text/email/phone are NOT flagged.
        XCTAssertFalse(ClipboardSecretGuard.containsSecret("4111 1111 1111 1112"))
        XCTAssertFalse(ClipboardSecretGuard.containsSecret("hello@example.com"))
        XCTAssertFalse(ClipboardSecretGuard.containsSecret("+6281234567890"))
    }

    func testLinkCleanerStripsTrackingAndUnwrapsYouTube() {
        XCTAssertEqual(
            LinkCleaner.cleanText("Check https://x.com/user/status/123?s=20&t=abc!"),
            "Check https://x.com/user/status/123!"
        )
        XCTAssertEqual(
            LinkCleaner.cleanText("https://example.com/page?utm_source=x&keep=1&fbclid=zzz"),
            "https://example.com/page?keep=1"
        )
        XCTAssertEqual(
            LinkCleaner.cleanText("https://www.instagram.com/p/abc123/?igsh=xyz&img_index=2"),
            "https://www.instagram.com/p/abc123/?img_index=2"
        )
        XCTAssertEqual(
            LinkCleaner.cleanURL("https://www.youtube.com/attribution_link?u=%2Fwatch%3Fv%3DdQw4w9WgXcQ%26si%3Dabc"),
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
        )
    }

    func testImageMetadataScrubberStripsPNGTextAndJPEGExif() {
        // Minimal PNG with a tEXt metadata chunk between IHDR and IEND.
        func chunk(_ type: String, _ payload: [UInt8]) -> [UInt8] {
            let len = UInt32(payload.count)
            return [UInt8((len >> 24) & 0xff), UInt8((len >> 16) & 0xff), UInt8((len >> 8) & 0xff), UInt8(len & 0xff)]
                + Array(type.utf8) + payload + [0, 0, 0, 0]
        }
        let png = Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]
            + chunk("IHDR", [0, 0, 0, 1, 0, 0, 0, 1, 8, 2, 0, 0, 0])
            + chunk("tEXt", Array("Author\0Secret".utf8))
            + chunk("IEND", []))
        let cleaned = ImageMetadataScrubber.scrub(png, mimeType: "image/png")
        XCTAssertFalse(cleaned.range(of: Data("tEXt".utf8)) != nil)
        XCTAssertNotNil(cleaned.range(of: Data("IHDR".utf8)))
        XCTAssertNotNil(cleaned.range(of: Data("IEND".utf8)))

        // Minimal JPEG with APP1 (EXIF) segment.
        let app1: [UInt8] = [0xff, 0xe1, 0x00, 0x08] + Array("Exif\0\0".utf8)
        let jpeg = Data([0xff, 0xd8] + app1 + [0xff, 0xd9])
        let cleanedJPEG = ImageMetadataScrubber.scrub(jpeg, mimeType: "image/jpeg")
        XCTAssertEqual(cleanedJPEG, Data([0xff, 0xd8, 0xff, 0xd9]))

        // Scrubbed pasteboard writes omit explicit TIFF; check item.types since pb.types adds synthesized conversions.
        let pb = NSPasteboard(name: .init("net.wastu.binderclip.scrubber-test"))
        defer { pb.releaseGlobally() }
        let payload = try! ImagePayload(mimeType: "image/jpeg", data: cleanedJPEG)
        _ = ImageClipboard.write(payload, to: pb, includeTIFF: false)
        XCTAssertEqual(pb.pasteboardItems?.first?.types, [NSPasteboard.PasteboardType("public.jpeg")])
        XCTAssertEqual(pb.data(forType: NSPasteboard.PasteboardType("public.jpeg")), cleanedJPEG)
    }

    func testClipboardBridgeNotifiesOnlyWhenCleaningOrScrubbingChangesContent() {
        let pb = NSPasteboard(name: .init("net.wastu.binderclip.toast-test"))
        defer { pb.releaseGlobally() }
        let bridge = ClipboardBridge(pasteboard: pb)
        bridge.cleanLinksEnabled = true
        bridge.stripImageMetadataEnabled = true
        var linkCleaned = 0
        var imageScrubbed = 0
        bridge.onLinkCleaned = { linkCleaned += 1 }
        bridge.onImageScrubbed = { imageScrubbed += 1 }

        // Bootstrap pass stays silent; clean link stays silent.
        pb.declareTypes([.string], owner: nil)
        pb.setString("https://example.com/?utm_source=test", forType: .string)
        bridge.captureChanges()
        XCTAssertEqual(linkCleaned, 0)

        pb.declareTypes([.string], owner: nil)
        pb.setString("https://example.com/clean", forType: .string)
        bridge.captureChanges()
        XCTAssertEqual(linkCleaned, 0)

        pb.declareTypes([.string], owner: nil)
        pb.setString("https://example.com/?utm_source=test", forType: .string)
        bridge.captureChanges()
        XCTAssertEqual(linkCleaned, 1)

        // Scrubbing runs and notifies even when onLocalImage is nil.
        let app1: [UInt8] = [0xff, 0xe1, 0x00, 0x08] + Array("Exif\0\0".utf8)
        let jpegWithExif = Data([0xff, 0xd8] + app1 + [0xff, 0xd9])
        pb.declareTypes([NSPasteboard.PasteboardType("public.jpeg")], owner: nil)
        pb.setData(jpegWithExif, forType: NSPasteboard.PasteboardType("public.jpeg"))
        bridge.captureChanges()
        XCTAssertEqual(imageScrubbed, 1)

        // Already-clean JPEG fires no second toast.
        bridge.captureChanges()
        XCTAssertEqual(imageScrubbed, 1)
    }
}
