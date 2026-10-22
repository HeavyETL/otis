import Foundation

/// Model family within the MLX backend; selects which implementation loads
/// the weights, so repo-name heuristics never decide at runtime.
enum Engine: String, Codable {
    case whisper
    case cohereTranscribe
    case parakeet
}

enum CuratedTier: Int, Codable, CaseIterable {
    case small
    case medium
    case large

    var displayName: String {
        switch self {
        case .small: return "Small"
        case .medium: return "Medium"
        case .large: return "Large"
        }
    }

    var recommendedRAMText: String {
        switch self {
        case .small: return "Less than 16 GB RAM"
        case .medium: return "16 GB to less than 32 GB RAM"
        case .large: return "32 GB RAM or more"
        }
    }
}

struct ModelLicense: Codable, Equatable {
    let identifier: String?
    let sourceURL: URL
    let attributionRequired: Bool
    let noticeRequired: Bool
    /// Upstream NOTICE text shown in model details.
    var notice: String? = nil
}

struct ValidationRecord: Codable, Equatable {
    let modelRevision: String
    let dependencyRevision: String
    let protocolRevision: String?
    let validatedAt: Date?
}

struct ModelSpec: Codable, Identifiable, Equatable {
    let id: String
    let displayName: String
    let description: String
    let engine: Engine
    /// Hugging Face repo the weights load from.
    let engineID: String
    /// Immutable Hugging Face repository commit.
    let revision: String
    let downloadBytes: Int64
    /// Weight count as published on the model card, before quantization.
    let parameterCount: Int64
    let estimatedMemoryBytes: Int64?
    let languages: [String]
    let curatedTier: CuratedTier?
    let license: ModelLicense
    let validation: ValidationRecord
    /// False when the model drops fillers or words, which would make
    /// Verbatim mode misleading.
    var supportsVerbatim = true
}

extension ModelSpec {
    var downloadSizeText: String {
        formatBytes(downloadBytes)
    }

    var parameterCountText: String {
        if parameterCount >= 1_000_000_000 {
            let billions = Double(parameterCount) / 1_000_000_000
            return billions == billions.rounded()
                ? "\(Int(billions))B"
                : String(format: "%.1fB", billions)
        }
        return "\(parameterCount / 1_000_000)M"
    }

    var languageLabel: String {
        guard languages.count != 1 else {
            return localizedLanguageName(for: languages[0])
        }
        return "Multilingual (\(languages.count) languages)"
    }

    var fullLanguageLabel: String {
        languages.map(localizedLanguageName).joined(separator: ", ")
    }

    private func localizedLanguageName(for code: String) -> String {
        Locale.autoupdatingCurrent.localizedString(
            forLanguageCode: code
        ) ?? code
    }

    var estimatedMemoryText: String? {
        estimatedMemoryBytes.map(formatBytes)
    }

    var resourceSummaryText: String {
        var summary = "Download: \(downloadSizeText)"
        if let estimatedMemoryText {
            summary += ", Estimated memory: \(estimatedMemoryText)"
        }
        return summary
    }

    var accessibilityResourceSummaryText: String {
        resourceSummaryText + (
            estimatedMemoryText == nil
                ? ", Estimated memory unavailable"
                : ""
        )
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(
            fromByteCount: bytes,
            countStyle: .file
        )
    }
}

struct ModelSelectionPresentation {
    let curated: [ModelSpec]
    let other: [ModelSpec]
    let selectedOther: ModelSpec?
    let isExpanded: Bool

    init(
        selectedID: String?,
        isExpanded: Bool,
        curated: [ModelSpec] = Registry.curated,
        other: [ModelSpec] = Registry.other
    ) {
        let curatedIDs = Set(curated.map(\.id))
        let uniqueOther = other.filter {
            !curatedIDs.contains($0.id)
        }
        self.curated = curated
        self.other = uniqueOther
        selectedOther = uniqueOther.first { $0.id == selectedID }
        self.isExpanded = isExpanded
    }
}
