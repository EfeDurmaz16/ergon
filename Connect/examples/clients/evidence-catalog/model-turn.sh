#!/bin/bash
# Two real Codex model turns (ChatGPT sign-in, no API key) against one `ergon catalog mcp` entry.
# Turn 1 runs with only Timesheet allowed. Then Maccy is registered and allowed, and turn 2 runs
# with the same config file. Everything lives in a temporary home; ~/.codex/auth.json is copied
# into it (read only, removed at the end) and ~/.codex/config.toml is never read.
#
# usage: model-turn.sh <ergon> <Timesheet binary> <Maccy binary> <evidence dir>
# The prompts and tool results are sent to the model provider. Synthetic data only.
set -euo pipefail
ergon=$1 timesheet=$2 maccy=$3 evidence=$4
mkdir -p "$evidence"
root=$(cd "$(mktemp -d -t ergon-catalog-model)" && pwd -P)
trap 'rm -rf "$root"' EXIT
mkdir -m 700 "$root/codex" "$root/work"
install -m 600 "$HOME/.codex/auth.json" "$root/codex/auth.json"
export HOME=$root CFFIXED_USER_HOME=$root TMPDIR=$root CODEX_HOME=$root/codex
export ERGON_CATALOG_DIR=$root/catalog ERGON_RECEIPTS_DIR=$root/receipts ERGON_LOCAL=1
cat > "$CODEX_HOME/config.toml" <<EOF
check_for_update_on_startup = false
cli_auth_credentials_store = "file"
analytics.enabled = false
approval_policy = "never"
features.shell_tool = false
features.apps = false
features.plugins = false
features.hooks = false

# The only MCP entry. Adding an app never changes this file.
[mcp_servers.ergon-catalog]
command = "$ergon"
args = ["catalog", "mcp"]
env_vars = ["HOME", "CFFIXED_USER_HOME", "TMPDIR", "ERGON_CATALOG_DIR", "ERGON_RECEIPTS_DIR", "ERGON_LOCAL"]
startup_timeout_sec = 30
default_tools_approval_mode = "approve"
EOF
bin=$(cd "$(dirname "$ergon")" && pwd -P)
scrub() { sed -e "s#$root#\$PROOF#g" -e "s#${root#/private}#\$PROOF#g" -e "s#$bin#\$ERGON_BIN#g" -e "s#${bin#/private}#\$ERGON_BIN#g"; }
before=$(shasum -a 256 "$CODEX_HOME/config.toml" | cut -d' ' -f1)

turn() {
    codex exec --json --skip-git-repo-check --ephemeral -s read-only -C "$root/work" "$2" \
        > "$root/$1.jsonl" 2> "$root/$1.stderr" || true
    scrub < "$root/$1.jsonl" > "$evidence/$1.jsonl"
}

"$ergon" catalog register "$timesheet" > /dev/null
"$ergon" catalog allow timesheet > /dev/null
turn turn1 "Use the ergon-catalog MCP tools. How many hours are logged on the Acme project? Also list every tool name you have from ergon-catalog. Answer in two short lines."

"$ergon" catalog register "$maccy" enable-testing 2>/dev/null | grep -v ' info org.p0deje' > /dev/null
"$ergon" catalog allow maccy-testing > /dev/null
turn turn2 "Use the ergon-catalog MCP tools. What is the newest item in my clipboard history (item 1)? Also list every tool name you have from ergon-catalog. Answer in two short lines."

after=$(shasum -a 256 "$CODEX_HOME/config.toml" | cut -d' ' -f1)
scrub < "$CODEX_HOME/config.toml" > "$evidence/model-config.toml"
{
    echo "codex: $(codex --version)"
    echo "config sha256 before turn 1: $before"
    echo "config sha256 after turn 2:  $after"
    [ "$before" = "$after" ] && echo "config unchanged: yes" || echo "config unchanged: NO"
} > "$evidence/model-config-hash.txt"
cat "$evidence/model-config-hash.txt"
