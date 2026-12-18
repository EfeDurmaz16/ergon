import Foundation

// Reads the two XML files Xcode keeps next to a project: shared schemes (.xcscheme) and workspace
// contents (contents.xcworkspacedata). ergon only reads them; it never writes either.

enum XcodeSchemes {
    /// Whether the scheme builds `target` of the project file `container` (such as Maccy.xcodeproj) for running.
    static func runs(_ scheme: String, target: String, container: String) -> Bool {
        guard let document = try? XMLDocument(xmlString: scheme) else { return false }
        let path = "//BuildActionEntry[@buildForRunning='YES']/BuildableReference"
        let references = (try? document.nodes(forXPath: path)) ?? []
        return references.contains { node in
            guard let element = node as? XMLElement,
                  element.attribute(forName: "BlueprintName")?.stringValue == target else { return false }
            // "container:Maccy.xcodeproj", or a path into a folder for a scheme kept in a workspace.
            let referenced = element.attribute(forName: "ReferencedContainer")?.stringValue ?? ""
            return ((referenced.split(separator: ":", maxSplits: 1).last.map(String.init) ?? "") as NSString).lastPathComponent == container
        }
    }

    /// The projects a workspace lists, as absolute paths. `base` is the folder that holds the workspace.
    static func workspaceProjects(_ contents: String, base: String) -> [String] {
        guard let document = try? XMLDocument(xmlString: contents) else { return [] }
        let nodes = (try? document.nodes(forXPath: "//FileRef")) ?? []
        var projects: [String] = []
        // Group nesting adds folders: <Group location="group:Pods"><FileRef location="group:Pods.xcodeproj">.
        for node in nodes {
            guard let element = node as? XMLElement, let location = element.attribute(forName: "location")?.stringValue,
                  location.hasSuffix(".xcodeproj") else { continue }
            var parts: [String] = [location]
            var parent = element.parent as? XMLElement
            while let group = parent, group.name == "Group" {
                if let folder = group.attribute(forName: "location")?.stringValue { parts.insert(folder, at: 0) }
                parent = group.parent as? XMLElement
            }
            var path = base
            for part in parts {
                let pieces = part.split(separator: ":", maxSplits: 1).map(String.init)
                guard pieces.count == 2 else { continue }
                switch pieces[0] {
                case "absolute": path = pieces[1]
                case "group": path = (path as NSString).appendingPathComponent(pieces[1])
                case "container": path = (base as NSString).appendingPathComponent(pieces[1])
                case "self": path = base
                default: continue
                }
            }
            projects.append((path as NSString).standardizingPath)
        }
        return projects
    }
}
