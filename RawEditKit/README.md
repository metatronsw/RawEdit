# RawEditKit

The shared core of RawEdit, as a Swift package: everything that does not depend on
how it is shown. No dependencies, no AppKit, UIKit or terminal code. macOS 13, iOS 16,
Linux; compiles with Swift 5.9 and later (the tests need Swift 6).

| Library | What it is | Uses |
|---|---|---|
| `RawEditText` | the text itself: editing, undo, line numbers, search, changes that go out and come in | standard library only |
| `RawEditCore` | documents of any size: files, saving in place, the edit journal | `RawEditText`, Foundation |
| `RawEditHighlight` | syntax colouring: bytes in, coloured ranges out | standard library only |
| `RawEditEditor` | cursor, selection, wrapping, hex view; renders to a grid of cells | `RawEditText`, `RawEditHighlight` |
| `RawEditPage` | the formatted page of a Markdown text: lines, places, heights; draws nothing | `RawEditHighlight`, `RawEditEditor` |
| `RawEditSession` | one open document under control: commands, questions, search, saving | all of the above |
| `RawEditKit` | all six together | |

## Using it from another project

By its folder, no separate repository needed:

```swift
dependencies: [.package(path: "../RawEdit/RawEditKit")],
targets: [
    .target(name: "MyApp", dependencies: [.product(name: "RawEditHighlight", package: "RawEditKit")])
]
```

### Only the colouring

```swift
import RawEditHighlight

let source = "let answer = 42 // yes"
for token in CodeHighlight.tokens(source, ext: "swift") ?? [] {
    print(token.kind, token.range)  // a range of UTF-8 bytes
}
```

Nil means that the extension is not known. HTML, CSS classes and colours are left to
the program that shows the text: a token only says what kind of thing it is.

### A whole editor

```swift
import RawEditEditor
import RawEditSession

let session = try LaunchOptions().makeSession(path: "/some/file.swift")
session.wake = { /* any thread: have session.drain() called on the session's thread */ }
session.start()
session.editor.resize(columns: 100, rows: 40)
session.perform(.insert(text: "hello"))
let frame = try session.editor.render()  // cells with characters and styles: draw these
```

Ready-made views for AppKit and UIKit are in the package `RawEditViews` next to this one.

### Content that your program keeps

`Document(bytes:)` edits a text in memory and never touches a file. `Session` then has
`content()`, `markSaved(version:)`, `replaceContent(with:)`, `contentChanged`, `find`,
`replaceAll`, `count(_:done:)`, `goTo(line:)`, `scrollTo(line:)`, `select(_:)`, `selectLine(_:)`, `selectAll()`
and `deleteSelection()` (see `Embedding.swift`). `session.ignoresCase` makes every search
find upper and lower case alike, `session.searchSyntax = .regularExpression` makes it read
regular expressions (`RegexPattern`), with `$1` in the replacement; `.indent` and `.outdent` shift whole lines by
`editor.indentText` (a tab, or spaces). The view stops scrolling when the last line is in
its middle, so `scrollTo(line:)` cannot put a line near the end at the top;
`editor.scrollExtent()` tells a scroll bar how far it goes.

With `Document(bytes:journalPath:name:)` every edit is also written to a journal at that
path. After a crash, give the same name and the same bytes again: `session.start()` then
asks whether to restore the edits. Each `markSaved` starts the journal afresh; call
`document.closeJournal()` when the text is closed without a crash. Edits made while the
program is still storing an older version are only safe again after the next `markSaved`.

### The same text in several places

`session.collectsChanges = true` makes the text remember what is changed in it.
`takeChanges()` gives that as a numbered batch of replacements (offsets in UTF-8 bytes) to
send, `acknowledge(upTo:)` says that the server has it, and `apply(_:)` makes the changes of
somebody else, in the order in which the server accepted them. What crossed on the way is
worked out on both sides, so everybody ends up with the same text; undo takes back only what
was done here. A server does its part with `TextChange.moved(_:over:othersFirst:)` and
`TextChange.apply(_:to:)`. Nothing is collected unless it is asked for.

### In a browser

`RawEditText`, `RawEditHighlight` and `RawEditEditor` also compile as one module with Embedded
Swift for WebAssembly: `TextBuffer(bytes:)` with an `Editor` on it. `Tests/Wasm/check.sh` does
that and compares it with the native build; `Tests/Wasm/prepare.py` is what the sources need
before (named error types, which Swift 5.9 does not know). For the rows that a browser would
make, set `editor.gridRules = .browser`; `GridRules.rowStarts` gives them without an editor.

### Menus

`Command.list` has the commands that belong into a menu, each with a group, a title (a
`TextCode`, translated like every other text) and an `id` that stays the same: keep that, and
`Command(id:)` gives the command back. `session.state(of:)` tells whether it is available
and, for a switch, whether it is on. An `Editor` without a session has `state(of:)` and
`perform(_:)` too, for all that needs no file, question or search.

The groups `lines`, `text` and `folding` have what works on whole lines, on the selection and on folded code. Folding
(`editor.showsFolding`) and the enclosing lines at the top (`editor.pinnedLines`, drawn from `frame.pinned`) are off
until they are turned on. The group `keys` is for lists of keys, not for menus.

### What helps with code

All of it is off until it is turned on, each by itself, and what is off costs nothing: the parts of the `Frame` are empty.

| Property of `Editor` | What it does | What to draw |
|---|---|---|
| `foldingStyle` | `.off`, `.triangle` (a sign in the cells), `.ribbon` (nested blocks) | `frame.blocks` in `frame.blockColumns`, `frame.foldMarks` |
| `pinnedLines` | the enclosing lines stay at the top, up to so many | `frame.pinned`, `frame.pinnedBlocks` |
| `marksCursorLine` | the rows of the cursor's line, however it is wrapped | `frame.cursorLine` |
| `marksWords` | the same words as the one at the cursor, as far as they are in view | `frame.words` |
| `closesBrackets` | an opening bracket brings its closing one along | nothing |
| `keepsIndentation` | Return indents the new line like the one before it; `.plainNewline` and `.indentedNewline` do as they say anyway | nothing |
| `allowsSeveralCarets` | more cursors than one: `.addCaret`, `.selectColumns`, `.addCaretAbove`, `.addCaretBelow`, `.splitSelection` | `frame.otherCursors` |

What folds is between brackets where the language has them, and told by the indentation elsewhere (`blockRules`).

The words light up when `markWord()` is called, which is for the front end to do once the cursor has rested for a while
(`EditorController` in `RawEditViews` does it after `wordDelay`); they go out by themselves. `autoIndentLines()`
(the command `.autoIndent`) indents by brackets, `canAutoIndent` tells whether the language has any.

### Settings and keys

`Settings` is the JSON file that the front ends of RawEdit share; nothing reads it but the program that asks
(`Settings(contentsOf:)`, `Settings.update(_:_:)`, `LaunchOptions(settings)`), so yours can have its own or none.
`KeyChord` and `Shortcuts` tell which key belongs to which command, find keys that belong to two (`conflicts`), and
read and write such tables.

### Markdown of any size

What is open (a code block, a list, a quote) is kept in an index, for a place about every 64 KB,
so Markdown is coloured rightly anywhere in a file, and typing scans only what is near. A
`Session` fills it in the background. An `Editor` on its own is given the time for it, in pieces
of 16 MB at most, on any thread; until then, more than 256 KB into the text, colours are a guess:

```swift
while let job = editor.blockJob() {
	if editor.apply(try job.run()) { /* a guess was set right: draw again */ }
}
```

After an edit there is a small job again. `editor.outline()` has the headings and the addresses
given by name (`[name]: address`) that were found on the way, up to 100 000 of both.

### In a sandbox, and on iOS

- The journal of a file goes beside it, or into a folder of the program's own if that place cannot be
  written to. It is found again when the app's folder has got another name (as after an update on iOS).
- A save that needs a new file writes that into the own folder too, then over the original, and can be
  finished after an interruption (`foundJournal` is `.interruptedSave`).
- `Document.Options.coordinates` opens and saves with `NSFileCoordinator`; on by default on iOS.
- `session.rest()` before the app is put to rest: every edit is on disk when it returns. `session.goOn()` after.

### Other languages

Every message, question and error has a code (`TextCode`). Translate `Texts/en.json`,
one file for each language, and set `session.texts = try TextTable(json: data)`; what a
file does not have comes out in English. `TextTable.problems()` tells what is missing.

## Rules for changing it

- `RawEditHighlight` is meant to be the one place where the colouring is developed, for
  RawEdit and for ThinkNodes. It must go on using nothing but the standard library (not
  even Foundation): ThinkNodes also compiles its scanners to WebAssembly.
- `RawEditText` and `RawEditEditor` use nothing but the standard library either, no key paths
  as functions (`map(\.x)`), and no `??` with something that throws on its right: Embedded
  Swift has none of these. Run `Tests/Wasm/check.sh` after changing them.
- How wide a character is comes from one table for all programs, `CharacterWidths.swift`, made
  by `Support/character-widths.py` from the Unicode data.
- What a front end needs must be `public`; nothing here may know about a front end.
- Tests: `make test-kit` one folder up, or `swift test` here.

### A formatted page of your own

`RawEditPage` breaks a Markdown text into lines and tells where everything is; drawing is left to you.
`PageContent(bytes)` is what the text is made of (on any thread), `PageLayout` lays out what is asked for,
with widths from the `PageFonts` that you give it. Nothing but the standard library. `RawEditMarkdown` next to
this package draws it with Core Text.

### What a Markdown text is made of

`RawEditHighlight` has a parser of its own for GitHub's Markdown, without dependencies. It makes
two steps: the blocks of the whole text, then what is inside of a line, only for the blocks that
are asked for. Every part knows the bytes that it was made from:

```swift
let document = MarkdownDocument(bytes)
var budget = document.nameBudget  // the same variable for all the blocks
for (index, block) in document.blocks.enumerated() where block.kind.hasInlines {
	let inlines = document.inlines(of: index, budget: &budget)
	var next = inlines.first
	while let one = next {
		let part = inlines.parts[one]  // its kind; `firstChild` for what is in it
		print(block.kind, part.kind, document.ranges(of: part.whole, in: index))
		next = part.next
	}
}
```

It holds the whole text in memory (up to 2 GB). Raw HTML is recognized, but not interpreted.
