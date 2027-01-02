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
            Divider().opacity(0.5)
            content
        }
        .frame(width: 380)
        .frame(minHeight: 190, maxHeight: 580)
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
            Image(systemName: "bell.badge")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(phoneName)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
            if store.unreadCount > 0 {
                Text("\(store.unreadCount)")
                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.accentColor))
            }
            Spacer(minLength: 4)
            Button(action: callbacks.onToggleBanners) {
                Image(systemName: bannersEnabled ? "bell.fill" : "bell.slash")
                    .font(.system(size: 12))
                    .foregroundStyle(bannersEnabled ? Color.accentColor : Color.secondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.borderless)
            .help(L10n.tr(bannersEnabled ? "notif_banners_on_help" : "notif_banners_off_help"))
            .accessibilityLabel(L10n.tr(bannersEnabled ? "notif_banners_on_help" : "notif_banners_off_help"))

            if store.items.contains(where: \.canDismiss) {
                Button(L10n.tr("notif_clear_all"), action: callbacks.onDismissAll)
                    .buttonStyle(.borderless)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            Button(action: callbacks.onClose) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(.tertiary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.borderless)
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
            centeredNotice(icon: "bolt.horizontal.circle", text: L10n.tr("notif_bluetooth_unsupported"))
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
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 26))
                .foregroundStyle(.secondary)
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 42)
        .frame(maxWidth: .infinity, minHeight: 160)
    }

    private func card(for item: SyncedNotification) -> some View {
        let isPending = store.pendingKeys.contains(item.key)
        let isExpanded = expandedKeys.contains(item.key)
        let isReplying = replyingKey == item.key
        let activeReplyAction = item.actions.first(where: { $0.id == replyingActionID && $0.isReply })

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                appIcon(for: item)
                Text(item.appName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if !item.subText.isEmpty {
                    Text("• \(item.subText)")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(relativeTime(ms: item.postTime))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.tertiary)
                if item.canDismiss {
                    Button {
                        callbacks.onDismiss(item)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                            .background(Circle().fill(Color.primary.opacity(0.06)))
                    }
                    .buttonStyle(.plain)
                    .disabled(isPending)
                    .accessibilityLabel(L10n.tr("notif_dismiss"))
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                if !item.title.isEmpty {
                    Text(item.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(isExpanded ? 4 : 2)
                }
                if item.isConversation && isExpanded && !item.messages.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(item.messages) { msg in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                if !msg.sender.isEmpty {
                                    Text(msg.sender)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                }
                                Text(msg.text)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(.top, 2)
                } else {
                    Text(item.displayBody)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(isExpanded ? 12 : 3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                callbacks.onOpen(item)
            }
            .help(L10n.tr("notif_open_on_phone"))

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
                        HStack(spacing: 4) {
                            if action.isReply {
                                Image(systemName: "arrowshape.turn.up.left.fill")
                                    .font(.system(size: 10))
                            }
                            Text(action.title)
                                .lineLimit(1)
                        }
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            Capsule().fill(
                                (isReplying && replyingActionID == action.id)
                                    ? Color.accentColor.opacity(0.2)
                                    : Color.primary.opacity(0.08)
                            )
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(isPending)
                }

                Spacer(minLength: 4)

                if isPending {
                    ProgressView()
                        .controlSize(.small)
                } else if item.messages.count > 1 || item.displayBody.count > 140 {
                    Button {
                        if isExpanded { expandedKeys.remove(item.key) }
                        else { expandedKeys.insert(item.key) }
                    } label: {
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.tr(isExpanded ? "notif_collapse" : "notif_expand"))
                }
            }

            if isReplying, let replyAction = activeReplyAction {
                replyComposer(for: item, action: replyAction, disabled: isPending)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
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
        return VStack(alignment: .leading, spacing: 6) {
            if !action.choices.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(action.choices, id: \.self) { choice in
                            Button(choice) {
                                submitReply(item: item, action: action, text: choice)
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.accentColor.opacity(0.14)))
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
                    .font(.system(size: 12))
                    .focused($replyFieldFocused)
                    .onSubmit {
                        let text = (replyDrafts[item.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !text.isEmpty else { return }
                        submitReply(item: item, action: action, text: text)
                    }

                    Button {
                        let text = (replyDrafts[item.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !text.isEmpty else { return }
                        submitReply(item: item, action: action, text: text)
                    } label: {
                        Image(systemName: "paperplane.fill")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(disabled || (replyDrafts[item.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
                .frame(width: 20, height: 20)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.accentColor.opacity(0.18))
                Text(String(item.appName.prefix(1)).uppercased())
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.accentColor)
            }
            .frame(width: 20, height: 20)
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
