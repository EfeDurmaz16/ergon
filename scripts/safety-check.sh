#!/bin/sh
# One run of every safety proof, one line per guarantee in docs/security.md.
#
#   scripts/safety-check.sh            everything, including the proofs that build fixture apps
#                                      and Xcode projects (about ten minutes)
#   scripts/safety-check.sh --quick    the two test suites only; rows whose proof needs a build
#                                      are printed as "not run"
#   scripts/safety-check.sh --keep     keep the logs and print where they are
#
# Each row of a table in docs/security.md names the tests that pin it. A row passes when every
# test it names ran and passed. Rows that name no test (open findings) are printed as "open".
# The exit status is 0 only when no row failed and, without --quick, every named test ran.
#
# Nothing is shown on the screen: ERGON_UI_TESTS is unset, so approvals are answered by the
# tests themselves, and the fixture apps use windows that are never put on screen. No Touch ID
# prompt. The catalog and receipt folders are temporary ones, and the run fails if your real
# Ergon folders changed.
set -u

quick=0
keep=0
for argument in "$@"; do
  case "$argument" in
    --quick) quick=1 ;;
    --keep) keep=1 ;;
    *) echo "usage: scripts/safety-check.sh [--quick] [--keep]" >&2; exit 64 ;;
  esac
done

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d /tmp/ergon-safety.XXXXXX)
cleanup() { [ "$keep" = 1 ] && echo "Logs: $work" || rm -rf "$work"; }
trap cleanup EXIT

unset ERGON_UI_TESTS
export ERGON_CATALOG_DIR="$work/catalog" ERGON_RECEIPTS_DIR="$work/receipts" ERGON_CATALOG_REGISTER=0
mkdir -p "$ERGON_CATALOG_DIR" "$ERGON_RECEIPTS_DIR"
if [ "$quick" = 0 ]; then
  export ERGON_LIVE_BUILD_TESTS=1 ERGON_XCODEBUILD_TESTS=1
else
  unset ERGON_LIVE_BUILD_TESTS ERGON_XCODEBUILD_TESTS
fi

"$root/scripts/check-real-folders.sh" record "$work/folders.txt"

echo "Running the library suite..." >&2
(cd "$root" && swift test --skip RoutingTests) > "$work/root.log" 2>&1
root_status=$?
echo "Running the tools suite..." >&2
(cd "$root/Tools" && swift test) > "$work/tools.log" 2>&1
tools_status=$?

# "pass name" or "fail name" for every test that ran. A test with arguments is one line.
sed -n -E 's/^[^A-Za-z]*Test ([A-Za-z0-9_]+)\(.*\)( with [0-9]+ test cases?)? (passed|failed) after .*/\3 \1/p' "$work/root.log" "$work/tools.log" \
  | sed -e 's/^passed/pass/' -e 's/^failed/fail/' > "$work/results.txt"

awk -v results="$work/results.txt" '
  BEGIN {
    while ((getline line < results) > 0) {
      split(line, part, " ")
      if (part[1] == "fail" || !(part[2] in state)) state[part[2]] = part[1]
    }
  }
  /^#+ / { section = $0; sub(/^#+ /, "", section); next }
  /^\| / && !/^\| *(Claim|Finding|Field|Who|---)/ && !/^\|---/ {
    row = $0
    claim = row; sub(/^\| */, "", claim); sub(/ *\|.*/, "", claim)
    verdict = ""; named = 0; rest = row
    while (match(rest, /`[A-Za-z]+\.[A-Za-z0-9]+`/)) {
      name = substr(rest, RSTART + 1, RLENGTH - 2); sub(/^[A-Za-z]+\./, "", name)
      rest = substr(rest, RSTART + RLENGTH)
      # A citation is a suite and a test; file names such as `receipts.jsonl` are not.
      if (name !~ /^[a-z]/ || name ~ /^(jsonl|json|key|md|swift|sh|head|full|shared)$/) continue
      named++
      if (state[name] == "fail") verdict = "FAIL"
      else if (state[name] != "pass" && verdict != "FAIL") verdict = "not run"
    }
    if (named == 0) {
      if (row ~ /\| *Open/) { open++; printf "open     %s: %s\n", section, claim }
      next
    }
    if (verdict == "") { verdict = "pass"; passed++ } else if (verdict == "FAIL") failed++; else skipped++
    printf "%-8s %s: %s\n", verdict, section, claim
  }
  END {
    printf "\n%d guarantees pass, %d fail, %d not run, %d findings open.\n", passed, failed, skipped, open
    if (failed > 0) exit 1
    if (skipped > 0) exit 2
  }
' "$root/docs/security.md"
rows=$?

status=0
if ! "$root/scripts/check-real-folders.sh" check "$work/folders.txt"; then status=1; fi
if [ "$rows" = 1 ]; then status=1; fi
if [ "$rows" = 2 ] && [ "$quick" = 0 ]; then
  echo "error: some named proofs did not run." >&2
  status=1
fi
if [ "$root_status" != 0 ] || [ "$tools_status" != 0 ]; then
  keep=1
  echo "error: a test outside the table failed (library suite exit $root_status, tools suite exit $tools_status)." >&2
  grep -h -E "recorded an issue|error:" "$work/root.log" "$work/tools.log" | cut -c1-240 | head -20 >&2
  status=1
fi
[ "$status" = 0 ] && echo "Safety check passed." || echo "Safety check FAILED."
exit "$status"
