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
