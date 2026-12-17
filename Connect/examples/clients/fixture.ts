import { chmodSync, mkdirSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import { fileURLToPath } from "node:url"

// Protocol fixtures only. These prove settings and diagnostics, not a real Ergon app.
const fixture = fileURLToPath(new URL("./fixture-app.mjs", import.meta.url))

export function fakeApp(dir: string, name: string, mode = "ok", executable = name): string {
  const bundle = join(dir, name + ".app")
  mkdirSync(join(bundle, "Contents", "MacOS"), { recursive: true })
  writeFileSync(join(bundle, "Contents", "Info.plist"), `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>${executable}</string></dict></plist>
`)
  const bin = join(bundle, "Contents", "MacOS", executable)
  const app = name.toLowerCase().replace(/[^a-z]+/g, "-")
  writeFileSync(bin, `#!/bin/sh\nexec ${JSON.stringify(process.execPath)} ${JSON.stringify(fixture)} "$@" ${app} ${mode}\n`)
  chmodSync(bin, 0o755)
  return bundle
}

