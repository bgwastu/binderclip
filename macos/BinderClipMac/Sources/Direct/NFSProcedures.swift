import Foundation

/// Maps stable 16-byte NFS file handles (server generation + file id) to phone paths.
/// Handles from an earlier server run carry another generation and are reported stale.
final class NFSHandleTable: @unchecked Sendable {
    let generation: UInt64
    private let lock = NSLock()
    private var ids: [String: UInt64] = ["": 1]
    private var paths: [UInt64: String] = [1: ""]
    private var next: UInt64 = 2

    init(generation: UInt64 = UInt64.random(in: 1...UInt64.max)) { self.generation = generation }

    func fileID(_ path: String) -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        if let id = ids[path] { return id }
        let id = next
        next += 1
        ids[path] = id
        paths[id] = path
        return id
    }

    func handle(_ path: String) -> Data {
        var writer = XDRWriter()
        writer.u64(generation)
        writer.u64(fileID(path))
        return writer.data
    }

    func path(_ handle: Data) -> String? {
        guard handle.count == 16 else { return nil }
        var reader = XDRReader(handle)
        guard let generation = try? reader.u64(), generation == self.generation, let id = try? reader.u64() else { return nil }
        lock.lock(); defer { lock.unlock() }
        return paths[id]
    }
}

enum RPCOutcome {
    case success(XDRWriter)
    case programUnavailable
    case programMismatch(low: UInt32, high: UInt32)
    case procedureUnavailable
    case garbageArguments
}

/// Read-only NFSv3 (RFC 1813) and MOUNT v3 over a `PhoneFileSystem`. Every mutating procedure
/// answers NFS3ERR_ROFS, and replies are never held back waiting for a phone that is offline:
/// the file system reports `.unreachable` and the client sees NFS3ERR_IO.
///
/// Access control: every handle embeds the table's random 64-bit generation, and only MNT hands out
/// the root handle, once per program. Any local process can reach the loopback port and read the
/// export path from the mount table, so the one-shot MNT is what keeps others out: our own
/// `mount_nfs` claims it, and if that mount fails the caller discards this program (see `claimed`).
final class NFSProgram: @unchecked Sendable {
    static let nfsProgram: UInt32 = 100_003
    static let mountProgram: UInt32 = 100_005
    static let readMaximum = 1_048_576

    enum Status: UInt32 {
        case ok = 0, noent = 2, io = 5, acces = 13, notdir = 20, isdir = 21, inval = 22, rofs = 30
        case nametoolong = 63, stale = 70, badhandle = 10001, notsupp = 10004, serverfault = 10006
    }

    let exportPath: String
    private let fileSystem: PhoneFileSystem
    private let handles: NFSHandleTable
    private let uid: UInt32
    private let gid: UInt32
    private let mountedAt: Int64
    private let claimLock = NSLock()
    private var mountClaimed = false

    /// True once MNT has handed out the root handle. If our own mount then fails, someone else may
    /// hold the handle, so the server must be replaced rather than retried.
    var claimed: Bool {
        claimLock.lock(); defer { claimLock.unlock() }
        return mountClaimed
    }

    private func claimMount() -> Bool {
        claimLock.lock(); defer { claimLock.unlock() }
        guard !mountClaimed else { return false }
        mountClaimed = true
        return true
    }

    init(fileSystem: PhoneFileSystem, exportPath: String, handles: NFSHandleTable = NFSHandleTable(),
         uid: UInt32 = getuid(), gid: UInt32 = getgid()) {
        self.fileSystem = fileSystem
        self.exportPath = exportPath
        self.handles = handles
        self.uid = uid
        self.gid = gid
        mountedAt = Int64(Date().timeIntervalSince1970 * 1000)
    }

    func call(program: UInt32, version: UInt32, procedure: UInt32, arguments: XDRReader, reply: @escaping (RPCOutcome) -> Void) {
        var args = arguments
        switch program {
        case Self.mountProgram:
            guard version == 3 else { return reply(.programMismatch(low: 3, high: 3)) }
            mount(procedure, &args, reply)
        case Self.nfsProgram:
            guard version == 3 else { return reply(.programMismatch(low: 3, high: 3)) }
            nfs(procedure, &args, reply)
        default:
            reply(.programUnavailable)
        }
    }

    // MARK: MOUNT v3

    private func mount(_ procedure: UInt32, _ args: inout XDRReader, _ reply: @escaping (RPCOutcome) -> Void) {
        switch procedure {
        case 0, 3, 4: // NULL, UMNT, UMNTALL: nothing to record.
            reply(.success(XDRWriter()))
        case 1: // MNT
            guard let path = try? args.string(maximum: 1024) else { return reply(.garbageArguments) }
            var out = XDRWriter()
            if path == exportPath, claimMount() {
                out.u32(0)
                out.opaque(handles.handle(""))
                out.u32(1)
                out.u32(1) // AUTH_SYS
            } else {
                out.u32(13) // MNT3ERR_ACCES: wrong export path, or the single mount is already taken.
            }
            reply(.success(out))
        case 2, 5: // DUMP, EXPORT: an empty list, so the export path is never advertised.
            var out = XDRWriter()
            out.bool(false)
            reply(.success(out))
        default:
            reply(.procedureUnavailable)
        }
    }

    // MARK: NFSv3

    private func nfs(_ procedure: UInt32, _ args: inout XDRReader, _ reply: @escaping (RPCOutcome) -> Void) {
        switch procedure {
        case 0: reply(.success(XDRWriter()))
        case 1: getattr(&args, reply)
        case 3: lookup(&args, reply)
        case 4: access(&args, reply)
        case 5: failWithAttributes(.notsupp, &args, reply)
        case 6: read(&args, reply)
        case 16: readdir(&args, plus: false, reply)
        case 17: readdir(&args, plus: true, reply)
        case 18: fsstat(&args, reply)
        case 19: fsinfo(&args, reply)
        case 20: pathconf(&args, reply)
        case 2, 7, 8, 9, 10, 11, 12, 13, 21: // SETATTR WRITE CREATE MKDIR SYMLINK MKNOD REMOVE RMDIR COMMIT
            var out = XDRWriter()
            out.u32(Status.rofs.rawValue)
            emptyWcc(&out)
            reply(.success(out))
        case 14: // RENAME: fromdir_wcc + todir_wcc
            var out = XDRWriter()
            out.u32(Status.rofs.rawValue)
            emptyWcc(&out)
            emptyWcc(&out)
            reply(.success(out))
        case 15: // LINK: file_attributes + linkdir_wcc
            var out = XDRWriter()
            out.u32(Status.rofs.rawValue)
            out.bool(false)
            emptyWcc(&out)
            reply(.success(out))
        default:
            reply(.procedureUnavailable)
        }
    }

    private func readHandle(_ args: inout XDRReader) throws -> Data { try args.opaque(maximum: 64) }

    /// Resolves a handle; on failure it has already replied with a status and empty attributes.
    private func resolve(_ args: inout XDRReader, _ reply: @escaping (RPCOutcome) -> Void) -> String?? {
        guard let handle = try? readHandle(&args) else { reply(.garbageArguments); return nil }
        guard let path = handles.path(handle) else {
            var out = XDRWriter()
            out.u32((handle.count == 16 ? Status.stale : Status.badhandle).rawValue)
            out.bool(false)
            reply(.success(out))
            return .some(nil)
        }
        return .some(path)
    }

    private func attributes(_ path: String, _ done: @escaping (Result<PhoneFileAttributes, PhoneFileError>) -> Void) {
        // The root is always a directory; answering locally keeps the mount alive while the phone is away.
        if path.isEmpty { return done(.success(PhoneFileAttributes(isDirectory: true, size: 0, modified: mountedAt))) }
        fileSystem.attributes(path, done)
    }

    private func getattr(_ args: inout XDRReader, _ reply: @escaping (RPCOutcome) -> Void) {
        guard case .some(.some(let path)) = resolve(&args, reply) else { return }
        attributes(path) { result in
            var out = XDRWriter()
            switch result {
            case .success(let attrs):
                out.u32(Status.ok.rawValue)
                self.fattr(&out, path, attrs)
            case .failure(let error):
                out.u32(Self.status(error).rawValue)
            }
            reply(.success(out))
        }
    }

    private func lookup(_ args: inout XDRReader, _ reply: @escaping (RPCOutcome) -> Void) {
        guard case .some(.some(let directory)) = resolve(&args, reply) else { return }
        guard let rawName = try? args.string(maximum: 1024) else { return reply(.garbageArguments) }
        guard let path = PhonePath.child(directory, rawName) else {
            var out = XDRWriter()
            out.u32((rawName.utf8.count > PhonePath.maximumNameBytes ? Status.nametoolong : Status.noent).rawValue)
            out.bool(false)
            return reply(.success(out))
        }
        attributes(path) { result in
            var out = XDRWriter()
            switch result {
            case .success(let attrs):
                out.u32(Status.ok.rawValue)
                out.opaque(self.handles.handle(path))
                self.postOp(&out, path, attrs)
                out.bool(false)
            case .failure(let error):
                out.u32(Self.status(error).rawValue)
                out.bool(false)
            }
            reply(.success(out))
        }
    }

    private func access(_ args: inout XDRReader, _ reply: @escaping (RPCOutcome) -> Void) {
        guard case .some(.some(let path)) = resolve(&args, reply) else { return }
        guard let requested = try? args.u32() else { return reply(.garbageArguments) }
        attributes(path) { result in
            var out = XDRWriter()
            switch result {
            case .success(let attrs):
                out.u32(Status.ok.rawValue)
                self.postOp(&out, path, attrs)
                let granted: UInt32 = attrs.isDirectory ? 0x01 | 0x02 | 0x20 : 0x01
                out.u32(requested & granted)
            case .failure(let error):
                out.u32(Self.status(error).rawValue)
                out.bool(false)
            }
            reply(.success(out))
        }
    }

    private func read(_ args: inout XDRReader, _ reply: @escaping (RPCOutcome) -> Void) {
        guard case .some(.some(let path)) = resolve(&args, reply) else { return }
        guard let offset = try? args.u64(), let requested = try? args.u32() else { return reply(.garbageArguments) }
        let count = min(Int(requested), Self.readMaximum)
        attributes(path) { result in
            let attrs: PhoneFileAttributes
            switch result {
            case .failure(let error): return reply(.success(self.readFailure(Self.status(error), path, nil)))
            case .success(let value): attrs = value
            }
            guard !attrs.isDirectory else { return reply(.success(self.readFailure(.isdir, path, attrs))) }
            guard offset < attrs.size, count > 0 else { return reply(.success(self.readSuccess(path, attrs, Data(), eof: offset >= attrs.size))) }
            let wanted = Int(min(UInt64(count), attrs.size - offset))
            self.fileSystem.read(path, offset: offset, count: wanted) { result in
                switch result {
                case .success(let data):
                    let bytes = data.prefix(wanted)
                    reply(.success(self.readSuccess(path, attrs, Data(bytes), eof: offset + UInt64(bytes.count) >= attrs.size)))
                case .failure(let error):
                    reply(.success(self.readFailure(Self.status(error), path, attrs)))
                }
            }
        }
    }

    private func readSuccess(_ path: String, _ attrs: PhoneFileAttributes, _ data: Data, eof: Bool) -> XDRWriter {
        var out = XDRWriter()
        out.u32(Status.ok.rawValue)
        postOp(&out, path, attrs)
        out.u32(UInt32(data.count))
        out.bool(eof)
        out.opaque(data)
        return out
    }

    private func readFailure(_ status: Status, _ path: String, _ attrs: PhoneFileAttributes?) -> XDRWriter {
        var out = XDRWriter()
        out.u32(status.rawValue)
        if let attrs { postOp(&out, path, attrs) } else { out.bool(false) }
        return out
    }

    private func readdir(_ args: inout XDRReader, plus: Bool, _ reply: @escaping (RPCOutcome) -> Void) {
        guard case .some(.some(let path)) = resolve(&args, reply) else { return }
        guard let cookie = try? args.u64(), (try? args.fixed(8)) != nil, let first = try? args.u32() else {
            return reply(.garbageArguments)
        }
        let maximum: Int
        if plus {
            guard let maxcount = try? args.u32() else { return reply(.garbageArguments) }
            maximum = Int(maxcount)
        } else {
            maximum = Int(first)
        }
        attributes(path) { result in
            guard case .success(let directory) = result else {
                var out = XDRWriter()
                if case .failure(let error) = result { out.u32(Self.status(error).rawValue) }
                out.bool(false)
                return reply(.success(out))
            }
            guard directory.isDirectory else {
                var out = XDRWriter()
                out.u32(Status.notdir.rawValue)
                self.postOp(&out, path, directory)
                return reply(.success(out))
            }
            self.fileSystem.list(path) { result in
                var out = XDRWriter()
                switch result {
                case .failure(let error):
                    out.u32(Self.status(error).rawValue)
                    self.postOp(&out, path, directory)
                case .success(let unsorted):
                    let entries = unsorted.sorted { $0.name < $1.name }
                    out.u32(Status.ok.rawValue)
                    self.postOp(&out, path, directory)
                    out.fixed(Data(count: 8)) // cookieverf: cookies are positions in the sorted listing.
                    var body = XDRWriter()
                    // Header so far, plus the closing "no more entries" and eof words.
                    var used = out.data.count + 8
                    var index = Int(min(cookie, UInt64(entries.count)))
                    while index < entries.count {
                        let entry = entries[index]
                        guard let child = PhonePath.child(path, entry.name) else { index += 1; continue }
                        var item = XDRWriter()
                        item.bool(true)
                        item.u64(self.handles.fileID(child))
                        item.string(entry.name)
                        item.u64(UInt64(index + 1))
                        if plus {
                            self.postOp(&item, child, entry.attributes)
                            item.bool(true)
                            item.opaque(self.handles.handle(child))
                        }
                        if used + item.data.count > maximum { break }
                        used += item.data.count
                        body.append(item)
                        index += 1
                    }
                    if body.data.isEmpty && index < entries.count {
                        // Not even one entry fits the client's buffer.
                        var tooSmall = XDRWriter()
                        tooSmall.u32(10005) // NFS3ERR_TOOSMALL
                        self.postOp(&tooSmall, path, directory)
                        return reply(.success(tooSmall))
                    }
                    out.append(body)
                    out.bool(false)
                    out.bool(index >= entries.count)
                }
                reply(.success(out))
            }
        }
    }

    private func fsstat(_ args: inout XDRReader, _ reply: @escaping (RPCOutcome) -> Void) {
        guard case .some(.some) = resolve(&args, reply) else { return }
        fileSystem.volume { result in
            // Free space is informational on a read-only volume, so an offline phone reports zero.
            let stats = (try? result.get()) ?? PhoneVolumeStats(total: 0, free: 0)
            var out = XDRWriter()
            out.u32(Status.ok.rawValue)
            out.bool(false)
            out.u64(stats.total)
            out.u64(stats.free)
            // Writes are refused anyway; reporting the phone's free space lets Finder show it.
            out.u64(stats.free)
            out.u64(UInt64(UInt32.max))
            out.u64(0)
            out.u64(0)
            out.u32(0)
            reply(.success(out))
        }
    }

    private func fsinfo(_ args: inout XDRReader, _ reply: @escaping (RPCOutcome) -> Void) {
        guard case .some(.some) = resolve(&args, reply) else { return }
        var out = XDRWriter()
        out.u32(Status.ok.rawValue)
        out.bool(false)
        out.u32(UInt32(Self.readMaximum)) // rtmax
        out.u32(UInt32(Self.readMaximum)) // rtpref
        out.u32(4096) // rtmult
        out.u32(65536) // wtmax
        out.u32(65536) // wtpref
        out.u32(4096) // wtmult
        out.u32(65536) // dtpref
        out.u64(UInt64(Int64.max)) // maxfilesize
        out.u32(0); out.u32(1_000_000) // time_delta: millisecond timestamps
        out.u32(0x08) // FSF3_HOMOGENEOUS
        reply(.success(out))
    }

    private func pathconf(_ args: inout XDRReader, _ reply: @escaping (RPCOutcome) -> Void) {
        guard case .some(.some) = resolve(&args, reply) else { return }
        var out = XDRWriter()
        out.u32(Status.ok.rawValue)
        out.bool(false)
        out.u32(1) // linkmax
        out.u32(UInt32(PhonePath.maximumNameBytes))
        out.bool(true) // no_trunc
        out.bool(true) // chown_restricted
        out.bool(false) // case_insensitive
        out.bool(true) // case_preserving
        reply(.success(out))
    }

    private func failWithAttributes(_ status: Status, _ args: inout XDRReader, _ reply: @escaping (RPCOutcome) -> Void) {
        guard case .some(.some) = resolve(&args, reply) else { return }
        var out = XDRWriter()
        out.u32(status.rawValue)
        out.bool(false)
        reply(.success(out))
    }

    // MARK: Encoding

    private func emptyWcc(_ out: inout XDRWriter) {
        out.bool(false) // pre_op_attr
        out.bool(false) // post_op_attr
    }

    private func postOp(_ out: inout XDRWriter, _ path: String, _ attrs: PhoneFileAttributes) {
        out.bool(true)
        fattr(&out, path, attrs)
    }

    private func fattr(_ out: inout XDRWriter, _ path: String, _ attrs: PhoneFileAttributes) {
        out.u32(attrs.isDirectory ? 2 : 1) // NF3DIR : NF3REG
        out.u32(attrs.isDirectory ? 0o555 : 0o444)
        out.u32(attrs.isDirectory ? 2 : 1)
        out.u32(uid)
        out.u32(gid)
        out.u64(attrs.size)
        out.u64(attrs.size)
        out.u32(0); out.u32(0) // rdev
        out.u64(handles.generation) // fsid
        out.u64(handles.fileID(path))
        let millis = max(0, attrs.modified)
        for _ in 0..<3 { // atime, mtime, ctime
            out.u32(UInt32(truncatingIfNeeded: millis / 1000))
            out.u32(UInt32(millis % 1000) * 1_000_000)
        }
    }

    static func status(_ error: PhoneFileError) -> Status {
        switch error {
        case .notFound: return .noent
        case .notDirectory: return .notdir
        case .isDirectory: return .isdir
        case .denied, .disabled: return .acces
        case .invalid: return .inval
        case .unreachable, .busy, .io: return .io
        }
    }
}
