// swift-tools-version: 6.0
import PackageDescription

var products: [Product] = [
    .library(name: "RawEditCore", targets: ["RawEditCore"]),
    .library(name: "RawEditHighlight", targets: ["RawEditHighlight"]),
    .library(name: "RawEditEditor", targets: ["RawEditEditor"]),
    .library(name: "RawEditSession", targets: ["RawEditSession"]),
    .executable(name: "rawedit", targets: ["rawedit"]),
]

var targets: [Target] = [
    // UI-independent editing engine. No AppKit/UIKit/terminal dependencies allowed here.
    .target(name: "RawEditCore"),
    // Syntax colouring: scanners that turn bytes into coloured ranges. Standard library only.
    .target(name: "RawEditHighlight"),
    // UI-independent editor state (cursor, selection, wrapping, hex view) that renders to a cell grid.
    .target(name: "RawEditEditor", dependencies: ["RawEditCore", "RawEditHighlight"]),
    // UI-independent control of one open document: commands, questions to the user,
    // background work, saving. Every front end is built on it.
    .target(name: "RawEditSession", dependencies: ["RawEditCore", "RawEditEditor"]),
    // Terminal front end.
    .executableTarget(name: "rawedit", dependencies: ["RawEditCore", "RawEditEditor", "RawEditSession"]),
    .testTarget(name: "RawEditCoreTests", dependencies: ["RawEditCore"]),
    // The fixtures are read from the source folder, not bundled.
    .testTarget(name: "RawEditHighlightTests", dependencies: ["RawEditHighlight"], exclude: ["Fixtures"]),
    .testTarget(name: "RawEditEditorTests", dependencies: ["RawEditCore", "RawEditHighlight", "RawEditEditor"]),
    .testTarget(name: "RawEditSessionTests", dependencies: ["RawEditCore", "RawEditEditor", "RawEditSession"]),
    .testTarget(name: "raweditTests", dependencies: ["rawedit"]),
]

#if os(macOS)
// Graphical front end for macOS (AppKit). `make app` wraps it into RawEdit.app.
products.append(.executable(name: "RawEditMac", targets: ["RawEditMac"]))
targets.append(.executableTarget(name: "RawEditMac", dependencies: ["RawEditCore", "RawEditEditor", "RawEditSession"]))
targets.append(.testTarget(
    name: "RawEditMacTests", dependencies: ["RawEditMac", "RawEditCore", "RawEditEditor", "RawEditSession"]))
#endif

let package = Package(name: "RawEdit", platforms: [.macOS(.v13)], products: products, targets: targets)
