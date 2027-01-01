// swift-tools-version: 5.9
import PackageDescription

// Compiles with Swift 5.9 (Xcode 15) and later. Swift 6 also builds the tests, which
// need Swift Testing, and checks the code by the rules of the Swift 6 language mode.
#if compiler(>=6.0)
let languageVersions: [SwiftVersion] = [.version("6")]
#else
let languageVersions: [SwiftVersion] = [.v5]
#endif

#if compiler(>=6.0)
let tests: [Target] = [
    .testTarget(name: "RawEditTextTests", dependencies: ["RawEditText", "RawEditCore"]),
    .testTarget(name: "RawEditCoreTests", dependencies: ["RawEditText", "RawEditCore"]),
    // The fixtures are read from the source folder, not bundled.
    .testTarget(name: "RawEditHighlightTests", dependencies: ["RawEditHighlight"], exclude: ["Fixtures"]),
    .testTarget(name: "RawEditEditorTests", dependencies: ["RawEditCore", "RawEditHighlight", "RawEditEditor"], exclude: ["Fixtures"]),
    .testTarget(name: "RawEditPageTests", dependencies: ["RawEditHighlight", "RawEditPage"]),
    .testTarget(name: "RawEditSessionTests", dependencies: ["RawEditCore", "RawEditEditor", "RawEditSession"]),
]
#else
let tests: [Target] = []
#endif

// The shared core of RawEdit: everything that does not depend on how it is shown.
// It has no dependencies and no AppKit, UIKit or terminal code, so any program can
// build an editor on it (RawEdit's own front ends are in the package one folder up).
let package = Package(
    name: "RawEditKit",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [
        // All of it.
        .library(
            name: "RawEditKit",
            targets: ["RawEditText", "RawEditCore", "RawEditHighlight", "RawEditEditor", "RawEditPage", "RawEditSession"]),
        // Or only the layer that is needed (each brings the ones below it).
        .library(name: "RawEditText", targets: ["RawEditText"]),
        .library(name: "RawEditCore", targets: ["RawEditCore"]),
        .library(name: "RawEditHighlight", targets: ["RawEditHighlight"]),
        .library(name: "RawEditEditor", targets: ["RawEditEditor"]),
        .library(name: "RawEditPage", targets: ["RawEditPage"]),
        .library(name: "RawEditSession", targets: ["RawEditSession"]),
    ],
    targets: [
        // The text itself: pieces, undo, line numbers, search, changes that go out and come in.
        // Standard library only (but for a lock), so that it also runs in a browser.
        .target(name: "RawEditText"),
        // Documents of any size on top of it: files, saving, the edit journal.
        .target(name: "RawEditCore", dependencies: ["RawEditText"]),
        // Syntax colouring: scanners that turn bytes into coloured ranges. Standard library only.
        .target(name: "RawEditHighlight"),
        // Editor state (cursor, selection, wrapping, hex view) that renders to a cell grid.
        .target(name: "RawEditEditor", dependencies: ["RawEditText", "RawEditHighlight"]),
        // The formatted page of a Markdown text: which letter is where. Lines are broken by a table of
        // widths, so they are the same on every system. Standard library only.
        .target(name: "RawEditPage", dependencies: ["RawEditHighlight", "RawEditEditor"]),
        // Control of one open document: commands, questions to the user, background
        // work, saving. Every front end is built on it.
        .target(name: "RawEditSession", dependencies: ["RawEditCore", "RawEditEditor"]),
    ] + tests,
    swiftLanguageVersions: languageVersions
)
