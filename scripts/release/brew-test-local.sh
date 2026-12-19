#!/usr/bin/env bash
# Install ergon with Homebrew from this checkout's Formula/ergon.rb, run the formula's test,
# then uninstall it again. Nothing is fetched from GitHub except swift-syntax: the formula's
# head URL is pointed at this checkout, at the commit that is checked out now.
#
#   scripts/release/brew-test-local.sh          install, test, uninstall
#   scripts/release/brew-test-local.sh --keep   leave ergon installed afterwards
#
# Uncommitted changes are not part of the test: Homebrew clones the commit.
set -euo pipefail

keep=0
[ "${1:-}" = "--keep" ] && keep=1
[ "${1:-}" = "--help" ] || [ "${1:-}" = "-h" ] && { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }

command -v brew >/dev/null 2>&1 || { echo "brew was not found." >&2; exit 1; }
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
formula="$root/Formula/ergon.rb"
[ -f "$formula" ] || { echo "No Formula/ergon.rb under $root." >&2; exit 1; }
if brew list --formula ergon >/dev/null 2>&1; then
  echo "ergon is already installed with Homebrew. Run 'brew uninstall ergon' first; this test will not replace it." >&2
  exit 1
fi
if [ -n "$(git -C "$root" status --porcelain --untracked-files=no)" ]; then
  echo "note: uncommitted changes are not tested. Homebrew builds commit $(git -C "$root" rev-parse --short HEAD)."
fi

# Homebrew installs formulae from a tap, not from a loose file, so the copy goes into a tap
# that exists only on this Mac and is removed at the end.
branch="ergon-brew-test"
tap="ergon-local/test"
tap_dir="$(brew --repository)/Library/Taps/ergon-local/homebrew-test"
cleanup() {
  status=$?
  if [ "$keep" = 0 ]; then brew uninstall --force "$tap/ergon" >/dev/null 2>&1 || true; fi
  # Without the tap, a kept install stays usable; only `brew upgrade` has nothing to follow.
  rm -rf "$tap_dir"
  rmdir "$(dirname "$tap_dir")" 2>/dev/null || true
  git -C "$root" branch --delete --force "$branch" >/dev/null 2>&1 || true
  exit "$status"
}
trap cleanup EXIT

git -C "$root" branch --force "$branch" HEAD >/dev/null
mkdir -p "$tap_dir/Formula"
sed -e "s|head \"https://github.com/EfeDurmaz16/ergon.git\", branch: \"main\"|head \"file://$root\", using: :git, branch: \"$branch\"|" \
  "$formula" > "$tap_dir/Formula/ergon.rb"
grep -q "file://$root" "$tap_dir/Formula/ergon.rb" || { echo "Formula/ergon.rb has no head line this script knows how to redirect." >&2; exit 1; }
git -C "$tap_dir" init --quiet
git -C "$tap_dir" add -A
git -C "$tap_dir" -c user.name=ergon -c user.email=ergon@localhost commit --quiet -m "local test"

export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_ENV_HINTS=1 HOMEBREW_NO_ANALYTICS=1
brew style "$formula"
brew install --HEAD --build-from-source "$tap/ergon"
brew test "$tap/ergon"
"$(brew --prefix)/bin/ergon" --version

if [ "$keep" = 1 ]; then
  echo "Installed and tested. ergon stays at $(brew --prefix)/bin/ergon; remove it with: brew uninstall ergon"
else
  echo "Installed, tested and uninstalled. Homebrew is as it was."
fi
