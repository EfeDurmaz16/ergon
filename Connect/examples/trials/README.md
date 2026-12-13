# Six local application trials

Each [case](cases/) selects one read on one installed open source command-line application. [The host](host.ts) connects one provider and one reader to a disposable loopback gateway. The MCP server exposes only that read over stdio. The application runs once per call with fixed arguments, no shell and at most 1 KiB on stdin. It receives a minimal environment without gateway credentials, and runs from `/`.

| Host ID | Upstream and tested version | Read |
| --- | --- | --- |
| jq | [jq](https://github.com/jqlang/jq) 1.7.1-apple | Sort names from a JSON array and join them |
| git | [Git](https://github.com/git/git) 2.55.0 | Hash the text as a blob without storing it |
| rg | [ripgrep](https://github.com/BurntSushi/ripgrep) 15.1.0 | Count lines containing the literal `book` |
| pandoc | [Pandoc](https://github.com/jgm/pandoc) 3.10 | Convert Markdown to plain text in sandbox mode |
| sqlite | [SQLite](https://github.com/sqlite/sqlite) 3.54.0 | Average three fixed numbers in memory with no user SQL |
| brotli | [Brotli](https://github.com/google/brotli) 1.2.0 | Compress text at quality zero and return Base64 |

These paths target Apple Silicon macOS with system jq and SQLite, and Homebrew Git, ripgrep, Pandoc and Brotli under `/opt/homebrew/bin`. Review the absolute paths and the installed binaries before opting in. Only use synthetic input. Versions may change output, especially compression. The adapters limit inputs, runtime and output sizes, but do not isolate arbitrary executables.

## Reproduce

From `Connect`, use Node 22.23 or 24.19. By default only fixture and schema checks run. Set `ERGON_TRIALS=1` to exercise the actual applications through six separate MCP servers and verify extra arguments are rejected.

```sh
node --experimental-strip-types --test examples/trials/host.test.ts
ERGON_TRIALS=1 node --experimental-strip-types --test examples/trials/host.test.ts
```

To test with the installed Codex client, run this loop in the same directory. Each invocation starts a fresh session and compares structured output against the corresponding JSON case. No model inference is involved.

```sh
for id in jq git rg pandoc sqlite brotli; do
  echo "$id"
  node --experimental-strip-types src/cli.ts verify --client codex \
    --case "examples/trials/cases/$id.json" -- \
    "$(command -v node)" --experimental-strip-types "$PWD/examples/trials/host.ts" "$id" || break
done
```

These are external adapters for existing CLIs. They exercise integration mechanics and provide no evidence of upstream adoption, UI behavior or onboarding time. Exclude them from the [independent pilot](../adoption/README.md).
