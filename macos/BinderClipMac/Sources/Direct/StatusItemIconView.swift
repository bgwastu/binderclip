import AppKit

final class StatusItemIconView: NSImageView {
    var onDrop: (([URL]) -> Void)? {
        didSet { registerForDraggedTypes([.fileURL]) }
    }
    static func files(_ board: NSPasteboard) -> [URL]? {
        guard let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else { return nil }
        return urls
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let urls = Self.files(sender.draggingPasteboard), urls.count <= TransferBatch.maximumFiles,
              urls.allSatisfy({ (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }) else { return [] }
        alphaValue = 0.6
        return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { alphaValue = 1 }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        alphaValue = 1
        guard let urls = Self.files(sender.draggingPasteboard), let onDrop else { return false }
        onDrop(urls)
        return true
    }
    private let ring = CAShapeLayer()
    private let unreadDot = CAShapeLayer()

    private var showsUnreadDot = false

    func setUnreadDot(_ visible: Bool) {
        showsUnreadDot = visible
        renderUnreadDot()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        renderUnreadDot()
    }

    private func renderUnreadDot() {
        unreadDot.removeFromSuperlayer()
        guard showsUnreadDot else { return }
        wantsLayer = true
        layer?.masksToBounds = false
        let diameter: CGFloat = 7.5
        let rect = CGRect(
            x: bounds.maxX - diameter,
            y: bounds.maxY - diameter,
            width: diameter,
            height: diameter
        )
        unreadDot.path = CGPath(ellipseIn: rect, transform: nil)
        var resolved: CGColor = NSColor.labelColor.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            resolved = NSColor.labelColor.cgColor
        }
        unreadDot.fillColor = resolved
        unreadDot.strokeColor = nil
        layer?.addSublayer(unreadDot)
    }

    func update(_ event: TransferProgress) {
        ring.removeFromSuperlayer()
        guard event.isActive else { return }
        wantsLayer = true
        ring.path = CGPath(ellipseIn: bounds.insetBy(dx: 1, dy: 1), transform: nil)
        ring.strokeColor = NSColor.controlAccentColor.cgColor
        ring.fillColor = nil
        ring.lineWidth = 2
        let batch = event.metadata.batch
        ring.strokeEnd = (Double(batch?.index ?? 0) + event.fraction) / Double(batch?.count ?? 1)
        layer?.addSublayer(ring)
    }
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
