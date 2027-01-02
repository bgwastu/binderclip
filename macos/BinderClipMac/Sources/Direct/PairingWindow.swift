import AppKit
import CoreImage
import SwiftUI

private final class PairingViewModel: ObservableObject {
    @Published var statusText: String = L10n.tr("pairing_scan_detail")
    @Published var statusIsSuccess: Bool = false
    @Published var qrImage: NSImage?
    @Published var countdownText: String = L10n.tr("pairing_expires_in", "5:00")
    @Published var endpointsText: String = ""
    @Published var copied: Bool = false
    @Published var canCopy: Bool = false
}

private struct PairingWindowView: View {
    @ObservedObject var model: PairingViewModel
    let onCopy: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 4) {
                Text(L10n.tr("pairing_window_title"))
                    .font(.title2.weight(.semibold))
                Text(model.statusText)
                    .font(.callout)
                    .foregroundStyle(model.statusIsSuccess ? Color.green : Color.secondary)
                    .multilineTextAlignment(.center)
            }

            GroupBox {
                Group {
                    if let qr = model.qrImage {
                        Image(nsImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                    } else {
                        ProgressView()
                    }
                }
                .padding(12)
                .frame(width: 244, height: 244)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(4)
            }

            Text(model.countdownText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)

            Button(action: onCopy) {
                Label(
                    L10n.tr(model.copied ? "pairing_link_copied" : "copy_pairing_link"),
                    systemImage: model.copied ? "checkmark" : "doc.on.doc"
                )
                .frame(minWidth: 200)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!model.canCopy)

            if !model.endpointsText.isEmpty {
                Text(model.endpointsText)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                step("1.", L10n.tr("pairing_step_1"))
                step("2.", L10n.tr("pairing_step_2"))
                step("3.", L10n.tr("pairing_step_3"))
            }
            .frame(maxWidth: 260, alignment: .leading)
        }
        .padding(22)
        .frame(width: 340)
    }

    private func step(_ num: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(num)
                .font(.callout.monospacedDigit().weight(.medium))
                .foregroundStyle(.secondary)
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

final class PairingWindow: NSObject, NSWindowDelegate {
    private let model = PairingViewModel()
    private var window: NSWindow?
    private var invitationProvider: (() -> URL?)?
    private var currentPairingURL: URL?
    private var expiresAt = Date()
    private var timer: Timer?

    func show(statusText: String = L10n.tr("pairing_scan_detail"), invitationProvider: @escaping () -> URL?) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.show(statusText: statusText, invitationProvider: invitationProvider) }
            return
        }
        self.invitationProvider = invitationProvider
        if window == nil { buildWindow() }
        model.statusText = statusText
        model.statusIsSuccess = false
        refreshInvite()
        window?.contentView?.layoutSubtreeIfNeeded()
        if let size = window?.contentView?.fittingSize { window?.setContentSize(size) }
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func closeWithSuccess() {
        model.statusText = L10n.tr("pairing_success")
        model.statusIsSuccess = true
        stopTimer()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.window?.close()
            self?.model.statusIsSuccess = false
        }
    }

    func windowWillClose(_ notification: Notification) { stopTimer() }

    private func buildWindow() {
        let view = PairingWindowView(model: model, onCopy: { [weak self] in self?.copyPairingLink() })
        let hosting = NSHostingView(rootView: view)
        let created = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 520),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        created.title = L10n.tr("pairing_window_title")
        created.isReleasedWhenClosed = false
        created.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        created.contentView = hosting
        created.delegate = self
        window = created
    }

    private func copyPairingLink() {
        guard let url = currentPairingURL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
        model.copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            self?.model.copied = false
        }
    }

    private func refreshInvite() {
        guard let url = invitationProvider?() else {
            currentPairingURL = nil
            model.statusText = L10n.tr("pairing_no_address")
            model.qrImage = nil
            model.endpointsText = ""
            model.canCopy = false
            return
        }
        currentPairingURL = url
        model.canCopy = true
        model.qrImage = qr(url.absoluteString)
        if let info = SyncProtocol.parsePairingURL(url.absoluteString) {
            let hosts = info.endpoints.compactMap { SyncProtocol.parseEndpoint($0)?.host }
            model.endpointsText = hosts.joined(separator: ", ")
        }
        expiresAt = Date().addingTimeInterval(SyncProtocol.pairingWindowSeconds)
        #if DEBUG
        DiagnosticLog.shared.info("Pairing invitation generated")
        print("[BinderClip Debug] Pairing invitation saved privately")
        fflush(stdout)
        let debugDir = AppProfile.current.stateDirectory
        try? FileManager.default.createDirectory(at: debugDir, withIntermediateDirectories: true)
        try? url.absoluteString.write(to: debugDir.appendingPathComponent("debug-invite.txt"), atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: debugDir.appendingPathComponent("debug-invite.txt").path)
        #endif
        updateCountdown()
        stopTimer()
        let timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.updateCountdown() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func updateCountdown() {
        let seconds = max(0, Int(expiresAt.timeIntervalSinceNow.rounded(.up)))
        if seconds == 0 { refreshInvite(); return }
        let timeString = String(format: "%d:%02d", seconds / 60, seconds % 60)
        model.countdownText = L10n.tr("pairing_expires_in", timeString)
    }

    private func stopTimer() { timer?.invalidate(); timer = nil }

    private func qr(_ content: String) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(content.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let extent = output.extent
        guard extent.width > 0, extent.height > 0, extent.width.isFinite, extent.height.isFinite else { return nil }
        let target: CGFloat = 232
        let scale = max(1, floor(min(target / extent.width, target / extent.height)))
        let scaled = output.transformed(by: .init(scaleX: scale, y: scale))
        let scaledExtent = scaled.extent
        guard scaledExtent.width > 0, scaledExtent.height > 0 else { return nil }
        let context = CIContext(options: [.useSoftwareRenderer: false])
        guard let cgImage = context.createCGImage(scaled, from: scaledExtent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}
