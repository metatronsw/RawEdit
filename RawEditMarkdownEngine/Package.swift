// swift-tools-version: 5.9
import PackageDescription

// Markdown to HTML by GitHub's own rules: the C sources of cmark-gfm, copied in so that
// nothing has to be downloaded, and a Swift function on top of them.
//
// A program that links swift-cmark already must not take this package too: the names of
// the C functions are the same. It leaves that one, or gives RawEditMarkdown its own function.
//
// Compiles with Swift 5.9 (Xcode 15) and later; the tests need Swift 6.
#if compiler(>=6.0)
let languageVersions: [SwiftVersion] = [.version("6")]
let tests: [Target] = [
	// The fixtures are read from the source folder, not bundled.
	.testTarget(
		name: "RawEditMarkdownEngineTests",
		dependencies: [
			"RawEditMarkdownEngine", "CMarkGFM", .product(name: "RawEditHighlight", package: "RawEditKit"),
			.product(name: "RawEditText", package: "RawEditKit"), .product(name: "RawEditEditor", package: "RawEditKit"),
		], exclude: ["Fixtures"])
]
#else
let languageVersions: [SwiftVersion] = [.v5]
let tests: [Target] = []
#endif

let package = Package(
	name: "RawEditMarkdownEngine",
	platforms: [.macOS(.v13), .iOS(.v16)],
	products: [
		.library(name: "RawEditMarkdownEngine", targets: ["RawEditMarkdownEngine"]),
		// The C functions themselves, for a program that walks the tree of the document.
		.library(name: "CMarkGFM", targets: ["CMarkGFM"]),
	],
	dependencies: [.package(path: "../RawEditKit")],
	targets: [
		.target(name: "CMarkGFM", exclude: ["COPYING"], cSettings: [.define("CMARK_THREADING")]),
		.target(
			name: "RawEditMarkdownEngine",
			dependencies: ["CMarkGFM", .product(name: "RawEditHighlight", package: "RawEditKit")]),
	] + tests,
	swiftLanguageVersions: languageVersions
)
