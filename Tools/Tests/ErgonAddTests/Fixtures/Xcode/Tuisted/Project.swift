import ProjectDescription

let project = Project(
    name: "Tuisted",
    targets: [
        .target(
            name: "Tuisted",
            destinations: .macOS,
            product: .app,
            bundleId: "dev.ergon.fixture.Tuisted",
            deploymentTargets: .macOS("14.0"),
            infoPlist: .default,
            sources: ["App/Sources/**"]
        ),
    ]
)
