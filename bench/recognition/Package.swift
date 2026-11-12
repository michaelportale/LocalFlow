// swift-tools-version: 6.2
import PackageDescription

// Benchmark-only harness. Build products go to local-data/bench/recognition-build via --scratch-path.
let package = Package(
    name: "recognition-replay",
    platforms: [.macOS(.v26)],
    dependencies: [
        // Pinned exactly. Traits disabled: ASR only (no TTS, diarizer, or NeMo text normalization).
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.2", traits: []),
    ],
    targets: [
        .executableTarget(
            name: "recognition-replay",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            path: "Sources/recognition-replay",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.linkedFramework("Speech"), .linkedFramework("AVFoundation")]
        ),
    ]
)
