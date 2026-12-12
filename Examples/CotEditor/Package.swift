// swift-tools-version: 6.4
import PackageDescription

// build.sh extracts only the three upstream source targets this example uses.
let package = Package(
    name: "CotEditorTools",
    defaultLocalization: "en",
    platforms: [.macOS(.v26)],
    dependencies: [.package(name: "Ergon", path: "../..")],
    targets: [
        .target(name: "StringUtils", path: ".build/EditorCore/StringUtils"),
        .target(name: "ValueRange", path: ".build/EditorCore/ValueRange"),
        .target(
            name: "LineEnding", dependencies: ["StringUtils", "ValueRange"],
            path: ".build/EditorCore/LineEnding"),
        .executableTarget(
            name: "CotEditorTools",
            dependencies: [
                "StringUtils", "LineEnding", .product(name: "Ergon", package: "Ergon"),
                .product(name: "ErgonMCP", package: "Ergon"),
            ], path: "Host"),
    ]
)
