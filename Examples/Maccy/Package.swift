// swift-tools-version: 6.2
import PackageDescription

// build.sh extracts the original Maccy sources into .build/MaccySources, applies
// entry.patch and copies App/ and Fixture/ next to them. Dependency versions match
// Maccy's own Package.resolved at the pinned revision.
let package = Package(
    name: "MaccyErgon",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(name: "Ergon", path: "../.."),
        .package(url: "https://github.com/sindresorhus/Defaults", exact: "9.0.9"),
        .package(url: "https://github.com/krisk/fuse-swift", exact: "1.4.0"),
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", exact: "3.1.0"),
        .package(url: "https://github.com/sindresorhus/LaunchAtLogin-Modern", exact: "1.1.0"),
        .package(url: "https://github.com/Clipy/Sauce", exact: "2.5.2"),
        .package(url: "https://github.com/sindresorhus/Settings.git", exact: "3.1.2"),
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.0"),
        .package(url: "https://github.com/apple/swift-log", exact: "1.15.1"),
        .package(url: "https://github.com/thii/SwiftHEXColors", exact: "1.4.1"),
    ],
    targets: [
        // Stand-in for the planned ErgonMCP.serveIfRequested. Delete once core ships it.
        .target(
            name: "ServeShim",
            dependencies: [.product(name: "Ergon", package: "Ergon"), .product(name: "ErgonMCP", package: "Ergon")],
            path: "Shim"),
        .executableTarget(
            name: "Maccy",
            dependencies: [
                "ServeShim",
                .product(name: "Ergon", package: "Ergon"),
                .product(name: "Defaults", package: "Defaults"),
                .product(name: "Fuse", package: "fuse-swift"),
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts"),
                .product(name: "LaunchAtLogin", package: "LaunchAtLogin-Modern"),
                .product(name: "Sauce", package: "Sauce"),
                .product(name: "Settings", package: "Settings"),
                .product(name: "Sparkle", package: "Sparkle"),
                .product(name: "Logging", package: "swift-log"),
                .product(name: "SwiftHEXColors", package: "SwiftHEXColors"),
            ],
            path: ".build/MaccySources",
            // Maccy's Xcode target: Swift 6, MainActor default isolation, approachable concurrency.
            swiftSettings: [
                .defaultIsolation(MainActor.self),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .enableUpcomingFeature("InferIsolatedConformances"),
            ]),
    ]
)
