import Foundation

/// Inline to avoid Bundle.module; keeps the binary self-contained.
enum Registry {
    private static let dependencyRevision =
        "d302a5c6080d2bb97bae38c7418f82abb76013b6"

    static let all: [ModelSpec] = [
        ModelSpec(
            id: "whisper-base.en",
            displayName: "Whisper Base (English)",
            description: "Fast, lightweight English transcription.",
            engine: .whisper,
            engineID: "mlx-community/whisper-base.en-fp16",
            revision: "98143d246044b237c55a7ed46740fb7853d1e5a0",
            downloadBytes: 149_608_093,
            parameterCount: 74_000_000,
            estimatedMemoryBytes: 536_870_912,
            languages: ["en"],
            curatedTier: .small,
            license: apacheLicense(
                repo: "mlx-community/whisper-base.en-fp16"
            ),
            validation: validationProvenance(
                revision: "98143d246044b237c55a7ed46740fb7853d1e5a0"
            )
        ),
        ModelSpec(
            id: "parakeet-tdt-0.6b-v3-bf16",
            displayName: "Parakeet TDT 0.6B v3 (BF16)",
            description: "Fast multilingual transcription.",
            engine: .parakeet,
            engineID: "NielsPeter/parakeet-tdt-0.6b-v3-mlx-bf16",
            revision: "3bb541a66cce1e294603e14611568c2d0a9c9843",
            downloadBytes: 1_256_608_471,
            parameterCount: 600_000_000,
            estimatedMemoryBytes: 1_700_000_000,
            languages: [
                "bg", "hr", "cs", "da", "nl", "en", "et", "fi", "fr",
                "de", "el", "hu", "it", "lv", "lt", "mt", "pl", "pt",
                "ro", "sk", "sl", "es", "sv", "ru", "uk",
            ],
            curatedTier: .medium,
            license: ModelLicense(
                identifier: "CC-BY-4.0",
                sourceURL: licenseURL(
                    repo: "NielsPeter/parakeet-tdt-0.6b-v3-mlx-bf16"
                ),
                attributionRequired: true,
                noticeRequired: true
            ),
            validation: validationProvenance(
                revision: "3bb541a66cce1e294603e14611568c2d0a9c9843"
            )
        ),
        ModelSpec(
            id: "cohere-transcribe-8bit",
            displayName: "Cohere Transcribe (8-bit)",
            description: "English transcription with 8-bit weights.",
            engine: .cohereTranscribe,
            engineID: "beshkenadze/cohere-transcribe-03-2026-mlx-8bit",
            revision: "d1f843476f84846e6fe7aa58a6033f17882f0ec9",
            downloadBytes: 2_420_757_138,
            parameterCount: 2_000_000_000,
            estimatedMemoryBytes: 3_100_000_000,
            // Otis currently uses Cohere's runtime default, which is English.
            languages: ["en"],
            curatedTier: .large,
            license: apacheLicense(
                repo: "beshkenadze/cohere-transcribe-03-2026-mlx-8bit"
            ),
            validation: validationProvenance(
                revision: "d1f843476f84846e6fe7aa58a6033f17882f0ec9"
            )
        ),
        ModelSpec(
            id: "whisper-small.en",
            displayName: "Whisper Small (English)",
            description: "More accurate English transcription.",
            engine: .whisper,
            engineID: "mlx-community/whisper-small.en-fp16",
            revision: "f8ff44ec66c4b1748fb2e3eb13b3b521a0bdfea8",
            downloadBytes: 487_146_244,
            parameterCount: 244_000_000,
            estimatedMemoryBytes: 1_073_741_824,
            languages: ["en"],
            curatedTier: nil,
            license: apacheLicense(
                repo: "mlx-community/whisper-small.en-fp16"
            ),
            validation: validationProvenance(
                revision: "f8ff44ec66c4b1748fb2e3eb13b3b521a0bdfea8"
            )
        ),
        ModelSpec(
            id: "whisper-large-v3-turbo",
            displayName: "Whisper Large v3 Turbo",
            description: "High-accuracy multilingual transcription.",
            engine: .whisper,
            engineID: "mlx-community/whisper-large-v3-turbo",
            revision: "a4aaeec0636e6fef84abdcbe3544cb2bf7e9f6fb",
            downloadBytes: 1_620_545_059,
            parameterCount: 809_000_000,
            estimatedMemoryBytes: 2_684_354_560,
            languages: [
                "en", "zh", "de", "es", "ru", "ko", "fr", "ja", "pt",
                "tr", "pl", "ca", "nl", "ar", "sv", "it", "id", "hi",
                "fi", "vi", "he", "uk", "el", "ms", "cs", "ro", "da",
                "hu", "ta", "no", "th", "ur", "hr", "bg", "lt", "la",
                "mi", "ml", "cy", "sk", "te", "fa", "lv", "bn", "sr",
                "az", "sl", "kn", "et", "mk", "br", "eu", "is", "hy",
                "ne", "mn", "bs", "kk", "sq", "sw", "gl", "mr", "pa",
                "si", "km", "sn", "yo", "so", "af", "oc", "ka", "be",
                "tg", "sd", "gu", "am", "yi", "lo", "uz", "fo", "ht",
                "ps", "tk", "nn", "mt", "sa", "lb", "my", "bo", "tl",
                "mg", "as", "tt", "haw", "ln", "ha", "ba", "jw", "su",
                "yue",
            ],
            curatedTier: nil,
            license: ModelLicense(
                identifier: nil,
                sourceURL: licenseURL(
                    repo: "mlx-community/whisper-large-v3-turbo"
                ),
                attributionRequired: false,
                noticeRequired: true
            ),
            validation: validationProvenance(
                revision: "a4aaeec0636e6fef84abdcbe3544cb2bf7e9f6fb"
            )
        ),
        ModelSpec(
            id: "cohere-transcribe-4bit",
            displayName: "Cohere Transcribe (4-bit)",
            description: "Compact English transcription with 4-bit weights.",
            engine: .cohereTranscribe,
            engineID: "beshkenadze/cohere-transcribe-03-2026-mlx-4bit",
            revision: "104bc4391b5b1a12b040859793d7148525e1a08c",
            downloadBytes: 1_507_839_349,
            parameterCount: 2_000_000_000,
            estimatedMemoryBytes: 2_100_000_000,
            // Otis currently uses Cohere's runtime default, which is English.
            languages: ["en"],
            curatedTier: nil,
            license: apacheLicense(
                repo: "beshkenadze/cohere-transcribe-03-2026-mlx-4bit"
            ),
            validation: validationProvenance(
                revision: "104bc4391b5b1a12b040859793d7148525e1a08c"
            )
        ),
        ModelSpec(
            id: "bark-3.0-clean-4bit",
            displayName: "Underdog Bark 3.0 Clean (4-bit)",
            description: "Clean English transcription without fillers.",
            engine: .parakeet,
            engineID: "ConwayResearch/Underdog-Bark-3.0-Clean",
            revision: "6d34ed8639b2b9a33e764acf06748519bbb950cf",
            downloadBytes: 180_204_687,
            parameterCount: 600_000_000,
            estimatedMemoryBytes: 1_100_000_000,
            languages: ["en"],
            curatedTier: nil,
            license: ModelLicense(
                identifier: "CC-BY-4.0",
                sourceURL: licenseURL(
                    repo: "ConwayResearch/Underdog-Bark-3.0-Clean"
                ),
                attributionRequired: true,
                noticeRequired: true,
                notice: underdogBarkCleanNotice
            ),
            validation: validationProvenance(
                revision: "6d34ed8639b2b9a33e764acf06748519bbb950cf"
            ),
            supportsVerbatim: false
        ),
    ]

    static let curated = all.filter { $0.curatedTier != nil }
    static let other = all.filter { $0.curatedTier == nil }

    static var defaultSelection: ModelSpec {
        curated.first {
            $0.curatedTier == .small
        }!
    }

    static func defaultSelection(
        physicalMemoryBytes: UInt64
    ) -> ModelSpec {
        let gibibyte: UInt64 = 1 << 30
        let tier: CuratedTier
        if physicalMemoryBytes < 16 * gibibyte {
            tier = .small
        } else if physicalMemoryBytes < 32 * gibibyte {
            tier = .medium
        } else {
            tier = .large
        }
        return curated.first { $0.curatedTier == tier }!
    }

    static func find(_ id: String) -> ModelSpec? {
        all.first { $0.id == id }
    }

    /// NOTICE from the pinned Underdog revision, verbatim.
    private static let underdogBarkCleanNotice = """
        Underdog Bark 3.0 Clean (ConwayResearch/Underdog-Bark-3.0-Clean), \
        part of the Bark 3.0 family

        This model derives from:

          nvidia/parakeet-tdt-0.6b-v3, (c) NVIDIA Corporation, CC-BY-4.0
            https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3
          moondream/parakeet-ultra, (c) Moondream, CC-BY-4.0
            https://huggingface.co/moondream/parakeet-ultra

        License: https://creativecommons.org/licenses/by/4.0/

        Changes: post-trained and compressed by Conway Research. The \
        FastConformer encoder architecture, TDT decoder,
        tokenizer and feature-extractor configuration derive from the \
        models above and remain under CC-BY-4.0.
        """

    private static func validationProvenance(
        revision: String
    ) -> ValidationRecord {
        ValidationRecord(
            modelRevision: revision,
            dependencyRevision: dependencyRevision,
            protocolRevision: nil,
            validatedAt: nil
        )
    }

    private static func apacheLicense(
        repo: String
    ) -> ModelLicense {
        ModelLicense(
            identifier: "Apache-2.0",
            sourceURL: licenseURL(repo: repo),
            attributionRequired: true,
            noticeRequired: true
        )
    }

    private static func licenseURL(repo: String) -> URL {
        URL(string: "https://huggingface.co/\(repo)")!
    }
}
