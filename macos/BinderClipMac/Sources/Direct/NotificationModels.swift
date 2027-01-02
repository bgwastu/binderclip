import AppKit
import Foundation

enum NotificationLimits {
    static let capability = "notifications"
    static let maxSnapshotItems = 50
    static let maxKeyLength = 512
    static let maxPackageLength = 256
    static let maxAppNameLength = 128
    static let maxTitleLength = 256
    static let maxTextLength = 2_000
    static let maxSubTextLength = 128
    static let maxMessages = 6
    static let maxMessageTextLength = 500
    static let maxSenderLength = 128
    static let maxActions = 4
    static let maxActionTitleLength = 64
    static let maxReplyPlaceholderLength = 128
    static let maxChoices = 4
    static let maxChoiceLength = 64
    static let maxReplyUtf8Bytes = 4_096
    static let maxIconBytes = 49_152
    static let maxIconRequestHashes = 16
    static let maxDismissAllKeys = 100
    static let maxCachedIcons = 128

    static func isValidHex(_ value: String, length: Int) -> Bool {
        value.utf8.count == length && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func isValidIconHash(_ value: String) -> Bool { isValidHex(value, length: 16) }
    static func isValidRequestID(_ value: String) -> Bool { isValidHex(value, length: 32) }
    static func isValidActionID(_ value: String) -> Bool { isValidHex(value, length: 32) }

    static func isValidPackageName(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= maxPackageLength else { return false }
        return value.range(of: "^[A-Za-z][A-Za-z0-9_]*(\\.[A-Za-z0-9_]+)+$", options: .regularExpression) != nil
    }

    static func newRequestID() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    static func clipped(_ value: String?, max: Int) -> String {
        guard let value, !value.isEmpty else { return "" }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count <= max ? trimmed : String(trimmed.prefix(max))
    }
}

struct SyncedNotificationMessage: Equatable, Identifiable, Sendable {
    var id: String { "\(time)-\(sender)-\(text.prefix(16))" }
    let sender: String
    let text: String
    let time: Int64

    static func parse(_ json: [String: Any]) -> SyncedNotificationMessage? {
        let text = NotificationLimits.clipped(json["text"] as? String, max: NotificationLimits.maxMessageTextLength)
        guard !text.isEmpty else { return nil }
        let sender = NotificationLimits.clipped(json["sender"] as? String, max: NotificationLimits.maxSenderLength)
        let time = max(0, (json["time"] as? NSNumber)?.int64Value ?? 0)
        return SyncedNotificationMessage(sender: sender, text: text, time: time)
    }
}

struct SyncedNotificationAction: Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let isReply: Bool
    let replyPlaceholder: String
    let choices: [String]
    let allowFreeForm: Bool

    static func parse(_ json: [String: Any]) -> SyncedNotificationAction? {
        guard let id = json["id"] as? String, NotificationLimits.isValidActionID(id) else { return nil }
        let title = NotificationLimits.clipped(json["title"] as? String, max: NotificationLimits.maxActionTitleLength)
        guard !title.isEmpty else { return nil }
        let isReply = json["isReply"] as? Bool ?? false
        let placeholder = NotificationLimits.clipped(json["replyPlaceholder"] as? String, max: NotificationLimits.maxReplyPlaceholderLength)
        let allowFreeForm = json["allowFreeForm"] as? Bool ?? true
        let rawChoices = (json["choices"] as? [String]) ?? []
        let choices = rawChoices.prefix(NotificationLimits.maxChoices)
            .map { NotificationLimits.clipped($0, max: NotificationLimits.maxChoiceLength) }
            .filter { !$0.isEmpty }
        return SyncedNotificationAction(
            id: id,
            title: title,
            isReply: isReply,
            replyPlaceholder: placeholder,
            choices: choices,
            allowFreeForm: allowFreeForm
        )
    }
}

struct SyncedNotification: Equatable, Identifiable, Sendable {
    var id: String { key }
    let key: String
    let groupKey: String
    let packageName: String
    let appName: String
    let iconHash: String
    let postTime: Int64
    let title: String
    let text: String
    let subText: String
    let bigText: String
    let messages: [SyncedNotificationMessage]
    let category: String
    let isConversation: Bool
    let canDismiss: Bool
    let hasOpenAction: Bool
    let actions: [SyncedNotificationAction]

    var displayBody: String {
        if !bigText.isEmpty { return bigText }
        if !text.isEmpty { return text }
        return messages.last?.text ?? ""
    }

    static func parse(_ json: [String: Any]) -> SyncedNotification? {
        guard let key = json["key"] as? String,
              !key.isEmpty, key.utf8.count <= NotificationLimits.maxKeyLength,
              let packageName = json["packageName"] as? String,
              !packageName.isEmpty, packageName.utf8.count <= NotificationLimits.maxPackageLength else {
            return nil
        }
        let groupKey = NotificationLimits.clipped(json["groupKey"] as? String, max: NotificationLimits.maxKeyLength)
        let appName = NotificationLimits.clipped(json["appName"] as? String, max: NotificationLimits.maxAppNameLength)
        let rawIconHash = (json["iconHash"] as? String) ?? ""
        let iconHash = NotificationLimits.isValidIconHash(rawIconHash) ? rawIconHash : ""
        let postTime = max(0, (json["postTime"] as? NSNumber)?.int64Value ?? 0)
        let title = NotificationLimits.clipped(json["title"] as? String, max: NotificationLimits.maxTitleLength)
        let text = NotificationLimits.clipped(json["text"] as? String, max: NotificationLimits.maxTextLength)
        let subText = NotificationLimits.clipped(json["subText"] as? String, max: NotificationLimits.maxSubTextLength)
        let bigText = NotificationLimits.clipped(json["bigText"] as? String, max: NotificationLimits.maxTextLength)
        let messages = ((json["messages"] as? [[String: Any]]) ?? [])
            .suffix(NotificationLimits.maxMessages)
            .compactMap(SyncedNotificationMessage.parse)
        let category = NotificationLimits.clipped(json["category"] as? String, max: 32)
        let isConversation = json["isConversation"] as? Bool ?? false
        let canDismiss = json["canDismiss"] as? Bool ?? true
        let hasOpenAction = json["hasOpenAction"] as? Bool ?? false
        let actions = ((json["actions"] as? [[String: Any]]) ?? [])
            .prefix(NotificationLimits.maxActions)
            .compactMap(SyncedNotificationAction.parse)

        guard !title.isEmpty || !text.isEmpty || !bigText.isEmpty || !messages.isEmpty else {
            return nil
        }
        return SyncedNotification(
            key: key,
            groupKey: groupKey,
            packageName: packageName,
            appName: appName.isEmpty ? packageName : appName,
            iconHash: iconHash,
            postTime: postTime,
            title: title,
            text: text,
            subText: subText,
            bigText: bigText,
            messages: messages,
            category: category,
            isConversation: isConversation,
            canDismiss: canDismiss,
            hasOpenAction: hasOpenAction,
            actions: actions
        )
    }
}

enum NotificationActionKind: Equatable {
    case open
    case action(actionId: String)
    case reply(actionId: String)
    case dismiss
    case dismissAll
}

struct PendingNotificationRequest: Equatable {
    let requestId: String
    let key: String?
    let packageName: String?
    let appName: String?
    let kind: NotificationActionKind
    let hasOpenAction: Bool
}

enum NotificationTransportState: Equatable {
    case disconnected
    case bluetoothUnsupported
    case connected(phoneSupports: Bool, enabled: Bool, permissionGranted: Bool)
}

/// Bounded in-memory LRU cache for notification app icon PNG bytes.
final class NotificationIconCache {
    private let capacity: Int
    private var order: [String] = []
    private var storage: [String: Data] = [:]
    private var images: [String: NSImage] = [:]
    private var inFlight = Set<String>()

    init(capacity: Int = NotificationLimits.maxCachedIcons) {
        self.capacity = max(1, capacity)
    }

    func pngData(for hash: String) -> Data? { storage[hash] }

    func image(for hash: String) -> NSImage? {
        guard NotificationLimits.isValidIconHash(hash) else { return nil }
        if let existing = images[hash] {
            touch(hash)
            return existing
        }
        guard let data = storage[hash], let img = NSImage(data: data) else { return nil }
        images[hash] = img
        touch(hash)
        return img
    }

    func store(hash: String, data: Data) -> Bool {
        inFlight.remove(hash)
        guard NotificationLimits.isValidIconHash(hash),
              !data.isEmpty, data.count <= NotificationLimits.maxIconBytes else {
            return false
        }
        storage[hash] = data
        images[hash] = NSImage(data: data)
        touch(hash)
        while order.count > capacity {
            let evicted = order.removeFirst()
            storage.removeValue(forKey: evicted)
            images.removeValue(forKey: evicted)
        }
        return true
    }

    func missingHashes(from hashes: [String]) -> [String] {
        var needed: [String] = []
        for hash in hashes where NotificationLimits.isValidIconHash(hash) {
            if storage[hash] == nil && !inFlight.contains(hash) && !needed.contains(hash) {
                needed.append(hash)
                if needed.count >= NotificationLimits.maxIconRequestHashes { break }
            }
        }
        inFlight.formUnion(needed)
        return needed
    }

    func clearInFlight() {
        inFlight.removeAll()
    }

    func clear() {
        order.removeAll()
        storage.removeAll()
        images.removeAll()
        inFlight.removeAll()
    }

    private func touch(_ hash: String) {
        if let index = order.firstIndex(of: hash) {
            order.remove(at: index)
        }
        order.append(hash)
    }
}

/// Main-queue store for mirrored Android notifications. Strictly in-memory; never persisted to disk.
final class NotificationStore: ObservableObject {
    @Published private(set) var items: [SyncedNotification] = []
    @Published private(set) var transportState: NotificationTransportState = .disconnected
    @Published private(set) var iconRevision: Int = 0
    @Published private(set) var pendingKeys: Set<String> = []
    @Published var focusedKey: String?

    let icons = NotificationIconCache()
    private var pendingRequests: [String: PendingNotificationRequest] = [:]
    private var seenSignatures: [String: Int64] = [:]

    var onRequestIcons: (([String]) -> Void)?
    var onActionResult: ((PendingNotificationRequest, String) -> Void)?
    var onNotificationPosted: ((SyncedNotification) -> Void)?

    var totalCount: Int {
        if case .connected(_, true, true) = transportState { return items.count }
        return 0
    }

    var unseenCount: Int {
        guard case .connected(_, true, true) = transportState else { return 0 }
        return items.reduce(0) { count, item in
            let seenTime = seenSignatures[item.key]
            return count + ((seenTime == nil || item.postTime > seenTime!) ? 1 : 0)
        }
    }

    func markAllSeen() {
        var changed = false
        for item in items {
            if seenSignatures[item.key] != item.postTime {
                seenSignatures[item.key] = item.postTime
                changed = true
            }
        }
        if changed { objectWillChange.send() }
    }

    func updateTransport(_ state: NotificationTransportState) {
        let changed = transportState != state
        transportState = state
        switch state {
        case .disconnected, .bluetoothUnsupported:
            if !items.isEmpty || !pendingRequests.isEmpty || !seenSignatures.isEmpty {
                items = []
                pendingRequests.removeAll()
                pendingKeys.removeAll()
                seenSignatures.removeAll()
                focusedKey = nil
                icons.clearInFlight()
            }
        case .connected(let supports, let enabled, let granted):
            if !supports || !enabled || !granted {
                items = []
                pendingRequests.removeAll()
                pendingKeys.removeAll()
                seenSignatures.removeAll()
            }
        }
        if changed { iconRevision &+= 1 }
    }

    func clearAll(dropIcons: Bool = false) {
        items = []
        pendingRequests.removeAll()
        pendingKeys.removeAll()
        seenSignatures.removeAll()
        focusedKey = nil
        if dropIcons { icons.clear() } else { icons.clearInFlight() }
    }

    func receive(type: String, payload: [String: Any]) {
        switch type {
        case "notif_state":
            let enabled = payload["enabled"] as? Bool ?? false
            let granted = payload["permissionGranted"] as? Bool ?? false
            updateTransport(.connected(phoneSupports: true, enabled: enabled, permissionGranted: granted))

        case "notif_snapshot":
            let rawItems = (payload["items"] as? [[String: Any]]) ?? []
            let parsed = rawItems.prefix(NotificationLimits.maxSnapshotItems)
                .compactMap(SyncedNotification.parse)
                .sorted { $0.postTime > $1.postTime }
            items = deduplicated(parsed)
            pruneSeen()
            if case .connected = transportState {
                // Keep explicit state when already known.
            } else {
                transportState = .connected(phoneSupports: true, enabled: true, permissionGranted: true)
            }
            requestMissingIcons(for: items)

        case "notif_upsert":
            guard let raw = payload["item"] as? [String: Any],
                  let item = SyncedNotification.parse(raw) else { return }
            let isNew = !items.contains(where: { $0.key == item.key })
            var next = items.filter { $0.key != item.key }
            next.append(item)
            next.sort { $0.postTime > $1.postTime }
            items = Array(next.prefix(NotificationLimits.maxSnapshotItems))
            requestMissingIcons(for: [item])
            if isNew { onNotificationPosted?(item) }

        case "notif_removed":
            guard let key = payload["key"] as? String, !key.isEmpty else { return }
            items.removeAll { $0.key == key }
            pendingKeys.remove(key)
            seenSignatures.removeValue(forKey: key)
            if focusedKey == key { focusedKey = nil }

        case "notif_clear":
            clearAll(dropIcons: false)

        case "notif_icon":
            guard let hash = payload["hash"] as? String,
                  let encoded = payload["png"] as? String,
                  let data = Data(base64Encoded: encoded),
                  icons.store(hash: hash, data: data) else { return }
            iconRevision &+= 1

        case "notif_result":
            guard let requestId = payload["requestId"] as? String,
                  let status = payload["status"] as? String,
                  let pending = pendingRequests.removeValue(forKey: requestId) else { return }
            if let key = pending.key {
                pendingKeys.remove(key)
                if status == "ok", pending.kind == .dismiss {
                    items.removeAll { $0.key == key }
                    seenSignatures.removeValue(forKey: key)
                }
            } else if status == "ok", pending.kind == .dismissAll {
                items.removeAll { $0.canDismiss }
                pendingKeys.removeAll()
                pruneSeen()
            }
            onActionResult?(pending, status)

        default:
            break
        }
    }

    func trackPending(_ request: PendingNotificationRequest) {
        pendingRequests[request.requestId] = request
        if let key = request.key { pendingKeys.insert(key) }
    }

    func expirePending(requestId: String) -> PendingNotificationRequest? {
        guard let pending = pendingRequests.removeValue(forKey: requestId) else { return nil }
        if let key = pending.key { pendingKeys.remove(key) }
        return pending
    }

    private func deduplicated(_ list: [SyncedNotification]) -> [SyncedNotification] {
        var seen = Set<String>()
        return list.filter { seen.insert($0.key).inserted }
    }

    private func pruneSeen() {
        let activeKeys = Set(items.map(\.key))
        seenSignatures = seenSignatures.filter { activeKeys.contains($0.key) }
    }

    private func requestMissingIcons(for list: [SyncedNotification]) {
        let missing = icons.missingHashes(from: list.map(\.iconHash))
        if !missing.isEmpty { onRequestIcons?(missing) }
    }
}
