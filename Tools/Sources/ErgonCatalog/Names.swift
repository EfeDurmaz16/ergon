/// Catalog tool names are `<app id>__<tool>`. App ids are kebab case and never contain `_`, so
/// the first `__` is always the separator, whatever the tool name holds.
public enum CatalogName {
    public static let separator = "__"
    /// MCP allows longer names, but model APIs commonly cap function names at 64 characters.
    public static let maxLength = 64

    public static func isValidAppID(_ id: String) -> Bool {
        id.wholeMatch(of: /[a-z][a-z0-9]*(-[a-z0-9]+)*/) != nil && id.count <= 32
    }

    static func isValidToolName(_ name: String) -> Bool {
        name.wholeMatch(of: /[A-Za-z0-9_.-]{1,128}/) != nil
    }

    /// The catalog name, or nil when either part is invalid or the result is too long.
    public static func compose(app: String, tool: String) -> String? {
        guard isValidAppID(app), isValidToolName(tool) else { return nil }
        let name = app + separator + tool
        return name.count <= maxLength ? name : nil
    }

    public static func parse(_ name: String) -> (app: String, tool: String)? {
        guard let range = name.range(of: separator) else { return nil }
        let app = String(name[..<range.lowerBound])
        let tool = String(name[range.upperBound...])
        guard isValidAppID(app), isValidToolName(tool), name.count <= maxLength else { return nil }
        return (app, tool)
    }
}
