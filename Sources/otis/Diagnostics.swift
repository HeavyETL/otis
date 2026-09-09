import AVFoundation
import AppKit
import ApplicationServices
import Foundation

enum CheckStatus {
    case ok
    case warn(String)
    case fail(String)
}

struct Check {
    let name: String
    let status: CheckStatus
    let remediation: String?
}

enum Diagnostics {

    static func checkMicrophone() -> Check {
        evaluateMicrophone(
            authorization: AVCaptureDevice.authorizationStatus(for: .audio),
            bundleInfo: Bundle.main.infoDictionary
        )
    }

    static func evaluateMicrophone(
        authorization status: AVAuthorizationStatus,
        bundleInfo: @autoclosure () -> [String: Any]?
    ) -> Check {
        switch status {
        case .authorized:
            return Check(name: "microphone", status: .ok, remediation: nil)
        case .notDetermined:
            return Check(
                name: "microphone",
                status: .fail("not yet requested"),
                remediation: "allow microphone access when macOS prompts"
            )
        case .denied, .restricted:
            return Check(
                name: "microphone",
                status: .fail("denied"),
                remediation: "System Settings → Privacy"
                    + " & Security → Microphone"
                    + " → enable for \(resolveGrantTarget(bundleInfo()))"
            )
        @unknown default:
            return Check(
                name: "microphone",
                status: .fail("unknown state"),
                remediation: nil
            )
        }
    }

    static func checkAccessibility() -> Check {
        evaluateAccessibility(
            trusted: AXIsProcessTrusted(),
            bundleInfo: Bundle.main.infoDictionary
        )
    }

    static func evaluateAccessibility(
        trusted: Bool,
        bundleInfo: @autoclosure () -> [String: Any]?
    ) -> Check {
        if trusted {
            return Check(name: "accessibility", status: .ok, remediation: nil)
        }
        return Check(
            name: "accessibility",
            status: .fail("not granted"),
            remediation: "System Settings → Privacy"
                + " & Security → Accessibility"
                + " → enable for \(resolveGrantTarget(bundleInfo()))"
        )
    }

    static var grantTarget: String {
        resolveGrantTarget(Bundle.main.infoDictionary)
    }

    private static func resolveGrantTarget(
        _ info: [String: Any]?
    ) -> String {
        return info?["CFBundleDisplayName"] as? String
            ?? info?["CFBundleName"] as? String
            ?? "Otis"
    }

    private static let fnUsageLabels: [Int: String] = [
        1: "Change Input Source",
        2: "Show Emoji & Symbols",
        3: "Start Dictation",
    ]

    /// Any setting other than "Do Nothing" intercepts our Fn tap.
    static func checkFnKeyMapping() -> Check {
        evaluateFnKeyMapping(raw: readDefault(
            domain: "com.apple.HIToolbox",
            key: "AppleFnUsageType"
        ))
    }

    static func evaluateFnKeyMapping(raw: String?) -> Check {
        let remediation =
            "System Settings → Keyboard"
            + " → Press 🌐 key to → Do Nothing"
        guard let raw, let value = Int(raw) else {
            return Check(
                name: "fn key mapping",
                status: .warn(
                    "unset, system default"
                    + " may intercept Fn"
                ),
                remediation: remediation
            )
        }
        if value == 0 {
            return Check(
                name: "fn key mapping",
                status: .ok,
                remediation: nil
            )
        }
        if let label = fnUsageLabels[value] {
            return Check(
                name: "fn key mapping",
                status: .fail("set to \(label)"),
                remediation: remediation
            )
        }
        return Check(
            name: "fn key mapping",
            status: .warn("unknown value \(value)"),
            remediation: remediation
        )
    }

    static func checkDictationShortcut() -> Check {
        evaluateDictationShortcut(hotkeys: UserDefaults(
            suiteName: "com.apple.symbolichotkeys"
        )?.dictionary(
            forKey: "AppleSymbolicHotKeys"
        ))
    }

    static func evaluateDictationShortcut(
        hotkeys: [String: Any]?
    ) -> Check {
        let remediation =
            "System Settings \u{2192} Keyboard"
            + " \u{2192} Dictation \u{2192} Shortcut \u{2192} Off"
        guard let entry = hotkeys?["164"] as? [String: Any] else {
            return Check(
                name: "dictation shortcut",
                status: .warn(
                    "not configured, macOS default"
                    + " may use the mic key"
                ),
                remediation: remediation
            )
        }
        guard
            let enabled =
                (entry["enabled"] as? NSNumber)?
                .boolValue
        else {
            return Check(
                name: "dictation shortcut",
                status: .warn(
                    "not configured, macOS default"
                    + " may use the mic key"
                ),
                remediation: remediation
            )
        }
        if !enabled {
            return Check(
                name: "dictation shortcut",
                status: .ok,
                remediation: nil
            )
        }
        return Check(
            name: "dictation shortcut",
            status: .fail(
                "Apple Dictation shortcut is on"
            ),
            remediation: remediation
        )
    }

    private static func readDefault(
        domain: String, key: String
    ) -> String? {
        guard let ud = UserDefaults(
            suiteName: domain
        ),
            let value = ud.object(forKey: key)
        else { return nil }
        return String(describing: value)
    }

}
