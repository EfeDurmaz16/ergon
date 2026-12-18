# Ergon

Ergon is a Swift SDK for giving an agent access to actions your app defines. Describe the actions once, inspect their schemas and run a selected set with the on-device model. A Mac playground and an iOS demo show how the SDK works.

**Early alpha.** This is a Swift library and demo app, not an App Store release or a production-ready assistant. APIs and behavior can change. It does not control arbitrary apps or bypass the iOS sandbox.

## Expose a function from your Swift app

[Five commands](docs/quickstart.md) take a Mac app with no Ergon code to a typed result verified through Codex: `ergon scan`, `ergon add`, `swift build`, `<App> mcp --check` and `ergon verify`. You write no Swift by hand.

## Verify your first function with Codex

Run this in a trusted checkout with Node 22.23 or 24.19 and Codex CLI installed. It creates a new local JavaScript project, discovers one read and checks that two words return the integer 2. No model turn is required.

```sh
node --experimental-strip-types Connect/src/cli.ts init ./word-demo --verify
```

[Use a Swift or JavaScript function](Connect/first-call.md), [inspect candidate functions](Connect/inspect.md) or [repeat the ten application trials](Connect/examples/trials/results.md).

## Connect an assistant to another app

[Ergon Connect](Connect/README.md) pairs a cooperating provider with an authorized client. Try discovery, a read, a denied write, a confirmed write and revocation on loopback with Node 22.23 or 24.19. No model or package install is needed.

```sh
node --experimental-strip-types Connect/src/demo.ts
```

Open the [local playground](Connect/README.md#local-playground-and-sdk) to inspect a live read, download the SDK and try the CLI. Generate [Codex and Claude Code settings](Connect/examples/clients/README.md) or prepare an [app-branded ChatGPT draft](Connect/examples/chatgpt/README.md) with your [own OAuth infrastructure](Connect/examples/self-host/README.md). No Ergon account is required.

[Build an AI client](Connect/clients.md) or follow the examples for [React Native](Connect/examples/react-native/README.md), [Flutter](Connect/examples/flutter/README.md), [Electron](Connect/examples/electron/README.md), [Tauri](Connect/examples/tauri/README.md) and [web backends](Connect/examples/web/README.md). The optional gateway runs separately from the Swift SDK. It has no automatic discovery of installed apps.

## Start with the code you have

| Your starting point | What to try |
| --- | --- |
| An ordinary Swift function | [Register a typed closure](docs/swift-actions.md) and inspect its input and output schemas |
| An existing App Intent | [Bind it to an Ergon tool](docs/intent-adapter.md) or [check two intents from Actions](Examples/ExistingIntent/README.md) |
| A tool you want to offer in Shortcuts | [Generate Swift source](docs/intent-generation.md) for a reviewed read and include it in your app |
| A large catalog | [Suggest up to five allowed names locally](docs/local.md) before creating a workflow |

```swift
import Ergon

func countWords(text: String) -> Int {
    text.split(whereSeparator: \.isWhitespace).count
}

let tool = DynamicTool.read("countWords", description: "Count words.", argument: "text", run: countWords)
let group = Toolset(name: "editor", description: "Text analysis", dynamicTools: [tool])
let catalog = try CapabilityCatalog(toolsets: [group])
```

The function signature supplies the field and result types. You choose the name, argument labels, effect and access policy. Use `approvalRequired` for writes that must wait for consent. The optional [macro experiment](docs/macro-feasibility.md) explores generating a read wrapper at compile time.

## Try it on a Mac

Start with [Shelf](docs/shelf.md), a small app that has no original App Intents. The first command verifies a search, a denial and an approved bookmark in memory. The second prints the Swift code used by the iOS demo. The last runs the search with the on-device model.

```sh
swift run ErgonShelf --demo
swift run ErgonShelf --generate
swift run ErgonShelf --ask
```

### Try a multi-step workflow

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
- [Shortcuts actions](docs/app-intents.md) for listing registered tools, counting words and searching books.
- [Editable follow-ups](docs/ui.md) in the iOS demo.

The default model runs on device through Apple's FoundationModels. An optional Anthropic backend uses your own API key. When connected, the router can send requests spanning tool groups to that remote model. Remote models and network tools send data outside the device; this is not an offline-only system.

## Packages

| Product | Purpose |
| --- | --- |
| `Ergon` | Tool execution, routing, approvals, receipts, and model backends |
| `ErgonTools` | Reference device tools and service descriptors |
| `ErgonUI` | Generated SwiftUI answer screens |
| `ErgonMCP` | MCP handler for selected reads and explicitly approved writes |
| `ErgonShelf` | Swift function registration, generated Shortcuts action and read-only MCP example |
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

The first command checks fixtures and scoring offline. The opt-in run classifies 100 paired Turkish and English requests (200 commands). It reports the original 100, the 20 replay requests and 80 additional requests separately. See [scoring and subset flags](docs/benchmark.md). Each command calls `Router.classify` once with a stub backend. No tools execute. These metrics measure routing decisions only.

Two more local checks exercise scope and tool selection separately. Both require a ready on-device model.

```sh
ERGON_ROUTING_SCOPE_TESTS=1 swift test --filter RoutingScopeTests
ERGON_LOCAL_SELECTION=1 swift test --filter realLocalSelection
```

## Execution boundaries

Read tools run without an action approval. Consequential tools are staged for approval; tools declared reversible can run immediately with undo support. The tool author's classification is part of the trust boundary, so an approval prompt is not guaranteed for every write.

Receipts use a local hash chain and a sidecar head anchor. They can detect some edits and truncation, but cannot prevent a writer from replacing both the log and anchor. These controls are experimental, not a security certification. Review tool implementations before granting access to real accounts or data.

Notes are files in Ergon's own sandbox, not Apple Notes integration. Supported app actions depend on public APIs and permissions.

## License

[MIT](LICENSE)
