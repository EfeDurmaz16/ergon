#!/bin/bash
# Runs a command and, when it prints nothing for a while, records where it is stuck.
#
#   scripts/ci-watchdog.sh [--quiet-seconds N] -- command [arguments...]
#
# The command's output goes to this terminal as it comes. When no new output has come for
# N seconds (300 by default), every process the command started is sampled with `sample`,
# the stacks of each thread are printed, the processes are stopped, and this script exits 124.
# Otherwise it exits with the command's own status.
#
# This exists for CI: a test run that hangs on a hosted runner says nothing before the job's
# time limit ends it, and a job that is cancelled keeps no record of what each thread waited on.
set -u

quiet=300
while [ $# -gt 0 ]; do
    case "$1" in
        --quiet-seconds) quiet="$2"; shift 2 ;;
        --) shift; break ;;
        *) break ;;
    esac
done
if [ $# -eq 0 ]; then
    echo "usage: scripts/ci-watchdog.sh [--quiet-seconds N] -- command [arguments...]" >&2
    exit 64
fi

folder=$(mktemp -d "${TMPDIR:-/tmp}/ergon-watchdog.XXXXXX")
log="$folder/output.log"
: > "$log"

"$@" > >(tee -a "$log") 2>&1 &
child=$!

# Every process below `root`, deepest last.
descendants() {
    local root=$1 kid
    for kid in $(pgrep -P "$root" 2>/dev/null); do
        echo "$kid"
        descendants "$kid"
    done
}

last_size=0
last_change=$(date +%s)
while kill -0 "$child" 2>/dev/null; do
    sleep 10
    size=$(wc -c < "$log" | tr -d ' ')
    now=$(date +%s)
    if [ "$size" != "$last_size" ]; then
        last_size=$size
        last_change=$now
        continue
    fi
    if [ $((now - last_change)) -lt "$quiet" ]; then continue; fi

    echo
    echo "ci-watchdog: no output for ${quiet}s. Sampling every process the command started."
    for pid in $(descendants "$child"); do
        name=$(ps -o comm= -p "$pid" 2>/dev/null) || continue
        echo
        echo "===== $pid $name"
        ps -o pid,ppid,%cpu,etime,command -p "$pid" 2>/dev/null | cut -c1-240
        if sample "$pid" 3 -mayDie -file "$folder/$pid.sample" > /dev/null 2>&1; then
            # The call graph, without the binary image list that follows it.
            sed -n '/^Call graph:/,/^Total number in stack/p' "$folder/$pid.sample" | cut -c1-220 | head -400
        else
            echo "(sample failed)"
        fi
    done
    for pid in $(descendants "$child") "$child"; do kill -TERM "$pid" 2>/dev/null; done
    sleep 5
    for pid in $(descendants "$child") "$child"; do kill -KILL "$pid" 2>/dev/null; done
    wait "$child" 2>/dev/null
    echo "ci-watchdog: stopped the command after ${quiet}s without output." >&2
    exit 124
done

wait "$child"
