import AppKit
import SwiftUI

private final class LogViewModel: ObservableObject {
    @Published var events: [DiagnosticEvent] = []
    @Published var query: String = ""
    @Published var filterIndex: Int = 0
    @Published var autoScroll: Bool = true
}

private struct LogWindowView: View {
    @ObservedObject var model: LogViewModel
    let onCopy: (String) -> Void
    let onClear: () -> Void
    let onClose: () -> Void

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private var filtered: [DiagnosticEvent] {
        model.events.filter { event in
            switch model.filterIndex {
            case 1 where event.level != .error: return false
            case 2 where event.level != .warning: return false
            case 3 where event.level != .info: return false
            default: break
            }
            let q = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty else { return true }
            return event.message.localizedCaseInsensitiveContains(q)
                || event.level.rawValue.localizedCaseInsensitiveContains(q)
                || Self.timeFormatter.string(from: event.date).contains(q)
        }
    }

    var body: some View {
        let rows = filtered
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                TextField(L10n.tr("log_search_placeholder"), text: $model.query)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 220)
                Spacer()
                Picker("", selection: $model.filterIndex) {
                    Text(L10n.tr("log_filter_all")).tag(0)
                    Text(L10n.tr("log_filter_errors")).tag(1)
                    Text(L10n.tr("log_filter_warnings")).tag(2)
                    Text(L10n.tr("log_filter_info")).tag(3)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }

            GroupBox {
                if rows.isEmpty {
                    Text(model.query.isEmpty && model.filterIndex == 0 ? L10n.tr("log_no_events") : L10n.tr("log_no_matching"))
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(8)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 3) {
                                ForEach(Array(rows.enumerated()), id: \.offset) { idx, event in
                                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                                        Text(Self.timeFormatter.string(from: event.date))
                                            .foregroundStyle(.secondary)
                                        Text("[\(event.level.rawValue.uppercased())]")
                                            .fontWeight(.semibold)
                                            .foregroundStyle(levelColor(event.level))
                                        Text(event.message)
                                            .foregroundStyle(.primary)
                                            .textSelection(.enabled)
                                    }
                                    .font(.system(size: 12, design: .monospaced))
                                    .id(idx)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                        }
                        .onChange(of: rows.count) { count in
                            if model.autoScroll && count > 0 {
                                proxy.scrollTo(count - 1, anchor: .bottom)
                            }
                        }
                    }
                }
            }
            .frame(minHeight: 300)

            HStack(spacing: 8) {
                Text(L10n.tr("log_events_count", rows.count))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Toggle(L10n.tr("log_auto_scroll"), isOn: $model.autoScroll)
                    .toggleStyle(.button)
                    .controlSize(.small)
                Button(L10n.tr("log_copy")) {
                    let text = rows.map {
                        "\(Self.timeFormatter.string(from: $0.date)) [\($0.level.rawValue.uppercased())] \($0.message)"
                    }.joined(separator: "\n")
                    onCopy(text)
                }
                Button(L10n.tr("log_clear"), action: onClear)
                Button(L10n.tr("log_close"), action: onClose)
            }
        }
        .padding(14)
        .frame(minWidth: 540, minHeight: 360)
    }

    private func levelColor(_ level: DiagnosticLevel) -> Color {
        switch level {
        case .error: return .red
        case .warning: return .orange
        case .info: return .secondary
        }
    }
}

final class LogWindowController: NSWindowController {
    private let model = LogViewModel()
    private var observer: NSObjectProtocol?

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 460),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = L10n.tr("log_window_title")
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.minSize = NSSize(width: 540, height: 360)

        super.init(window: window)

        window.contentView = NSHostingView(rootView: LogWindowView(
            model: model,
            onCopy: { text in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            },
            onClear: { DiagnosticLog.shared.clear() },
            onClose: { [weak self] in self?.window?.performClose(nil) }
        ))

        observer = NotificationCenter.default.addObserver(
            forName: DiagnosticLog.changed,
            object: DiagnosticLog.shared,
            queue: nil
        ) { [weak self] _ in
            DispatchQueue.main.async {
                if self?.window?.isVisible == true {
                    self?.model.events = DiagnosticLog.shared.snapshot()
                }
            }
        }
    }

    required init?(coder: NSCoder) { nil }
    deinit { observer.map(NotificationCenter.default.removeObserver) }

    override func showWindow(_ sender: Any?) {
        model.events = DiagnosticLog.shared.snapshot()
        super.showWindow(sender)
        window?.center()
        window?.makeKeyAndOrderFront(sender)
        window?.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
    }
}
