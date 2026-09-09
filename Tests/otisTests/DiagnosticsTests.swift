import AVFoundation
import Foundation
import XCTest
@testable import otis

final class DiagnosticsTests: XCTestCase {
    func testMicrophoneAuthorizationCategories() {
        let cases: [(AVAuthorizationStatus, StatusCategory, Bool)] = [
            (.authorized, .ok, false),
            (.notDetermined, .fail, true),
            (.denied, .fail, true),
            (.restricted, .fail, true),
        ]

        for (authorization, status, remediation) in cases {
            assertCheck(
                Diagnostics.evaluateMicrophone(
                    authorization: authorization,
                    bundleInfo: nil
                ),
                status: status,
                needsRemediation: remediation
            )
        }
    }

    func testAccessibilityGrantedNeedsNoRemediation() {
        assertCheck(
            Diagnostics.evaluateAccessibility(
                trusted: true,
                bundleInfo: nil
            ),
            status: .ok,
            needsRemediation: false
        )
    }

    func testAccessibilityDeniedRequiresRemediation() {
        assertCheck(
            Diagnostics.evaluateAccessibility(
                trusted: false,
                bundleInfo: nil
            ),
            status: .fail,
            needsRemediation: true
        )
    }

    func testPermissionRemediationResolvesGrantTargetFromBundleMetadata() {
        let cases: [([String: Any]?, String)] = [
            ([
                "CFBundleDisplayName": "Visible App",
                "CFBundleName": "Internal App",
            ], "Visible App"),
            (["CFBundleName": "Internal App"], "Internal App"),
            ([
                "CFBundleDisplayName": 42,
                "CFBundleName": "Internal App",
            ], "Internal App"),
            ([
                "CFBundleDisplayName": 42,
                "CFBundleName": false,
            ], "Otis"),
            (nil, "Otis"),
        ]

        for (bundleInfo, target) in cases {
            let checks = [
                Diagnostics.evaluateMicrophone(
                    authorization: .denied,
                    bundleInfo: bundleInfo
                ),
                Diagnostics.evaluateAccessibility(
                    trusted: false,
                    bundleInfo: bundleInfo
                ),
            ]
            for check in checks {
                XCTAssertTrue(
                    check.remediation?.contains(target) == true,
                    "Permission instructions should identify \(target)"
                )
                if target == "Visible App" {
                    XCTAssertFalse(
                        check.remediation?.contains("Internal App") == true
                    )
                }
            }
        }
    }

    func testFnMappingUnsetOrMalformedWarnsAboutPossibleInterception() {
        let values: [String?] = [nil, "not a number"]
        for raw in values {
            assertCheck(
                Diagnostics.evaluateFnKeyMapping(raw: raw),
                status: .warn,
                needsRemediation: true
            )
        }
    }

    func testFnMappingDoNothingPassesWithoutRemediation() {
        assertCheck(
            Diagnostics.evaluateFnKeyMapping(raw: "0"),
            status: .ok,
            needsRemediation: false
        )
    }

    func testKnownFnInterceptionsFailWithRemediation() {
        for raw in ["1", "2", "3"] {
            assertCheck(
                Diagnostics.evaluateFnKeyMapping(raw: raw),
                status: .fail,
                needsRemediation: true
            )
        }
    }

    func testUnknownFnMappingWarnsRatherThanAssumingSafeOrBlocked() {
        assertCheck(
            Diagnostics.evaluateFnKeyMapping(raw: "42"),
            status: .warn,
            needsRemediation: true
        )
    }

    func testAbsentDictationShortcutWarnsRatherThanAssumingDisabled() {
        let values: [[String: Any]?] = [
            nil,
            [:],
            ["163": ["enabled": NSNumber(value: false)]],
        ]
        for hotkeys in values {
            assertCheck(
                Diagnostics.evaluateDictationShortcut(hotkeys: hotkeys),
                status: .warn,
                needsRemediation: true
            )
        }
    }

    func testMalformedDictationShortcutWarnsRatherThanAssumingDisabled() {
        let entries: [Any] = [
            "invalid entry",
            [String: Any](),
            ["enabled": "false"],
        ]
        for entry in entries {
            assertCheck(
                Diagnostics.evaluateDictationShortcut(
                    hotkeys: ["164": entry]
                ),
                status: .warn,
                needsRemediation: true
            )
        }
    }

    func testEnabledDictationShortcutFailsWithRemediation() {
        assertCheck(
            Diagnostics.evaluateDictationShortcut(hotkeys: [
                "164": ["enabled": NSNumber(value: true)],
            ]),
            status: .fail,
            needsRemediation: true
        )
    }

    func testDisabledDictationShortcutPassesDespiteOtherEnabledHotkeys() {
        assertCheck(
            Diagnostics.evaluateDictationShortcut(hotkeys: [
                "163": ["enabled": NSNumber(value: true)],
                "164": ["enabled": NSNumber(value: false)],
                "165": ["enabled": NSNumber(value: true)],
            ]),
            status: .ok,
            needsRemediation: false
        )
    }

    private enum StatusCategory {
        case ok
        case warn
        case fail
    }

    private func assertCheck(
        _ check: Check,
        status expected: StatusCategory,
        needsRemediation: Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        switch (check.status, expected) {
        case (.ok, .ok), (.warn, .warn), (.fail, .fail):
            break
        default:
            XCTFail(
                "Expected \(expected), received \(check.status)",
                file: file,
                line: line
            )
        }
        if needsRemediation {
            XCTAssertFalse(
                check.remediation?.isEmpty ?? true,
                "An actionable problem should provide remediation",
                file: file,
                line: line
            )
        } else {
            XCTAssertNil(check.remediation, file: file, line: line)
        }
    }
}
