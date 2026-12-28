// swift-tools-version: 5.9
import PackageDescription

// Compiles with Swift 5.9 (Xcode 15) and later. Swift 6 also builds the tests, which
// need Swift Testing, and checks the code by the rules of the Swift 6 language mode.
#if compiler(>=6.0)
let languageVersions: [SwiftVersion] = [.version("6")]
#else
let languageVersions: [SwiftVersion] = [.v5]
#endif

// The programs: the terminal version and the macOS app. What they share is the
// package in RawEditKit.
let kit: [Target.Dependency] = ["RawEditCore", "RawEditEditor", "RawEditSession"].map {
    .product(name: $0, package: "RawEditKit")
}

var products: [Product] = [.executable(name: "rawedit", targets: ["rawedit"])]

var targets: [Target] = [
    // Terminal front end.
    .executableTarget(name: "rawedit", dependencies: kit, path: "Sources/Terminal"),
]

#if os(macOS)
// Graphical front end for macOS (AppKit): Views draws and takes input, App has the
// windows, menus and the start. `make app` wraps it into RawEdit.app.
products.append(.executable(name: "RawEditMac", targets: ["RawEditMac"]))
targets.append(.executableTarget(name: "RawEditMac", dependencies: kit, path: "Sources/Mac"))
#endif

#if compiler(>=6.0)
targets.append(.testTarget(name: "raweditTests", dependencies: ["rawedit"], path: "Tests/TerminalTests"))
#if os(macOS)
targets.append(.testTarget(name: "RawEditMacTests", dependencies: ["RawEditMac"] + kit, path: "Tests/MacTests"))
#endif
#endif

let package = Package(
    name: "RawEdit", platforms: [.macOS(.v13)], products: products,
    dependencies: [.package(path: "RawEditKit")], targets: targets,
    swiftLanguageVersions: languageVersions)
