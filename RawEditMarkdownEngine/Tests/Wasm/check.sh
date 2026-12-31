#!/usr/bin/env bash
# Builds the engine as WebAssembly with Embedded Swift and runs the samples of the tests on it.
#
#   SWIFT_BIN=/path/usr/bin NODE=/path/node Tests/Wasm/check.sh [folder of more samples]
#
# Needs Swift 6.3 from swift.org (swiftc, clang and wasm-ld) and Node.
set -euo pipefail
folder="${1:+$(cd "$1" && pwd)}"
cd "$(dirname "$0")/../.."
bin="${SWIFT_BIN:-$(dirname "$(command -v swiftc)")}"
node="${NODE:-node}"
target=wasm32-unknown-none-wasm
work="${WORK:-$PWD/.build/wasm}"
rm -rf "$work/objects" && mkdir -p "$work/objects"

c=Sources/CMarkGFM
pids=()
for file in $c/src/*.c $c/extensions/*.c Tests/Wasm/libc.c; do
	flags=(-DNDEBUG)
	[[ $file == */libc.c ]] && flags=(-fno-builtin)
	"$bin/clang" --target=$target -O2 -w "${flags[@]}" -isystem Tests/Wasm/include -I$c/include -I$c/src -I$c/extensions \
		-c "$file" -o "$work/objects/$(basename "$file" .c).o" &
	pids+=($!)
	(( ${#pids[@]} % 4 )) || wait "${pids[@]: -4}"
done
"$bin/swiftc" -parse-as-library -wmo -O -swift-version 6 -target $target -module-name Engine -package-name engine \
	-enable-experimental-feature Embedded -Xfrontend -disable-stack-protector \
	-I $c/include -Xcc -isystem -Xcc Tests/Wasm/include \
	-c -o "$work/objects/engine-swift.o" \
	../RawEditKit/Sources/RawEditHighlight/*.swift Sources/RawEditMarkdownEngine/*.swift Tests/Wasm/Boundary.swift
for pid in "${pids[@]}"; do wait "$pid"; done
# A function that is missing becomes an import, and check.mjs names it.
"$bin/wasm-ld" "$work"/objects/*.o --no-entry --export=md_buffer --export=md_render --export=md_write --export=md_result \
	--allow-undefined --gc-sections --strip-debug -z stack-size=1048576 -o "$work/engine.wasm"
echo "engine.wasm: $(($(wc -c < "$work/engine.wasm") / 1024)) KB, $(($(gzip -9 -c "$work/engine.wasm" | wc -c) / 1024)) KB compressed"
"$node" Tests/Wasm/check.mjs "$work/engine.wasm" Tests/RawEditMarkdownEngineTests/Fixtures/thinknodes.json $folder
