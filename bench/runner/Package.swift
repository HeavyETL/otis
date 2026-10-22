// swift-tools-version:6.1
// Standalone benchmark runner; deliberately not part of the otis package so
// the app build and bundle are untouched. scripts/bench.sh copies otis's
// Package.resolved here before building so every transitive pin matches the
// app (a fresh resolve of mlx-audio-swift 0.1.3 does not compile).
import PackageDescription

let package = Package(
    name: "otis-bench",
    platforms: [.macOS(.v14)],
    dependencies: [
        // Keep identical to the otis Package.swift pins.
        .package(
            url: "https://github.com/Blaizzy/mlx-audio-swift",
            exact: "0.1.3"
        ),
        // HubCache for Whisper tokenizers, as MLXTranscriber uses.
        .package(
            url: "https://github.com/huggingface/swift-huggingface.git",
            exact: "0.9.0"
        ),
    ],
    targets: [
        .executableTarget(
            name: "otis-bench",
            dependencies: [
                .product(name: "MLXAudioSTT", package: "mlx-audio-swift"),
                .product(name: "MLXAudioCore", package: "mlx-audio-swift"),
                .product(name: "HuggingFace", package: "swift-huggingface"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // Pure-Swift .bark unpacker (no dependencies); see bench/UNPACK.md.
        .executableTarget(name: "bark-unpack"),
    ]
)
