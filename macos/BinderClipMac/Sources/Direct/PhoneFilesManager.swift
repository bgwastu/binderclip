import CryptoKit
import Foundation

/// A mounted phone volume, abstracted so the lifecycle can be tested without `mount_nfs`.
protocol PhoneVolume: AnyObject {
    var mountPoint: URL { get }
    func unmount(_ completion: (() -> Void)?)
    func unmountNow()
}

extension PhoneMount: PhoneVolume {}

/// Decides when each phone's Finder volume exists. Main thread only.
///
/// - A phone is mounted while the user has chosen to show it and it is sharing its files.
/// - The volume stays while the phone is merely away (out of range, Mac asleep): requests fail fast
///   and browsed folders are served from the cache.
/// - It is unmounted when the user hides it, when the phone turns sharing off, and on quit.
/// - Unpairing also deletes the phone's cache.
final class PhoneFilesManager {
    typealias Mounter = (_ fileSystem: PhoneFileSystem, _ name: String, _ volumes: URL,
                         _ completion: @escaping (Result<PhoneVolume, PhoneMount.MountError>) -> Void) -> Void

    static let shownKey = "phoneFilesShownPeers"

    /// What the menu says about a phone's volume.
    enum Status: Equatable {
        case hidden
        /// Shown, but the phone is not connected (or has not said whether it shares).
        case waiting
        /// The connected phone has file sharing turned off, or storage access is not granted.
        case notSharing
        case mounting
        case mounted(URL)
        /// The last attempt failed; it is retried when the phone reconnects or the user toggles it.
        case failed
    }

    /// Called on the main thread whenever a phone's `status` changes.
    var onChange: (() -> Void)?

    private let hub: PhoneFilesHub
    private let cacheRoot: URL
    private let volumesDirectory: URL
    private let defaults: UserDefaults
    private let mounter: Mounter
    private let onLog: (String) -> Void
    private var names: [String: String] = [:]
    private var shown: Set<String>
    private var caches: [String: PhoneFilesCache] = [:]
    private var volumes: [String: PhoneVolume] = [:]
    private var mounting: Set<String> = []
    private var failed: Set<String> = []
    private var lastStatus: [String: Status] = [:]
    private var started = false

    init(hub: PhoneFilesHub, cacheRoot: URL, volumesDirectory: URL, defaults: UserDefaults,
         mounter: Mounter? = nil, onLog: @escaping (String) -> Void = { _ in }) {
        self.hub = hub
        self.cacheRoot = cacheRoot
        self.volumesDirectory = volumesDirectory
        self.defaults = defaults
        self.onLog = onLog
        self.mounter = mounter ?? { fileSystem, name, volumes, completion in
            PhoneMount.mount(fileSystem: fileSystem, name: name, volumes: volumes, onLog: onLog) { result in
                completion(result.map { $0 as PhoneVolume })
            }
        }
        shown = Set(defaults.stringArray(forKey: Self.shownKey) ?? [])
        hub.onAvailabilityChange = { [weak self] peerID in
            DispatchQueue.main.async { self?.evaluate(peerID) }
        }
    }

    /// Cleans up after an earlier run, then mounts the phones that should be shown.
    /// `peers` is the current roster; caches of phones no longer paired are deleted.
    func start(peers: [Peer], completion: (() -> Void)? = nil) {
        updatePeers(peers)
        let volumesDirectory = volumesDirectory
        let cacheRoot = cacheRoot
        let keep = Set(peers.map { Self.cacheName($0.id) })
        DispatchQueue.global(qos: .utility).async {
            let leftovers = PhoneMount.cleanUpLeftovers(in: volumesDirectory)
            if let names = try? FileManager.default.contentsOfDirectory(atPath: cacheRoot.path) {
                for name in names where !keep.contains(name) {
                    try? FileManager.default.removeItem(at: cacheRoot.appendingPathComponent(name))
                }
            }
            DispatchQueue.main.async {
                if leftovers > 0 { self.onLog("Phone files: removed \(leftovers) leftover volume(s)") }
                self.started = true
                for peerID in self.shown { self.evaluate(peerID) }
                completion?()
            }
        }
    }

    /// Follows roster changes: new names, and unpaired phones lose their volume, choice and cache.
    func updatePeers(_ peers: [Peer]) {
        names = Dictionary(peers.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let known = Set(peers.map(\.id))
        for peerID in shown.union(caches.keys).union(volumes.keys).union(mounting) where !known.contains(peerID) {
            forget(peerID)
        }
    }

    func isShown(_ peerID: String) -> Bool { shown.contains(peerID) }

    func mountPoint(_ peerID: String) -> URL? { volumes[peerID]?.mountPoint }

    func status(_ peerID: String) -> Status {
        guard shown.contains(peerID) else { return .hidden }
        if let volume = volumes[peerID] { return .mounted(volume.mountPoint) }
        if mounting.contains(peerID) { return .mounting }
        if hub.client(peerID)?.reportedState == false { return .notSharing }
        if failed.contains(peerID) { return .failed }
        return .waiting
    }

    func setShown(_ isShown: Bool, peerID: String) {
        if isShown { shown.insert(peerID) } else { shown.remove(peerID) }
        failed.remove(peerID)
        defaults.set(shown.sorted(), forKey: Self.shownKey)
        if !isShown {
            // Hiding a phone also drops what was cached from it.
            caches.removeValue(forKey: peerID)?.wipe()
        }
        evaluate(peerID)
    }

    /// Unmounts every volume before the app exits, so Finder is not left with a dead server.
    func shutdown() {
        hub.onAvailabilityChange = nil
        for volume in volumes.values { volume.unmountNow() }
        volumes.removeAll()
    }

    // MARK: Lifecycle

    private func evaluate(_ peerID: String) {
        guard started else { return }
        defer { notifyIfChanged(peerID) }
        let wanted = shown.contains(peerID) && names[peerID] != nil
        // A connected phone that says sharing is off removes the volume; one that is merely away keeps it.
        let refused = hub.client(peerID)?.reportedState == false
        if !wanted || refused {
            unmount(peerID)
        } else if hub.isAvailable(peerID), volumes[peerID] == nil, !mounting.contains(peerID) {
            mount(peerID)
        }
    }

    private func mount(_ peerID: String) {
        mounting.insert(peerID)
        let cache = cache(peerID)
        mounter(cache, names[peerID] ?? "Phone", volumesDirectory) { result in
            DispatchQueue.main.async {
                self.mounting.remove(peerID)
                switch result {
                case .failure(let error):
                    self.onLog("Phone files: mount failed (\(error))")
                    if self.shown.contains(peerID) { self.failed.insert(peerID) }
                    self.notifyIfChanged(peerID)
                case .success(let volume):
                    guard self.shown.contains(peerID), self.names[peerID] != nil else {
                        volume.unmount(nil)
                        return self.notifyIfChanged(peerID)
                    }
                    self.failed.remove(peerID)
                    self.volumes[peerID] = volume
                    self.onLog("Phone files: volume mounted")
                    // The phone may have changed its mind while we were mounting.
                    self.evaluate(peerID)
                }
            }
        }
    }

    private func unmount(_ peerID: String) {
        guard let volume = volumes.removeValue(forKey: peerID) else { return }
        volume.unmount(nil)
        onLog("Phone files: volume unmounted")
    }

    private func notifyIfChanged(_ peerID: String) {
        let status = status(peerID)
        guard lastStatus[peerID] != status else { return }
        lastStatus[peerID] = status
        onChange?()
    }

    private func forget(_ peerID: String) {
        unmount(peerID)
        shown.remove(peerID)
        failed.remove(peerID)
        lastStatus.removeValue(forKey: peerID)
        defaults.set(shown.sorted(), forKey: Self.shownKey)
        if let cache = caches.removeValue(forKey: peerID) {
            cache.wipe()
        } else {
            let directory = cacheRoot.appendingPathComponent(Self.cacheName(peerID))
            DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(at: directory) }
        }
    }

    private func cache(_ peerID: String) -> PhoneFilesCache {
        if let cache = caches[peerID] { return cache }
        let cache = PhoneFilesCache(upstream: hub.fileSystem(for: peerID),
                                    directory: cacheRoot.appendingPathComponent(Self.cacheName(peerID), isDirectory: true))
        caches[peerID] = cache
        return cache
    }

    /// Cache folders are named by a hash, so the folder name does not reveal the peer ID.
    static func cacheName(_ peerID: String) -> String {
        SHA256.hash(data: Data(peerID.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}
