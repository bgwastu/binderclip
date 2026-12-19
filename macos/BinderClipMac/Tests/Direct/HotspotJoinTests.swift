import XCTest
@testable import BinderClip

final class HotspotJoinTests: XCTestCase {
    func testOnlySavedEntriesPreservingSpaces() {
        XCTAssertEqual(HotspotJoin.parseNetworks("Networks:\n\tPhone Wifi\n\t 家 \n"), ["Phone Wifi", " 家 "])
        XCTAssertTrue(HotspotJoin.parseNetworks("Command failed").isEmpty)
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
