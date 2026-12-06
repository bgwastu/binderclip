import XCTest
@testable import BinderClip

/// Answers synchronously from a dictionary, or fails every call when `offline` is set.
final class MemoryPhoneFileSystem: PhoneFileSystem {
    var files: [String: Data] = [:]
    var directories: Set<String> = [""]
    var offline = false

    func attributes(_ path: String, _ done: @escaping (Result<PhoneFileAttributes, PhoneFileError>) -> Void) {
        if offline { return done(.failure(.unreachable)) }
        if directories.contains(path) { return done(.success(PhoneFileAttributes(isDirectory: true, size: 0, modified: 1_000))) }
        guard let data = files[path] else { return done(.failure(.notFound)) }
        done(.success(PhoneFileAttributes(isDirectory: false, size: UInt64(data.count), modified: 2_000)))
    }

    func list(_ path: String, _ done: @escaping (Result<[PhoneDirectoryEntry], PhoneFileError>) -> Void) {
        if offline { return done(.failure(.unreachable)) }
        let children = (Array(directories) + Array(files.keys)).filter { !$0.isEmpty && PhonePath.parent($0) == path }
        done(.success(children.map { child in
            var attrs: PhoneFileAttributes?
            attributes(child) { attrs = try? $0.get() }
            return PhoneDirectoryEntry(name: PhonePath.name(child), attributes: attrs!)
        }))
    }

    func read(_ path: String, offset: UInt64, count: Int, _ done: @escaping (Result<Data, PhoneFileError>) -> Void) {
        if offline { return done(.failure(.unreachable)) }
        guard let data = files[path] else { return done(.failure(.notFound)) }
        let start = Int(min(offset, UInt64(data.count)))
        done(.success(data.subdata(in: start..<min(start + count, data.count))))
    }

    func volume(_ done: @escaping (Result<PhoneVolumeStats, PhoneFileError>) -> Void) {
        done(offline ? .failure(.unreachable) : .success(PhoneVolumeStats(total: 100, free: 40)))
    }
}

final class NFSProgramTests: XCTestCase {
    private let export = "/secret-token"
    private var fileSystem: MemoryPhoneFileSystem!
    private var program: NFSProgram!

    override func setUp() {
        fileSystem = MemoryPhoneFileSystem()
        fileSystem.directories = ["", "DCIM"]
        fileSystem.files = ["DCIM/café.jpg": Data((0..<5000).map { UInt8($0 % 251) }), "notes.txt": Data("hi".utf8)]
        program = NFSProgram(fileSystem: fileSystem, exportPath: export)
    }

    // MARK: Helpers

    private func call(_ programNumber: UInt32, _ procedure: UInt32, _ build: (inout XDRWriter) -> Void = { _ in }) -> XDRReader {
        var args = XDRWriter()
        build(&args)
        var reply: XDRReader?
        program.call(program: programNumber, version: 3, procedure: procedure, arguments: XDRReader(args.data)) { outcome in
            guard case .success(let body) = outcome else { return XCTFail("RPC not accepted: \(outcome)") }
            reply = XDRReader(body.data)
        }
        return reply ?? XDRReader(Data())
    }

    private func nfs(_ procedure: UInt32, _ build: (inout XDRWriter) -> Void = { _ in }) -> XDRReader {
        call(NFSProgram.nfsProgram, procedure, build)
    }

    private func mountRoot() throws -> Data {
        var reply = call(NFSProgram.mountProgram, 1) { $0.string(export) }
        XCTAssertEqual(try reply.u32(), 0)
        return try reply.opaque(maximum: 64)
    }

    private func lookup(_ directory: Data, _ name: String) throws -> (status: UInt32, handle: Data?) {
        var reply = nfs(3) { $0.opaque(directory); $0.string(name) }
        let status = try reply.u32()
        return (status, status == 0 ? try reply.opaque(maximum: 64) : nil)
    }

    /// fattr3: type, mode, nlink, uid, gid, size, used, rdev, fsid, fileid, atime, mtime, ctime.
    private func skipAttributes(_ reader: inout XDRReader) throws -> (type: UInt32, mode: UInt32, size: UInt64) {
        let type = try reader.u32(), mode = try reader.u32()
        _ = try reader.fixed(12)
        let size = try reader.u64()
        _ = try reader.fixed(8 + 8 + 8 + 8 + 24)
        return (type, mode, size)
    }

    // MARK: MOUNT

    func testMountHandsOutTheRootOnceAndOnlyForTheExport() throws {
        var wrong = call(NFSProgram.mountProgram, 1) { $0.string("/guess") }
        XCTAssertEqual(try wrong.u32(), 13)
        XCTAssertFalse(program.claimed)

        let root = try mountRoot()
        XCTAssertEqual(root.count, 16)
        XCTAssertTrue(program.claimed)

        var second = call(NFSProgram.mountProgram, 1) { $0.string(export) }
        XCTAssertEqual(try second.u32(), 13, "A second MNT must not reveal the root handle")
    }

    func testExportListIsEmpty() throws {
        var reply = call(NFSProgram.mountProgram, 5)
        XCTAssertFalse(try reply.bool())
    }

    // MARK: Reads

    func testRootAttributesAreLocalEvenWhileOffline() throws {
        let root = try mountRoot()
        fileSystem.offline = true
        var reply = nfs(1) { $0.opaque(root) }
        XCTAssertEqual(try reply.u32(), 0)
        let attrs = try skipAttributes(&reply)
        XCTAssertEqual(attrs.type, 2)
        XCTAssertEqual(attrs.mode, 0o555)
    }

    func testLookupNormalizesNamesAndReportsMissingFiles() throws {
        let root = try mountRoot()
        let dcim = try XCTUnwrap(lookup(root, "DCIM").handle)
        XCTAssertEqual(try lookup(dcim, "café.jpg".decomposedStringWithCanonicalMapping).status, 0)
        XCTAssertEqual(try lookup(root, "missing").status, 2)
        XCTAssertEqual(try lookup(root, "..").status, 2)
        XCTAssertEqual(try lookup(root, String(repeating: "a", count: 300)).status, 63)
    }

    func testReadReturnsBytesAndEndOfFile() throws {
        let root = try mountRoot()
        let dcim = try XCTUnwrap(lookup(root, "DCIM").handle)
        let photo = try XCTUnwrap(lookup(dcim, "café.jpg").handle)
        let expected = fileSystem.files["DCIM/café.jpg"]!

        var first = nfs(6) { $0.opaque(photo); $0.u64(0); $0.u32(4096) }
        XCTAssertEqual(try first.u32(), 0)
        XCTAssertTrue(try first.bool())
        _ = try skipAttributes(&first)
        XCTAssertEqual(try first.u32(), 4096)
        XCTAssertFalse(try first.bool())
        XCTAssertEqual(try first.opaque(maximum: 1 << 20), expected.prefix(4096))

        var tail = nfs(6) { $0.opaque(photo); $0.u64(4096); $0.u32(4096) }
        XCTAssertEqual(try tail.u32(), 0)
        _ = try tail.bool(); _ = try skipAttributes(&tail)
        XCTAssertEqual(try tail.u32(), 904)
        XCTAssertTrue(try tail.bool())
        XCTAssertEqual(try tail.opaque(maximum: 1 << 20), expected.suffix(904))
    }

    func testOfflinePhoneFailsFastWithIOError() throws {
        let root = try mountRoot()
        let notes = try XCTUnwrap(lookup(root, "notes.txt").handle)
        fileSystem.offline = true
        var reply = nfs(6) { $0.opaque(notes); $0.u64(0); $0.u32(10) }
        XCTAssertEqual(try reply.u32(), 5)
    }

    func testReaddirListsSortedEntriesAcrossPages() throws {
        let root = try mountRoot()
        func page(_ cookie: UInt64, _ count: UInt32) throws -> (names: [String], lastCookie: UInt64, eof: Bool) {
            var reply = nfs(16) { $0.opaque(root); $0.u64(cookie); $0.fixed(Data(count: 8)); $0.u32(count) }
            XCTAssertEqual(try reply.u32(), 0)
            XCTAssertTrue(try reply.bool()); _ = try skipAttributes(&reply)
            _ = try reply.fixed(8)
            var names: [String] = [], last = cookie
            while try reply.bool() {
                _ = try reply.u64()
                names.append(try reply.string(maximum: 255))
                last = try reply.u64()
            }
            return (names, last, try reply.bool())
        }
        let all = try page(0, 4096)
        XCTAssertEqual(all.names, ["DCIM", "notes.txt"])
        XCTAssertTrue(all.eof)

        // Room for the header plus exactly one entry.
        let first = try page(0, 100 + 8 + 28) // status+post_op+verifier, end words, one entry
        XCTAssertEqual(first.names, ["DCIM"])
        XCTAssertFalse(first.eof)
        let rest = try page(first.lastCookie, 4096)
        XCTAssertEqual(rest.names, ["notes.txt"])
        XCTAssertTrue(rest.eof)
    }

    // MARK: Refusals

    func testWritesAreRefusedAsReadOnly() throws {
        let root = try mountRoot()
        for procedure: UInt32 in [2, 7, 8, 9, 10, 11, 12, 13, 14, 15, 21] {
            var reply = nfs(procedure) { $0.opaque(root) }
            XCTAssertEqual(try reply.u32(), 30, "procedure \(procedure)")
        }
    }

    func testForeignHandlesAreStale() throws {
        _ = try mountRoot()
        let other = NFSHandleTable().handle("")
        var reply = nfs(1) { $0.opaque(other) }
        XCTAssertEqual(try reply.u32(), 70)
        var short = nfs(1) { $0.opaque(Data([1, 2, 3])) }
        XCTAssertEqual(try short.u32(), 10001)
    }

    // MARK: Paths and XDR

    func testPhonePathRejectsTraversal() {
        XCTAssertNil(PhonePath.child("", ".."))
        XCTAssertNil(PhonePath.child("", "a/b"))
        XCTAssertNil(PhonePath.child("", "a\u{0}b"))
        XCTAssertEqual(PhonePath.child("DCIM", "cafe\u{301}"), "DCIM/café")
        XCTAssertFalse(PhonePath.isValid("DCIM/../etc"))
        XCTAssertFalse(PhonePath.isValid("/DCIM"))
        XCTAssertTrue(PhonePath.isValid("DCIM/Camera"))
    }

    func testXDRRoundTripsWithPadding() throws {
        var writer = XDRWriter()
        writer.u32(7); writer.u64(1 << 40); writer.bool(true); writer.string("abcde"); writer.opaque(Data([9]))
        XCTAssertEqual(writer.data.count, 4 + 8 + 4 + (4 + 8) + (4 + 4))
        var reader = XDRReader(writer.data)
        XCTAssertEqual(try reader.u32(), 7)
        XCTAssertEqual(try reader.u64(), 1 << 40)
        XCTAssertTrue(try reader.bool())
        XCTAssertEqual(try reader.string(maximum: 10), "abcde")
        XCTAssertEqual(try reader.opaque(maximum: 1), Data([9]))
        XCTAssertEqual(reader.remaining, 0)
        XCTAssertThrowsError(try reader.u32())
        var tooLong = XDRReader(writer.data.dropFirst(16))
        XCTAssertThrowsError(try tooLong.string(maximum: 2))
    }
}
