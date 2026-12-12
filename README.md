# Ergon

Ergon is a Swift SDK for giving an agent access to actions your app defines. Describe the actions once, inspect their schemas and run a selected set with the on-device model. A Mac playground and an iOS demo show how the SDK works.

**Early alpha.** This is a Swift library and demo app, not an App Store release or a production-ready assistant. APIs and behavior can change. It does not control arbitrary apps or bypass the iOS sandbox.

## Try it on a Mac

From the package root, inspect the registered tools and run the scripted example.

```sh
swift run ErgonPlayground capabilities
swift run ErgonPlayground demo
```

The example reads a 10:00 meeting, saves a note, sets a 09:30 reminder and undoes both changes. All three tools use synthetic data in memory. With the local model available, let it choose the calls.

```sh
swift run ErgonPlayground ask "Find my next meeting, save it in a note and remind me 30 minutes before."
```

The playground verifies the resulting state. A missing or incorrect action fails the check. See the [sample commands and limits](docs/playground.md) and [register your first action](docs/integration.md).

Try the [CotEditor example](Examples/CotEditor/README.md) to expose two real editor operations through the local model and Codex.

## What it explores

- Typed commands for calendars, reminders, contacts, maps, weather, and notes stored inside Ergon.
- Small tool groups selected by a router, instead of giving one model every tool at once.
- Approval prompts for consequential actions and undo support for tools declared reversible.
- Local execution receipts and duplicate-execution checks.
- Native SwiftUI answers and action previews.
- JSON service descriptors, with GitHub as a reference integration.
- [Discovery and access metadata](docs/catalog.md) for explicitly registered tools.
- [Local workflows](docs/local.md) across a small, host-selected set of tools.
- [OpenAPI import](docs/openapi.md) for selected public GET operations and a [local MCP server](docs/mcp.md) with optional host-approved writes.
- [Shortcuts actions](docs/app-intents.md) for listing registered tools and counting words.
- [Editable follow-ups](docs/ui.md) in the iOS demo.

The default model runs on device through Apple's FoundationModels. An optional Anthropic backend uses your own API key. When connected, the router can send requests spanning tool groups to that remote model. Remote models and network tools send data outside the device; this is not an offline-only system.

## Packages

| Product | Purpose |
| --- | --- |
| `Ergon` | Tool execution, routing, approvals, receipts, and model backends |
| `ErgonTools` | Reference device tools and service descriptors |
| `ErgonUI` | Generated SwiftUI answer screens |
| `ErgonMCP` | MCP handler for selected reads and explicitly approved writes |
| `ErgonPlayground` | Mac command-line example with a synthetic workspace |
| `ErgonMCPServer` | Local stdio example exposing only a sample meeting lookup |

## Requirements

- Package targets: iOS 26.1+ or macOS 26.0+.
- Xcode 26 with a compatible Swift toolchain; the package manifest requires Swift tools 6.1.
- Apple Intelligence-capable hardware with the model available for on-device flows.
- Relevant system permissions for each tool. Alarms and device tools depend on platform availability.

Check `Ergon.availability` before offering on-device features. Language and model availability also depend on the device and OS. A connected remote backend does not establish support on otherwise unsupported devices.

## Try the library

```swift
import Ergon
import ErgonTools

let router = try Router(toolsets: ErgonToolkit.allToolsets())

for try await event in router.run("am I free tomorrow morning?") {
    if case .partial(let text) = event {
        print(text)
    }
}
```

For write actions, integrate the approval and undo UI before using real data. The demo shows the complete interaction flow.

## Demo app

```sh
cd Examples/ErgonDemo
xcodegen generate
open ErgonDemo.xcodeproj
```

The demo uses XcodeGen. Choose your own signing team in Xcode and run on a supported device. Tool permissions are requested as needed. See [the demo guide](Examples/ErgonDemo/README.md).

## Development

```sh
swift build
swift test
```

Tests cover approval gating, reversible actions, receipts, routing, descriptors, discovery, local workflows and MCP. The location deadline test uses a simulated update stream. Passing unit tests does not verify live provider responses, device permissions, or the complete iOS demo flow.

Run the optional [live GitHub read](docs/live-services.md) to check the public repository search path.

### Local routing benchmark

```sh
swift test --filter RoutingBenchmarkTests
ERGON_ROUTING_BENCHMARK=1 swift test --filter localRoutingBaseline
```

The first command checks fixtures and scoring offline. The opt-in run alternates Turkish and English across 50 paired scenarios (35 single-domain, 15 multi-domain per language). Each prompt calls `Router.classify` once. A stub enables both local model questions and fails the test if invoked. No tools run. This measures routing decisions only, without testing execution or counting network requests.

The log identifies each pair by its one-based position in `RoutingScenarios.swift`. Unavailable model, unsupported locale or missing required domain counts as skipped. Thrown errors are separate. Only returned decisions count toward nearest-rank p95 (no warmup), single-domain accuracy and unnecessary multi-domain decisions (actual singles), or missed multi-domain decisions (actual multis). Domain and scope are scored independently. Internal fallbacks to `general` or single-domain are indistinguishable from predictions. Compare runs on the same OS, model and printed menu.

The optional scope checks keep seven additional requests outside the benchmark score. They require the local model and exercise both supplied text and implicit lookups.

```sh
ERGON_ROUTING_SCOPE_TESTS=1 swift test --filter RoutingScopeTests
```

## Execution boundaries

Read tools run without an action approval. Consequential tools are staged for approval; tools declared reversible can run immediately with undo support. The tool author's classification is part of the trust boundary, so an approval prompt is not guaranteed for every write.

Receipts use a local hash chain and a sidecar head anchor. They can detect some edits and truncation, but cannot prevent a writer from replacing both the log and anchor. These controls are experimental, not a security certification. Review tool implementations before granting access to real accounts or data.

Notes are files in Ergon's own sandbox, not Apple Notes integration. Supported app actions depend on public APIs and permissions.

## License

[MIT](LICENSE)
