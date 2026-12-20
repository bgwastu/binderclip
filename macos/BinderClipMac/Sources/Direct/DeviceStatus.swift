import Foundation
import IOKit.ps
import Network

struct DeviceStatus: Equatable {
    let network: String
    let battery: Int
    let charging: Bool
    let hotspot: Bool
    enum Warning { case low, critical, charging }
    var warning: Warning? {
        guard (0..<20).contains(battery) else { return nil }
        return charging ? .charging : (battery < 10 ? .critical : .low)
    }

    init?(wire: String) {
        guard wire.utf8.count <= 32 else { return nil }
        let fields = wire.split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count == 4, ["wifi", "wired", "cell", "offline", "online", "unknown"].contains(fields[0]),
              let percent = Int(fields[1]), (-1...100).contains(percent),
              ["0", "1"].contains(fields[2]), ["0", "1"].contains(fields[3]) else { return nil }
        network = String(fields[0])
        battery = percent
        charging = fields[2] == "1"
        hotspot = fields[3] == "1"
    }

    static func macWire(network: String) -> String {
        var level = -1
        var charging = false
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for source in list {
                guard let data = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                      data[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                      let capacity = data[kIOPSCurrentCapacityKey] as? Int,
                      let maximum = data[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { continue }
                level = min(100, max(0, capacity * 100 / maximum))
                charging = data[kIOPSIsChargingKey] as? Bool ?? false
                break
            }
        }
        return [network, String(level), charging ? "1" : "0", "0"].joined(separator: ",")
    }
}

/// Main queue only. The default route alone cannot distinguish a captive network from internet access.
final class MacConnectivity {
    private var monitor: NWPathMonitor?
    private var check: URLSessionDataTask?
    private var lastCheck = Date.distantPast
    private let session = URLSession(configuration: .ephemeral)
    private(set) var network = "unknown"
    var changed: (() -> Void)?

    func start() {
        guard monitor == nil else { return }
        let watcher = NWPathMonitor()
        monitor = watcher
        watcher.pathUpdateHandler = { [weak self, weak watcher] path in
            guard let self, let watcher, self.monitor === watcher else { return }
            self.check?.cancel()
            self.check = nil
            self.lastCheck = .distantPast
            self.set(path.status == .satisfied ? self.route(path) : "offline")
        }
        watcher.start(queue: .main)
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
        check?.cancel()
        check = nil
        network = "unknown"
    }

    private func route(_ path: NWPath) -> String {
        if path.usesInterfaceType(.wifi) { return "wifi" }
        if path.usesInterfaceType(.wiredEthernet) { return "wired" }
        return "online"
    }

    private func set(_ value: String) {
        guard value != network else { return }
        network = value
        changed?()
    }

    func refresh() {
        guard let watcher = monitor, watcher.currentPath.status == .satisfied, check == nil,
              Date().timeIntervalSince(lastCheck) > 60 else { return }
        lastCheck = Date()
        let request = URLRequest(url: URL(string: "https://captive.apple.com/hotspot-detect.html")!,
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        let stamp = lastCheck
        check = session.dataTask(with: request) { [weak self, weak watcher] data, response, _ in
            let online = (response as? HTTPURLResponse)?.statusCode == 200 &&
                String(decoding: data ?? Data(), as: UTF8.self).contains("Success")
            DispatchQueue.main.async {
                guard let self, let watcher, watcher === self.monitor, stamp == self.lastCheck else { return }
                self.check = nil
                self.set(online ? self.route(watcher.currentPath) : "offline")
            }
        }
        check?.resume()
    }
}
