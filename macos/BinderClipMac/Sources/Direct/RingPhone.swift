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

final class RingPhone: NSObject {
    let peer: String
    private let name: String
    private let send: (String, String) -> Void
    private var session = RingSession()
    private var alert: NSAlert?
    private var timer: Timer?
    var dismissed: (() -> Void)?

    init(peer: String, name: String, send: @escaping (String, String) -> Void) {
        self.peer = peer
        self.name = name
        self.send = send
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        if let alert {
            alert.window.makeKeyAndOrderFront(nil)
            return
        }
        let confirmation = NSAlert()
        confirmation.messageText = L10n.tr("ring_confirm", name)
        confirmation.informativeText = L10n.tr("ring_detail")
        confirmation.addButton(withTitle: L10n.tr("ring_begin"))
        confirmation.addButton(withTitle: L10n.tr("dialog_cancel_button")).keyEquivalent = "\u{1b}"
        alert = confirmation
        let response = confirmation.runModal()
        guard alert === confirmation else { return }
        alert = nil
        if response == .alertFirstButtonReturn { advance() } else { dismiss() }
    }

    @objc func dismiss() {
        timer?.invalidate()
        if let window = alert?.window {
            if NSApp.modalWindow === window { NSApp.abortModal() }
            window.orderOut(nil)
        }
        alert = nil
        dismissed?()
    }

    func receive(_ value: String) {
        let previous = session.phase
        session.receive(value)
        if previous != session.phase { render() }
    }

    @objc private func advance() {
        guard let type = session.press() else { return }
        send(type, session.id)
        render()
    }

    private func render() {
        timer?.invalidate()
        let phase = session.phase
        switch phase {
        case .confirm: return
        case .finished: dismiss(); return
        case .failed, .uncertain:
            let problem = NSAlert()
            problem.messageText = name
            problem.informativeText = L10n.tr(phase == .failed ? "ring_failed" : "ring_uncertain")
            if phase == .uncertain { addStop(to: problem) }
            let close = problem.addButton(withTitle: L10n.tr("log_close"))
            close.target = self
            close.action = #selector(dismiss)
            close.keyEquivalent = "\u{1b}"
            present(problem)
            return
        case .starting, .ringing, .stopping:
            let status: NSAlert
            if let alert, alert.accessoryView != nil {
                status = alert
            } else {
                status = NSAlert()
                status.informativeText = name
                let progress = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 220, height: 12))
                progress.style = .bar
                progress.isIndeterminate = true
                progress.startAnimation(nil)
                status.accessoryView = progress
                addStop(to: status)
            }
            switch phase {
            case .starting: status.messageText = L10n.tr("ring_connecting")
            case .ringing: status.messageText = L10n.tr("ring_active")
            default: status.messageText = L10n.tr("ring_stopping")
            }
            status.buttons.first?.isEnabled = phase != .stopping
            if alert === status { status.layout() } else { present(status) }
            timer = Timer.scheduledTimer(withTimeInterval: phase == .ringing ? 62 : 5, repeats: false) { [weak self] _ in
                guard let self else { return }
                if phase == .stopping { self.session.timeout(); self.render() }
                else { self.advance() }
            }
        }
    }

    private func addStop(to alert: NSAlert) {
        let stop = alert.addButton(withTitle: L10n.tr("ring_stop"))
        stop.target = self
        stop.action = #selector(advance)
    }

    // Let AppKit lay out the status window without entering another modal run loop.
    // Transport replies and the phone's local Stop action must still reach the main queue.
    private func present(_ next: NSAlert) {
        alert?.window.orderOut(nil)
        alert = next
        next.layout()
        next.window.center()
        next.window.makeKeyAndOrderFront(nil)
    }
}
