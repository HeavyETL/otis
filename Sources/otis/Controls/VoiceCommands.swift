import Foundation

private extension NSRegularExpression {
    func replacing(
        in text: String, with template: String
    ) -> String {
        stringByReplacingMatches(
            in: text,
            range: NSRange(
                text.startIndex..., in: text
            ),
            withTemplate: template
        )
    }

    func hasMatch(in text: String) -> Bool {
        firstMatch(
            in: text,
            range: NSRange(
                text.startIndex..., in: text
            )
        ) != nil
    }

    func firstRange(
        in text: String
    ) -> NSRange? {
        let r = rangeOfFirstMatch(
            in: text,
            range: NSRange(
                text.startIndex..., in: text
            )
        )
        return r.location != NSNotFound ? r : nil
    }
}

/// Post-processing of transcripts into text +
/// actions before injection.
enum VoiceCommands {
    /// Terminator words: an utterance ending in one
    /// of these presses Return. Mishearings of send
    /// (sent, sand) are safe because only the last
    /// word counts.
    static let terminatorWords = [
        "send", "sent", "sand",
        "submit", "enter",
    ]

    /// Stop words: an utterance that is ONLY one of
    /// these presses Escape. Unlike terminators they
    /// never combine with text; escape mid-sentence
    /// is a real word ("escape hatch") so the
    /// whole-utterance rule keeps it safe.
    static let stopWords = [
        "stop", "escape", "cancel",
    ]

    // MARK: - Regex helpers

    /// Wraps `keyword` in a pattern tolerating
    /// transcriber-added punctuation and whitespace
    /// on both sides. Trailing punctuation is only
    /// consumed at a word boundary so a symbol an
    /// earlier rule produced ("star.swift") survives.
    private static func spoken(
        _ keyword: String
    ) -> String {
        #"[,.]*\s*\b"# + keyword
            + #"\b(?:[.!?,]+(?=\s|$))?\s*"#
    }

    private static func re(
        _ pattern: String
    ) -> NSRegularExpression {
        guard let r = try? NSRegularExpression(
            pattern: pattern,
            options: .caseInsensitive
        ) else {
            preconditionFailure(
                "Bad regex: \(pattern)"
            )
        }
        return r
    }

    /// How a symbol attaches to its neighbours once
    /// the matched phrase (and the whitespace around
    /// it) is removed.
    private enum Spacing {
        case tight, after, around, flagPrefix

        func template(_ symbol: String) -> String {
            let s = NSRegularExpression
                .escapedTemplate(for: symbol)
            switch self {
            case .tight: return s
            case .flagPrefix: return " " + s
            case .after: return s + " "
            case .around: return " " + s + " "
            }
        }
    }

    /// One spoken-symbol rule from
    /// `phil/symbol-rules.json`. Aliases may be
    /// multi-word; the transcriber sometimes puts a
    /// comma between the words ("dash, dash").
    private static func rule(
        _ aliases: [String],
        _ symbol: String,
        _ spacing: Spacing
    ) -> (NSRegularExpression, String) {
        let alternatives = aliases
            .sorted { $0.count > $1.count }
            .map { alias in
                alias.split(separator: " ")
                    .map {
                        NSRegularExpression
                            .escapedPattern(for: String($0))
                    }
                    .joined(separator: #",?\s+"#)
            }
            .joined(separator: "|")
        return (
            re(spoken("(?:" + alternatives + ")")),
            spacing.template(symbol)
        )
    }

    // MARK: - Precompiled patterns

    private static let terminalPunctuation = #"[.!?,…。！？，]*"#

    private static let stopRe = re(
        #"^\s*("#
            + stopWords
                .map { NSRegularExpression.escapedPattern(for: $0) }
                .joined(separator: "|")
            + ")" + terminalPunctuation + #"\s*$"#
    )

    private static let terminatorRe = re(
        #"(^|\s)("#
            + terminatorWords
                .map { NSRegularExpression.escapedPattern(for: $0) }
                .joined(separator: "|")
            + ")" + terminalPunctuation + "$"
    )

    private static let dotRe =
        re(spoken("(?:dot|period)"))
    private static let atOpeningRe = re(
        #"^\s*(at\b( (symbol|sign)\b)?|"#
            + #"that (symbol|sign)\b)"#
            + #"[.!?,]*\s*"#
    )
    private static let atEmailRe = re(
        #"[,.]*\s*\bat\b"#
            + #"( (symbol|sign)\b)?"#
            + #"[.!?,]*\s*(?=\S+\.\S)"#
    )
    private static let atGeneralRe = re(
        #"[,.]*\s*\bat\b"#
            + #"( (symbol|sign)\b)?"#
            + #"[.!?,]*\s*"#
    )
    private static let pbpasteRe =
        re(#"\bp\s*[.,]?\s*b\s*[.,]?\s*paste\b"#)
    private static let literalDashDashRe =
        re(#"(^|\s)-\s*-\s+(?=\S)"#)
    private static let literalDashRe =
        re(#"\s*(?<!-)-(?!-)\s*"#)

    /// Applied in order. Multi-word phrases precede
    /// any rule whose alias is one of their words
    /// ("not equals" before "bang" and "equals",
    /// "back slash" before "slash", "single quote"
    /// before "quote").
    private static let symbolRules:
        [(NSRegularExpression, String)] =
    [
        rule(
            ["greater than greater than",
             "append redirect", "redirect append"],
            ">>", .around
        ),
        rule(["dash dash", "double dash"], "--", .flagPrefix),
        (literalDashDashRe, "$1--"),
        (literalDashRe, "-"),
        rule(["not equals", "bang equals"], "!=", .around),
        rule(
            ["double equals", "equals equals", "equal equal"],
            "==", .around
        ),
        rule(
            ["or or", "logical or", "double pipe"],
            "||", .around
        ),
        rule(
            ["and and", "logical and", "double ampersand"],
            "&&", .around
        ),
        rule(["redirect in", "input redirect"], "<", .around),
        rule(["redirect out", "output redirect"], ">", .around),
        rule(["less than", "left angle bracket"], "<", .around),
        rule(
            ["greater than", "right angle bracket"],
            ">", .around
        ),
        rule(["single quote", "apostrophe"], "'", .tight),
        rule(["double quote", "quote"], "\"", .tight),
        rule(["backtick", "back tick"], "`", .tight),
        rule(
            ["open parenthesis", "open paren",
             "left parenthesis"],
            "(", .tight
        ),
        rule(
            ["close parenthesis", "close paren",
             "right parenthesis"],
            ")", .tight
        ),
        rule(
            ["open bracket", "left bracket",
             "open square bracket"],
            "[", .tight
        ),
        rule(
            ["close bracket", "right bracket",
             "close square bracket"],
            "]", .tight
        ),
        rule(
            ["open brace", "left brace", "open curly brace"],
            "{", .tight
        ),
        rule(
            ["close brace", "right brace",
             "close curly brace"],
            "}", .tight
        ),
        rule(["backslash", "back slash"], #"\"#, .tight),
        rule(["slash", "forward slash"], "/", .tight),
        rule(["question mark"], "?", .after),
        rule(["comma"], ",", .after),
        rule(["semicolon", "semi colon"], ";", .after),
        rule(["colon"], ":", .tight),
        rule(["pipe", "vertical bar"], "|", .around),
        rule(["ampersand"], "&", .around),
        rule(["bang", "exclamation mark"], "!", .tight),
        rule(["equals", "equal sign"], "=", .around),
        rule(["hash", "hash sign", "pound sign"], "#", .tight),
        rule(["dollar sign", "dollar"], "$", .tight),
        rule(["percent sign", "percent"], "%", .tight),
        rule(["caret"], "^", .tight),
        rule(["asterisk", "star"], "*", .tight),
        rule(["plus", "plus sign"], "+", .around),
        rule(["dash", "minus", "hyphen"], "-", .tight),
        rule(["underscore"], "_", .tight),
        rule(["tilde"], "~", .tight),
        rule(["space"], " ", .tight),
    ]

    private static let digitWords:
        [String: String] =
    [
        "zero": "0", "one": "1", "two": "2",
        "three": "3", "four": "4", "five": "5",
        "six": "6", "seven": "7", "eight": "8",
        "nine": "9",
    ]

    private static let digitRunRe: NSRegularExpression = {
        let w = digitWords.keys.sorted()
            .joined(separator: "|")
        return re(
            "\\b(?:\(w))\\b"
                + "(?:[,\\s]+"
                + "\\b(?:\(w))\\b)*"
        )
    }()

    /// The ASR spells short words letter by letter
    /// with periods ("L. S."). Two or more in a row
    /// are one word; a lone "A." stays prose.
    private static let spelledRunRe =
        re(#"(?:\b[A-Za-z]\.(?=\s|$)\s*){2,}"#)

    private static let multiSpaceRe =
        re(#"\s{2,}"#)

    // MARK: - Processing

    /// Replaces every match of `regex` with
    /// `transform` applied to the matched text.
    private static func collapseRuns(
        in text: String,
        matching regex: NSRegularExpression,
        _ transform: (String) -> String
    ) -> String {
        let ns = text as NSString
        let hits = regex.matches(
            in: text,
            range: NSRange(
                location: 0,
                length: ns.length
            )
        )
        guard !hits.isEmpty else { return text }
        var out = text
        for m in hits.reversed() {
            let run = ns.substring(with: m.range)
            out = (out as NSString)
                .replacingCharacters(
                    in: m.range, with: transform(run)
                )
        }
        return out
    }

    private static func replaceDigitWords(
        _ text: String
    ) -> String {
        collapseRuns(in: text, matching: digitRunRe) {
            $0.lowercased()
                .split { !$0.isLetter }
                .compactMap { digitWords[String($0)] }
                .joined()
        }
    }

    private static func joinSpelledLetters(
        _ text: String
    ) -> String {
        collapseRuns(in: text, matching: spelledRunRe) {
            let word = String($0.lowercased().filter(\.isLetter))
            return $0.last == " " ? word + " " : word
        }
    }

    /// True when the transcript is nothing but a
    /// stop word (ignoring case and punctuation
    /// Whisper may add).
    static func isStopCommand(
        _ text: String
    ) -> Bool {
        stopRe.hasMatch(in: text)
    }

    /// If the transcript's last word is a terminator
    /// (ignoring case and trailing punctuation
    /// Whisper may add), strip it and signal that
    /// Return should be pressed after the remaining
    /// text is injected.
    static func stripTerminator(
        _ text: String
    ) -> (text: String, terminated: Bool) {
        let trimmed = text.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard let range = terminatorRe
            .firstRange(in: trimmed)
        else {
            return (trimmed, false)
        }
        let rest = (trimmed as NSString)
            .substring(to: range.location)
            .trimmingCharacters(
                in: .whitespacesAndNewlines
            )
        return (rest, true)
    }

    static func replaceSymbols(
        _ text: String
    ) -> String {
        var out = joinSpelledLetters(text)
        // dot runs first so the at-email
        // lookahead sees a real dot.
        out = dotRe.replacing(in: out, with: ".")
        // Three at-patterns from most specific
        // (utterance opening) to least (catch-all).
        out = atOpeningRe
            .replacing(in: out, with: "@ ")
        out = atEmailRe
            .replacing(in: out, with: "@")
        out = atGeneralRe
            .replacing(in: out, with: " @ ")
        out = pbpasteRe
            .replacing(in: out, with: "pbpaste")
        for (regex, template) in symbolRules {
            out = regex.replacing(in: out, with: template)
        }
        out = replaceDigitWords(out)
        out = multiSpaceRe
            .replacing(in: out, with: " ")
        return out.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
    }
}
