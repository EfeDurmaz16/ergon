// swift-tools-version:6.0
import PackageDescription
let package = Package(name: "NotesDemo", platforms: [.macOS(.v14)], dependencies: [
                                                                        .package(path: "$ERGON"),
                                                                    ],
                                                                    targets: [.executableTarget(name: "NotesDemo", dependencies: [.product(name: "ErgonMCP", package: "ergon-clients")])])
