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

    func testOfflineRecoveryCanJoinImmediatelyWhenVisible() {
        func allowed(powered: Bool = true, active: Bool = true,
                     visible: Bool = true, joined: Bool = false) -> Bool {
            HotspotJoin.canAttempt(powered: powered,
                                   active: active, visible: visible, alreadyJoined: joined)
        }
        XCTAssertTrue(allowed())
        XCTAssertFalse(allowed(visible: false))
        XCTAssertFalse(allowed(powered: false))
        XCTAssertFalse(allowed(active: false))
        XCTAssertFalse(allowed(joined: true))
        XCTAssertEqual([15, 30, 60, 120, 240, 300].map(HotspotJoin.nextDelay), [30, 60, 120, 240, 300, 300])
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
