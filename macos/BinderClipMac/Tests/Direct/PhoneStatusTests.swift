import XCTest
@testable import BinderClip

final class PhoneStatusTests: XCTestCase {
    func testBatteryWarnings() {
        XCTAssertNil(DeviceStatus(wire: "wifi,-1,0,0")?.warning)
        XCTAssertEqual(DeviceStatus(wire: "cell,9,0,0")?.warning, .critical)
        XCTAssertEqual(DeviceStatus(wire: "wifi,10,0,0")?.warning, .low)
        XCTAssertEqual(DeviceStatus(wire: "wifi,19,0,0")?.warning, .low)
        XCTAssertEqual(DeviceStatus(wire: "wifi,19,1,0")?.warning, .charging)
        XCTAssertNil(DeviceStatus(wire: "wifi,20,1,0")?.warning)
    }
}
