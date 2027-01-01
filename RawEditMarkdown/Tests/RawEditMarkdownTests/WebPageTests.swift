import AppKit
import Foundation
import Testing
import WebKit
import RawEditCore
import RawEditEditor
import RawEditSession
import RawEditViews
import RawEditMarkdown
@testable import RawEditMarkdownWeb

/// Stands in for a program's own Markdown: `#` headings, and a paragraph for any other
/// line. A line that begins with `<` is taken over as it is.
@Sendable private func page(_ text: String) -> String {
	var html = ""
	for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() where !line.isEmpty {
		let place = "data-sourcepos=\"\(index + 1):1-\(index + 1):\(line.utf8.count)\""
		let level = line.prefix { $0 == "#" }.count
		if line.hasPrefix("<") {
			html += line
		} else if level > 0 {
			html += "<h\(level) \(place)>\(line.dropFirst(level + 1))</h\(level)>\n"
		} else {
			html += "<p \(place)>\(line)</p>\n"
		}
	}
	return html
}

private let long = (1...30).map { "# Part \($0)\n\n" + String(repeating: "text\n\n", count: 5 + $0 % 7) }.joined()

@MainActor
private func makeSplit(
	_ text: String, _ mode: MarkdownSplitPanel.Mode = .both, source: MarkdownPreview.Source = .init(html: page)
) -> MarkdownSplitPanel {
	_ = NSApplication.shared
	let document = Document(bytes: Array(text.utf8))
	let split = MarkdownSplitPanel(
		editor: EditorPanel(session: Session(document: document, editor: Editor(document: document))), web: source)
	split.frame = NSRect(x: 0, y: 0, width: 900, height: 400)
	split.layoutSubtreeIfNeeded()
	split.delay = 0.02
	split.mode = mode
	split.layoutSubtreeIfNeeded()
	split.editor.refresh()
	return split
}

@MainActor
private func wait(_ what: String, until isDone: () async -> Bool) async throws {
	for _ in 0..<300 {
		if await isDone() { return }
		try await Task.sleep(nanoseconds: 20_000_000)
	}
	Issue.record("timed out: \(what)")
}

@MainActor
private func ask(_ split: MarkdownSplitPanel, _ script: String) async -> String {
	guard let web = split.preview?.web else { return "" }
	return await withCheckedContinuation { done in
		web.callAsyncJavaScript("return String(\(script))", arguments: [:], in: nil, in: .defaultClient) { result in
			onMainThread { done.resume(returning: (try? result.get()) as? String ?? "") }
		}
	}
}

@MainActor
private func number(_ split: MarkdownSplitPanel, _ script: String) async -> Double { Double(await ask(split, script)) ?? .nan }

private func titleTop(_ number: Int) -> String { "document.querySelectorAll('h1')[\(number - 1)].getBoundingClientRect().top" }

@MainActor
@Test func theHeadingsComeFromThePage() async throws {
	let split = makeSplit("# One\n\ntext\n\n## Two & more\n<section class=\"footnotes\"><h1>no</h1></section>\n")
	var changes = 0
	split.onHeadingsChanged = { changes += 1 }
	try await wait("headings") { split.headings.count == 2 }
	#expect(split.headings == [.init(level: 1, title: "One", line: 1), .init(level: 2, title: "Two & more", line: 5)])
	#expect(changes == 1)
	split.stop()
}

@MainActor
@Test func thePageGoesAlongWithTheText() async throws {
	let split = makeSplit(long)
	try await wait("headings") { split.headings.count == 30 }
	for part in [12, 3, 20] {
		let line = try #require(split.headings[part - 1].line)
		_ = try split.editor.session.scrollTo(line: line)
		split.editor.refresh()
		#expect(split.editor.topLinePosition == Double(line))
		try await wait("part \(part)") { abs(await number(split, titleTop(part))) < 2 }
	}
	// Both ends.
	split.editor.perform(.move(.documentEnd))
	try await wait("end") { await ask(split, "Math.abs(innerHeight + scrollY - document.scrollingElement.scrollHeight) < 2") == "true" }
	split.editor.perform(.move(.documentStart))
	try await wait("start") { await number(split, "scrollY") == 0 }
	// What it goes by only grows, on both sides.
	#expect(await ask(split, "rawedit.state().marks.every((m, i, all) => !i || (m[0] > all[i - 1][0] && m[1] >= all[i - 1][1]))") == "true")
	split.stop()
}

@MainActor
@Test func jumpingToAHeadingMovesBothSides() async throws {
	let split = makeSplit(long)
	try await wait("headings") { split.headings.count == 30 }
	split.scroll(toHeading: 14)
	#expect(split.editor.topLine == split.headings[14].line)
	try await wait("page") { abs(await number(split, titleTop(15)) - 8) < 2 }
	split.stop()
}

@MainActor
@Test func editsAppearAndNothingIsLostBetweenTheModes() async throws {
	let split = makeSplit(long)
	try await wait("headings") { split.headings.count == 30 }
	let editor = split.editor
	_ = try editor.session.goTo(line: 60)
	_ = try editor.session.scrollTo(line: 60)
	editor.refresh()
	try await wait("following") { await number(split, "scrollY") > 500 }
	let top = editor.topLine
	editor.perform(.insert(text: "# New part\n\n"))
	try await wait("new heading") { split.headings.contains { $0.title == "New part" } }
	#expect(await number(split, "scrollY") > 500)

	split.mode = .page
	#expect(editor.isHidden)
	split.mode = .source
	#expect(!editor.isHidden)
	split.mode = .both
	split.layoutSubtreeIfNeeded()
	#expect(split.editor === editor)
	#expect(abs(editor.frame.width - 450) < 2)
	#expect(editor.topLine == top)
	editor.perform(.undo)
	try await wait("undone") { !split.headings.contains { $0.title == "New part" } }
	split.stop()
}

@MainActor
@Test func onlyTheTextNeedsNoPage() async throws {
	let split = makeSplit("# One\n", .source)
	try await Task.sleep(nanoseconds: 100_000_000)
	#expect(split.page == nil)
	split.keepsHeadings = true
	try await wait("headings") { split.headings.count == 1 }
	split.stop()
}

@MainActor
@Test func aLongTextHasANoteInstead() async throws {
	let split = makeSplit("# One\n")
	try await wait("headings") { split.headings.count == 1 }
	split.limit = 3
	try await wait("too large") { split.isTooLarge }
	#expect(split.headings.isEmpty)
	#expect(split.preview?.isHidden == true)
	split.limit = 1000
	try await wait("back") { split.headings.count == 1 }
	split.stop()
}

/// What the page may do: show pictures the program gives, and nothing else.
@MainActor
@Test func thePageRunsNothingAndAsksOnlyTheProgram() async throws {
	final class Asked: @unchecked Sendable {
		private let lock = NSLock()
		private var paths: [String] = []
		func add(_ path: String) { lock.withLock { paths.append(path) } }
		var all: [String] { lock.withLock { paths.sorted() } }
	}
	let asked = Asked()
	let svg = Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"70\" height=\"900\"/>".utf8)
	let source = MarkdownPreview.Source(
		html: page,
		image: { file in
			asked.add(file.path)
			return file.lastPathComponent == "kép 1.svg" ? (svg, "image/svg+xml") : nil
		}, folder: URL(fileURLWithPath: "/tmp/some folder/docs"))
	let split = makeSplit("""
		<img id="a" src="k%C3%A9p%201.svg">
		<img id="b" src="../missing.png" onerror="document.title = 'ran'">
		<img id="c" src="https://127.0.0.1:9/x.png">
		<script>document.title = 'ran'</script>
		# After
		""", source: source)
	try await wait("pictures") { asked.all.count == 2 }
	try await wait("loaded") { await number(split, "document.getElementById('a').naturalWidth") == 70 }
	#expect(asked.all == ["/tmp/some folder/docs/kép 1.svg", "/tmp/some folder/missing.png"])
	#expect(await number(split, "document.getElementById('c').naturalWidth") == 0)
	#expect(await ask(split, "document.title") == "")
	split.stop()
}

@MainActor
@Test func linksLeadToFilesAndHeadings() async throws {
	var opened: [String] = []
	var source = MarkdownPreview.Source(html: page, folder: URL(fileURLWithPath: "/tmp/docs"))
	source.openFile = { opened.append($0.path) }
	let split = makeSplit(long + "# Árvíz & Tűrő tükör\n\n" + String(repeating: "text\n\n", count: 40), source: source)
	try await wait("headings") { split.headings.count == 31 }
	let preview = try #require(split.preview)
	preview.open(URL(string: "rawedit-file://local/tmp/docs/other.md#part")!)
	#expect(opened == ["/tmp/docs/other.md"])
	preview.open(URL(string: "rawedit-file://local/tmp/docs/#%C3%A1rv%C3%ADz--t%C5%B1r%C5%91-t%C3%BCk%C3%B6r")!)
	try await wait("anchor") { abs(await number(split, titleTop(31)) - 8) < 2 }
	#expect(opened.count == 1)
	// A link that is really clicked goes the same way; the page itself stays.
	_ = await ask(split, "(() => { const a = document.createElement('a'); a.href = 'next.md'; document.body.append(a); a.click(); })()")
	try await wait("click") { opened.last == "/tmp/docs/next.md" }
	#expect(await number(split, "document.querySelectorAll('h1').length") == 31)
	split.stop()
}

@MainActor
@Test func thePartOfAWrappedLineCounts() throws {
	let document = Document(bytes: Array(("one\n" + String(repeating: "word ", count: 400) + "\nlast\n" + String(repeating: "x\n", count: 50)).utf8))
	let editor = Editor(document: document)
	editor.resize(columns: 50, rows: 10)
	_ = try editor.render()
	#expect(editor.topLinePosition == 1)
	var before = 1.0
	for _ in 0..<30 {
		try editor.scroll(rows: 1)
		let now = try #require(editor.topLinePosition)
		#expect(now > before && now < 3)
		before = now
	}
}

@MainActor
@Test func aPictureInTheTextItselfIsShown() async throws {
	let gif = "data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"
	let split = makeSplit("<img id=\"a\" src=\"\(gif)\">\n# After\n")
	try await wait("headings") { split.headings.count == 1 }
	try await wait("picture") { await number(split, "document.getElementById('a').naturalWidth") == 1 }
	split.stop()
}

@MainActor
@Test func aTextThatStopsWebKitIsNotTriedForEver() async throws {
	let split = makeSplit("# One\n")
	try await wait("headings") { split.headings.count == 1 }
	let preview = try #require(split.preview)
	// Once can be anything: the page comes back.
	preview.webViewWebContentProcessDidTerminate(preview.web)
	#expect(!preview.hasFailed)
	try await wait("back") { await number(split, "document.querySelectorAll('h1').length") == 1 }
	preview.webViewWebContentProcessDidTerminate(preview.web)
	#expect(preview.hasFailed && preview.isHidden)
	// Another text gets its chance.
	split.editor.session.replaceForTest("# Two\n")
	split.editor.refresh()
	try await wait("two") { split.headings.map(\.title) == ["Two"] }
	#expect(!preview.hasFailed && !preview.isHidden)
	split.stop()
}

/// In a window that is really seen the page glides; only with RAWEDIT_UI_TESTS=1.
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["RAWEDIT_UI_TESTS"] != nil))
func aVisiblePageGlides() async throws {
	let split = makeSplit(long)
	let window = NSWindow(contentRect: split.frame, styleMask: [.titled], backing: .buffered, defer: false)
	window.isReleasedWhenClosed = false
	window.contentView = split
	window.orderFrontRegardless()
	defer { window.close(); split.stop() }
	try await wait("headings") { split.headings.count == 30 }
	try await wait("visible") { await ask(split, "document.hidden") == "false" }
	let line = try #require(split.headings[1].line)
	_ = try split.editor.session.scrollTo(line: line)
	split.editor.refresh()
	var seen = Set<Double>()
	try await wait("part 2") {
		seen.insert(await number(split, "scrollY"))
		return abs(await number(split, titleTop(2))) < 2
	}
	let isHidden = await ask(split, "document.hidden")
	let state = "window seen: \(window.occlusionState.contains(.visible)), page hidden: \(isHidden)"
	#expect(seen.count > 2, "steps: \(seen.sorted()), \(state)")
}

@MainActor
@Test func onlyTheNewestOfManyTextsMatters() async throws {
	let split = makeSplit("# 0\n")
	split.delay = 0
	for index in 1...40 {
		split.editor.session.replaceForTest("# \(index)\n")
		split.editor.refresh()
		if index % 4 == 0 { try await Task.sleep(nanoseconds: 3_000_000) }
	}
	try await wait("newest") { split.headings.map(\.title) == ["40"] }
	try await Task.sleep(nanoseconds: 200_000_000)
	#expect(split.headings.map(\.title) == ["40"])
	split.stop()
}

extension Session {
	fileprivate func replaceForTest(_ text: String) { _ = try? replaceContent(with: Array(text.utf8)) }
}
