// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "Ergon",
    // The text Ergon shows a person is in Sources/ErgonCore/Resources/Localizable.xcstrings.
    defaultLocalization: "en",
    // The model-free core and the MCP server run on macOS 13. The settings pane
    // (ErgonAccess) is marked available from macOS 14, for Observation. Everything
    // that drives FoundationModels is marked available from macOS 26 and iOS 26.1.
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [
        .library(name: "ErgonCore", targets: ["ErgonCore"]),
        .library(name: "Ergon", targets: ["Ergon"]),
        .library(name: "ErgonTools", targets: ["ErgonTools"]),
        .library(name: "ErgonUI", targets: ["ErgonUI"]),
        .library(name: "ErgonMCP", targets: ["ErgonMCP"]),
        .library(name: "ErgonAccess", targets: ["ErgonAccess"]),
        .library(name: "ErgonClient", targets: ["ErgonClient"]),
        .executable(name: "ErgonShelf", targets: ["ErgonShelf"]),
        .executable(name: "ErgonPlayground", targets: ["ErgonPlayground"]),
        .executable(name: "ErgonMCPServer", targets: ["ErgonMCPServer"]),
    ],
    targets: [
        // No FoundationModels here. ErgonCoreTests fails if one is imported.
        .target(name: "ErgonCore", resources: [.process("Resources")]),
        .target(name: "Ergon", dependencies: ["ErgonCore"]),
        // Service descriptors ship as JSON, not as Swift: a remote service is
        // data, and bundling it as a resource is the first step toward one
        // arriving at runtime.
        .target(
            name: "ErgonTools", dependencies: ["Ergon"],
            resources: [.process("Services")]),
        .target(name: "ErgonUI", dependencies: ["Ergon"]),
        .target(name: "ErgonMCP", dependencies: ["ErgonCore"]),
        // The settings pane for the person using the app. SwiftUI, macOS 14 (marked), no model.
        .target(name: "ErgonAccess", dependencies: ["ErgonCore", "ErgonMCP"]),
        // For AI client developers: the catalog entry as typed Swift. Foundation only;
        // ErgonClientTests fails if it imports anything else.
        .target(name: "ErgonClient"),
        .target(name: "ErgonPlaygroundKit", dependencies: ["Ergon"]),
        .executableTarget(name: "ErgonShelf", dependencies: ["Ergon", "ErgonMCP"]),
        .executableTarget(name: "ErgonPlayground", dependencies: ["Ergon", "ErgonTools", "ErgonPlaygroundKit"]),
        .executableTarget(name: "ErgonMCPServer", dependencies: ["Ergon", "ErgonMCP", "ErgonPlaygroundKit"]),
        .testTarget(name: "ErgonCoreTests", dependencies: ["ErgonCore", "ErgonMCP"]),
        .testTarget(name: "ErgonTests", dependencies: ["Ergon", "ErgonTools", "ErgonUI"]),
        // Started by EntryPathTests. Not a product.
        .executableTarget(name: "ErgonEntryFixture", dependencies: ["ErgonCore", "ErgonMCP"]),
        .testTarget(name: "ErgonMCPTests", dependencies: ["ErgonMCP", "ErgonEntryFixture"]),
        .testTarget(name: "ErgonAccessTests", dependencies: ["ErgonAccess", "ErgonCore", "ErgonMCP"]),
        .testTarget(name: "ErgonClientTests", dependencies: ["ErgonClient"]),
        .testTarget(name: "ErgonPlaygroundTests", dependencies: ["Ergon", "ErgonTools", "ErgonPlaygroundKit"]),
    ]
)
