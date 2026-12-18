# Where the install time went, and what cut it

2026-12-19. One Mac (Apple silicon, 18 cores, macOS 27.2, Swift 6.4.4), which ran other
sessions' builds during every measurement below (load average 16 to 49), so each number is an
upper bound for this machine. Every run used a fresh fake `HOME`, so SwiftPM's own cache was
empty too.

## Before

`scripts/install.sh` ran `swift build -c release --product ergon`. The second clean-room
replay measured 5 min 27 s for it. Built layer by layer from a fresh clone:

| Step | Seconds |
| --- | --- |
| `swift package resolve` (swift-syntax, XcodeProj and its four dependencies) | 22 |
| target `SwiftSyntax` | 171 |
| target `SwiftParser` | 74 |
| target `XcodeProj` (with AEXML, PathKit) | 66 |
| target `ErgonScan` (the rest of swift-syntax it uses, then our code) | 129 |
| target `ErgonAdd` | 46 |
| product `ergon` (the other eight targets and the link) | 60 |
| Total | 568 |

In one go, with every target free to build beside the others, the same build took 386 s.
swift-syntax is about two thirds of it. The cause is not its size alone: a release build
optimises each module as a whole, which compiles a module on one core, and swift-syntax's
modules are large and depend on each other in a chain.

## What was tried

| Build | From an empty build folder | Scan of 132 files | Binary |
| --- | --- | --- | --- |
| `-c release` (before) | 386 s | 0.04 s | 28 MB |
| `-c release -Xswiftc -no-whole-module-optimization` | fails | | |
| `-c debug` | 47 s | 0.25 s | 39 MB |
| `-c debug -Xswiftc -O` (now) | 85 s | 0.11 s | 30 MB |

The second row looked like the answer at first: 82 s. That run had a build folder left by
the release build before it. From an empty folder it stops after 12 s with "unable to open
dependencies file ... SwiftSyntax602-primary.d", because the build system still plans for
whole-module output. The real install on a fresh clone caught it. It is not used.

The debug configuration with the optimiser on is the one the script uses: every file compiles
on its own core, and the scan stays far below what a person notices. `ERGON_BUILD_FLAGS="-c
release"` gives the old build back.

Not done, with the reason:

- Building Xcode-project support only when a `.xcodeproj` is involved. XcodeProj is 66 of 568
  seconds, and a second binary or a build at first use would move the wait to the moment a
  developer runs `ergon add` on an Xcode app. The flag change gave more for less.
- Replacing swift-syntax. The scan, the marks and the source edits all stand on it.
- A prebuilt download. That decision is Efe's.

## After

Fresh clone of the branch into a folder with spaces in its path, empty fake `HOME` with a space
in it, prefix with a space in it, started from `tcsh`:

```
tcsh -c "./scripts/install.sh --prefix '/.../replay 4 spaces/pre fix'"
```

| Step | Seconds |
| --- | --- |
| [1/3] fetch | about 20 |
| [2/3] compile | about 79 |
| [3/3] install | under 1 |
| Total, as the script reports it | 99 |

`ergon 0.1.0` ran from the prefix. Load average was 42 to 47 during the run. The script now
prints the three steps, a line a minute while it compiles, the total, and the `PATH` line for
the shell in `$SHELL` (zsh, bash, fish, tcsh).

Not measured: an Intel Mac, a Mac with fewer cores, an idle Mac, and `fish` (not installed
here; its line is written from the fish documentation and not run).
