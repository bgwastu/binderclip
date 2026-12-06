import XCTest
@testable import BinderClip

private final class FakeVolume: PhoneVolume {
    let mountPoint: URL
    private(set) var unmounted = false
    var busy = false
    private(set) var idleUnmountAttempts = 0
    init(_ mountPoint: URL) { self.mountPoint = mountPoint }
    func unmount(_ completion: (() -> Void)?) { unmounted = true; completion?() }
    func unmountIfIdle(_ completion: @escaping (Bool) -> Void) {
        idleUnmountAttempts += 1
        if !busy { unmounted = true }
        completion(!busy)
    }
}

final class PhoneFilesManagerTests: XCTestCase {
    private var base: URL!
    private var defaults: UserDefaults!
    private var suite: String!
    private var hub: PhoneFilesHub!
    private var manager: PhoneFilesManager!
    private var volumes: [FakeVolume] = []
    private var pendingMounts: [(Result<PhoneVolume, PhoneMount.MountError>) -> Void] = []
    private var holdMounts = false
    private var failMounts = false
    private let clientQueue = DispatchQueue(label: "PhoneFilesManagerTests.client")
    private let phone = Peer(id: "peer-1", name: "Pixel", endpoint: DirectEndpoint(host: "100.64.0.2", port: 1), connected: true)

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("PhoneFilesManagerTests-\(UUID().uuidString)")
        suite = "PhoneFilesManagerTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        hub = PhoneFilesHub()
        manager = makeManager()
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suite)
        PhoneMount.cleanUpLeftovers(in: base.appendingPathComponent("Volumes"))
        try? FileManager.default.removeItem(at: base)
    }

    private func makeManager() -> PhoneFilesManager {
        PhoneFilesManager(hub: hub, cacheRoot: base.appendingPathComponent("cache"),
                          volumesDirectory: base.appendingPathComponent("Volumes"), defaults: defaults,
                          mounter: { [unowned self] _, name, volumes, completion in
                              let finish = { [unowned self] in
                                  if self.failMounts { return completion(.failure(.mountFailed(1))) }
                                  let volume = FakeVolume(volumes.appendingPathComponent(name))
                                  self.volumes.append(volume)
                                  completion(.success(volume))
                              }
                              if self.holdMounts { self.pendingMounts.append({ _ in finish() }) } else { finish() }
                          })
    }

    private func start(_ peers: [Peer]) {
        let started = expectation(description: "started")
        manager.start(peers: peers) { started.fulfill() }
        wait(for: [started], timeout: 5)
    }

    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date() + 5
        while !condition() && Date() < deadline { RunLoop.current.run(until: Date() + 0.01) }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    /// Lets main-queue hops from the hub and the mounter run.
    private func settle() {
        let done = expectation(description: "settled")
        DispatchQueue.main.async { DispatchQueue.main.async { done.fulfill() } }
        wait(for: [done], timeout: 5)
    }

    @discardableResult
    private func connect(enabled: Bool) -> PhoneFilesClient {
        let client = PhoneFilesClient(queue: clientQueue) { _ in }
        hub.attach(client, peerID: phone.id)
        setState(client, enabled)
        return client
    }

    /// Delivers the phone's sharing state and waits for the manager to react.
    private func setState(_ client: PhoneFilesClient, _ enabled: Bool) {
        client.handle(["type": "fs_state", "enabled": enabled])
        clientQueue.sync {}
        XCTAssertEqual(client.reportedState, enabled)
        settle()
    }

    func testMountsOnlyWhenShownAndShared() {
        start([phone])
        connect(enabled: true)
        XCTAssertTrue(volumes.isEmpty, "not shown yet")
        manager.setShown(true, peerID: phone.id)
        settle()
        XCTAssertEqual(volumes.count, 1)
        XCTAssertEqual(manager.mountPoint(phone.id)?.lastPathComponent, "Pixel")
        manager.setShown(false, peerID: phone.id)
        XCTAssertTrue(volumes[0].unmounted)
        XCTAssertNil(manager.mountPoint(phone.id))
    }

    func testAnAwayPhoneKeepsItsVolumeButOneThatStopsSharingLosesIt() {
        start([phone])
        manager.setShown(true, peerID: phone.id)
        let client = connect(enabled: true)
        XCTAssertEqual(volumes.count, 1)
        hub.detach(client, peerID: phone.id)
        settle()
        XCTAssertFalse(volumes[0].unmounted, "the phone is just away")
        let back = connect(enabled: true)
        XCTAssertEqual(volumes.count, 1, "no second mount on reconnect")
        setState(back, false)
        XCTAssertTrue(volumes[0].unmounted)
        setState(back, true)
        XCTAssertEqual(volumes.count, 2)
    }

    func testTheChoiceIsRememberedAcrossLaunches() {
        manager.setShown(true, peerID: phone.id)
        manager = makeManager()
        start([phone])
        XCTAssertTrue(manager.isShown(phone.id))
        connect(enabled: true)
        XCTAssertEqual(volumes.count, 1)
    }

    func testUnpairingUnmountsAndDeletesTheCache() throws {
        start([phone])
        manager.setShown(true, peerID: phone.id)
        connect(enabled: true)
        let cache = base.appendingPathComponent("cache").appendingPathComponent(PhoneFilesManager.cacheName(phone.id))
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        manager.updatePeers([])
        XCTAssertTrue(volumes[0].unmounted)
        XCTAssertFalse(manager.isShown(phone.id))
        waitUntil { !FileManager.default.fileExists(atPath: cache.path) }
    }

    func testLaunchDeletesCachesOfPhonesNoLongerPaired() throws {
        let root = base.appendingPathComponent("cache")
        let kept = root.appendingPathComponent(PhoneFilesManager.cacheName(phone.id))
        let orphan = root.appendingPathComponent(PhoneFilesManager.cacheName("someone-else"))
        try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: orphan, withIntermediateDirectories: true)
        start([phone])
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
        XCTAssertFalse(PhoneFilesManager.cacheName(phone.id).contains(phone.id))
    }

    func testAMountFinishingAfterTheUserHidesThePhoneIsUndone() {
        start([phone])
        holdMounts = true
        manager.setShown(true, peerID: phone.id)
        connect(enabled: true)
        manager.setShown(false, peerID: phone.id)
        pendingMounts.forEach { $0(.failure(.timedOut)) }
        settle()
        XCTAssertEqual(volumes.count, 1)
        XCTAssertTrue(volumes[0].unmounted)
        XCTAssertNil(manager.mountPoint(phone.id))
    }

    func testFailedMountsAreRetriedOnTheNextChange() {
        start([phone])
        failMounts = true
        manager.setShown(true, peerID: phone.id)
        let client = connect(enabled: true)
        XCTAssertTrue(volumes.isEmpty)
        failMounts = false
        hub.detach(client, peerID: phone.id)
        connect(enabled: true)
        XCTAssertEqual(volumes.count, 1)
    }

    func testStatusTellsTheMenuWhatIsHappening() {
        start([phone])
        var changes = 0
        manager.onChange = { changes += 1 }
        XCTAssertEqual(manager.status(phone.id), .hidden)
        manager.setShown(true, peerID: phone.id)
        XCTAssertEqual(manager.status(phone.id), .waiting)
        let client = connect(enabled: false)
        XCTAssertEqual(manager.status(phone.id), .notSharing)
        holdMounts = true
        setState(client, true)
        XCTAssertEqual(manager.status(phone.id), .mounting)
        pendingMounts.forEach { $0(.failure(.timedOut)) }
        settle()
        guard case .mounted(let url)? = Optional(manager.status(phone.id)) else { return XCTFail("not mounted") }
        XCTAssertEqual(url.lastPathComponent, "Pixel")
        let before = changes
        XCTAssertGreaterThanOrEqual(before, 4, "each step notifies the menu")
        manager.setShown(false, peerID: phone.id)
        XCTAssertEqual(manager.status(phone.id), .hidden)
        XCTAssertGreaterThan(changes, before)
    }

    func testAFailedMountIsReported() {
        start([phone])
        failMounts = true
        manager.setShown(true, peerID: phone.id)
        connect(enabled: true)
        XCTAssertEqual(manager.status(phone.id), .failed)
        manager.setShown(false, peerID: phone.id)
        XCTAssertEqual(manager.status(phone.id), .hidden)
    }

    func testShutdownUnmountsEverything() {
        start([phone])
        manager.setShown(true, peerID: phone.id)
        connect(enabled: true)
        let finished = expectation(description: "clean shutdown")
        manager.shutdown { finished.fulfill() }
        wait(for: [finished], timeout: 5)
        XCTAssertTrue(volumes[0].unmounted)
    }

    func testShutdownWaitsForAnInProgressMountToBeRemoved() {
        start([phone])
        holdMounts = true
        manager.setShown(true, peerID: phone.id)
        connect(enabled: true)
        let finished = expectation(description: "clean shutdown")
        var stopped = false
        manager.shutdown {
            stopped = true
            finished.fulfill()
        }
        settle()
        XCTAssertFalse(stopped)
        pendingMounts.removeFirst()(.failure(.timedOut))
        wait(for: [finished], timeout: 5)
        XCTAssertEqual(volumes.count, 1)
        XCTAssertTrue(volumes.first?.unmounted == true)
        XCTAssertNil(manager.mountPoint(phone.id))
    }

    func testRenameWaitsForTheOpenVolumeAndMountsTheLatestName() {
        start([phone])
        manager.setShown(true, peerID: phone.id)
        connect(enabled: true)
        let original = volumes[0]
        original.busy = true
        var renamed = phone
        renamed.name = "First Name"
        manager.updatePeers([renamed])
        settle()
        XCTAssertEqual(original.idleUnmountAttempts, 1)
        XCTAssertFalse(original.unmounted)
        XCTAssertEqual(manager.mountPoint(phone.id)?.lastPathComponent, "Pixel")

        renamed.name = "New Name"
        manager.updatePeers([renamed])
        original.busy = false
        waitUntil { manager.mountPoint(phone.id)?.lastPathComponent == "New Name" }
        XCTAssertTrue(original.unmounted)
        XCTAssertEqual(volumes.count, 2)
    }

    func testRenameKeepsTheMountedPhoneAvailableFromCacheWhenItIsAway() {
        start([phone])
        manager.setShown(true, peerID: phone.id)
        let client = connect(enabled: true)
        hub.detach(client, peerID: phone.id)
        settle()

        var renamed = phone
        renamed.name = "Away Phone"
        manager.updatePeers([renamed])
        waitUntil { manager.mountPoint(phone.id)?.lastPathComponent == "Away Phone" }
        XCTAssertTrue(volumes[0].unmounted)
        XCTAssertEqual(volumes.count, 2)
        XCTAssertFalse(hub.isAvailable(phone.id))
    }

    func testRenameRemountsTheRealVolumeAfterTheFileCloses() throws {
        guard ProcessInfo.processInfo.environment["BINDERCLIP_NFS_MOUNT_TEST"] == "1" else {
            throw XCTSkip("Set BINDERCLIP_NFS_MOUNT_TEST=1 to mount through the kernel NFS client")
        }
        let source = base.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let content = Data("read across a rename".utf8)
        try content.write(to: source.appendingPathComponent("example.txt"))
        manager = PhoneFilesManager(hub: hub, cacheRoot: base.appendingPathComponent("cache"),
                                   volumesDirectory: base.appendingPathComponent("Volumes"), defaults: defaults,
                                   mounter: { _, name, volumes, done in
                                       PhoneMount.mount(fileSystem: LocalFolderFileSystem(root: source),
                                                        name: name, volumes: volumes) { done($0.map { $0 as PhoneVolume }) }
                                   })
        start([phone])
        manager.setShown(true, peerID: phone.id)
        connect(enabled: true)
        waitUntil { manager.mountPoint(phone.id) != nil }
        let original = try XCTUnwrap(manager.mountPoint(phone.id))
        let file = try FileHandle(forReadingFrom: original.appendingPathComponent("example.txt"))
        defer { try? file.close() }

        var renamed = phone
        renamed.name = "Renamed Phone"
        manager.updatePeers([renamed])
        settle()
        XCTAssertEqual(try file.readToEnd(), content)
        XCTAssertEqual(manager.mountPoint(phone.id), original)
        try file.close()

        waitUntil { manager.mountPoint(phone.id)?.lastPathComponent == renamed.name }
        let newMount = try XCTUnwrap(manager.mountPoint(phone.id))
        XCTAssertFalse(PhoneMount.isMountPoint(original))
        XCTAssertEqual(try Data(contentsOf: newMount.appendingPathComponent("example.txt")), content)
        let stopped = expectation(description: "unmounted the replacement")
        manager.shutdown { stopped.fulfill() }
        wait(for: [stopped], timeout: 5)
        XCTAssertFalse(PhoneMount.isMountPoint(newMount))
    }
}
