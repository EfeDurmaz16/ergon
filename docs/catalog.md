# Discover registered tools

This page is about tools inside one Swift process. To let a client reach several installed apps through one MCP entry, see `ergon catalog` in the [quickstart](quickstart.md#one-entry-for-every-app).

A capability describes one tool in a host's Swift process. Build a snapshot from the same toolsets you plan to give the engine. No model, permission request, service call or receipt directory is needed.

```swift
import Ergon
import ErgonTools
import Foundation

let sets = [ErgonToolkit.notes()]
let catalog = try CapabilityCatalog(
    toolsets: sets,
    metadata: ["writeNote": .init(permissions: ["documents.ergonNotes"])])
if let write = catalog["writeNote"] {
    print(write.domain, write.effect.rawValue, write.inputSchema.jsonString)
}
let data = try JSONEncoder().encode(catalog.capabilities)
```

Use `try ErgonToolkit.capabilityCatalog()` for the platform's built-in groups with their declared requirements. Custom hosts can supply `Capability.Metadata` keyed by the bare tool name. Availability defaults to `unknown`. Set it to `available` or `unavailable` when the host has evidence. Rebuild the snapshot when permissions or accounts change. A permission label describes potential access. It grants no authority.

The engine runs reads immediately. Reversible actions also run immediately and offer undo. Other writes and unclassified tools require approval. Discovery reports that behavior in `effect`. Check access at execution time, even for reads.

Tool names must be unique across groups because model backends invoke tools by name. Discovery rejects duplicate domains and tools, blank names, metadata for unknown tools, and schemas it cannot export as objects. A decoded capability is descriptive data only. Never accept an external catalog as authorization to execute local tools.

Use both bounds or neither for dynamic numeric fields. The renderer cannot represent a one-sided range, so discovery rejects it.

To limit a session, validate the full catalog and check each requested name against it. Then use `sets.compactMap { $0.selecting(allowedNames) }` with a host-owned `Set<String>`. A group with no selected tools returns `nil`. Selection keeps the original group instructions, so review their scope before sharing them.
