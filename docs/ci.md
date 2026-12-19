# Keep the integration verified in CI

`ergon verify` proves on your Mac that every read still returns what you recorded. `ergon ci init`
makes GitHub run the same check on every pull request, so a rename, a changed return type or a
stale generated file fails there and not on a user's Mac.

```sh
cd MyApp            # the folder with ergon.json
ergon ci init       # prints the diff, then writes .github/workflows/ergon.yml
git add .github/workflows/ergon.yml && git commit -m "ci: verify the Ergon tools"
```

The file goes to `.github/workflows` at the repository root, also when the app is in a subfolder.

## What the workflow does

| Step | Command | Fails when |
| --- | --- | --- |
| Install ergon | clones this repository at `--ergon-ref` and runs `scripts/install.sh` | the ref does not exist or the CLI does not build |
| Check the generated files | `ergon generate`, then `git diff --exit-code` | `ergon.json` or a selected function changed and the generated files were not rebuilt and committed |
| Build the app | `ergon build`: `swift build` for a package, the `xcodebuild` line `ergon add` printed for an Xcode app (unsigned under a test bundle id when the target signs) | the app does not compile |
| Verify | `ergon verify --direct` | a read returns something other than its example, or no read has an example |

`--direct` speaks MCP to the built app over stdio. No AI client runs and no account or secret is
needed, so the workflow has `contents: read` and nothing else.

## Options

| Option | Default | Meaning |
| --- | --- | --- |
| `--ergon-ref <ref>` | `main` | Branch, tag or commit of ergon that CI builds. Pin it to a tag or a commit for repeatable runs. |
| `--branch <name>` | the branch `origin/HEAD` points at, else `main` | Pushes to this branch run the workflow. Pull requests always do. |
| `--runner <label>` | `macos-26` | The `runs-on` label. |
| `--dry-run` | | Print the diff and write nothing. |
| `--force` | | Replace a workflow at that path that ergon did not write. |
| `--json` | | Print `action`, `file`, `written` and `notes` as JSON. |

Run the command again after you move the app folder or want another ref: it prints the diff and
updates the file. With nothing to change it says so and writes nothing.

## What it tells you before the first run

- `ergon.json` points at a local Ergon checkout. CI has no such folder; it prints the
  `ergon upgrade` command that fixes it (see below).
- No read has an example. `ergon verify` then has nothing to check and fails.
- The ref is `main`. That follows ergon as it changes.

## Limits

- The first step builds the ergon CLI from source, swift-syntax included. Expect a minute or two on Apple silicon, more on a hosted runner.
- A write is never called in CI. Writes need the open app and an approval from a person.
- An Xcode app that signs with a team, embeds frameworks or runs in the App Sandbox is built
  unsigned under a test bundle id, as `ergon build` does locally. If it needs entitlements at
  launch to answer a read, build it in your own step and call `ergon verify --direct --binary <path>`.

## A project that uses a local Ergon checkout

`ergon add --ergon-path <checkout>` writes that folder into `Package.swift`. CI has no such folder.
Move the project to the repository before the first run:

```sh
ergon upgrade --ergon-url https://github.com/EfeDurmaz16/ergon.git --ergon-branch main
```

It prints the diff first: one `.package` line in `Package.swift` and the `ergon` entry of
`ergon.json`. `--ergon-from 0.1.0` pins a tagged version instead of a branch, once one exists.
`ergon upgrade --ergon-path <checkout>` goes back. For an Xcode project app the diff is in
`project.pbxproj` instead: the package reference is swapped and the app keeps its link to `ErgonMCP`.
