#!/usr/bin/env bash
# Build a release candidate of the ergon CLI: one universal (arm64 + x86_64) binary in a
# tar.gz, with SHA-256 checksums. Everything stays in the output folder. This script does not
# tag, push, upload or publish anything; it ends by printing the commands that would.
#
#   scripts/release/candidate.sh [--output DIR] [--allow-dirty]
#
# The default output folder is .build/release-candidate in this checkout.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
output="$root/.build/release-candidate"
allow_dirty=0
while [ $# -gt 0 ]; do
  case "$1" in
    --output) [ $# -ge 2 ] || { echo "--output needs a directory" >&2; exit 64; }; output="$2"; shift 2 ;;
    --allow-dirty) allow_dirty=1; shift ;;
    -h|--help) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 64 ;;
  esac
done

[ "$(uname -s)" = "Darwin" ] || { echo "ergon builds on macOS only." >&2; exit 1; }
# A universal SwiftPM build goes through xcodebuild, so the Command Line Tools alone are not enough.
xcodebuild -version >/dev/null 2>&1 || { echo "A universal build needs full Xcode (xcode-select -p points at the Command Line Tools)." >&2; exit 1; }

tools="$root/Tools"
commit="$(git -C "$root" rev-parse --short=12 HEAD)"
dirty=""
if [ -n "$(git -C "$root" status --porcelain --untracked-files=no)" ]; then
  [ "$allow_dirty" = 1 ] || { echo "The checkout has uncommitted changes. Commit them, or pass --allow-dirty for a throwaway build." >&2; exit 1; }
  dirty="-dirty"
fi

echo "Building ergon for arm64 and x86_64 in release mode..."
swift build -c release --arch arm64 --arch x86_64 --package-path "$tools" --product ergon
built="$(swift build -c release --arch arm64 --arch x86_64 --package-path "$tools" --show-bin-path)/ergon"
[ -x "$built" ] || { echo "Build finished but $built is missing." >&2; exit 1; }

archs="$(lipo -archs "$built")"
case " $archs " in *" arm64 "*) ;; *) echo "The binary has no arm64 slice: $archs" >&2; exit 1 ;; esac
case " $archs " in *" x86_64 "*) ;; *) echo "The binary has no x86_64 slice: $archs" >&2; exit 1 ;; esac

# The version is whatever the binary itself reports, so the archive name cannot drift from it.
version="$("$built" --version | awk '{print $2}')"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Unexpected version from the binary: $version" >&2; exit 1; }
if arch -x86_64 /usr/bin/true 2>/dev/null; then
  [ "$(arch -x86_64 "$built" --version | awk '{print $2}')" = "$version" ] || { echo "The x86_64 slice does not run." >&2; exit 1; }
  intel="ran under Rosetta"
else
  intel="not run (Rosetta is not installed)"
fi

name="ergon-$version-rc.$commit$dirty-macos-universal"
stage="$output/$name"
rm -rf "$stage" "$output/$name.tar.gz"
mkdir -p "$stage/bin"
install -m 0755 "$built" "$stage/bin/ergon"
install -m 0644 "$root/LICENSE" "$stage/LICENSE"
# The linker signs only the arm64 slice. Sign both ad hoc, so the file verifies as a whole.
# A release that people download in a browser needs a Developer ID signature and notarization
# on top; that is a separate, later step.
codesign --force --sign - --identifier dev.ergon.cli "$stage/bin/ergon" 2>/dev/null
codesign --verify --strict --all-architectures "$stage/bin/ergon"

# Fixed owner and times, so the same commit and toolchain give the same archive bytes.
stamp="$(git -C "$root" log -1 --format=%cd --date=format:%Y%m%d%H%M.%S HEAD)"
find "$stage" -exec touch -t "$stamp" {} +
(cd "$output" && COPYFILE_DISABLE=1 tar --uid 0 --gid 0 --numeric-owner -cf - "$name/LICENSE" "$name/bin/ergon" | gzip -n -9 > "$name.tar.gz")

(cd "$output" && shasum -a 256 "$name.tar.gz" "$name/bin/ergon" > "$name.sha256" && shasum -a 256 -c "$name.sha256" >/dev/null)
sha="$(awk 'NR==1{print $1}' "$output/$name.sha256")"

# Unpack the archive somewhere else and run what a user would get.
check="$(mktemp -d)"
trap 'rm -rf "$check"' EXIT
tar -xzf "$output/$name.tar.gz" -C "$check"
[ "$("$check/$name/bin/ergon" --version)" = "ergon $version" ] || { echo "The unpacked binary does not run." >&2; exit 1; }

cat <<TEXT

Release candidate for ergon $version at commit $commit$dirty
  archive    $output/$name.tar.gz
  sha256     $sha
  checksums  $output/$name.sha256
  slices     $archs (x86_64 $intel)
  signature  ad hoc, not notarized

Nothing was tagged, pushed or uploaded. When the release is approved, these are the steps:
  git tag -a v$version $commit -m "ergon $version" && git push origin v$version
  cp "$output/$name.tar.gz" ergon-$version-macos-universal.tar.gz
  gh release create v$version ergon-$version-macos-universal.tar.gz --title "ergon $version" --notes-file <notes>
Then give Formula/ergon.rb a stable source next to its head line:
  url "https://github.com/EfeDurmaz16/ergon/archive/refs/tags/v$version.tar.gz"
  sha256 "<shasum -a 256 of that tag tarball>"
TEXT
