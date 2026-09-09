/// How dictated text is interpreted. Verbatim injects
/// exactly what was said; dictation keeps the text
/// untouched but honors the send terminator; command
/// runs the full voice-command layer (symbol replacement
/// plus terminators).
enum DictationMode: String, CaseIterable {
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

    var next: DictationMode {
        switch self {
        case .verbatim: return .dictation
        case .dictation: return .command
        case .command: return .verbatim
        }
    }
}
