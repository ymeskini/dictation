// swift-tools-version: 6.0
import PackageDescription

// The Rust engine is built separately (scripts/build-engine.sh) into
// Vendor/tinyasr/target/release/libtinyasr.a and linked statically here.
let package = Package(
    name: "Dictation",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "Dictation", targets: ["DictationApp"]),
        .executable(name: "dictation-cli", targets: ["dictation-cli"]),
    ],
    targets: [
        // C headers of libtinyasr.a (tinyasr.h + tinylid.h).
        .target(
            name: "CTinyASR",
            path: "Sources/CTinyASR",
            linkerSettings: [
                .unsafeFlags(["-L", "Vendor/tinyasr/target/release"]),
                .linkedLibrary("tinyasr"),
            ]
        ),
        // Speech engine: model loading, streaming sessions, language ID, mic capture.
        .target(
            name: "DictationCore",
            dependencies: ["CTinyASR"],
            path: "Sources/DictationCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // macOS integration: global hotkey, text insertion, permissions, sounds, login item.
        .target(
            name: "SystemKit",
            path: "Sources/SystemKit",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // Menu bar app: coordinator, HUD overlay, settings, onboarding, history.
        .executableTarget(
            name: "DictationApp",
            dependencies: ["DictationCore", "SystemKit"],
            path: "Sources/DictationApp",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // Headless tool: transcribe a WAV file or the live microphone from the terminal.
        .executableTarget(
            name: "dictation-cli",
            dependencies: ["DictationCore"],
            path: "Sources/dictation-cli",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "DictationCoreTests",
            dependencies: ["DictationCore"],
            path: "Tests/DictationCoreTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "SystemKitTests",
            dependencies: ["SystemKit"],
            path: "Tests/SystemKitTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
