# RawEditHTML

The web page of an HTML text while it is being edited, in WebKit, for Mac programs. macOS 13; compiles with
Swift 5.9 and later (the tests need Swift 6). Two libraries:

| Library | What it is | Needs |
|---|---|---|
| `RawEditHTML` | `HTMLPreview`: the page, a view for any editor | nothing else |
| `RawEditHTMLPanel` | the page beside an `EditorPanel`, in the `MarkdownSplitPanel` | `RawEditViews`, `RawEditMarkdown` |

No other package of this repository depends on this one; only the RawEdit app does.

## The page

```swift
import RawEditHTML

let file = URL(fileURLWithPath: path)
var source = HTMLPreview.Source(files: HTMLFiles(file: file, folder: HTMLFiles.site(of: file)))
source.openFile = { file in … }                   // the user clicked a link to another file
let page = HTMLPreview(source: source)
page.show(utf8: bytes)                            // again after each edit; it stays where it is scrolled to
```

- **Nothing has to be saved**: the page itself comes from the text; styles, pictures and scripts come from the disk.
  `reload()` is for when one of those has changed.
- **The folder** stands for the whole web server: nothing outside of it is given out, also not by a link of the file system,
  nor hidden files. `HTMLFiles.site(of:)` finds it: the outermost folder above the file with an `index.html`, or the file's own.
  `source.load` gives files from elsewhere than the disk.
- **Scripts**: `runsScripts`, at first `false`. They begin anew with each edit; until they have done their
  first work, a picture of the page before stays in front. A script that never ends stops only the page,
  and the next edit is shown after some three seconds.
- **Light and dark**: `look`, `.auto` at first (as the view around it). A page with only one look keeps it.
- **Network**: `usesNetwork`, at first `false`.
- **Links** never lead the page away. They go to `openFile`, and to `openAddress` or the browser, and only if the user clicked.
- **Following an editor**: `follow(line:atEnd:)`. The body and the elements with an `id` are known places, what is between
  them is taken as even. `zoom` is the size.
- **Length**: 4 MB (`HTMLPreview.limit`). `hasFailed` and `onFailureChanged` tell when WebKit does not cope.
- `alert()`, `confirm()`, `prompt()`, downloads and choosing files do nothing.

**What the network switch cannot do on macOS 13**: a script that is allowed to run can still open a connection, by which the
other side learns no more than the name it was called by. Nothing is loaded or sent over it. On macOS 14 and later a proxy
that leads nowhere is to stop that as well (not tried yet).

## Beside an editor

```swift
import RawEditHTMLPanel

let split = MarkdownSplitPanel(editor: panel, html: source)
split.mode = .both                                // .source, .both, .page
split.webPage?.runsScripts = true
```

The panel is described in `RawEditMarkdown/README.md`.
