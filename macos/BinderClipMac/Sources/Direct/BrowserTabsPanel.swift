import AppKit
import SwiftUI

struct BrowserTabEntry: Equatable, Identifiable {
    var id: String { url.absoluteString }
    let url: URL
    let title: String
    let host: String
    let favicon: NSImage?
}

enum BrowserTabsPanelState: Equatable {
    case loading
    case empty
    case permissionRequired
    case loaded([BrowserTabEntry])
}

final class BrowserTabsPanelModel: ObservableObject {
    @Published var state: BrowserTabsPanelState = .loading
    @Published var query: String = ""
}

private struct BrowserTabsShadeView: View {
    @ObservedObject var model: BrowserTabsPanelModel
    let onSelect: (BrowserTabEntry) -> Void
    let onRefresh: () -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredID: String?
    @FocusState private var searchFocused: Bool

    private var filtered: [BrowserTabEntry] {
        guard case .loaded(let entries) = model.state else { return [] }
        let q = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return entries }
        return entries.filter {
            $0.title.localizedCaseInsensitiveContains(q) || $0.host.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(L10n.tr("send_browser_tab"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer()
                Button(action: onRefresh) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(L10n.tr("tabs_refresh"))
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(L10n.tr("log_close"))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()
                .opacity(colorScheme == .dark ? 0.35 : 0.6)

            if case .loaded(let entries) = model.state, entries.count > 4 {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                    TextField(L10n.tr("tabs_search_placeholder"), text: $model.query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .focused($searchFocused)
                    if !model.query.isEmpty {
                        Button { model.query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor).opacity(colorScheme == .dark ? 0.55 : 0.85))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 0.5)
                )
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .onAppear {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { searchFocused = true }
                }
            }

            content
        }
        .frame(width: 344)
        .frame(minHeight: 140, maxHeight: 480)
        .onExitCommand(perform: onClose)
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .loading:
            VStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L10n.tr("browser_tabs_loading"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 110)

        case .permissionRequired:
            centered(icon: "lock.shield", text: L10n.tr("allow_browser_automation"))

        case .empty:
            centered(icon: "safari", text: L10n.tr("browser_tabs_empty"))

        case .loaded:
            let rows = filtered
            if rows.isEmpty {
                centered(icon: "magnifyingglass", text: L10n.tr("log_no_matching"))
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(rows) { entry in
                            tabRow(entry)
                        }
                    }
                    .padding(8)
                }
            }
        }
    }

    private func centered(icon: String, text: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 20))
                .foregroundStyle(.tertiary)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 28)
        .frame(maxWidth: .infinity, minHeight: 110)
    }

    private func tabRow(_ entry: BrowserTabEntry) -> some View {
        let hovered = hoveredID == entry.id
        return Button {
            onSelect(entry)
        } label: {
            HStack(spacing: 9) {
                if let icon = entry.favicon {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 16, height: 16)
                } else {
                    Image(systemName: "globe")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(entry.host)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(hovered ? Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.07) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredID = hovering ? entry.id : (hoveredID == entry.id ? nil : hoveredID)
        }
        .help("\(entry.title)\n\(entry.host)")
    }
}

private final class BrowserTabsFloatingPanel: NSPanel {
    var onEscape: (() -> Void)?

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 344, height: 260),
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
        self.title = L10n.tr("send_browser_tab")
        self.setAccessibilitySubrole(.floatingWindow)
        self.isReleasedWhenClosed = false
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
}

final class BrowserTabsPanelController {
    let model = BrowserTabsPanelModel()
    private var panel: BrowserTabsFloatingPanel?
    private var hosting: NSHostingView<BrowserTabsShadeView>?
    private var globalMonitor: Any?
    private var menuObserver: NSObjectProtocol?

    var isVisible: Bool { panel?.isVisible == true }
    deinit { removeMonitors() }

    func show(
        anchor: NSStatusBarButton?,
        onSelect: @escaping (BrowserTabEntry) -> Void,
        onRefresh: @escaping () -> Void
    ) {
        model.query = ""
        let view = BrowserTabsShadeView(
            model: model,
            onSelect: { [weak self] entry in
                self?.hide()
                onSelect(entry)
            },
            onRefresh: onRefresh,
            onClose: { [weak self] in self?.hide() }
        )
        let window: BrowserTabsFloatingPanel
        let host: NSHostingView<BrowserTabsShadeView>
        if let panel, let hosting {
            window = panel
            host = hosting
            host.rootView = view
        } else {
            window = BrowserTabsFloatingPanel()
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
        window.makeKeyAndOrderFront(nil)
        installMonitors()
        onRefresh()
    }

    func refreshSize() {
        guard let panel, panel.isVisible, let hosting else { return }
        resizeAndPosition(panel: panel, hosting: hosting, anchor: nil, keepCurrentOrigin: true)
    }

    func hide() {
        removeMonitors()
        panel?.orderOut(nil)
    }

    private func resizeAndPosition(
        panel: BrowserTabsFloatingPanel,
        hosting: NSHostingView<BrowserTabsShadeView>,
        anchor: NSStatusBarButton?,
        keepCurrentOrigin: Bool
    ) {
        hosting.layoutSubtreeIfNeeded()
        let fitted = hosting.fittingSize
        let width: CGFloat = 344
        let height = min(max(fitted.height, 140), 480)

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
