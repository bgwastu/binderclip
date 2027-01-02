import AppKit
import UserNotifications

/// Coordinates mirrored Android notifications, panel state, icon fetches, native banners, and scrcpy handoff.
final class NotificationCoordinator {
    let store = NotificationStore()
    let panel = FloatingPanelController<NotificationShadeView>(
        title: L10n.tr("notif_menu_title"),
        width: 344,
        minHeight: 168,
        maxHeight: 560
    )
    private let scrcpy = ScrcpyLauncher()
    private let transport: WebSocketServer
    private let currentPeer: () -> Peer?
    private let isSleeping: () -> Bool
    private let onStateChanged: () -> Void
    private let onBeforeShow: () -> Void

    private var sessionEpoch = 0
    private var bannersEnabled: Bool {
        get { AppProfile.current.defaults.bool(forKey: "notification-banners-enabled") }
        set { AppProfile.current.defaults.set(newValue, forKey: "notification-banners-enabled") }
    }

    init(
        transport: WebSocketServer,
        currentPeer: @escaping () -> Peer?,
        isSleeping: @escaping () -> Bool,
        onStateChanged: @escaping () -> Void,
        onBeforeShow: @escaping () -> Void
    ) {
        self.transport = transport
        self.currentPeer = currentPeer
        self.isSleeping = isSleeping
        self.onStateChanged = onStateChanged
        self.onBeforeShow = onBeforeShow

        store.onRequestIcons = { [weak self] hashes in
            guard let self, let peer = self.currentPeer(), peer.connected else { return }
            self.transport.sendNotificationFrame(["type": "notif_icon_request", "hashes": hashes], to: peer.id)
        }
        store.onNotificationPosted = { [weak self] item in
            guard let self else { return }
            if self.panel.isVisible { self.store.markAllSeen() }
            self.onStateChanged()
            self.refreshIfVisible()
            if self.bannersEnabled && !self.panel.isVisible && !self.isSleeping() {
                self.postNativeBanner(item)
            }
        }
        store.onActionResult = { [weak self] pending, status in
            guard let self else { return }
            self.refreshIfVisible()
            self.onStateChanged()
            if pending.kind == .open {
                let fallbackPkg = status == "ok" ? nil : pending.packageName
                self.launchScrcpyIfAvailable(appName: pending.appName ?? "", fallbackPackage: fallbackPkg)
            } else if status != "ok" {
                ToastHUD.shared.show(message: L10n.tr("notif_action_failed"), icon: "exclamationmark.circle")
            }
        }
        transport.onNotificationFrame = { [weak self] peer, type, payload in
            guard let self, !self.isSleeping(), self.currentPeer()?.id == peer else { return }
            self.store.receive(type: type, payload: payload)
            if self.panel.isVisible { self.store.markAllSeen() }
            self.onStateChanged()
            self.refreshIfVisible()
        }
    }

    var unseenCount: Int { store.unseenCount }

    func clear(dropIcons: Bool) {
        sessionEpoch &+= 1
        panel.hide()
        store.clearAll(dropIcons: dropIcons)
    }

    func hide() { panel.hide() }

    func updateTransport() {
        guard let peer = currentPeer(), peer.connected else {
            store.updateTransport(.disconnected)
            refreshIfVisible()
            return
        }
        switch transport.peerTransportType(peer.id) {
        case .bluetooth:
            store.updateTransport(.bluetoothUnsupported)
        case .lan, .mesh:
            let supports = transport.peerSupportsNotifications(peer.id)
            if !supports {
                store.updateTransport(.connected(phoneSupports: false, enabled: false, permissionGranted: false))
            } else if case .connected(true, _, _) = store.transportState {
                // Keep the phone's reported enabled/permission state.
            } else {
                store.updateTransport(.connected(phoneSupports: true, enabled: false, permissionGranted: false))
            }
        case .none:
            store.updateTransport(.disconnected)
        }
        refreshIfVisible()
    }

    func toggle(anchor: NSStatusBarButton?) {
        onBeforeShow()
        updateTransport()
        let opening = !panel.isVisible
        panel.toggle(anchor: anchor, view: makeView())
        if opening {
            store.markAllSeen()
            onStateChanged()
            refreshIfVisible()
        }
    }

    func openFocused(key: String, anchor: NSStatusBarButton?) {
        onBeforeShow()
        updateTransport()
        store.focusedKey = key
        panel.show(anchor: anchor, view: makeView())
        store.markAllSeen()
        onStateChanged()
    }

    private func refreshIfVisible() {
        guard panel.isVisible else { return }
        panel.update(view: makeView())
    }

    private func makeView() -> NotificationShadeView {
        let phoneName = currentPeer()?.name ?? L10n.tr("no_phones_yet")
        let callbacks = NotificationShadeCallbacks(
            onClose: { [weak self] in self?.panel.hide() },
            onOpen: { [weak self] item in self?.openOnPhone(item) },
            onAction: { [weak self] item, action in self?.triggerAction(item, action: action, replyText: nil) },
            onReply: { [weak self] item, action, text in self?.triggerAction(item, action: action, replyText: text) },
            onDismiss: { [weak self] item in self?.dismiss(item) },
            onDismissAll: { [weak self] in self?.dismissAll() },
            onToggleBanners: { [weak self] in
                guard let self else { return }
                self.bannersEnabled.toggle()
                self.refreshIfVisible()
            },
            onFocusInput: { [weak self] in self?.panel.focusKey() }
        )
        return NotificationShadeView(store: store, phoneName: phoneName, bannersEnabled: bannersEnabled, callbacks: callbacks)
    }

    private func sendTracked(
        _ payload: [String: Any],
        pending: PendingNotificationRequest,
        timeoutAction: (() -> Void)? = nil
    ) {
        guard let peer = currentPeer(), peer.connected, transport.peerTransportType(peer.id) != .bluetooth else { return }
        let epoch = sessionEpoch
        store.trackPending(pending)
        transport.sendNotificationFrame(payload, to: peer.id)
        refreshIfVisible()
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            guard let self, self.sessionEpoch == epoch, self.store.expirePending(requestId: pending.requestId) != nil else { return }
            self.refreshIfVisible()
            timeoutAction?()
        }
    }

    private func openOnPhone(_ item: SyncedNotification) {
        guard let peer = currentPeer(), peer.connected, transport.peerTransportType(peer.id) != .bluetooth else { return }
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
        sendTracked(["type": "notif_open", "key": item.key, "requestId": requestID], pending: pending) { [weak self] in
            self?.launchScrcpyIfAvailable(appName: item.appName, fallbackPackage: item.packageName)
        }
    }

    private func triggerAction(_ item: SyncedNotification, action: SyncedNotificationAction, replyText: String?) {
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
        sendTracked(payload, pending: pending) {
            ToastHUD.shared.show(message: L10n.tr("notif_action_failed"), icon: "exclamationmark.circle")
        }
    }

    private func dismiss(_ item: SyncedNotification) {
        let requestID = NotificationLimits.newRequestID()
        let pending = PendingNotificationRequest(
            requestId: requestID,
            key: item.key,
            packageName: item.packageName,
            appName: item.appName,
            kind: .dismiss,
            hasOpenAction: false
        )
        sendTracked(["type": "notif_dismiss", "key": item.key, "requestId": requestID], pending: pending)
    }

    private func dismissAll() {
        let keys = Array(store.items.filter(\.canDismiss).map(\.key).prefix(NotificationLimits.maxDismissAllKeys))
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
        sendTracked(["type": "notif_dismiss_all", "keys": keys, "requestId": requestID], pending: pending)
    }

    private func launchScrcpyIfAvailable(appName: String, fallbackPackage: String?) {
        guard scrcpy.isAvailable else { return }
        let host = currentPeer()?.endpoint.host
        scrcpy.open(peerHost: host, appName: appName, packageName: fallbackPackage) { result in
            if !result.launched {
                ToastHUD.shared.show(message: L10n.tr("notif_scrcpy_failed"), icon: "exclamationmark.circle")
            }
        }
    }

    private func postNativeBanner(_ item: SyncedNotification) {
        let content = UNMutableNotificationContent()
        content.title = item.title.isEmpty ? item.appName : item.title
        content.subtitle = item.appName
        content.body = item.displayBody
        content.sound = .default
        content.userInfo = ["notifKey": item.key]
        if let png = store.icons.pngData(for: item.iconHash) {
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("binderclip-icon-\(UUID().uuidString).png")
            if (try? png.write(to: tempURL, options: .atomic)) != nil {
                if let attachment = try? UNNotificationAttachment(identifier: UUID().uuidString, url: tempURL, options: nil) {
                    content.attachments = [attachment]
                } else {
                    try? FileManager.default.removeItem(at: tempURL)
                }
            }
        }
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "phone-" + item.key, content: content, trigger: nil)
        )
    }
}
