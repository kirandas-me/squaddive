// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Friday",
    platforms: [.macOS(.v14)],
    targets: [
        // Vendored from github.com/Jakubantalik/Libraries.dev (MIT): pure SwiftUI, no Metal.
        .target(name: "ThinkingOrbsKit", path: "Vendor/ThinkingOrbsKit", exclude: ["LICENSE"]),
        .executableTarget(
            name: "Friday",
            dependencies: ["ThinkingOrbsKit"],
            path: "Sources/Friday",
            linkerSettings: [.linkedFramework("Carbon"), .linkedFramework("ScreenCaptureKit"), .linkedFramework("OSAKit")]
        ),
    ]
)
