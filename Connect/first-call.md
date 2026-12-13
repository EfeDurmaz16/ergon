# From a function to a verified Codex call

Start in `Connect` on Node 22.23 or 24.19 with Codex CLI on PATH. The source CLI runs without installing a package. Use synthetic inputs only. The examples create fresh directories and refuse to overwrite them.

## Try a JavaScript read

```sh
mkdir -p build
node --experimental-strip-types src/cli.ts init ./build/words --verify
```

The generated `action.mjs` counts words. `tool.json` selects the exported function and declares its exact input and output. `case.json` supplies a known input and a typed expected result. Codex must discover `countWords` and return the integer 2 for `Hello Ergon`. A mismatched result fails the command. Omit `--verify` to write the starter without starting Codex.

```sh
node --experimental-strip-types src/cli.ts inspect ./build/words
node --experimental-strip-types src/cli.ts verify --client codex --repeat 10 ./build/words
```

## Try Swift on macOS 26

Use Xcode with Swift 6.4. The argument after `--swift` points to your trusted local Ergon checkout. Keep the generated project and checkout in the same relative locations.

```sh
mkdir -p build
node --experimental-strip-types src/cli.ts init ./build/swift-words --swift .. --verify
```

The project uses [DynamicTool.read](../docs/swift-actions.md) and the Swift MCP server. Replace the function in `Sources/LocalRead/Host.swift` with a reviewed read, adapt its registration and update the case. For a separate client, use the built `.build/debug/LocalRead` executable as the stdio server.

## Connect your code

1. [Inspect](inspect.md) a small directory. Review a candidate for side effects, authentication and input limits. Inspection reads source only. It never registers tools.
2. In the JavaScript starter, replace the example with a re-export such as `export { wordCount as countWords } from "../../src/words.mjs"`. The module must run in Node. TypeScript discovery does not compile the app. Point the adapter at compiled JavaScript when needed.
3. Set the tool name to the exported name. Pass positional arguments in the order of `inputSchema.required`. Choose the [output type](typed.md) explicitly and match `case.json` to the expected value. The local starter allows one read. Use a [provider](README.md#offer-an-action) for separate processes and consent-gated writes.
4. Repeat verification. If setup succeeded but verification failed, fix the reported issue and rerun `verify` on the same project. For an MCP client, launch `node --experimental-strip-types /absolute/path/to/src/cli.ts serve /absolute/path/to/project`. Keep stdout for MCP frames only.

## Verify a trusted stdio server

```json
{ "tool": "isNewer", "input": { "candidate": "1.10.0", "current": "1.9.0" }, "expected": true }
```

```sh
node --experimental-strip-types src/cli.ts verify --client codex --repeat 10 \
  --case ./case.json -- /absolute/path/to/server
```

Use absolute paths for the executable and any file arguments. The server runs in a temporary directory. Never put credentials in arguments. The verifier uses Codex CLI 0.172.0's experimental app-server protocol, a temporary home and direct MCP calls without a model turn. It checks the read-only hint and compares `structuredContent.value` by type and value. A server can mislabel a tool. Review servers and dependencies before running them. Verification, import and Swift builds execute code with local permissions. Local Swift receipts can include inputs and outputs, especially after interrupted runs.

## Read the timings

All durations are milliseconds. They exclude development, dependency installation, CLI launch and teardown. A failed check exits nonzero. It supplies no success sample.

| Field | Measured interval |
| --- | --- |
| scaffoldMs | Creating the starter, on init only |
| buildMs | Swift build, zero for JS and prebuilt servers |
| startupMs | Isolated configuration, Codex start, initialization and thread creation, which can include MCP connection |
| discoveryMs | Server status lookup and descriptor checks after startup |
| firstCallMs | First direct tool request through Codex to its response |
| warmMs | Subsequent requests in that session, up to 100 with explicit `--repeat` |
| warmMedianMs, warmP95Ms | Nearest-rank percentiles of repeated calls, null without repeats |

For a larger exercise see the [ten local application trials](examples/trials/results.md). These timings do not measure model selection, user onboarding or autonomous task completion.
