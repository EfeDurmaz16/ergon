# Troubleshooting

This page is written by `scripts/render-guides.sh` from the tables in [connect.md](connect.md), which a test ties to the states `ergon doctor` can name. Edit those, not this file.

Run `ergon doctor` in the app's project folder. It changes nothing. Each line that is not `ok` ends with a name in brackets, such as `[app_not_built]`, and usually a `Fix:` line with the command to run. Find the name below. `ergon doctor --fix` applies the fixes that are safe to apply.

An error a client gets during a call is a different list: see [what a client can rely on](mcp.md#what-a-client-can-rely-on).

## A tool call would fail

### swift_missing

`swift --version` does not answer.

### no_project

No `Package.swift` or `.xcodeproj` in the folder.

### manifest_invalid

`ergon.json` cannot be read.

### generated_stale

Generated files do not match `ergon.json` and the sources.

### generated_refused

A generated file was edited by hand, or a selected function changed.

### xcode_project_missing

The `.xcodeproj` named in `ergon.json` has no `project.pbxproj`.

### xcode_target_missing

The project has no app target with the name in `ergon.json`.

### xcode_not_linked

The app target does not link ErgonMCP (`ergon generate` puts it back).

### app_not_built

No executable where the build should be.

### mcp_check_timeout

`<App> mcp --check` did not finish in 20 seconds and was killed.

### mcp_check_failed

`<App> mcp --check` exited with an error.

### hook_missing

A check (FAIL) or preview (warn) that `ergon.json` asks for is not in the app.

Shown as: FAIL or warn.

### tools_mismatch

The built app is older than `ergon.json`.

### socket_folder_unsafe

The live socket folder is not a mode 700 folder you own.

### catalog_unreadable

`allowed.json` cannot be read.

### client_config_invalid

The client's config cannot be read, so `connect` will not edit it.

### client_entry_broken

The entry starts a program that is not there.

### dependency_checkout_missing

That checkout is not there, so the app does not build.

### access_off

AI access is switched off in the app's settings: no tool is listed and every call is refused.

### access_unreadable

`access.json` cannot be read, which the app treats as everything off.

### strong_unavailable

A `--strong` write needs Touch ID or a password, and this Mac has neither.

### receiver_hook_missing

`--receiver hook` generated an `ErgonReceiver<Type>` protocol nothing conforms to.

## It works, but something you probably want is not set up

### ergon_in_build_folder

This `ergon` runs from `.build`, so a client entry would break at the next clean.

### no_manifest

No `ergon.json` yet.

### read_with_effect

A read's function shows signs of changing something that nobody accepted with `--accept-effect`.

### deployment_below_pane

The app deploys below macOS 14: ErgonMCP runs there, but the access pane needs macOS 14 and must be shown inside `if #available(macOS 14, *)`. macOS 13 support was built and verified on macOS 27.2 only.

### socket_stale

The app's socket file is there but nothing listens on it: the app quit without removing it, and is not open.

### live_app_other_build

An app listens at this app's socket path, but its executable is not this project's build (another copy of the app is open).

### build_cache_in_project

An older Ergon build of an Xcode app is still in `.build/xcode` inside the project; builds now go to the cache folder doctor names.

### build_blocked

Something on this Mac would stop `ergon build` before it starts: Pods not installed, a script tool not on PATH, a missing Carthage or binary framework, a submodule not checked out.

### app_not_running

The app has writes and is not open, so writes are refused.

### catalog_entry_invalid

A file in the catalog is not a usable entry.

### catalog_empty

No app has registered (shown outside a project).

### catalog_not_registered

This app is not in the catalog.

### catalog_not_allowed

This app is registered but you have not allowed it.

### catalog_paused

A grant for this app is paused (`ergon catalog resume`).

### catalog_command_changed

This app registered again from another path, so its grant no longer applies.

### client_entry_missing

The client has no Ergon entry.

### client_entry_other_build

A per-app entry starts another build than the one checked.

### dependency_local_path

`ergon.json` points at an Ergon checkout on this Mac and the project has the CI job, which cannot build it. Without the CI job it is printed as ok, with the command for later.

Fix: `ergon upgrade --ergon-url ...`

### access_action_off

Single actions are switched off in the app's settings.

### catalog_client_only

The app is allowed for named clients only, so any other client gets nothing from the catalog.

### catalog_writes_not_allowed

No grant covers the app's writes.

Fix: `ergon catalog allow <app> --writes`

### catalog_tools_not_allowed

No grant covers some reads: added after the grant, or left out with `--only`.

### catalog_client_narrower

A client's own grant replaces the every-client grant for it and leaves tools out.

### catalog_no_launch

Writes are allowed, but no grant lets the catalog open the closed app.

Fix: `--launch`

### example_missing

A read has no recorded example, so `ergon verify` and CI do not check it.

### write_repeatable

A write is `--repeatable`: a client retry runs it again after a second approval.

### live_object_needs_app

An action runs on an open document, window or view, and the app is closed.

### mark_not_added

A `// @ErgonAction` mark is not in `ergon.json`, or differs from it.

Fix: `ergon add --marked`

### mark_invalid

A mark cannot be read, so `ergon add --marked` adds nothing.

### sandbox_container_receipts

The app is sandboxed, so its receipts are in its container, not in `~/Library/Application Support`.

Fix: Read them with `ergon log --dir <the folder it prints>`

### sandbox_catalog_register

A sandboxed app cannot write the shared catalog, so opening it does not register it.

Fix: `ergon catalog register <binary>` after each install.

### old_ergon_long_socket

Sandboxed, and the local Ergon checkout predates long socket paths: the live server does not start.

Fix: Update the checkout and rebuild.

### get_task_allow

The signature has `get-task-allow`, which the notary service refuses.

Fix: Export a Developer ID archive.

### entitlements_dropped

The project sets entitlements but the built signature has none.

Fix: Sign again with `--entitlements`, or let Xcode sign.

### hardened_runtime_off

No hardened runtime in the signature.

Fix: `ENABLE_HARDENED_RUNTIME = YES`; Ergon needs no exception.

### no_timestamp

Ad hoc signature, or no secure timestamp.

Fix: Sign with a Developer ID identity and `--timestamp`

### nested_sandbox_client

A client entry starts the sandboxed app under `sandbox-exec`, where it crashes.

Fix: Start it unsandboxed: `ergon connect <client> --per-app`

### launch_target_under_tmp

The catalog entry's app is under a temporary folder, where its bundle id does not resolve; `--launch` uses the path.

Fix: Register the installed copy before shipping.

## Not checked

### app_binary_unknown

Xcode folder that ergon does not edit, and no `--binary`.

### client_not_installed

The client was not found on this Mac.

## Hints

### call_limits

How many calls a client may make, at once and then per minute: the standard, or the app's own from `--call-limits`.

### write_not_pinned

A write on a live object has no `--context selection`. Right for a write that does not act on a selection, such as "create a new note"; pin one that does.

Shown as: ok, a hint.
