// swift-tools-version:5.10
import PackageDescription
let package = Package(
  name: "SttSpike",
  platforms: [.macOS(.v14)],
  dependencies: [.package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.1.0")],
  targets: [.executableTarget(name: "SttSpike", dependencies: [.product(name: "FluidAudio", package: "FluidAudio")])]
)
