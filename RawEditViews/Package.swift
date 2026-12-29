// swift-tools-version: 5.9
import PackageDescription

// The views of RawEdit for programs that want to show an editor: the grid of cells,
// what draws it, and a panel that connects them to a session. No windows, menus or
// dialogs: those belong to the program around it.
//
// Compiles with Swift 5.9 (Xcode 15) and later; the tests need Swift 6.
#if compiler(>=6.0)
let languageVersions: [SwiftVersion] = [.version("6")]
let tests: [Target] = [
	.testTarget(
		name: "RawEditViewsTests",
		dependencies: ["RawEditViews", .product(name: "RawEditKit", package: "RawEditKit")])
]
#else
let languageVersions: [SwiftVersion] = [.v5]
let tests: [Target] = []
#endif

let package = Package(
	name: "RawEditViews",
	platforms: [.macOS(.v13), .iOS(.v16)],
	products: [.library(name: "RawEditViews", targets: ["RawEditViews"])],
	dependencies: [.package(path: "../RawEditKit")],
	targets: [
		// The drawing (GridPainter) works on every Apple system; the views are AppKit's.
		.target(
			name: "RawEditViews",
			dependencies: ["RawEditCore", "RawEditEditor", "RawEditSession"].map {
				.product(name: $0, package: "RawEditKit")
			})
	] + tests,
	swiftLanguageVersions: languageVersions
)
