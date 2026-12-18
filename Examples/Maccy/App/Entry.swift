import ErgonMCP

@main
enum Entry {
    static func main() {
        var arguments = CommandLine.arguments
        var name = "Maccy"
        #if DEBUG
        // Test only. Maccy's own flag keeps history in memory; `mcp` must not see it.
        if AppDelegate.isTesting {
            arguments.removeAll { $0 == "enable-testing" }
            name = "MaccyTesting"  // Keeps test receipts out of Maccy's own support folder.
            if arguments.dropFirst().first == "mcp" { SyntheticHistory.seed() }
        }
        #endif
        MCPServer.serveIfRequested(
            name: name, actions: ClipboardActions.all, reads: [ClipboardActions.getItem], arguments: arguments)
        MaccyApp.main()
    }
}
