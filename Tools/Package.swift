// swift-tools-version: 6.0
// The Ergon developer CLI. This is a separate package from the Ergon library so that
// apps which depend on Ergon never resolve or build swift-syntax.
import PackageDescription

let package = Package(
    name: "ErgonTools",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "ergon", targets: ["ergon"]),
        .executable(name: "ergon-bar", targets: ["ergon-bar"]),
        .library(name: "ErgonScan", targets: ["ErgonScan"]),
        .library(name: "ErgonAdd", targets: ["ErgonAdd"]),
        .library(name: "ErgonVerify", targets: ["ErgonVerify"]),
        .library(name: "ErgonCatalog", targets: ["ErgonCatalog"]),
        .library(name: "ErgonLog", targets: ["ErgonLog"]),
    ],
    dependencies: [
        // 604.x is the swift-syntax line for the Swift 6.4 toolchain.
        .package(url: "https://github.com/swiftlang/swift-syntax.git", from: "604.0.0"),
        // Reads and writes project.pbxproj for Xcode apps. CLI only, like swift-syntax.
        .package(url: "https://github.com/tuist/XcodeProj.git", .upToNextMinor(from: "9.17.8")),
    ],
    targets: [
        .target(
            name: "ErgonScan",
            dependencies: [
                .product(name: "SwiftSyntax", package: "swift-syntax"),
                .product(name: "SwiftParser", package: "swift-syntax"),
            ]
        ),
        .target(
            name: "ErgonAdd",
            dependencies: [
                "ErgonScan",
                "ErgonVerify",
                .product(name: "SwiftSyntax", package: "swift-syntax"),
                .product(name: "SwiftParser", package: "swift-syntax"),
                .product(name: "XcodeProj", package: "XcodeProj"),
            ]
        ),
        .target(name: "ErgonVerify"),
        // The local catalog and its MCP aggregator. No swift-syntax.
        .target(name: "ErgonCatalog", dependencies: ["ErgonVerify"]),
        // Client config edits, `ergon doctor` checks and .mcpb bundles.
        .target(name: "ErgonConnect", dependencies: ["ErgonAdd", "ErgonVerify", "ErgonCatalog", "ErgonMark", "ErgonScan"]),
        // `// @ErgonAction(...)` marks in source, joined with scan candidates. Foundation only.
        .target(name: "ErgonMark", dependencies: ["ErgonScan"]),
        // `ergon ci init`: the workflow that keeps an adopted app verified.
        .target(name: "ErgonCI", dependencies: ["ErgonAdd", "ErgonScan"]),
        // Reads an app's receipt log for `ergon log`. Foundation and CryptoKit only.
        .target(name: "ErgonLog"),
        // The menu bar app's model: catalog files and receipts in, allow/revoke/pause out. No UI.
        .target(name: "ErgonBarKit", dependencies: ["ErgonCatalog", "ErgonLog"]),
        // The menu bar app's SwiftUI views, kept out of the executable so tests can render them offscreen.
        .target(name: "ErgonBarUI", dependencies: ["ErgonBarKit"]),
        // The menu bar app itself: one MenuBarExtra around ErgonBarUI.
        .executableTarget(name: "ergon-bar", dependencies: ["ErgonBarKit", "ErgonBarUI"]),
        // Opt-in model help: description drafts and the tool selection check, through the
        // developer's own Codex or Claude Code command line login. Foundation only.
        .target(name: "ErgonDescribe", dependencies: ["ErgonScan"]),
        .executableTarget(
            name: "ergon",
            dependencies: ["ErgonScan", "ErgonAdd", "ErgonVerify", "ErgonCatalog", "ErgonConnect", "ErgonCI", "ErgonLog", "ErgonMark", "ErgonDescribe"]),
        // The command layer itself: per-command help, the scan table cap and the add summary.
        .testTarget(name: "ergonTests", dependencies: ["ergon", "ErgonScan", "ErgonAdd", "ErgonMark"]),
        .testTarget(name: "ErgonScanTests", dependencies: ["ErgonScan"]),
        .testTarget(name: "ErgonDescribeTests", dependencies: ["ErgonDescribe", "ErgonScan"]),
        .testTarget(name: "ErgonAddTests", dependencies: ["ErgonAdd", "ErgonScan", "ErgonVerify"], exclude: ["Fixtures"]),
        .testTarget(name: "ErgonVerifyTests", dependencies: ["ErgonVerify"], exclude: ["Fixtures"]),
        .testTarget(name: "ErgonConnectTests", dependencies: ["ErgonConnect", "ErgonAdd", "ErgonVerify", "ErgonCatalog"]),
        .testTarget(name: "ErgonCITests", dependencies: ["ErgonCI", "ErgonAdd"]),
        .testTarget(name: "ErgonCatalogTests", dependencies: ["ErgonCatalog", "ErgonVerify"], exclude: ["Fixtures"]),
        .testTarget(name: "ErgonMarkTests", dependencies: ["ErgonMark", "ErgonScan"]),
        .testTarget(name: "ErgonBarTests", dependencies: ["ErgonBarKit", "ErgonBarUI", "ErgonCatalog", "ErgonLog"]),
        .testTarget(name: "ErgonLogTests", dependencies: ["ErgonLog"], resources: [.copy("Fixtures")]),
    ]
)
