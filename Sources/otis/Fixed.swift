import Foundation

enum Fixed {
    /// How long the mic stream stays hot after a recording stops, so a quick
    /// follow-up press skips the ~1s hardware ramp-up.
    static let micWarmWindow: TimeInterval = 3

    /// Captures shorter than this are padded with silence before hitting
    /// the transcriber, which returns empty transcripts for clips under ~1s.
    static let minClipSeconds: Double = 1.2

    /// Max UTF-16 units per injected keyboard event; the CGEvent unicode
    /// string API drops characters beyond ~20.
    static let injectionChunkSize = 20

    // 16k for audio samples
    static let sampleRate: Double = 16_000

    // Toggle dictation
    static let tapThreshold: TimeInterval = 0.3
    static let silenceDuration: TimeInterval = 0.5
    static let toggleIdleTimeout: TimeInterval = 30
}
