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
                    .font(.headline)
                Spacer()
                Button(action: onRefresh) {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .accessibilityLabel(L10n.tr("tabs_refresh"))
                Button(action: onClose) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .accessibilityLabel(L10n.tr("log_close"))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            if case .loaded(let entries) = model.state, entries.count > 4 {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField(L10n.tr("tabs_search_placeholder"), text: $model.query)
                        .textFieldStyle(.roundedBorder)
                        .focused($searchFocused)
                }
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
                    .font(.callout)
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
                .font(.title2)
                .foregroundStyle(.tertiary)
            Text(text)
                .font(.callout)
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
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.title)
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(entry.host)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovered ? Color(nsColor: .selectedContentBackgroundColor).opacity(0.16) : Color.clear)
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

final class BrowserTabsPanelController {
    let model = BrowserTabsPanelModel()
    private let controller = FloatingPanelController<BrowserTabsShadeView>(
        title: L10n.tr("send_browser_tab"),
        width: 344,
        minHeight: 140,
        maxHeight: 480
    )

    var isVisible: Bool { controller.isVisible }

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
        controller.show(anchor: anchor, view: view, makeKeyOnOpen: true)
        onRefresh()
    }

    func refreshSize() { controller.refreshSize() }
    func hide() { controller.hide() }
}
