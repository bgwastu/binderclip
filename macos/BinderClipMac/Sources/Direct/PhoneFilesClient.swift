import Foundation

/// Asks one connected phone for files over its WebSocket session. Each request completes exactly once:
/// with the phone's answer, `.io` on a malformed reply, or `.unreachable` on timeout or disconnect.
/// Reads are windowed so file data never crowds out heartbeats or clipboard frames.
final class PhoneFilesClient: PhoneFileSystem, @unchecked Sendable {
    private enum Request {
        case list([PhoneDirectoryEntry], (Result<[PhoneDirectoryEntry], PhoneFileError>) -> Void)
        case stat((Result<PhoneFileAttributes, PhoneFileError>) -> Void)
        case volume((Result<PhoneVolumeStats, PhoneFileError>) -> Void)
        case read(Read)
    }

    private struct Read {
        let path: String
        let offset: UInt64
        let count: Int
        var data = Data()
        let done: (Result<(Data, PhoneFileAttributes), PhoneFileError>) -> Void
    }

    private struct Pending {
        var request: Request
        var timeout: DispatchWorkItem?
    }

    private let queue: DispatchQueue
    private let timeout: TimeInterval
    private let windowBytes: Int
    private let sendText: ([String: Any]) -> Void
    private var pending: [UUID: Pending] = [:]
    private var waitingReads: [(UUID, Read)] = []
    private var bytesInFlight = 0
    private var closed = false
    private let stateLock = NSLock()
    private var enabledValue: Bool?

    /// The phone's latest `fs_state`: sharing is turned on there and storage access is granted.
    var isEnabled: Bool { reportedState == true }

    /// nil until the phone has sent its first `fs_state`, so a fresh session is not mistaken for
    /// one where the phone turned sharing off.
    var reportedState: Bool? {
        stateLock.lock(); defer { stateLock.unlock() }
        return enabledValue
    }
    var onStateChange: ((Bool) -> Void)?

    init(queue: DispatchQueue = DispatchQueue(label: "net.wastu.binderclip.phone-files", qos: .userInitiated),
         timeout: TimeInterval = 10, windowBytes: Int = PhoneFilesProtocol.maximumReadBytes,
         sendText: @escaping ([String: Any]) -> Void) {
        self.queue = queue
        self.timeout = timeout
        self.windowBytes = windowBytes
        self.sendText = sendText
    }

    // MARK: PhoneFileSystem

    func attributes(_ path: String, _ done: @escaping (Result<PhoneFileAttributes, PhoneFileError>) -> Void) {
        start(.stat(done), ["type": "fs_stat", "path": path], path: path)
    }

    func list(_ path: String, _ done: @escaping (Result<[PhoneDirectoryEntry], PhoneFileError>) -> Void) {
        start(.list([], done), ["type": "fs_list", "path": path], path: path)
    }

    func volume(_ done: @escaping (Result<PhoneVolumeStats, PhoneFileError>) -> Void) {
        start(.volume(done), ["type": "fs_volume"], path: "")
    }

    func read(_ path: String, offset: UInt64, count: Int, _ done: @escaping (Result<Data, PhoneFileError>) -> Void) {
        readWithAttributes(path, offset: offset, count: count) { done($0.map(\.0)) }
    }

    func readWithAttributes(_ path: String, offset: UInt64, count: Int,
                            _ done: @escaping (Result<(Data, PhoneFileAttributes), PhoneFileError>) -> Void) {
        queue.async {
            guard !self.closed else { return done(.failure(.unreachable)) }
            guard PhonePath.isValid(path), (1...PhoneFilesProtocol.maximumReadBytes).contains(count) else {
                return done(.failure(.invalid))
            }
            self.waitingReads.append((UUID(), Read(path: path, offset: offset, count: count, done: done)))
            self.pumpReads()
        }
    }

    // MARK: Session events

    func handle(_ json: [String: Any]) {
        queue.async { self.handleLocked(json) }
    }

    func handleFrame(_ data: Data) {
        queue.async { self.handleFrameLocked(data) }
    }

    /// Fails everything still pending; later requests fail immediately.
    func close() {
        queue.async {
            guard !self.closed else { return }
            self.closed = true
            self.setEnabled(false)
            let requests = self.pending.values.map(\.request) + self.waitingReads.map { Request.read($0.1) }
            self.pending.values.forEach { $0.timeout?.cancel() }
            self.pending.removeAll()
            self.waitingReads.removeAll()
            self.bytesInFlight = 0
            requests.forEach { Self.fail($0, .unreachable) }
        }
    }

    // MARK: Internals

    private func start(_ request: Request, _ message: [String: Any], path: String) {
        queue.async {
            guard !self.closed else { return Self.fail(request, .unreachable) }
            guard PhonePath.isValid(path) else { return Self.fail(request, .invalid) }
            self.send(UUID(), request, message)
        }
    }

    private func send(_ rid: UUID, _ request: Request, _ message: [String: Any]) {
        var message = message
        message["rid"] = rid.uuidString.lowercased()
        pending[rid] = Pending(request: request, timeout: nil)
        armTimeout(rid)
        sendText(message)
    }

    private func pumpReads() {
        while !waitingReads.isEmpty, bytesInFlight == 0 || bytesInFlight + waitingReads[0].1.count <= windowBytes {
            let (rid, read) = waitingReads.removeFirst()
            bytesInFlight += read.count
            send(rid, .read(read), ["type": "fs_read", "path": read.path, "offset": read.offset, "length": read.count])
        }
    }

    /// The deadline restarts on every reply, so a long listing or read only fails if it stalls.
    private func armTimeout(_ rid: UUID) {
        pending[rid]?.timeout?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pending[rid] != nil else { return }
            self.sendText(["type": "fs_cancel", "rid": rid.uuidString.lowercased()])
            self.finish(rid) { Self.fail($0, .unreachable) }
        }
        pending[rid]?.timeout = work
        queue.asyncAfter(deadline: .now() + timeout, execute: work)
    }

    private func finish(_ rid: UUID, _ complete: (Request) -> Void) {
        guard let entry = pending.removeValue(forKey: rid) else { return }
        entry.timeout?.cancel()
        complete(entry.request)
        if case .read(let read) = entry.request {
            bytesInFlight -= read.count
            pumpReads()
        }
    }

    private func setEnabled(_ enabled: Bool) {
        stateLock.lock()
        let changed = enabledValue != enabled
        enabledValue = enabled
        stateLock.unlock()
        if changed { onStateChange?(enabled) }
    }

    private func handleLocked(_ json: [String: Any]) {
        guard !closed, let type = json["type"] as? String else { return }
        if type == "fs_state" { return setEnabled(json["enabled"] as? Bool == true) }
        guard let ridString = json["rid"] as? String, FileTransferProtocol.validID(ridString),
              let rid = UUID(uuidString: ridString), let entry = pending[rid] else { return }

        if type == "fs_error" {
            let error = PhoneFilesProtocol.error(code: json["code"] as? String)
            return finish(rid) { Self.fail($0, error) }
        }
        switch (type, entry.request) {
        case ("fs_list_result", .list(let soFar, let done)):
            guard let page = json["entries"] as? [[String: Any]], page.count <= PhoneFilesProtocol.pageEntries else {
                return protocolFailure(rid)
            }
            let entries = soFar + page.compactMap(PhoneFilesProtocol.entry)
            if json["more"] as? Bool == true {
                pending[rid]?.request = .list(entries, done)
                armTimeout(rid)
            } else {
                finish(rid) { _ in done(.success(entries)) }
            }
        case ("fs_stat_result", .stat(let done)):
            guard let attributes = PhoneFilesProtocol.attributes(json) else { return protocolFailure(rid) }
            finish(rid) { _ in done(.success(attributes)) }
        case ("fs_volume_result", .volume(let done)):
            guard let total = (json["total"] as? NSNumber)?.uint64Value, let free = (json["free"] as? NSNumber)?.uint64Value else {
                return protocolFailure(rid)
            }
            finish(rid) { _ in done(.success(PhoneVolumeStats(total: total, free: min(free, total)))) }
        case ("fs_read_done", .read(let read)):
            guard let size = (json["size"] as? NSNumber)?.int64Value, size >= 0,
                  let mtime = (json["mtime"] as? NSNumber)?.int64Value else { return protocolFailure(rid) }
            let attributes = PhoneFileAttributes(isDirectory: false, size: UInt64(size), modified: mtime)
            finish(rid) { _ in read.done(.success((read.data, attributes))) }
        default:
            protocolFailure(rid)
        }
    }

    private func handleFrameLocked(_ data: Data) {
        guard !closed, let frame = PhoneFilesProtocol.parseFrame(data), let entry = pending[frame.rid] else { return }
        guard case .read(var read) = entry.request,
              frame.offset == read.offset + UInt64(read.data.count),
              read.data.count + frame.payload.count <= read.count else { return protocolFailure(frame.rid) }
        read.data.append(frame.payload)
        pending[frame.rid]?.request = .read(read)
        armTimeout(frame.rid)
    }

    private func protocolFailure(_ rid: UUID) {
        sendText(["type": "fs_cancel", "rid": rid.uuidString.lowercased()])
        finish(rid) { Self.fail($0, .io) }
    }

    private static func fail(_ request: Request, _ error: PhoneFileError) {
        switch request {
        case .list(_, let done): done(.failure(error))
        case .stat(let done): done(.failure(error))
        case .volume(let done): done(.failure(error))
        case .read(let read): read.done(.failure(error))
        }
    }
}

/// Tracks which phones can be browsed right now, and hands out a stable `PhoneFileSystem` per phone
/// that follows reconnects: calls go to whichever session is current, or fail fast while there is none.
final class PhoneFilesHub: @unchecked Sendable {
    private let lock = NSLock()
    private var clients: [String: PhoneFilesClient] = [:]
    /// Called with a peer ID whenever that phone becomes browsable or stops being so. Any queue.
    var onAvailabilityChange: ((String) -> Void)?

    func attach(_ client: PhoneFilesClient, peerID: String) {
        lock.lock()
        let previous = clients.updateValue(client, forKey: peerID)
        lock.unlock()
        client.onStateChange = { [weak self] _ in self?.onAvailabilityChange?(peerID) }
        if let previous, previous !== client { previous.close() }
        onAvailabilityChange?(peerID)
    }

    func detach(_ client: PhoneFilesClient, peerID: String) {
        lock.lock()
        let removed = clients[peerID] === client
        if removed { clients.removeValue(forKey: peerID) }
        lock.unlock()
        client.close()
        if removed { onAvailabilityChange?(peerID) }
    }

    func isAvailable(_ peerID: String) -> Bool { client(peerID)?.isEnabled == true }

    func client(_ peerID: String) -> PhoneFilesClient? {
        lock.lock(); defer { lock.unlock() }
        return clients[peerID]
    }

    func fileSystem(for peerID: String) -> PhoneFileSystem { Route(hub: self, peerID: peerID) }

    private final class Route: PhoneFileSystem {
        private weak var hub: PhoneFilesHub?
        private let peerID: String

        init(hub: PhoneFilesHub, peerID: String) {
            self.hub = hub
            self.peerID = peerID
        }

        private func current() -> Result<PhoneFilesClient, PhoneFileError> {
            guard let client = hub?.client(peerID) else { return .failure(.unreachable) }
            return client.isEnabled ? .success(client) : .failure(.disabled)
        }

        func attributes(_ path: String, _ done: @escaping (Result<PhoneFileAttributes, PhoneFileError>) -> Void) {
            switch current() { case .success(let client): client.attributes(path, done); case .failure(let error): done(.failure(error)) }
        }
        func list(_ path: String, _ done: @escaping (Result<[PhoneDirectoryEntry], PhoneFileError>) -> Void) {
            switch current() { case .success(let client): client.list(path, done); case .failure(let error): done(.failure(error)) }
        }
        func read(_ path: String, offset: UInt64, count: Int, _ done: @escaping (Result<Data, PhoneFileError>) -> Void) {
            switch current() { case .success(let client): client.read(path, offset: offset, count: count, done); case .failure(let error): done(.failure(error)) }
        }
        func volume(_ done: @escaping (Result<PhoneVolumeStats, PhoneFileError>) -> Void) {
            switch current() { case .success(let client): client.volume(done); case .failure(let error): done(.failure(error)) }
        }
        func readWithAttributes(_ path: String, offset: UInt64, count: Int,
                                _ done: @escaping (Result<(Data, PhoneFileAttributes), PhoneFileError>) -> Void) {
            switch current() {
            case .success(let client): client.readWithAttributes(path, offset: offset, count: count, done)
            case .failure(let error): done(.failure(error))
            }
        }
    }
}
