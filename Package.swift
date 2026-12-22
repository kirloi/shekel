// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Shekel",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ShekelKit"),
        .executableTarget(name: "Shekel", dependencies: ["ShekelKit"]),
        .testTarget(name: "ShekelKitTests", dependencies: ["ShekelKit"]),
    ],
    swiftLanguageModes: [.v5]
)
