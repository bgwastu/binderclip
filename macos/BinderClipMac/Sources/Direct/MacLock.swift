import CoreGraphics
import Darwin
import Foundation

enum DeviceRequest {
    static func valid(_ id: String) -> Bool {
        id.utf8.count == 32 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

/// All session queries and lock requests run on the main queue.
final class MacLock {
    enum State: String { case locked, unlocked, unknown, failed }
    private var observers = [NSObjectProtocol]()
    private var lastAttempt = -Double.infinity
    private var recent = [String]()
    var changed: (() -> Void)?

    // This private entry point can disappear. Keep the framework loaded for the
    // lifetime of the function pointer, and disable locking if resolution fails.
    private static let systemLock: (() -> Void)? = {
        let path = "/System/Library/PrivateFrameworks/login.framework/Versions/Current/login"
        guard let library = dlopen(path, RTLD_NOW | RTLD_LOCAL) else { return nil }
        guard let symbol = dlsym(library, "SACLockScreenImmediate") else {
            dlclose(library)
            return nil
        }
        let lock = unsafeBitCast(symbol, to: (@convention(c) () -> Void).self)
        return { lock() }
    }()

    private let screen: () -> State
    private let lock: (() -> Void)?

    convenience init() {
        self.init(screen: { MacLock.session(CGSessionCopyCurrentDictionary() as? [String: Any]) },
                  lock: MacLock.systemLock)
    }

    init(screen: @escaping () -> State, lock: (() -> Void)?) {
        self.screen = screen
        self.lock = lock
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

    func handle(id: String, request: Bool, reply: @escaping (String) -> Void) {
        guard DeviceRequest.valid(id) else { return }
        func respond(_ state: State) { reply(id + "," + state.rawValue) }
        let current = screen()
        guard current == .unlocked else { return respond(current) }
        guard let lock else { return respond(.unknown) }
        guard request else { return respond(.unlocked) }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastAttempt >= 3, !recent.contains(id) else { return respond(.failed) }
        recent = Array((recent + [id]).suffix(32))
        lastAttempt = now
        lock()
        // The call itself does not establish that the session actually locked.
        func confirm(_ remaining: Int) {
            if screen() == .locked { return respond(.locked) }
            guard remaining > 0 else { return respond(.failed) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { confirm(remaining - 1) }
        }
        confirm(15)
    }
}
