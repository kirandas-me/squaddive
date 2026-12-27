// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "SquadDive",
    platforms: [.macOS(.v14)],
    dependencies: [
        // On-device speech recognition (Parakeet TDT v3 on the Neural Engine).
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.5"),
    ],
    targets: [
        // Vendored from github.com/Jakubantalik/Libraries.dev (MIT): pure SwiftUI, no Metal.
        .target(name: "ThinkingOrbsKit", path: "Vendor/ThinkingOrbsKit", exclude: ["LICENSE"]),
        .executableTarget(
            name: "SquadDive",
            dependencies: ["ThinkingOrbsKit", .product(name: "FluidAudio", package: "FluidAudio")],
            path: "Sources/SquadDive",
            linkerSettings: [.linkedFramework("Carbon"), .linkedFramework("ScreenCaptureKit"), .linkedFramework("OSAKit"), .linkedFramework("AVFoundation"), .linkedFramework("CoreAudio")]
        ),
        // The process Qwen3 speech recognition runs in (see Voice/QwenHearing.swift). It loads the downloaded library itself.
        .executableTarget(name: "squaddive-speech", path: "Sources/SpeechHelper", cSettings: [.headerSearchPath("../../Vendor/SherpaOnnx/include")]),
        // Unit tests (Swift Testing): `swift test`. No permissions, network or model calls needed.
        .testTarget(name: "SquadDiveTests", dependencies: ["SquadDive"], path: "Tests/SquadDiveTests", exclude: ["Fixtures"]),
    ]
)
