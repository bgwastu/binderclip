import Darwin
import Foundation
import Network
import SystemConfiguration

private final class DynamicStoreTarget {
    weak var server: WebSocketServer?
    init(_ server: WebSocketServer) { self.server = server }
}

extension WebSocketServer {
    func startPathMonitor() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.pathDebounce?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.handlePathUpdate(path)
            }
            self.pathDebounce = work
            self.queue.asyncAfter(deadline: .now() + 0.2, execute: work)
        }
        monitor.start(queue: queue)
        self.pathMonitor = monitor
    }

    private func handlePathUpdate(_ path: NWPath) {
        guard lifecycle.active else { return }
        let satisfied = path.status == .satisfied
        let regained = satisfied && !lastPathSatisfied
        lastPathSatisfied = satisfied
        if !satisfied {
            refreshAddresses(reason: "path-unsatisfied")
            onLog?("Default path unsatisfied")
            return
        }
        if regained {
            refreshAddresses(reason: "path-regained")
        }
    }

    func startAddressWatch() {
        lastLocalAddresses = Self.localAddresses()
        let box = DynamicStoreTarget(self)
        var context = SCDynamicStoreContext(
            version: 0,
            info: Unmanaged.passRetained(box).toOpaque(),
            retain: { pointer in
                _ = Unmanaged<DynamicStoreTarget>.fromOpaque(pointer).retain()
                return pointer
            },
            release: { pointer in
                Unmanaged<DynamicStoreTarget>.fromOpaque(pointer).release()
            },
            copyDescription: nil
        )
        let store = SCDynamicStoreCreate(
            nil,
            "net.wastu.binderclip.addresses" as CFString,
            { _, _, info in
                guard let info else { return }
                Unmanaged<DynamicStoreTarget>.fromOpaque(info).takeUnretainedValue().server?.scheduleAddressRefresh()
            },
            &context
        )
        Unmanaged.passUnretained(box).release()
        if let store {
            let patterns = ["State:/Network/Interface/.*/IPv4", "State:/Network/Global/IPv4"] as CFArray
            if SCDynamicStoreSetNotificationKeys(store, nil, patterns),
               let source = SCDynamicStoreCreateRunLoopSource(nil, store, 0) {
                CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
                dynamicStoreSource = source
            }
            dynamicStore = store
        }
        let sampler = DispatchSource.makeTimerSource(queue: queue)
        let interval = dynamicStoreSource == nil ? 30 : 120
        sampler.schedule(deadline: .now() + .seconds(interval), repeating: .seconds(interval), leeway: .seconds(5))
        sampler.setEventHandler { [weak self] in
            self?.refreshAddresses(reason: "sample")
        }
        sampler.resume()
        addressSampler = sampler
    }

    func stopAddressWatch() {
        addressDebounce?.cancel()
        addressDebounce = nil
        addressSampler?.cancel()
        addressSampler = nil
        let store = dynamicStore
        let source = dynamicStoreSource
        dynamicStoreSource = nil
        dynamicStore = nil
        if let store {
            SCDynamicStoreSetNotificationKeys(store, nil, nil)
        }
        if let source {
            // Safe asynchronously because SCDynamicStore holds a weak-target box, avoiding main-queue deadlock.
            DispatchQueue.main.async {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
        }
    }

    func scheduleAddressRefresh() {
        queue.async { [weak self] in
            guard let self, self.lifecycle.active else { return }
            self.addressDebounce?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.refreshAddresses(reason: "interfaces") }
            self.addressDebounce = work
            self.queue.asyncAfter(deadline: .now() + 0.2, execute: work)
        }
    }

    private func refreshAddresses(reason: String) {
        guard lifecycle.active else { return }
        EnergyCounters.add("network.address.sample")
        let addresses = Self.localAddresses()
        guard addresses != lastLocalAddresses else { return }
        if reason == "sample" { EnergyCounters.add("network.address.sampleChange") }
        lastLocalAddresses = addresses
        refreshBonjour()
        broadcastCurrentEndpoints()
        evictSessionsMissingBind(currentLocals: addresses)
        publishPresence()
        onLog?("Addresses changed (\(reason)): \(addresses.joined(separator: ", "))")
    }

    private func evictSessionsMissingBind(currentLocals: [String]) {
        for session in activeSessions.values where SessionLiveness.shouldEvict(boundLocal: session.boundLocalAddress, currentLocals: currentLocals) {
            onLog?("Evicting session bound to \(session.boundLocalAddress ?? "unknown")")
            handleConnectionClosed(session: session)
        }
    }

    func bindSession(_ session: WebSocketSession) {
        let remote = session.remoteHostString() ?? ""
        session.boundLocalAddress = SessionLiveness.boundLocalAddress(remote: remote, localAddresses: lastLocalAddresses)
        session.lastHeard = SessionLiveness.now()
    }

    public static func localAddresses() -> [String] {
        var addresses: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }

        var ptr = first
        while true {
            let flags = Int32(ptr.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            let isRunning = (flags & IFF_RUNNING) != 0

            if isUp && isRunning && !isLoopback, let addr = ptr.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: hostname)
                    if !ip.hasPrefix("169.254.") && ip != "127.0.0.1" {
                        addresses.append(ip)
                    }
                }
            }
            guard let next = ptr.pointee.ifa_next else { break }
            ptr = next
        }
        return addresses
    }
}
