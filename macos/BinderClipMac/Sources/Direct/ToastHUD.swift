import AppKit
import SwiftUI

private struct NativeHUDView: View {
    let message: String
    let icon: String
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(icon.contains("exclamationmark") ? Color.red : Color.secondary)
            Text(message)
                .font(.callout.weight(.medium))
                .lineLimit(1)
            Button(action: onClose) {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .controlSize(.mini)
            .accessibilityLabel(L10n.tr("log_close"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

private final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Lightweight transient status HUD backed by native macOS `NSVisualEffectView(.hudWindow)`.
final class ToastHUD {
    static let shared = ToastHUD()
    private var panel: HUDPanel?
    private var hosting: NSHostingView<NativeHUDView>?
    private var dismissal: DispatchWorkItem?
    private var revision = 0

    func show(message: String, icon: String = "checkmark.circle.fill") {
        DispatchQueue.main.async { [weak self] in self?.present(message, icon: icon) }
    }

    private func present(_ message: String, icon: String) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        dismissal?.cancel()
        revision += 1
        let view = NativeHUDView(message: message, icon: icon, onClose: { [weak self] in self?.dismiss() })
        let window: HUDPanel
        let content: NSHostingView<NativeHUDView>
        if let panel, let hosting {
            window = panel
            content = hosting
            content.rootView = view
        } else {
            window = HUDPanel(
                contentRect: NSRect(x: 0, y: 0, width: 260, height: 44),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            window.level = .floating
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = true
            window.appearance = nil
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            window.isReleasedWhenClosed = false

            let visual = NSVisualEffectView()
            visual.material = .hudWindow
            visual.blendingMode = .behindWindow
            visual.state = .active
            visual.wantsLayer = true
            visual.layer?.cornerRadius = 12
            visual.layer?.masksToBounds = true

            content = NSHostingView(rootView: view)
            content.translatesAutoresizingMaskIntoConstraints = false
            visual.addSubview(content)
            NSLayoutConstraint.activate([
                content.leadingAnchor.constraint(equalTo: visual.leadingAnchor),
                content.trailingAnchor.constraint(equalTo: visual.trailingAnchor),
                content.topAnchor.constraint(equalTo: visual.topAnchor),
                content.bottomAnchor.constraint(equalTo: visual.bottomAnchor),
            ])
            window.contentView = visual
            panel = window
            hosting = content
        }

        content.layoutSubtreeIfNeeded()
        let fitted = content.fittingSize
        let width = max(160, min(fitted.width, 460))
        let height = max(40, fitted.height)
        let visible = screen.visibleFrame
        let frame = NSRect(x: visible.midX - width / 2, y: visible.maxY - height - 18, width: width, height: height)
        if !window.isVisible {
            window.setFrame(frame.offsetBy(dx: 0, dy: 8), display: false)
            window.alphaValue = 0
            window.orderFront(nil)
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            window.animator().setFrame(frame, display: true)
            window.animator().alphaValue = 1
        }
        let work = DispatchWorkItem { [weak self] in self?.dismiss() }
        dismissal = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    private func dismiss() {
        dismissal?.cancel()
        dismissal = nil
        guard let panel, panel.isVisible else { return }
        let current = revision
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.16
            panel.animator().setFrame(panel.frame.offsetBy(dx: 0, dy: 6), display: true)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self, weak panel] in
            if self?.revision == current { panel?.orderOut(nil) }
        })
    }
}
