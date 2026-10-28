import Foundation

/// Pure mapping from raw transcript + mode to an injection
/// decision. Testable without audio, AppKit, or injection.
enum TextProcessor {
    enum Outcome: Equatable, Codable, Sendable {
        case inject(body: String, send: Bool)
        case escape
        case drop
    }

    static func process(
        _ text: String,
        mode: DictationMode
    ) -> Outcome {
        if mode != .verbatim,
           VoiceCommands.isStopCommand(text) {
            return .escape
        }
        var body: String
        let send: Bool
        switch mode {
        case .verbatim:
            body = text.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
            send = false
        case .dictation:
            let (stripped, terminated) =
                VoiceCommands.stripTerminator(text)
            body = stripped
            send = terminated
        case .command:
            let (stripped, terminated) =
                VoiceCommands.stripTerminator(text)
            body = VoiceCommands.replaceSymbols(
                stripped
            )
            if body.count > 1, body.hasSuffix(".") {
                body = String(body.dropLast())
            }
            // Shell commands are lowercase; the ASR
            // capitalises the first word as prose.
            if let first = body.first, first.isUppercase {
                body = first.lowercased() + body.dropFirst()
            }
            send = terminated
        }
        if body.isEmpty, !send {
            return .drop
        }
        return .inject(body: body, send: send)
    }
}
