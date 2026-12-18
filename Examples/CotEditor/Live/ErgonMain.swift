//
//  ErgonMain.swift
//
//  Ergon live demo for CotEditor. Not part of upstream CotEditor.
//
//  Replaces the synthesized @main of AppDelegate. `CotEditor mcp` relays an AI client to the
//  running app; any other launch starts CotEditor as usual and opens the live socket.
//

import AppKit
import ErgonBridge

@main
@MainActor enum ErgonMain {
    
    static func main() {
        
        MCPServer.serveIfRequested(
            name: ErgonEditor.name,
            actions: ErgonEditor.tools,
            reads: ErgonEditor.reads,
            writes: ErgonEditor.writes,
            receiptContent: .digests,
            liveSocket: ErgonEditor.name,
            whenAppIsClosed: .refuse
        )
        
        let observer = NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ErgonEditor.start() }
        }
        _ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv)
        NotificationCenter.default.removeObserver(observer)
    }
}
