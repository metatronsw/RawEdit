# RawEditViews

RawEdit's editor as a view for other Mac, iPad and iPhone programs: the grid, what draws it, and
`EditorPanel`, which connects them to a session of `RawEditKit`; `EditorController` does the
same for any other surface. No windows, menus,
dialogs or settings: those belong to the program around it. macOS 13, iOS 16; compiles with
Swift 5.9 and later (the tests need Swift 6). `EditorPanel` is an `NSView` on a Mac and a `UIView` on iOS,
with the same delegate, commands and session.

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
- **New text from outside**: `session.replaceContent(with:)`, one undo step. Only the
  places that differ are changed; cursor and view stay with the text they are at.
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
- **Keys**: `panel.onKey` is asked first, with a `KeyChord`; true keeps the key from the panel. `KeyChord(event)` and
  `chord.menuKey` turn them from events and into menu items.
- **Colours**: `panel.palette`; `EditorPalette.themed(_:)` changes some by name (`EditorPalette.Part`), and
  `EditorTheme.all` has a few sets. `panel.tokenFonts` gives some kinds of words letters of their own.
- **What helps with code**: `session.editor.foldingStyle`, `.pinnedLines`, `.marksCursorLine`, `.marksWords` (after
  `panel.wordDelay` seconds) and `.closesBrackets`, all off at first; the README of `RawEditKit` has the list. They are
  drawn in the colours `.cursorLine`, `.words` and `.ribbon` of the palette. A renderer of your own finds them in the
  `Frame`, and `GridPainter` draws them without a view too.
- **Mouse**: double click selects a word, triple click a line; dragging on extends by these. With
  `session.editor.allowsSeveralCarets` and `panel.gridView.putsSeveralCarets` it puts several cursors (Ctrl, Option or
  Ctrl-Shift).
- **Dropped files**: passed on to the delegate (`droppedFiles`). With `panel.dropPlace` a mark shows where their content
  would go, at the cursor or the mouse (with Option the other one), and `droppedFiles:at:` gets the place for
  `panel.controller.insertFiles`.
- **Read-only**: `session.isReadOnly`.
- **Crashes**: `Document(bytes:journalPath:name:)` writes every edit to a journal; see
  the README of `RawEditKit`.

## On iPad and iPhone

The same calls make a panel for iOS; `keys`, `renderer` and dropped files are the Mac's only.

- **Fingers**: scroll by pixels, tap to place the cursor, long press or double tap for a word, handles for the
  ends of the selection, two fingers for the size of the font (`pinchedFontSizes`). While something
  moves there is a knob at the right edge to go through a big file with.
- **Keyboards**: the screen's (without its corrections), with input methods; a real one has the keys of a Mac.
  Only the line around the cursor is given to them, never the whole text.
- **Room for the keyboard** is up to your program: tie the bottom of the panel to
  `view.keyboardLayoutGuide`, and it keeps the cursor in view.
- **Leaving the app**: the panel writes the journal to disk by itself. With an `EditorController`
  alone, call its `rest()` and `goOn()`.
- **Files** that the user has picked: keep the access (`startAccessingSecurityScopedResource`) as long as the document
  is open. RawEdit saves them in place, and where it may put nothing beside the file, by way of its own folder.

`Sources/iOS` of RawEdit is a small app around it. `TouchSelection` is the selecting by touch
alone, for a view of your own.

## In a box of your own drawing

`GridPainter` draws a frame of cells into any `CGContext`, zoomed and moved as you like (y
has to grow downwards). The same painter with the same settings draws the box at rest and
while it is edited, and both give the same pixels.

```swift
let painter = GridPainter(font: font)
painter.cellShape = CellShape(width: 1266.0 / 2048, height: 18)  // the same columns everywhere
let box = painter.box(size: size, margins: GridMargins(top: 8, left: 10, bottom: 8, right: 20))
editor.resize(columns: box.columns, rows: box.rows)
painter.draw(try editor.render(extraRows: box.extraRows()), in: context, box: box, palette: palette, state: .init(isCursorVisible: false))
```

`extraRows` is for the row that the box cuts at the bottom; leave it out to show whole rows
only. A view that scrolls by pixels gives the editor `scroll(byRows:)` parts of a row (as a
command: `.scrollBy(rows:)`); the frame's `topShift` then tells the painter how much of the
first row is above the box, and `box.cell(at:topShift:)` which cell is under the mouse.

Paper with an alpha of 0 leaves what is behind the box as it is. When only a part is drawn
anew in a layer of its own, give that part as `dirty` and `clears: true`.

To edit in the box, either lay a panel over it, with the same `cellShape` and `margins`,
`showsScroller = false` and the same palette; or write an `EditorSurface` (how many cells
fit, showing a frame, the pasteboard) and run it with an `EditorController`, which has the
timers, background work and notifications of the panel without its view. A surface that has
`rowRoom` (as `GridBox` tells it) gets the rows that are partly in view; without it, whole
rows only.

Text that an input method is still working on goes to `EditorController.compose` and, when
it is finished, to `.insert`: it is shown at the cursor, underlined, and never in the document.
`frame.composed` tells where it is, for the window of the input method.

## Going along with the panel

A view that goes along with the panel, such as the Markdown preview of `RawEditMarkdown`,
is its `companion`: it is told of drawing, edits and scrolling besides the delegate.

After using the session or its editor directly, call `panel.refresh()`. Call
`panel.stop()` when the panel is closed. In SwiftUI, return the panel from an
`NSViewRepresentable` (`UIViewRepresentable`); keep it (and the session) in the coordinator.
