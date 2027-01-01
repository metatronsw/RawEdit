// swift-tools-version: 5.9
import PackageDescription

// The formatted page of a Markdown text: RawEditMarkdown draws it by itself, on macOS beside the
// editor of RawEditViews too; RawEditMarkdownWeb shows it in WebKit (macOS), from HTML that the
// program makes (RawEdit's own function for that is in RawEditMarkdownEngine).
//
// Compiles with Swift 5.9 (Xcode 15) and later; the tests need Swift 6.
let kit: [Target.Dependency] = ["RawEditCore", "RawEditEditor", "RawEditPage", "RawEditSession"].map {
	.product(name: $0, package: "RawEditKit")
} + [.product(name: "RawEditViews", package: "RawEditViews")]

#if compiler(>=6.0)
let languageVersions: [SwiftVersion] = [.version("6")]
let tests: [Target] = [.testTarget(name: "RawEditMarkdownTests", dependencies: ["RawEditMarkdown", "RawEditMarkdownWeb"] + kit)]
#else
let languageVersions: [SwiftVersion] = [.v5]
let tests: [Target] = []
#endif

let package = Package(
	name: "RawEditMarkdown",
	platforms: [.macOS(.v13), .iOS(.v16)],
	products: [
		.library(name: "RawEditMarkdown", targets: ["RawEditMarkdown"]),
		.library(name: "RawEditMarkdownWeb", targets: ["RawEditMarkdownWeb"]),
	],
	dependencies: [.package(path: "../RawEditKit"), .package(path: "../RawEditViews")],
	targets: [
		.target(name: "RawEditMarkdown", dependencies: kit),
		.target(name: "RawEditMarkdownWeb", dependencies: ["RawEditMarkdown"] + kit),
	] + tests,
	swiftLanguageVersions: languageVersions
)
