import Foundation

/// User setting for ending toggle capture after a span without speech.
enum ToggleIdleTimeout {
    static let enabledKey = "toggleIdleTimeoutEnabled"
    static let secondsKey = "toggleIdleTimeoutSeconds"
    static let defaultSeconds = 30
    static let minimumSeconds = 30
    // Keeps seconds * sample rate within Int.
    static let maximumSeconds = Int.max / Int(Fixed.sampleRate)

    static func clamped(_ seconds: Int) -> Int {
        min(max(seconds, minimumSeconds), maximumSeconds)
    }

    /// Timeout in samples, or nil when disabled.
    static func samples(in defaults: UserDefaults) -> Int? {
        if defaults.object(forKey: enabledKey) != nil,
           !defaults.bool(forKey: enabledKey) {
            return nil
        }
        let seconds = defaults.object(forKey: secondsKey) == nil
            ? defaultSeconds
            : clamped(defaults.integer(forKey: secondsKey))
        return seconds * Int(Fixed.sampleRate)
    }
}
