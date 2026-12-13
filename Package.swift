// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "Ergon",
    platforms: [.iOS("26.1"), .macOS("26.0")],
    products: [
        .library(name: "Ergon", targets: ["Ergon"]),
        .library(name: "ErgonTools", targets: ["ErgonTools"]),
        .library(name: "ErgonUI", targets: ["ErgonUI"]),
        .library(name: "ErgonMCP", targets: ["ErgonMCP"]),
        .executable(name: "ErgonShelf", targets: ["ErgonShelf"]),
        .executable(name: "ErgonPlayground", targets: ["ErgonPlayground"]),
        .executable(name: "ErgonMCPServer", targets: ["ErgonMCPServer"]),
    ],
    targets: [
        .target(name: "Ergon"),
        // Service descriptors ship as JSON, not as Swift: a remote service is
        // data, and bundling it as a resource is the first step toward one
        // arriving at runtime.
        .target(
            name: "ErgonTools", dependencies: ["Ergon"],
            resources: [.process("Services")]),
        .target(name: "ErgonUI", dependencies: ["Ergon"]),
        .target(name: "ErgonMCP", dependencies: ["Ergon"]),
        .target(name: "ErgonPlaygroundKit", dependencies: ["Ergon"]),
        .executableTarget(name: "ErgonShelf", dependencies: ["Ergon", "ErgonMCP"]),
        .executableTarget(name: "ErgonPlayground", dependencies: ["Ergon", "ErgonTools", "ErgonPlaygroundKit"]),
        .executableTarget(name: "ErgonMCPServer", dependencies: ["Ergon", "ErgonMCP", "ErgonPlaygroundKit"]),
        .testTarget(name: "ErgonTests", dependencies: ["Ergon", "ErgonTools", "ErgonUI"]),
        .testTarget(name: "ErgonMCPTests", dependencies: ["Ergon", "ErgonMCP"]),
        .testTarget(name: "ErgonPlaygroundTests", dependencies: ["Ergon", "ErgonTools", "ErgonPlaygroundKit"]),
    ]
)
