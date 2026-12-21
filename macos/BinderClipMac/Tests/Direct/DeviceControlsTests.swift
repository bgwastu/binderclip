import XCTest
import CoreGraphics
@testable import BinderClip

final class DeviceControlsTests: XCTestCase {
    func testSessionRequiresLoggedInConsole() {
        var info = [kCGSessionOnConsoleKey: true, kCGSessionLoginDoneKey: true]
        XCTAssertEqual(MacLock.session(nil), .unknown)
        XCTAssertEqual(MacLock.session(info), .unlocked)
        info["CGSSessionScreenIsLocked"] = true
        XCTAssertEqual(MacLock.session(info), .locked)
        info[kCGSessionOnConsoleKey] = false
        XCTAssertEqual(MacLock.session(info), .unknown)
    }

    func testMissingLockFunctionNeverOffersLock() {
        let controller = MacLock(screen: { .unlocked }, lock: nil)
        let id = String(repeating: "a", count: 32)
        var replies = [String]()
        for request in [false, true] {
            controller.handle(id: id, request: request) { replies.append($0) }
        }
        XCTAssertEqual(replies, [id + ",unknown", id + ",unknown"])
    }

    func testOnlyExplicitUnlockedRequestInvokesLock() {
        var state = MacLock.State.unlocked
        var calls = 0
        let controller = MacLock(screen: { state }, lock: {
            calls += 1
            state = .locked
        })
        let id = String(repeating: "b", count: 32)
        var replies = [String]()
        controller.handle(id: "invalid", request: true) { _ in XCTFail("Malformed request") }
        controller.handle(id: id, request: false) { replies.append($0) }
        XCTAssertEqual(calls, 0)
        controller.handle(id: id, request: true) { replies.append($0) }
        controller.handle(id: id, request: true) { replies.append($0) }
        state = .unlocked
        controller.handle(id: id, request: true) { replies.append($0) }
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(replies, ["unlocked", "locked", "locked", "failed"].map { id + "," + $0 })
    }

    func testStopDuringPreparationAndLateReplies() {
        var ring = RingSession()
        XCTAssertTrue(DeviceRequest.valid(ring.id))
        XCTAssertFalse(DeviceRequest.valid(String(repeating: "G", count: 32)))
        XCTAssertEqual(ring.press(), "ring_start")
        ring.receive("wrong,ringing")
        XCTAssertEqual(ring.phase, .starting)
        XCTAssertEqual(ring.press(), "ring_stop")
        ring.receive(ring.id + ",ringing")
        XCTAssertEqual(ring.phase, .stopping)
        ring.timeout()
        XCTAssertEqual(ring.phase, .uncertain)
        XCTAssertEqual(ring.press(), "ring_stop")
        ring.receive(ring.id + ",stopped")
        XCTAssertEqual(ring.phase, .finished)
        XCTAssertNil(ring.press())
    }

    func testPhoneAcknowledgementAndLocalStop() {
        var ring = RingSession()
        XCTAssertEqual(ring.press(), "ring_start")
        ring.receive(ring.id + ",ringing")
        XCTAssertEqual(ring.phase, .ringing)
        ring.receive(ring.id + ",stopped")
        ring.receive(ring.id + ",ringing")
        XCTAssertEqual(ring.phase, .finished)
    }

    func testBluetoothControls() throws {
        for type in ["ring_start", "ring_stop", "lock_state", "lock_changed"] {
            let fields = try XCTUnwrap(WebSocketServer.btFields(from: ["type": type, "value": "test"]))
            XCTAssertEqual(fields.map(\.0), ["type", "value"])
            XCTAssertEqual(try BtCbor.encode(fields), try BtCbor.encode([("type", .text(type)), ("value", .text("test"))]))
        }
    }
}
