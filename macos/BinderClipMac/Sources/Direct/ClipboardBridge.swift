import AppKit

final class ClipboardBridge {
    var onLocalText: ((String, Bool) -> Void)?
    var onLocalImage: ((ImagePayload, Bool) -> Void)?
    var onLocalEmpty: ((Bool) -> Void)?
    var onSensitiveBlocked: (() -> Void)?
    var onLinkCleaned: (() -> Void)?
    var onImageScrubbed: (() -> Void)?
    var cleanLinksEnabled = false
    var stripImageMetadataEnabled = false
    var autoClearSecretsEnabled = false
    private var secretClearWork: DispatchWorkItem?
    let pasteboard: NSPasteboard
    private var changeCount: Int
    private var timer: Timer?
    private var connected = false
    func setConnected(_ value: Bool) {
        guard value != connected else { return }
        connected = value
        if running { configureTimer() }
    }

    private var syncActive = false
    private var running = false
    private var hasCaptured = false

    init(pasteboard: NSPasteboard = AppProfile.current.pasteboard) {
        self.pasteboard = pasteboard
        changeCount = pasteboard.changeCount
    }

    var isAccessDenied: Bool {
        guard #available(macOS 15.4, *) else { return false }
        let sel = NSSelectorFromString("accessBehavior")
        guard pasteboard.responds(to: sel),
              let value = pasteboard.value(forKey: "accessBehavior") as? NSNumber else {
            return false
        }
        return value.intValue == 1
    }

    func start() {
        running = true
        configureTimer()
    }
    func stop() {
        running = false
        timer?.invalidate(); timer = nil
        secretClearWork?.cancel(); secretClearWork = nil
    }
    var hasLocalProtectionEnabled: Bool {
        cleanLinksEnabled || stripImageMetadataEnabled || autoClearSecretsEnabled
    }

    func setSyncActive(_ active: Bool) {
        guard active != syncActive else { return }
        syncActive = active
        if running { configureTimer() }
    }
    private func configureTimer() {
        timer?.invalidate()
        timer = nil
        // Track copies while paired, including disconnected periods, so their version reflects
        // the copy time rather than the time a network connection happens to return.
        guard running, syncActive else { return }
        let timer = Timer(timeInterval: connected ? 0.5 : 1.5, repeats: true) { [weak self] _ in self?.poll() }
        timer.tolerance = connected ? 0.1 : 0.3
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    @discardableResult func applyRemote(_ text: String) -> Bool {
        guard pasteboard.changeCount == changeCount else { captureChanges(); return false }
        let generation = pasteboard.declareTypes([.string], owner: nil)
        pasteboard.setString(text, forType: .string)
        changeCount = generation
        hasCaptured = true
        guard pasteboard.changeCount == generation else { captureChanges(); return false }
        return true
    }
    @discardableResult func applyRemote(_ image: ImagePayload) -> Bool {
        guard pasteboard.changeCount == changeCount else { captureChanges(); return false }
        guard let generation = ImageClipboard.write(image, to: pasteboard, expectedChangeCount: changeCount) else { captureChanges(); return false }
        changeCount = generation
        hasCaptured = true
        guard pasteboard.changeCount == generation else { captureChanges(); return false }
        return true
    }

    func copyReceived(_ text: String) -> Bool {
        changeCount = pasteboard.changeCount
        return applyRemote(text)
    }

    func copyReceived(_ image: ImagePayload) -> Bool {
        changeCount = pasteboard.changeCount
        return applyRemote(image)
    }

    func sendCurrentClipboard() {
        changeCount = pasteboard.changeCount
        hasCaptured = true
        if autoClearSecretsEnabled && ClipboardSecretGuard.isConcealed(pasteboard: pasteboard) {
            handleSensitiveItem(expectedChangeCount: changeCount)
            return
        }
        switch ClipboardClassifier.read(from: pasteboard) {
        case .text(let raw):
            if autoClearSecretsEnabled && ClipboardSecretGuard.containsSecret(raw) {
                handleSensitiveItem(expectedChangeCount: changeCount)
                return
            }
            let text = applyLinkCleanup(raw, notify: true)
            guard text.utf8.count <= SyncProtocol.maximumTextBytes else { DiagnosticLog.shared.error("Clipboard text is too large"); return }
            onLocalText?(text, false)
        case .image(let raw):
            let clean = applyImageScrub(raw, notify: true)
            onLocalImage?(clean, false)
        case .unsupported: DiagnosticLog.shared.warning("Clipboard content is unsupported or unavailable")
        }
    }

    func captureChanges() { poll() }

    private func poll() {
        EnergyCounters.add("clipboard.poll")
        guard !hasCaptured || pasteboard.changeCount != changeCount, !isAccessDenied else { return }
        let bootstrap = !hasCaptured
        hasCaptured = true
        changeCount = pasteboard.changeCount
        EnergyCounters.add("clipboard.decode")
        if autoClearSecretsEnabled && ClipboardSecretGuard.isConcealed(pasteboard: pasteboard) {
            if !bootstrap { handleSensitiveItem(expectedChangeCount: changeCount) }
            onLocalEmpty?(bootstrap)
            return
        }
        switch ClipboardClassifier.read(from: pasteboard) {
        case .image(let raw):
            let clean = applyImageScrub(raw, notify: !bootstrap)
            onLocalImage?(clean, bootstrap)
        case .text(let raw):
            if autoClearSecretsEnabled && ClipboardSecretGuard.containsSecret(raw) {
                if !bootstrap { handleSensitiveItem(expectedChangeCount: changeCount) }
                onLocalEmpty?(bootstrap)
                return
            }
            let text = applyLinkCleanup(raw, notify: !bootstrap)
            guard text.utf8.count <= SyncProtocol.maximumTextBytes else { return }
            onLocalText?(text, bootstrap)
        case .unsupported: onLocalEmpty?(bootstrap)
        }
    }

    private func applyLinkCleanup(_ text: String, notify: Bool) -> String {
        guard cleanLinksEnabled else { return text }
        let cleaned = LinkCleaner.cleanText(text)
        if cleaned != text {
            let generation = pasteboard.declareTypes([.string], owner: nil)
            pasteboard.setString(cleaned, forType: .string)
            changeCount = generation
            if notify { onLinkCleaned?() }
        }
        return cleaned
    }

    private func applyImageScrub(_ image: ImagePayload, notify: Bool) -> ImagePayload {
        guard stripImageMetadataEnabled else { return image }
        let scrubbed = ImageMetadataScrubber.scrub(image.data, mimeType: image.mimeType)
        guard scrubbed != image.data, let next = try? ImagePayload(mimeType: image.mimeType, data: scrubbed) else { return image }
        if let generation = ImageClipboard.write(next, to: pasteboard, expectedChangeCount: changeCount, includeTIFF: false) {
            changeCount = generation
        }
        if notify { onImageScrubbed?() }
        return next
    }

    private func handleSensitiveItem(expectedChangeCount: Int) {
        secretClearWork?.cancel()
        onSensitiveBlocked?()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pasteboard.changeCount == expectedChangeCount else { return }
            // True empty clear (zero pasteboard items, not an empty string).
            let generation = self.pasteboard.clearContents()
            self.changeCount = generation
            self.onLocalEmpty?(false)
        }
        secretClearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + ClipboardSecretGuard.autoClearDelay, execute: work)
    }
}
