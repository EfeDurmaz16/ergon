# Distribution: Homebrew and release candidates

Nothing is released. This page describes what is in the repository so that a release is a short,
checked list of commands, and what was proven on one Mac.

## What exists

| File | What it does |
| --- | --- |
| `Formula/ergon.rb` | Homebrew formula that builds the CLI from the `main` branch. HEAD only: it has no stable `url` until a version is tagged. |
| `scripts/release/brew-test-local.sh` | Installs that formula from this checkout, runs `brew test`, and uninstalls. |
| `scripts/release/candidate.sh` | Builds a universal binary archive with SHA-256 checksums. Tags, pushes and uploads nothing. |

## Test the formula before anything is pushed

```sh
scripts/release/brew-test-local.sh
```

Homebrew installs formulae from a tap and not from a loose file. The script copies the formula into
a tap that exists only on this Mac (`ergon-local/test`), points its `head` URL at this checkout at
the current commit, and runs:

```sh
brew style Formula/ergon.rb
brew install --HEAD --build-from-source ergon-local/test/ergon
brew test ergon-local/test/ergon
```

Then it uninstalls ergon and removes the tap, also when a step fails. `--keep` leaves ergon
installed. It refuses to run when Homebrew already has an `ergon`. Uncommitted changes are not
tested, because Homebrew clones the commit.

## Install with Homebrew once the formula is on main

The repository has a `Formula` folder, so it can be tapped by URL. No separate tap repository is
needed for this:

```sh
brew tap efedurmaz16/ergon https://github.com/EfeDurmaz16/ergon.git
brew install --HEAD efedurmaz16/ergon/ergon
```

The shorter `brew install efedurmaz16/ergon/ergon`, without the `brew tap` line, needs a repository
named `homebrew-ergon`. Creating it is a separate decision.

A HEAD install builds from source, swift-syntax included: a few minutes. The 2.5 minute build
goes away only with a bottle or a binary formula, which needs a published release.

## Build a release candidate

```sh
scripts/release/candidate.sh
```

It writes to `.build/release-candidate`:

| File | Content |
| --- | --- |
| `ergon-<version>-rc.<commit>-macos-universal.tar.gz` | `bin/ergon` (arm64 and x86_64) and `LICENSE` |
| `ergon-<version>-rc.<commit>-macos-universal.sha256` | SHA-256 of the archive and of the binary, in `shasum -c` format |

The script checks both slices are present, runs the x86_64 slice under Rosetta when Rosetta is
installed, unpacks the archive in a temporary folder and runs the unpacked binary. The version in
the name is what the binary prints. It refuses a checkout with uncommitted changes unless you pass
`--allow-dirty`.

It ends by printing the commands for the tag, the GitHub release and the stable `url` and `sha256`
lines of the formula. It runs none of them.

## Not done

- No tag, no GitHub release, no tap repository, no bottle.
- The binary is signed ad hoc, not with a Developer ID, and not notarized. A copy downloaded in a
  browser is quarantined by Gatekeeper. Homebrew and `curl` downloads are not quarantined.
- `scripts/homebrew/ergon.rb` is the older template for a stable formula. `Formula/ergon.rb`
  replaces it once it has a stable `url`.
