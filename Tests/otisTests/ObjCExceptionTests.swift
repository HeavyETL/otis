import AVFoundation
import OtisObjC
import XCTest

final class ObjCExceptionTests: XCTestCase {
    func testRaisedExceptionBecomesError() {
        do {
            try OTSObjC.catchException {
                NSException(
                    name: NSExceptionName("TestName"),
                    reason: "test reason",
                    userInfo: nil
                ).raise()
            }
            XCTFail("expected throw")
        } catch let error as NSError {
            XCTAssertEqual(error.domain, OTSObjCExceptionErrorDomain)
            XCTAssertEqual(error.code, 1)
            XCTAssertEqual(error.localizedDescription, "test reason")
            XCTAssertEqual(error.userInfo["OTSExceptionName"] as? String, "TestName")
            XCTAssertEqual(error.userInfo["OTSExceptionReason"] as? String, "test reason")
        }
    }

    func testNonThrowingBlockRuns() throws {
        var ran = false
        try OTSObjC.catchException { ran = true }
        XCTAssertTrue(ran)
    }

    /// Mismatched tap format on a real input node must be caught, and a fresh
    /// engine must then work without hanging.
    func testRealEngineMismatchedTapIsCaught() throws {
        var engine: AVAudioEngine? = AVAudioEngine()
        let live = engine!.inputNode.inputFormat(forBus: 0)
        if live.sampleRate == 0 { throw XCTSkip("no input device") }
        let wrongRate: Double = live.sampleRate == 8000 ? 16000 : 8000
        let wrong = try XCTUnwrap(AVAudioFormat(
            standardFormatWithSampleRate: wrongRate,
            channels: live.channelCount
        ))
        let node = engine!.inputNode
        var caught: NSError?
        do {
            try OTSObjC.catchException {
                node.installTap(onBus: 0, bufferSize: 1024, format: wrong) { _, _ in }
            }
        } catch let error as NSError {
            caught = error
        }
        print("ObjCExceptionTests: live=\(live.sampleRate) wrong=\(wrongRate) "
            + "caught=\(caught?.localizedDescription ?? "nil")")
        XCTAssertNotNil(caught, "installTap with mismatched rate did not raise")

        let done = expectation(description: "recovery")
        let queue = DispatchQueue(label: "ObjCExceptionTests.recovery")
        queue.async {
            engine?.stop()
            engine = nil
            let fresh = AVAudioEngine()
            let input = fresh.inputNode
            let fmt = input.inputFormat(forBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: fmt) { _, _ in }
            fresh.prepare()
            input.removeTap(onBus: 0)
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
    }
}
