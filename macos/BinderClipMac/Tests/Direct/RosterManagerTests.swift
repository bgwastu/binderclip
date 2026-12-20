import XCTest
@testable import BinderClip

final class RosterManagerTests: XCTestCase {
    private func isolatedManager() -> RosterManager {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("binderclip-roster-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let defaults = UserDefaults(suiteName: "binderclip-test-\(UUID().uuidString)")!
        return RosterManager(stateDirectory: directory, defaults: defaults)
    }

    func testLegacySharedKeyIsRetired() throws {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let key = RosterManager(stateDirectory: root, defaults: defaults).groupKey
        let peers = ["a", "b"].map { Peer(id: $0, name: $0, endpoint: .init(host: "test", port: 1), connected: false) }
        defaults.set(try JSONEncoder().encode(peers), forKey: "peers")
        let migrated = RosterManager(stateDirectory: root, defaults: defaults)
        XCTAssertTrue(migrated.peers.isEmpty)
        XCTAssertFalse(migrated.groupKey == key)
    }

    func testRemovePeerDoesNotBlockReAdd() {
        let manager = isolatedManager()
        manager.clearPairingState()
        let peer1 = Peer(id: "device-aaa", name: "Pixel 8", endpoint: DirectEndpoint(host: "192.168.1.100", port: 39421), connected: true, platform: "Android")
        let peer2 = Peer(id: "device-bbb", name: "Galaxy S24", endpoint: DirectEndpoint(host: "192.168.1.101", port: 39421), connected: true, platform: "Android")

        XCTAssertTrue(manager.addOrUpdatePeer(peer1))
        XCTAssertFalse(manager.shouldAcceptPeer(peer2.id, isPairingScan: true))
        XCTAssertFalse(manager.addOrUpdatePeer(peer2))
        XCTAssertEqual(manager.peers.count, 1)

        manager.removePeer(id: "device-aaa")
        XCTAssertNil(manager.peers["device-aaa"])
        XCTAssertTrue(manager.shouldAcceptPeer(peer1.id, isPairingScan: true))
        XCTAssertTrue(manager.addOrUpdatePeer(peer1))
        XCTAssertNotNil(manager.peers["device-aaa"])
        XCTAssertNil(manager.peers["device-bbb"])
    }

    func testForgetPeerRejectsReconnectUntilPairingScan() {
        let manager = isolatedManager()
        let peer = Peer(id: "phone-1", name: "Pixel", endpoint: DirectEndpoint(host: "192.168.1.8", port: 39421), connected: true, platform: "Android")
        XCTAssertTrue(manager.addOrUpdatePeer(peer))
        manager.forgetPeer(id: "phone-1")
        XCTAssertNil(manager.peers["phone-1"])
        XCTAssertFalse(manager.shouldAcceptPeer("phone-1", isPairingScan: false))
        XCTAssertTrue(manager.shouldAcceptPeer("phone-1", isPairingScan: true))
        XCTAssertTrue(manager.shouldAcceptPeer("phone-1", isPairingScan: false))
    }

    func testMarkAllDisconnectedClearsLivePresence() {
        let manager = isolatedManager()
        manager.clearPairingState()
        let peer = Peer(id: "device-aaa", name: "Pixel 8", endpoint: DirectEndpoint(host: "192.168.1.100", port: 39421), connected: true, platform: "Android")
        XCTAssertTrue(manager.addOrUpdatePeer(peer))
        XCTAssertTrue(manager.peers["device-aaa"]?.connected == true)
        manager.markAllDisconnected()
        XCTAssertFalse(manager.peers["device-aaa"]?.connected ?? true)
        XCTAssertNotNil(manager.peers["device-aaa"])
    }

    func testRotateGroupKeyClearsPeersAndChangesKey() {
        let manager = isolatedManager()
        let peer = Peer(id: "device-xyz", name: "Tablet", endpoint: DirectEndpoint(host: "192.168.1.75", port: 39421), connected: true, platform: "Android")
        _ = manager.addOrUpdatePeer(peer)

        let oldKey = manager.groupKey
        let newKey = manager.rotateGroupKey()

        XCTAssertNotEqual(oldKey, newKey)
        XCTAssertTrue(manager.peers.isEmpty)
    }

    func testRenamePeerUpdatesStoredName() {
        let manager = isolatedManager()
        let peer = Peer(id: "phone-1", name: "Pixel", endpoint: DirectEndpoint(host: "192.168.1.8", port: 39421), connected: true, platform: "Android")
        XCTAssertTrue(manager.addOrUpdatePeer(peer))
        XCTAssertTrue(manager.renamePeer(id: "phone-1", newName: "Kitchen"))
        XCTAssertEqual(manager.peers["phone-1"]?.name, "Kitchen")
        XCTAssertFalse(manager.renamePeer(id: "phone-1", newName: "   "))
        XCTAssertEqual(manager.peers["phone-1"]?.name, "Kitchen")
    }

    func testRotateGroupKeyDoesNotTouchApplicationSupportSecrets() {
        let live = PrivateStateStore.applicationSupportDirectory().appendingPathComponent("direct-secrets.json")
        let before = try? Data(contentsOf: live)
        _ = isolatedManager().rotateGroupKey()
        let after = try? Data(contentsOf: live)
        XCTAssertEqual(before, after)
    }
}
