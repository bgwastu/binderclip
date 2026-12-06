import CryptoKit
import XCTest
@testable import BinderClip

/// Serves a real folder through `PhoneFileSystem`, so the NFS server can be mounted end to end.
final class LocalFolderFileSystem: PhoneFileSystem {
    let root: URL
    init(root: URL) { self.root = root }

    private func url(_ path: String) -> URL { path.isEmpty ? root : root.appendingPathComponent(path) }

    private func attrs(_ url: URL) throws -> PhoneFileAttributes {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
        return PhoneFileAttributes(isDirectory: values.isDirectory ?? false, size: UInt64(values.fileSize ?? 0),
                                   modified: Int64((values.contentModificationDate ?? Date()).timeIntervalSince1970 * 1000))
    }

    func attributes(_ path: String, _ done: @escaping (Result<PhoneFileAttributes, PhoneFileError>) -> Void) {
        do { done(.success(try attrs(url(path)))) } catch { done(.failure(.notFound)) }
    }

    func list(_ path: String, _ done: @escaping (Result<[PhoneDirectoryEntry], PhoneFileError>) -> Void) {
        do {
            let children = try FileManager.default.contentsOfDirectory(at: url(path), includingPropertiesForKeys: nil)
            done(.success(try children.map { child in
                PhoneDirectoryEntry(name: child.lastPathComponent.precomposedStringWithCanonicalMapping, attributes: try attrs(child))
            }))
        } catch { done(.failure(.notFound)) }
    }

    func read(_ path: String, offset: UInt64, count: Int, _ done: @escaping (Result<Data, PhoneFileError>) -> Void) {
        do {
            let handle = try FileHandle(forReadingFrom: url(path))
            defer { try? handle.close() }
            try handle.seek(toOffset: offset)
            done(.success(try handle.read(upToCount: count) ?? Data()))
        } catch { done(.failure(.io)) }
    }

    func volume(_ done: @escaping (Result<PhoneVolumeStats, PhoneFileError>) -> Void) {
        done(.success(PhoneVolumeStats(total: 64_000_000_000, free: 12_000_000_000)))
    }
}

final class NFSMountTests: XCTestCase {
    /// Mounts through the real kernel NFS client. Opt-in: it changes the mount table while running.
    func testMountsReadsAndRefusesWrites() throws {
        guard ProcessInfo.processInfo.environment["BINDERCLIP_NFS_MOUNT_TEST"] == "1" else {
            throw XCTSkip("Set BINDERCLIP_NFS_MOUNT_TEST=1 to mount through the kernel NFS client")
        }
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("nfs-\(UUID().uuidString)")
        let source = base.appendingPathComponent("source")
        let mountPoint = base.appendingPathComponent("Test Phone")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("DCIM/Camera"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let big = Data((0..<(3 * 1024 * 1024 + 123)).map { _ in UInt8.random(in: 0...255) })
        try big.write(to: source.appendingPathComponent("DCIM/Camera/video.bin"))
        try Data("hello".utf8).write(to: source.appendingPathComponent("café.txt"))
        try Data("unread".utf8).write(to: source.appendingPathComponent("DCIM/later.txt"))

        let token = "/" + UUID().uuidString.lowercased()
        let server = NFSServer(program: NFSProgram(fileSystem: LocalFolderFileSystem(root: source), exportPath: token))
        let started = expectation(description: "listening")
        var port: UInt16 = 0
        server.start { result in
            port = (try? result.get()) ?? 0
            started.fulfill()
        }
        wait(for: [started], timeout: 5)
        XCTAssertNotEqual(port, 0)
        defer { server.stop() }

        let options = "vers=3,tcp,port=\(port),mountport=\(port),rdonly,locallocks,soft,intr,timeo=10,retrans=2,rsize=1048576"
        let mount = try run("/sbin/mount_nfs", ["-o", options, "127.0.0.1:\(token)", mountPoint.path])
        XCTAssertEqual(mount.status, 0, mount.output)
        guard mount.status == 0 else { return }
        defer { _ = try? run("/sbin/umount", ["-f", mountPoint.path]) }

        let names = try FileManager.default.contentsOfDirectory(atPath: mountPoint.path).sorted()
        XCTAssertEqual(names.map { $0.precomposedStringWithCanonicalMapping }, ["DCIM", "café.txt"])
        let copied = try Data(contentsOf: mountPoint.appendingPathComponent("DCIM/Camera/video.bin"))
        XCTAssertEqual(SHA256.hash(data: copied).description, SHA256.hash(data: big).description)
        XCTAssertEqual(try String(contentsOf: mountPoint.appendingPathComponent("café".decomposedStringWithCanonicalMapping + ".txt")), "hello")
        XCTAssertThrowsError(try Data("x".utf8).write(to: mountPoint.appendingPathComponent("new.txt")))

        // If the app dies, the soft mount must fail calls instead of hanging Finder, and still unmount.
        server.stop()
        var clock = Date()
        XCTAssertThrowsError(try Data(contentsOf: mountPoint.appendingPathComponent("DCIM/later.txt")))
        XCTAssertLessThan(Date().timeIntervalSince(clock), 30)
        clock = Date()
        XCTAssertEqual(try run("/sbin/umount", ["-f", mountPoint.path]).status, 0)
        XCTAssertLessThan(Date().timeIntervalSince(clock), 30)
    }

    private func run(_ tool: String, _ arguments: [String]) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
    }
}

