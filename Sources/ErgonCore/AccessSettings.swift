import Foundation

/// What the user of an app allows AI clients to reach, as they set it in the app's own settings.
///
/// One small JSON file next to the receipt log. The settings panel writes it; every server for the
/// app, in the app or in a `<binary> mcp` process, reads it on each request. A switch the user
/// turns off therefore holds for a client that is already connected.
///
/// A missing file means the user never changed anything, so everything the developer exposed is
/// on. A file that cannot be read or decoded turns everything off: the user's last choice is
/// unknown, and guessing "on" would be the unsafe guess.
public struct AccessSettings: Codable, Sendable, Equatable {
    /// The name of the settings file. It sits in the folder of the receipt log.
    public static let fileName = "access.json"

    /// The master switch. Off means no tool is listed and no call runs.
    public var enabled: Bool
    /// Actions the user turned off one by one. Names the app no longer exposes are harmless.
    public var disabledActions: Set<String>

    /// Settings with these values. With no arguments, everything is on.
    public init(enabled: Bool = true, disabledActions: Set<String> = []) {
        self.enabled = enabled
        self.disabledActions = disabledActions
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decode(Bool.self, forKey: .enabled)
        disabledActions = try container.decodeIfPresent(Set<String>.self, forKey: .disabledActions) ?? []
    }

    /// Whether a client may see and call this action right now.
    public func allows(_ action: String) -> Bool {
        enabled && !disabledActions.contains(action)
    }

    /// The folder an app's servers keep their receipt log and these settings in:
    /// `override`, else `$ERGON_RECEIPTS_DIR`, else `~/Library/Application Support/<name>/Ergon`
    /// (under `TestFolders.root` inside a test process). Nothing is created.
    public static func directory(
        for name: String, override: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment, testRun: Bool = TestFolders.isTestRun
    ) -> URL {
        if let override { return override }
        if let env = environment["ERGON_RECEIPTS_DIR"], !env.isEmpty {
            return URL(filePath: env, directoryHint: .isDirectory)
        }
        let base =
            testRun
            ? TestFolders.root
            : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(filePath: NSHomeDirectory()).appending(path: "Library/Application Support")
        let safe = name.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return base.appending(path: safe.isEmpty ? "App" : safe).appending(path: "Ergon")
    }

    /// The settings in `directory`. Never throws: see the type comment for what each case means.
    public static func load(from directory: URL) -> AccessSettings {
        let url = directory.appending(path: fileName)
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return AccessSettings()
        } catch {
            return AccessSettings(enabled: false)
        }
        return (try? JSONDecoder().decode(AccessSettings.self, from: data)) ?? AccessSettings(enabled: false)
    }

    /// Replace the settings in `directory` in one step. Only this user can read the file.
    public func save(to directory: URL) throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let url = directory.appending(path: Self.fileName)
        try encoder.encode(self).write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
