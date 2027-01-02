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

/// Native macOS Notification Center–inspired panel view.
struct NotificationShadeView: View {
    @ObservedObject var store: NotificationStore
    let phoneName: String
    let bannersEnabled: Bool
    let callbacks: NotificationShadeCallbacks

    @Environment(\.colorScheme) private var colorScheme
    @State private var expandedKeys: Set<String> = []
    @State private var hoveredKey: String?
    @State private var replyingKey: String?
    @State private var replyingActionID: String?
    @State private var replyDrafts: [String: String] = [:]
    @FocusState private var replyFieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
                .opacity(colorScheme == .dark ? 0.35 : 0.6)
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
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)

            if store.totalCount > 0 {
                Text("\(store.totalCount)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(
                        Capsule()
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08))
                    )
            }

            Spacer(minLength: 4)

            Button(action: callbacks.onToggleBanners) {
                Image(systemName: bannersEnabled ? "bell" : "bell.slash")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(bannersEnabled ? Color.primary : Color.secondary)
                    .frame(width: 24, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help(L10n.tr(bannersEnabled ? "notif_banners_on_help" : "notif_banners_off_help"))
            .accessibilityLabel(L10n.tr(bannersEnabled ? "notif_banners_on_help" : "notif_banners_off_help"))

            if store.items.contains(where: \.canDismiss) {
                Button(L10n.tr("notif_clear_all"), action: callbacks.onDismissAll)
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.05))
                    )
            }

            Button(action: callbacks.onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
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
                .font(.system(size: 22, weight: .regular))
                .foregroundStyle(.tertiary)
            Text(text)
                .font(.system(size: 12.5))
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
        let isHovered = hoveredKey == item.key
        let isReplying = replyingKey == item.key
        let activeReplyAction = item.actions.first(where: { $0.id == replyingActionID && $0.isReply })

        let cardFill = colorScheme == .dark
            ? Color.white.opacity(isHovered ? 0.11 : 0.08)
            : Color.white.opacity(isHovered ? 0.88 : 0.72)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                appIcon(for: item)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(item.title.isEmpty ? item.appName : item.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(relativeTime(ms: item.postTime))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.tertiary)
                        if item.canDismiss {
                            Button {
                                callbacks.onDismiss(item)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 17, height: 17)
                                    .background(
                                        Circle()
                                            .fill(Color.primary.opacity(isHovered ? 0.11 : 0.05))
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(isPending)
                            .accessibilityLabel(L10n.tr("notif_dismiss"))
                        }
                    }

                    if !item.subText.isEmpty || !item.title.isEmpty {
                        Text(item.subText.isEmpty ? item.appName : "\(item.appName) · \(item.subText)")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    if item.isConversation && isExpanded && !item.messages.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(item.messages) { msg in
                                HStack(alignment: .firstTextBaseline, spacing: 5) {
                                    if !msg.sender.isEmpty {
                                        Text(msg.sender)
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .foregroundStyle(.primary.opacity(0.82))
                                    }
                                    Text(msg.text)
                                        .font(.system(size: 12))
                                        .foregroundStyle(.primary.opacity(0.9))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .padding(.top, 3)
                    } else {
                        Text(item.displayBody)
                            .font(.system(size: 12))
                            .foregroundStyle(.primary.opacity(0.85))
                            .lineLimit(isExpanded ? 12 : 2)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 1)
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
                        let selected = isReplying && replyingActionID == action.id
                        Button {
                            if action.isReply {
                                if selected {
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
                                    Image(systemName: "arrowshape.turn.up.left")
                                        .font(.system(size: 9.5, weight: .semibold))
                                }
                                Text(action.title)
                                    .lineLimit(1)
                            }
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color.primary.opacity(selected
                                        ? (colorScheme == .dark ? 0.22 : 0.14)
                                        : (colorScheme == .dark ? 0.11 : 0.06)))
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isPending)
                    }

                    Spacer(minLength: 4)

                    if isPending {
                        ProgressView()
                            .controlSize(.small)
                    } else if item.messages.count > 1 || item.displayBody.count > 120 {
                        Button {
                            if isExpanded { expandedKeys.remove(item.key) }
                            else { expandedKeys.insert(item.key) }
                        } label: {
                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 22, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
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
        .padding(.horizontal, 11)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(colorScheme == .dark ? 0.45 : 0.35), lineWidth: 0.5)
        )
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.18 : 0.05), radius: 2, x: 0, y: 1)
        .onHover { hovering in
            hoveredKey = hovering ? item.key : (hoveredKey == item.key ? nil : hoveredKey)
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
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.05))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 0.5)
                            )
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
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color(nsColor: .textBackgroundColor).opacity(colorScheme == .dark ? 0.65 : 0.9))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color(nsColor: .separatorColor).opacity(replyFieldFocused ? 0.95 : 0.55), lineWidth: replyFieldFocused ? 1 : 0.5)
                    )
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
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(trimmed.isEmpty ? Color.secondary : Color(nsColor: .windowBackgroundColor))
                            .frame(width: 24, height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(trimmed.isEmpty ? Color.primary.opacity(0.08) : Color.primary)
                            )
                    }
                    .buttonStyle(.plain)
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
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.08))
                Text(String(item.appName.prefix(1)).uppercased())
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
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
