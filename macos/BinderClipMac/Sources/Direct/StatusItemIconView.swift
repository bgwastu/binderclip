import AppKit

final class StatusItemIconView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func resetToIdle(disabled: Bool) {
        alphaValue = disabled ? 0.45 : 1
        if disabled { layer?.removeAllAnimations() }
    }

    func pulseSync() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        wantsLayer = true
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 0.35
        pulse.toValue = 1
        pulse.duration = 0.32
        layer?.add(pulse, forKey: "sync")
    }
}
