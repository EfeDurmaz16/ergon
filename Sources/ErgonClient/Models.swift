import Foundation

/// One app this client may use, from `ergon_apps`.
public struct ErgonApp: Sendable, Equatable {
    public var id: String
    public var name: String
    /// How many tools the user allowed.
    public var tools: Int
    /// The app is open now.
    public var running: Bool
    /// The allowed writes, by catalog name.
    public var writes: [String]
    public var writesWhenClosed: WritesWhenClosed
    /// False when the app was moved or deleted since it registered. Its calls fail with
    /// `appMissing` until the user opens it again from its new place.
    public var installed: Bool

    public init(
        id: String, name: String, tools: Int, running: Bool, writes: [String], writesWhenClosed: WritesWhenClosed,
        installed: Bool = true
    ) {
        self.id = id
        self.name = name
        self.tools = tools
        self.running = running
        self.writes = writes
        self.writesWhenClosed = writesWhenClosed
        self.installed = installed
    }
}

/// What a write does while the app is closed.
public enum WritesWhenClosed: Sendable, Equatable {
    /// The user must open the app first; the write fails with `appNotRunning`.
    case fail
    /// The catalog opens the app, then the app asks the user.
    case open
    /// The app's own server handles the write without a window.
    case run
    /// No write is allowed.
    case none
    case unknown(String)

    public init(_ raw: String) {
        switch raw {
        case "fail": self = .fail
        case "open": self = .open
        case "run": self = .run
        case "none": self = .none
        default: self = .unknown(raw)
        }
    }
}

public enum Effect: String, Sendable, Equatable {
    case read, write
}

/// `_meta["dev.ergon/write"]` of a write tool: how the app treats repeats and approval.
public struct WriteRules: Sendable, Equatable {
    /// `prompt`, or `deviceOwner` when Touch ID or the password follows the prompt.
    public var approval: String?
    /// `window`, `exactlyOnce` or `repeatable`.
    public var duplicates: String?
    public var windowSeconds: Int?
    /// The write accepts an idempotency key.
    public var clientKey: Bool

    public init(approval: String? = nil, duplicates: String? = nil, windowSeconds: Int? = nil, clientKey: Bool = false) {
        self.approval = approval
        self.duplicates = duplicates
        self.windowSeconds = windowSeconds
        self.clientKey = clientKey
    }
}

/// One app tool, as `tools/list` lists it through the catalog.
public struct ErgonTool: Sendable, Equatable {
    /// The catalog name, `<app-id>__<tool>`. Pass this to `call`.
    public var name: String
    public var appID: String
    /// The app's own name for the tool.
    public var toolName: String
    /// Starts with `[App name] `.
    public var description: String
    public var inputSchema: JSONValue
    public var outputSchema: JSONValue?
    public var effect: Effect
    /// Set for a write that declares its rules.
    public var writeRules: WriteRules?
    /// `_meta["dev.ergon/needsApp"]`: only the running app answers this tool. While the app is
    /// closed a call fails with `appNotRunning`, also for a read.
    public var needsApp = false
}

/// A successful call.
public struct ErgonResult: Sendable, Equatable {
    public var structuredContent: JSONValue?
    /// `structuredContent["value"]`, where tools put their result.
    public var value: JSONValue?
    /// The text content, joined with newlines.
    public var text: String
}

/// One resource, as `resources/list` lists it through the catalog, such as an app's about page.
public struct ErgonResource: Sendable, Equatable {
    /// `ergon://<app-id>/<path>`. Pass this to `readResource`.
    public var uri: String
    public var name: String
    public var title: String?
    /// Starts with `[App name] `.
    public var description: String?
    public var mimeType: String?

    public init(uri: String, name: String, title: String? = nil, description: String? = nil, mimeType: String? = nil) {
        self.uri = uri
        self.name = name
        self.title = title
        self.description = description
        self.mimeType = mimeType
    }
}

/// One part of a resource that was read.
public struct ErgonResourceContents: Sendable, Equatable {
    public var uri: String
    public var mimeType: String?
    /// The text, for a text resource such as an about page.
    public var text: String?
}
