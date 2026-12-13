# Ten local reads through Codex

A single macOS run on 2026-12-13 verified 10 first calls and 100 subsequent calls against the checked-in cases. Four targets used original Swift components compiled in dedicated hosts. Six used installed command-line programs via the Connect gateway. This exercise checks integration mechanics. It does not measure independent adoption, GUI automation, human setup time or model accuracy.

## Reproduce

Review the pinned [Swift sources and build steps](../../../Examples/Trials/Swift/README.md) and [CLI paths and versions](README.md). Use synthetic data. From the repository root with Codex CLI 0.172.0 and Node 22.23.2 installed, run these commands.

```sh
Examples/Trials/Swift/build.sh
Connect/examples/trials/run.sh
```

The first command downloads pinned Swift files if missing. The second starts a separate temporary Codex session for each application in order, lists its tool and verifies one call plus ten more with the same input. It stops at the first failure. Redirect stdout to a new JSONL file to keep the measurements. No model inference is requested.

## Observations

Times are in milliseconds. Startup includes thread initialization and can include MCP connection. Discovery measures the following status request. First and repeat timings cover direct Codex tool round trips. They exclude compilation, source selection and process teardown. Each CLI call includes a new application process.

| Application | Tool | Startup | Discovery | First call | Repeat p50 | Repeat p95 |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| CotEditor | `encodeComponent` | 44286.85 | 2.81 | 9.28 | 2.54 | 15.72 |
| IINA | `matchesAspect` | 47457.34 | 17.43 | 27.60 | 10.15 | 29.04 |
| Maccy | `shortenTitle` | 39519.99 | 2.81 | 2.69 | 1.21 | 1.55 |
| Rectangle | `uniqueTitles` | 4403.50 | 1.81 | 3.52 | 2.75 | 4.43 |
| jq | `jq-sortNames` | 6097.78 | 0.95 | 20.99 | 19.30 | 21.87 |
| Git | `git-blobId` | 2717.95 | 1.56 | 36.67 | 28.56 | 35.50 |
| ripgrep | `rg-countLines` | 5231.10 | 5.05 | 101.13 | 27.09 | 40.92 |
| Pandoc | `pandoc-plainText` | 7064.37 | 2.20 | 346.96 | 66.99 | 125.79 |
| SQLite | `sqlite-sampleMean` | 8926.97 | 1.47 | 15.39 | 19.37 | 20.38 |
| Brotli | `brotli-compress` | 5314.79 | 2.09 | 25.31 | 19.29 | 22.40 |

The median first call was 23.15 ms. Pooling all 100 subsequent reads gave a 19.27 ms median and 66.99 ms p95. Each row uses nearest rank over ten repeats, so its p95 is the slowest repeat. The table preserves application order.

Host load varied substantially. During separate preflight checks two Codex starts exceeded the 65-second timeout before any call. These failures are outside the ten-case run. All ten sessions in the run completed. Treat the numbers as local diagnostic observations. They cannot establish relative performance between applications or transports.
