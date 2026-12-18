#!/bin/sh
# Guards the developer's own Ergon folders against test runs.
#
#   check-real-folders.sh record <file>   write a listing of the real folders to <file>
#   check-real-folders.sh check <file>    exit 1 if they changed since `record`
#   check-real-folders.sh run <command>   record, run <command> with isolated folders, check
#
# The real folders are ~/Library/Application Support/Ergon/Catalog (every file, size and time)
# and the <app>/Ergon receipts folders under ~/Library/Application Support (which exist).
# `run` sets ERGON_CATALOG_DIR, ERGON_RECEIPTS_DIR and ERGON_CATALOG_REGISTER=0, which apps and
# `ergon` started by the command inherit, for example:
#   ./scripts/check-real-folders.sh run swift test --package-path Tools
set -eu

support="$HOME/Library/Application Support"

listing() {
  if [ -d "$support/Ergon/Catalog" ]; then
    find "$support/Ergon/Catalog" -exec stat -f '%N %z %m' {} + | sort
  fi
  for folder in "$support"/*/Ergon; do
    [ -d "$folder" ] && echo "receipts folder: $folder"
  done
  return 0
}

case "${1:-}" in
  record)
    listing > "$2"
    ;;
  check)
    if ! listing | diff -u "$2" - ; then
      echo "error: the real Ergon folders changed. Some app or ergon run did not use a temporary ERGON_CATALOG_DIR / ERGON_RECEIPTS_DIR." >&2
      exit 1
    fi
    ;;
  run)
    shift
    scratch=$(mktemp -d "${TMPDIR:-/tmp}/ergon-isolated.XXXXXX")
    listing > "$scratch/before.txt"
    status=0
    ERGON_CATALOG_DIR="$scratch/catalog" ERGON_RECEIPTS_DIR="$scratch/receipts" ERGON_CATALOG_REGISTER=0 "$@" || status=$?
    "$0" check "$scratch/before.txt" || status=1
    rm -rf "$scratch"
    exit "$status"
    ;;
  *)
    sed -n '2,13p' "$0" >&2
    exit 64
    ;;
esac
