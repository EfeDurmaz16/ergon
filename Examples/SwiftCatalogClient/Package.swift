// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "SwiftCatalogClient",
    platforms: [.macOS(.v14)],
    dependencies: [.package(name: "Ergon", path: "../..")],
    targets: [
        .executableTarget(name: "SwiftCatalogClient", dependencies: [.product(name: "ErgonClient", package: "Ergon")])
    ]
)
