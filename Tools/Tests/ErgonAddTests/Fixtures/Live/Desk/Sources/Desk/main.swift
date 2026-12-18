import AppKit

// `Desk --self-test` runs the generated tools against windows that are never on screen.
if CommandLine.arguments.contains("--self-test") { SelfTest.start() }
DeskApp.main()
