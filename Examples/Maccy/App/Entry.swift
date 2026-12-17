import ServeShim

@main
enum Entry {
    static func main() {
        ErgonEntry.serveIfRequested(name: "maccy", reads: [ClipboardActions.getItem]) {
            #if DEBUG
            if AppDelegate.isTesting { SyntheticHistory.seed() }
            #endif
            try await History.shared.load()
            return [try ClipboardActions.get()]
        }
        MaccyApp.main()
    }
}
