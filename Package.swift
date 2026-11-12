// swift-tools-version: 6.2
import PackageDescription

// The app bundle is assembled by build.sh. FluidAudio is pinned exactly and built with its
// optional traits disabled: only ASR is used (no TTS, diarization, or text normalization).
let package = Package(
    name: "LocalFlow",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.2", traits: []),
    ],
    targets: [
        .executableTarget(
            name: "LocalFlow",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            path: "Sources",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("AppKit"), .linkedFramework("AVFoundation"), .linkedFramework("Speech"),
                .linkedFramework("Carbon"), .linkedFramework("ApplicationServices"),
            ]
        ),
    ]
)
