// swift-tools-version:6.1
import PackageDescription

let package = Package(
    name: "otis",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(
            url: "https://github.com/Blaizzy/mlx-audio-swift",
            exact: "0.1.3"
        ),
        .package(
            url: "https://github.com/sparkle-project/Sparkle",
            exact: "2.9.6"
        ),
        // The Xet trait enables chunked parallel downloads (measured ~15x
        // faster than single-connection LFS against the HF CDN) at the cost
        // of ~16 MB of binary (swift-nio + AsyncHTTPClient).
        .package(
            url: "https://github.com/huggingface/swift-huggingface.git",
            from: "0.9.0",
            traits: ["Xet"]
        ),
        .package(
            url: "https://github.com/SimplyDanny/SwiftLintPlugins",
            from: "0.65.0"
        ),
    ],
    targets: [
        // Tiny ObjC shim: Swift cannot catch NSException. Used to wrap
        // AVAudioInputNode.installTap, which raises on a format race.
        .target(name: "OtisObjC"),
        .executableTarget(
            name: "otis",
            dependencies: [
                "OtisObjC",
                .product(name: "Sparkle", package: "Sparkle"),
                .product(name: "MLXAudioSTT", package: "mlx-audio-swift"),
                .product(name: "MLXAudioVAD", package: "mlx-audio-swift"),
                .product(name: "MLXAudioCore", package: "mlx-audio-swift"),
                .product(
                    name: "HuggingFace",
                    package: "swift-huggingface"
                ),
            ],
            // Tools 6.1 defaults to the Swift 6 language mode; the codebase
            // is written against 5 (assumeIsolated + @unchecked Sendable
            // patterns), so pin it until a deliberate migration.
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-rpath",
                    "-Xlinker", "@executable_path/../Frameworks",
                ]),
            ],
            plugins: [
                .plugin(
                    name: "SwiftLintBuildToolPlugin",
                    package: "SwiftLintPlugins"
                ),
            ]
        ),
        .testTarget(
            name: "otisTests",
            dependencies: ["otis", "OtisObjC"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
