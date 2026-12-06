import CryptoKit
import Foundation

/// Sits between the NFS server and one phone. It keeps Finder responsive and lets browsed folders
/// survive the phone going away:
///
/// - Metadata (listings and attributes) is fresh for `ttl`. A listing also answers attribute
///   lookups for its children, including "no such file", which covers Finder's constant `.DS_Store`
///   and `._name` probes. When the phone is unreachable, stale metadata is served instead.
/// - File content is kept on disk in fixed-size blocks, keyed by path, size and modification time,
///   so a changed file never serves old bytes. Sequential reads fetch the next blocks ahead.
///   The least recently used blocks are evicted beyond `capacityBytes`.
///
/// Identical requests in flight are coalesced. Never logs paths or names; the on-disk layout uses
/// only hashes.
final class PhoneFilesCache: PhoneFileSystem, @unchecked Sendable {
    let directory: URL
    private let upstream: PhoneFileSystem
    private let ttl: TimeInterval
    private let blockBytes: Int
    private let capacityBytes: Int64
    private let readaheadBlocks: Int
    private let now: () -> Date
    private let queue = DispatchQueue(label: "net.wastu.binderclip.phone-files.cache", qos: .userInitiated)
    private let fileManager = FileManager()

    private struct Stamped<Value> {
        let value: Value
        let at: Date
    }

    private struct Version: Hashable {
        let path: String
        let size: UInt64
        let modified: Int64

        var key: String {
            var hash = SHA256()
            hash.update(data: Data(path.utf8))
            hash.update(data: Data("\u{0}\(size)\u{0}\(modified)".utf8))
            return hash.finalize().map { String(format: "%02x", $0) }.joined()
        }
    }

    private struct Block: Hashable {
        let version: Version
        let index: UInt64
    }

    private struct Stored {
        var bytes: Int64
        var used: Date
    }

    private var attributeCache: [String: Stamped<Result<PhoneFileAttributes, PhoneFileError>>] = [:]
    private var listingCache: [String: Stamped<[PhoneDirectoryEntry]>] = [:]
    private var lastVolume: PhoneVolumeStats?
    private var lastVolumeAt = Date.distantPast
    /// Volume stats are polled constantly by the system (statfs), and free space changes slowly.
    static let volumeTTL: TimeInterval = 30
    private var pendingAttributes: [String: [(Result<PhoneFileAttributes, PhoneFileError>) -> Void]] = [:]
    private var pendingListings: [String: [(Result<[PhoneDirectoryEntry], PhoneFileError>) -> Void]] = [:]
    private var pendingBlocks: [Block: [(Result<Data, PhoneFileError>) -> Void]] = [:]
    /// The last block each path was read up to, to recognise sequential reads.
    private var readPositions: [String: UInt64] = [:]
    /// Relative block file path ("<version>/<index>") to its size and last use.
    private var stored: [String: Stored] = [:]
    private var storedBytes: Int64 = 0
    private var indexed = false
    /// Bumped by `wipe`, so fetches that were in flight never repopulate the cache.
    private var epoch = 0

    init(upstream: PhoneFileSystem, directory: URL, ttl: TimeInterval = 5, blockBytes: Int = 1 << 20,
         capacityBytes: Int64 = 2 << 30, readaheadBlocks: Int = 2, now: @escaping () -> Date = Date.init) {
        precondition(blockBytes > 0 && blockBytes <= PhoneFilesProtocol.maximumReadBytes)
        self.upstream = upstream
        self.directory = directory
        self.ttl = ttl
        self.blockBytes = blockBytes
        self.capacityBytes = capacityBytes
        self.readaheadBlocks = readaheadBlocks
        self.now = now
    }

    /// Total bytes of cached content, for tests and diagnostics.
    var cachedBytes: Int64 { queue.sync { indexIfNeeded(); return storedBytes } }

    /// Forgets everything and deletes this phone's cache directory.
    func wipe(_ done: (() -> Void)? = nil) {
        queue.async {
            self.epoch += 1
            self.attributeCache.removeAll()
            self.listingCache.removeAll()
            self.lastVolume = nil
            self.readPositions.removeAll()
            self.stored.removeAll()
            self.storedBytes = 0
            self.indexed = true
            try? self.fileManager.removeItem(at: self.directory)
            done?()
        }
    }

    // MARK: Metadata

    func attributes(_ path: String, _ done: @escaping (Result<PhoneFileAttributes, PhoneFileError>) -> Void) {
        queue.async {
            if let answer = self.cachedAttributes(path, allowStale: false) { return done(answer) }
            let first = self.pendingAttributes[path] == nil
            self.pendingAttributes[path, default: []].append(done)
            guard first else { return }
            let epoch = self.epoch
            self.upstream.attributes(path) { result in
                self.queue.async {
                    var answer = result
                    if epoch == self.epoch {
                        switch result {
                        case .success, .failure(.notFound):
                            self.attributeCache[path] = Stamped(value: result, at: self.now())
                        case .failure(.unreachable):
                            if let stale = self.cachedAttributes(path, allowStale: true) { answer = stale }
                        case .failure:
                            break
                        }
                    }
                    for waiter in self.pendingAttributes.removeValue(forKey: path) ?? [] { waiter(answer) }
                }
            }
        }
    }

    func list(_ path: String, _ done: @escaping (Result<[PhoneDirectoryEntry], PhoneFileError>) -> Void) {
        queue.async {
            if let listing = self.listingCache[path], self.isFresh(listing.at) { return done(.success(listing.value)) }
            let first = self.pendingListings[path] == nil
            self.pendingListings[path, default: []].append(done)
            guard first else { return }
            let epoch = self.epoch
            self.upstream.list(path) { result in
                self.queue.async {
                    var answer = result
                    if epoch == self.epoch {
                        switch result {
                        case .success(let entries):
                            let at = self.now()
                            self.listingCache[path] = Stamped(value: entries, at: at)
                            for entry in entries {
                                guard let child = PhonePath.child(path, entry.name) else { continue }
                                self.attributeCache[child] = Stamped(value: .success(entry.attributes), at: at)
                            }
                        case .failure(.unreachable):
                            if let stale = self.listingCache[path] { answer = .success(stale.value) }
                        case .failure(.notFound), .failure(.notDirectory):
                            self.listingCache[path] = nil
                        case .failure:
                            break
                        }
                    }
                    for waiter in self.pendingListings.removeValue(forKey: path) ?? [] { waiter(answer) }
                }
            }
        }
    }

    func volume(_ done: @escaping (Result<PhoneVolumeStats, PhoneFileError>) -> Void) {
        queue.async {
            if let stats = self.lastVolume, self.now().timeIntervalSince(self.lastVolumeAt) < Self.volumeTTL {
                return done(.success(stats))
            }
            self.fetchVolume(done)
        }
    }

    private func fetchVolume(_ done: @escaping (Result<PhoneVolumeStats, PhoneFileError>) -> Void) {
        upstream.volume { result in
            self.queue.async {
                switch result {
                case .success(let stats): self.lastVolume = stats; self.lastVolumeAt = self.now(); done(result)
                case .failure(.unreachable) where self.lastVolume != nil: done(.success(self.lastVolume!))
                case .failure: done(result)
                }
            }
        }
    }

    /// Answers from the attribute cache or, failing that, from the parent's listing.
    private func cachedAttributes(_ path: String, allowStale: Bool) -> Result<PhoneFileAttributes, PhoneFileError>? {
        if let entry = attributeCache[path], allowStale || isFresh(entry.at) { return entry.value }
        guard !path.isEmpty, let listing = listingCache[PhonePath.parent(path)], allowStale || isFresh(listing.at) else { return nil }
        let name = PhonePath.name(path)
        if let entry = listing.value.first(where: { $0.name == name }) { return .success(entry.attributes) }
        return .failure(.notFound)
    }

    private func isFresh(_ at: Date) -> Bool { now().timeIntervalSince(at) < ttl }

    /// Forgets what is known about `path`, after the phone reported a different version of it.
    private func invalidate(_ path: String, with attributes: PhoneFileAttributes) {
        attributeCache[path] = Stamped(value: .success(attributes), at: now())
        listingCache[PhonePath.parent(path)] = nil
    }

    // MARK: Content

    func read(_ path: String, offset: UInt64, count: Int, _ done: @escaping (Result<Data, PhoneFileError>) -> Void) {
        guard count > 0 else { return done(.success(Data())) }
        attributes(path) { result in
            switch result {
            case .failure(let error): done(.failure(error))
            case .success(let attributes):
                guard !attributes.isDirectory else { return done(.failure(.isDirectory)) }
                self.queue.async { self.read(Version(path: path, size: attributes.size, modified: attributes.modified),
                                             offset: offset, count: count, done) }
            }
        }
    }

    func readWithAttributes(_ path: String, offset: UInt64, count: Int,
                            _ done: @escaping (Result<(Data, PhoneFileAttributes), PhoneFileError>) -> Void) {
        read(path, offset: offset, count: count) { result in
            switch result {
            case .failure(let error): done(.failure(error))
            case .success(let data):
                self.attributes(path) { attributes in done(attributes.map { (data, $0) }) }
            }
        }
    }

    /// On the queue. Gathers the blocks covering the range, fetching any that are missing.
    private func read(_ version: Version, offset: UInt64, count: Int, _ done: @escaping (Result<Data, PhoneFileError>) -> Void) {
        guard offset < version.size else { return done(.success(Data())) }
        let end = min(version.size, offset + UInt64(count))
        let size = UInt64(blockBytes)
        let first = offset / size, last = (end - 1) / size
        let sequential = readPositions[version.path].map { first == $0 || first == $0 + 1 } ?? false
        if readPositions.count > 256 { readPositions.removeAll() }
        readPositions[version.path] = last

        var parts = [Data?](repeating: nil, count: Int(last - first + 1))
        var remaining = parts.count
        var failure: PhoneFileError?
        for index in first...last {
            block(Block(version: version, index: index)) { result in
                switch result {
                case .success(let data): parts[Int(index - first)] = data
                case .failure(let error): failure = failure ?? error
                }
                remaining -= 1
                guard remaining == 0 else { return }
                if let failure { return done(.failure(failure)) }
                var joined = Data(capacity: Int(end - offset))
                for part in parts { joined.append(part ?? Data()) }
                let skip = Int(offset - first * size)
                let wanted = Int(end - offset)
                guard joined.count > skip else { return done(.success(Data())) }
                done(.success(joined.subdata(in: skip..<min(joined.count, skip + wanted))))
            }
        }
        if sequential && readaheadBlocks > 0 {
            let lastBlock = (version.size - 1) / size
            if last < lastBlock {
                for index in (last + 1)...min(lastBlock, last + UInt64(readaheadBlocks)) {
                    block(Block(version: version, index: index), background: true) { _ in }
                }
            }
        }
    }

    /// On the queue; completes on the queue. Loads one block from disk or from the phone.
    private func block(_ block: Block, background: Bool = false, _ done: @escaping (Result<Data, PhoneFileError>) -> Void) {
        let name = relativeName(block)
        if let data = loadBlock(name) { return done(.success(data)) }
        let first = pendingBlocks[block] == nil
        pendingBlocks[block, default: []].append(done)
        guard first else { return }
        let start = block.index * UInt64(blockBytes)
        let length = Int(min(UInt64(blockBytes), block.version.size - start))
        let epoch = self.epoch
        let fetch = background ? upstream.prefetch : upstream.readWithAttributes
        fetch(block.version.path, start, length) { result in
            self.queue.async {
                var answer: Result<Data, PhoneFileError>
                switch result {
                case .failure(let error):
                    answer = .failure(error)
                case .success(let (data, attributes)):
                    answer = .success(data)
                    let current = Version(path: block.version.path, size: attributes.size, modified: attributes.modified)
                    if epoch != self.epoch {
                        break
                    } else if current != block.version {
                        self.invalidate(block.version.path, with: attributes)
                    } else if data.count == length {
                        self.storeBlock(name, data)
                    }
                }
                for waiter in self.pendingBlocks.removeValue(forKey: block) ?? [] { waiter(answer) }
            }
        }
    }

    private func relativeName(_ block: Block) -> String { block.version.key + "/" + String(block.index) }

    private func loadBlock(_ name: String) -> Data? {
        indexIfNeeded()
        guard stored[name] != nil else { return nil }
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else {
            forget(name)
            return nil
        }
        stored[name]?.used = now()
        return data
    }

    private func storeBlock(_ name: String, _ data: Data) {
        indexIfNeeded()
        let url = directory.appendingPathComponent(name)
        let folder = url.deletingLastPathComponent()
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
            try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            let temporary = folder.appendingPathComponent(".\(UUID().uuidString)")
            guard fileManager.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
            if fileManager.fileExists(atPath: url.path) { try? fileManager.removeItem(at: url) }
            try fileManager.moveItem(at: temporary, to: url)
        } catch {
            return
        }
        if let previous = stored[name] { storedBytes -= previous.bytes }
        stored[name] = Stored(bytes: Int64(data.count), used: now())
        storedBytes += Int64(data.count)
        evictIfNeeded()
    }

    private func forget(_ name: String) {
        guard let entry = stored.removeValue(forKey: name) else { return }
        storedBytes -= entry.bytes
        let url = directory.appendingPathComponent(name)
        try? fileManager.removeItem(at: url)
        let folder = url.deletingLastPathComponent()
        if (try? fileManager.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
            try? fileManager.removeItem(at: folder)
        }
    }

    /// Evicts the least recently used blocks down to 90% of the capacity.
    private func evictIfNeeded() {
        guard storedBytes > capacityBytes else { return }
        let target = capacityBytes / 10 * 9
        for (name, _) in stored.sorted(by: { $0.value.used < $1.value.used }) {
            guard storedBytes > target else { break }
            forget(name)
        }
    }

    /// Learns what an earlier run left on disk, using file dates as the last use.
    private func indexIfNeeded() {
        guard !indexed else { return }
        indexed = true
        guard let versions = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return }
        for version in versions {
            let folder = directory.appendingPathComponent(version)
            guard let blocks = try? fileManager.contentsOfDirectory(atPath: folder.path) else { continue }
            for block in blocks {
                let url = folder.appendingPathComponent(block)
                guard !block.hasPrefix("."), UInt64(block) != nil,
                      let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                      let size = values.fileSize else {
                    try? fileManager.removeItem(at: url)
                    continue
                }
                let name = version + "/" + block
                stored[name] = Stored(bytes: Int64(size), used: values.contentModificationDate ?? .distantPast)
                storedBytes += Int64(size)
            }
        }
        evictIfNeeded()
    }
}
