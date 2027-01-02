import AppKit
import IOKit.ps
import CoreLocation
import CoreWLAN
import ApplicationServices
import ServiceManagement
import Sparkle
import UserNotifications

/*
 THESIS: a private clipboard group is operated from one quiet menu, never a settings maze.
 OWN-WORLD: macOS system surfaces, BinderClip icon, a restrained teal action, semantic state color.
 STORY: users see connection truth, add a device with a time-boxed QR, then copy normally.
 FIRST VIEWPORT: the menu leads with live connection count, peers, then one pairing action.
 FORM: native menu-bar utility; compact operating panel rather than a dashboard.
*/
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, SPUUpdaterDelegate {
    private let transport = WebSocketServer()
    private let notifications = NotificationStore()
    private let notificationPanel = NotificationPanelController()
    private let browserTabsPanel = BrowserTabsPanelController()
    private let settingsWindow = SettingsWindowController()
    private let scrcpy = ScrcpyLauncher()
    private var notificationBannersEnabled: Bool {
        get { AppProfile.current.defaults.bool(forKey: "notification-banners-enabled") }
        set { AppProfile.current.defaults.set(newValue, forKey: "notification-banners-enabled") }
    }
    private var powerSourceObserver: CFRunLoopSource?
    private let macLock = MacLock()
    private var ringPhone: RingPhone?
    private var ringSupported = Set<String>()
    private let clipboard = ClipboardBridge()
    private let pairing = PairingWindow()
    private let logWindow = LogWindowController()
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let statusIconView = StatusItemIconView()
    private lazy var menuIcon = binderClipStatusIcon()
    private enum ClipboardItem {
        case text(String)
        case image(ImagePayload)
    }
    private var sendingBatch: String?
    private var failedBatch: String?
    private var pendingClipboard: ClipboardItem? { didSet { scheduleStateRefresh() } }
    private var pendingSharedTexts = [String]() { didSet { scheduleStateRefresh() } }
    private var autoApplyClipboard: Bool {
        AppProfile.current.defaults.object(forKey: "auto-apply-clipboard") as? Bool ?? true
    }
    private var allowPairedDevicesToOpenTabs: Bool {
        AppProfile.current.defaults.bool(forKey: "allow-phone-tab-list-v1")
    }
    private lazy var updaterController = SPUStandardUpdaterController(
        startingUpdater: !AppProfile.current.isDebug,
        updaterDelegate: self,
        userDriverDelegate: nil
    )
    private var peerIdsBeforePairing: Set<String>?
    private let connectivity = MacConnectivity()
    private lazy var locationAccess: CLLocationManager = {
        let manager = CLLocationManager()
        manager.delegate = self
        return manager
    }()

    private var requestedWiFiAccess = false

    private var phoneStatus: [String: DeviceStatus] = [:]
    private let hotspot = HotspotJoin(defaults: AppProfile.current.defaults)
    private var peers: [Peer] = [] {
        didSet {
            for old in oldValue where !peers.contains(where: { $0.id == old.id }) {
                hotspot.credentials.remove(peer: old.id)
                if ringPhone?.peer == old.id { ringPhone?.dismiss() }
                notifications.clearAll(dropIcons: true)
                notificationPanel.hide()
                sendingBatch = nil
                failedBatch = nil
                AppProfile.current.defaults.removeObject(forKey: "allow-phone-tab-list-v1")
            }
            ringSupported.formIntersection(peers.filter(\.connected).map(\.id))
            phoneStatus = phoneStatus.filter { id, _ in peers.contains(where: { $0.id == id && $0.connected }) }
            updateNotificationTransport()
            clipboard.setSyncActive(!peers.isEmpty)
            clipboard.setConnected(peers.contains(where: \.connected))
            if !waitingForUserWake { hotspot.update(peers: peers) }
            scheduleStateRefresh()
        }
    }
    private var localNetworkPermissionRequired = false { didSet { scheduleStateRefresh() } }
    private var safariAccessNeeded = false { didSet { scheduleStateRefresh() } }
    private var automationPermissionRequired = false { didSet { scheduleStateRefresh() } }
    private let browserTabs = BrowserTabReader()
    private let statusMenu = NSMenu()
    private var isStatusMenuOpen = false
    private var menuNeedsRebuild = false
    private var pendingMenuAction: (() -> Void)?

    private var stateRefreshScheduled = false

    /// Coalesce connection and permission changes during reconnects.
    private func scheduleStateRefresh() {
        let apply = { [weak self] in
            guard let self else { return }
            self.stateRefreshScheduled = false
            self.updateStatusIcon()
            self.checkPairingCompletion()
            if self.isStatusMenuOpen {
                self.menuNeedsRebuild = true
                return
            }
            self.renderMenu()
        }
        let schedule = { [weak self] in
            guard let self, !self.stateRefreshScheduled else { return }
            self.stateRefreshScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: apply)
        }
        if Thread.isMainThread { schedule() } else { DispatchQueue.main.async(execute: schedule) }
    }

    private var workspaceObservers: [NSObjectProtocol] = []
    private var waitingForUserWake = false
    private lazy var debugClipboardWindow = DebugClipboardWindow(board: clipboard.pasteboard) { [weak self] in self?.clipboard.sendCurrentClipboard() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !AppProfile.current.isDebug { _ = updaterController }
        let profile = AppProfile.current
        profile.defaults.removeObject(forKey: "phoneFilesShownPeers")
        profile.defaults.removeObject(forKey: "transfer-notifications")
        DispatchQueue.global(qos: .utility).async {
            let files = FileManager.default
            try? files.removeItem(at: profile.stateDirectory.appendingPathComponent("file-transfers"))
            if let cache = files.urls(for: .cachesDirectory, in: .userDomainMask).first {
                try? files.removeItem(at: cache.appendingPathComponent(profile.bundleID).appendingPathComponent("phone-files"))
            }
        }
        statusMenu.delegate = self
        statusMenu.autoenablesItems = false
        statusItem.isVisible = true
        statusItem.menu = statusMenu
        if let button = statusItem.button {
            statusItem.length = 26
            button.image = NSImage(size: NSSize(width: 1, height: 18))
            statusIconView.image = menuIcon
            statusIconView.translatesAutoresizingMaskIntoConstraints = false
            button.addSubview(statusIconView)
            NSLayoutConstraint.activate([
                statusIconView.centerXAnchor.constraint(equalTo: button.centerXAnchor),
                statusIconView.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                statusIconView.widthAnchor.constraint(equalToConstant: 18),
                statusIconView.heightAnchor.constraint(equalToConstant: 18)
            ])
        }
        updateStatusIcon()

        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }

        statusIconView.onDrop = { [weak self] urls in self?.transport.sendFiles(urls) }
        transport.onTransferProgress = { [weak self] event in
            self?.statusIconView.update(event)
            if event.direction == .sending, let batch = event.metadata.batch {
                if event.failure != nil && event.phase != .cancelled { self?.failedBatch = batch.id }
                let next = event.isActive || event.phase == .paused ? batch.id : nil
                if self?.sendingBatch != next {
                    self?.sendingBatch = next
                    self?.scheduleStateRefresh()
                }
            }
            if !event.isActive, event.phase != .paused,
               event.failure != nil || event.metadata.batch.map({ $0.index + 1 == $0.count }) != false {
                ToastHUD.shared.show(message: event.message, icon: event.icon)
            }
        }
        transport.onClipboard = { [weak self] text in self?.receiveClipboard(.text(text)) }
        transport.onImage = { [weak self] image in self?.receiveClipboard(.image(image)) }
        transport.onSharedText = { [weak self] text in self?.queueSharedText(text) ?? false }
        transport.onOpenURL = { [weak self] url in
            guard !AppProfile.current.isDebug, SyncProtocol.isBrowsableURL(url) else {
                _ = self?.queueSharedText(url.absoluteString)
                return
            }
            NSWorkspace.shared.open(url)
            ToastHUD.shared.show(message: L10n.tr("opened_link_in_browser"), icon: "safari.fill")
            self?.statusIconView.pulseSync()
        }
        transport.onPeersChanged = { [weak self] peers in
            self?.peers = peers
        }
        transport.onLog = { message in
            DiagnosticLog.shared.info(message)
        }
        transport.onShareError = { message in
            ToastHUD.shared.show(message: message, icon: "exclamationmark.circle")
        }
        transport.onLocalNetworkPermissionRequired = { [weak self] required in
            DispatchQueue.main.async { self?.localNetworkPermissionRequired = required }
        }
        browserTabs.useSafariAccessibility = AppProfile.current.defaults.bool(forKey: "use-safari-accessibility")
        browserTabs.onAutomationPermission = { [weak self] required in
            self?.automationPermissionRequired = required
        }
        transport.onTabListRequest = { [weak self] done in
            guard let self, self.allowPairedDevicesToOpenTabs, !self.waitingForUserWake else { return done(.disabled) }
            self.browserTabs.readTabs { [weak self] result in
                guard let self, self.allowPairedDevicesToOpenTabs, !self.waitingForUserWake else { return done(.disabled) }
                done(result)
            }
        }
        transport.onBrowserTabRequest = { [weak self] done in
            guard let self, self.allowPairedDevicesToOpenTabs, !self.waitingForUserWake else {
                return done(.disabled)
            }
            self.browserTabs.readForPeer { [weak self] result in
                guard let self, self.allowPairedDevicesToOpenTabs, !self.waitingForUserWake else {
                    return done(.disabled)
                }
                if case .permissionRequired = result { self.automationPermissionRequired = true }
                if case .safariAccessibilityRequired = result { self.safariAccessNeeded = true }
                done(result)
            }
        }
        if !AppProfile.current.isDebug { browserTabs.refresh() }

        transport.onPrepareClipboardSync = { [weak self] in self?.clipboard.captureChanges() }
        clipboard.onLocalText = { [weak transport] text, bootstrap in
            transport?.observeClipboard(text: text, bootstrap: bootstrap)
        }
        clipboard.onLocalImage = { [weak transport] image, bootstrap in
            transport?.observeClipboard(image: image, bootstrap: bootstrap)
        }
        clipboard.onLocalEmpty = { [weak transport] bootstrap in transport?.observeEmptyClipboard(bootstrap: bootstrap) }

        macLock.changed = { [weak self] in self?.lockChanged() }
        transport.onDeviceControl = { [weak self] peer, type, value in
            self?.receiveControl(peer: peer, type: type, value: value)
        }
        setupNotifications()
        connectivity.changed = { [weak self] in
            guard let self, !self.waitingForUserWake else { return }
            self.updateOfflineRow()
            if self.peers.contains(where: \.connected) {
                self.sendMacStatus()
            }
        }
        connectivity.start()
        hotspot.onWiFiAvailable = { [weak transport] in transport?.scheduleAddressRefresh() }
        transport.start()
        clipboard.start()
        powerSourceObserver = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            Unmanaged<AppDelegate>.fromOpaque(context).takeUnretainedValue().sendMacStatus()
        }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue()
        if let powerSourceObserver {
            CFRunLoopAddSource(CFRunLoopGetMain(), powerSourceObserver, .commonModes)
        }
        let workspaceNotifications = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(workspaceNotifications.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.waitingForUserWake = true
            self.connectivity.stop()
            self.hotspot.stop()
            self.clipboard.stop()
            self.transport.setSystemSleeping(true)
            self.notificationPanel.hide()
            self.browserTabsPanel.hide()
            self.notifications.clearAll(dropIcons: false)
            self.statusIconView.setUnreadDot(false)
            self.statusIconView.resetToIdle(disabled: true)
            DiagnosticLog.shared.flush()
        })
        workspaceObservers.append(workspaceNotifications.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.resumeAfterUserWake()
        })
        workspaceObservers.append(workspaceNotifications.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.resumeAfterUserWake()
        })
        // Keep the cached tab warm so opening the menu rarely shows a page the user already left.
        workspaceObservers.append(workspaceNotifications.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let self else { return }
            let bundleId = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            guard let bundleId, BrowserTabReader.isSupported(bundleId: bundleId) else { return }
            self.browserTabs.noteBrowserActivation(bundleId)
            if !AppProfile.current.isDebug || self.allowPairedDevicesToOpenTabs {
                self.browserTabs.refresh(minimumInterval: 1)
            }
        })
        peers = transport.peersSnapshot()
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        renderMenu()
        updateStatusIcon()

        #if DEBUG
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            if let invite = self?.transport.createInvite() {
                let debugDir = AppProfile.current.stateDirectory
                try? FileManager.default.createDirectory(at: debugDir, withIntermediateDirectories: true)
                try? invite.absoluteString.write(to: debugDir.appendingPathComponent("debug-invite.txt"), atomically: true, encoding: .utf8)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: debugDir.appendingPathComponent("debug-invite.txt").path)
                print("[BinderClip Debug] Pairing code written to Application Support")
            }
        }
        #endif
    }

    private func resumeAfterUserWake() {
        // Maintenance wakes with a sleeping display must not re-arm the radio/clipboard loop.
        guard SystemWakePolicy.shouldResume(waiting: waitingForUserWake, displayAwake: CGDisplayIsAsleep(CGMainDisplayID()) == 0) else { return }
        waitingForUserWake = false
        connectivity.start()
        transport.setSystemSleeping(false)
        hotspot.update(peers: peers)
        clipboard.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let powerSourceObserver { CFRunLoopSourceInvalidate(powerSourceObserver) }
        connectivity.stop()
        hotspot.stop()
        for observer in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        DiagnosticLog.shared.flush()
        clipboard.stop()
        transport.stop()
    }

    func menuWillOpen(_ menu: NSMenu) {
        isStatusMenuOpen = true
        if !waitingForUserWake {
            connectivity.refresh()
            transport.sendDeviceControl("status_request")
        }
        // Render from the last read so the menu opens instantly, then refresh for the next open.
        renderMenu()
        menuNeedsRebuild = false
        if !AppProfile.current.isDebug { browserTabs.refresh() }
    }

    func menuDidClose(_ menu: NSMenu) {
        isStatusMenuOpen = false
        let pending = pendingMenuAction
        pendingMenuAction = nil
        if menuNeedsRebuild {
            menuNeedsRebuild = false
            renderMenu()
            updateStatusIcon()
        }
        if let pending {
            DispatchQueue.main.async(execute: pending)
        }
    }

    private func runAfterMenuCloses(_ action: @escaping () -> Void) {
        if isStatusMenuOpen {
            pendingMenuAction = action
            return
        }
        DispatchQueue.main.async(execute: action)
    }

    private func receiveClipboard(_ item: ClipboardItem) {
        let applied: Bool
        switch item {
        case .text(let text): applied = autoApplyClipboard && clipboard.applyRemote(text)
        case .image(let image): applied = autoApplyClipboard && clipboard.applyRemote(image)
        }
        pendingClipboard = applied ? nil : item
        if applied {
            statusIconView.pulseSync()
            let message: String
            switch item {
            case .text: message = L10n.tr("received_text")
            case .image(let image): message = L10n.tr("received_image_format", image.mimeType)
            }
            ToastHUD.shared.show(message: message, icon: "doc.on.clipboard.fill")
        }
    }

    @objc private func copyReceivedClipboard() {
        guard let pendingClipboard else { return }
        let applied: Bool
        switch pendingClipboard {
        case .text(let text): applied = clipboard.copyReceived(text)
        case .image(let image): applied = clipboard.copyReceived(image)
        }
        if applied { self.pendingClipboard = nil }
    }

    private func queueSharedText(_ text: String) -> Bool {
        guard pendingSharedTexts.count < 32 else { return false }
        pendingSharedTexts.append(text)
        ToastHUD.shared.show(message: L10n.tr("shared_text_ready"), icon: "doc.on.clipboard")
        return true
    }

    @objc private func copySharedText() {
        if let text = pendingSharedTexts.first, clipboard.copyReceived(text) { pendingSharedTexts.removeFirst() }
    }

    private func receiveHotspotProfile(_ value: String, peer: String) {
        guard peers.contains(where: { $0.id == peer && $0.platform == "Android" }) else { return }
        if ["off", "locked", "failed"].contains(value) {
            if hotspot.peerID == peer { hotspot.disable() }
            hotspot.credentials.remove(peer: peer)
            if value == "failed" { hotspotFailed() }
        } else {
            guard let profile = HotspotProfile(value) else { return }
            guard hotspot.credentials.save(profile.password, peer: peer, network: profile.network) else {
                if hotspot.peerID == peer { hotspot.disable() }
                hotspot.credentials.remove(peer: peer)
                scheduleStateRefresh()
                hotspotFailed()
                return
            }
            if hotspot.peerID != peer || hotspot.rememberedNetwork(for: peer) != profile.network {
                if let old = hotspot.peerID, old != peer {
                    hotspot.credentials.remove(peer: old)
                }
                hotspot.select(peer: peer, network: profile.network)
                hotspot.update(peers: peers)
            }
        }
        scheduleStateRefresh()
    }

    private func receiveControl(peer: String, type: String, value: String) {
        guard !waitingForUserWake else { return }
        if type == "ring_state" {
            if value == "ready" {
                if ringSupported.insert(peer).inserted { scheduleStateRefresh() }
            } else if ringPhone?.peer == peer { ringPhone?.receive(value) }
        } else if type == "lock_query" || type == "lock_request" {
            guard peers.contains(where: { $0.id == peer && $0.connected }) else { return }
            macLock.handle(id: value, request: type == "lock_request") { [weak self] result in
                self?.transport.sendDeviceControl("lock_state", value: result, to: peer)
            }
        } else if type == "hotspot_profile" {
            receiveHotspotProfile(value, peer: peer)
        } else if type == "device_status", let state = DeviceStatus(wire: value) {
            let previous = phoneStatus.updateValue(state, forKey: peer)
            if previous != state {
                scheduleStateRefresh()
                if isStatusMenuOpen {
                    for item in statusMenu.items where item.representedObject as? String == peer {
                        if let row = item.submenu?.items.first,
                           let device = peers.first(where: { $0.id == peer }) {
                            configureStatus(row, state)
                            row.isHidden = false
                            item.submenu?.items.dropFirst().first?.title = connectionStatus(for: device).text
                        }
                    }
                }
            }
            connectivity.refresh()
            sendMacStatus(to: peer)
        }
    }

    private func hotspotFailed() {
        ToastHUD.shared.show(message: L10n.tr("hotspot_failed"), icon: "wifi.exclamationmark")
    }

    @objc private func togglePairedDevicesOpenTabs() {
        let enabled = !allowPairedDevicesToOpenTabs
        AppProfile.current.defaults.set(enabled, forKey: "allow-phone-tab-list-v1")
        if enabled { runAfterMenuCloses { [weak self] in self?.browserTabs.refresh() } }
        scheduleStateRefresh()
    }

    private func notifyIncoming(title: String, body: String, sound: UNNotificationSound? = .default, userInfo: [AnyHashable: Any] = [:]) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if let sound { content.sound = sound }
        content.userInfo = userInfo
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }


    private func updateStatusIcon() {
        guard let button = statusItem.button else { return }
        statusIconView.image = menuIcon
        button.title = AppProfile.current.isDebug ? "D" : ""
        button.imagePosition = AppProfile.current.isDebug ? .imageLeft : .imageOnly
        let hasConnectedPeers = peers.contains(where: \.connected)
        let disabled = !hasConnectedPeers
        button.appearsDisabled = disabled
        statusIconView.resetToIdle(disabled: disabled)
        statusIconView.setUnreadDot(hasConnectedPeers && notifications.unseenCount > 0)
        if hasConnectedPeers {
            button.toolTip = "\(AppProfile.current.displayName): \(L10n.tr("status_connected"))"
        } else if peers.isEmpty {
            button.toolTip = "\(AppProfile.current.displayName): \(L10n.tr("listening"))"
        } else {
            button.toolTip = "\(AppProfile.current.displayName): \(L10n.tr("status_waiting_for_device"))"
        }
    }

    private func peerSymbolName(for platform: String) -> String {
        if platform == "macOS" { return "laptopcomputer" }
        if #available(macOS 14.0, *) { return "smartphone" }
        return "iphone"
    }

    private func connectionStatus(for peer: Peer) -> (text: String, live: Bool) {
        switch transport.peerTransportType(peer.id) {
        case .lan: return (L10n.tr("connected_via_lan"), true)
        case .mesh: return (L10n.tr("connected_via_mesh"), true)
        case .bluetooth: return (L10n.tr("connected_via_bluetooth"), true)
        case .none: return peer.connected ? (L10n.tr("status_connected"), true) : (L10n.tr("status_waiting_for_device"), false)
        }
    }

    private func updateOfflineRow() {
        statusMenu.item(withTag: 512)?.isHidden = connectivity.network != "offline"
    }

    private func configureStatus(_ item: NSMenuItem, _ state: DeviceStatus) {
        let names = ["cell": "cellularbars", "wifi": "wifi", "wired": "cable.connector",
                     "offline": "wifi.slash", "online": "globe", "unknown": "questionmark.circle"]
        let key = "net_" + state.network
        let label = state.ssid ?? L10n.tr(key)
        item.image = NSImage(systemSymbolName: names[state.network] ?? "network", accessibilityDescription: label)
        let text = NSMutableAttributedString(string: label)
        if state.battery >= 0 || state.charging {
            let step = [0, 25, 50, 75, 100].min { abs($0 - state.battery) < abs($1 - state.battery) } ?? 0
            let symbol = state.charging ? "battery.100.bolt" : "battery.\(step)"
            text.append(NSAttributedString(string: "    "))
            if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: L10n.tr(state.charging ? "charging" : "battery")) {
                let attachment = NSTextAttachment()
                attachment.image = image
                attachment.bounds = NSRect(x: 0, y: -3, width: 24, height: 14)
                text.append(NSAttributedString(attachment: attachment))
            }
            if state.battery >= 0 {
                text.append(NSAttributedString(string: " " + (Double(state.battery) / 100).formatted(.percent)))
            }
        }
        item.attributedTitle = text
    }

    private func lockChanged() {
        guard !waitingForUserWake, let phone = peers.first, phone.connected else { return }
        transport.sendDeviceControl("lock_changed", to: phone.id)
    }

    @objc private func ringSelectedPhone(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        runAfterMenuCloses { [weak self] in
            guard let self, self.ringSupported.contains(id),
                  let phone = self.peers.first(where: { $0.id == id && $0.connected }) else { return }
            if let existing = self.ringPhone { existing.show(); return }
            let dialog = RingPhone(peer: id, name: phone.name) { [weak self] type, value in
                guard let self, !self.waitingForUserWake,
                      self.peers.contains(where: { $0.id == id && $0.connected }) else { return }
                self.transport.sendDeviceControl(type, value: value, to: id)
            }
            dialog.dismissed = { [weak self] in self?.ringPhone = nil }
            self.ringPhone = dialog
            dialog.show()
        }
    }

    private func deviceItem(for peer: Peer) -> NSMenuItem {
        let status = connectionStatus(for: peer)
        let item = NSMenuItem(title: peer.name, action: nil, keyEquivalent: "")
        item.representedObject = peer.id
        item.image = NSImage(systemSymbolName: peerSymbolName(for: peer.platform), accessibilityDescription: peer.platform)
        item.toolTip = status.text
        let submenu = NSMenu()
        submenu.autoenablesItems = false

        let indicators = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        indicators.isEnabled = false
        if let state = phoneStatus[peer.id], peer.connected {
            configureStatus(indicators, state)
        } else {
            indicators.isHidden = true
        }
        submenu.addItem(indicators)

        let caption = NSMenuItem(title: status.text, action: nil, keyEquivalent: "")
        caption.isEnabled = false
        submenu.addItem(caption)
        submenu.addItem(.separator())

        func action(_ title: String, _ selector: Selector, enabled: Bool = true) {
            let entry = NSMenuItem(title: title, action: selector, keyEquivalent: "")
            entry.target = self
            entry.representedObject = peer.id
            entry.isEnabled = enabled
            submenu.addItem(entry)
        }
        action(L10n.tr("ring_phone"), #selector(ringSelectedPhone(_:)), enabled: peer.connected && ringSupported.contains(peer.id))
        action(L10n.tr("send_clipboard"), #selector(sendClipboardToPeer(_:)), enabled: peer.connected)
        submenu.addItem(.separator())
        action(L10n.tr("rename_device_menu"), #selector(renameDevice(_:)))
        action(L10n.tr("unpair_device_menu"), #selector(removePeer(_:)))
        item.submenu = submenu
        return item
    }

    @objc private func cancelBatch() {
        guard let batch = sendingBatch else { return }
        transport.changeBatch(batch, retry: false)
        sendingBatch = nil
        scheduleStateRefresh()
    }

    @objc private func retryBatch() {
        guard let batch = failedBatch else { return }
        transport.changeBatch(batch, retry: true)
        failedBatch = nil
        scheduleStateRefresh()
    }

    private func renderMenu() {
        let menu = statusMenu
        menu.removeAllItems()
        let offline = NSMenuItem(title: L10n.tr("mac_offline"), action: nil, keyEquivalent: "")
        offline.image = NSImage(systemSymbolName: "wifi.exclamationmark", accessibilityDescription: nil)
        offline.isEnabled = false
        offline.tag = 512
        menu.addItem(offline)
        updateOfflineRow()
        renderPendingPermissions(into: menu)

        func command(_ key: String, _ selector: Selector, in target: NSMenu, shortcut: String = "", suffix: String = "") -> NSMenuItem {
            let item = NSMenuItem(title: L10n.tr(key) + suffix, action: selector, keyEquivalent: shortcut)
            item.target = self
            target.addItem(item)
            return item
        }

        if peers.isEmpty {
            let item = NSMenuItem(title: L10n.tr("no_phones_yet"), action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
            _ = command("add_device", #selector(showPairing), in: menu, shortcut: "n", suffix: "…")
        } else {
            if let peer = peers.first {
                let device = deviceItem(for: peer)
                menu.addItem(device)
                if let submenu = device.submenu {
                    for entry in submenu.items where entry.action == #selector(sendClipboardToPeer(_:)) {
                        submenu.removeItem(entry)
                    }
                }
                menu.addItem(.separator())
                let sendClip = NSMenuItem(title: L10n.tr("send_clipboard"), action: #selector(sendClipboardToPeer(_:)), keyEquivalent: "")
                sendClip.target = self
                sendClip.representedObject = peer.id
                sendClip.isEnabled = peer.connected
                menu.addItem(sendClip)

                let count = notifications.unseenCount
                let notifTitle = count > 0 ? L10n.tr("notif_menu_count", count) : L10n.tr("notif_menu_title")
                let notifItem = NSMenuItem(title: notifTitle, action: #selector(toggleNotificationPanel), keyEquivalent: "")
                notifItem.target = self
                notifItem.isEnabled = peer.connected
                menu.addItem(notifItem)

                let tabs = NSMenuItem(title: L10n.tr("send_browser_tab") + "…", action: #selector(showBrowserTabsPanel), keyEquivalent: "")
                tabs.target = self
                tabs.isEnabled = peer.connected
                menu.addItem(tabs)
            }
        }

        if sendingBatch != nil || failedBatch != nil || pendingClipboard != nil || !pendingSharedTexts.isEmpty {
            menu.addItem(.separator())
            if sendingBatch != nil { _ = command("cancel_batch", #selector(cancelBatch), in: menu) }
            if failedBatch != nil { _ = command("retry_batch", #selector(retryBatch), in: menu) }
            if pendingClipboard != nil { _ = command("clipboard_copy_received", #selector(copyReceivedClipboard), in: menu) }
            if !pendingSharedTexts.isEmpty { _ = command("clipboard_copy_shared", #selector(copySharedText), in: menu) }
        }

        menu.addItem(.separator())
        _ = command("menu_settings", #selector(showSettingsWindow), in: menu, shortcut: ",", suffix: "…")
        menu.addItem(NSMenuItem(title: L10n.tr("quit_binderclip"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        syncSettingsModel()
    }

    private func syncSettingsModel() {
        let model = settingsWindow.model
        model.allowPhoneTabs = allowPairedDevicesToOpenTabs
        model.showSafariAccessibility = safariAccessNeeded || browserTabs.useSafariAccessibility
        model.useSafariAccessibility = browserTabs.useSafariAccessibility
        model.launchAtLogin = !AppProfile.current.isDebug && SMAppService.mainApp.status == .enabled
        model.debugBluetoothEnabled = transport.isBluetoothEnabled
    }

    @objc private func showSettingsWindow() {
        runAfterMenuCloses { [weak self] in
            guard let self else { return }
            self.syncSettingsModel()
            self.settingsWindow.show(callbacks: SettingsWindowCallbacks(
                onToggleAllowPhoneTabs: { [weak self] _ in
                    self?.togglePairedDevicesOpenTabs()
                    self?.syncSettingsModel()
                },
                onToggleSafariAccessibility: { [weak self] _ in
                    self?.toggleSafariAccessibility()
                    self?.syncSettingsModel()
                },
                onToggleLaunchAtLogin: { [weak self] _ in
                    self?.toggleLaunchAtLogin()
                    self?.syncSettingsModel()
                },
                onOpenLogs: { [weak self] in self?.showLogs() },
                onCheckUpdates: { [weak self] in self?.checkForUpdates() },
                onShowDebugClipboard: { [weak self] in self?.showDebugClipboard() },
                onToggleDebugBluetooth: { [weak self] _ in
                    self?.toggleDebugBluetooth()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self?.syncSettingsModel() }
                }
            ))
        }
    }

    @objc private func showBrowserTabsPanel() {
        runAfterMenuCloses { [weak self] in
            guard let self, let peer = self.peers.first, peer.connected else { return }
            self.notificationPanel.hide()
            self.browserTabsPanel.show(
                anchor: self.statusItem.button,
                onSelect: { [weak self] entry in
                    guard let self, self.peers.contains(where: { $0.id == peer.id && $0.connected }) else { return }
                    self.transport.sendOpenURL(entry.url, targetDeviceId: peer.id)
                    ToastHUD.shared.show(message: L10n.tr("sent_url_to_peer", peer.name), icon: "safari.fill")
                },
                onRefresh: { [weak self] in self?.reloadBrowserTabsPanel() }
            )
        }
    }

    private func reloadBrowserTabsPanel() {
        browserTabsPanel.model.state = .loading
        browserTabsPanel.refreshSize()
        browserTabs.readTabs { [weak self] result in
            guard let self else { return }
            guard case .tabs(let pages) = result else {
                if case .permissionRequired = result { self.browserTabsPanel.model.state = .permissionRequired }
                else { self.browserTabsPanel.model.state = .empty }
                self.browserTabsPanel.refreshSize()
                return
            }
            DispatchQueue.global(qos: .utility).async {
                let icons = BrowserFavicons.read(pages)
                let entries = pages.compactMap { page -> BrowserTabEntry? in
                    guard let address = page["url"], let url = URL(string: address) else { return nil }
                    let host = url.host ?? address
                    let title = page["title"].flatMap { $0.isEmpty ? nil : $0 } ?? host
                    let icon = icons[address].flatMap(NSImage.init(data:))
                    return BrowserTabEntry(url: url, title: title, host: host, favicon: icon)
                }
                DispatchQueue.main.async {
                    self.browserTabsPanel.model.state = entries.isEmpty ? .empty : .loaded(entries)
                    self.browserTabsPanel.refreshSize()
                }
            }
        }
    }

    @objc private func showDebugClipboard() { debugClipboardWindow.show() }

    @objc private func toggleDebugBluetooth() {
        transport.setDebugBluetoothEnabled(!transport.isBluetoothEnabled)
    }

    private func binderClipStatusIcon() -> NSImage? {
        let resource = Bundle.main.url(forResource: "BinderClipMenuIcon", withExtension: "svg")
            ?? Bundle.module.url(forResource: "BinderClipMenuIcon", withExtension: "svg")
        if let resource, let image = NSImage(contentsOf: resource) {
            // The glyph is cropped to its bounds, so size it by aspect instead of padding it inside a square.
            image.size = NSSize(width: 18 * image.size.width / image.size.height, height: 18)
            image.isTemplate = true
            return image
        }
        let image = NSImage(systemSymbolName: "paperclip", accessibilityDescription: "BinderClip")
        image?.isTemplate = true
        return image
    }

    private func renderPendingPermissions(into menu: NSMenu) {
        var hasPendingPermission = false
        if transport.isBluetoothEnabled && !transport.isBluetoothPoweredOn {
            let item = NSMenuItem(title: L10n.tr("enable_bluetooth"), action: #selector(openBluetoothSettings), keyEquivalent: "")
            item.target = self; menu.addItem(item); hasPendingPermission = true
        } else if transport.isBluetoothEnabled && transport.isBluetoothPermissionDenied {
            let item = NSMenuItem(title: L10n.tr("allow_bluetooth"), action: #selector(openBluetoothPermissionGuide), keyEquivalent: "")
            item.target = self; menu.addItem(item); hasPendingPermission = true
        }
        if localNetworkPermissionRequired {
            let item = NSMenuItem(title: L10n.tr("allow_local_network"), action: #selector(openLocalNetworkPermissionGuide), keyEquivalent: "")
            item.target = self; menu.addItem(item); hasPendingPermission = true
        }
        if clipboard.isAccessDenied {
            let item = NSMenuItem(title: L10n.tr("allow_clipboard_access"), action: #selector(openClipboardPermissionGuide), keyEquivalent: "")
            item.target = self; menu.addItem(item); hasPendingPermission = true
        }
        if automationPermissionRequired {
            let item = NSMenuItem(title: L10n.tr("allow_browser_automation"), action: #selector(openAutomationPrivacySettings), keyEquivalent: "")
            item.target = self; menu.addItem(item); hasPendingPermission = true
        }
        if hasPendingPermission { menu.addItem(.separator()) }
    }


    @objc private func showPairing() {
        runAfterMenuCloses { [weak self] in
            guard let self, self.peers.isEmpty else { return }
            self.peerIdsBeforePairing = Set(self.peers.filter(\.connected).map(\.id))
            self.pairing.show(statusText: L10n.tr("pairing_waiting")) { [weak self] in self?.transport.createInvite() }
        }
    }

    private func checkPairingCompletion() {
        guard let before = peerIdsBeforePairing else { return }
        let connectedIds = Set(peers.filter(\.connected).map(\.id))
        if !connectedIds.subtracting(before).isEmpty {
            peerIdsBeforePairing = nil
            pairing.closeWithSuccess()
        }
    }

    @objc private func sendClipboardToPeer(_ sender: NSMenuItem) {
        guard let peerID = sender.representedObject as? String else { return }
        let peerName = peers.first(where: { $0.id == peerID })?.name ?? "device"
        switch ClipboardClassifier.read(from: clipboard.pasteboard) {
        case .text(let text) where text.utf8.count > SyncProtocol.maximumTextBytes:
            ToastHUD.shared.show(message: L10n.tr("text_too_large"), icon: "exclamationmark.circle")
        case .text(let text):
            transport.sendClipboard(text, targetDeviceId: peerID)
            ToastHUD.shared.show(message: L10n.tr("sent_clipboard_to_peer", peerName), icon: "doc.on.clipboard.fill")
        case .image(let image):
            transport.sendImage(image, targetDeviceId: peerID)
            ToastHUD.shared.show(message: L10n.tr("sent_image_to_peer", peerName), icon: "photo.fill")
        case .unsupported:
            ToastHUD.shared.show(message: L10n.tr("nothing_to_send"), icon: "exclamationmark.circle")
        }
    }

    @objc private func showLogs() { logWindow.showWindow(nil) }

    @objc private func renameDevice(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        let currentName = id == transport.localDeviceID ? transport.localDeviceName : peers.first(where: { $0.id == id })?.name
        guard let currentName else { return }
        let alert = NSAlert()
        alert.messageText = id == transport.localDeviceID ? L10n.tr("dialog_rename_this_mac_title") : L10n.tr("dialog_rename_device_title")
        alert.informativeText = L10n.tr("dialog_rename_prompt")
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        input.stringValue = currentName
        alert.accessoryView = input
        alert.addButton(withTitle: L10n.tr("dialog_save_button"))
        alert.addButton(withTitle: L10n.tr("dialog_cancel_button"))
        alert.window.initialFirstResponder = input
        if alert.runModal() == .alertFirstButtonReturn {
            let newName = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !newName.isEmpty {
                transport.renamePeer(id: id, newName: newName)
            }
        }
    }

    @objc private func removePeer(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        let name = peers.first(where: { $0.id == id })?.name
        guard let name else { return }
        let alert = NSAlert()
        alert.messageText = L10n.tr("dialog_unpair_single_title", name)
        alert.informativeText = L10n.tr("dialog_unpair_single_message")
        alert.addButton(withTitle: L10n.tr("dialog_unpair_button"))
        alert.addButton(withTitle: L10n.tr("dialog_cancel_button"))
        if alert.runModal() == .alertFirstButtonReturn {
            transport.removePeer(id)
            notifications.clearAll(dropIcons: true)
            notificationPanel.hide()
            pendingClipboard = nil
            pendingSharedTexts.removeAll()
        }
    }

    @objc private func toggleLaunchAtLogin() {
        guard !AppProfile.current.isDebug else { return }
        let service = SMAppService.mainApp
        if service.status == .enabled {
            do {
                try service.unregister()
            } catch {
                DiagnosticLog.shared.error("Failed to unregister launch at login: \(error.localizedDescription)")
            }
        } else if service.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
        } else {
            do {
                try service.register()
            } catch {
                DiagnosticLog.shared.error("Failed to register launch at login: \(error.localizedDescription)")
                SMAppService.openSystemSettingsLoginItems()
            }
        }
        renderMenu()
    }

    @objc private func openBluetoothSettings() {
        let alert = NSAlert()
        alert.messageText = L10n.tr("guide_bluetooth_title")
        alert.informativeText = L10n.tr("guide_bluetooth_message")
        alert.addButton(withTitle: L10n.tr("dialog_open_system_settings"))
        alert.addButton(withTitle: L10n.tr("dialog_done_button"))
        if alert.runModal() == .alertFirstButtonReturn {
            if let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") {
                NSWorkspace.shared.open(url)
            } else {
                openPrivacySettings()
            }
        }
    }

    @objc private func openBluetoothPermissionGuide() {
        let alert = NSAlert()
        alert.messageText = L10n.tr("guide_bluetooth_permission_title")
        alert.informativeText = L10n.tr("guide_bluetooth_permission_message")
        alert.addButton(withTitle: L10n.tr("dialog_open_system_settings"))
        alert.addButton(withTitle: L10n.tr("dialog_done_button"))
        if alert.runModal() == .alertFirstButtonReturn {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth") {
                NSWorkspace.shared.open(url)
            } else {
                openPrivacySettings()
            }
        }
    }

    @objc private func openLocalNetworkPermissionGuide() {
        let alert = NSAlert()
        alert.messageText = L10n.tr("guide_local_network_title")
        alert.informativeText = L10n.tr("guide_local_network_message")
        alert.addButton(withTitle: L10n.tr("dialog_open_system_settings"))
        alert.addButton(withTitle: L10n.tr("dialog_done_button"))
        if alert.runModal() == .alertFirstButtonReturn {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") {
                NSWorkspace.shared.open(url)
            } else {
                openPrivacySettings()
            }
        }
    }

    @objc private func openClipboardPermissionGuide() {
        let alert = NSAlert()
        alert.messageText = L10n.tr("guide_clipboard_title")
        alert.informativeText = L10n.tr("guide_clipboard_message")
        alert.addButton(withTitle: L10n.tr("dialog_open_system_settings"))
        alert.addButton(withTitle: L10n.tr("dialog_done_button"))
        if alert.runModal() == .alertFirstButtonReturn {
            openPrivacySettings()
        }
    }

    @objc private func openPrivacySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security") else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func openAutomationPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        } else {
            openPrivacySettings()
        }
    }

    @objc private func toggleSafariAccessibility() {
        let enabled = !browserTabs.useSafariAccessibility
        safariAccessNeeded = false
        browserTabs.useSafariAccessibility = enabled
        AppProfile.current.defaults.set(enabled, forKey: "use-safari-accessibility")
        if enabled {
            automationPermissionRequired = false
            if !AXIsProcessTrusted(),
               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
            browserTabs.refresh()
        }
        scheduleStateRefresh()
    }

    @objc private func checkForUpdates() {
        guard !AppProfile.current.isDebug else { return }
        updaterController.checkForUpdates(nil)
    }

    func feedURLString(for updater: SPUUpdater) -> String? {
        guard !AppProfile.current.isDebug else { return nil }
        let base = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String
            ?? "https://github.com/bgwastu/BinderClip/releases/latest/download/appcast.xml"
        let timestamp = Int(Date().timeIntervalSince1970)
        return "\(base)?t=\(timestamp)"
    }

    @objc func sendToPhones(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>?) {
        if let urls = StatusItemIconView.files(pboard) {
            transport.sendFiles(urls)
            return
        }
        switch ClipboardClassifier.read(from: pboard) {
        case .text(let text) where text.utf8.count > SyncProtocol.maximumTextBytes:
            ToastHUD.shared.show(message: L10n.tr("text_too_large"), icon: "exclamationmark.circle")
        case .text(let text):
            if let url = ServicesShare.webURL(from: text) {
                transport.sendOpenURL(url)
                ToastHUD.shared.show(message: L10n.tr("sent_url_to_phones"), icon: "safari.fill")
            } else {
                transport.sendSharedText(text)
            }
        case .image(let image):
            transport.sendImage(image)
        case .unsupported:
            break
        }
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        if let key = response.notification.request.content.userInfo["notifKey"] as? String {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.notifications.focusedKey = key
                self.notificationPanel.show(anchor: self.statusItem.button, view: self.makeNotificationShadeView())
                self.notifications.markAllSeen()
                self.scheduleStateRefresh()
            }
        }
        completionHandler()
    }
}

private extension AppDelegate {
    func setupNotifications() {
        notifications.onRequestIcons = { [weak self] hashes in
            guard let self, let peer = self.peers.first, peer.connected else { return }
            self.transport.sendNotificationFrame(["type": "notif_icon_request", "hashes": hashes], to: peer.id)
        }
        notifications.onNotificationPosted = { [weak self] item in
            guard let self else { return }
            if self.notificationPanel.isVisible {
                self.notifications.markAllSeen()
            }
            self.scheduleStateRefresh()
            self.refreshNotificationPanelIfVisible()
            if self.notificationBannersEnabled && !self.notificationPanel.isVisible && !self.waitingForUserWake {
                self.postNativeNotificationBanner(item)
            }
        }
        notifications.onActionResult = { [weak self] pending, status in
            guard let self else { return }
            self.refreshNotificationPanelIfVisible()
            self.scheduleStateRefresh()
            if pending.kind == .open {
                let fallbackPkg = status == "ok" ? nil : pending.packageName
                self.launchScrcpyIfAvailable(appName: pending.appName ?? "", fallbackPackage: fallbackPkg)
            } else if status != "ok" {
                ToastHUD.shared.show(message: L10n.tr("notif_action_failed"), icon: "exclamationmark.circle")
            }
        }
        transport.onNotificationFrame = { [weak self] peer, type, payload in
            guard let self, !self.waitingForUserWake, self.peers.first?.id == peer else { return }
            self.notifications.receive(type: type, payload: payload)
            if self.notificationPanel.isVisible {
                self.notifications.markAllSeen()
            }
            self.scheduleStateRefresh()
            self.refreshNotificationPanelIfVisible()
        }
    }

    func updateNotificationTransport() {
        guard let peer = peers.first, peer.connected else {
            notifications.updateTransport(.disconnected)
            refreshNotificationPanelIfVisible()
            return
        }
        switch transport.peerTransportType(peer.id) {
        case .bluetooth:
            notifications.updateTransport(.bluetoothUnsupported)
        case .lan, .mesh:
            let supports = transport.peerSupportsNotifications(peer.id)
            if !supports {
                notifications.updateTransport(.connected(phoneSupports: false, enabled: false, permissionGranted: false))
            } else if case .connected(true, _, _) = notifications.transportState {
                // Keep the phone's reported enabled/permission state.
            } else {
                notifications.updateTransport(.connected(phoneSupports: true, enabled: false, permissionGranted: false))
            }
        case .none:
            notifications.updateTransport(.disconnected)
        }
        refreshNotificationPanelIfVisible()
    }

    @objc func toggleNotificationPanel() {
        runAfterMenuCloses { [weak self] in
            guard let self else { return }
            self.browserTabsPanel.hide()
            self.updateNotificationTransport()
            let opening = !self.notificationPanel.isVisible
            self.notificationPanel.toggle(anchor: self.statusItem.button, view: self.makeNotificationShadeView())
            if opening {
                self.notifications.markAllSeen()
                self.scheduleStateRefresh()
                self.refreshNotificationPanelIfVisible()
            }
        }
    }

    func refreshNotificationPanelIfVisible() {
        guard notificationPanel.isVisible else { return }
        notificationPanel.update(view: makeNotificationShadeView())
    }

    func makeNotificationShadeView() -> NotificationShadeView {
        let phoneName = peers.first?.name ?? L10n.tr("no_phones_yet")
        let callbacks = NotificationShadeCallbacks(
            onClose: { [weak self] in self?.notificationPanel.hide() },
            onOpen: { [weak self] item in self?.openNotificationOnPhone(item) },
            onAction: { [weak self] item, action in self?.triggerNotificationAction(item, action: action, replyText: nil) },
            onReply: { [weak self] item, action, text in self?.triggerNotificationAction(item, action: action, replyText: text) },
            onDismiss: { [weak self] item in self?.dismissNotification(item) },
            onDismissAll: { [weak self] in self?.dismissAllNotifications() },
            onToggleBanners: { [weak self] in
                guard let self else { return }
                self.notificationBannersEnabled.toggle()
                self.refreshNotificationPanelIfVisible()
            },
            onFocusInput: { [weak self] in
                self?.notificationPanel.focusKey()
            }
        )
        return NotificationShadeView(
            store: notifications,
            phoneName: phoneName,
            bannersEnabled: notificationBannersEnabled,
            callbacks: callbacks
        )
    }

    func sendTrackedNotificationRequest(
        _ payload: [String: Any],
        pending: PendingNotificationRequest,
        timeoutAction: (() -> Void)? = nil
    ) {
        guard let peer = peers.first, peer.connected, transport.peerTransportType(peer.id) != .bluetooth else {
            return
        }
        notifications.trackPending(pending)
        transport.sendNotificationFrame(payload, to: peer.id)
        refreshNotificationPanelIfVisible()
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            guard let self, self.notifications.expirePending(requestId: pending.requestId) != nil else { return }
            self.refreshNotificationPanelIfVisible()
            timeoutAction?()
        }
    }

    func openNotificationOnPhone(_ item: SyncedNotification) {
        guard let peer = peers.first, peer.connected, transport.peerTransportType(peer.id) != .bluetooth else { return }
        if !item.hasOpenAction {
            launchScrcpyIfAvailable(appName: item.appName, fallbackPackage: item.packageName)
            return
        }
        let requestID = NotificationLimits.newRequestID()
        let pending = PendingNotificationRequest(
            requestId: requestID,
            key: item.key,
            packageName: item.packageName,
            appName: item.appName,
            kind: .open,
            hasOpenAction: true
        )
        sendTrackedNotificationRequest(
            ["type": "notif_open", "key": item.key, "requestId": requestID],
            pending: pending,
            timeoutAction: { [weak self] in
                self?.launchScrcpyIfAvailable(appName: item.appName, fallbackPackage: item.packageName)
            }
        )
    }

    func triggerNotificationAction(_ item: SyncedNotification, action: SyncedNotificationAction, replyText: String?) {
        let requestID = NotificationLimits.newRequestID()
        let kind: NotificationActionKind = replyText == nil ? .action(actionId: action.id) : .reply(actionId: action.id)
        var payload: [String: Any] = [
            "type": replyText == nil ? "notif_action" : "notif_reply",
            "key": item.key,
            "actionId": action.id,
            "requestId": requestID,
        ]
        if let replyText { payload["text"] = replyText }
        let pending = PendingNotificationRequest(
            requestId: requestID,
            key: item.key,
            packageName: item.packageName,
            appName: item.appName,
            kind: kind,
            hasOpenAction: item.hasOpenAction
        )
        sendTrackedNotificationRequest(payload, pending: pending) {
            ToastHUD.shared.show(message: L10n.tr("notif_action_failed"), icon: "exclamationmark.circle")
        }
    }

    func dismissNotification(_ item: SyncedNotification) {
        let requestID = NotificationLimits.newRequestID()
        let pending = PendingNotificationRequest(
            requestId: requestID,
            key: item.key,
            packageName: item.packageName,
            appName: item.appName,
            kind: .dismiss,
            hasOpenAction: false
        )
        sendTrackedNotificationRequest(
            ["type": "notif_dismiss", "key": item.key, "requestId": requestID],
            pending: pending
        )
    }

    func dismissAllNotifications() {
        let keys = Array(notifications.items.filter(\.canDismiss).map(\.key).prefix(NotificationLimits.maxDismissAllKeys))
        guard !keys.isEmpty else { return }
        let requestID = NotificationLimits.newRequestID()
        let pending = PendingNotificationRequest(
            requestId: requestID,
            key: nil,
            packageName: nil,
            appName: nil,
            kind: .dismissAll,
            hasOpenAction: false
        )
        sendTrackedNotificationRequest(
            ["type": "notif_dismiss_all", "keys": keys, "requestId": requestID],
            pending: pending
        )
    }

    func launchScrcpyIfAvailable(appName: String, fallbackPackage: String?) {
        guard scrcpy.isAvailable else { return }
        let host = peers.first?.endpoint.host
        scrcpy.open(peerHost: host, appName: appName, packageName: fallbackPackage) { result in
            if !result.launched {
                ToastHUD.shared.show(message: L10n.tr("notif_scrcpy_failed"), icon: "exclamationmark.circle")
            }
        }
    }

    func postNativeNotificationBanner(_ item: SyncedNotification) {
        let content = UNMutableNotificationContent()
        content.title = item.title.isEmpty ? item.appName : item.title
        content.subtitle = item.appName
        content.body = item.displayBody
        content.sound = .default
        content.userInfo = ["notifKey": item.key]
        if let png = notifications.icons.pngData(for: item.iconHash) {
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("binderclip-icon-\(UUID().uuidString).png")
            if (try? png.write(to: tempURL, options: .atomic)) != nil,
               let attachment = try? UNNotificationAttachment(identifier: UUID().uuidString, url: tempURL, options: nil) {
                content.attachments = [attachment]
            }
        }
        let request = UNNotificationRequest(identifier: "phone-" + item.key, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}

extension AppDelegate: CLLocationManagerDelegate {
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        scheduleStateRefresh()
        sendMacStatus()
    }

    private func sendMacStatus(to peer: String? = nil) {
        guard !waitingForUserWake, let phone = peers.first, phone.connected,
              peer == nil || phone.id == peer else { return }
        let network = connectivity.network
        if network == "wifi", !requestedWiFiAccess, locationAccess.authorizationStatus == .notDetermined {
            requestedWiFiAccess = true
            locationAccess.requestWhenInUseAuthorization()
        }
        let authorized = locationAccess.authorizationStatus == .authorizedAlways
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let name = network == "wifi" && authorized ? CWWiFiClient.shared().interface()?.ssid() : nil
            let value = DeviceStatus.macWire(network: network, ssid: name)
            DispatchQueue.main.async {
                guard let self, !self.waitingForUserWake, self.connectivity.network == network,
                      self.peers.first?.id == phone.id else { return }
                self.transport.sendDeviceControl("device_status", value: value, to: phone.id)
            }
        }
    }
}
