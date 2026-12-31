# RawEditMarkdownEngine

`MarkdownHTML.render(text)`: Markdown to HTML by GitHub's rules, for the preview of the
RawEdit app (see `RawEditMarkdown`). No downloads: the C sources are in this package.

A program that needs something else gives `MarkdownHTML.Options`: `keepsSpaces` (runs of
spaces in `<span class="md-sp">`), `marksPictures` (`<p class="md-images">` for a paragraph of
only pictures), `colouredBlockLimit` and `colouredLimit` (bytes of code that get colours). The
time spent grows only with the length of the text, also for text made to be slow. The C
functions are a product of their own, `CMarkGFM`.

`MarkdownHTML.render(utf8:)` does the same from bytes to bytes, and compiles in Embedded Swift
for WebAssembly: together with `RawEditHighlight`, as one module, with the C sources compiled by
clang without `CMARK_THREADING`. The functions of the C library are up to the program;
`Tests/Wasm` has the few that are needed, and `Tests/Wasm/check.sh` builds a module and runs the
samples on it (Swift 6.3 and Node).

`MarkdownHTML.write(utf8:)` gives the same page from RawEdit's own parser (`MarkdownDocument` in
`RawEditHighlight`), without cmark. RawEdit does not use it yet; the tests compare the two byte
for byte. More random texts than usual: `RAWEDIT_MARKDOWN_ROUNDS=10`.

- `Sources/CMarkGFM` is a copy of cmark-gfm from
  [swift-cmark](https://github.com/swiftlang/swift-cmark) **0.6.0** (commit `b022b083`):
  `src/*.c`, `src/*.inc`, `extensions/*.c`, `extensions/*.h` and the headers of both
  `include` folders, unchanged. Its licence is in `COPYING`. The only file of our own is
  `include/module.modulemap`, which makes one module of the two. To update, copy the same
  files again.
- `Tests/…/Fixtures`: `spec.txt` and `extensions.txt`, the examples of the specification,
  from the `test` folder of the same version; `thinknodes.json`, texts with the HTML that
  ThinkNodes had for them before, which its options must go on giving byte for byte.

A program that links swift-cmark cannot take this package as well: the C functions would be
there twice. It has to leave swift-cmark first.
