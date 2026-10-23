import Foundation

enum Fixed {
    /// How long the mic stream stays hot after a recording stops, so a quick
    /// follow-up press skips the ~1s hardware ramp-up.
    static let micWarmWindow: TimeInterval = 3

    /// Bluetooth headsets send ~600 ms of silence after the mic starts
    /// (HFP link setup), clipping the first word; keeping the link open
    /// longer avoids that. Cost: the mic indicator stays on and playback
    /// drops to HFP quality while open.
    static let micWarmWindowBluetooth: TimeInterval = 30

    /// A started engine that has not delivered a single tap buffer by now is
    /// dead, not slow: healthy inputs deliver their first 4096-frame buffer
    /// within ~200 ms, and Bluetooth's startup silence still arrives as
    /// buffers.
    static let micFirstBufferTimeout: TimeInterval = 0.3
    /// Experiment: Bluetooth HFP link setup takes ~600 ms or more after
    /// the mic starts, so the wired deadline may tear down a healthy start.
    static let micFirstBufferTimeoutBluetooth: TimeInterval = 2.0

    /// A Bluetooth input flipping between idle and call-mode rates settles
    /// within a few hundred ms; re-prepare after this, a bounded number of
    /// times, since each build glitches Bluetooth playback.
    static let micPrepareRetryDelay: TimeInterval = 0.3
    static let micPrepareRetryLimit = 3

    /// A reconnecting Bluetooth headset can join the device list before
    /// its input stream exists, and the stream appearing posts no
    /// device-list change. Recheck availability (a cheap property read, no
    /// engine build) this often, this many times, after each list change.
    static let micDeviceRecheckDelay: TimeInterval = 1
    static let micDeviceRecheckLimit = 10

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
