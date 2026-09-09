import XCTest
@testable import otis

final class AudioDevicesTests: XCTestCase {
    func testUnknownUIDResolvesToNil() {
        XCTAssertNil(
            AudioDevices.deviceID(
                forUID: "otis.tests.invalid-device.\(UUID().uuidString)"
            )
        )
    }
}
