# RawEditMarkdown

The formatted page of a Markdown text, for Mac, iPad and iPhone programs. macOS 13, iOS 16;
compiles with Swift 5.9 and later (the tests need Swift 6). Two libraries:

| Library | What it is | Where |
|---|---|---|
| `RawEditMarkdown` | `MarkdownView`: the page, drawn by itself with Core Text; `MarkdownSplitPanel`: the page beside an `EditorPanel` | macOS, iOS (the split panel only on macOS) |
| `RawEditMarkdownWeb` | `MarkdownPreview`: the page in WebKit, from HTML that your program makes | macOS |

`RawEditMarkdown` uses neither WebKit nor cmark. It lays out only what is in view, so the length of
a text hardly matters: 64 MB at most on a Mac, 32 MB on iOS (`MarkdownView.limit`).

## The page

```swift
let page = MarkdownView(source: MarkdownSource(
	folder: folderOfTheDocument,
	image: { file in await picture(at: file) },   // (data, media type), or nil for no picture
	openFile: { file in … }))                     // a link to another file
page.show(utf8: bytes)                            // again after each edit; it stays where it is scrolled to
```

- **What it shows**: GitHub's Markdown: headings, lists, tasks, quotes, tables, footnotes, code in
  colours, links, pictures. Raw HTML is left out. Wide code and tables scroll sideways by themselves.
- **Following an editor**: `follow(line:atEnd:)`. `onShowLine` puts "Show in Text" into the menu.
- **Headings**: `headings` (level, title, line), `onHeadingsChanged`, `scroll(toHeading:)`.
- **Finding**: `find(_:)`, `findNext(backward:)`, `found`, `onFound`; on a Mac also a bar, `showFind()`.
- **Copying**: `selectedText`; ⌘C, or the menu. **Printing**: `printPage()` on a Mac, `printRenderer`
  for a `UIPrintInteractionController` on iOS.
- **Look**: `palette` (called for light and dark), `fonts`, `zoom`.
- **Safety**: nothing in the text can run, and nothing comes from the network. `image` gets any path that the text
  names: check it there. Web and mail addresses go to the system, or to `openAddress`.

The layout itself (`RawEditPage` in `RawEditKit`) knows no system: with the same widths of letters it
breaks the same lines anywhere.

## Beside an editor, on a Mac

```swift
let split = MarkdownSplitPanel(editor: panel, source: source)
split.mode = .both                                // .source, .both, .page
```

The editor panel stays the same one in every mode, with undo, cursor and scrolling. Its `delegate`
stays yours; the split panel listens as its `companion`. Whoever scrolls the page itself is left alone
until the text moves again; the text does not follow the page. `split.limit` can be smaller than the
page's own; `isTooLarge` and `tooLargeText` are for what is longer. With `keepsHeadings` the headings are there in
`.source` too. Call `split.stop()` together with the panel's `stop()`.

`split.makePage` makes the page: assign another function for another document, or another kind of page.

## The page in WebKit

```swift
import RawEditMarkdownWeb

var source = MarkdownPreview.Source(
	html: { text in render(text) },               // on a background thread
	image: { file in await picture(at: file) }, folder: folderOfTheDocument)
let split = MarkdownSplitPanel(editor: panel, web: source)
```

`html` gives the body of a page, with `data-sourcepos="line:column-line:column"` at the blocks for
following and headings; RawEdit's own is `MarkdownHTML.render` in `RawEditMarkdownEngine`. Up to 2 MB of
text. `source.styleSheet` is the look. No script of the page runs.

**Coming from a version before 2027**: `MarkdownPreview` moved here from `RawEditMarkdown`. Add the
product and the `import`, and write `web:` instead of `source:`; or go over to `MarkdownSource`.
