#!/bin/bash
# Build CotEditor with the Ergon live socket into a scratch DerivedData.
#
#   ./build.sh <CotEditor checkout at 7.2.1> <DerivedData dir> <receipts dir>
#
# The checkout is patched in place and `ergon add` writes into it, so pass a throwaway clone. The app gets its own bundle id,
# dev.ergon.demo.CotEditor, so it never shares preferences, documents or autosave with CotEditor.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
engine=$(cd "$here/../../.." && pwd)
source_dir=$(cd "${1:?Pass a throwaway CotEditor checkout}" && pwd)
derived=${2:?Pass a DerivedData directory}
receipts=${3:?Pass a receipts directory}
revision=02c5e06c431f2caeb10d6e0b951a31b5fe811fb3
[[ $(git -C "$source_dir" rev-parse HEAD) == "$revision" ]] || { echo "Expected CotEditor at $revision" >&2; exit 1; }
mkdir -p "$receipts"
receipts=$(cd "$receipts" && pwd -P)

if git -C "$source_dir" apply --check "$here/CotEditor.patch" 2>/dev/null; then
    git -C "$source_dir" apply "$here/CotEditor.patch"
fi
mkdir -p "$source_dir/CotEditor/Sources/Ergon" "$source_dir/Packages/ErgonBridge"
# All the hand-written code: ErgonCotEditor.swift is the binding, DemoHooks.swift is test hooks only.
cp "$here/ErgonCotEditor.swift" "$here/DemoHooks.swift" "$source_dir/CotEditor/Sources/Ergon/"

# The rest is generated. --receiver current runs each action on the editor the user is working in.
# --context selection pins the write to the selection the user approved.
ergon=${ERGON:-"$engine/Tools/.build/debug/ergon"}
[[ -x $ergon ]] || swift build --package-path "$engine/Tools" --product ergon
view='CotEditor/Sources/Document Window/Text View'
(cd "$source_dir"
 "$ergon" add "CotEditor/Sources/Ergon/ErgonCotEditor.swift#EditorTextView.selectionInfo" --read \
     --receiver current --target CotEditor --ergon-path "$engine"
 "$ergon" add "$view/EditorTextView+LineProcessing.swift#EditorTextView.deleteDuplicateLine(_:)" --write \
     --name deleteDuplicateLines --receiver current --context selection --check --show-changes \
     --description "Ask the user to delete duplicate lines in the current selection of the frontmost CotEditor document. CotEditor shows the lines it would delete and runs it only if the user clicks Approve."
 # --receiver menu: the action runs as the menu command it already is. No object is looked up in
 # generated code, and the call is refused while CotEditor shows the menu item disabled.
 "$ergon" add "$view/EditorTextView+LineProcessing.swift#EditorTextView.sortLinesAscending(_:)" --write \
     --name sortLines --receiver menu --repeatable \
     --description "Ask the user to sort the selected lines of the frontmost CotEditor document, or all lines when nothing is selected. Runs CotEditor's own Sort Lines command, and only if the user clicks Approve.")
cp -R "$here/ErgonBridge/Sources" "$source_dir/Packages/ErgonBridge/"
cat > "$source_dir/Packages/ErgonBridge/Package.swift" <<SWIFT
// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "ErgonBridge",
    platforms: [.macOS(.v14)],
    products: [.library(name: "ErgonBridge", targets: ["ErgonBridge"])],
    dependencies: [.package(name: "Ergon", path: "$engine")],
    targets: [.target(name: "ErgonBridge", dependencies: [.product(name: "ErgonMCP", package: "Ergon")])]
)
SWIFT

# Upstream's ad hoc entitlements, plus write access to the receipts directory from inside the sandbox.
entitlements="$source_dir/CotEditor/CotEditor-Ergon.entitlements"
cp "$source_dir/CotEditor/CotEditor-AdHoc.entitlements" "$entitlements"
/usr/libexec/PlistBuddy -c "Add :com.apple.security.temporary-exception.files.absolute-path.read-write array" \
    -c "Add :com.apple.security.temporary-exception.files.absolute-path.read-write:0 string $receipts/" "$entitlements"

# Set ERGON_SOURCE_PACKAGES to reuse already cloned packages instead of fetching them again.
packages=()
[[ -n ${ERGON_SOURCE_PACKAGES:-} ]] && packages=(-clonedSourcePackagesDirPath "$ERGON_SOURCE_PACKAGES")
xcodebuild -project "$source_dir/CotEditor.xcodeproj" -scheme CotEditor -configuration Debug \
    -derivedDataPath "$derived" ${packages[@]+"${packages[@]}"} -skipPackagePluginValidation -skipMacroValidation \
    CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= \
    build
echo "$derived/Build/Products/Debug/CotEditor.app"
