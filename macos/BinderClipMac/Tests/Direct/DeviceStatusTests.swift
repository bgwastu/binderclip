import XCTest
@testable import BinderClip

final class DeviceStatusTests: XCTestCase {
    func testWifiName() {
        XCTAssertEqual(DeviceStatus(wire: "wifi,42,0,0,Q2FmZSwg5a62")?.ssid, "Cafe, 家")
        XCTAssertNil(DeviceStatus(wire: "wifi,42,0,0,QQo="))
        XCTAssertNil(DeviceStatus(wire: "cell,42,0,0,QQ=="))
        XCTAssertNil(DeviceStatus(wire: "wifi,42,0,0")?.ssid)
        let name = String(repeating: "a", count: 32)
        XCTAssertEqual(DeviceStatus(wire: DeviceStatus.macWire(network: "wifi", ssid: name))?.ssid, name)
    }

    func testStatus() {
        XCTAssertEqual(DeviceStatus(wire: "cell,60,0,1")?.hotspot, true)
        XCTAssertEqual(DeviceStatus(wire: "wifi,-1,0,0")?.battery, -1)
        XCTAssertNotNil(DeviceStatus(wire: DeviceStatus.macWire(network: "wired")))
        for invalid in ["wifi,101,0,0", "wifi,80,1,2", "other,80,0,1", "cell,20,0,1,1"] {
            XCTAssertNil(DeviceStatus(wire: invalid))
        }
    }
}
