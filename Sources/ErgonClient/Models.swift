import Foundation

/// One app this client may use, from `ergon_apps`.
public struct ErgonApp: Sendable, Equatable {
    /// The app id, the part before `__` in a catalog tool name.
    public var id: String
    /// The name the user knows the app by.
    public var name: String
    /// How many tools the user allowed.
    public var tools: Int
    /// The app is open now.
    public var running: Bool
    /// The allowed writes, by catalog name.
    public var writes: [String]
    /// What a write does while the app is closed.
    public var writesWhenClosed: WritesWhenClosed
    /// False when the app was moved or deleted since it registered. Its calls fail with
    /// `appMissing` until the user opens it again from its new place.
    public var installed: Bool

    /// An app with these values, for tests and previews. The client makes them from `ergon_apps`.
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
    /// A value this version does not know, kept as it was sent.
    case unknown(String)

    /// The value for a string as it is sent.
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

/// Whether a tool only reads or also changes something.
public enum Effect: String, Sendable, Equatable {
    /// The tool returns data and changes nothing.
    case read
    /// The tool changes something, so the app asks the user first.
    case write
}

/// `_meta["dev.ergon/write"]` of a write tool: how the app treats repeats and approval.
public struct WriteRules: Sendable, Equatable {
    /// `prompt`, or `deviceOwner` when Touch ID or the password follows the prompt.
    public var approval: String?
    /// `window`, `exactlyOnce` or `repeatable`.
    public var duplicates: String?
    /// For `window`: how long, in seconds, the same write counts as a repeat.
    public var windowSeconds: Int?
    /// The write accepts an idempotency key.
    public var clientKey: Bool

    /// Rules with these values, for tests. The client reads them from the tool list.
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
    /// The app the tool belongs to.
    public var appID: String
    /// The app's own name for the tool.
    public var toolName: String
    /// Starts with `[App name] `.
    public var description: String
    /// The JSON Schema of the arguments.
    public var inputSchema: JSONValue
    /// The JSON Schema of the result, when the tool declares one.
    public var outputSchema: JSONValue?
    /// Whether the tool only reads or also changes something.
    public var effect: Effect
    /// Set for a write that declares its rules.
    public var writeRules: WriteRules?
    /// `_meta["dev.ergon/needsApp"]`: only the running app answers this tool. While the app is
    /// closed a call fails with `appNotRunning`, also for a read.
    public var needsApp = false
}

/// A successful call.
public struct ErgonResult: Sendable, Equatable {
    /// The whole structured result, as the tool sent it.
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
    /// A short name for the resource.
    public var name: String
    /// A title for a person to read, when the app gives one.
    public var title: String?
    /// Starts with `[App name] `.
    public var description: String?
    /// The media type, such as `text/markdown`.
    public var mimeType: String?

    /// A resource with these values, for tests. The client makes them from the resource list.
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
    /// The address that was read.
    public var uri: String
    /// The media type of this part.
    public var mimeType: String?
    /// The text, for a text resource such as an about page.
    public var text: String?
}
