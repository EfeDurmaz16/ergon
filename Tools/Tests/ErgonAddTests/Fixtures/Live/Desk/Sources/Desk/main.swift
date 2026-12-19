import AppKit

// `Desk --self-test` runs the generated tools against windows that are never on screen.
// Run it with ERGON_CATALOG_DIR set to a scratch folder: like any launch of an Ergon app, it
// registers itself in the catalog before this line is reached.
if CommandLine.arguments.contains("--self-test") { SelfTest.start() }
// `Desk --no-windows` is the running app with nothing on screen and no Dock icon, for tests of
// what `Desk mcp` reaches in it. It quits by itself.
if CommandLine.arguments.contains("--no-windows") {
    MainActor.assumeIsolated { deskSessionNotes = ["noted by the running app"] }
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    DispatchQueue.main.asyncAfter(deadline: .now() + 60) { exit(0) }
    app.run()
    exit(0)
}
DeskApp.main()
