import XCTest
@testable import BinderClip

/// Counts upstream calls and can hold them back, so tests can observe caching and coalescing.
private final class CountingFileSystem: PhoneFileSystem, @unchecked Sendable {
    private let lock = NSLock()
    var files: [String: Data] = [:]
    var directories: Set<String> = [""]
    var modified: Int64 = 2_000
    var offline = false
    /// When set, calls wait here until `release()`.
    var holding = false
    private var held: [() -> Void] = []
    private(set) var counts: [String: Int] = [:]
    private(set) var reads: [(path: String, offset: UInt64, count: Int)] = []

    private func record(_ name: String, _ work: @escaping () -> Void) {
        lock.lock()
        counts[name, default: 0] += 1
        if holding { held.append(work); lock.unlock(); return }
        lock.unlock()
        work()
    }

    func count(_ name: String) -> Int { lock.lock(); defer { lock.unlock() }; return counts[name] ?? 0 }

    func release() {
        lock.lock(); let work = held; held = []; holding = false; lock.unlock()
        work.forEach { $0() }
    }

    private func attrs(_ path: String) -> Result<PhoneFileAttributes, PhoneFileError> {
        if offline { return .failure(.unreachable) }
        if directories.contains(path) { return .success(PhoneFileAttributes(isDirectory: true, size: 0, modified: 1_000)) }
        guard let data = files[path] else { return .failure(.notFound) }
        return .success(PhoneFileAttributes(isDirectory: false, size: UInt64(data.count), modified: modified))
    }

    func attributes(_ path: String, _ done: @escaping (Result<PhoneFileAttributes, PhoneFileError>) -> Void) {
        record("attributes") { done(self.attrs(path)) }
    }

    func list(_ path: String, _ done: @escaping (Result<[PhoneDirectoryEntry], PhoneFileError>) -> Void) {
        record("list") {
            if self.offline { return done(.failure(.unreachable)) }
            let children = (Array(self.directories) + Array(self.files.keys)).filter { !$0.isEmpty && PhonePath.parent($0) == path }
            done(.success(children.map { PhoneDirectoryEntry(name: PhonePath.name($0), attributes: try! self.attrs($0).get()) }))
        }
    }

    func read(_ path: String, offset: UInt64, count: Int, _ done: @escaping (Result<Data, PhoneFileError>) -> Void) {
        readWithAttributes(path, offset: offset, count: count) { done($0.map(\.0)) }
    }

    func readWithAttributes(_ path: String, offset: UInt64, count: Int,
                            _ done: @escaping (Result<(Data, PhoneFileAttributes), PhoneFileError>) -> Void) {
        lock.lock(); reads.append((path, offset, count)); lock.unlock()
        record("read") {
            if self.offline { return done(.failure(.unreachable)) }
            guard let data = self.files[path] else { return done(.failure(.notFound)) }
            let start = Int(min(offset, UInt64(data.count)))
            let bytes = data.subdata(in: start..<min(start + count, data.count))
            done(self.attrs(path).map { (bytes, $0) })
        }
    }

    func volume(_ done: @escaping (Result<PhoneVolumeStats, PhoneFileError>) -> Void) {
        record("volume") { done(self.offline ? .failure(.unreachable) : .success(PhoneVolumeStats(total: 100, free: 40))) }
    }
}

final class PhoneFilesCacheTests: XCTestCase {
    private var upstream: CountingFileSystem!
    private var directory: URL!
    private var clock = Date(timeIntervalSince1970: 1_000_000)
    private let block = 1024

    override func setUpWithError() throws {
        upstream = CountingFileSystem()
        upstream.directories = ["", "DCIM"]
        upstream.files = [
            "DCIM/photo.jpg": Data((0..<5000).map { UInt8($0 % 251) }),
            "notes.txt": Data("hello".utf8),
        ]
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhoneFilesCacheTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeCache(capacity: Int64 = 1 << 30, readahead: Int = 0) -> PhoneFilesCache {
        PhoneFilesCache(upstream: upstream, directory: directory, ttl: 5, blockBytes: block,
                        capacityBytes: capacity, readaheadBlocks: readahead, now: { [unowned self] in self.clock })
    }

    private func wait<T>(_ start: (@escaping (T) -> Void) -> Void) -> T {
        let done = expectation(description: "completion")
        var value: T?
        start { value = $0; done.fulfill() }
        wait(for: [done], timeout: 5)
        return value!
    }

    private func attributes(_ cache: PhoneFilesCache, _ path: String) -> Result<PhoneFileAttributes, PhoneFileError> {
        wait { cache.attributes(path, $0) }
    }

    private func list(_ cache: PhoneFilesCache, _ path: String) -> Result<[PhoneDirectoryEntry], PhoneFileError> {
        wait { cache.list(path, $0) }
    }

    private func read(_ cache: PhoneFilesCache, _ path: String, _ offset: UInt64, _ count: Int) -> Result<Data, PhoneFileError> {
        wait { cache.read(path, offset: offset, count: count, $0) }
    }

    private func photo(_ range: Range<Int>) -> Data { upstream.files["DCIM/photo.jpg"]!.subdata(in: range) }

    // MARK: Metadata

    func testAttributesStayFreshForTheTTL() {
        let cache = makeCache()
        XCTAssertEqual(try attributes(cache, "notes.txt").get().size, 5)
        XCTAssertEqual(try attributes(cache, "notes.txt").get().size, 5)
        XCTAssertEqual(upstream.count("attributes"), 1)
        clock += 6
        _ = attributes(cache, "notes.txt")
        XCTAssertEqual(upstream.count("attributes"), 2)
    }

    func testAListingAnswersChildLookupsIncludingMissingNames() {
        let cache = makeCache()
        XCTAssertEqual(try list(cache, "DCIM").get().map(\.name), ["photo.jpg"])
        XCTAssertEqual(try attributes(cache, "DCIM/photo.jpg").get().size, 5000)
        XCTAssertEqual(attributes(cache, "DCIM/.DS_Store"), .failure(.notFound))
        XCTAssertEqual(attributes(cache, "DCIM/._photo.jpg"), .failure(.notFound))
        XCTAssertEqual(upstream.count("attributes"), 0)
        _ = list(cache, "DCIM")
        XCTAssertEqual(upstream.count("list"), 1)
    }

    func testMissingFilesAreRememberedForTheTTL() {
        let cache = makeCache()
        XCTAssertEqual(attributes(cache, "missing"), .failure(.notFound))
        XCTAssertEqual(attributes(cache, "missing"), .failure(.notFound))
        XCTAssertEqual(upstream.count("attributes"), 1)
    }

    func testStaleMetadataIsServedWhileThePhoneIsAway() {
        let cache = makeCache()
        _ = list(cache, "DCIM")
        _ = wait { cache.volume($0) }
        upstream.offline = true
        clock += 60
        XCTAssertEqual(try list(cache, "DCIM").get().map(\.name), ["photo.jpg"])
        XCTAssertEqual(try attributes(cache, "DCIM/photo.jpg").get().size, 5000)
        XCTAssertEqual(attributes(cache, "DCIM/other.jpg"), .failure(.notFound))
        XCTAssertEqual(try wait { cache.volume($0) }.get().total, 100)
        XCTAssertEqual(list(cache, "Music"), .failure(.unreachable))
        XCTAssertEqual(attributes(cache, "notes.txt"), .failure(.unreachable))
    }

    func testVolumeStatsAreReusedBriefly() {
        let cache = makeCache()
        XCTAssertEqual(try wait { cache.volume($0) }.get().free, 40)
        clock += PhoneFilesCache.volumeTTL - 1
        _ = wait { cache.volume($0) }
        XCTAssertEqual(upstream.count("volume"), 1, "the system polls statfs constantly")
        clock += 2
        _ = wait { cache.volume($0) }
        XCTAssertEqual(upstream.count("volume"), 2)
    }

    func testConcurrentRequestsAreCoalesced() {
        let cache = makeCache()
        upstream.holding = true
        let done = expectation(description: "all")
        done.expectedFulfillmentCount = 6
        for _ in 0..<3 {
            cache.list("DCIM") { result in XCTAssertEqual(try? result.get().count, 1); done.fulfill() }
            cache.attributes("notes.txt") { result in XCTAssertEqual(try? result.get().size, 5); done.fulfill() }
        }
        // Let the cache queue register every waiter before the phone answers.
        _ = cache.cachedBytes
        upstream.release()
        wait(for: [done], timeout: 5)
        XCTAssertEqual(upstream.count("list"), 1)
        XCTAssertEqual(upstream.count("attributes"), 1)
    }

    // MARK: Content

    func testBlocksAreFetchedOnceAndReusedAcrossReads() {
        let cache = makeCache()
        XCTAssertEqual(try read(cache, "DCIM/photo.jpg", 100, 200).get(), photo(100..<300))
        XCTAssertEqual(try read(cache, "DCIM/photo.jpg", 0, 1024).get(), photo(0..<1024))
        XCTAssertEqual(upstream.count("read"), 1)
        XCTAssertEqual(upstream.reads.first?.offset, 0)
        XCTAssertEqual(upstream.reads.first?.count, block)
        XCTAssertEqual(cache.cachedBytes, Int64(block))
    }

    func testReadsSpanningBlocksAndTheTailAreJoined() {
        let cache = makeCache()
        XCTAssertEqual(try read(cache, "DCIM/photo.jpg", 1000, 2000).get(), photo(1000..<3000))
        XCTAssertEqual(try read(cache, "DCIM/photo.jpg", 4500, 4096).get(), photo(4500..<5000))
        XCTAssertEqual(try read(cache, "DCIM/photo.jpg", 6000, 10).get(), Data())
        XCTAssertEqual(upstream.reads.last?.count, 5000 - 4 * block)
    }

    func testCachedContentSurvivesTheCacheAndThePhoneGoingAway() {
        _ = read(makeCache(), "DCIM/photo.jpg", 0, 2048)
        let fresh = makeCache()
        _ = list(fresh, "DCIM")
        upstream.offline = true
        clock += 60
        XCTAssertEqual(try read(fresh, "DCIM/photo.jpg", 0, 2048).get(), photo(0..<2048))
        XCTAssertEqual(read(fresh, "DCIM/photo.jpg", 3000, 10), .failure(.unreachable))
        XCTAssertEqual(upstream.count("read"), 3) // two blocks first, then the failed one
    }

    func testAChangedFileIsNotServedFromOldBlocks() {
        let cache = makeCache()
        _ = read(cache, "DCIM/photo.jpg", 0, 100)
        upstream.files["DCIM/photo.jpg"] = Data(repeating: 7, count: 5000)
        upstream.modified = 3_000
        clock += 6
        XCTAssertEqual(try read(cache, "DCIM/photo.jpg", 0, 100).get(), Data(repeating: 7, count: 100))
        XCTAssertEqual(upstream.count("read"), 2)
    }

    func testAFileChangingMidReadIsReturnedButNotStored() {
        let cache = makeCache()
        _ = attributes(cache, "DCIM/photo.jpg")
        upstream.modified = 3_000 // the phone's copy changes after the lookup
        XCTAssertEqual(try read(cache, "DCIM/photo.jpg", 0, 10).get(), photo(0..<10))
        XCTAssertEqual(cache.cachedBytes, 0)
        XCTAssertEqual(try attributes(cache, "DCIM/photo.jpg").get().modified, 3_000)
        _ = read(cache, "DCIM/photo.jpg", 0, 10)
        XCTAssertEqual(cache.cachedBytes, Int64(block))
    }

    func testSequentialReadsFetchAhead() {
        let cache = makeCache(readahead: 2)
        _ = read(cache, "DCIM/photo.jpg", 0, 1024)
        XCTAssertEqual(upstream.count("read"), 1, "a single read is not yet sequential")
        _ = read(cache, "DCIM/photo.jpg", 1024, 1024)
        _ = cache.cachedBytes
        XCTAssertEqual(Set(upstream.reads.map(\.offset)), [0, 1024, 2048, 3072])
        _ = read(cache, "DCIM/photo.jpg", 2048, 2048)
        _ = cache.cachedBytes
        XCTAssertEqual(upstream.count("read"), 5)
    }

    func testLeastRecentlyUsedBlocksAreEvicted() {
        let cache = makeCache(capacity: 3 * 1024)
        for index in 0..<3 {
            _ = read(cache, "DCIM/photo.jpg", UInt64(index * block), 10)
            clock += 1
        }
        _ = read(cache, "DCIM/photo.jpg", 0, 10) // block 0 is now the most recent
        clock += 1
        _ = read(cache, "DCIM/photo.jpg", UInt64(3 * block), 10)
        XCTAssertLessThanOrEqual(cache.cachedBytes, 3 * 1024 / 10 * 9)
        let before = upstream.count("read")
        _ = read(cache, "DCIM/photo.jpg", 0, 10)
        XCTAssertEqual(upstream.count("read"), before, "block 0 was used recently and kept")
        _ = read(cache, "DCIM/photo.jpg", UInt64(block), 10)
        XCTAssertEqual(upstream.count("read"), before + 1, "block 1 was the oldest and evicted")
    }

    func testWipeRemovesEverything() throws {
        let cache = makeCache()
        _ = read(cache, "DCIM/photo.jpg", 0, 10)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))
        _ = wait { done in cache.wipe { done(()) } }
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertEqual(cache.cachedBytes, 0)
        upstream.offline = true
        XCTAssertEqual(attributes(cache, "notes.txt"), .failure(.unreachable))
    }

    func testCacheFilesArePrivateAndHashed() throws {
        let cache = makeCache()
        _ = read(cache, "DCIM/photo.jpg", 0, 10)
        let mode = { (url: URL) in (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) ?? 0 }
        XCTAssertEqual(try mode(directory), 0o700)
        let versions = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(versions.count, 1)
        XCTAssertEqual(versions[0].lastPathComponent.count, 64)
        XCTAssertFalse(versions[0].lastPathComponent.contains("photo"))
        XCTAssertEqual(try mode(versions[0]), 0o700)
        XCTAssertEqual(try mode(versions[0].appendingPathComponent("0")), 0o600)
    }
}
