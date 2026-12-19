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

## `ergon upgrade`

A fresh copy of `Examples/Timesheet` in a scratch git repository.

| Step | Result |
| --- | --- |
| `ergon add ... --ergon-path <checkout>` | `Package.swift` and `ergon.json` name the local folder |
| `ergon ci init` | note: local checkout, CI has no such folder, with the `ergon upgrade` command |
| `ergon upgrade --ergon-branch <branch>` | diff of one `.package` line and the `ergon` entry, 2 files written |
| second `ergon upgrade` with the same options | "No changes" |
| `ergon ci init` again | no local-checkout note |
| every `run:` step of the generated job, in order | job passed: the app resolved Ergon from the repository URL, built, `1/1 verified` |

The URL was the real one in every file. git rewrote it to this checkout for the run, because the
branch is not on GitHub's `main`. Five unit tests cover both directions byte for byte, a
repository with another name, a `Package.swift` edited by hand, the format steps and an Xcode
project in both directions.

### `ergon upgrade` on an Xcode project

An unmodified Maccy clone with Ergon added from a local checkout, fake `HOME`.

| Step | Result |
| --- | --- |
| `ergon doctor` | warn `dependency_local_path`, fix: the `ergon upgrade` command |
| `ergon upgrade --ergon-url https://github.com/EfeDurmaz16/ergon.git --ergon-branch <branch> --dry-run` | diff in `project.pbxproj`: the local package reference becomes a remote one with `kind = branch`; nothing written |
| the same without `--dry-run` | 2 files written: `project.pbxproj`, `ergon.json` |
| the same again | "No changes" |
| `ergon doctor` | ok: package from the URL, `Maccy links ErgonMCP` |
| `ergon ci init --dry-run` | no local-checkout note |
| `ergon build` | xcodebuild fetched `https://github.com/EfeDurmaz16/ergon.git` from GitHub, checked out the branch at `279036a`, `** BUILD SUCCEEDED **` |
| `ergon verify --direct` | `1/1 verified` |

No URL rewrite here: the branch requirement resolved over the network, and `Package.resolved`
records the branch and revision. One test moves the `Plain` fixture project to the repository and
back and checks the app keeps its `ErgonMCP` link.

## The generated workflow on an Xcode project

An unmodified clone of Maccy (commit 4f63376), a real `.xcodeproj` app with no `Package.swift`.

| Step | Result |
| --- | --- |
| `ergon add 'Maccy/Extensions/String+Shortened.swift#String.shortened(to:)' --read --example ... --expect '"Ergon in "'` | 5 files written, the project file among them |
| `ergon ci init` | workflow written, branch `master` found, note about the local checkout with the Xcode fix |
| Install ergon | built from this branch, on `PATH` |
| `ergon generate` and `git diff --exit-code` | no difference |
| `ergon build` | `xcodebuild`, unsigned, `** BUILD SUCCEEDED **`, app in `.build/xcode/Debug/Maccy.app` |
| `ergon verify --direct` | `1/1 verified` |

The job ran with a throwaway `HOME` and receipts folder. Maccy was never opened: `verify --direct`
starts `Maccy mcp`, which answers before any window exists. The workflow builds with `ergon build`
for both project kinds now, so it has no separate `swift build` or `xcodebuild` line to keep right.

Not proven: the same job on a GitHub-hosted runner. The copy still used a local Ergon checkout,
which a hosted runner does not have. `ergon upgrade` now moves an Xcode project to the repository
URL (section above), and `ci init` and `doctor` name that command.

## `ergon doctor`: states added on 18 December

Sixteen names, each with one fix. The full table is in [connect.md](../connect.md).

| Area | Names |
| --- | --- |
| Where the Ergon package comes from | `dependency_local_path`, `dependency_checkout_missing` |
| The app's AI access switches (`access.json`) | `access_off`, `access_unreadable`, `access_action_off` |
| Catalog grants per client | `catalog_client_only`, `catalog_writes_not_allowed`, `catalog_tools_not_allowed`, `catalog_client_narrower`, `catalog_no_launch` |
| Examples and write rules | `example_missing`, `write_repeatable`, `write_not_pinned`, `strong_unavailable` |
| Live objects | `receiver_hook_missing`, `live_object_needs_app` |

A healthy project also prints one `write rules` line that states, for every write, how it asks
and what happens on a repeat.

Checked against the built Maccy copy by speaking MCP to `Maccy mcp` with each `access.json`:

| `access.json` | `ergon doctor` | The app |
| --- | --- | --- |
| missing | ok | lists `shortened`, the call returns `"Ergon in "` |
| `{"enabled":false}` | FAIL `access_off`, exit 1 | lists nothing, the call is refused with `access_off` |
| `shortened` in `disabledActions` | warn `access_action_off` | lists nothing, the call is refused |
| not JSON | FAIL `access_unreadable`, exit 1 | lists nothing, the call is refused |

`ergon verify` passes in all four cases, because it gives the app its own empty settings folder.
That is why doctor has to name these: the project is fine and the tool is still missing in the client.

Not covered: the `// @ErgonAction` mark and `ergon add --marked`. They are on another branch that
is not in the integration branch yet, so doctor has nothing to read. Seven tests cover the rest;
`strong_unavailable` is tested with a stand-in for the Touch ID question and not on a Mac without a password.

### Action marks

After `// @ErgonAction` and `ergon add --marked` reached the integration branch, doctor got two
more names: `mark_not_added` (a mark that is not in `ergon.json`, or says something else than it;
fix `ergon add --marked`) and `mark_invalid`. A project without marks is not scanned for them.
On a Timesheet copy with one mark on `invoiceTotal`: doctor warned `mark_not_added`,
`ergon add --marked` added it, and doctor then printed `1 marked declaration(s), all in ergon.json`.
