// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "LimitLensFloat", platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Lens"),
        .testTarget(name: "FloatTests", dependencies: ["Lens"])
    ]
)
