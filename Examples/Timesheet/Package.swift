// swift-tools-version: 6.1
import PackageDescription

// A small Mac app with no Ergon code. The quickstart starts here.
let package = Package(
    name: "Timesheet",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Timesheet")
    ]
)
