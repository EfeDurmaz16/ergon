// swift-tools-version: 6.1
import PackageDescription

// The document showcase: a plain text editor whose menu commands AI clients can ask for.
let package = Package(
    name: "Sheaf",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(name: "ergon", path: "../.."),
    ],
    targets: [
        .executableTarget(name: "Sheaf", dependencies: [.product(name: "ErgonMCP", package: "ergon"),
                .product(name: "ErgonAccess", package: "ergon")])
    ]
)
