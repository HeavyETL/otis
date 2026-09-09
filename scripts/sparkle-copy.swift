import Foundation
import Darwin

private enum ExportError: Error, CustomStringConvertible {
    case usage
    case missingStrings(String)
    case invalidPropertyList(String)
    case missingKey(String)

    var description: String {
        switch self {
        case .usage:
            return "usage: sparkle-copy COPIED_SPARKLE_FRAMEWORK"
        case let .missingStrings(path):
            return "missing Sparkle localization: \(path)"
        case let .invalidPropertyList(path):
            return "Sparkle localization is not a string dictionary: \(path)"
        case let .missingKey(key):
            return "Sparkle localization is missing expected key: \(key)"
        }
    }
}

private enum Sentinel {
    static let app = "__OTIS_SPARKLE_APP_NAME__"
    static let available = "__OTIS_SPARKLE_AVAILABLE_VERSION__"
    static let installed = "__OTIS_SPARKLE_INSTALLED_VERSION__"
}

private func formatted(
    _ value: String,
    arguments: [(sentinel: String, position: Int)]
) -> String {
    var result = value.replacingOccurrences(of: "%", with: "%%")
    for argument in arguments {
        result = result.replacingOccurrences(
            of: argument.sentinel,
            with: "%\(argument.position)$@"
        )
    }
    return result
}

private func updateFramework(at frameworkPath: String) throws {
    let stringsURL = URL(fileURLWithPath: frameworkPath)
        .appendingPathComponent("Resources/Base.lproj/Sparkle.strings")
    guard FileManager.default.fileExists(atPath: stringsURL.path) else {
        throw ExportError.missingStrings(stringsURL.path)
    }

    let data = try Data(contentsOf: stringsURL)
    let plist = try PropertyListSerialization.propertyList(
        from: data,
        options: [],
        format: nil
    )
    guard var strings = plist as? [String: String] else {
        throw ExportError.invalidPropertyList(stringsURL.path)
    }

    let titleKey = "A new version of %@ is available!"
    let messageKey = "%@ %@ is now available—you have %@. "
        + "Would you like to download it now?"
    let automaticKey =
        "Automatically download and install updates in the future"
    let skipKey = "Skip This Version"
    let remindKey = "Remind Me Later"
    let installKey = "Install Update"
    let keys = [
        titleKey,
        messageKey,
        automaticKey,
        skipKey,
        remindKey,
        installKey,
    ]
    for key in keys where strings[key] == nil {
        throw ExportError.missingKey(key)
    }

    strings[titleKey] = formatted(
        SettingsCopy.Updates.availableTitle(appName: Sentinel.app),
        arguments: [(Sentinel.app, 1)]
    )
    strings[messageKey] = formatted(
        SettingsCopy.Updates.availableMessage(
            appName: Sentinel.app,
            availableVersion: Sentinel.available,
            installedVersion: Sentinel.installed
        ),
        arguments: [
            (Sentinel.app, 1),
            (Sentinel.available, 2),
            (Sentinel.installed, 3),
        ]
    )
    strings[automaticKey] = SettingsCopy.Updates.automaticUpdates
    strings[skipKey] = SettingsCopy.Updates.skipVersion
    strings[remindKey] = SettingsCopy.Updates.remindLater
    strings[installKey] = SettingsCopy.Updates.installUpdate

    let output = try PropertyListSerialization.data(
        fromPropertyList: strings,
        format: .binary,
        options: 0
    )
    try output.write(to: stringsURL, options: .atomic)
}

@main
private struct SparkleCopyExporter {
    static func main() {
        do {
            guard CommandLine.arguments.count == 2 else {
                throw ExportError.usage
            }
            try updateFramework(at: CommandLine.arguments[1])
        } catch {
            FileHandle.standardError.write(
                Data("sparkle-copy: \(error)\n".utf8)
            )
            Darwin.exit(1)
        }
    }
}
