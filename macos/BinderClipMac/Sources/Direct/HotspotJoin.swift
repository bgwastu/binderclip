import CoreWLAN
import Foundation
import Network

/// Owned by the app delegate on the main queue. No monitor until explicitly enabled.
final class HotspotJoin {
    let credentials = HotspotCredential()
    private let defaults: UserDefaults
    private let key = "phone-hotspot"
    private var monitor: NWPathMonitor?
    private var retry: DispatchWorkItem?
    private var process: Process?
    private var delay = 15
    private var checkID: UUID?
    private var probe: URLSessionDataTask?
    private let session = URLSession(configuration: .ephemeral)
    private var offlineSince: TimeInterval?
    var onWiFiAvailable: (() -> Void)?

    func rememberedNetwork(for peer: String) -> String? {
        guard peer == peerID else { return nil }
        return defaults.dictionary(forKey: key)?["network"] as? String
    }

    static func nextDelay(_ seconds: Int) -> Int { min(300, seconds * 2) }

    static func canAttempt(offlineSince: TimeInterval?, now: TimeInterval, powered: Bool,
                           active: Bool, visible: Bool, alreadyJoined: Bool) -> Bool {
        guard let offlineSince else { return false }
        return now - offlineSince >= 15 && powered && active && visible && !alreadyJoined
    }

    var peerID: String? { defaults.dictionary(forKey: key)?["peer"] as? String }

    init(defaults: UserDefaults) { self.defaults = defaults }

    func select(peer: String, network: String) {
        stop()
        defaults.set(["peer": peer, "network": network], forKey: key)
    }

    func disable() {
        stop()
        defaults.removeObject(forKey: key)
    }

    func update(peers: [Peer]) {
        guard let peerID else { return }
        guard peers.contains(where: { $0.id == peerID && $0.platform == "Android" }) else {
            disable()
            return
        }
        guard monitor == nil else { return }
        let watcher = NWPathMonitor()
        monitor = watcher
        watcher.pathUpdateHandler = { [weak self, weak watcher] path in
            guard let self, let watcher, self.monitor === watcher else { return }
            self.cancelAttempts()
            if path.status == .satisfied { self.onWiFiAvailable?() }
            self.evaluate()
        }
        watcher.start(queue: .main)
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
        cancelAttempts()
    }

    private func cancelAttempts() {
        retry?.cancel()
        retry = nil
        checkID = nil
        probe?.cancel()
        probe = nil
        offlineSince = nil
        delay = 15
        if let process, process.isRunning { process.terminate() }
        process = nil
    }

    private func schedule(after seconds: Int) {
        retry?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.evaluate() }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(seconds), execute: work)
    }

    private func evaluate() {
        guard let monitor else { return }
        let id = UUID()
        checkID = id
        if monitor.currentPath.status == .unsatisfied {
            offline(id)
        } else {
            checkInternet(id, fallback: false)
        }
    }

    // A single blocked connectivity endpoint must not cause a Wi-Fi switch.
    private func checkInternet(_ id: UUID, fallback: Bool) {
        let endpoint = fallback ? "https://connectivitycheck.gstatic.com/generate_204" :
            "https://captive.apple.com/hotspot-detect.html"
        let request = URLRequest(url: URL(string: endpoint)!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
        probe = session.dataTask(with: request) { [weak self] data, response, _ in
            let code = (response as? HTTPURLResponse)?.statusCode
            let online = fallback ? code == 204 : code == 200 && String(decoding: data ?? Data(), as: UTF8.self).contains("Success")
            DispatchQueue.main.async {
                guard let self, self.checkID == id else { return }
                self.probe = nil
                if online {
                    self.offlineSince = nil
                    self.delay = 15
                    self.schedule(after: 60)
                } else if !fallback {
                    self.checkInternet(id, fallback: true)
                } else {
                    self.offline(id)
                }
            }
        }
        probe?.resume()
    }

    private func offline(_ id: UUID) {
        let now = ProcessInfo.processInfo.systemUptime
        guard let since = offlineSince else {
            offlineSince = now
            schedule(after: 15)
            return
        }
        guard let owner = peerID, let target = rememberedNetwork(for: owner) else { return }
        schedule(after: delay)
        delay = Self.nextDelay(delay)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let wifi = CWWiFiClient.shared().interface(), let device = wifi.interfaceName,
                  wifi.powerOn(), wifi.serviceActive(), wifi.ssid() != target,
                  let password = self?.credentials.read(peer: owner, network: target),
                  let matches = try? wifi.scanForNetworks(withSSID: Data(target.utf8)),
                  Self.canAttempt(offlineSince: since, now: now, powered: wifi.powerOn(),
                                  active: wifi.serviceActive(), visible: !matches.isEmpty,
                                  alreadyJoined: wifi.ssid() == target) else { return }
            DispatchQueue.main.async {
                guard let self, self.checkID == id, self.monitor != nil, self.process?.isRunning != true else { return }
                let join = Self.joinCommand(device, target, password)
                self.process = join
                do { try join.run() } catch { return }
                EnergyCounters.add("hotspotAttempts")
                DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak join] in
                    if let join, join.isRunning { join.terminate() }
                }
            }
        }
    }

    static func joinCommand(_ device: String, _ network: String, _ password: Data?) -> Process {
        var arguments = ["-setairportnetwork", device, network]
        if password != nil { arguments.append("-") }
        let join = command(arguments)
        if let password {
            // A Wi-Fi password fits in the pipe before launch. Never put it in argv.
            let pipe = Pipe()
            pipe.fileHandleForWriting.write(password + Data([10]))
            pipe.fileHandleForWriting.closeFile()
            join.standardInput = pipe
        }
        return join
    }

    private static func command(_ arguments: [String]) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }
}
