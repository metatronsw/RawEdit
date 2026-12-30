# RawEditMarkdownEngine

`MarkdownHTML.render(text)`: Markdown to HTML by GitHub's rules, for the preview of the
RawEdit app (see `RawEditMarkdown`). No downloads: the C sources are in this package.

- `Sources/CMarkGFM` is a copy of cmark-gfm from
  [swift-cmark](https://github.com/swiftlang/swift-cmark) **0.6.0** (commit `b022b083`):
  `src/*.c`, `src/*.inc`, `extensions/*.c`, `extensions/*.h` and the headers of both
  `include` folders, unchanged. Its licence is in `COPYING`. The only file of our own is
  `include/module.modulemap`, which makes one module of the two. To update, copy the same
  files again.
- `Tests/…/Fixtures`: `spec.txt` and `extensions.txt`, the examples of the specification,
  from the `test` folder of the same version.

A program that links swift-cmark already cannot take this package as well: the C functions
would be there twice.
