#!/bin/bash
# Runs all the tests: the Tests scheme of RawEdit.xcodeproj. They need Swift Testing,
# which comes with Swift 6; Xcode 15 does not have it, so a separately installed
# Swift 6 is looked for. The programs themselves are compiled by Xcode.
# To name the toolchain: RAWEDIT_SWIFT=/path/to/swift
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

is6() { [ -x "$1" ] && [ "$("$1" --version 2>/dev/null | sed -n 's/.*Swift version \([0-9]*\).*/\1/p' | head -1)" -ge 6 ] 2>/dev/null; }
swift=""
for one in "${RAWEDIT_SWIFT:-}" "$HOME"/X-Code/RunTime/Swift/6.0.3/usr/bin/swift "$HOME/.swiftly/bin/swift" \
    {,"$HOME"}/Library/Developer/Toolchains/swift-latest.xctoolchain/usr/bin/swift \
    "${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift"; do
    if is6 "$one"; then swift="$one"; break; fi
done
[ -n "$swift" ] || { echo "error: no Swift 6 found; set RAWEDIT_SWIFT to its path"; exit 1; }

# Without Xcode's own variables (SDKROOT, TOOLCHAINS, ...), which would confuse it.
run() {
    env -i HOME="$HOME" USER="${USER:-}" TMPDIR="${TMPDIR:-/tmp}" PATH=/usr/bin:/bin:/usr/sbin:/sbin \
        DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p)}" "$@" 2>&1
}
# Everything stays in Xcode's own build folder.
scratch="$PROJECT_TEMP_ROOT/SwiftPM"
run "$swift" test --package-path RawEditKit --scratch-path "$scratch/kit"
run "$swift" test --package-path RawEditViews --scratch-path "$scratch/views"
run "$swift" test --package-path RawEditMarkdown --scratch-path "$scratch/markdown"
run "$swift" test --package-path RawEditMarkdownEngine --scratch-path "$scratch/engine"
run "$swift" test --package-path RawEditHTML --scratch-path "$scratch/html"
run "$swift" test --scratch-path "$scratch"
