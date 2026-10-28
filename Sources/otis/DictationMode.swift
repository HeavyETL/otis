/// How dictated text is interpreted. Verbatim injects
/// exactly what was said; dictation keeps the text
/// untouched but honors the send terminator; command
/// runs the full voice-command layer (symbol replacement
/// plus terminators).
enum DictationMode: String, CaseIterable, Codable, Sendable {
    case verbatim
    case dictation
    case command

    var menuTitle: String {
        switch self {
        case .verbatim: return "Verbatim"
        case .dictation: return "Dictation"
        case .command: return "Command"
        }
    }

    var symbolName: String {
        switch self {
        case .verbatim: return "text.quote"
        case .dictation:
            return "character.cursor.ibeam"
        case .command: return "command"
        }
    }

    /// Modes offered for a model; Verbatim needs a model that
    /// keeps filler words.
    static func available(
        supportsVerbatim: Bool
    ) -> [DictationMode] {
        supportsVerbatim ? allCases : allCases.filter { $0 != .verbatim }
    }

    func next(supportsVerbatim: Bool = true) -> DictationMode {
        let modes = Self.available(supportsVerbatim: supportsVerbatim)
        guard let index = modes.firstIndex(of: self) else {
            return modes[0]
        }
        return modes[(index + 1) % modes.count]
    }

    /// The mode to use once a model is active; Verbatim falls
    /// back to Dictation when the model cannot honor it.
    func resolved(supportsVerbatim: Bool) -> DictationMode {
        self == .verbatim && !supportsVerbatim ? .dictation : self
    }
}
