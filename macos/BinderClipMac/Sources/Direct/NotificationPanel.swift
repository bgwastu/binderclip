import AppKit
import SwiftUI

private final class NonActivatingNotificationPanel: NSPanel {
    var onEscape: (() -> Void)?

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 344, height: 300),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        // Assign via setter in init so AppKit respects selective focus (clicking Dismiss keeps background app focused).
        self.becomesKeyOnlyIfNeeded = true
        self.level = .statusBar
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.appearance = nil
        self.title = L10n.tr("notif_menu_title")
        self.setAccessibilitySubrole(.floatingWindow)
        self.isReleasedWhenClosed = false
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}

final class NotificationPanelController {
    private var panel: NonActivatingNotificationPanel?
    private var hosting: NSHostingView<NotificationShadeView>?
    private var globalMonitor: Any?
    private var menuObserver: NSObjectProtocol?

    var isVisible: Bool { panel?.isVisible == true }

    deinit {
        removeMonitors()
    }

    func toggle(anchor: NSStatusBarButton?, view: NotificationShadeView) {
        if isVisible {
            hide()
        } else {
            show(anchor: anchor, view: view)
        }
    }

    func update(view: NotificationShadeView) {
        guard let hosting, let panel, panel.isVisible else { return }
        hosting.rootView = view
        resizeAndPosition(panel: panel, hosting: hosting, anchor: nil, keepCurrentOrigin: true)
    }

    func show(anchor: NSStatusBarButton?, view: NotificationShadeView) {
        let window: NonActivatingNotificationPanel
        let host: NSHostingView<NotificationShadeView>
        if let panel, let hosting {
            window = panel
            host = hosting
            host.rootView = view
        } else {
            window = NonActivatingNotificationPanel()
            window.onEscape = { [weak self] in self?.hide() }

            let visual = NSVisualEffectView()
            visual.material = .popover
            visual.blendingMode = .behindWindow
            visual.state = .active
            visual.wantsLayer = true
            visual.layer?.cornerRadius = 16
            visual.layer?.masksToBounds = true
            visual.layer?.borderWidth = 0.5
            visual.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor

            host = NSHostingView(rootView: view)
            host.translatesAutoresizingMaskIntoConstraints = false
            // Attach hosting view before any key/first-responder transition (avoids macOS 26 field-editor issues).
            visual.addSubview(host)
            NSLayoutConstraint.activate([
                host.leadingAnchor.constraint(equalTo: visual.leadingAnchor),
                host.trailingAnchor.constraint(equalTo: visual.trailingAnchor),
                host.topAnchor.constraint(equalTo: visual.topAnchor),
                host.bottomAnchor.constraint(equalTo: visual.bottomAnchor),
            ])
            window.contentView = visual
            panel = window
            hosting = host
        }

        resizeAndPosition(panel: window, hosting: host, anchor: anchor, keepCurrentOrigin: false)
        window.orderFrontRegardless()
        installMonitors()
    }

    func focusKey() {
        panel?.makeKeyAndOrderFront(nil)
    }

    func hide() {
        removeMonitors()
        panel?.orderOut(nil)
    }

    private func resizeAndPosition(
        panel: NonActivatingNotificationPanel,
        hosting: NSHostingView<NotificationShadeView>,
        anchor: NSStatusBarButton?,
        keepCurrentOrigin: Bool
    ) {
        hosting.layoutSubtreeIfNeeded()
        let fitted = hosting.fittingSize
        let width: CGFloat = 344
        let height = min(max(fitted.height, 168), 560)

        if keepCurrentOrigin, let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first {
            let visible = screen.visibleFrame
            let current = panel.frame
            let topY = min(current.maxY, visible.maxY - 8)
            let x = max(visible.minX + 8, min(current.minX, visible.maxX - width - 8))
            panel.setFrame(NSRect(x: x, y: max(visible.minY + 8, topY - height), width: width, height: height), display: true)
            return
        }

        let targetScreen = anchor?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = targetScreen?.visibleFrame else { return }

        let origin: NSPoint
        if let buttonWindow = anchor?.window,
           let screen = buttonWindow.screen,
           buttonWindow.frame.maxY > screen.visibleFrame.maxY - 50 {
            let frame = buttonWindow.frame
            let x = max(visible.minX + 8, min(frame.midX - width / 2, visible.maxX - width - 8))
            let y = max(visible.minY + 8, frame.minY - height - 6)
            origin = NSPoint(x: x, y: y)
        } else {
            // Auto-hidden menu bar (full-screen Space) or hidden by menu bar manager: fall back to top-right.
            origin = NSPoint(x: visible.maxX - width - 12, y: visible.maxY - height - 12)
        }
        panel.setFrame(NSRect(origin: origin, size: NSSize(width: width, height: height)), display: true)
    }

    private func installMonitors() {
        removeMonitors()
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, let panel = self.panel, panel.isVisible else { return }
            let location = NSEvent.mouseLocation
            if !panel.frame.contains(location) {
                DispatchQueue.main.async { [weak self] in self?.hide() }
            }
        }
        menuObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.hide()
        }
    }

    private func removeMonitors() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let menuObserver {
            NotificationCenter.default.removeObserver(menuObserver)
            self.menuObserver = nil
        }
    }
}
