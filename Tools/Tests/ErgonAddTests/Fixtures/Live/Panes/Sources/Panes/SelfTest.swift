import AppKit
import ErgonMCP
import SwiftUI

/// `Panes --self-test`: the app runs with its real SwiftUI lifecycle, opens a second window from
/// its own File menu, and calls the generated tools the way a client does. The windows are
/// transparent, the app has no Dock icon and is never the active app, which is also how an app
/// looks to Ergon while the user is typing in an AI client. Exits with the number of failed checks.
@MainActor
enum SelfTest {
    private static var failures = 0
    private static var whileAsking: @MainActor () async -> Void = {}
    private static var server: MCPServer!
    private static var nextID = 1
    private static var observers: [any NSObjectProtocol] = []

    nonisolated static func install() {
        MainActor.assumeIsolated {
            setvbuf(stdout, nil, _IOLBF, 0)
            NSApplication.shared.setActivationPolicy(.accessory)
            // Every window SwiftUI makes is made invisible before it is drawn.
            observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    for window in NSApp.windows where window.alphaValue != 0 {
                        window.alphaValue = 0
                        window.ignoresMouseEvents = true
                    }
                }
            })
            observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    _ = Task { @MainActor in
                        await run()
                        print(failures == 0 ? "self-test passed" : "self-test failed: \(failures)")
                        exit(failures == 0 ? 0 : 1)
                    }
                }
            })
            // Never left running.
            DispatchQueue.main.asyncAfter(deadline: .now() + 90) {
                print("self-test failed: timed out")
                exit(2)
            }
        }
    }

    private static var boards: [NSWindow] { NSApp.windows.filter { $0.canBecomeMain && $0.isVisible } }

    private static func wait(_ what: String, _ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<600 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        if !condition() { check(what, false, "windows: \(NSApp.windows.map { "\($0.title) main:\($0.canBecomeMain) visible:\($0.isVisible)" })") }
        return condition()
    }

    /// Brings `window` to the front and waits until the window order has said so for a while.
    /// The app is not active, so it has no main or key window and "front" is the window order.
    private static func front(_ window: NSWindow) async {
        var steady = 0
        for _ in 0..<600 {
            if NSApp.orderedWindows.first(where: \.canBecomeMain) === window {
                steady += 1
                if steady == 16 { return }
            } else {
                steady = 0
                window.orderFrontRegardless()
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        print("note: the window order never settled")
    }

    private static func check(_ name: String, _ passed: Bool, _ detail: @autoclosure () -> String = "") {
        print((passed ? "ok   " : "FAIL ") + name + (passed ? "" : "  " + detail().replacingOccurrences(of: "\n", with: "\\n")))
        if !passed { failures += 1 }
    }

    private static func call(_ tool: String, arguments: String = "{}") async -> (text: String, code: String?) {
        nextID += 1
        let line = await server.handle(#"{"jsonrpc":"2.0","id":\#(nextID),"method":"tools/call","params":{"name":"\#(tool)","arguments":\#(arguments)}}"#)
        guard case .object(let response)? = line.flatMap(JSONValue.init(jsonString:)), case .object(let result)? = response["result"],
            case .array(let content)? = result["content"], case .object(let first)? = content.first
        else { return (line ?? "", "no_result") }
        var code: String?
        if case .object(let meta)? = result["_meta"], case .object(let error)? = meta["dev.ergon/error"] { code = error["code"]?.stringValue }
        return (first["text"]?.stringValue ?? "", code)
    }

    private static func write(_ tool: String, arguments: String = "{}", whileAsking change: @escaping @MainActor () async -> Void = {}) async -> (text: String, code: String?) {
        whileAsking = change
        defer { whileAsking = {} }
        return await call(tool, arguments: arguments)
    }

    private static func run() async {
        do {
            server = try MCPServer(
                name: "Panes", actions: ErgonActions.all, exposing: ErgonActions.reads, allowingWrites: ErgonActions.writes,
                receiptsURL: URL.temporaryDirectory.appending(path: "panes-self-test-\(UUID()).jsonl")
            ) { _ in
                await whileAsking()
                return true
            }
        } catch {
            return check("server starts", false, "\(error)")
        }
        // The scenarios call faster than any client would. The call limit has its own tests.
        server.limits.reads = nil
        server.limits.writes = nil
        _ = await server.handle(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"self-test","version":"1"}}}"#)
        _ = await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)

        // The scene opens its first window by itself, and File > New opens another.
        guard await wait("the window group opens a window", { boards.count == 1 }) else { return }
        check("the app is in the background, as it is while the user types in an AI client", !NSApp.isActive)
        let first = boards[0]
        let fileMenu = NSApp.mainMenu?.items.first { $0.title == "File" }?.submenu
        guard let new = fileMenu?.items.first(where: { $0.title.hasPrefix("New") && $0.action != nil }) else {
            return check("File > New is in the menu", false, "\(fileMenu?.items.map(\.title) ?? [])")
        }
        NSApp.sendAction(new.action!, to: new.target, from: new)
        guard await wait("File > New opens a second window", { boards.count == 2 }) else { return }
        let second = boards.first { $0 !== first }!

        // Each window has a model of its own, and the one in front is the one a call means.
        await front(second)
        var result = await write("addCard", arguments: #"{"title":"only in the second"}"#)
        check("@Observable in @State: an approved write changes the front window's model", result.code == nil, result.text)
        result = await call("cardTitles")
        check("@Observable in @State: a read sees the front window's model", result.text.contains("only in the second"), result.text)
        await front(first)
        result = await call("cardTitles")
        check("@Observable in @State: the other window has its own", result.text.contains("Plan") && !result.text.contains("only in the second"), result.text)

        result = await write("addEntry", arguments: #"{"text":"first window"}"#)
        check("ObservableObject in @StateObject: an approved write changes the front window's object", result.code == nil, result.text)
        result = await call("entryCount")
        check("ObservableObject in @StateObject: a read sees it", result.text == "2", result.text)
        await front(second)
        result = await call("entryCount")
        check("ObservableObject in @StateObject: the other window has its own", result.text == "1", result.text)

        // The user clicks the other window while the prompt is open.
        result = await write("addCard", arguments: #"{"title":"never"}"#) { await front(first) }
        check("another window in front while asking: nothing is written", result.code == "context_changed", result.text)
        result = await call("cardTitles")
        check("another window in front while asking: the first window is unchanged", !result.text.contains("never"), result.text)
        await front(second)
        result = await call("cardTitles")
        check("another window in front while asking: the second window is unchanged", !result.text.contains("never"), result.text)

        // SwiftUI gives focused values to the active app only. Here they are empty, the menu
        // command that follows them is turned off, and the tools above still found each model.
        check("focused values: the menu was built", FocusProbe.evaluations > 0)
        check("focused values: empty while the app is in the background", FocusProbe.focused == nil)
        result = await write("addSampleCard")
        check("a SwiftUI command that follows focus says the app has to be in front", result.code == "command_unavailable" && result.text.contains("in front"), result.text)

        // A closed window takes its model with it.
        second.close()
        guard await wait("the second window closes", { boards.count == 1 }) else { return }
        result = await call("cardTitles")
        check("a window closed: the remaining window's model answers", result.code == nil && !result.text.contains("only in the second"), result.text)
        first.close()
        guard await wait("the first window closes", { boards.isEmpty }) else { return }
        result = await call("cardTitles")
        check("no window: a read says so", result.code != nil && result.text.contains("Open one first"), result.text)
    }
}
