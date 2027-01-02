import XCTest
@testable import BinderClip

final class NotificationProtocolTests: XCTestCase {
    func testParsesValidNotificationAndClipsBounds() {
        let json: [String: Any] = [
            "key": "0|com.example.chat|1|null|10001",
            "groupKey": "g",
            "packageName": "com.example.chat",
            "appName": "Chat",
            "iconHash": "0123456789abcdef",
            "postTime": 1_700_000_000_000,
            "title": String(repeating: "A", count: 400),
            "text": "Hello",
            "messages": (0..<8).map { ["sender": "Alice", "text": "m\($0)", "time": $0] },
            "actions": [
                [
                    "id": String(repeating: "a", count: 32),
                    "title": "Reply",
                    "isReply": true,
                    "replyPlaceholder": "Write a reply",
                    "choices": ["OK", "On my way", "Call later", "Thanks", "Extra"],
                    "allowFreeForm": true,
                ],
                [
                    "id": "not-hex",
                    "title": "Bad",
                    "isReply": false,
                ],
            ],
            "isConversation": true,
            "canDismiss": true,
            "hasOpenAction": true,
        ]
        let parsed = SyncedNotification.parse(json)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.title.count, NotificationLimits.maxTitleLength)
        XCTAssertEqual(parsed?.messages.count, NotificationLimits.maxMessages)
        XCTAssertEqual(parsed?.messages.last?.text, "m7")
        XCTAssertEqual(parsed?.actions.count, 1)
        XCTAssertEqual(parsed?.actions.first?.choices.count, NotificationLimits.maxChoices)
    }

    func testValidatesPackageNamesForScrcpy() {
        XCTAssertTrue(NotificationLimits.isValidPackageName("com.whatsapp"))
        XCTAssertTrue(NotificationLimits.isValidPackageName("org.thoughtcrime.securesms"))
        XCTAssertFalse(NotificationLimits.isValidPackageName(""))
        XCTAssertFalse(NotificationLimits.isValidPackageName("--no-audio"))
        XCTAssertFalse(NotificationLimits.isValidPackageName("com.app;rm -rf /"))
        XCTAssertFalse(NotificationLimits.isValidPackageName("singlelabel"))
    }

    func testStoreSnapshotUpsertRemoveAndDismissResult() {
        let store = NotificationStore()
        var requestedHashes: [[String]] = []
        store.onRequestIcons = { requestedHashes.append($0) }
        store.receive(type: "notif_state", payload: ["enabled": true, "permissionGranted": true])
        store.receive(type: "notif_snapshot", payload: [
            "items": [
                [
                    "key": "k1",
                    "packageName": "com.example.one",
                    "appName": "One",
                    "iconHash": "aaaaaaaaaaaaaaaa",
                    "postTime": 100,
                    "title": "First",
                    "text": "Body 1",
                    "canDismiss": true,
                ],
                [
                    "key": "k2",
                    "packageName": "com.example.two",
                    "appName": "Two",
                    "iconHash": "bbbbbbbbbbbbbbbb",
                    "postTime": 200,
                    "title": "Second",
                    "text": "Body 2",
                    "canDismiss": true,
                ],
            ]
        ])
        XCTAssertEqual(store.items.map(\.key), ["k2", "k1"])
        XCTAssertEqual(store.totalCount, 2)
        XCTAssertEqual(store.unseenCount, 2)
        store.markAllSeen()
        XCTAssertEqual(store.unseenCount, 0)
        // Updating postTime marks that notification unseen again.
        store.receive(type: "notif_upsert", payload: [
            "item": [
                "key": "k2",
                "packageName": "com.example.two",
                "appName": "Two",
                "iconHash": "bbbbbbbbbbbbbbbb",
                "postTime": 300,
                "title": "Second",
                "text": "New message",
                "canDismiss": true,
            ]
        ])
        XCTAssertEqual(store.unseenCount, 1)
        XCTAssertEqual(requestedHashes, [["bbbbbbbbbbbbbbbb", "aaaaaaaaaaaaaaaa"]])

        let reqID = String(repeating: "f", count: 32)
        store.trackPending(PendingNotificationRequest(
            requestId: reqID, key: "k2", packageName: "com.example.two", appName: "Two", kind: .dismiss, hasOpenAction: false
        ))
        XCTAssertTrue(store.isPending(key: "k2"))
        store.receive(type: "notif_result", payload: ["requestId": reqID, "key": "k2", "status": "ok"])
        XCTAssertFalse(store.isPending(key: "k2"))
        XCTAssertEqual(store.items.map(\.key), ["k1"])
        XCTAssertEqual(store.unseenCount, 0)

        let expireID = String(repeating: "e", count: 32)
        store.trackPending(PendingNotificationRequest(
            requestId: expireID, key: "k1", packageName: "com.example.one", appName: "One", kind: .open, hasOpenAction: true
        ))
        XCTAssertTrue(store.isPending(key: "k1"))
        XCTAssertNotNil(store.expirePending(requestId: expireID))
        XCTAssertFalse(store.isPending(key: "k1"))

        store.clearAll(dropIcons: false)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(store.unseenCount, 0)

        store.updateTransport(.bluetoothUnsupported)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(store.unseenCount, 0)
    }

    func testIconCacheEvictsOldest() {
        let cache = NotificationIconCache(capacity: 2)
        let data = Data([0x89, 0x50, 0x4E, 0x47])
        XCTAssertTrue(cache.store(hash: "0000000000000001", data: data))
        XCTAssertTrue(cache.store(hash: "0000000000000002", data: data))
        XCTAssertTrue(cache.store(hash: "0000000000000003", data: data))
        XCTAssertNil(cache.pngData(for: "0000000000000001"))
        XCTAssertNotNil(cache.pngData(for: "0000000000000002"))
        XCTAssertNotNil(cache.pngData(for: "0000000000000003"))
    }

    func testScrcpyArgumentsValidatePackageAndHost() {
        let withSerial = ScrcpyLauncher.buildArguments(
            serial: "100.96.0.10:5555",
            fallbackHost: "192.168.1.5",
            appName: "WhatsApp",
            packageName: "com.whatsapp"
        )
        XCTAssertEqual(withSerial, ["--serial=100.96.0.10:5555", "--window-title=WhatsApp", "--no-terminal-title", "--start-app=com.whatsapp"])

        let withFallback = ScrcpyLauncher.buildArguments(
            serial: nil,
            fallbackHost: "100.96.0.10",
            appName: "Bad\nApp",
            packageName: "--evil"
        )
        XCTAssertEqual(withFallback, ["--tcpip=100.96.0.10:5555", "--window-title=BadApp", "--no-terminal-title"])
    }
}
