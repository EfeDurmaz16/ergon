#!/bin/bash
# Compile two independent iOS Simulator bundles from a disposable community template.
set -euo pipefail
unset ERGON_PROVIDER_TOKEN ERGON_CLIENT_TOKEN ERGON_READER_TOKEN
here="$(cd "$(dirname "$0")" && pwd)"
out="$(mktemp -d "${TMPDIR:-/tmp}/ErgonRN.XXXXXXXX")"
echo "Building in $out"
cd "$out"
archive="$(npm pack --silent @react-native-community/template@0.89.0)"
tar -xf "$archive" package/template
cd package/template
node <<'JS'
const pkg = require('./package.json')
delete pkg.dependencies['@react-native/new-app-screen']
delete pkg.dependencies['react-native-safe-area-context']
for (const name in pkg.devDependencies) {
  if (/jest|eslint|prettier|test-renderer/.test(name)) delete pkg.devDependencies[name]
}
require('node:fs').writeFileSync('package.json', JSON.stringify(pkg))
JS
npm install --ignore-scripts --no-audit --no-fund
(cd ios && COCOAPODS_DISABLE_STATS=true pod install)
sed -i '' 's/const config = {};/const config = {resolver: {useWatchman: false}};/' metro.config.js
plutil -remove NSLocationWhenInUseUsageDescription ios/HelloWorld/Info.plist
sed -i '' 's/text="HelloWorld"/text="Ergon"/g' ios/HelloWorld/LaunchScreen.storyboard
mkdir -p src examples/react-native
cp "$here"/../../src/{sdk,books}.ts src/
cp "$here"/*.tsx examples/react-native/
cp "$here/SceneDelegate.swift" ios/HelloWorld/
./node_modules/.bin/tsc --ignoreConfig --strict --skipLibCheck --noEmit --types react \
  --target esnext --lib esnext --jsx react-jsx --module preserve --allowImportingTsExtensions examples/react-native/*.tsx

for app in Books Assistant; do
  cat > index.js <<JS
import {AppRegistry} from "react-native"
import {$app} from "./examples/react-native/$app"
AppRegistry.registerComponent("$app", () => $app)
JS
  plutil -replace CFBundleDisplayName -string "$app" ios/HelloWorld/Info.plist
  sed -i '' -E "s/PRODUCT_BUNDLE_IDENTIFIER = .*;/PRODUCT_BUNDLE_IDENTIFIER = org.ergon.demo.$app;/" ios/HelloWorld.xcodeproj/project.pbxproj
  xcodebuild -quiet -jobs 4 -workspace ios/HelloWorld.xcworkspace -scheme HelloWorld \
    -configuration Release -destination 'generic/platform=iOS Simulator' -derivedDataPath "$out/build" \
    EXTRA_PACKAGER_ARGS='--max-workers 2' build
  ditto "$out/build/Build/Products/Release-iphonesimulator/HelloWorld.app" "$out/$app.app"
done
echo "Ready in $out"
