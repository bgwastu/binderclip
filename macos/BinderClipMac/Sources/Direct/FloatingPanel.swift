import AppKit
import SwiftUI

private final class NonActivatingFloatingPanel: NSPanel {
    var onEscape: (() -> Void)?

    init(title: String, initialSize: NSSize) {
        super.init(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        self.becomesKeyOnlyIfNeeded = true
        self.level = .statusBar
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.appearance = nil
        self.title = title
        self.setAccessibilitySubrole(.floatingWindow)
        self.isReleasedWhenClosed = false
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
}

/// Shared native popover-backed floating panel for menu-bar utilities (Notifications, Browser Tabs).
final class FloatingPanelController<Content: View> {
    private let title: String
    private let width: CGFloat
    private let minHeight: CGFloat
    private let maxHeight: CGFloat
    private var panel: NonActivatingFloatingPanel?
    private var hosting: NSHostingView<Content>?
    private var globalMonitor: Any?
    private var menuObserver: NSObjectProtocol?

    var isVisible: Bool { panel?.isVisible == true }

    init(title: String, width: CGFloat = 344, minHeight: CGFloat = 148, maxHeight: CGFloat = 560) {
        self.title = title
        self.width = width
        self.minHeight = minHeight
        self.maxHeight = maxHeight
    }

    deinit {
        removeMonitors()
    }

    func toggle(anchor: NSStatusBarButton?, view: Content, makeKeyOnOpen: Bool = false) {
        if isVisible {
            hide()
        } else {
            show(anchor: anchor, view: view, makeKeyOnOpen: makeKeyOnOpen)
        }
    }

    func show(anchor: NSStatusBarButton?, view: Content, makeKeyOnOpen: Bool = false) {
        let window: NonActivatingFloatingPanel
        let host: NSHostingView<Content>
        if let panel, let hosting {
            window = panel
            host = hosting
            host.rootView = view
        } else {
            window = NonActivatingFloatingPanel(title: title, initialSize: NSSize(width: width, height: minHeight))
            window.onEscape = { [weak self] in self?.hide() }

            let visual = NSVisualEffectView()
            visual.material = .popover
            visual.blendingMode = .behindWindow
            visual.state = .active
            visual.wantsLayer = true
            visual.layer?.cornerRadius = 14
            visual.layer?.masksToBounds = true
            visual.layer?.borderWidth = 0.5
            visual.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.5).cgColor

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
        if makeKeyOnOpen {
            window.makeKeyAndOrderFront(nil)
        } else {
            window.orderFrontRegardless()
        }
        installMonitors()
    }

    func update(view: Content) {
        guard let hosting, let panel, panel.isVisible else { return }
        hosting.rootView = view
        resizeAndPosition(panel: panel, hosting: hosting, anchor: nil, keepCurrentOrigin: true)
    }

    func refreshSize() {
        guard let hosting, let panel, panel.isVisible else { return }
        resizeAndPosition(panel: panel, hosting: hosting, anchor: nil, keepCurrentOrigin: true)
    }

    func focusKey() {
        panel?.makeKeyAndOrderFront(nil)
    }

    func hide() {
        removeMonitors()
        panel?.orderOut(nil)
    }

    private func resizeAndPosition(
        panel: NonActivatingFloatingPanel,
        hosting: NSHostingView<Content>,
        anchor: NSStatusBarButton?,
        keepCurrentOrigin: Bool
    ) {
        hosting.layoutSubtreeIfNeeded()
        let height = min(max(hosting.fittingSize.height, minHeight), maxHeight)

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
            origin = NSPoint(x: visible.maxX - width - 12, y: visible.maxY - height - 12)
        }
        panel.setFrame(NSRect(origin: origin, size: NSSize(width: width, height: height)), display: true)
    }

    private func installMonitors() {
        removeMonitors()
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, let panel = self.panel, panel.isVisible else { return }
            if !panel.frame.contains(NSEvent.mouseLocation) {
                DispatchQueue.main.async { [weak self] in self?.hide() }
            }
        }
        menuObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in self?.hide() }
    }

    private func removeMonitors() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor); self.globalMonitor = nil }
        if let menuObserver { NotificationCenter.default.removeObserver(menuObserver); self.menuObserver = nil }
    }
}
