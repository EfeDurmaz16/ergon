# Local routing benchmark

From the Swift package root, first run the offline fixture and scoring tests. Use the second command on a Mac with a ready on-device model to classify all 200 synthetic requests. The final command replays just the 20 requests where the previous comparison found Turkish routing errors.

```sh
swift test --filter RoutingBenchmarkTests
ERGON_ROUTING_BENCHMARK=1 swift test --filter localRoutingBaseline
ERGON_ROUTING_BENCHMARK=1 ERGON_ROUTING_SET=replay swift test --filter localRoutingBaseline
```

The [fixtures](../Tests/ErgonTests/RoutingScenarios.swift) contain Turkish and English versions of each request. IDs stay fixed across runs. Choose one set with `ERGON_ROUTING_SET`. A full run prints every row below, each by locale and combined.

| Set | Pair IDs | Requests | Single per language | Multi per language |
| --- | --- | ---: | ---: | ---: |
| original | 1 to 50 | 100 | 35 | 15 |
| replay | 51 to 60 | 20 | 5 | 5 |
| fresh | 61 to 100 | 80 | 20 | 20 |
| additional | 51 to 100 | 100 | 25 | 25 |
| all (default) | 1 to 100 | 200 | 60 | 40 |

`additional` pools `replay` and `fresh`. The original and replay sets have already informed development. Keep fresh cases separate when evaluating a change and disclose if they were used for tuning. This is a synthetic diagnostic, not a population estimate.

## Scoring

- Each eligible request gets one `Router.classify` call. The non-executing backend enables both local classification questions. Calling the backend fails the test. No tools run. This measures routing, not task completion or network traffic.
- A literal title, a negated action or a future task inside a reminder does not require access to the mentioned domain. Count lookups needed to obtain missing data and all potential steps of conditional requests. The scope label asks whether more than one domain is needed, even on three-domain requests.
- The raw log includes locale and pair ID. Missing model, locale support or required domains count as skipped. Throws count as errors. Only returned routes enter the denominators. Internal fallbacks to `general` or single-domain are indistinguishable from predictions.
- `singleDomain` scores the chosen domain on actual singles. `unnecessaryMulti` and `missedMulti` score scope separately on actual singles and actual multis. A zero denominator yields `N/A`.
- Latency is wall time per returned classification with no warmup or retries. Each p95 uses nearest rank over that row's pooled samples. Runs alternate which language goes first. Compare on the same OS, model, menu and request set.
