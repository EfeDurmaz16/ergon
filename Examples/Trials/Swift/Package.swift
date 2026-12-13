// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "ApplicationTrials",
    platforms: [.macOS("26.0")],
    dependencies: [.package(name: "Ergon", path: "../../..")],
    targets: ["CotEditor", "IINA", "Maccy", "Rectangle"].map { app in
        .executableTarget(
            name: app,
            dependencies: [.product(name: "Ergon", package: "Ergon"), .product(name: "ErgonMCP", package: "Ergon")],
            path: ".build/Trials/" + app,
            sources: ["Host.swift", "Upstream.swift"],
            swiftSettings: [.define(app), .swiftLanguageMode(app == "IINA" ? .v5 : .v6)])
    })
