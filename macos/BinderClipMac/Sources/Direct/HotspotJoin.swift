import CoreWLAN
import Foundation
import Network

/// Owned by the app delegate on the main queue. No monitor until explicitly enabled.
final class HotspotJoin {
    private let defaults: UserDefaults
    private let key = "phone-hotspot"
    private var monitor: NWPathMonitor?
    private var retry: DispatchWorkItem?
    private var process: Process?
    private var delay = 15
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
        guard let phone = peers.first(where: { $0.id == peerID && $0.platform == "Android" }) else {
            disable()
            return
        }
        guard !phone.connected else { stop(); return }
        guard monitor == nil else { return }
        let watcher = NWPathMonitor(requiredInterfaceType: .wifi)
        monitor = watcher
        watcher.pathUpdateHandler = { [weak self, weak watcher] path in
            guard let self, let watcher, self.monitor === watcher else { return }
            if path.status == .unsatisfied {
                if self.retry == nil { self.schedule(after: 5) }
            } else {
                self.cancelAttempts()
            }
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
        delay = 15
        if let process, process.isRunning { process.terminate() }
        process = nil
    }

    private func schedule(after seconds: Int) {
        let work = DispatchWorkItem { [weak self] in self?.attempt() }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(seconds), execute: work)
    }

    private func attempt() {
        guard monitor?.currentPath.status == .unsatisfied else { cancelAttempts(); return }
        schedule(after: delay)
        delay = min(300, delay * 2)
        if let process, process.isRunning { process.terminate(); return }
        guard let target = defaults.dictionary(forKey: key)?["network"] as? String else { return }
        DispatchQueue.global(qos: .utility).async { [weak self, weak watcher = monitor] in
            guard let wifi = CWWiFiClient.shared().interface(), let device = wifi.interfaceName,
                  wifi.powerOn(), wifi.serviceActive(), wifi.wlanChannel() == nil,
                  Self.savedNetworks(device: device).contains(target), wifi.wlanChannel() == nil else { return }
            DispatchQueue.main.async {
                guard let self, let watcher, watcher === self.monitor,
                      watcher.currentPath.status == .unsatisfied, self.process?.isRunning != true else { return }
                let join = Self.command(["-setairportnetwork", device, target])
                self.process = join
                try? join.run()
                EnergyCounters.add("hotspotAttempts")
            }
        }
    }

    private static func command(_ arguments: [String]) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }

    static func savedNetworks(device: String? = CWWiFiClient.shared().interface()?.interfaceName) -> [String] {
        guard let device else { return [] }
        let list = command(["-listpreferredwirelessnetworks", device])
        let output = Pipe()
        list.standardOutput = output
        do { try list.run() } catch { return [] }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        list.waitUntilExit()
        guard list.terminationStatus == 0 else { return [] }
        return parseNetworks(String(decoding: data, as: UTF8.self))
    }

    static func parseNetworks(_ output: String) -> [String] {
        output.split(separator: "\n").dropFirst().compactMap { line in
            guard line.first == "\t", line.count > 1 else { return nil }
            return String(line.dropFirst())
        }
    }
}
