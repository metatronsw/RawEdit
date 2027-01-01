import AppKit
import Foundation
import Testing
import WebKit
import RawEditMarkdown
import RawEditMarkdownEngine
import RawEditSession
@testable import RawEditMac

@MainActor
private func webView(in view: NSView) -> WKWebView? {
	view as? WKWebView ?? view.subviews.lazy.compactMap { webView(in: $0) }.first
}

@MainActor
private func wait(_ what: String, until isDone: () -> Bool) async throws {
	for _ in 0..<300 {
		if isDone() { return }
		try await pause(20)
	}
	Issue.record("timed out: \(what)")
}

@MainActor
private func openFile(_ name: String, _ text: String) throws -> DocumentWindowController {
	_ = NSApplication.shared
	let folder = FileManager.default.temporaryDirectory.appendingPathComponent("rawedit-md-\(UUID().uuidString)")
	try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
	let file = folder.appendingPathComponent(name)
	try Data(text.utf8).write(to: file)
	let controller = DocumentWindowController(session: try LaunchOptions().makeSession(path: file.path), fontSize: 13)
	controller.window.setContentSize(NSSize(width: 1100, height: 620))
	controller.window.layoutIfNeeded()
	controller.refresh()
	return controller
}

private let text = """
	# RawEdit előnézet

	Szöveg **félkövér**, *dőlt*, `kód` és [link](https://example.com).

	| Név | Érték |
	|---|--:|
	| árvíz | 12 |
	| tükör | 3 |

	- [x] kész
	- [ ] nyitott

	## Kód

	```swift
	// A comment
	let name = "RawEdit", size = 12
	```

	> Idézet és lábjegyzet[^1].

	[^1]: A lábjegyzet szövege.

	""".replacingOccurrences(of: "\n\t", with: "\n")

@MainActor
@Test func aMarkdownFileHasItsPageBesideIt() async throws {
	let controller = try openFile("sample.md", text)
	defer { try? FileManager.default.removeItem(at: controller.window.representedURL!.deletingLastPathComponent()) }
	#expect(controller.pageKind == .markdown)
	#expect(controller.split.mode == .source)

	func item(_ tag: Int) -> NSMenuItem {
		let item = NSMenuItem(title: "", action: #selector(DocumentWindowController.choosePageMode(_:)), keyEquivalent: "")
		item.tag = tag
		return item
	}
	var chosen: [String] = []
	controller.onPageMode = { chosen.append("\($0) \($1)") }
	controller.choosePageMode(item(1))
	let both = item(1)
	#expect(controller.validateMenuItem(both) && both.state == .on)
	try await wait("headings") { controller.split.headings.map(\.title) == ["RawEdit előnézet", "Kód"] }

	controller.window.layoutIfNeeded()
	_ = snapshot(controller.window.contentView!, "9-markdown-text")
	#expect(controller.split.page is MarkdownView)
	let toPrint = NSMenuItem(title: "", action: #selector(DocumentWindowController.printDocument(_:)), keyEquivalent: "")
	#expect(controller.validateMenuItem(toPrint))
	let toSwitch = NSMenuItem(title: "", action: #selector(DocumentWindowController.toggleWebKit(_:)), keyEquivalent: "")
	#expect(controller.validateMenuItem(toSwitch) && toSwitch.state == .off)
	controller.setWebKit(true)
	#expect(controller.validateMenuItem(toSwitch) && toSwitch.state == .on)
	try await wait("page in WebKit") { webView(in: controller.split) != nil && controller.split.headings.count == 2 }
	#expect(!controller.validateMenuItem(toPrint))
	let web = try #require(webView(in: controller.split))
	for (name, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
		controller.window.appearance = NSAppearance(named: look)
		try await pause(200)
		let image: Data? = await withCheckedContinuation { done in
			web.takeSnapshot(with: nil) { image, _ in done.resume(returning: image?.tiffRepresentation) }
		}
		let picture = try #require(image.flatMap(NSBitmapImageRep.init(data:)))
		#expect(colourCount(picture) > 10)
		if let folder = ProcessInfo.processInfo.environment["RAWEDIT_SNAPSHOT_DIR"] {
			try picture.representation(using: .png, properties: [:])?
				.write(to: URL(fileURLWithPath: folder).appendingPathComponent("9-markdown-page-\(name).png"))
		}
	}

	// Finding is done on the page while only that is in view.
	controller.setWebKit(false)
	controller.choosePageMode(item(2))
	try await wait("own page") { controller.split.page is MarkdownView && controller.split.headings.count == 2 }
	controller.perform(.find)
	#expect(controller.split.mode == .page)
	let own = try #require(controller.split.page as? MarkdownView)
	own.find("nyitott")
	try await wait("found") { own.found.count == 1 }
	_ = snapshot(controller.window.contentView!, "9-markdown-find")

	// Going somewhere in the text needs the text.
	#expect(controller.panel.isHidden)
	controller.perform(.move(.documentEnd))
	#expect(controller.split.mode == .both)
	#expect(chosen == ["markdown both", "markdown page"])

	// Under another kind of name only the text is left.
	let other = controller.window.representedURL!.deletingLastPathComponent().appendingPathComponent("sample.txt")
	controller.perform(.saveAs(path: other.path))
	#expect(controller.pageKind == nil)
	#expect(controller.split.mode == .source)
	#expect(!controller.validateMenuItem(item(1)))
	controller.requestClose()
}

@MainActor
@Test func otherFilesHaveNoPage() throws {
	let controller = try openFile("sample.json", "{}")
	defer { try? FileManager.default.removeItem(at: controller.window.representedURL!.deletingLastPathComponent()) }
	controller.setPageMode(.both)
	#expect(controller.split.mode == .source)
	controller.requestClose()
}

/// How long a page takes by the size of the text; only with RAWEDIT_MARKDOWN_BENCH=1.
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["RAWEDIT_MARKDOWN_BENCH"] != nil))
func measureMarkdownPages() async throws {
	let own = [256 << 10, 1 << 20, 2 << 20, 8 << 20, 32 << 20].map { ($0, false) }
	for (size, isWeb) in own + [256 << 10, 1 << 20, 2 << 20].map({ ($0, true) }) {
		let part = text.replacingOccurrences(of: "\n\t", with: "\n") + "\n" + String(repeating: "Lorem ipsum dolor sit amet, árvíztűrő. ", count: 40) + "\n\n"
		let all = String(repeating: part, count: size / part.utf8.count)
		var start = Date()
		let html = MarkdownHTML.render(all)
		let made = Date().timeIntervalSince(start)
		let controller = try openFile("big.md", all)
		controller.setWebKit(isWeb)
		start = Date()
		controller.setPageMode(.both)
		try await wait("page of \(size)") { !controller.split.headings.isEmpty }
		let shown = Date().timeIntervalSince(start)
		// The first call lays the page out and measures the places, the second only moves.
		if !isWeb {
			var moves: [Double] = []
			for line in [2000.0, 1000.0] {
				start = Date()
				controller.split.page?.follow(line: line, atEnd: false)
				controller.split.displayIfNeeded()
				moves.append(Date().timeIntervalSince(start) * 1000)
			}
			print("MARKDOWN \(size >> 10) KB, own page: first \(Int(shown * 1000)) ms, moves \(moves.map { String(format: "%.1f", $0) }) ms")
			controller.requestClose()
			continue
		}
		let web = try #require(webView(in: controller.split))
		var moves: [Double] = []
		for line in [2000.0, 1000.0] {
			start = Date()
			await withCheckedContinuation { done in
				web.callAsyncJavaScript(
					"rawedit.follow(line, false); return 1", arguments: ["line": line], in: nil, in: .defaultClient
				) { _ in done.resume() }
			}
			moves.append(Date().timeIntervalSince(start))
		}
		let times = [made, shown, moves[0], moves[1]].map { String(format: "%.0f", $0 * 1000) }
		print("MARKDOWN \(size >> 10) KB: html \(times[0]) ms, first page \(times[1]) ms, move \(times[2]), then \(times[3]) ms; html \(html.utf8.count >> 10) KB")
		controller.requestClose()
		try? FileManager.default.removeItem(at: controller.window.representedURL!.deletingLastPathComponent())
	}
}
