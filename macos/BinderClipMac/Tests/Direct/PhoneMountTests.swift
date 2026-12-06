import CryptoKit
import XCTest
@testable import BinderClip

final class PhoneMountTests: XCTestCase {
    private var base: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("PhoneMountTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        PhoneMount.cleanUpLeftovers(in: base.appendingPathComponent("Volumes"))
        try? FileManager.default.removeItem(at: base)
    }

    func testVolumeNamesAreSafeFolderNames() {
        XCTAssertEqual(PhoneMount.volumeName("Pixel 9 Pro"), "Pixel 9 Pro")
        XCTAssertEqual(PhoneMount.volumeName("a/b:c"), "a-b-c")
        XCTAssertEqual(PhoneMount.volumeName("  ..hidden  "), "hidden")
        XCTAssertEqual(PhoneMount.volumeName("tab\there\n"), "tabhere")
        XCTAssertEqual(PhoneMount.volumeName("  "), "Phone")
        XCTAssertEqual(PhoneMount.volumeName("."), "Phone")
        XCTAssertEqual(PhoneMount.volumeName(String(repeating: "x", count: 100)).count, 64)
        XCTAssertEqual(PhoneMount.volumeName("Cafe\u{301}"), "Café")
    }

    func testMountPointsAreUniqueAndOnlyEmptyFoldersAreRemoved() throws {
        let volumes = base.appendingPathComponent("Volumes")
        let first = try XCTUnwrap(PhoneMount.makeMountPoint(in: volumes, name: "Pixel"))
        try Data("x".utf8).write(to: first.appendingPathComponent("busy"))
        let second = try XCTUnwrap(PhoneMount.makeMountPoint(in: volumes, name: "Pixel"))
        XCTAssertEqual(first.lastPathComponent, "Pixel")
        XCTAssertEqual(second.lastPathComponent, "Pixel 2")

        PhoneMount.removeMountPoint(first)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.appendingPathComponent("busy").path), "never deletes contents")
        PhoneMount.removeMountPoint(second)
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.path))
        // An empty leftover folder is reused rather than numbering past it.
        let leftover = try XCTUnwrap(PhoneMount.makeMountPoint(in: volumes, name: "Other"))
        let reused = try XCTUnwrap(PhoneMount.makeMountPoint(in: volumes, name: "Other"))
        XCTAssertEqual(leftover, reused)
    }

    func testMountTableIsReadable() {
        XCTAssertTrue(PhoneMount.mounts().contains { $0.onName == "/" })
    }

    /// Mounts through the real kernel NFS client, via the cache. Opt-in: it changes the mount table.
    func testMountServesFilesAndLeftoversAreCleanedUp() throws {
        guard ProcessInfo.processInfo.environment["BINDERCLIP_NFS_MOUNT_TEST"] == "1" else {
            throw XCTSkip("Set BINDERCLIP_NFS_MOUNT_TEST=1 to mount through the kernel NFS client")
        }
        let source = base.appendingPathComponent("source")
        let volumes = base.appendingPathComponent("Volumes")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("DCIM"), withIntermediateDirectories: true)
        let big = Data((0..<(3 * 1024 * 1024 + 77)).map { _ in UInt8.random(in: 0...255) })
        try big.write(to: source.appendingPathComponent("DCIM/clip.bin"))
        let cache = PhoneFilesCache(upstream: LocalFolderFileSystem(root: source), directory: base.appendingPathComponent("cache"))

        let mounted = expectation(description: "mounted")
        var result: Result<PhoneMount, PhoneMount.MountError>?
        PhoneMount.mount(fileSystem: cache, name: "Café: Phone", volumes: volumes) { result = $0; mounted.fulfill() }
        wait(for: [mounted], timeout: 40)
        let mount = try XCTUnwrap(result).get()
        XCTAssertEqual(mount.mountPoint.lastPathComponent, "Café- Phone")
        let entry = try XCTUnwrap(PhoneMount.mounts().first { $0.onName == PhoneMount.realPath(mount.mountPoint) })
        let export = entry.fromName.split(separator: "/")
        XCTAssertEqual(export.count, 3)
        XCTAssertEqual(export.last, "Café- Phone")
        XCTAssertEqual(export.dropLast().last?.count, 32)

        var info = statfs()
        XCTAssertEqual(statfs(mount.mountPoint.path, &info), 0)
        XCTAssertNotEqual(info.f_flags & UInt32(MNT_DONTBROWSE), 0)

        let copy = try Data(contentsOf: mount.mountPoint.appendingPathComponent("DCIM/clip.bin"))
        XCTAssertEqual(SHA256.hash(data: copy), SHA256.hash(data: big))
        XCTAssertGreaterThan(cache.cachedBytes, 0)

        // As if the app had crashed: the next launch finds the volume and removes it.
        XCTAssertEqual(PhoneMount.cleanUpLeftovers(in: volumes), 1)
        XCTAssertFalse(PhoneMount.isMountPoint(mount.mountPoint))
        XCTAssertFalse(FileManager.default.fileExists(atPath: mount.mountPoint.path))
        mount.unmountNow()
    }

    func testUnmountRemovesTheVolume() throws {
        guard ProcessInfo.processInfo.environment["BINDERCLIP_NFS_MOUNT_TEST"] == "1" else {
            throw XCTSkip("Set BINDERCLIP_NFS_MOUNT_TEST=1 to mount through the kernel NFS client")
        }
        let source = base.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let content = Data("read across a rename attempt".utf8)
        try content.write(to: source.appendingPathComponent("example.txt"))
        let mounted = expectation(description: "mounted")
        var result: Result<PhoneMount, PhoneMount.MountError>?
        PhoneMount.mount(fileSystem: LocalFolderFileSystem(root: source), name: "Phone",
                         volumes: base.appendingPathComponent("Volumes")) { result = $0; mounted.fulfill() }
        wait(for: [mounted], timeout: 40)
        let mount = try XCTUnwrap(result).get()
        // A normal unmount for a rename must preserve open files; shutdown can force it.
        let file = try FileHandle(forReadingFrom: mount.mountPoint.appendingPathComponent("example.txt"))
        defer { try? file.close() }
        let idle = expectation(description: "checked for open files")
        mount.unmountIfIdle { removed in
            XCTAssertFalse(removed)
            idle.fulfill()
        }
        wait(for: [idle], timeout: 5)
        XCTAssertTrue(PhoneMount.isMountPoint(mount.mountPoint))
        XCTAssertEqual(try file.readToEnd(), content)
        mount.unmountNow()
        XCTAssertFalse(PhoneMount.isMountPoint(mount.mountPoint))
    }
}
