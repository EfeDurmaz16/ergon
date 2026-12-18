// swift-tools-version:6.0
import PackageDescription
let package = Package(name: "ClipsDemo", platforms: [.macOS(.v14)], dependencies: [
                                                                        .package(path: "$ERGON"),
                                                                    ],
                                                                    targets: [.executableTarget(name: "ClipsDemo", dependencies: [.product(name: "ErgonMCP", package: "ergon-clients")])])
