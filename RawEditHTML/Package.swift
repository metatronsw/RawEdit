// swift-tools-version: 5.9
import PackageDescription

// The web page of an HTML text while it is being edited, in WebKit. RawEditHTML is the page alone and
// needs nothing else; RawEditHTMLPanel puts it beside the editor of RawEditViews.
//
// Nothing else in this repository depends on this package but the RawEdit app.
// Compiles with Swift 5.9 (Xcode 15) and later; the tests need Swift 6.
let panel: [Target.Dependency] = [
	"RawEditHTML", .product(name: "RawEditMarkdown", package: "RawEditMarkdown"),
	.product(name: "RawEditViews", package: "RawEditViews"),
]

#if compiler(>=6.0)
let languageVersions: [SwiftVersion] = [.version("6")]
let kit: [Target.Dependency] = ["RawEditCore", "RawEditEditor", "RawEditSession"].map { .product(name: $0, package: "RawEditKit") }
let tests: [Target] = [.testTarget(name: "RawEditHTMLTests", dependencies: ["RawEditHTMLPanel"] + panel + kit)]
#else
let languageVersions: [SwiftVersion] = [.v5]
let tests: [Target] = []
#endif

let package = Package(
	name: "RawEditHTML",
	platforms: [.macOS(.v13)],
	products: [
		.library(name: "RawEditHTML", targets: ["RawEditHTML"]),
		.library(name: "RawEditHTMLPanel", targets: ["RawEditHTMLPanel"]),
	],
	dependencies: [.package(path: "../RawEditKit"), .package(path: "../RawEditViews"), .package(path: "../RawEditMarkdown")],
	targets: [
		.target(name: "RawEditHTML"),
		.target(name: "RawEditHTMLPanel", dependencies: panel),
	] + tests,
	swiftLanguageVersions: languageVersions
)
