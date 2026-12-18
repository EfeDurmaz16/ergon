# Clean-room quickstart log
06:27:43 start (worktree at f5c4a33)
06:28:02 read README.md. No mention of `ergon scan/add/verify` or `mcp --check`. Swift path: follow "Use a Swift or JavaScript function" -> Connect/first-call.md
06:28:19 GAP-1 (blocker for doc-only user): no .md file on f5c4a33 mentions `ergon scan`, `ergon add`, `ergon verify` or `mcp --check`. Tools/ has no README. Found the CLI only by `ls Tools/Sources`. Falling back to `--help` output as the only docs.

## 06:28:31 build ergon CLI (guessed command, no docs)
```
$ swift build --package-path Tools --product ergon

Fetching https://github.com/swiftlang/swift-syntax.git from cache
Fetched https://github.com/swiftlang/swift-syntax.git from cache (0.94s)
Computing version for https://github.com/swiftlang/swift-syntax.git
Computed https://github.com/swiftlang/swift-syntax.git at 604.0.0 (1.46s)
Computed https://github.com/swiftlang/swift-syntax.git at 604.0.0 (0.00s)
Creating working copy for https://github.com/swiftlang/swift-syntax.git
Working copy of https://github.com/swiftlang/swift-syntax.git resolved at 604.0.0
Building for debugging...
[Constructing description]
[Pre-planning 1 / 430]
[Planning deferred tasks]
[91 / 197]
[100 / 205] SwiftSyntax603
[102 / 221]
[142 / 234] SwiftSyntax602
[169 / 235]
[170 / 235]
[193 / 274] SwiftSyntax
[203 / 306]
[214 / 306]
[220 / 306]
[241 / 306] SwiftSyntax
[244 / 306]
[246 / 306]
[251 / 306]
[253 / 306]
[254 / 306]
[259 / 306] ErgonVerify
[265 / 306] SwiftSyntax
[265 / 306] ErgonVerify
[267 / 306] SwiftSyntax
[274 / 307] SwiftSyntax
[291 / 326] SwiftParser
[293 / 326] SwiftParser
[300 / 327] SwiftParser
[301 / 327] ErgonScan
[311 / 337] SwiftSyntax
[311 / 337] ErgonScan
[318 / 338] ErgonScan
[320 / 347]
[328 / 347] ErgonAdd
[337 / 348] ErgonAdd
[340 / 350] ergon-product
[341 / 350] ergon-product
[342 / 350] SwiftSyntax
[345 / 350] SwiftParser
[348 / 350] ergon-product
Build complete! (11,28 sec)
```
exit=0 elapsed=15.48s

## 06:28:50 ergon --help
```
$ /private/tmp/ergon-quickstart/Tools/.build/out/Products/Debug/ergon --help

usage:
  ergon scan [path] [--json] [--include-tests]
  ergon add <candidate-id> (--read | --write) [--name tool] [--description text] [--target name-or-folder]
            [--project path] [--ergon-path path | --ergon-url url --ergon-from version]
            [--example '<arguments json>' --expect '<expected json>'] [--dry-run] [--force]
  ergon remove <tool-name> [--project path] [--dry-run] [--force]
  ergon generate [--project path] [--dry-run] [--force]
  ergon list [--project path]
  ergon verify [--project path] [--tool name --arguments '<json>' --expected '<json>'] [--binary path]
               [--direct] [--repeat N] [--json]

  scan      Read Swift sources (files only: nothing is compiled, run, or uploaded) and list functions,
            methods, computed properties, and App Intents that could become MCP tools.
  add       Select a candidate in ergon.json and regenerate the binding. You must say --read or --write.
  remove    Drop a tool from ergon.json and regenerate. Removing the last one undoes the entry change.
  generate  Rebuild generated files from ergon.json and the current sources.
  list      Show the selected tools.
  verify    Call each tool through a real Codex client (an isolated `codex app-server`) and compare
            the result with the expected JSON. --direct speaks MCP to the app itself instead.

Every change is printed as a diff before it is written. --dry-run stops after the diff.
Generated files carry an `ergon:generated` hash line; a hand-edited one is refused unless --force.
```
exit=0 elapsed=.33s

GAP-2: no per-subcommand help (`ergon add --help` prints the global usage). Help says nothing about how the app becomes an MCP server (`<app> mcp`), nor `mcp --check`, nor the Codex version / login requirement for verify.

06:29:18 own app setup (Pantry: @MainActor store with shared singleton, method, computed property, free function). Not counted as Ergon time.


## 06:29:24 scan
```
$ /tmp/ergon-quickstart/Tools/.build/out/Products/Debug/ergon scan .

Scanned 2 Swift files in /private/tmp/ergon-qs-run/Pantry
Nothing is selected. Review each candidate, then choose what to expose with `ergon add`.

Sources/Pantry/Pantry.swift
  21:10    method           Pantry.expiringSoon(withinDays:)
           func expiringSoon(withinDays days: Int) -> [String]
           bindable   (days: integer) -> [string]   receiver: Pantry.shared
  28:9     computedProperty Pantry.totalGrams
           var totalGrams: Int { get }
           bindable   () -> integer   receiver: Pantry.shared
  31:10    method           Pantry.use(_:grams:)
           func use(_ name: String, grams: Int) -> Int
           bindable   (name: string, grams: integer) -> integer   receiver: Pantry.shared
           hints      assignsState(items[i].grams)
  39:6     function         grams(fromKilograms:)
           func grams(fromKilograms kg: Double) -> Int
           bindable   (kg: number) -> integer

4 candidates: 4 bindable, 0 not bindable, 0 App Intents
skipped or capped: excludedDirectory 2, packageManifestSkipped 1 (see --json `limits`)
Effect hints are evidence only. You decide whether each tool reads or writes.
Scan took 0.03 s.
```
exit=0 elapsed=.05s

## 06:29:28 add (dry-run)
```
$ /tmp/ergon-quickstart/Tools/.build/out/Products/Debug/ergon add Pantry.expiringSoon(withinDays:) --read --ergon-path /tmp/ergon-quickstart --example {"days":3} --expect ["spinach","milk"] --dry-run

No candidate with id Pantry.expiringSoon(withinDays:). Run `ergon scan` to list ids.
```
exit=1 elapsed=.03s

GAP-3: `ergon scan` text output never prints the candidate id. The obvious guess (the printed symbol `Pantry.expiringSoon(withinDays:)`) fails with 'No candidate with id'. Real id is `Sources/Pantry/Pantry.swift#Pantry.expiringSoon(withinDays:)`, found only via `--json`. Cost ~1.5 min.

## 06:29:36 add (dry-run, json id)
```
$ /tmp/ergon-quickstart/Tools/.build/out/Products/Debug/ergon add Sources/Pantry/Pantry.swift#Pantry.expiringSoon(withinDays:) --read --ergon-path /tmp/ergon-quickstart --example {"days":3} --expect ["spinach","milk"] --dry-run

--- /dev/null
+++ b/Sources/Pantry/ErgonActions.generated.swift
@@ -0,0 +1,26 @@
+// ergon:generated sha256:157eee4ddead6e81d9b91eddf8426412807068c7719f94b5b49397ae5bc2177e. Do not edit; run `ergon generate`.
+import ErgonMCP
+import Foundation
+
+/// Actions selected in ergon.json, exposed by `Pantry mcp`.
+enum ErgonActions {
+    static var all: [DynamicTool] {
+        var tools: [DynamicTool] = []
+        tools.append(
+            DynamicTool.read(
+                "expiringSoon", description: "Names of items that expire within the given number of days, soonest first.",
+                inputs: [
+                    .input("days", Int.self),
+                ],
+                run: { @MainActor (inputs: ActionInputs) async throws -> [String] in
+                    let days: Int = try inputs.required("days")
+                    return Pantry.shared.expiringSoon(withinDays: days)
+                }
+            )
+        )
+        return tools
+    }
+
+    static let reads: Set<String> = ["expiringSoon"]
+    static let writes: Set<String> = []
+}
# Sources/Pantry/main.swift: Two marked lines start the MCP server for `Pantry mcp` before the app runs.
--- a/Sources/Pantry/main.swift
+++ b/Sources/Pantry/main.swift
@@ -1,4 +1,6 @@
 import Foundation
+import ErgonMCP // ergon:entry
+MCPServer.serveIfRequested(name: "Pantry", actions: ErgonActions.all, reads: ErgonActions.reads, writes: ErgonActions.writes) // ergon:entry
 
 let pantry = Pantry.shared
 print("Expiring in 3 days:", pantry.expiringSoon(withinDays: 3).joined(separator: ", "))
# Package.swift: Adds the ergon package and the ErgonMCP product to Pantry.
--- a/Package.swift
+++ b/Package.swift
@@ -4,7 +4,10 @@
 let package = Package(
     name: "Pantry",
     platforms: [.macOS(.v14)],
+    dependencies: [
+        .package(path: "/private/tmp/ergon-quickstart"),
+    ],
     targets: [
-        .executableTarget(name: "Pantry")
+        .executableTarget(name: "Pantry", dependencies: [.product(name: "ErgonMCP", package: "ergon-quickstart")])
     ]
 )
--- /dev/null
+++ b/ergon.json
@@ -0,0 +1,34 @@
+{
+  "actions" : [
+    {
+      "description" : "Names of items that expire within the given number of days, soonest first.",
+      "effect" : "read",
+      "id" : "Sources/Pantry/Pantry.swift#Pantry.expiringSoon(withinDays:)",
+      "name" : "expiringSoon",
+      "snapshot" : "sha256:85ed8e9e8d57b938c7078767113fed45cb31259c2ba714049bf85d3a64f6b5ff",
+      "verify" : {
+        "arguments" : {
+          "days" : 3
+        },
+        "expected" : [
+          "spinach",
+          "milk"
+        ]
+      }
+    }
+  ],
+  "app" : "Pantry",
+  "entry" : {
+    "file" : "Sources/Pantry/main.swift",
+    "style" : "mainSwift"
+  },
+  "ergon" : {
+    "path" : "/private/tmp/ergon-quickstart"
+  },
+  "target" : {
+    "kind" : "swiftpm",
+    "name" : "Pantry",
+    "path" : "Sources/Pantry"
+  },
+  "version" : 1
+}
Dry run: 4 file(s) would change. Nothing was written.
```
exit=0 elapsed=.03s

## 06:29:41 add (write)
```
$ /tmp/ergon-quickstart/Tools/.build/out/Products/Debug/ergon add Sources/Pantry/Pantry.swift#Pantry.expiringSoon(withinDays:) --read --ergon-path /tmp/ergon-quickstart --example {"days":3} --expect ["spinach","milk"]

--- /dev/null
+++ b/Sources/Pantry/ErgonActions.generated.swift
@@ -0,0 +1,26 @@
+// ergon:generated sha256:157eee4ddead6e81d9b91eddf8426412807068c7719f94b5b49397ae5bc2177e. Do not edit; run `ergon generate`.
+import ErgonMCP
+import Foundation
+
+/// Actions selected in ergon.json, exposed by `Pantry mcp`.
+enum ErgonActions {
+    static var all: [DynamicTool] {
+        var tools: [DynamicTool] = []
+        tools.append(
+            DynamicTool.read(
+                "expiringSoon", description: "Names of items that expire within the given number of days, soonest first.",
+                inputs: [
+                    .input("days", Int.self),
+                ],
+                run: { @MainActor (inputs: ActionInputs) async throws -> [String] in
+                    let days: Int = try inputs.required("days")
+                    return Pantry.shared.expiringSoon(withinDays: days)
+                }
+            )
+        )
+        return tools
+    }
+
+    static let reads: Set<String> = ["expiringSoon"]
+    static let writes: Set<String> = []
+}
# Sources/Pantry/main.swift: Two marked lines start the MCP server for `Pantry mcp` before the app runs.
--- a/Sources/Pantry/main.swift
+++ b/Sources/Pantry/main.swift
@@ -1,4 +1,6 @@
 import Foundation
+import ErgonMCP // ergon:entry
+MCPServer.serveIfRequested(name: "Pantry", actions: ErgonActions.all, reads: ErgonActions.reads, writes: ErgonActions.writes) // ergon:entry
 
 let pantry = Pantry.shared
 print("Expiring in 3 days:", pantry.expiringSoon(withinDays: 3).joined(separator: ", "))
# Package.swift: Adds the ergon package and the ErgonMCP product to Pantry.
--- a/Package.swift
+++ b/Package.swift
@@ -4,7 +4,10 @@
 let package = Package(
     name: "Pantry",
     platforms: [.macOS(.v14)],
+    dependencies: [
+        .package(path: "/private/tmp/ergon-quickstart"),
+    ],
     targets: [
-        .executableTarget(name: "Pantry")
+        .executableTarget(name: "Pantry", dependencies: [.product(name: "ErgonMCP", package: "ergon-quickstart")])
     ]
 )
--- /dev/null
+++ b/ergon.json
@@ -0,0 +1,34 @@
+{
+  "actions" : [
+    {
+      "description" : "Names of items that expire within the given number of days, soonest first.",
+      "effect" : "read",
+      "id" : "Sources/Pantry/Pantry.swift#Pantry.expiringSoon(withinDays:)",
+      "name" : "expiringSoon",
+      "snapshot" : "sha256:85ed8e9e8d57b938c7078767113fed45cb31259c2ba714049bf85d3a64f6b5ff",
+      "verify" : {
+        "arguments" : {
+          "days" : 3
+        },
+        "expected" : [
+          "spinach",
+          "milk"
+        ]
+      }
+    }
+  ],
+  "app" : "Pantry",
+  "entry" : {
+    "file" : "Sources/Pantry/main.swift",
+    "style" : "mainSwift"
+  },
+  "ergon" : {
+    "path" : "/private/tmp/ergon-quickstart"
+  },
+  "target" : {
+    "kind" : "swiftpm",
+    "name" : "Pantry",
+    "path" : "Sources/Pantry"
+  },
+  "version" : 1
+}
Wrote 4 file(s): Sources/Pantry/ErgonActions.generated.swift, Sources/Pantry/main.swift, Package.swift, ergon.json

Next:
  swift build --package-path /private/tmp/ergon-qs-run/Pantry
  /private/tmp/ergon-qs-run/Pantry/.build/debug/Pantry mcp --check
  ergon verify

Claude Desktop (claude_desktop_config.json, under "mcpServers"):
  "Pantry": { "command": "/private/tmp/ergon-qs-run/Pantry/.build/debug/Pantry", "args": ["mcp"] }
Codex (~/.codex/config.toml):
  [mcp_servers.Pantry]
  command = "/private/tmp/ergon-qs-run/Pantry/.build/debug/Pantry"
  args = ["mcp"]
  startup_timeout_sec = 30
```
exit=0 elapsed=.04s

## 06:29:41 build
```
$ swift build

Building for debugging...
[Planning deferred tasks]
[16 / 39]
[17 / 40] ErgonCore
[30 / 74]
[36 / 74]
[51 / 74] ErgonCore
[58 / 75] ErgonCore
[58 / 75] ErgonMCP
[68 / 77] ErgonMCP
[70 / 77] ErgonMCP
[76 / 81] Pantry-product
[79 / 81] Pantry-product
Build complete! (2,69 sec)
```
exit=0 elapsed=4.18s

## 06:29:53 mcp --check (path printed by add)
```
$ /tmp/ergon-qs-run/Pantry/.build/debug/Pantry mcp --check

expiringSoon	read
```
exit=0 elapsed=.22s

GAP-4: add's Next: block says bare `ergon verify`, but nothing documents installing `ergon` on PATH. Used the absolute built binary path.
GAP-5: add prints a snippet for ~/.codex/config.toml and claude_desktop_config.json; it is not clear whether `ergon verify` needs that edit first (it does not, per help text 'isolated codex app-server', but a newcomer may paste it into the real config).

## 06:30:02 verify (codex)
```
$ /tmp/ergon-quickstart/Tools/.build/out/Products/Debug/ergon verify

Path: Codex app-server (codex-cli 0.172.0)
Server: /private/tmp/ergon-qs-run/Pantry/.build/out/Products/Debug/Pantry mcp
verified	expiringSoon {"days":3}	expected ["spinach","milk"]	actual ["spinach","milk"]	[codex]
1/1 verified.
```
exit=0 elapsed=3.43s

## 06:30:12 add computed property
```
$ /tmp/ergon-quickstart/Tools/.build/out/Products/Debug/ergon add Sources/Pantry/Pantry.swift#Pantry.totalGrams --read --example {} --expect 2450

--- a/Sources/Pantry/ErgonActions.generated.swift
+++ b/Sources/Pantry/ErgonActions.generated.swift
@@ -1,4 +1,4 @@
-// ergon:generated sha256:157eee4ddead6e81d9b91eddf8426412807068c7719f94b5b49397ae5bc2177e. Do not edit; run `ergon generate`.
+// ergon:generated sha256:f273b5097dc19299f4bad4114800849d470106d1a2d41af257f0e91c1ecdb3f6. Do not edit; run `ergon generate`.
 import ErgonMCP
 import Foundation
 
@@ -18,9 +18,18 @@
                 }
             )
         )
+        tools.append(
+            DynamicTool.read(
+                "totalGrams", description: "Total grams on hand.",
+                inputs: [],
+                run: { @MainActor (inputs: ActionInputs) async throws -> Int in
+                    return Pantry.shared.totalGrams
+                }
+            )
+        )
         return tools
     }
 
-    static let reads: Set<String> = ["expiringSoon"]
+    static let reads: Set<String> = ["expiringSoon", "totalGrams"]
     static let writes: Set<String> = []
 }
--- a/ergon.json
+++ b/ergon.json
@@ -15,6 +15,19 @@
           "milk"
         ]
       }
+    },
+    {
+      "description" : "Total grams on hand.",
+      "effect" : "read",
+      "id" : "Sources/Pantry/Pantry.swift#Pantry.totalGrams",
+      "name" : "totalGrams",
+      "snapshot" : "sha256:2b82ce02ffbb1577781ab7e73eab0b8a7c8f4b67ac80df5574df5cece38c1282",
+      "verify" : {
+        "arguments" : {
+
+        },
+        "expected" : 2450
+      }
     }
   ],
   "app" : "Pantry",
Wrote 2 file(s): Sources/Pantry/ErgonActions.generated.swift, ergon.json

Next:
  swift build --package-path /private/tmp/ergon-qs-run/Pantry
  /private/tmp/ergon-qs-run/Pantry/.build/debug/Pantry mcp --check
  ergon verify

Claude Desktop (claude_desktop_config.json, under "mcpServers"):
  "Pantry": { "command": "/private/tmp/ergon-qs-run/Pantry/.build/debug/Pantry", "args": ["mcp"] }
Codex (~/.codex/config.toml):
  [mcp_servers.Pantry]
  command = "/private/tmp/ergon-qs-run/Pantry/.build/debug/Pantry"
  args = ["mcp"]
  startup_timeout_sec = 30
```
exit=0 elapsed=.05s

## 06:30:12 add free function
```
$ /tmp/ergon-quickstart/Tools/.build/out/Products/Debug/ergon add Sources/Pantry/Pantry.swift#grams(fromKilograms:) --read --example {"kg":1.5} --expect 1500

--- a/Sources/Pantry/ErgonActions.generated.swift
+++ b/Sources/Pantry/ErgonActions.generated.swift
@@ -1,4 +1,4 @@
-// ergon:generated sha256:f273b5097dc19299f4bad4114800849d470106d1a2d41af257f0e91c1ecdb3f6. Do not edit; run `ergon generate`.
+// ergon:generated sha256:5b86d683766f646dc16c5bee14bcc2670d3718d8035bd7f503b90359cf1b5dab. Do not edit; run `ergon generate`.
 import ErgonMCP
 import Foundation
 
@@ -20,6 +20,18 @@
         )
         tools.append(
             DynamicTool.read(
+                "grams", description: "Converts kilograms to grams, rounding down.",
+                inputs: [
+                    .input("kg", Double.self),
+                ],
+                run: { @MainActor (inputs: ActionInputs) async throws -> Int in
+                    let kg: Double = try inputs.required("kg")
+                    return grams(fromKilograms: kg)
+                }
+            )
+        )
+        tools.append(
+            DynamicTool.read(
                 "totalGrams", description: "Total grams on hand.",
                 inputs: [],
                 run: { @MainActor (inputs: ActionInputs) async throws -> Int in
@@ -30,6 +42,6 @@
         return tools
     }
 
-    static let reads: Set<String> = ["expiringSoon", "totalGrams"]
+    static let reads: Set<String> = ["expiringSoon", "grams", "totalGrams"]
     static let writes: Set<String> = []
 }
--- a/ergon.json
+++ b/ergon.json
@@ -17,6 +17,19 @@
       }
     },
     {
+      "description" : "Converts kilograms to grams, rounding down.",
+      "effect" : "read",
+      "id" : "Sources/Pantry/Pantry.swift#grams(fromKilograms:)",
+      "name" : "grams",
+      "snapshot" : "sha256:018abdd53a28fdace0604b6bc09c078f873ba25a221b4369b8c00ec2f0070a1e",
+      "verify" : {
+        "arguments" : {
+          "kg" : 1.5
+        },
+        "expected" : 1500
+      }
+    },
+    {
       "description" : "Total grams on hand.",
       "effect" : "read",
       "id" : "Sources/Pantry/Pantry.swift#Pantry.totalGrams",
Wrote 2 file(s): Sources/Pantry/ErgonActions.generated.swift, ergon.json

Next:
  swift build --package-path /private/tmp/ergon-qs-run/Pantry
  /private/tmp/ergon-qs-run/Pantry/.build/debug/Pantry mcp --check
  ergon verify

Claude Desktop (claude_desktop_config.json, under "mcpServers"):
  "Pantry": { "command": "/private/tmp/ergon-qs-run/Pantry/.build/debug/Pantry", "args": ["mcp"] }
Codex (~/.codex/config.toml):
  [mcp_servers.Pantry]
  command = "/private/tmp/ergon-qs-run/Pantry/.build/debug/Pantry"
  args = ["mcp"]
  startup_timeout_sec = 30
```
exit=0 elapsed=.03s

## 06:30:12 add write
```
$ /tmp/ergon-quickstart/Tools/.build/out/Products/Debug/ergon add Sources/Pantry/Pantry.swift#Pantry.use(_:grams:) --write --example {"name":"rice","grams":100} --expect 800

--- a/Sources/Pantry/ErgonActions.generated.swift
+++ b/Sources/Pantry/ErgonActions.generated.swift
@@ -1,4 +1,4 @@
-// ergon:generated sha256:5b86d683766f646dc16c5bee14bcc2670d3718d8035bd7f503b90359cf1b5dab. Do not edit; run `ergon generate`.
+// ergon:generated sha256:be2f4567db7d77f296f7d79039b7c96da38678323179127319e4c9b0c21b4c75. Do not edit; run `ergon generate`.
 import ErgonMCP
 import Foundation
 
@@ -39,9 +39,24 @@
                 }
             )
         )
+        tools.append(
+            DynamicTool.approvalRequired(
+                "use", description: "Remove grams of an item. Returns the grams left.",
+                inputs: [
+                    .input("name", String.self),
+                    .input("grams", Int.self),
+                ],
+                preview: { inputs in ActionPreview(title: "use", detail: inputs.arguments.jsonString) },
+                run: { @MainActor (inputs: ActionInputs) async throws -> Int in
+                    let name: String = try inputs.required("name")
+                    let grams: Int = try inputs.required("grams")
+                    return Pantry.shared.use(name, grams: grams)
+                }
+            )
+        )
         return tools
     }
 
     static let reads: Set<String> = ["expiringSoon", "grams", "totalGrams"]
-    static let writes: Set<String> = []
+    static let writes: Set<String> = ["use"]
 }
--- a/ergon.json
+++ b/ergon.json
@@ -41,6 +41,20 @@
         },
         "expected" : 2450
       }
+    },
+    {
+      "description" : "Remove grams of an item. Returns the grams left.",
+      "effect" : "write",
+      "id" : "Sources/Pantry/Pantry.swift#Pantry.use(_:grams:)",
+      "name" : "use",
+      "snapshot" : "sha256:7dc184e9b4e2efc144c5760e1949d90e0aa4c44b8ad28a82d5843fff801c1f9e",
+      "verify" : {
+        "arguments" : {
+          "grams" : 100,
+          "name" : "rice"
+        },
+        "expected" : 800
+      }
     }
   ],
   "app" : "Pantry",
Wrote 2 file(s): Sources/Pantry/ErgonActions.generated.swift, ergon.json

Next:
  swift build --package-path /private/tmp/ergon-qs-run/Pantry
  /private/tmp/ergon-qs-run/Pantry/.build/debug/Pantry mcp --check
  ergon verify

Claude Desktop (claude_desktop_config.json, under "mcpServers"):
  "Pantry": { "command": "/private/tmp/ergon-qs-run/Pantry/.build/debug/Pantry", "args": ["mcp"] }
Codex (~/.codex/config.toml):
  [mcp_servers.Pantry]
  command = "/private/tmp/ergon-qs-run/Pantry/.build/debug/Pantry"
  args = ["mcp"]
  startup_timeout_sec = 30

Writes are denied until the app passes confirmWrite to MCPServer.serveIfRequested.
```
exit=0 elapsed=.03s

## 06:30:17 rebuild
```
$ swift build

Building for debugging...
[1 / 3]
[2 / 3] Pantry-product
[4 / 5] Pantry-product
[7 / 10] Pantry-product
[8 / 10] Pantry-product
Build complete! (1,07 sec)
```
exit=0 elapsed=1.66s

## 06:30:19 mcp --check (4 tools)
```
$ .build/debug/Pantry mcp --check

expiringSoon	read
grams	read
totalGrams	read
use	write
```
exit=0 elapsed=.22s

## 06:30:19 verify all, repeat 5
```
$ /tmp/ergon-quickstart/Tools/.build/out/Products/Debug/ergon verify --repeat 5

Path: Codex app-server (codex-cli 0.172.0)
Server: /private/tmp/ergon-qs-run/Pantry/.build/out/Products/Debug/Pantry mcp
verified	expiringSoon {"days":3}	expected ["spinach","milk"]	actual ["spinach","milk"]	[codex]
verified	grams {"kg":1.5}	expected 1500	actual 1500	[codex]
verified	totalGrams {}	expected 2450	actual 2450	[codex]
FAILED	use {"grams":100,"name":"rice"}	expected 800	actual -	[codex]
	Verification requires a read-only tool: use must set readOnlyHint to true and must not set destructiveHint. Annotations: {"destructiveHint":true,"idempotentHint":false,"readOnlyHint":false}.
3/4 verified.
```
exit=1 elapsed=3.17s

## 06:30:28 verify one tool json repeat 10
```
$ /tmp/ergon-quickstart/Tools/.build/out/Products/Debug/ergon verify --tool totalGrams --arguments {} --expected 2450 --repeat 10 --json

[
  {
    "actual" : 2450,
    "actualSource" : "structuredContent",
    "arguments" : {

    },
    "client" : "codex",
    "codexVersion" : "codex-cli 0.172.0",
    "discoveryMs" : 2.429458,
    "expected" : 2450,
    "firstCallMs" : 1.8204580000000001,
    "serverCommand" : [
      "/private/tmp/ergon-qs-run/Pantry/.build/out/Products/Debug/Pantry",
      "mcp"
    ],
    "startupMs" : 497.475542,
    "tool" : "totalGrams",
    "verified" : true,
    "warmMs" : [
      1.217959,
      1.057208,
      0.842791,
      0.756292,
      0.6865,
      0.6745829999999999,
      0.6815840000000001,
      0.760583,
      0.724375,
      0.850542
    ],
    "warmP50Ms" : 0.756292,
    "warmP95Ms" : 1.217959,
    "warnings" : [

    ]
  }
]
```
exit=0 elapsed=2.07s

## 06:30:30 verify type mismatch (string vs int)
```
$ /tmp/ergon-quickstart/Tools/.build/out/Products/Debug/ergon verify --tool totalGrams --arguments {} --expected "2450"

Path: Codex app-server (codex-cli 0.172.0)
Server: /private/tmp/ergon-qs-run/Pantry/.build/out/Products/Debug/Pantry mcp
FAILED	totalGrams {}	expected "2450"	actual 2450	[codex]
	Wrong type at $: expected string, got integer 2450.
0/1 verified.
```
exit=1 elapsed=2.26s

## 06:30:33 verify --direct
```
$ /tmp/ergon-quickstart/Tools/.build/out/Products/Debug/ergon verify --direct

Path: direct MCP over stdio, not a Codex verification
Server: /private/tmp/ergon-qs-run/Pantry/.build/out/Products/Debug/Pantry mcp
verified	expiringSoon {"days":3}	expected ["spinach","milk"]	actual ["spinach","milk"]	[direct]
verified	grams {"kg":1.5}	expected 1500	actual 1500	[direct]
verified	totalGrams {}	expected 2450	actual 2450	[direct]
FAILED	use {"grams":100,"name":"rice"}	expected 800	actual -	[direct]
	Verification requires a read-only tool: use must set readOnlyHint to true and must not set destructiveHint. Annotations: {"destructiveHint":true,"idempotentHint":false,"readOnlyHint":false}.
3/4 verified.
```
exit=1 elapsed=.54s

## 06:30:40 re-add same candidate
```
$ /tmp/ergon-quickstart/Tools/.build/out/Products/Debug/ergon add Sources/Pantry/Pantry.swift#grams(fromKilograms:) --read

No changes. The project already matches ergon.json.

Next:
  swift build --package-path /private/tmp/ergon-qs-run/Pantry
  /private/tmp/ergon-qs-run/Pantry/.build/debug/Pantry mcp --check
  ergon verify

Claude Desktop (claude_desktop_config.json, under "mcpServers"):
  "Pantry": { "command": "/private/tmp/ergon-qs-run/Pantry/.build/debug/Pantry", "args": ["mcp"] }
Codex (~/.codex/config.toml):
  [mcp_servers.Pantry]
  command = "/private/tmp/ergon-qs-run/Pantry/.build/debug/Pantry"
  args = ["mcp"]
  startup_timeout_sec = 30

Writes are denied until the app passes confirmWrite to MCPServer.serveIfRequested.
```
exit=0 elapsed=.03s

## 06:30:40 build after source signature change
```
$ swift build

Building for debugging...
[1 / 1]
[2 / 5] Pantry-product
[4 / 7] Pantry-product
[7 / 9] Pantry-product
[9 / 11] Pantry-product
Build complete! (1,26 sec)
```
exit=0 elapsed=1.76s

## 06:30:41 generate after drift
```
$ /tmp/ergon-quickstart/Tools/.build/out/Products/Debug/ergon generate

grams: Sources/Pantry/Pantry.swift#grams(fromKilograms:) is no longer in the sources. Run `ergon remove grams` or restore it.
```
exit=1 elapsed=.02s

## 06:30:41 verify after drift
```
$ /tmp/ergon-quickstart/Tools/.build/out/Products/Debug/ergon verify --direct

Path: direct MCP over stdio, not a Codex verification
Server: /private/tmp/ergon-qs-run/Pantry/.build/out/Products/Debug/Pantry mcp
verified	expiringSoon {"days":3}	expected ["spinach","milk"]	actual ["spinach","milk"]	[direct]
verified	grams {"kg":1.5}	expected 1500	actual 1500	[direct]
verified	totalGrams {}	expected 2450	actual 2450	[direct]
FAILED	use {"grams":100,"name":"rice"}	expected 800	actual -	[direct]
	Verification requires a read-only tool: use must set readOnlyHint to true and must not set destructiveHint. Annotations: {"destructiveHint":true,"idempotentHint":false,"readOnlyHint":false}.
3/4 verified.
```
exit=1 elapsed=.71s

## 06:30:52 timesheet scan
```
$ /tmp/ergon-quickstart/Tools/.build/out/Products/Debug/ergon scan .

Scanned 2 Swift files in /private/tmp/ergon-qs-run/Timesheet
Nothing is selected. Review each candidate, then choose what to expose with `ergon add`.

Sources/Timesheet/Timesheet.swift
  15:17    staticMethod     Timesheet.load(from:)
           static func load(from url: URL = Timesheet.defaultURL) -> Timesheet
           not bound  [notCodable] return type: `Timesheet` is not Encodable
                      fix: add `Codable` conformance to `Timesheet`; its stored properties already map to JSON
  22:16    computedProperty Timesheet.defaultURL
           static var defaultURL: URL { get }
           bindable   () -> string(uri)   receiver: static
  27:10    method           Timesheet.projects()
           func projects() -> [String]
           bindable   () -> [string]   receiver: Timesheet.load()
  34:10    method           Timesheet.hoursLogged(on:)
           func hoursLogged(on project: String) -> Double
           bindable   (project: string) -> number   receiver: Timesheet.load()
  41:10    method           Timesheet.invoiceTotal(for:hourlyRate:)
           func invoiceTotal(for project: String, hourlyRate: Int) -> Int
           bindable   (project: string, hourlyRate: integer) -> integer   receiver: Timesheet.load()

5 candidates: 4 bindable, 1 not bindable, 0 App Intents
not bindable by reason: notCodable 1
skipped or capped: declarationsSkipped 1, packageManifestSkipped 1 (see --json `limits`)
Effect hints are evidence only. You decide whether each tool reads or writes.
Scan took 0.03 s.
```
exit=0 elapsed=.05s

## 06:30:57 timesheet add without example
```
$ /tmp/ergon-quickstart/Tools/.build/out/Products/Debug/ergon add Sources/Timesheet/Timesheet.swift#Timesheet.projects() --read --ergon-path /tmp/ergon-quickstart

--- /dev/null
+++ b/Sources/Timesheet/ErgonActions.generated.swift
@@ -0,0 +1,23 @@
+// ergon:generated sha256:250bb99ec40f9033318bf63b955f5242a38a1bb83ff5ae66a896799d883d156f. Do not edit; run `ergon generate`.
+import ErgonMCP
+import Foundation
+
+/// Actions selected in ergon.json, exposed by `Timesheet mcp`.
+enum ErgonActions {
+    static var all: [DynamicTool] {
+        var tools: [DynamicTool] = []
+        tools.append(
+            DynamicTool.read(
+                "projects", description: "Project names in first-logged order.",
+                inputs: [],
+                run: { @MainActor (inputs: ActionInputs) async throws -> [String] in
+                    return Timesheet.load().projects()
+                }
+            )
+        )
+        return tools
+    }
+
+    static let reads: Set<String> = ["projects"]
+    static let writes: Set<String> = []
+}
--- /dev/null
+++ b/Sources/Timesheet/ErgonEntry.generated.swift
@@ -0,0 +1,12 @@
+// ergon:generated sha256:faec24ca14ece47bad3903beacc46ef66589f171b66a7a4bdd249347d1390d33. Do not edit; run `ergon generate`.
+import ErgonMCP
+
+/// Starts the MCP server when launched as `Timesheet mcp`, otherwise the app as before.
+@main
+enum ErgonEntry {
+    @MainActor static func main() {
+        MCPServer.serveIfRequested(
+            name: "Timesheet", actions: ErgonActions.all, reads: ErgonActions.reads, writes: ErgonActions.writes)
+        TimesheetApp.main()
+    }
+}
# Sources/Timesheet/App.swift: @main moves from TimesheetApp to the generated ErgonEntry, which starts the MCP server for `Timesheet mcp` and otherwise calls TimesheetApp.main().
--- a/Sources/Timesheet/App.swift
+++ b/Sources/Timesheet/App.swift
@@ -1,6 +1,5 @@
 import SwiftUI
 
-@main
 struct TimesheetApp: App {
     @State private var sheet = Timesheet.load()
 
# Package.swift: Adds the ergon package and the ErgonMCP product to Timesheet.
--- a/Package.swift
+++ b/Package.swift
@@ -5,7 +5,10 @@
 let package = Package(
     name: "Timesheet",
     platforms: [.macOS(.v14)],
+    dependencies: [
+        .package(path: "/private/tmp/ergon-quickstart"),
+    ],
     targets: [
-        .executableTarget(name: "Timesheet")
+        .executableTarget(name: "Timesheet", dependencies: [.product(name: "ErgonMCP", package: "ergon-quickstart")])
     ]
 )
--- /dev/null
+++ b/ergon.json
@@ -0,0 +1,26 @@
+{
+  "actions" : [
+    {
+      "description" : "Project names in first-logged order.",
+      "effect" : "read",
+      "id" : "Sources/Timesheet/Timesheet.swift#Timesheet.projects()",
+      "name" : "projects",
+      "snapshot" : "sha256:8fda3ad9b4a169054931d3b01f6340458627d2bb153f0979f867402eb1c4355d"
+    }
+  ],
+  "app" : "Timesheet",
+  "entry" : {
+    "appType" : "TimesheetApp",
+    "file" : "Sources/Timesheet/App.swift",
+    "style" : "attribute"
+  },
+  "ergon" : {
+    "path" : "/private/tmp/ergon-quickstart"
+  },
+  "target" : {
+    "kind" : "swiftpm",
+    "name" : "Timesheet",
+    "path" : "Sources/Timesheet"
+  },
+  "version" : 1
+}
Wrote 5 file(s): Sources/Timesheet/ErgonActions.generated.swift, Sources/Timesheet/ErgonEntry.generated.swift, Sources/Timesheet/App.swift, Package.swift, ergon.json

Next:
  swift build --package-path /private/tmp/ergon-qs-run/Timesheet
  /private/tmp/ergon-qs-run/Timesheet/.build/debug/Timesheet mcp --check
  ergon verify

Claude Desktop (claude_desktop_config.json, under "mcpServers"):
  "Timesheet": { "command": "/private/tmp/ergon-qs-run/Timesheet/.build/debug/Timesheet", "args": ["mcp"] }
Codex (~/.codex/config.toml):
  [mcp_servers.Timesheet]
  command = "/private/tmp/ergon-qs-run/Timesheet/.build/debug/Timesheet"
  args = ["mcp"]
  startup_timeout_sec = 30
```
exit=0 elapsed=.08s

## 06:30:57 timesheet build
```
$ swift build

Building for debugging...
[Planning deferred tasks]
[29 / 52]
[30 / 53] ErgonCore
[40 / 121]
[49 / 121]
[51 / 121]
[56 / 121]
[61 / 121]
[65 / 121]
[68 / 121]
[69 / 121]
[83 / 121]
[84 / 121]
[98 / 121] ErgonCore
[105 / 122] ErgonMCP
[108 / 125] ErgonMCP
[117 / 126] Timesheet-product
[120 / 153]
[123 / 153]
[132 / 153] ErgonCore
[137 / 153]
[140 / 153]
[142 / 153]
[148 / 153] Timesheet-product
[149 / 153] Timesheet-product
[151 / 153] Timesheet-product
Build complete! (8,38 sec)
```
exit=0 elapsed=9.65s

## 06:31:07 timesheet check
```
$ .build/debug/Timesheet mcp --check

projects	read
```
exit=0 elapsed=.20s

## 06:31:07 timesheet verify w/o example
```
$ /tmp/ergon-quickstart/Tools/.build/out/Products/Debug/ergon verify

Nothing to verify.
No example for: projects. Add one with `ergon add <id> --read --example '{...}' --expect '...'`.
```
exit=1 elapsed=.04s

## 06:31:12 workaround: probe actual with wrong expected
```
$ /tmp/ergon-quickstart/Tools/.build/out/Products/Debug/ergon verify --direct --tool projects --arguments {} --expected null

Path: direct MCP over stdio, not a Codex verification
Server: /private/tmp/ergon-qs-run/Timesheet/.build/out/Products/Debug/Timesheet mcp
FAILED	projects {}	expected null	actual ["Acme","Northwind"]	[direct]
	Wrong type at $: expected null, got array array of 2.
0/1 verified.
```
exit=1 elapsed=.52s

## 06:31:18 re-add with example
```
$ /tmp/ergon-quickstart/Tools/.build/out/Products/Debug/ergon add Sources/Timesheet/Timesheet.swift#Timesheet.projects() --read --example {} --expect ["Acme","Northwind"]

--- a/ergon.json
+++ b/ergon.json
@@ -5,7 +5,16 @@
       "effect" : "read",
       "id" : "Sources/Timesheet/Timesheet.swift#Timesheet.projects()",
       "name" : "projects",
-      "snapshot" : "sha256:8fda3ad9b4a169054931d3b01f6340458627d2bb153f0979f867402eb1c4355d"
+      "snapshot" : "sha256:8fda3ad9b4a169054931d3b01f6340458627d2bb153f0979f867402eb1c4355d",
+      "verify" : {
+        "arguments" : {
+
+        },
+        "expected" : [
+          "Acme",
+          "Northwind"
+        ]
+      }
     }
   ],
   "app" : "Timesheet",
Wrote 1 file(s): ergon.json

Next:
  swift build --package-path /private/tmp/ergon-qs-run/Timesheet
  /private/tmp/ergon-qs-run/Timesheet/.build/debug/Timesheet mcp --check
  ergon verify

Claude Desktop (claude_desktop_config.json, under "mcpServers"):
  "Timesheet": { "command": "/private/tmp/ergon-qs-run/Timesheet/.build/debug/Timesheet", "args": ["mcp"] }
Codex (~/.codex/config.toml):
  [mcp_servers.Timesheet]
  command = "/private/tmp/ergon-qs-run/Timesheet/.build/debug/Timesheet"
  args = ["mcp"]
  startup_timeout_sec = 30
```
exit=0 elapsed=.06s

## 06:31:18 timesheet verify codex
```
$ /tmp/ergon-quickstart/Tools/.build/out/Products/Debug/ergon verify

Path: Codex app-server (codex-cli 0.172.0)
Server: /private/tmp/ergon-qs-run/Timesheet/.build/out/Products/Debug/Timesheet mcp
verified	projects {}	expected ["Acme","Northwind"]	actual ["Acme","Northwind"]	[codex]
1/1 verified.
```
exit=0 elapsed=1.43s
