enum SettingsCopy {
    static let appName = "Otis"
    static let windowTitle = "Otis Settings"
    static let sectionPickerLabel = "Preferences section"

    enum General {
        static let title = "General"
        static let subtitle = "Make Otis feel at home on your Mac."
        static let dictationMode = "Dictation mode"
        static let verbatim = "Types exactly what you say."
        static let dictation = 
            "Types your words and honors the send/stop command."
        static let command = "Interprets symbols and voice commands."
        static func verbatimUnavailable(_ model: String) -> String {
            "Verbatim is unavailable with \(model),"
                + " which removes filler words."
        }
        static let microphone = "Microphone"
        static let microphoneInput = "Input"
        static let systemDefault = "System default"
        static let disconnectedMicrophone =
            "The selected microphone is disconnected."
        static let disconnectedSuffix = " (disconnected)"
        static let toggleRecording = "Toggle recording"
        static let idleTimeoutEnabled = "Stop after no speech"
        static let idleTimeoutSeconds = "Seconds"
        static let idleTimeoutUnit = "seconds (minimum 30)"
        static let idleTimeoutExplanation =
            "Ends tap-to-toggle recording when no speech is heard for this long."
        static let startup = "Startup"
        static let launchAtLogin = "Launch at login"
    }

    enum Shortcuts {
        static let title = "Shortcuts"
        static let subtitle = "Your voice, just a keystroke away."
        static let recordTitle = "Record dictation"
        static let recordEffect =
            "Hold, or toggle this key while speaking. Release it to transcribe and paste your words."
        static let switchTitle = "Switch dictation mode"
        static let switchEffect =
            "Hold the recording key, then press this key to switch dictation mode."
        static let fn = "Fn"
        static let microphone = "Microphone"
        static let setCustom = "Set Custom..."
        static let changeShortcut = "Change Shortcut..."
        static let selectedSuffix = " selected"
        static let presetConflictSuffix = " is already the mode switch key."
        static let conflictHint = "Already used to switch dictation mode"
        static let conflictTitle = "Shortcut conflict"
        static let conflictDescription =
            "Recording and mode switching cannot use the same key. Change either shortcut to keep both available."

        static func recordingHint(_ binding: String) -> String {
            "Use \(binding) to record dictation"
        }
    }

    enum Models {
        static let title = "Models"
        static let subtitle =
            "Choose a model that runs privately on your Mac."
        static let current = "Current"
        static let downloaded = "Downloaded"
        static let available = "Available"
        static let retry = "Retry"
        static let revert = "Revert"
        static let use = "Use"
        static let download = "Download"
        static let failed = "Failed"
        static let loaded = "Loaded"
        static let pending = "Pending"
        static let ready = "Ready"
        static let notDownloaded = "Not downloaded"
        static let repository = "Repository"
        static let license = "License"
        static let notice = "Notice"
        static let parameters = "Parameters"
        static let unspecified = "Unspecified"
        static let languages = "Languages"
        static let expanded = "Expanded"
        static let collapsed = "Collapsed"

        static func downloading(_ percent: Int) -> String {
            "Downloading \(percent)%"
        }

        static let unpacking = "Unpacking…"

        static func failedWithReason(_ reason: String) -> String {
            "\(failed) \u{00b7} \(reason)"
        }

        static func downloadProgress(_ model: String) -> String {
            "Download progress for \(model)"
        }

        static func supportedLanguages(_ model: String) -> String {
            "Supported languages for \(model)"
        }
    }

    enum History {
        static let title = "History"
        static let subtitle = "Recent transcripts, kept on this Mac."
        static let empty = "No transcripts yet."
        static let copy = "Copy"
        static let clear = "Clear History"
        static let heard = "Heard:"
        static let send = "\u{23CE} Send"
        static let escape = "\u{238B} Escape"
        static let dropped = "Nothing typed"
        static let keepLastLabel = "Keep last"
        static let entryLimitField = "Entry limit"
        static let today = "Today"
        static let yesterday = "Yesterday"

        static func keepLast(_ count: Int) -> String {
            "Keep last \(count) transcripts"
        }
    }

    enum Updates {
        static let automaticUpdates =
            "Automatically download and install updates in the future"
        static let skipVersion = "Skip This Version"
        static let remindLater = "Remind Me Later"
        static let installUpdate = "Install Update"

        static func availableTitle(appName: String) -> String {
            "A new version of \(appName) is available!"
        }

        static func availableMessage(
            appName: String,
            availableVersion: String,
            installedVersion: String
        ) -> String {
            "\(appName) \(availableVersion) is now available, you have \(installedVersion). Would you like to download it now?"
        }
    }

    enum About {
        static let title = "About"
        static let subtitle = "Voice to text in any app, on your Mac."
        static let development = "Development"
        static let madeForMac = "Made for your Mac"
        static let tagline =
            "Fast, private voice transcription for your Mac."
        static let legal = "Legal"
        static let license = "Otis License"
        static let licenseLocation = "Bundled in Resources/LICENSE"
        static let thirdPartyNotices = "Third-Party Notices"
        static let noticesLocation =
            "Bundled in Resources/ThirdPartyLicenses"
        static let noticesDescription =
            "Software notices are included in the application bundle. Downloaded model terms are shown with each model."

        static func version(_ version: String, build: String?) -> String {
            guard let build, build != version else {
                return "Version \(version)"
            }
            return "Version \(version) (\(build))"
        }
    }
}
