import AppKit
import Foundation
import Network
import Testing
import WebKit
import RawEditCore
import RawEditEditor
import RawEditMarkdown
import RawEditSession
import RawEditViews
@testable import RawEditHTML
import RawEditHTMLPanel

@MainActor
private func wait(_ what: String, seconds: Double = 15, until isDone: () async -> Bool) async throws {
	let end = Date().addingTimeInterval(seconds)
	while Date() < end {
		if await isDone() { return }
		try await Task.sleep(nanoseconds: 20_000_000)
	}
	Issue.record("timed out: \(what)")
}

/// What `script` gives on the page, as text, from our world or from the page's own.
@MainActor
private func ask(_ page: HTMLPreview, _ script: String, in world: WKContentWorld = .defaultClient) async -> String {
	await withCheckedContinuation { done in
		page.web.callAsyncJavaScript("return String(\(script))", arguments: [:], in: nil, in: world) { result in
			onMainThread { done.resume(returning: (try? result.get()) as? String ?? "") }
		}
	}
}

@MainActor
private func text(_ page: HTMLPreview) async -> String { await ask(page, "document.body.innerText.trim()") }

@MainActor
private func makePage(_ text: String, at file: URL?, in folder: URL? = nil, _ set: (HTMLPreview) -> Void = { _ in }) -> HTMLPreview {
	_ = NSApplication.shared
	let page = HTMLPreview(source: .init(files: HTMLFiles(file: file, folder: folder)))
	page.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
	set(page)
	page.show(utf8: Array(text.utf8))
	return page
}

@MainActor
@Test func thePageComesFromTheTextAndItsFilesFromTheSite() async throws {
	try await withSite([
		"index.html": "", "css/site.css": "p { color: rgb(1, 2, 3) }", "css/more.css": "p { margin-top: 7px }", "pages/árvíz tűrő.html": "on the disk",
		"frame.html": "<p>inside</p>",
	]) { folder in
		let file = folder.appendingPathComponent("pages/árvíz tűrő.html")
		let page = makePage(
			"""
			<link rel=stylesheet href="../css/site.css"><link rel=stylesheet href="/css/more.css"><link rel=stylesheet href="../none.css">
			<meta charset="iso-8859-1"><p>tükörfúrógép</p><iframe src="/frame.html"></iframe>
			""", at: file, in: HTMLFiles.site(of: file))
		try await wait("page") { await text(page) == "tükörfúrógép" }
		try await wait("styles") { await ask(page, "getComputedStyle(document.querySelector('p')).color") == "rgb(1, 2, 3)" }
		try await wait("styles from the top") { await ask(page, "getComputedStyle(document.querySelector('p')).marginTop") == "7px" }
		try await wait("frame") { await ask(page, "document.querySelector('iframe').contentDocument.body.innerText.trim()") == "inside" }

		// The same file changes on the disk.
		try Data("p { color: rgb(9, 9, 9) }".utf8).write(to: folder.appendingPathComponent("css/site.css"))
		page.reload()
		try await wait("new styles") { await ask(page, "getComputedStyle(document.querySelector('p')).color") == "rgb(9, 9, 9)" }
	}
}

@MainActor
@Test func scriptsRunOnlyWhenAllowed() async throws {
	try await withSite(["a.js": "export const word = 'module'", "data.json": "{\"n\": 5}"]) { folder in
		let page = makePage(
			"""
			<body><p id=a>none</p><p id=b>none</p><p id=c>none</p><noscript>without</noscript>
			<script>document.getElementById('a').textContent = 'inline ' + typeof RTCPeerConnection</script>
			<script type=module>import { word } from './a.js'; document.getElementById('b').textContent = word</script>
			<script>fetch('data.json').then(r => r.json()).then(d => document.getElementById('c').textContent = d.n)</script>
			""", at: folder.appendingPathComponent("page.html"))
		try await wait("page") { await text(page).contains("without") }
		try await Task.sleep(nanoseconds: 300_000_000)
		#expect(await ask(page, "document.getElementById('a').textContent") == "none")
		page.runsScripts = true
		try await wait("scripts") {
			await ask(page, "['a', 'b', 'c'].map(one => document.getElementById(one).textContent)") == "inline undefined,module,5"
		}
		// Ours cannot be seen from the page.
		#expect(await ask(page, "typeof rawedit + typeof webkit", in: .page) != "objectobject")
		page.runsScripts = false
		try await wait("no scripts") { await ask(page, "document.getElementById('a').textContent") == "none" }
	}
}

/// A web server that only notes what it was asked for.
private final class Counter: @unchecked Sendable {
	private let lock = NSLock()
	private var calls: [String] = []
	private var joined = 0
	private let listener: NWListener
	var asked: [String] { lock.withLock { calls } }
	/// Connections, whether or not anything was asked for on them.
	var count: Int { lock.withLock { joined } }
	var port: UInt16 { listener.port?.rawValue ?? 0 }

	init() throws {
		let settings = NWParameters.tcp
		settings.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
		listener = try NWListener(using: settings)
		listener.newConnectionHandler = { [weak self] one in
			guard let self else { return }
			self.lock.withLock { self.joined += 1 }
			one.start(queue: .global())
			one.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
				let line = String(decoding: data ?? Data(), as: UTF8.self).prefix { !$0.isNewline }
				self.lock.withLock { self.calls.append(String(line)) }
				one.send(
					content: Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8),
					completion: .contentProcessed { _ in one.cancel() })
			}
		}
		listener.start(queue: .global())
	}
	deinit { listener.cancel() }
}

@MainActor
@Test func nothingComesFromTheNetworkUnlessAllowed() async throws {
	let server = try Counter()
	try await wait("server") { server.port != 0 }
	let at = "127.0.0.1:\(server.port)"
	let page = makePage(
		"""
		<body style="background: url(http://\(at)/back.png)"><img src="http://\(at)/a.png"><link rel=stylesheet href="http://\(at)/a.css">
		<iframe src="http://\(at)/frame"></iframe><p id=done></p>
		<link rel="preconnect" href="http://\(at)/"><link rel=prefetch href="http://\(at)/next">
		<form id=form action="http://\(at)/form" method=post></form>
		<script>
		fetch('http://\(at)/fetch').catch(() => 0); navigator.sendBeacon('http://\(at)/beacon', 'x'); new WebSocket('ws://\(at)/socket');
		window.open('http://\(at)/open'); document.getElementById('form').submit();
		setTimeout(() => { document.getElementById('done').textContent = 'done'; location = 'http://\(at)/away' }, 50);
		</script>
		""", at: nil) { $0.runsScripts = true }
	var opened: [URL] = []
	page.source.openAddress = { opened.append($0) }
	try await wait("page") { await ask(page, "document.getElementById('done').textContent") == "done" }
	try await Task.sleep(nanoseconds: 700_000_000)
	#expect(server.asked == [] && server.count == 0)
	#expect(opened.isEmpty)
	page.usesNetwork = true
	try await wait("calls") { server.asked.count >= 3 }
	// Even then the page does not leave for another one.
	try await Task.sleep(nanoseconds: 300_000_000)
	#expect(page.web.url?.scheme == HTMLPreview.scheme && opened.isEmpty)
}

@MainActor
@Test func linksGoToTheProgramOnlyWhenTheUserClicks() async throws {
	try await withSite(["other.html": ""]) { folder in
		let page = makePage("<a id=file href='other.html#x'>a</a> <a id=web href='https://example.com/' target=_blank>b</a> <a id=here href='#end'>c</a><p style='height: 3000px'><p id=end>", at: folder.appendingPathComponent("page.html"))
		var files: [String] = [], addresses: [String] = []
		page.source.openFile = { files.append($0.lastPathComponent) }
		page.source.openAddress = { addresses.append($0.absoluteString) }
		try await wait("page") { await text(page).hasPrefix("a b c") }
		_ = await ask(page, "document.getElementById('file').click()")
		try await Task.sleep(nanoseconds: 200_000_000)
		#expect(files.isEmpty)
		for name in ["file", "web", "here"] {
			page.web.lastUse = Date()
			_ = await ask(page, "document.getElementById('\(name)').click()")
			try await Task.sleep(nanoseconds: 200_000_000)
		}
		#expect(files == ["other.html"])
		#expect(addresses == ["https://example.com/"])
		#expect((Double(await ask(page, "document.scrollingElement.scrollTop")) ?? 0) > 1000)
	}
}

@MainActor
private func makeSplit(_ text: String) -> MarkdownSplitPanel {
	_ = NSApplication.shared
	let document = Document(bytes: Array(text.utf8))
	let split = MarkdownSplitPanel(
		editor: EditorPanel(session: Session(document: document, editor: Editor(document: document))), html: .init(files: HTMLFiles(file: nil)))
	split.frame = NSRect(x: 0, y: 0, width: 900, height: 400)
	split.layoutSubtreeIfNeeded()
	split.delay = 0.02
	split.mode = .both
	split.layoutSubtreeIfNeeded()
	split.editor.refresh()
	return split
}

private let long = "<!DOCTYPE html>\n<style>\n" + String(repeating: "p { }\n", count: 200) + "</style>\n<body>\n"
	+ (1...200).map { "<p id=\"p\($0)\" style=\"height: \($0 % 3 == 0 ? 90 : 20)px\">\($0)</p>\n" }.joined() + "</body>\n"

@MainActor
@Test func thePageFollowsTheTextAndStaysWhenItIsEdited() async throws {
	let split = makeSplit(long)
	try await wait("page") { if let page = split.webPage { await text(page).hasSuffix("200") } else { false } }
	let page = try #require(split.webPage)
	func top() async -> Double { Double(await ask(page, "document.scrollingElement.scrollTop")) ?? -1 }
	#expect(await top() == 0)

	// Line 204 + n has paragraph n.
	_ = try split.editor.session.scrollTo(line: 304)
	split.editor.refresh()
	let wanted = Double(await ask(page, "document.getElementById('p100').getBoundingClientRect().top + document.scrollingElement.scrollTop")) ?? -1
	#expect(wanted > 1000)
	try await wait("following") { abs(await top() - wanted) < 30 }

	// The user scrolls the page, then the text becomes another one: the page stays where it is.
	_ = await ask(page, "(dispatchEvent(new Event('wheel')), document.scrollingElement.scrollTo(0, 777))")
	try await wait("told") { page.top == 777 }
	page.show(utf8: Array(long.replacingOccurrences(of: ">50<", with: ">new<").utf8))
	try await wait("edit") { await text(page).contains("new") }
	#expect(await top() == 777)

	// What is typed comes to the page by itself.
	_ = try split.editor.session.goTo(line: 205)
	split.editor.perform(.insert(text: "<i>typed</i>"))
	try await wait("typing") { await text(page).contains("typed") }
	split.stop()
}

@MainActor
@Test func aScriptWithoutAnEndDoesNotHoldThePage() async throws {
	let page = makePage("<p>one</p><script>addEventListener('load', () => setTimeout(() => { while (true) {} }, 100))</script>", at: nil) { $0.runsScripts = true }
	try await wait("page") { await text(page) == "one" }
	try await Task.sleep(nanoseconds: 300_000_000)
	let old = ObjectIdentifier(page.web)
	page.show(utf8: Array("<p>two</p>".utf8))
	try await wait("the corrected page") { page.web.url != nil && ObjectIdentifier(page.web) != old ? await text(page) == "two" : false }
}

/// How long a page takes by the size of the text; only with RAWEDIT_HTML_BENCH=1.
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["RAWEDIT_HTML_BENCH"] != nil))
func measurePages() async throws {
	for size in [16 << 10, 256 << 10, 1 << 20, 2 << 20, 4 << 20, 8 << 20] {
		let part = "<div class=\"x\"><h2>Lorem</h2><p>Lorem <b>ipsum</b> dolor sit amet, <a href=\"#\">árvíztűrő</a>.</p><ul><li>a</li><li>b</li></ul></div>\n"
		let body = String(repeating: part, count: size / part.utf8.count)
		var start = Date()
		let marks = HTMLMarks(Array(body.utf8))
		let scan = Date().timeIntervalSince(start)
		start = Date()
		let page = makePage(body + "<p>end</p>", at: nil)
		try await wait("page", seconds: 60) { page.top != nil }
		let ready = Date().timeIntervalSince(start)
		start = Date()
		page.show(utf8: Array(("<p id=new></p>" + body).utf8))
		try await wait("edit", seconds: 60) { await ask(page, "!!document.getElementById('new') && document.scrollingElement.scrollHeight > 1000") == "true" }
		print("HTML \(size >> 10) KB: marks \(Int(scan * 1000)) ms (\(marks.end) lines), first page \(Int(ready * 1000)) ms, after an edit \(Int(Date().timeIntervalSince(start) * 1000)) ms")
	}
}

@MainActor
@Test func thePageIsToldLightOrDark() async throws {
	let page = makePage("<p>x", at: nil)
	page.appearance = NSAppearance(named: .aqua)
	try await wait("page") { await text(page) == "x" }
	func isDark() async -> String { await ask(page, "matchMedia('(prefers-color-scheme: dark)').matches") }
	#expect(await isDark() == "false")
	page.look = .dark
	try await wait("dark") { await isDark() == "true" }
	// Also in the web view that comes in its place.
	page.runsScripts = true
	try await wait("still dark") { await text(page) == "x" ? await isDark() == "true" : false }
	page.look = .light
	try await wait("light") { await isDark() == "false" }
	page.appearance = NSAppearance(named: .darkAqua)
	page.look = .auto
	try await wait("as around it") { await isDark() == "true" }
}

/// A page that a script fills in only a while after it was loaded, as most do.
private let slow = "<body style='margin: 0; background: #f00'><p id=x>raw</p><script>setTimeout(() => { document.body.style.background = '#0f0' }, 200)</script>"

/// What is seen of the page: the colour in the middle.
@MainActor
private func seen(_ page: HTMLPreview) async -> String {
	let image: Data? = await withCheckedContinuation { done in
		page.web.takeSnapshot(with: nil) { image, _ in done.resume(returning: image?.tiffRepresentation) }
	}
	guard let picture = image.flatMap(NSBitmapImageRep.init(data:)),
		let colour = picture.colorAt(x: picture.pixelsWide / 2, y: picture.pixelsHigh / 2)?.usingColorSpace(.sRGB)
	else { return "nothing" }
	let isRed = colour.redComponent > 0.6, isGreen = colour.greenComponent > 0.6
	return isRed == isGreen ? "other" : isRed ? "raw" : "done"
}

@MainActor
@Test func aPageWithoutItsScriptsIsNotSeenAfterAnEdit() async throws {
	let page = makePage(slow, at: nil) { $0.runsScripts = true }
	try await wait("page") { await seen(page) == "done" }
	for text in ["<p>one</p>", "<p>two</p>"] {
		page.show(utf8: Array((slow + text).utf8))
		let start = Date()
		var wasRaw = false
		while Date().timeIntervalSince(start) < 1 {
			let isCovered = page.cover != nil, what = await seen(page)
			if what == "raw" {
				wasRaw = true
				#expect(isCovered, "\(Int(Date().timeIntervalSince(start) * 1000)) ms")
			}
		}
		#expect(wasRaw && page.cover == nil)
	}
	// Whoever scrolls sees the page itself.
	page.show(utf8: Array((slow + "<p>three</p>").utf8))
	try await wait("cover") { page.cover != nil }
	page.web.onScroll()
	#expect(page.cover == nil)
	// Without scripts there is nothing to wait for.
	page.runsScripts = false
	try await wait("raw page") { await seen(page) == "raw" }
	page.show(utf8: Array(slow.utf8))
	try await Task.sleep(nanoseconds: 50_000_000)
	#expect(page.cover == nil)
}

@MainActor
@Test func aPageTellsWhetherItHasScripts() async throws {
	for (text, expected) in [
		("<p>x</p><script>var a = 1</script>", true), ("<p>x</p><script src='a.js'></script>", true), ("<p onclick='a()'>x</p>", true),
		("<p>x</p><a href='javascript:a()'>y</a>", true), ("<p>x</p><script type=module>1</script>", true),
		("<p>x</p><script type='text/javascript; charset=utf-8'>1</script>", true),
		("<p>x</p><SCRIPT SRC=a.js></SCRIPT>", true),
		("<p>x</p><script type='application/ld+json'>{}</script>", false), ("<p>x</p><!-- <script>1</script> -->", false), ("<p one=1 on>x</p>", false),
		 ("<p>x</p><script> </script>", false), ("<p>script on</p>", false),
	] {
		#expect(HTMLMarks(Array(text.utf8)).hasScripts == expected, "\(text)")
		let page = makePage(text, at: nil)
		try await wait(text) { page.top != nil }
		#expect(page.hasScripts == expected, "\(text)")
	}
}
