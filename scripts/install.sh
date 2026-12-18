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

echo "Building ergon in release mode (the first build fetches swift-syntax and takes a few minutes)..."
swift build -c release --package-path "$tools" --product ergon
built="$(swift build -c release --package-path "$tools" --show-bin-path)/ergon"
[ -x "$built" ] || { echo "Build finished but $built is missing." >&2; exit 1; }

mkdir -p "$bin_dir"
install -m 0755 "$built" "$bin_dir/ergon"
echo "Installed $("$bin_dir/ergon" --version) to $bin_dir/ergon"

case ":$PATH:" in
  *":$bin_dir:"*) ;;
  *)
    echo ""
    echo "$bin_dir is not on your PATH. Add it, for example in ~/.zshrc:"
    echo "  export PATH=\"$bin_dir:\$PATH\""
    ;;
esac
