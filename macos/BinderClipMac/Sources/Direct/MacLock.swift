import AppKit

enum DeviceRequest {
    static func valid(_ id: String) -> Bool {
        id.utf8.count == 32 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

/// All state and Accessibility calls are confined to the main queue.
final class MacLock {
    enum State: String { case locked, unlocked, unknown, denied, failed }
    private var observers = [NSObjectProtocol]()
    private var lastAttempt = -Double.infinity
    private var recent = [String]()
    var changed: (() -> Void)?
    var allowedPeer: String? {
        get { AppProfile.current.defaults.string(forKey: "lock-peer") }
        set { AppProfile.current.defaults.set(newValue, forKey: "lock-peer") }
    }

    init() {
        for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
            observers.append(DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name(name), object: nil, queue: .main
            ) { [weak self] _ in self?.changed?() })
        }
    }

    deinit {
        for observer in observers { DistributedNotificationCenter.default().removeObserver(observer) }
    }

    // WindowServer omits the lock flag in an active unlocked console session.
    static func session(_ info: [String: Any]?) -> State {
        guard let info, info[kCGSessionOnConsoleKey] as? Bool == true,
              info[kCGSessionLoginDoneKey] as? Bool == true else { return .unknown }
        guard let flag = info["CGSSessionScreenIsLocked"] else { return .unlocked }
        guard let locked = flag as? Bool else { return .unknown }
        return locked ? .locked : .unlocked
    }

    private func screen() -> State {
        Self.session(CGSessionCopyCurrentDictionary() as? [String: Any])
    }

    private func lockItem() -> AXUIElement? {
        // Use Finder's Apple menu even when the frontmost app has custom or missing menus.
        guard AXIsProcessTrusted(),
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder")
                .first(where: { $0.bundleURL?.path == "/System/Library/CoreServices/Finder.app" }) else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.25)
        func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(element, name as CFString, &value)
            return value
        }
        func children(_ element: AXUIElement) -> [AXUIElement] {
            attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }
        guard let bar = attribute(root, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID(),
              let apple = children(bar as! AXUIElement).first, let menu = children(apple).first else { return nil }
        // Match the system action across locales. Never fall back to a menu index or keystroke.
        return children(menu).first {
            attribute($0, kAXIdentifierAttribute) as? String == "_lockScreenRequested:" &&
            attribute($0, kAXEnabledAttribute) as? Bool == true
        }
    }

    func handle(peer: String, id: String, request: Bool, reply: @escaping (String) -> Void) {
        guard DeviceRequest.valid(id) else { return }
        func respond(_ state: State) { reply(id + "," + state.rawValue) }
        guard allowedPeer == peer, AXIsProcessTrusted() else { return respond(.denied) }
        let current = screen()
        guard current == .unlocked else { return respond(current) }
        guard let item = lockItem() else { return respond(.unknown) }
        guard request else { return respond(.unlocked) }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastAttempt >= 3, !recent.contains(id) else { return respond(.failed) }
        recent = Array((recent + [id]).suffix(32))
        lastAttempt = now
        guard screen() == .unlocked, AXUIElementPerformAction(item, kAXPressAction as CFString) == .success else {
            return respond(.failed)
        }
        func confirm(_ remaining: Int) {
            if screen() == .locked { return respond(.locked) }
            guard remaining > 0 else { return respond(.failed) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { confirm(remaining - 1) }
        }
        confirm(15)
    }
}
