import XCTest
@testable import BinderClip

final class HotspotJoinTests: XCTestCase {
    func testProfileValidation() {
        func wire(_ name: String, _ password: String) -> String {
            Data(name.utf8).base64EncodedString() + ":" + Data(password.utf8).base64EncodedString()
        }
        let secret = UUID().uuidString
        XCTAssertEqual(HotspotProfile(wire(" My 📱 ", secret))?.network, " My 📱 ")
        for invalid in [wire("", secret), wire("-flag", secret), wire("Phone", "short"),
                        wire("Phone", secret + "\n"), "invalid", "off"] {
            XCTAssertTrue(HotspotProfile(invalid) == nil)
        }
    }

    func testJoinUsesStandardInputOnlyForExplicitPassword() throws {
        let plain = HotspotJoin.joinCommand("en0", "Phone", nil)
        XCTAssertEqual(plain.arguments, ["-setairportnetwork", "en0", "Phone"])
        let value = Data(UUID().uuidString.utf8)
        let secured = HotspotJoin.joinCommand("en0", "Phone", value)
        XCTAssertEqual(secured.arguments, ["-setairportnetwork", "en0", "Phone", "-"])
        let pipe = try XCTUnwrap(secured.standardInput as? Pipe)
        XCTAssertTrue(pipe.fileHandleForReading.readDataToEndOfFile() == value + Data([10]))
    }

    func testOnlySavedEntriesPreservingSpaces() {
        XCTAssertEqual(HotspotJoin.parseNetworks("Networks:\n\tPhone Wifi\n\t 家 \n"), ["Phone Wifi", " 家 "])
        XCTAssertTrue(HotspotJoin.parseNetworks("Command failed").isEmpty)
    }

    func testRetryCeilingAndWiFiGuards() {
        XCTAssertEqual([15, 30, 60, 120, 240, 300].map(HotspotJoin.nextDelay), [30, 60, 120, 240, 300, 300])
        XCTAssertTrue(HotspotJoin.canAttempt(powered: true, active: true, associated: false, saved: true))
        XCTAssertFalse(HotspotJoin.canAttempt(powered: false, active: true, associated: false, saved: true))
        XCTAssertFalse(HotspotJoin.canAttempt(powered: true, active: true, associated: true, saved: true))
        XCTAssertFalse(HotspotJoin.canAttempt(powered: true, active: true, associated: false, saved: false))
        XCTAssertFalse(HotspotJoin.canAttempt(powered: true, active: false, associated: false, saved: true))
    }

    func testDefaultOffAndUnpairClearsSelection() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let join = HotspotJoin(defaults: defaults)
        XCTAssertNil(join.peerID)
        join.select(peer: "phone", network: "Test")
        join.stop()
        XCTAssertEqual(HotspotJoin(defaults: defaults).peerID, "phone")
        join.update(peers: [])
        XCTAssertNil(join.peerID)
    }
}
