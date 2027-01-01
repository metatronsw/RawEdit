import AppKit
import Foundation
import RawEditCore
import RawEditEditor
import RawEditPage
import RawEditSession
import RawEditViews
import Testing
@testable import RawEditMarkdown

private let long = (1...30).map { "# Part \($0)\n\n" + String(repeating: "text\n\n", count: 5 + $0 % 7) }.joined()

let everything = """
	# RawEdit előnézet

	Egy bekezdés **félkövér**, *dőlt*, ~~áthúzott~~ és `kód` szöveggel, [hivatkozással](https://example.com) és lábjegyzettel[^1]. \
	Elég hosszú ahhoz, hogy több sorba törjön, akármilyen széles is az ablak, amelyben éppen megjelenik.

	## Listák

	- egy
	- kettő
	  - belső
	    - még beljebb
	3. három
	4. négy

	- [x] kész
	- [ ] nincs kész

	> Idézet, benne `kód`.
	>
	> > Még egy.

	```swift
	/// Megjegyzés
	func add(_ a: Int, _ b: Int) -> Int { return a + b } // és egy nagyon hosszú sor, amely nem fér ki a lapra, ezért oldalra kell görgetni
	let name = "ékezet"
	```

	| Név | Érték | Leírás |
	|:----|:-----:|-------:|
	| egy | 1 | rövid |
	| **kettő** | 22 | hosszabb szöveg |
	| három | `333` | 日本語 és 👍🏽 |

	---

	日本語のテキスト。 שלום עולם, مرحبا, हिन्दी, e\u{301}kezet 👩‍👩‍👧 🇭🇺 ❤️

	![kép](kep.png)

	###### Hatodik szint

	[^1]: A lábjegyzet szövege.
	""".replacingOccurrences(of: "\n\t", with: "\n")

@MainActor
private func wait(_ what: String, until isDone: () -> Bool) async throws {
	for _ in 0..<300 {
		if isDone() { return }
		try await Task.sleep(nanoseconds: 10_000_000)
	}
	Issue.record("timed out: \(what)")
}

@MainActor
private func makeView(_ text: String, size: NSSize = NSSize(width: 520, height: 400), source: MarkdownSource = .init()) async throws -> MarkdownView {
	_ = NSApplication.shared
	let view = MarkdownView(source: source)
	view.frame = NSRect(origin: .zero, size: size)
	view.layoutSubtreeIfNeeded()
	view.show(utf8: Array(text.utf8))
	try await wait("page") { view.page.layout != nil }
	return view
}

@MainActor
private func makeSplit(_ text: String, _ mode: MarkdownSplitPanel.Mode = .both) -> MarkdownSplitPanel {
	_ = NSApplication.shared
	let document = Document(bytes: Array(text.utf8))
	let split = MarkdownSplitPanel(
		editor: EditorPanel(session: Session(document: document, editor: Editor(document: document))), source: MarkdownSource())
	split.frame = NSRect(x: 0, y: 0, width: 900, height: 400)
	split.layoutSubtreeIfNeeded()
	split.delay = 0.02
	split.mode = mode
	split.layoutSubtreeIfNeeded()
	split.editor.refresh()
	return split
}

@MainActor
private func own(_ split: MarkdownSplitPanel) -> PageController { (split.page as! MarkdownView).page }

@MainActor
private func picture(_ view: NSView, _ name: String) throws -> NSBitmapImageRep {
	let picture = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
	view.cacheDisplay(in: view.bounds, to: picture)
	if let folder = ProcessInfo.processInfo.environment["RAWEDIT_SNAPSHOT_DIR"] {
		try picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
	}
	return picture
}

private func colours(_ picture: NSBitmapImageRep) -> Int {
	var seen = Set<UInt32>()
	for y in stride(from: 0, to: picture.pixelsHigh, by: 2) {
		for x in stride(from: 0, to: picture.pixelsWide, by: 2) {
			var pixel = [Int](repeating: 0, count: 5)
			picture.getPixel(&pixel, atX: x, y: y)
			seen.insert(UInt32(pixel[0] >> 4) << 8 | UInt32(pixel[1] >> 4) << 4 | UInt32(pixel[2] >> 4))
		}
	}
	return seen.count
}

private func png(_ width: Int, _ height: Int) -> Data {
	let picture = NSBitmapImageRep(
		bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
		colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
	for y in 0..<height {
		for x in 0..<width {
			var pixel = [0, x * 255 / width, 255, 255]
			picture.setPixel(&pixel, atX: x, y: y)
		}
	}
	return picture.representation(using: .png, properties: [:])!
}

/// One after another: they draw and wait on the main thread.
@MainActor
@Suite(.serialized) struct OwnPageTests {
	@Test func everythingIsDrawn() async throws {
		let source = MarkdownSource(folder: URL(fileURLWithPath: "/tmp/docs"), image: { $0.path == "/tmp/docs/kep.png" ? (png(120, 60), "image/png") : nil })
		let view = try await makeView(everything, size: NSSize(width: 560, height: 1500), source: source)
		try await wait("picture") {
			// (The box is made again when it is drawn.)
			_ = view.page.box(at: 1200)
			return view.page.layout!.kept.contains { $0.texts.contains { $0.images.contains { $0.width == 120 } } }
		}
		for (name, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
			view.appearance = NSAppearance(named: look)
			#expect(colours(try picture(view, "10-page-\(name)")) > 30)
		}
		view.appearance = NSAppearance(named: .aqua)
		view.selectAll(nil)
		_ = view.page.scrollAside(at: NSPoint(x: 100, y: 640), by: 90)
		_ = try picture(view, "10-page-selected")
		#expect(view.selectedText?.contains("- [x] kész") == true && view.selectedText?.contains("három\t333\t日本語 és 👍🏽") == true)
	}

	@Test func thePageGoesAlongWithTheText() async throws {
		let split = makeSplit(long)
		try await wait("headings") { split.headings.count == 30 }
		#expect(split.headings[11] == MarkdownHeading(level: 1, title: "Part 12", line: split.headings[11].line))
		let page = own(split)
		for part in [12, 3, 20] {
			let line = try #require(split.headings[part - 1].line)
			_ = try split.editor.session.scrollTo(line: line)
			split.editor.refresh()
			#expect(page.position.item == page.layout?.content.headings[part - 1].item)
		}
		split.editor.perform(.move(.documentEnd))
		#expect(page.scrollPart?.part == 1)
		split.editor.perform(.move(.documentStart))
		#expect(page.position == PagePosition())
		split.scroll(toHeading: 14)
		#expect(split.editor.topLine == split.headings[14].line)
		#expect(page.box(at: 9)?.box.item == page.layout?.content.headings[14].item)
		split.stop()
	}

	@Test func editsKeepThePlace() async throws {
		let split = makeSplit(long, .page)
		try await wait("headings") { split.headings.count == 30 }
		let page = own(split)
		// Scrolled by the user, the page stays where it is when something changes above it.
		page.scroll(toHeading: 20)
		page.scroll(by: 30)
		let before = try #require(page.box(at: 0)), heading = page.layout?.content.items[before.box.item].line
		_ = try split.editor.session.goTo(line: 3)
		split.editor.perform(.insert(text: "# New part\n\nmore\n\n"))
		try await wait("new heading") { split.headings.contains { $0.title == "New part" } }
		let after = try #require(page.box(at: 0))
		#expect(page.layout?.content.items[after.box.item].line == heading.map { $0 + 4 } && abs(after.y - before.y) < 1)
		split.editor.perform(.undo)
		try await wait("undone") { !split.headings.contains { $0.title == "New part" } }
		#expect(page.layout?.content.items[page.position.item].line == heading)
		split.stop()
	}

	@Test func otherPagesTakeItsPlace() async throws {
		let split = makeSplit("# One\n")
		try await wait("headings") { split.headings.count == 1 }
		let first = split.page
		split.makePage = { MarkdownView() }
		try await wait("another") { split.page != nil && split.page !== first && split.headings.count == 1 }
		#expect(first?.superview == nil)
		split.limit = 3
		try await wait("too large") { split.isTooLarge }
		#expect(split.headings.isEmpty && split.page?.isHidden == true)
		split.limit = 100
		try await wait("back") { split.headings.count == 1 }
		split.stop()
	}

	@Test func selectingWithTheMouse() async throws {
		let view = try await makeView("one two *three*\n\n- four\n- five [six](x.md)\n")
		let page = view.page
		func middle(_ item: Int, _ offset: Int) -> CGPoint {
			let rect = page.rects(span(item, offset))[0]
			return CGPoint(x: rect.minX + 1, y: rect.midY)
		}
		page.beginSelection(at: page.place(at: middle(0, 4))!, by: .character)
		#expect(view.selectedText == nil)
		page.extendSelection(to: page.place(at: middle(2, 4))!)
		#expect(view.selectedText == "two three\n\n- four\n- five")
		// Backwards, by words, by whole items.
		page.extendSelection(to: page.place(at: middle(0, 0))!)
		#expect(view.selectedText == "one ")
		page.beginSelection(at: page.place(at: middle(0, 5))!, by: .word)
		#expect(view.selectedText == "two")
		page.extendSelection(to: page.place(at: middle(0, 9))!)
		#expect(view.selectedText == "two three")
		page.extendSelection(to: page.place(at: middle(0, 1))!)
		#expect(view.selectedText == "one two")
		page.beginSelection(at: page.place(at: middle(1, 1))!, by: .item)
		#expect(view.selectedText == "- four")
		view.copy(nil)
		#expect(NSPasteboard.general.string(forType: .string) == "- four")
	}

	@Test func linksLeadSomewhere() async throws {
		var opened: [String] = []
		let source = MarkdownSource(
			folder: URL(fileURLWithPath: "/tmp/docs"), openFile: { opened.append($0.path) }, openAddress: { opened.append($0.absoluteString) })
		let view = try await makeView(
			"[a](../k%C3%A9p%201.md#x) [b](#árvíz--tűrő) <https://x.y/z> [d](javascript:1) [^n]\n\n" + long + "# Árvíz & tűrő\n\n" + long + "[^n]: note", source: source)
		let page = view.page
		for (offset, wanted) in [(0, "/tmp/kép 1.md"), (4, "https://x.y/z")] {
			let rect = page.rects(span(0, offset))[0]
			let link = try #require(page.link(at: CGPoint(x: rect.midX, y: rect.midY)))
			page.open(link.address)
			#expect(opened.last == wanted)
		}
		let text = try #require(page.layout?.box(0))
		page.open(try #require(text.link(at: 2)).address)
		#expect(page.box(at: 9)?.box.texts[0].scalars.first == "Á")
		#expect(text.link(at: 18) == nil)
		page.open(try #require(text.link(at: text.length - 1)).address)
		#expect(page.scrollPart?.part == 1)
		#expect(opened.count == 2)
	}

	@Test func addressesAreTakenApart() {
		func address(_ text: String) -> MarkdownAddress? { MarkdownAddress(Array(text.utf8), folder: URL(fileURLWithPath: "/a/b")) }
		#expect(address("c.md") == .file(URL(fileURLWithPath: "/a/b/c.md")) && address("/c%20d.png?raw=1") == .file(URL(fileURLWithPath: "/c d.png")))
		#expect(address("#x%20y") == .anchor("x y") && address("mailto:a@b.c") == .outside(URL(string: "mailto:a@b.c")!))
		#expect(address("data:image/png;base64,AAEC") == .data(Data([0, 1, 2])))
		#expect(address("//host/x") == nil && address("file:///etc/passwd") == nil && address("") == nil && address("javascript:x") == nil)
		#expect(address("https://a.b/é ő") != nil)
	}

	@Test func searchingThePage() async throws {
		let view = try await makeView("Árvíz one\n\n" + long + "| a | ONE |\n|---|---|\n\n```\nx one\n```\n\n**o**ne\n")
		var told = 0
		view.onFound = { told += 1 }
		view.find("one")
		try await wait("found") { view.found.count == 4 }
		#expect(view.found.current == 1)
		view.findNext(backward: true)
		#expect(view.found.current == 4 && view.page.scrollPart?.part == 1)
		view.findNext()
		#expect(view.found.current == 1 && view.page.position == PagePosition())
		view.find("ÁRVÍZ")
		try await wait("letters") { view.found.count == 1 }
		// It goes on in a new text.
		view.show(utf8: Array("árvíz ÁRVÍZ".utf8))
		try await wait("again") { view.found.count == 2 }
		_ = try picture(view, "10-page-found")
		view.find(nil)
		#expect(view.found.count == 0 && told >= 6)
	}

	@Test func thePageIsPrinted() async throws {
		let view = try await makeView(everything + "\n\n" + long + "\n\n" + String(repeating: "word ", count: 5000))
		let sheet = CGSize(width: 480, height: 680)
		let sheets = try #require(view.page.sheets(sheet))
		#expect(sheets.starts.count > 4)
		// One after the other, none longer than the paper, and the last one reaches the end.
		let tops = sheets.starts.map(sheets.layout.y(of:)) + [sheets.layout.height]
		for (from, to) in zip(tops, tops.dropFirst()) { #expect(to > from && to - from <= sheet.height + 30, "\(from) \(to)") }
		let file = FileManager.default.temporaryDirectory.appendingPathComponent("page-\(ProcessInfo.processInfo.processIdentifier).pdf")
		defer { try? FileManager.default.removeItem(at: file) }
		let info = NSPrintInfo()
		info.jobDisposition = .save
		info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = file
		let print = view.printPage(info)
		print.showsPrintPanel = false
		print.showsProgressPanel = false
		#expect(print.run())
		let made = try #require(CGPDFDocument(file as CFURL))
		#expect(made.numberOfPages > 4)
		if let folder = ProcessInfo.processInfo.environment["RAWEDIT_SNAPSHOT_DIR"] {
			let copy = URL(fileURLWithPath: folder).appendingPathComponent("10-page.pdf")
			try? FileManager.default.removeItem(at: copy)
			try FileManager.default.copyItem(at: file, to: copy)
		}
	}

	@Test func voiceOverHearsTheItems() async throws {
		let view = try await makeView("## Title\n\ntext [link](a.md)\n\n- item\n")
		let elements = (view.surface.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
		#expect(elements.count == 3)
		#expect(elements[0].accessibilityRole()?.rawValue == "AXHeading" && elements[0].accessibilityLabel() == "Title")
		#expect(elements[1].accessibilityValue() as? String == "text link" && elements[1].accessibilityCustomActions()?.first?.name == "Open link link")
		#expect(elements[2].accessibilityValue() as? String == "- item")
	}

	/// Without a page there is nothing at its edge either: no divider to see or to drag, which would be in the way of the
	/// window's own edge.
	@Test func oneSideAloneHasNoDivider() throws {
		let split = makeSplit("text\n", .source)
		split.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
		func dividers() -> [CGFloat] {
			stride(from: 0, through: 599.5, by: 0.5).filter { split.hitTest(NSPoint(x: $0, y: 200)) is NSSplitView }
		}
		for mode in [MarkdownSplitPanel.Mode.source, .both, .source, .page, .source] {
			split.mode = mode
			split.layoutSubtreeIfNeeded()
			if mode == .both {
				#expect(!dividers().isEmpty)
			} else {
				#expect(dividers().isEmpty, "\(mode): \(dividers())")
				#expect(mode == .page || split.editor.frame == split.bounds, "\(split.editor.frame)")
			}
		}
	}

	@Test func theWindowMayHaveAnySize() async throws {
		let view = try await makeView(everything + long)
		for size in [(40, 40), (120, 600), (1600, 90), (17, 300), (520, 400)] {
			view.frame.size = NSSize(width: size.0, height: size.1)
			view.layoutSubtreeIfNeeded()
			view.page.scroll(by: 500)
			_ = try picture(view, "10-page-size")
		}
		// What was at the top is still there in another width.
		view.page.scroll(toHeading: 10)
		let item = view.page.box(at: 9)?.box.item
		view.zoom = 1.5
		view.frame.size.width = 700
		view.layoutSubtreeIfNeeded()
		#expect(view.page.box(at: 9)?.box.item == item)
	}
}

@MainActor
private func span(_ item: Int, _ offset: Int) -> Range<PageController.Place> {
	PageController.Place(item: item, offset: offset)..<PageController.Place(item: item, offset: offset + 1)
}
