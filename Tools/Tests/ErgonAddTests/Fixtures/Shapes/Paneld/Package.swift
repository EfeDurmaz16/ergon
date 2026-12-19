// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "Paneld",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "PanelCore"),
        .executableTarget(name: "Paneld", dependencies: ["PanelCore"]),
        .executableTarget(name: "panelctl", dependencies: ["PanelCore"]),
    ]
)
