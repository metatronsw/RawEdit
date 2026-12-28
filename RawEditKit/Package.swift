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
    .testTarget(name: "RawEditCoreTests", dependencies: ["RawEditCore"]),
    // The fixtures are read from the source folder, not bundled.
    .testTarget(name: "RawEditHighlightTests", dependencies: ["RawEditHighlight"], exclude: ["Fixtures"]),
    .testTarget(name: "RawEditEditorTests", dependencies: ["RawEditCore", "RawEditHighlight", "RawEditEditor"]),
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
            name: "RawEditKit", targets: ["RawEditCore", "RawEditHighlight", "RawEditEditor", "RawEditSession"]),
        // Or only the layer that is needed (each brings the ones below it).
        .library(name: "RawEditCore", targets: ["RawEditCore"]),
        .library(name: "RawEditHighlight", targets: ["RawEditHighlight"]),
        .library(name: "RawEditEditor", targets: ["RawEditEditor"]),
        .library(name: "RawEditSession", targets: ["RawEditSession"]),
    ],
    targets: [
        // Editing engine: documents of any size, undo, saving, the edit journal.
        .target(name: "RawEditCore"),
        // Syntax colouring: scanners that turn bytes into coloured ranges. Standard library only.
        .target(name: "RawEditHighlight"),
        // Editor state (cursor, selection, wrapping, hex view) that renders to a cell grid.
        .target(name: "RawEditEditor", dependencies: ["RawEditCore", "RawEditHighlight"]),
        // Control of one open document: commands, questions to the user, background
        // work, saving. Every front end is built on it.
        .target(name: "RawEditSession", dependencies: ["RawEditCore", "RawEditEditor"]),
    ] + tests,
    swiftLanguageVersions: languageVersions
)
