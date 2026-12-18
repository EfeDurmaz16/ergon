// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "Coverage",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(name: "ergon", path: "/private/tmp/ergon-npd514"),
    ],
    targets: [
        .executableTarget(name: "Coverage", dependencies: [.product(name: "ErgonMCP", package: "ergon")])
    ]
)
