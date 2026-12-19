import AppKit

#if DEBUG
// `Tiler --hidden` is the app without a menu bar item or a Dock icon, for tests. See HiddenRun.swift.
if CommandLine.arguments.contains("--hidden") { HiddenRun.start() }
#endif
let delegate = AppDelegate()
NSApplication.shared.delegate = delegate
NSApplication.shared.setActivationPolicy(.accessory)
NSApplication.shared.run()
