import Darwin
import Foundation

/// One phone's Finder volume: a fresh loopback NFS server (fresh export token and handle generation)
/// mounted with the system's `mount_nfs`, which needs neither root nor a signed extension.
/// A server whose mount failed is discarded, never retried, so a handle claimed in a race is useless.
final class PhoneMount: @unchecked Sendable {
    enum MountError: Error, Equatable { case server, mountPoint, mountFailed(Int32), timedOut }

    /// Longer than the phone client's 10 s timeout, so the kernel never resends a slow read and makes
    /// the phone read it twice. `soft` with a `deadtimeout` lets a dead server fail instead of hanging
    /// Finder, and the kernel unmounts it on its own if the app is gone.
    /// `nobrowse` keeps Finder from advertising the NFS host as a location. BinderClip opens the
    /// phone's named mount point directly.
    static let mountOptions = [
        "vers=3", "tcp", "rdonly", "nosuid", "nodev", "nobrowse", "soft", "intr", "locallocks",
        "timeo=150", "retrans=2", "deadtimeout=60", "rsize=1048576", "readahead=8",
    ]

    let mountPoint: URL
    private let server: NFSServer
    private let exportPath: String
    private let queue = DispatchQueue(label: "net.wastu.binderclip.phone-mount")
    private var mounted = false

    /// Mounts `fileSystem` at a new folder named after the phone inside `volumes`.
    static func mount(fileSystem: PhoneFileSystem, name: String, volumes: URL,
                      onLog: @escaping (String) -> Void = { _ in },
                      completion: @escaping (Result<PhoneMount, MountError>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let mountPoint = makeMountPoint(in: volumes, name: name) else { return completion(.failure(.mountPoint)) }
            let token = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
            // Finder uses the last component of the NFS export as its title.
            let exportPath = "/\(token)/\(mountPoint.lastPathComponent)"
            let program = NFSProgram(fileSystem: fileSystem, exportPath: exportPath, uid: getuid(), gid: getgid())
            let mount = PhoneMount(mountPoint: mountPoint, server: NFSServer(program: program, onLog: onLog), exportPath: exportPath)
            mount.start { result in
                if case .failure = result { mount.discard() }
                completion(result.map { mount })
            }
        }
    }

    private init(mountPoint: URL, server: NFSServer, exportPath: String) {
        self.mountPoint = mountPoint
        self.server = server
        self.exportPath = exportPath
    }

    private func start(_ completion: @escaping (Result<Void, MountError>) -> Void) {
        server.start { result in
            guard case .success(let port) = result else { return completion(.failure(.server)) }
            self.queue.async {
                let options = (Self.mountOptions + ["port=\(port)", "mountport=\(port)"]).joined(separator: ",")
                let status = Self.run("/sbin/mount_nfs", ["-o", options, "127.0.0.1:" + self.exportPath, self.mountPoint.path], timeout: 30)
                switch status {
                case 0?: self.mounted = true; completion(.success(()))
                case nil: completion(.failure(.timedOut))
                case let code?: completion(.failure(.mountFailed(code)))
                }
            }
        }
    }

    /// Unmounts (forcing it if something holds the volume open), stops the server and removes the
    /// empty mount point. Synchronous, for app termination; `unmount(completion:)` otherwise.
    func unmountNow() {
        queue.sync { self.unmountLocked() }
    }

    func unmount(_ completion: (() -> Void)? = nil) {
        queue.async {
            self.unmountLocked()
            completion?()
        }
    }

    /// Renaming a volume can wait for open file handles to close.
    func unmountIfIdle(_ completion: @escaping (Bool) -> Void) {
        queue.async {
            if self.mounted, Darwin.unmount(self.mountPoint.path, 0) != 0, Self.isMountPoint(self.mountPoint) {
                return completion(false)
            }
            self.mounted = false
            self.discard()
            completion(true)
        }
    }

    private func unmountLocked() {
        if mounted {
            Self.forceUnmount(mountPoint)
            mounted = false
        }
        discard()
    }

    private func discard() {
        server.stop()
        Self.removeMountPoint(mountPoint)
    }

    // MARK: Mount points

    /// A Finder-friendly folder name: no slashes or colons, no leading dot, at most 64 characters.
    static func volumeName(_ raw: String) -> String {
        var name = raw.precomposedStringWithCanonicalMapping
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        name = String(name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix(".") { name.removeFirst() }
        name = String(name.prefix(64)).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Phone" : name
    }

    /// Creates an empty folder for the mount, adding " 2", " 3"… if the name is taken.
    static func makeMountPoint(in volumes: URL, name: String) -> URL? {
        let fileManager = FileManager.default
        guard (try? fileManager.createDirectory(at: volumes, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])) != nil else { return nil }
        let base = volumeName(name)
        for index in 1...50 {
            let url = volumes.appendingPathComponent(index == 1 ? base : "\(base) \(index)", isDirectory: true)
            if (try? fileManager.createDirectory(at: url, withIntermediateDirectories: false,
                                                 attributes: [.posixPermissions: 0o700])) != nil { return url }
            // A leftover empty folder from an earlier run can be reused.
            if !isMountPoint(url), (try? fileManager.contentsOfDirectory(atPath: url.path))?.isEmpty == true { return url }
        }
        return nil
    }

    /// Removes the mount point only if it is an empty, unmounted folder; never deletes contents.
    static func removeMountPoint(_ url: URL) {
        guard !isMountPoint(url) else { return }
        rmdir(url.path)
    }

    static func isMountPoint(_ url: URL) -> Bool {
        mounts().contains { $0.onName == realPath(url) }
    }

    // MARK: Leftovers

    /// Force-unmounts loopback NFS volumes under `volumes` that an earlier run left behind (after a
    /// crash, say), then removes their empty folders. Returns how many were unmounted.
    @discardableResult
    static func cleanUpLeftovers(in volumes: URL) -> Int {
        let root = realPath(volumes) + "/"
        var count = 0
        for mount in mounts() where mount.type == "nfs" && mount.onName.hasPrefix(root)
            && (mount.fromName.hasPrefix("127.0.0.1:") || mount.fromName.hasPrefix("localhost:")) {
            if forceUnmount(URL(fileURLWithPath: mount.onName)) { count += 1 }
        }
        if let names = try? FileManager.default.contentsOfDirectory(atPath: volumes.path) {
            for name in names { removeMountPoint(volumes.appendingPathComponent(name)) }
        }
        return count
    }

    /// The path the mount table uses. (`resolvingSymlinksInPath` drops "/private", which the table keeps.)
    static func realPath(_ url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else { return url.standardizedFileURL.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    @discardableResult
    private static func forceUnmount(_ url: URL) -> Bool {
        if Darwin.unmount(url.path, 0) == 0 { return true }
        return Darwin.unmount(url.path, MNT_FORCE) == 0
    }

    struct MountEntry: Equatable {
        let type: String
        let fromName: String
        let onName: String
    }

    static func mounts() -> [MountEntry] {
        var buffer: UnsafeMutablePointer<statfs>?
        let count = getmntinfo(&buffer, MNT_NOWAIT)
        guard count > 0, let buffer else { return [] }
        return (0..<Int(count)).map { index in
            var entry = buffer[index]
            func string<T>(_ field: inout T) -> String {
                withUnsafePointer(to: &field) { $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<T>.size) { String(cString: $0) } }
            }
            return MountEntry(type: string(&entry.f_fstypename), fromName: string(&entry.f_mntfromname),
                              onName: string(&entry.f_mntonname))
        }
    }

    // MARK: Processes

    /// Runs a tool without a shell; its exit status, or nil if it had to be stopped after `timeout`.
    static func run(_ tool: String, _ arguments: [String], timeout: TimeInterval) -> Int32? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch { return -1 }
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = finished.wait(timeout: .now() + 2)
            return nil
        }
        return process.terminationStatus
    }
}
