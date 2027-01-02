import AppKit
import ApplicationServices
import CoreServices

/// What a device's "Send browser tab" menu item carries: the URL it displays and sends.
struct BrowserTabTarget {
    let url: URL
    let peerId: String?
}

/// Finds the front tab of the frontmost supported browser.
///
/// `NSAppleScript` answers only as fast as the browser does, and not at all while the Automation
/// prompt is up. The status menu must open instantly, so every read runs on a private queue and
/// lands in `cached`; the menu renders from the cache and refreshes it just after opening.
final class BrowserTabReader {
    enum RemoteResult {
        case page(URL, title: String? = nil)
        case tabs([[String: String]])
        case disabled
        case unavailable
        case permissionRequired
        case safariAccessibilityRequired
    }

    struct Tab {
        let browser: String
        let url: URL
    }

    struct Browser: Equatable {
        let bundleId: String
        let name: String
        let isChromium: Bool
    }

    static let browsers: [Browser] = [
        Browser(bundleId: "com.brave.Browser", name: "Brave", isChromium: true),
        Browser(bundleId: "com.google.Chrome", name: "Google Chrome", isChromium: true),
        Browser(bundleId: "com.google.Chrome.canary", name: "Google Chrome Canary", isChromium: true),
        Browser(bundleId: "company.thebrowser.Browser", name: "Arc", isChromium: true),
        Browser(bundleId: "com.microsoft.edgemac", name: "Microsoft Edge", isChromium: true),
        Browser(bundleId: "com.vivaldi.Vivaldi", name: "Vivaldi", isChromium: true),
        Browser(bundleId: "com.operasoftware.Opera", name: "Opera", isChromium: true),
        Browser(bundleId: "com.kagi.kagisafari", name: "Orion", isChromium: true),
        Browser(bundleId: "com.apple.Safari", name: "Safari", isChromium: false),
        Browser(bundleId: "com.apple.SafariTechnologyPreview", name: "Safari Technology Preview", isChromium: false),
    ]

    /// Called on the main queue with the Automation permission state the read discovered.
    var onAutomationPermission: ((Bool) -> Void)?
    /// Called on the main queue after each read, with nil when no browser has a page open.
    var onRead: ((Tab?) -> Void)?
    var useSafariAccessibility = false

    private(set) var cached: Tab?

    private let queue = DispatchQueue(label: "net.wastu.binderclip.browser-tab", qos: .utility)
    private let remoteQueue = DispatchQueue(label: "net.wastu.binderclip.remote-browser-tab", qos: .userInitiated)
    private var readInFlight = false
    private var readQueued = false
    private var lastReadAt = Date.distantPast
    private var lastActiveBrowser: String?
    private var remoteReadInFlight = false

    static func isSupported(bundleId: String) -> Bool {
        browsers.contains { $0.bundleId == bundleId }
    }

    /// Running browsers worth asking, frontmost first. A read only queries the first few so a single
    /// menu open cannot wait on every browser installed.
    static func candidates(running: Set<String>, frontmost: String?, limit: Int = 2) -> [Browser] {
        let runningBrowsers = browsers.filter { running.contains($0.bundleId) }
        guard let frontmost, runningBrowsers.contains(where: { $0.bundleId == frontmost }) else {
            return Array(runningBrowsers.prefix(limit))
        }
        let front = runningBrowsers.filter { $0.bundleId == frontmost }
        return Array((front + runningBrowsers.filter { $0.bundleId != frontmost }).prefix(limit))
    }

    static func script(for browser: Browser) -> String {
        if browser.isChromium {
            return """
            tell application id "\(browser.bundleId)"
                try
                    set u to URL of active tab of front window
                    if u is not "" then return u
                end try
            end tell
            """
        }
        return """
        tell application id "\(browser.bundleId)"
            try
                set u to URL of front document
                if u is not "" then return u
            end try
        end tell
        """
    }

    /// Only real web pages leave the Mac: a browser tab that answers with something else is ignored.
    static func url(fromAppleScriptResult text: String?) -> URL? {
        guard let raw = text?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        guard let url = URL(string: raw), SyncProtocol.isBrowsableURL(url) else { return nil }
        return url
    }

    func noteBrowserActivation(_ bundleID: String) {
        lastActiveBrowser = bundleID
    }

    /// Read a single on-demand snapshot from already running Chromium processes.
    /// Use window IDs, not positions, so closing a window cannot redirect a read
    /// to a private window. Safari has no reliable private-mode flag.
    func readTabs(_ done: @escaping (RemoteResult) -> Void) {
        guard !remoteReadInFlight else { return done(.unavailable) }
        let apps = NSWorkspace.shared.runningApplications
        let active = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let candidates = Self.candidates(running: Set(apps.compactMap(\.bundleIdentifier)),
            frontmost: active.flatMap { Self.isSupported(bundleId: $0) ? $0 : nil } ?? lastActiveBrowser, limit: 20)
        let targets = candidates.compactMap { browser -> (Browser, pid_t)? in
            guard ["com.brave.Browser", "com.google.Chrome", "com.google.Chrome.canary"].contains(browser.bundleId),
                  let app = apps.first(where: { $0.bundleIdentifier == browser.bundleId }) else { return nil }
            return (browser, app.processIdentifier)
        }
        remoteReadInFlight = true
        remoteQueue.async {
            let result = Self.snapshot(targets)
            DispatchQueue.main.async {
                self.remoteReadInFlight = false
                done(result)
            }
        }
    }

    private static func snapshot(_ targets: [(Browser, pid_t)]) -> RemoteResult {
        var pages = [[String: String]]()
        var denied = false
        let deadline = DispatchTime.now() + 5
        for (browser, pid) in targets {
            guard NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == browser.bundleId else { continue }
            func read(_ property: OSType, of object: NSAppleEventDescriptor) -> NSAppleEventDescriptor? {
                guard DispatchTime.now() < deadline, let target = specifier(OSType(cProperty), OSType(formPropertyID),
                    NSAppleEventDescriptor(typeCode: property), in: object) else { return nil }
                let event = NSAppleEventDescriptor(eventClass: AEEventClass(kAECoreSuite), eventID: AEEventID(kAEGetData),
                    targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
                    returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
                event.setParam(target, forKeyword: AEKeyword(keyDirectObject))
                guard let request = event.aeDesc else { return nil }
                var reply = AEDesc()
                let status = AESendMessage(request, &reply,
                    AESendMode(kAEWaitReply | kAENeverInteract | kAEDoNotPromptForUserConsent), 45)
                guard status == noErr else { AEDisposeDesc(&reply); denied = denied || automationDenied(Int(status)); return nil }
                let result = NSAppleEventDescriptor(aeDescNoCopy: &reply)
                if let error = result.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value, error != 0 {
                    denied = denied || automationDenied(Int(error))
                    return nil
                }
                return result.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))
            }
            var ordinal = OSType(kAEAll)
            let all = NSAppleEventDescriptor(descriptorType: DescType(typeAbsoluteOrdinal), bytes: &ordinal, length: 4)
            guard let all, let windows = specifier(OSType(cWindow), OSType(formAbsolutePosition), all, in: .null()),
                  let ids = read(OSType(pID), of: windows) else { continue }
            for i in 0..<ids.numberOfItems {
                guard let id = ids.atIndex(i + 1),
                      let window = specifier(OSType(cWindow), OSType(formUniqueID), id, in: .null()),
                      read(0x6d6f6465, of: window)?.stringValue == "normal",
                      let tabs = specifier(0x43725462, OSType(formAbsolutePosition), all, in: window),
                      let addresses = read(0x55524c20, of: tabs),
                      let titles = read(OSType(pName), of: tabs),
                      titles.numberOfItems == addresses.numberOfItems else { continue }
                let active = Int(read(0x61635449, of: window)?.int32Value ?? 0)
                let order = (0..<addresses.numberOfItems).map { $0 + 1 }
                for index in order.filter({ $0 == active }) + order.filter({ $0 != active }) {
                    guard let url = url(fromAppleScriptResult: addresses.atIndex(index)?.stringValue),
                          url.absoluteString.utf8.count <= 8192, url.user == nil, url.password == nil else { continue }
                    let title = String((titles.atIndex(index)?.stringValue ?? "").prefix(200))
                    pages.append(["url": url.absoluteString, "title": title, "browser": browser.name])
                    if pages.count == 1024 { return .tabs(pages) }
                }
            }
        }
        return pages.isEmpty ? (denied ? .permissionRequired : .unavailable) : .tabs(pages)
    }

    /// Called on the main queue. Remote requests can only use permissions already granted.
    func readForPeer(_ done: @escaping (RemoteResult) -> Void) {
        let workspace = NSWorkspace.shared
        let frontmost = workspace.frontmostApplication?.bundleIdentifier
        let activeBrowser = frontmost.flatMap { Self.isSupported(bundleId: $0) ? $0 : nil } ?? lastActiveBrowser
        let running = Self.browsers.filter { browser in
            workspace.runningApplications.contains { $0.bundleIdentifier == browser.bundleId }
        }
        let browser = activeBrowser.flatMap { id in running.first { $0.bundleId == id } }
            ?? (running.count == 1 ? running.first : nil)
        guard !remoteReadInFlight, let browser,
              let app = workspace.runningApplications.first(where: { $0.bundleIdentifier == browser.bundleId }) else {
            return done(.unavailable)
        }
        let pid = app.processIdentifier
        let useAccessibility = useSafariAccessibility
        remoteReadInFlight = true
        remoteQueue.async { [weak self] in
            let result = Self.readForPeer(browser, pid: pid, useAccessibility: useAccessibility)
            DispatchQueue.main.async {
                guard let self else { return done(.unavailable) }
                self.remoteReadInFlight = false
                done(!browser.isChromium && useAccessibility != self.useSafariAccessibility ? .unavailable : result)
            }
        }
    }

    private static func readForPeer(_ browser: Browser, pid: pid_t, useAccessibility: Bool) -> RemoteResult {
        if !browser.isChromium, useAccessibility {
            guard AXIsProcessTrusted() else { return .safariAccessibilityRequired }
            guard NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == browser.bundleId,
                  let url = safariWindowURL(pid: pid) else { return .unavailable }
            return .page(url)
        }
        guard let target = tabURLSpecifier(isChromium: browser.isChromium) else { return .unavailable }
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kAECoreSuite), eventID: AEEventID(kAEGetData),
            targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID)
        )
        event.setParam(target, forKeyword: AEKeyword(keyDirectObject))
        guard let request = event.aeDesc else { return .unavailable }
        // A permission-enabled local refresh can open a system dialog. A peer request never does,
        // and uses the event's own deadline so an unresponsive browser cannot hold up later reads.
        var reply = AEDesc()
        let options = AESendMode(kAEWaitReply | kAENeverInteract | kAEDoNotPromptForUserConsent)
        let status = AESendMessage(request, &reply, options, 4 * 60)
        if status != noErr {
            AEDisposeDesc(&reply)
            return readFailure(Int(status), browser: browser)
        }
        let result = NSAppleEventDescriptor(aeDescNoCopy: &reply)
        if let error = result.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value, error != 0 {
            return readFailure(Int(error), browser: browser)
        }
        guard let url = url(fromAppleScriptResult: result.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue),
              url.absoluteString.utf8.count <= 8192 else { return .unavailable }
        // Both Chromium and Safari expose the active tab name as pnam.
        // A missing title must never prevent opening a valid URL.
        guard let titleTarget = tabURLSpecifier(isChromium: browser.isChromium, title: true) else { return .page(url) }
        event.setParam(titleTarget, forKeyword: AEKeyword(keyDirectObject))
        guard let titleRequest = event.aeDesc else { return .page(url) }
        var titleReply = AEDesc()
        guard AESendMessage(titleRequest, &titleReply, options, 30) == noErr else {
            AEDisposeDesc(&titleReply)
            return .page(url)
        }
        let descriptor = NSAppleEventDescriptor(aeDescNoCopy: &titleReply)
        let title = descriptor.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue
        return .page(url, title: title.map { String($0.prefix(200)) })
    }

    private static func automationDenied(_ error: Int) -> Bool {
        error == errAEEventNotPermitted || error == errAEEventWouldRequireUserConsent
    }

    private static func readFailure(_ error: Int, browser: Browser) -> RemoteResult {
        if automationDenied(error) { return .permissionRequired }
        return error == errAETimeout && !browser.isChromium ? .safariAccessibilityRequired : .unavailable
    }

    /// Reads the visible top-level web area. The address field can contain an unfinished edit, and
    /// nested web areas can contain frames for a different site.
    private static func safariWindowURL(pid: pid_t) -> URL? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        let deadline = DispatchTime.now() + 1.5
        func value(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
            guard DispatchTime.now() < deadline else { return nil }
            var result: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success ? result : nil
        }

        guard let window = value(app, kAXFocusedWindowAttribute) ?? value(app, kAXMainWindowAttribute),
              CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        var elements = [unsafeBitCast(window, to: AXUIElement.self)]
        var page: URL?
        var index = 0
        while index < elements.count, index < 100, DispatchTime.now() < deadline {
            let element = elements[index]
            index += 1
            guard let role = value(element, kAXRoleAttribute) as? String else { continue }
            if role == "AXWebArea" {
                let address = value(element, kAXURLAttribute)
                let raw = (address as? URL)?.absoluteString ?? address as? String
                guard let url = url(fromAppleScriptResult: raw), url.absoluteString.utf8.count <= 8192 else { continue }
                if let page, page != url { return nil }
                page = url
            } else if role != kAXToolbarRole {
                elements.append(contentsOf: value(element, kAXChildrenAttribute) as? [AXUIElement] ?? [])
            }
        }
        return index == elements.count ? page : nil
    }

    private static func specifier(_ want: OSType, _ form: OSType, _ key: NSAppleEventDescriptor,
                       in container: NSAppleEventDescriptor) -> NSAppleEventDescriptor? {
            let record = NSAppleEventDescriptor.record()
            record.setDescriptor(NSAppleEventDescriptor(typeCode: want), forKeyword: AEKeyword(keyAEDesiredClass))
            record.setDescriptor(NSAppleEventDescriptor(enumCode: form), forKeyword: AEKeyword(keyAEKeyForm))
            record.setDescriptor(key, forKeyword: AEKeyword(keyAEKeyData))
            record.setDescriptor(container, forKeyword: AEKeyword(keyAEContainer))
            return record.coerce(toDescriptorType: DescType(typeObjectSpecifier))
        }

    private static func tabURLSpecifier(isChromium: Bool, title: Bool = false) -> NSAppleEventDescriptor? {
        let tabCode: OSType = isChromium ? 0x61635461 : 0x63546162
        let urlCode: OSType = isChromium ? 0x55524c20 : OSType(pURL)
        guard let front = specifier(OSType(cWindow), OSType(formAbsolutePosition),
                                    NSAppleEventDescriptor(int32: 1), in: .null()),
              let tab = specifier(OSType(cProperty), OSType(formPropertyID),
                                  NSAppleEventDescriptor(typeCode: tabCode), in: front) else { return nil }
        return specifier(OSType(cProperty), OSType(formPropertyID), NSAppleEventDescriptor(typeCode: title ? OSType(pName) : urlCode), in: tab)
    }

    /// Never blocks the caller. Call on the main queue.
    ///
    /// - Parameter minimumInterval: skips the read when one already ran this recently, so switching
    ///   between apps does not run AppleScript every time.
    func refresh(minimumInterval: TimeInterval = 0) {
        if minimumInterval > 0, Date().timeIntervalSince(lastReadAt) < minimumInterval { return }
        if readInFlight {
            readQueued = true
            return
        }
        readInFlight = true
        let useAccessibility = useSafariAccessibility
        queue.async { [weak self] in
            let read = Self.read(useAccessibility: useAccessibility)
            DispatchQueue.main.async {
                guard let self else { return }
                self.readInFlight = false
                if useAccessibility != self.useSafariAccessibility {
                    self.readQueued = false
                    self.refresh()
                    return
                }
                self.lastReadAt = Date()
                self.cached = read.tab
                self.onRead?(read.tab)
                if let automationRequired = read.automationRequired {
                    self.onAutomationPermission?(automationRequired)
                }
                if self.readQueued {
                    self.readQueued = false
                    self.refresh()
                }
            }
        }
    }

    private static func read(useAccessibility: Bool) -> (tab: Tab?, automationRequired: Bool?) {
        let apps = NSWorkspace.shared.runningApplications
        let running = Set(apps.compactMap(\.bundleIdentifier))
        let frontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        var automationRequired: Bool?
        for browser in candidates(running: running, frontmost: frontmost) {
            if !browser.isChromium, useAccessibility {
                if AXIsProcessTrusted(), let app = apps.first(where: { $0.bundleIdentifier == browser.bundleId }),
                   let url = safariWindowURL(pid: app.processIdentifier) {
                    return (Tab(browser: browser.name, url: url), false)
                }
                continue
            }
            guard let script = NSAppleScript(source: script(for: browser)) else { continue }
            var error: NSDictionary?
            let result = script.executeAndReturnError(&error)
            if let number = error?[NSAppleScript.errorNumber] as? Int, number == -1743 {
                automationRequired = true
                continue
            }
            if error == nil {
                automationRequired = false
                if let url = url(fromAppleScriptResult: result.stringValue) {
                    return (Tab(browser: browser.name, url: url), automationRequired)
                }
            }
        }
        return (nil, automationRequired)
    }
}
