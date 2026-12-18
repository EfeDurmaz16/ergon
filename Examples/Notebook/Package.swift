// swift-tools-version: 6.1
import PackageDescription

// The showcase app: a small notes app that uses every part of Ergon together.
let package = Package(
    name: "Notebook",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(name: "ergon", path: "../.."),
    ],
    targets: [
        .executableTarget(name: "Notebook", dependencies: [.product(name: "ErgonMCP", package: "ergon"),
                .product(name: "ErgonAccess", package: "ergon")])
    ]
)
