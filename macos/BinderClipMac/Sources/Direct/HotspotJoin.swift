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
    private var manualID: UUID?
    private var manualProcess: Process?
    private let rememberedKey = "manual-hotspot-networks"

    func rememberedNetwork(for peer: String) -> String? {
        if peer == peerID { return defaults.dictionary(forKey: key)?["network"] as? String }
        return defaults.dictionary(forKey: rememberedKey)?[peer] as? String
    }

    func remember(_ network: String?, for peer: String) {
        var saved = defaults.dictionary(forKey: rememberedKey) as? [String: String] ?? [:]
        saved[peer] = network
        defaults.set(saved, forKey: rememberedKey)
    }

    // A user-initiated switch may leave the current network. Automatic retries never do.
    func joinNow(_ network: String, peer: String, completion: @escaping (Bool) -> Void) {
        cancelManual()
        cancelAttempts()
        if monitor?.currentPath.status == .unsatisfied { schedule(after: 15) }
        let id = UUID()
        manualID = id
        func attempt(_ remaining: Int) {
            guard manualID == id else { return }
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let wifi = CWWiFiClient.shared().interface()
                let device = wifi?.interfaceName
                let password = self?.credentials.read(peer: peer, network: network)
                let saved = password != nil || (device.map { Self.savedNetworks(device: $0).contains(network) } ?? false)
                DispatchQueue.main.async {
                    guard let self, self.manualID == id else { return }
                    guard saved, let device, wifi?.powerOn() == true else {
                        self.manualID = nil
                        completion(false)
                        return
                    }
                    let join = Self.joinCommand(device, network, password)
                    self.manualProcess = join
                    // networksetup reports some association failures on stdout with exit code zero.
                    let output = Pipe()
                    join.standardOutput = output
                    join.terminationHandler = { [weak self] proc in
                        let empty = output.fileHandleForReading.readDataToEndOfFile().isEmpty
                        let ok = proc.terminationStatus == 0 && empty && wifi?.wlanChannel() != nil
                        DispatchQueue.main.async {
                            guard let self, self.manualID == id else { return }
                            self.manualProcess = nil
                            if !ok && remaining > 0 {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { attempt(remaining - 1) }
                            } else {
                                self.manualID = nil
                                if ok { self.onWiFiAvailable?() }
                                completion(ok)
                            }
                        }
                    }
                    do { try join.run() } catch {
                        self.manualID = nil
                        self.manualProcess = nil
                        completion(false)
                        return
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak join] in
                        if let join, join.isRunning { join.terminate() }
                    }
                }
            }
        }
        attempt(3)
    }

    func cancelManual() {
        manualID = nil
        if let manualProcess, manualProcess.isRunning { manualProcess.terminate() }
        manualProcess = nil
    }
    var onWiFiAvailable: (() -> Void)?

    static func nextDelay(_ seconds: Int) -> Int { min(300, seconds * 2) }

    static func canAttempt(powered: Bool, active: Bool, associated: Bool, saved: Bool) -> Bool {
        powered && active && !associated && saved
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
        if let saved = defaults.dictionary(forKey: rememberedKey) {
            for id in saved.keys where !peers.contains(where: { $0.id == id }) { remember(nil, for: id) }
        }
        guard let peerID else { return }
        guard peers.contains(where: { $0.id == peerID && $0.platform == "Android" }) else {
            disable()
            return
        }
        guard monitor == nil else { return }
        let watcher = NWPathMonitor(requiredInterfaceType: .wifi)
        monitor = watcher
        watcher.pathUpdateHandler = { [weak self, weak watcher] path in
            guard let self, let watcher, self.monitor === watcher else { return }
            if path.status == .unsatisfied {
                if self.retry == nil { self.schedule(after: 5) }
            } else {
                if path.status == .satisfied && self.retry != nil {
                    self.onWiFiAvailable?()
                }
                self.cancelAttempts()
            }
        }
        watcher.start(queue: .main)
    }

    func stop() {
        cancelManual()
        monitor?.cancel()
        monitor = nil
        cancelAttempts()
    }

    private func cancelAttempts() {
        retry?.cancel()
        retry = nil
        checkID = nil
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
        delay = Self.nextDelay(delay)
        guard manualID == nil else { return }
        if let process, process.isRunning { process.terminate(); return }
        guard checkID == nil, let owner = peerID, let target = defaults.dictionary(forKey: key)?["network"] as? String else { return }
        let id = UUID()
        checkID = id
        DispatchQueue.global(qos: .utility).async { [weak self, weak watcher = monitor] in
            let password = self?.credentials.read(peer: owner, network: target)
            let device = Self.idleInterface(for: target, provisioned: password != nil)
            DispatchQueue.main.async {
                guard let self, self.checkID == id else { return }
                self.checkID = nil
                guard let device, let watcher, watcher === self.monitor,
                      watcher.currentPath.status == .unsatisfied, self.process?.isRunning != true else { return }
                let join = Self.joinCommand(device, target, password)
                self.process = join
                try? join.run()
                EnergyCounters.add("hotspotAttempts")
            }
        }
    }

    private static func idleInterface(for target: String, provisioned: Bool) -> String? {
        guard let wifi = CWWiFiClient.shared().interface(), let device = wifi.interfaceName,
              wifi.powerOn(), wifi.wlanChannel() == nil else { return nil }
        let saved = provisioned || savedNetworks(device: device).contains(target)
        return canAttempt(powered: wifi.powerOn(), active: wifi.serviceActive(),
                          associated: wifi.wlanChannel() != nil, saved: saved) ? device : nil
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
