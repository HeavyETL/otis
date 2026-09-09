import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// Some Electron apps and secure input fields drop injected characters.
enum TextInjector {
    /// last character we typed, so consecutive utterances can be joined sanely
    private static var lastInjected: Character?

    /// Space between consecutive injections: after a
    /// letter, digit, or sentence-ending mark when the
    /// next segment opens with a word character.
    /// Symbols like @, /, - suppress the space so paths
    /// and prompts stay intact.
    static func joiner(
        previous: Character?,
        next: String
    ) -> String {
        guard let previous,
              let first = next.first,
              first.isLetter || first.isNumber
        else { return "" }
        if previous.isLetter || previous.isNumber
            || ".!?".contains(previous) {
            return " "
        }
        return ""
    }

    /// Password fields, sudo, iTerm Secure Keyboard Entry block
    /// injection.
    static func secureInputWarning() -> String? {
        guard IsSecureEventInputEnabled() else { return nil }
        return "⚠ secure input is on, another"
            + " app is blocking injected keystrokes"
    }

    enum InjectionResult: Equatable {
        case injected
        case blocked
        case failed
    }

    static let injectionAttempts = 3
    static func retryChunk(
        attempts: Int = injectionAttempts,
        post: () -> Bool
    ) -> Bool {
        for _ in 0..<attempts where post() {
            return true
        }
        return false
    }

    static func chunkEnd(
        in utf16: [UniChar],
        from index: Int,
        chunkSize: Int
    ) -> Int {
        var end = min(index + chunkSize, utf16.count)
        if end < utf16.count,
           UTF16.isLeadSurrogate(utf16[end - 1]) {
            end -= 1
        }
        return end
    }

    /// CGEvent drops characters beyond ~20 UTF-16 units per event.
    static func inject(_ text: String) -> InjectionResult {
        guard !text.isEmpty else { return .injected }

        if let warning = secureInputWarning() {
            FileHandle.standardError.write(
                Data("\(warning)\n".utf8)
            )
            return .blocked
        }

        let text =
            joiner(previous: lastInjected, next: text) + text
        lastInjected = text.last

        let utf16 = Array(text.utf16)
        let chunkSize = Fixed.injectionChunkSize
        var index = 0

        while index < utf16.count {
            let end = chunkEnd(
                in: utf16,
                from: index,
                chunkSize: chunkSize
            )
            var chunk = Array(utf16[index..<end])
            guard retryChunk(post: {
                postChunk(&chunk)
            }) else {
                return .failed
            }
            index = end
        }
        return .injected
    }

    // Real key events instead of unicode strings — terminals
    // and some apps ignore injected "\r" / "\u{1b}".
    private static func pressKey(
        _ code: CGKeyCode,
        label: String
    ) {
        let source = CGEventSource(
            stateID: .hidSystemState
        )
        let down = CGEvent(
            keyboardEventSource: source,
            virtualKey: code,
            keyDown: true
        )
        let up = CGEvent(
            keyboardEventSource: source,
            virtualKey: code,
            keyDown: false
        )
        // Clear modifier flags so a lingering fn flag
        // can't turn Return into keypad Enter, etc.
        down?.flags = []
        up?.flags = []
        down?.post(tap: .cgSessionEventTap)
        up?.post(tap: .cgSessionEventTap)
        lastInjected = nil
        FileHandle.standardError.write(
            Data("\(label)\n".utf8)
        )
    }

    static func pressReturn() {
        pressKey(36, label: "⏎ terminator")
    }

    static func pressEscape() {
        pressKey(53, label: "⎋ stop")
    }

    private static func postChunk(_ chunk: inout [UniChar]) -> Bool {
        let length = chunk.count
        guard length > 0 else { return true }

        guard let down = CGEvent(
            keyboardEventSource: nil,
            virtualKey: 0,
            keyDown: true
        ) else {
            logEventCreationFailure("key-down")
            return false
        }
        guard let up = CGEvent(
            keyboardEventSource: nil,
            virtualKey: 0,
            keyDown: false
        ) else {
            logEventCreationFailure("key-up")
            return false
        }

        down.keyboardSetUnicodeString(
            stringLength: length,
            unicodeString: &chunk
        )
        down.flags = []
        up.keyboardSetUnicodeString(
            stringLength: length,
            unicodeString: &chunk
        )
        up.flags = []
        down.post(tap: .cgSessionEventTap)
        up.post(tap: .cgSessionEventTap)
        return true
    }

    private static func logEventCreationFailure(_ event: String) {
        FileHandle.standardError.write(
            Data("text injection: failed to create \(event) event\n".utf8)
        )
    }
}
