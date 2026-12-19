import AppKit

// `Panes --self-test` runs the generated tools against the app's real windows, which are never
// visible. Run it with ERGON_CATALOG_DIR set to a scratch folder.
if CommandLine.arguments.contains("--self-test") { SelfTest.install() }
PanesApp.main()
