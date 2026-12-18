# `ergon ci init`, the Homebrew formula and the release candidate: what was run

Date: 2026-12-18. One Mac: macOS 27.2.1, Xcode 27.3, Homebrew 7.0.21, Apple silicon with Rosetta.
Everything ran in a scratch folder with its own `HOME` and receipts folder. Nothing was tagged,
pushed to a tap, uploaded or published.

## `ergon ci init`

A scratch git repository with a copy of `Examples/Timesheet` in `apps/Timesheet`, one read
(`hoursLogged`) with the example `{"project":"Acme"}` and the expected value `5`.

| Check | Result |
| --- | --- |
| `ergon ci init --dry-run` | printed the diff, wrote nothing |
| `ergon ci init` | wrote `.github/workflows/ergon.yml` at the repository root, steps run in `apps/Timesheet` |
| second `ergon ci init` | "No changes", file untouched |
| a workflow at that path that ergon did not write | refused, exit 1; replaced with `--force` |
| `actionlint` on the generated file | no findings |
| every `run:` step of the job, executed in order by a small local runner (bash -eo pipefail, the step's env and working directory, `GITHUB_PATH` carried over) | job passed: ergon installed from source, generated files current, app built, `1/1 verified` over direct MCP |
| same steps with the expected value changed to `6` | verify step failed: `expected 6, got 5`, exit 1 |
| same steps with a generated file edited | generated-files step failed, exit 1 |

The install step fetched ergon from this checkout through a git URL rewrite, because the code is
not on `main` yet. The workflow text itself was not changed for the run.

Not proven: the workflow has not run on a GitHub-hosted runner, and no Xcode project app was
taken through it. The Xcode build line is covered by a unit test only.

## Homebrew formula

`scripts/release/brew-test-local.sh` ran to the end: `brew style` clean, `brew install --HEAD
--build-from-source` built the CLI in 3 minutes 40 seconds, `brew test` passed (`--version` and a
scan of a one-function package), then ergon was uninstalled and the temporary tap removed.
Afterwards `/opt/homebrew/bin/ergon` and the tap folder did not exist.

Two things failed on the way and are fixed in the files:

- Homebrew treated a `file://` head URL as a plain download. The test now says `using: :git`.
- The build failed in the C sources of swift-syntax, because Homebrew's clang wrapper adds a
  second SDK to what the Swift build engine already passes. The formula takes the wrapper off
  `PATH`. The older template in `scripts/homebrew/ergon.rb` has the same build line without this
  and would fail the same way.

Not proven: `brew tap <name> <repository URL>` against GitHub, since the formula is not on `main`.

## Release candidate

`scripts/release/candidate.sh` built `ergon-0.1.0-rc.<commit>-macos-universal.tar.gz`:
slices `x86_64 arm64`, the x86_64 slice ran under Rosetta, the unpacked binary printed
`ergon 0.1.0`, `shasum -c` passed for the archive and the binary. A second run at the same commit
gave the same archive checksum. The linker signs only the arm64 slice, so the script signs both
ad hoc; `codesign --verify --strict --all-architectures` passes. Not notarized.
