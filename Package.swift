// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RawEdit",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "RawEditCore", targets: ["RawEditCore"]),
        .library(name: "RawEditEditor", targets: ["RawEditEditor"]),
        .executable(name: "rawedit", targets: ["rawedit"]),
    ],
    targets: [
        // UI-independent editing engine. No AppKit/UIKit/terminal dependencies allowed here.
        .target(name: "RawEditCore"),
        // UI-independent editor state (cursor, selection, wrapping, hex view) that renders to a cell grid.
        .target(name: "RawEditEditor", dependencies: ["RawEditCore"]),
        // Terminal front end.
        .executableTarget(name: "rawedit", dependencies: ["RawEditCore", "RawEditEditor"]),
        .testTarget(name: "RawEditCoreTests", dependencies: ["RawEditCore"]),
        .testTarget(name: "RawEditEditorTests", dependencies: ["RawEditCore", "RawEditEditor"]),
        .testTarget(name: "raweditTests", dependencies: ["rawedit"]),
    ]
)
