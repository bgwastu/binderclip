import AppKit
import SwiftUI

struct NotificationShadeCallbacks {
    var onClose: () -> Void
    var onOpen: (SyncedNotification) -> Void
    var onAction: (SyncedNotification, SyncedNotificationAction) -> Void
    var onReply: (SyncedNotification, SyncedNotificationAction, String) -> Void
    var onDismiss: (SyncedNotification) -> Void
    var onDismissAll: () -> Void
    var onToggleBanners: () -> Void
    var onFocusInput: () -> Void
}

/// Native macOS notification panel built with standard GroupBox and AppKit button/input styles.
struct NotificationShadeView: View {
    @ObservedObject var store: NotificationStore
    let phoneName: String
    let bannersEnabled: Bool
    let callbacks: NotificationShadeCallbacks

    @State private var expandedKeys: Set<String> = []
    @State private var replyingKey: String?
    @State private var replyingActionID: String?
    @State private var replyDrafts: [String: String] = [:]
    @FocusState private var replyFieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .frame(width: 344)
        .frame(minHeight: 168, maxHeight: 560)
        .onExitCommand {
            if replyingKey != nil {
                collapseReply()
            } else {
                callbacks.onClose()
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(phoneName)
                .font(.headline)
                .lineLimit(1)
            if store.totalCount > 0 {
                Text("\(store.totalCount)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Button(action: callbacks.onToggleBanners) {
                Image(systemName: bannersEnabled ? "bell" : "bell.slash")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .help(L10n.tr(bannersEnabled ? "notif_banners_on_help" : "notif_banners_off_help"))
            .accessibilityLabel(L10n.tr(bannersEnabled ? "notif_banners_on_help" : "notif_banners_off_help"))

            if store.items.contains(where: \.canDismiss) {
                Button(L10n.tr("notif_clear_all"), action: callbacks.onDismissAll)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }

            Button(action: callbacks.onClose) {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .accessibilityLabel(L10n.tr("log_close"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var content: some View {
        switch store.transportState {
        case .disconnected:
            centeredNotice(icon: "iphone.slash", text: L10n.tr("status_waiting_for_device"))
        case .bluetoothUnsupported:
            centeredNotice(icon: "bolt.horizontal", text: L10n.tr("notif_bluetooth_unsupported"))
        case .connected(let supports, let enabled, let granted):
            if !supports {
                centeredNotice(icon: "arrow.triangle.2.circlepath", text: L10n.tr("notif_phone_update_required"))
            } else if !enabled || !granted {
                centeredNotice(icon: "bell.slash", text: L10n.tr("notif_enable_on_phone", phoneName))
            } else if store.items.isEmpty {
                centeredNotice(icon: "bell", text: L10n.tr("notif_empty"))
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(store.items) { item in
                                card(for: item)
                                    .id(item.key)
                            }
                        }
                        .padding(10)
                    }
                    .onChange(of: store.focusedKey) { target in
                        if let target {
                            withAnimation(.easeOut(duration: 0.2)) {
                                proxy.scrollTo(target, anchor: .top)
                            }
                        }
                    }
                }
            }
        }
    }

    private func centeredNotice(icon: String, text: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(.tertiary)
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 36)
        .frame(maxWidth: .infinity, minHeight: 148)
    }

    private func card(for item: SyncedNotification) -> some View {
        let isPending = store.pendingKeys.contains(item.key)
        let isExpanded = expandedKeys.contains(item.key)
        let isReplying = replyingKey == item.key
        let activeReplyAction = item.actions.first(where: { $0.id == replyingActionID && $0.isReply })

        return GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 10) {
                    appIcon(for: item)
                        .padding(.top, 1)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(item.title.isEmpty ? item.appName : item.title)
                                .font(.callout.weight(.semibold))
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(relativeTime(ms: item.postTime))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.tertiary)
                            if item.canDismiss {
                                Button {
                                    callbacks.onDismiss(item)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.borderless)
                                .controlSize(.mini)
                                .disabled(isPending)
                                .accessibilityLabel(L10n.tr("notif_dismiss"))
                            }
                        }

                        if !item.subText.isEmpty || !item.title.isEmpty {
                            Text(item.subText.isEmpty ? item.appName : "\(item.appName) · \(item.subText)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        if item.isConversation && isExpanded && !item.messages.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(item.messages) { msg in
                                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                                        if !msg.sender.isEmpty {
                                            Text(msg.sender)
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.secondary)
                                        }
                                        Text(msg.text)
                                            .font(.callout)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                            .padding(.top, 2)
                        } else {
                            Text(item.displayBody)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(isExpanded ? 12 : 2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        callbacks.onOpen(item)
                    }
                    .help(L10n.tr("notif_open_on_phone"))
                }

                if !item.actions.isEmpty || isPending || item.messages.count > 1 || item.displayBody.count > 120 {
                    HStack(spacing: 6) {
                        ForEach(item.actions) { action in
                            Button {
                                if action.isReply {
                                    if isReplying && replyingActionID == action.id {
                                        collapseReply()
                                    } else {
                                        replyingKey = item.key
                                        replyingActionID = action.id
                                        callbacks.onFocusInput()
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                                            replyFieldFocused = true
                                        }
                                    }
                                } else {
                                    callbacks.onAction(item, action)
                                }
                            } label: {
                                if action.isReply {
                                    Label(action.title, systemImage: "arrowshape.turn.up.left")
                                } else {
                                    Text(action.title)
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .lineLimit(1)
                            .disabled(isPending)
                        }

                        Spacer(minLength: 4)

                        if isPending {
                            ProgressView().controlSize(.small)
                        } else if item.messages.count > 1 || item.displayBody.count > 120 {
                            Button {
                                if isExpanded { expandedKeys.remove(item.key) }
                                else { expandedKeys.insert(item.key) }
                            } label: {
                                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            }
                            .buttonStyle(.borderless)
                            .controlSize(.small)
                            .accessibilityLabel(L10n.tr(isExpanded ? "notif_collapse" : "notif_expand"))
                        }
                    }
                    .padding(.leading, 38)
                }

                if isReplying, let replyAction = activeReplyAction {
                    replyComposer(for: item, action: replyAction, disabled: isPending)
                        .padding(.leading, 38)
                }
            }
            .padding(4)
        }
    }

    private func replyComposer(
        for item: SyncedNotification,
        action: SyncedNotificationAction,
        disabled: Bool
    ) -> some View {
        let draftBinding = Binding<String>(
            get: { replyDrafts[item.key] ?? "" },
            set: { replyDrafts[item.key] = $0 }
        )
        let trimmed = (replyDrafts[item.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: 6) {
            if !action.choices.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(action.choices, id: \.self) { choice in
                            Button(choice) {
                                submitReply(item: item, action: action, text: choice)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(disabled)
                        }
                    }
                }
            }
            if action.allowFreeForm {
                HStack(spacing: 6) {
                    TextField(
                        action.replyPlaceholder.isEmpty ? L10n.tr("notif_reply_placeholder") : action.replyPlaceholder,
                        text: draftBinding
                    )
                    .textFieldStyle(.roundedBorder)
                    .focused($replyFieldFocused)
                    .onSubmit {
                        guard !trimmed.isEmpty else { return }
                        submitReply(item: item, action: action, text: trimmed)
                    }

                    Button {
                        guard !trimmed.isEmpty else { return }
                        submitReply(item: item, action: action, text: trimmed)
                    } label: {
                        Image(systemName: "arrow.up")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(disabled || trimmed.isEmpty)
                    .accessibilityLabel(L10n.tr("notif_send_reply"))
                }
            }
        }
        .padding(.top, 2)
    }

    private func submitReply(item: SyncedNotification, action: SyncedNotificationAction, text: String) {
        callbacks.onReply(item, action, text)
        replyDrafts.removeValue(forKey: item.key)
        collapseReply()
    }

    private func collapseReply() {
        replyingKey = nil
        replyingActionID = nil
        replyFieldFocused = false
    }

    @ViewBuilder
    private func appIcon(for item: SyncedNotification) -> some View {
        let _ = store.iconRevision
        if let image = store.icons.image(for: item.iconHash) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 28, height: 28)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        } else {
            Image(systemName: "app.fill")
                .font(.title2)
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
        }
    }

    private func relativeTime(ms: Int64) -> String {
        guard ms > 0 else { return "" }
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}
