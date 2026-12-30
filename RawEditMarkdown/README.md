# RawEditMarkdown

A Markdown text and its formatted page side by side, for Mac programs that use
`EditorPanel` of `RawEditViews`. macOS 13 (on iOS it compiles, but is empty); compiles with Swift 5.9 and later (the tests
need Swift 6). The package does not know how Markdown becomes HTML: your program gives it
a function. RawEdit's own is `MarkdownHTML.render` in `RawEditMarkdownEngine`; a program
that links swift-cmark already gives its own instead (the two cannot be linked together).

```swift
var source = MarkdownPreview.Source(
	html: { text in render(text) },               // on a background thread
	image: { file in await picture(at: file) },   // (data, media type), or nil for no picture
	folder: folderOfTheDocument)
source.openFile = { file in … }                   // a link to another file

let split = MarkdownSplitPanel(editor: panel, source: source)
split.mode = .both                                // .source, .both, .page
```

- **The HTML** is the body of a page. Blocks tell the lines they come from in
  `data-sourcepos="line:column-line:column"` (cmark: `CMARK_OPT_SOURCEPOS`); following the
  text and the lines of the headings depend on it. Another `html` function in `source`
  counts from the next text on; the page that is there is not made again because of it.
- **The editor panel** stays the same one in every mode, with undo, cursor and scrolling.
  Its `delegate` stays yours; the split panel listens as its `companion`.
- **Following**: the page goes where the top line of the text is. Whoever scrolls the page
  itself is left alone until the text moves again. The text does not follow the page.
- **Headings**: `split.headings` (level, title, line), `onHeadingsChanged`,
  `scroll(toHeading:)` for both sides. With `keepsHeadings` they are there in `.source` too.
- **Size**: `split.limit` (2 MB) is the longest text that gets a page; `isTooLarge` and
  `tooLargeText` for the rest. `failureText` is shown if WebKit stops twice over a text. `split.zoom` sizes the page.
- **Look**: `source.styleSheet`; `MarkdownPreview.styleSheet` is GitHub's look in light and
  dark, with `hl-…` classes for coloured code.
- **Safety**: no script of the page runs, nothing comes from the network, pictures are what
  `image` returns or stand in the text (`data:`). `image` gets any path that the text names: check it there. Web and mail
  addresses open in the browser.

Call `split.stop()` together with the panel's `stop()`. `MarkdownPreview` can also be used
alone: `show(_:)`, `follow(line:atEnd:)`, `scroll(toHeading:)`.
