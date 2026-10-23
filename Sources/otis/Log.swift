import Foundation
import os

/// Unified logging. Read with `scripts/logs.sh` or Console.app, filtered by
/// the bundle identifier, which keeps staging and production apart.
enum Log {
    enum Category: String, CaseIterable {
        case startup, dictation, mic, model, input, ui
    }

    static let subsystem = Bundle.main.bundleIdentifier ?? "dev.szup.otis"

    /// Staging developers need to read what was dictated; production keeps
    /// it out of the persisted system log.
    static let showsUserText = subsystem.hasSuffix(".staging")

    /// `watch.sh` reads stderr in a terminal; under launchd stderr is
    /// /dev/null, so writing there would only cost a syscall.
    private static let echoes = isatty(STDERR_FILENO) != 0

    private static let loggers = Dictionary(
        uniqueKeysWithValues: Category.allCases.map {
            ($0, Logger(subsystem: subsystem, category: $0.rawValue))
        }
    )

    static func notice(_ category: Category, _ message: String) {
        loggers[category]!.notice("\(message, privacy: .public)")
        echo(message)
    }

    static func error(_ category: Category, _ message: String) {
        loggers[category]!.error("\(message, privacy: .public)")
        echo(message)
    }

    /// Not persisted by macOS; visible only while streaming.
    static func debug(_ category: Category, _ message: String) {
        loggers[category]!.debug("\(message, privacy: .public)")
        echo(message)
    }

    /// `label` is public; `text` is user content: dictation, typed text,
    /// device names and UIDs (Bluetooth UIDs carry the MAC address).
    static func userText(_ category: Category, _ label: String, _ text: String) {
        let logger = loggers[category]!
        if showsUserText {
            logger.notice("\(label, privacy: .public)\(text, privacy: .public)")
        } else {
            logger.notice("\(label, privacy: .public)\(text, privacy: .private)")
        }
        echo(label + text)
    }

    private static func echo(_ message: String) {
        guard echoes else { return }
        let line = message.hasSuffix("\n") ? message : message + "\n"
        FileHandle.standardError.write(Data(line.utf8))
    }
}
