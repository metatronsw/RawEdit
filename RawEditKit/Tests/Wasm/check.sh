#!/usr/bin/env bash
# Builds the text core with its grid and the layout of the Markdown page (RawEditText,
# RawEditHighlight, RawEditEditor, RawEditPage) as WebAssembly with Embedded Swift, and has it do the same random work as the native build: every cell, every
# byte, every line start has to be the same.
#
#   SWIFT_BIN=/path/usr/bin NODE=/path/node HOST_SWIFT_BIN=/path/usr/bin Tests/Wasm/check.sh [steps]
#
# Needs Swift 6.3 from swift.org (swiftc, clang and wasm-ld), Node and Python 3. HOST_SWIFT_BIN: a
# Swift 6 that builds for this machine, if the other one does not.
set -euo pipefail
cd "$(dirname "$0")/../.."
bin="${SWIFT_BIN:-$(dirname "$(command -v swiftc)")}"
host="${HOST_SWIFT_BIN:-$bin}"
export node="${NODE:-node}" steps="${1:-3000}"
target=wasm32-unknown-none-wasm
export work="${WORK:-$PWD/.build/wasm}"
libc=../RawEditMarkdownEngine/Tests/Wasm
rm -rf "$work/kit" && mkdir -p "$work/kit/marks" "$work/kit/samples"
python3 Tests/Wasm/prepare.py Sources "$work/kit/sources"

# The native one, from the same copies, at the same time.
if command -v xcrun > /dev/null; then sdk="$(xcrun --show-sdk-path)"; fi
SDKROOT="${sdk:-}" "$host/swiftc" -wmo -O -swift-version 5 -suppress-warnings -module-name Core -package-name core \
	-o "$work/kit/native" "$work"/kit/sources/*.swift Tests/Wasm/main.swift &
native=$!
"$bin/swiftc" -parse-as-library -wmo -O -swift-version 5 -suppress-warnings -target $target -module-name Core \
	-package-name core -enable-experimental-feature Embedded -Xfrontend -disable-stack-protector \
	-Xcc -isystem -Xcc $libc/include \
	-c -o "$work/kit/core.o" "$work"/kit/sources/*.swift Tests/Wasm/Boundary.swift
"$bin/clang" --target=$target -O2 -w -fno-builtin -isystem $libc/include -c $libc/libc.c -o "$work/kit/libc.o"
exports=()
for name in buffer free open steps mark size pieces count page colours; do exports+=("--export=t_$name"); done
# A function that is missing becomes an import, and check.mjs names it.
"$bin/wasm-ld" "$work/kit/core.o" "$work/kit/libc.o" \
	"$bin/../lib/swift/embedded/$target/libswiftUnicodeDataTables.a" --no-entry "${exports[@]}" \
	--allow-undefined --gc-sections --strip-debug -z stack-size=1048576 -o "$work/kit/core.wasm"
echo "core.wasm: $(($(wc -c < "$work/kit/core.wasm") / 1024)) KB, $(($(gzip -9 -c "$work/kit/core.wasm" | wc -c) / 1024)) KB compressed"
wait "$native"

python3 - "$work/kit/samples" <<'PYTHON'
import glob, json, sys
out = sys.argv[1]
def some(pattern, size, times=1):
	text = "".join(open(name, encoding="utf-8").read() for name in sorted(glob.glob(pattern, recursive=True))) * times
	return text.encode()[:size].decode(errors="ignore").encode()
open(f"{out}/text.txt", "wb").write(some("../*.md", 600_000, 5))
# Long enough for the index of blocks.
open(f"{out}/long.md", "wb").write(some("../*.md", 600_000, 5))
open(f"{out}/small.md", "wb").write(some("../*.md", 60_000))
open(f"{out}/small.swift", "wb").write(some("Sources/RawEditText/*.swift", 60_000))
open(f"{out}/line.json", "wb").write(json.dumps(
	[{"id": i, "név": f"érték {i}", "x": [i, i / 7, None, True], "s": "日本 \"q\""} for i in range(6000)],
	ensure_ascii=False).encode())
PYTHON

# The colours of the shared samples. What prepare.py makes is on both sides, so both are held against the file.
cases=Tests/RawEditHighlightTests/Fixtures/highlight.json
python3 - "$cases" > "$work/kit/marks/colours" <<'PYTHON'
import json, sys
for case in json.load(open(sys.argv[1], encoding="utf-8"))["cases"]:
	sum = 0x811C9DC5
	for mark in case["marks"]:
		for byte in mark.encode() + b"\1":
			sum = (sum ^ byte) * 0x01000193 & 0xFFFFFFFF
	print(sum)
PYTHON
"$work/kit/native" "$cases" > "$work/kit/marks/colours-native"
"$node" Tests/Wasm/check.mjs "$work/kit/core.wasm" "$cases" > "$work/kit/marks/colours-wasm"
for side in native wasm; do
	cmp "$work/kit/marks/colours" "$work/kit/marks/colours-$side" || { echo "DIFFERENT: colours, $side" && exit 1; }
done
echo "same: colours of $(wc -l < "$work/kit/marks/colours" | tr -d ' ') samples"

compare() {
	name=$1 wraps=$2 seed=$3
	marks="$work/kit/marks/$name-$wraps"
	"$work/kit/native" "$work/kit/samples/$name" "$name" "$wraps" "$seed" "$steps" 500 > "$marks-native"
	"$node" Tests/Wasm/check.mjs "$work/kit/core.wasm" "$work/kit/samples/$name" "$name" "$wraps" "$seed" "$steps" 500 > "$marks-wasm"
	if [[ -s $marks-native ]] && cmp -s "$marks-native" "$marks-wasm"; then
		echo "same: $name $wraps"
	else
		echo "DIFFERENT: $name $wraps" && diff "$marks-native" "$marks-wasm" | head -4
		return 1
	fi
}
export -f compare
printf '%s\n' "text.txt 1 11" "text.txt 3 12" "line.json 0 13" "line.json 1 14" "small.md 3 15" "small.swift 2 16" "long.md 1 17" |
	xargs -P 3 -L 1 bash -c 'compare "$@"' _
