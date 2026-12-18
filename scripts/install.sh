#!/usr/bin/env bash
# Build the `ergon` CLI from this checkout and install it into a prefix.
#
#   ./scripts/install.sh                  installs to ~/.local/bin/ergon
#   ./scripts/install.sh --prefix DIR     installs to DIR/bin/ergon
#   PREFIX=DIR ./scripts/install.sh       same as --prefix DIR
#
# It never uses sudo and refuses to run as root. Pick a prefix you can write to.
set -euo pipefail

prefix="${PREFIX:-$HOME/.local}"

while [ $# -gt 0 ]; do
  case "$1" in
    --prefix)
      [ $# -ge 2 ] || { echo "--prefix needs a directory" >&2; exit 64; }
      prefix="$2"
      shift 2
      ;;
    --prefix=*)
      prefix="${1#--prefix=}"
      shift
      ;;
    -h|--help)
      sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "unknown option: $1" >&2
      exit 64
      ;;
  esac
done

if [ "$(id -u)" -eq 0 ]; then
  echo "Do not run this as root or with sudo. Choose a prefix you own, for example --prefix \"\$HOME/.local\"." >&2
  exit 1
fi

if [ "$(uname -s)" != "Darwin" ]; then
  echo "ergon builds on macOS only." >&2
  exit 1
fi

if ! command -v swift >/dev/null 2>&1; then
  echo "swift was not found. Install Xcode or the Xcode Command Line Tools, then run this again." >&2
  exit 1
fi

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tools="$root/Tools"
[ -f "$tools/Package.swift" ] || { echo "No Tools/Package.swift under $root. Run this from an Ergon checkout." >&2; exit 1; }

bin_dir="$prefix/bin"

# The debug configuration with the optimiser on. A release build optimises each module as a
# whole on one core, and swift-syntax made that 5 to 9 minutes from nothing; this compiles file
# by file on every core in about a minute and a half, and a scan of 132 files takes 0.11 s
# against 0.04 s (docs/reports/2026-12-19-install-time.md). ERGON_BUILD_FLAGS replaces the
# flags, for example ERGON_BUILD_FLAGS="-c release".
flags=(-c debug -Xswiftc -O)
if [ -n "${ERGON_BUILD_FLAGS:-}" ]; then
  # shellcheck disable=SC2206
  flags=($ERGON_BUILD_FLAGS)
fi

started=$SECONDS
step() { echo ""; echo "[$1/3] $2"; }
# One line a minute while a step is quiet, so a build with no terminal does not look stuck.
quiet_since() {
  local label="$1" from=$SECONDS said=0 minutes
  # Short sleeps, so nothing of this outlives the script by more than a few seconds.
  while sleep 5; do
    minutes=$(( (SECONDS - from) / 60 ))
    if [ "$minutes" -gt "$said" ]; then said=$minutes; echo "  ... still $label, $minutes min so far"; fi
  done
}

step 1 "Fetching swift-syntax and XcodeProj (about 20 s on a first run, then cached)"
swift package resolve --package-path "$tools"

step 2 "Compiling ergon (1 to 2 minutes on Apple silicon from nothing, seconds when little changed; longer on a busy or older Mac)"
quiet_since compiling &
ticker=$!
trap 'kill "$ticker" 2>/dev/null || true' EXIT
status=0
swift build "${flags[@]}" --package-path "$tools" --product ergon || status=$?
kill "$ticker" 2>/dev/null || true
wait "$ticker" 2>/dev/null || true
trap - EXIT
[ "$status" -eq 0 ] || { echo "The build failed after $(( SECONDS - started )) s. The lines above say why." >&2; exit "$status"; }
built="$(swift build "${flags[@]}" --package-path "$tools" --show-bin-path)/ergon"
[ -x "$built" ] || { echo "Build finished but $built is missing." >&2; exit 1; }

step 3 "Installing to $bin_dir"
mkdir -p "$bin_dir"
install -m 0755 "$built" "$bin_dir/ergon"
echo "Installed $("$bin_dir/ergon" --version) to $bin_dir/ergon in $(( SECONDS - started )) s"

case ":$PATH:" in
  *":$bin_dir:"*) ;;
  *)
    echo ""
    echo "$bin_dir is not on your PATH. Add it for your shell (${SHELL:-unknown}):"
    case "$(basename "${SHELL:-zsh}")" in
      fish) echo "  fish_add_path \"$bin_dir\"" ;;
      tcsh|csh) echo "  setenv PATH \"$bin_dir:\$PATH\"     # in ~/.tcshrc or ~/.cshrc" ;;
      bash) echo "  export PATH=\"$bin_dir:\$PATH\"     # in ~/.bash_profile" ;;
      *) echo "  export PATH=\"$bin_dir:\$PATH\"     # in ~/.zshrc" ;;
    esac
    ;;
esac
