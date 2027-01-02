import AppKit
import Foundation
import Testing
import WebKit
import RawEditHTML
import RawEditHTMLPanel
import RawEditMarkdown
import RawEditSession
@testable import RawEditMac

@MainActor
private func wait(_ what: String, until isDone: () async -> Bool) async throws {
	for _ in 0..<500 {
		if await isDone() { return }
		try await pause(20)
	}
	Issue.record("timed out: \(what)")
}

@MainActor
@Test func anHTMLFileHasItsWebPageBesideIt() async throws {
	_ = NSApplication.shared
	let folder = FileManager.default.temporaryDirectory.appendingPathComponent("rawedit-html-\(UUID().uuidString)")
	defer { try? FileManager.default.removeItem(at: folder) }
	for name in ["pages", "css"] { try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true) }
	let file = folder.appendingPathComponent("pages/about.html")
	try Data().write(to: folder.appendingPathComponent("index.html"))
	try Data("body { font: 18px sans-serif; background: #eef6ff } h1 { color: #b02a50 } li { color: #2a7 }".utf8).write(to: folder.appendingPathComponent("css/site.css"))
	try Data("""
		<!DOCTYPE html>
		<html lang="hu">
		<head><meta charset="utf-8"><link rel="stylesheet" href="../css/site.css"></head>
		<body>
		<h1>Árvíztűrő weblap</h1>
		<ul><li>egy</li><li>kettő</li></ul>
		<p id="by">without scripts</p>
		<script>document.getElementById('by').textContent = 'with scripts'</script>
		</body>
		</html>
		""".utf8).write(to: file)
	let controller = DocumentWindowController(session: try LaunchOptions().makeSession(path: file.path), fontSize: 13)
	controller.window.setContentSize(NSSize(width: 1100, height: 500))
	controller.refresh()
	#expect(controller.pageKind == .html && controller.split.mode == .source)

	func item(_ action: Selector, _ tag: Int = 0) -> NSMenuItem {
		let item = NSMenuItem(title: "", action: action, keyEquivalent: "")
		item.tag = tag
		return item
	}
	let scripts = item(#selector(DocumentWindowController.toggleScripts(_:)))
	#expect(!controller.validateMenuItem(scripts))
	var chosen: [String] = []
	controller.onPageMode = { chosen.append("\($0) \($1)") }
	controller.choosePageMode(item(#selector(DocumentWindowController.choosePageMode(_:)), 1))
	#expect(chosen == ["html both"])

	func web() -> WKWebView? { controller.split.webPage?.subviews.first as? WKWebView }
	func text() async -> String {
		guard let web = web() else { return "" }
		return await withCheckedContinuation { done in
			web.callAsyncJavaScript("return document.body.innerText", arguments: [:], in: nil, in: .defaultClient) { result in
				MainActor.assumeIsolated { done.resume(returning: (try? result.get()) as? String ?? "") }
			}
		}
	}
	try await wait("page") { await text().contains("without scripts") }
	#expect(controller.validateMenuItem(scripts) && scripts.state == .off)
	controller.toggleScripts(nil)
	#expect(controller.validateMenuItem(scripts) && scripts.state == .on)
	try await wait("scripts") { await text().contains("with scripts") }

	// Light and dark are for the page, not for the text.
	let dark = item(#selector(DocumentWindowController.choosePageLook(_:)), 2), around = controller.panel.effectiveAppearance.name
	#expect(controller.validateMenuItem(dark) && dark.state == .off)
	controller.choosePageLook(dark)
	#expect(controller.validateMenuItem(dark) && dark.state == .on)
	#expect(web()?.effectiveAppearance.name == .darkAqua && controller.panel.effectiveAppearance.name == around)

	// What is typed is there without being saved.
	_ = try controller.session.goTo(line: 7)
	controller.perform(.insert(text: "<p>Még nincs mentve</p>"))
	try await wait("typing") { await text().contains("Még nincs mentve") }
	#expect(controller.session.document.isModified)

	_ = snapshot(controller.window.contentView!, "10-html-text")
	// The text is there before WebKit has drawn it, so the picture may need some tries.
	var shown: NSBitmapImageRep?
	for _ in 0..<50 {
		let image: Data? = await withCheckedContinuation { done in
			guard let web = web() else { return done.resume(returning: nil) }
			web.takeSnapshot(with: nil) { image, _ in done.resume(returning: image?.tiffRepresentation) }
		}
		shown = image.flatMap(NSBitmapImageRep.init(data:))
		if let shown, colourCount(shown) > 10 { break }
		try await Task.sleep(for: .milliseconds(100))
	}
	let picture = try #require(shown)
	#expect(colourCount(picture) > 10)
	if let folder = ProcessInfo.processInfo.environment["RAWEDIT_SNAPSHOT_DIR"] {
		try picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("10-html-page.png"))
	}

	// Another file begins without what this one was allowed, and a page of another kind is made as that.
	controller.perform(.saveAs(path: folder.appendingPathComponent("other.html").path))
	#expect(!controller.runsScripts && controller.split.mode == .both)
	try await wait("other page") { await text().contains("without scripts") }
	controller.perform(.saveAs(path: folder.appendingPathComponent("other.md").path))
	#expect(controller.pageKind == .markdown)
	try await wait("Markdown") { controller.split.page is MarkdownView }
	#expect(!controller.validateMenuItem(scripts))
	controller.requestClose()
}
