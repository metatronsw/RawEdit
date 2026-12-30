// swift-tools-version: 5.9
import PackageDescription

// A Markdown preview beside the editor of RawEditViews, for programs on macOS. It does
// not know how Markdown becomes HTML: the program gives it a function for that (RawEdit's
// own is in RawEditMarkdownEngine).
//
// Compiles with Swift 5.9 (Xcode 15) and later; the tests need Swift 6.
let kit: [Target.Dependency] = ["RawEditCore", "RawEditEditor", "RawEditSession"].map {
	.product(name: $0, package: "RawEditKit")
} + [.product(name: "RawEditViews", package: "RawEditViews")]

#if compiler(>=6.0)
let languageVersions: [SwiftVersion] = [.version("6")]
let tests: [Target] = [.testTarget(name: "RawEditMarkdownTests", dependencies: ["RawEditMarkdown"] + kit)]
#else
let languageVersions: [SwiftVersion] = [.v5]
let tests: [Target] = []
#endif

let package = Package(
	name: "RawEditMarkdown",
	// Nothing is in it on iOS yet, but a program for both must be able to depend on it.
	platforms: [.macOS(.v13), .iOS(.v16)],
	products: [.library(name: "RawEditMarkdown", targets: ["RawEditMarkdown"])],
	dependencies: [.package(path: "../RawEditKit"), .package(path: "../RawEditViews")],
	targets: [.target(name: "RawEditMarkdown", dependencies: kit)] + tests,
	swiftLanguageVersions: languageVersions
)
