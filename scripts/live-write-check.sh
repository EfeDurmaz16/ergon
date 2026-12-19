#!/bin/sh
# Walks the write path of a real app, with you at the prompt.
#
#   scripts/live-write-check.sh            the whole run: opens the Timesheet example, then asks
#                                          you to press Deny and Approve (six sheets), and for
#                                          Touch ID twice. About three minutes.
#   scripts/live-write-check.sh --closed   stops before the app opens: build and contract check only
#
# It builds a copy of Examples/Timesheet in a temporary folder with two writes:
#   logWork   plain prompt, 10 minute duplicate window
#   clearLog  --strong (Touch ID or password after the prompt), --repeatable
# The copy stores its entries in ~/Library/Application Support/Timesheet/entries.json. If that
# file exists, this script sets it aside first and puts it back at the end. Its catalog entry and
# receipts go to the temporary folder. Nothing else on the Mac is changed.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/ergon-live.XXXXXX")
# The copy's catalog entry and receipts stay in the temporary folder, never the real ones.
export ERGON_CATALOG_DIR="$WORK/catalog" ERGON_RECEIPTS_DIR="$WORK/receipts"
DATA="$HOME/Library/Application Support/Timesheet/entries.json"
APP_PID=""
cleanup() {
    [ -n "$APP_PID" ] && kill "$APP_PID" 2>/dev/null || true
    rm -f "$DATA"
    [ -f "$WORK/entries.backup" ] && mv "$WORK/entries.backup" "$DATA"
    rm -rf "$WORK"
}
trap cleanup EXIT INT TERM
[ -f "$DATA" ] && mv "$DATA" "$WORK/entries.backup"

step() { printf '\n== %s\n' "$1"; }

step "Build the ergon CLI"
swift build --package-path "$ROOT/Tools" --product ergon >/dev/null
ERGON="$(swift build --package-path "$ROOT/Tools" --show-bin-path)/ergon"

step "Copy Timesheet and add two writes"
cp -R "$ROOT/Examples/Timesheet" "$WORK/Timesheet"
rm -rf "$WORK/Timesheet/.build"
cd "$WORK/Timesheet"
cat > Sources/Timesheet/Log.swift <<'SWIFT'
import Foundation

enum TimeLog {
    /// Log minutes on a project for today. Returns the project's new total in minutes.
    static func logWork(project: String, minutes: Int) throws -> Int {
        var sheet = Timesheet.load()
        sheet.entries.append(Entry(project: project, day: "2026-12-18", minutes: minutes, note: ""))
        let url = Timesheet.defaultURL
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(sheet.entries).write(to: url)
        return sheet.entries.filter { $0.project == project }.reduce(0) { $0 + $1.minutes }
    }

    /// Remove every logged entry and go back to the sample data.
    static func clearLog() throws -> String {
        let url = Timesheet.defaultURL
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        return "cleared"
    }
}
SWIFT
"$ERGON" add 'Sources/Timesheet/Timesheet.swift#Timesheet.projects()' --read --ergon-path "$ROOT" >/dev/null
"$ERGON" add 'Sources/Timesheet/Log.swift#TimeLog.logWork(project:minutes:)' --write --limit minutes=1...600 \
    --example '{"project":"Acme","minutes":30}' --expect 335 >/dev/null
"$ERGON" add 'Sources/Timesheet/Log.swift#TimeLog.clearLog()' --write --strong --repeatable \
    --example '{}' --expect '"cleared"' >/dev/null
"$ERGON" list

step "Build the app"
swift build >/dev/null
APP="$(swift build --show-bin-path)/Timesheet"
rm -f "$DATA"

step "1/4 App closed: every write is listed with its rules and refused"
"$ERGON" verify --writes --binary "$APP"

# The same through the one catalog entry, with the catalog of its own set above.
# ERGON_LOCAL=1 keeps this step away from any Timesheet that happens to be open.
"$ERGON" catalog register "$APP" >/dev/null
"$ERGON" catalog allow timesheet --writes >/dev/null
ERGON_LOCAL=1 /usr/bin/python3 -I "$ROOT/scripts/live-catalog.py" "$ERGON" closed

if [ "${1:-}" = "--closed" ]; then
    echo "Stopped before opening the app (--closed)."
    exit 0
fi

step "2/4 App open: Deny, Approve and the duplicate rule"
"$APP" >/dev/null 2>&1 &
APP_PID=$!
sleep 3
echo "Timesheet is open. Watch its window. You will press Deny, then Approve, twice,"
echo "and answer Touch ID once (for clearLog)."
"$ERGON" verify --writes --live --yes --binary "$APP"

step "3/4 Two clients at once"
rm -f "$DATA"
/usr/bin/python3 -I "$ROOT/scripts/live-two-clients.py" "$APP"

step "4/4 One approved write through the catalog"
rm -f "$DATA"
/usr/bin/python3 -I "$ROOT/scripts/live-catalog.py" "$ERGON" live

printf '\nAll four parts passed.\n'
