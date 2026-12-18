import AppKit
import ErgonMCP

/// `Sheaf --self-test`: calls every tool the way an AI client does and answers each approval
/// prompt in code. It shows how to test live writes without a person: the document window is
/// invisible and far off screen, the app has no Dock icon, and the process exits with 0 only
/// when every check passed. `check.sh` runs it.
@MainActor
enum SelfTest {
    private static var failures = 0
    private static var server: MCPServer!
    private static var nextID = 1
    /// The text of the last approval prompt, and what "the user" does and answers while it is up.
    private static var asked = ""
    private static var whileAsking: @MainActor () -> Void = {}
    private static var answer = true

    static func start() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            await run()
            print(failures == 0 ? "self-test passed" : "self-test failed: \(failures)")
            exit(failures == 0 ? 0 : 1)
        }
        // Not `app.run()`: the app never finishes launching, so it opens no socket for AI clients.
        // The test talks to its own server. Like any launch, this one still writes the app's
        // catalog entry, so run it through check.sh, which points the catalog at a scratch folder.
        _ = app
        RunLoop.main.run()
        exit(2)
    }

    private static func check(_ name: String, _ passed: Bool, _ detail: @autoclosure () -> String = "") {
        print((passed ? "ok   " : "FAIL ") + name + (passed ? "" : "  " + detail()))
        if !passed { failures += 1 }
    }

    /// One `tools/call`. Returns the text and the error code, if any.
    private static func call(_ tool: String, approve: Bool = true, whileAsking change: @escaping @MainActor () -> Void = {}) async -> (text: String, code: String?) {
        (answer, whileAsking, asked) = (approve, change, "")
        nextID += 1
        let line = await server.handle(#"{"jsonrpc":"2.0","id":\#(nextID),"method":"tools/call","params":{"name":"\#(tool)","arguments":{}}}"#)
        guard case .object(let response)? = line.flatMap(JSONValue.init(jsonString:)), case .object(let result)? = response["result"],
            case .array(let content)? = result["content"], case .object(let first)? = content.first
        else { return (line ?? "", "no_result") }
        var code: String?
        if case .object(let meta)? = result["_meta"], case .object(let error)? = meta["dev.ergon/error"] { code = error["code"]?.stringValue }
        return (first["text"]?.stringValue ?? "", code)
    }

    private static func run() async {
        do {
            server = try MCPServer(
                name: "Sheaf", actions: ErgonActions.all, exposing: ErgonActions.reads, allowingWrites: ErgonActions.writes,
                receiptsURL: URL.temporaryDirectory.appending(path: "sheaf-self-test-\(UUID()).jsonl")
            ) { approval in
                asked = approval.preview.detail
                whileAsking()
                return answer
            }
        } catch {
            return check("server starts", false, "\(error)")
        }
        // The self-test sends its writes back to back; the rate limit is for AI clients, not this check.
        server.limits = .unlimited
        _ = await server.handle(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"self-test","version":"1"}}}"#)
        _ = await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)

        var result = await call("wordCount")
        check("no document open: a read says so", result.code != nil && result.text.contains("Open one first"), result.text)
        result = await call("sortSelectedLines")
        check("no document open: a write says so and nobody is asked", result.code != nil && asked.isEmpty, result.text)

        let document = SheafDocument()
        let text = document.textView
        let window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = text
        document.addWindowController(NSWindowController(window: window))
        window.orderFrontRegardless()
        window.makeFirstResponder(text)
        defer { window.orderOut(nil) }

        func select(_ part: String) { text.setSelectedRange((text.string as NSString).range(of: part)) }

        text.string = "pear\napple\nplum\napple\n\nkeep this line\n"
        result = await call("wordCount")
        check("read: word count of the open document", result.text == "7", result.text)
        select("apple\nplum")
        result = await call("selectedText")
        check("read: the selection", result.text.contains("apple") && result.text.contains("plum") && !result.text.contains("pear"), result.text)

        select("pear\napple\nplum\napple")
        result = await call("removeDuplicateLines")
        check("write: approved, the repeated line is gone", result.code == nil && text.string == "pear\napple\nplum\n\nkeep this line\n", text.string.debugDescription)
        check("write: the prompt showed which line goes", asked.contains("1 line removed") && asked.contains("- apple"), asked)

        select("pear\napple\nplum")
        result = await call("sortSelectedLines", approve: false)
        check("write: denied, nothing changes", result.code == "denied" && text.string.hasPrefix("pear\napple\nplum\n"), result.text)
        check("write: the prompt showed the lines that go and come", asked.contains("- pear") && asked.contains("+ pear"), asked)

        result = await call("sortSelectedLines")
        check("write: approved, the lines are sorted and the rest is untouched", result.code == nil && text.string == "apple\npear\nplum\n\nkeep this line\n", text.string.debugDescription)

        select("keep")
        result = await call("uppercaseSelection") { select("line") }
        check("write: selection moved while asking, nothing is written", result.code == "context_changed" && text.string.hasSuffix("keep this line\n"), result.text)
        select("keep")
        result = await call("uppercaseSelection") { text.string = "apple\n\nkeep that line\n" }
        check("write: text edited while asking, nothing is written", result.code == "context_changed" && text.string == "apple\n\nkeep that line\n", result.text)

        // The lines above set the text directly, which undo does not know about. Start clean.
        text.undoManager?.removeAllActions()
        select("keep")
        result = await call("uppercaseSelection")
        check("write: approved on the selection only", result.code == nil && text.string == "apple\n\nKEEP that line\n", text.string.debugDescription)
        text.undoManager?.undo()
        check("undo puts the text back", text.string == "apple\n\nkeep that line\n", text.string.debugDescription)

        // scripts/render-doc-images.sh sets this, to keep a picture of the window for the docs.
        if let folder = ProcessInfo.processInfo.environment["ERGON_DOC_IMAGES"] {
            text.string = "pear\napple\nplum\napple\n\nkeep this line\n"
            select("pear\napple\nplum\napple")
            check("the window draws off screen", picture(of: text, titled: "groceries.txt", to: URL(filePath: folder).appending(path: "sheaf.png")))
        }
    }

    /// Draws a document window with this text view into a PNG. The window is never put on screen.
    private static func picture(of text: NSTextView, titled title: String, to url: URL) -> Bool {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 300))
        let window = NSWindow(contentRect: scroll.frame, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.title = title
        text.removeFromSuperview()
        text.frame = scroll.contentView.bounds
        text.autoresizingMask = [.width]
        scroll.documentView = text
        window.contentView = scroll
        defer { window.contentView = nil }
        guard let frame = window.contentView?.superview, let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { return false }
        frame.layoutSubtreeIfNeeded()
        frame.cacheDisplay(in: frame.bounds, to: bitmap)
        // The title bar is a material that an off-screen drawing leaves clear. Put the window color under it.
        let image = NSImage(size: frame.bounds.size)
        image.lockFocus()
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            NSBezierPath(roundedRect: frame.bounds, xRadius: 10, yRadius: 10).fill()
        }
        bitmap.draw(in: frame.bounds)
        image.unlockFocus()
        guard let png = image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: url)) != nil
    }
}
