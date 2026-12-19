// swift-tools-version: 6.1
import PackageDescription

// scripts/deployment-check.sh sets the macOS version and the language mode of a copy.
let package = Package(
    name: "Floor",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Floor")
    ],
    swiftLanguageModes: [.v6]
)
