import AppKit

// `Desk --self-test` runs the generated tools against windows that are never on screen.
// Run it with ERGON_CATALOG_DIR set to a scratch folder: like any launch of an Ergon app, it
// registers itself in the catalog before this line is reached.
if CommandLine.arguments.contains("--self-test") { SelfTest.start() }
DeskApp.main()
