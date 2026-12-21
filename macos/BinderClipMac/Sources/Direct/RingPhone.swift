import AppKit

struct RingSession {
    enum Phase { case confirm, starting, ringing, stopping, uncertain, failed, finished }
    private(set) var phase = Phase.confirm
    let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()

    mutating func press() -> String? {
        switch phase {
        case .confirm: phase = .starting; return "ring_start"
        case .starting, .ringing, .uncertain: phase = .stopping; return "ring_stop"
        default: return nil
        }
    }

    mutating func receive(_ value: String) {
        guard phase != .confirm, phase != .finished, phase != .failed else { return }
        switch value {
        case id + ",ringing" where phase == .starting: phase = .ringing
        case id + ",stopped": phase = .finished
        case id + ",failed": phase = .failed
        default: break
        }
    }

    mutating func timeout() {
        if phase == .stopping { phase = .uncertain }
    }
}

final class RingPhone: NSObject, NSWindowDelegate {
    let peer: String
    private let send: (String, String) -> Void
    private var session = RingSession()
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 370, height: 152),
                                styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private let label = NSTextField(wrappingLabelWithString: "")
    private let progress = NSProgressIndicator()
    private let primary = NSButton()
    private let cancel = NSButton()
    private var timer: Timer?
    var dismissed: (() -> Void)?

    init(peer: String, name: String, send: @escaping (String, String) -> Void) {
        self.peer = peer
        self.send = send
        super.init()
        panel.title = name
        panel.delegate = self
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        label.font = .systemFont(ofSize: 15, weight: .medium)
        panel.contentView?.addSubview(label)
        progress.style = .spinning
        progress.controlSize = .small
        progress.isDisplayedWhenStopped = false
        progress.frame = NSRect(x: 20, y: 112, width: 16, height: 16)
        panel.contentView?.addSubview(progress)
        for button in [primary, cancel] {
            button.bezelStyle = .rounded
            button.target = self
            button.action = #selector(click(_:))
            panel.contentView?.addSubview(button)
        }
        cancel.keyEquivalent = "\u{1b}"
        panel.center()
        render()
    }

    func dismiss() { panel.close() }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func receive(_ value: String) {
        let previous = session.phase
        session.receive(value)
        if previous != session.phase { render() }
    }

    @objc private func click(_ sender: NSButton) {
        if sender === cancel { panel.performClose(nil); return }
        guard let type = session.press() else { return }
        send(type, session.id)
        render()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        switch session.phase {
        case .starting, .ringing: click(primary); return false
        case .stopping: return false
        default: return true
        }
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        dismissed?()
    }

    private func render() {
        timer?.invalidate()
        let phase = session.phase
        switch phase {
        case .finished: panel.close(); return
        case .confirm: label.stringValue = L10n.tr("ring_confirm", panel.title)
        case .starting: label.stringValue = L10n.tr("ring_connecting")
        case .ringing: label.stringValue = L10n.tr("ring_active")
        case .stopping: label.stringValue = L10n.tr("ring_stopping")
        case .uncertain: label.stringValue = L10n.tr("ring_uncertain")
        case .failed: label.stringValue = L10n.tr("ring_failed")
        }
        let busy = phase == .starting || phase == .stopping || phase == .ringing
        if busy { progress.startAnimation(nil) } else { progress.stopAnimation(nil) }
        label.frame = NSRect(x: busy ? 46 : 20, y: 62, width: busy ? 304 : 330, height: 68)
        primary.title = L10n.tr(phase == .confirm ? "ring_begin" : "ring_stop")
        primary.isHidden = phase == .failed
        primary.isEnabled = phase != .stopping
        cancel.title = L10n.tr(phase == .confirm ? "dialog_cancel_button" : "log_close")
        cancel.isHidden = phase != .confirm && phase != .uncertain && phase != .failed
        primary.keyEquivalent = phase == .confirm ? "\r" : (cancel.isHidden ? "\u{1b}" : "")
        var right: CGFloat = 356
        for button in [primary, cancel] where !button.isHidden {
            button.sizeToFit()
            right -= button.frame.width
            button.setFrameOrigin(NSPoint(x: right, y: 14))
            right -= 6
        }
        if busy {
            timer = Timer.scheduledTimer(withTimeInterval: phase == .ringing ? 62 : 5, repeats: false) { [weak self] _ in
                guard let self else { return }
                if phase == .stopping { self.session.timeout(); self.render() }
                else { self.click(self.primary) }
            }
        }
    }
}
