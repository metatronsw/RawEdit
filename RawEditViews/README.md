# RawEditViews

RawEdit's editor as a view for other Mac programs: the grid, what draws it, and
`EditorPanel`, which connects them to a session of `RawEditKit`; `EditorController` does the
same for any other surface. No windows, menus,
dialogs or settings: those belong to the program around it. macOS 13; compiles with
Swift 5.9 and later (the tests need Swift 6). `EditorController`, `GridPainter`, `GridBox` and
`EditorPalette` need no AppKit and compile for iOS too, where there is no view yet.

```swift
dependencies: [.package(path: "../RawEdit/RawEditKit"), .package(path: "../RawEdit/RawEditViews")]
```

## A text that your program keeps

```swift
let document = Document(bytes: Array(text.utf8))
let session = Session(document: document, editor: Editor(document: document))
session.editor.fixedLanguage = CodeHighlight.language(forPath: "notes.md")

let panel = EditorPanel(session: session)
panel.delegate = self                 // EditorPanelDelegate: every method is optional
panel.gridView.keys = .system         // only the Mac's own text keys
panel.exchangesRawBytes = false       // only valid text gets in
panel.pastedLineEnds = .lineFeed
panel.palette = { isDark in EditorPalette(paper: …, ink: …) }
```

- **Saving**: on `editorPanelDidEdit` wait a little, then take `session.content()`,
  store the bytes, and call `session.markSaved(version:)`. It says false if the text
  was edited meanwhile; the text then stays modified.
- **New text from outside**: `session.replaceContent(with:)`, one undo step. Cursor and
  view stay with the text they are at.
- **Finding**: `session.find`, `replaceFound`, `replaceAll`: results come as data.
  `session.ignoresCase` for upper and lower case alike.
- **Lines**: `session.goTo(line:column:)`, `session.scrollTo(line:)`, `panel.topLine`,
  `panel.topLinePosition` (12.5: half of a wrapped line is above the view),
  and `editorPanelDidScroll`.
- **Selecting**: `session.selectLine(_:)`, `selectAll()`, `select(_:)` (bytes),
  `deleteSelection()`; as commands `.selectLine`, `.selectAll`, `.deleteSelection`.
- **Indenting**: `.indent` and `.outdent` for the lines of the selection,
  `session.editor.indentText` for what one level is. Shift-Tab outdents. Tab replaces the
  selection; to have it indent, answer `.tab` in `editorPanel(_:handles:)` with
  `panel.perform(.indent)` when the selection holds a line end
  (`session.document.snapshot().firstRange(of: [0x0A], in: selection)` is not nil);
  otherwise a selected word would be indented instead of replaced.
- **Mouse**: double click selects a word, triple click a line; dragging on extends by these.
- **Read-only**: `session.isReadOnly`.
- **Crashes**: `Document(bytes:journalPath:name:)` writes every edit to a journal; see
  the README of `RawEditKit`.

## In a box of your own drawing

`GridPainter` draws a frame of cells into any `CGContext`, zoomed and moved as you like (y
has to grow downwards). The same painter with the same settings draws the box at rest and
while it is edited, and both give the same pixels.

```swift
let painter = GridPainter(font: font)
painter.cellShape = CellShape(width: 1266.0 / 2048, height: 18)  // the same columns everywhere
let box = painter.box(size: size, margins: GridMargins(top: 8, left: 10, bottom: 8, right: 20))
editor.resize(columns: box.columns, rows: box.rows)
painter.draw(try editor.render(), in: context, box: box, palette: palette, state: .init(isCursorVisible: false))
```

Paper with an alpha of 0 leaves what is behind the box as it is. When only a part is drawn
anew in a layer of its own, give that part as `dirty` and `clears: true`.

To edit in the box, either lay a panel over it, with the same `cellShape` and `margins`,
`showsScroller = false` and the same palette; or write an `EditorSurface` (how many cells
fit, showing a frame, the pasteboard) and run it with an `EditorController`, which has the
timers, background work and notifications of the panel without its view. Only whole rows
are shown.

## Going along with the panel

A view that goes along with the panel, such as the Markdown preview of `RawEditMarkdown`,
is its `companion`: it is told of drawing, edits and scrolling besides the delegate.

After using the session or its editor directly, call `panel.refresh()`. Call
`panel.stop()` when the panel is closed. In SwiftUI, return the panel from an
`NSViewRepresentable`; keep it (and the session) in the coordinator.
