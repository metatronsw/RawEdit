# RawEditKit

The shared core of RawEdit, as a Swift package: everything that does not depend on
how it is shown. No dependencies, no AppKit, UIKit or terminal code. macOS 13, iOS 16,
Linux; compiles with Swift 5.9 and later (the tests need Swift 6).

| Library | What it is | Uses |
|---|---|---|
| `RawEditCore` | documents of any size, undo, saving in place, the edit journal | Foundation |
| `RawEditHighlight` | syntax colouring: bytes in, coloured ranges out | standard library only |
| `RawEditEditor` | cursor, selection, wrapping, hex view; renders to a grid of cells | the two above |
| `RawEditSession` | one open document under control: commands, questions, search, saving | all of the above |
| `RawEditKit` | all four together | |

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

There is no ready-made view in the package. `Sources/Mac/Views` one folder up shows
how one is made with AppKit.

## Rules for changing it

- `RawEditHighlight` is meant to be the one place where the colouring is developed, for
  RawEdit and for ThinkNodes. It must go on using nothing but the standard library (not
  even Foundation): ThinkNodes also compiles its scanners to WebAssembly.
- What a front end needs must be `public`; nothing here may know about a front end.
- Tests: `make test-kit` one folder up, or `swift test` here.
