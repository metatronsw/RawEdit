import Foundation
import Testing
@testable import RawEditMarkdownEngine

private func examples(_ file: String) throws -> [(markdown: String, html: String, options: String)] {
	let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
	let text = try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
	let fence = String(repeating: "`", count: 32)
	var found: [(String, String, String)] = []
	var parts: [[String]] = [], options = "", isInside = false
	for line in text.components(separatedBy: "\n") {
		if !isInside, line.hasPrefix(fence + " example") {
			isInside = true
			options = String(line.dropFirst(fence.count + 8)).trimmingCharacters(in: .whitespaces)
			parts = [[]]
		} else if isInside, line == fence {
			isInside = false
			let texts = parts.map { $0.map { $0 + "\n" }.joined().replacingOccurrences(of: "→", with: "\t") }
			found.append((texts[0], texts.count > 1 ? texts[1] : "", options))
		} else if isInside, line == "." {
			parts.append([])
		} else if isInside {
			parts[parts.count - 1].append(line)
		}
	}
	return found
}

/// The copied engine gives what the specification says. Left out: examples with raw HTML
/// (it is dropped here on purpose) and those that count on an extension being off.
@Test func followsTheSpecification() throws {
	var checked = 0
	for example in try examples("spec.txt") {
		let html = MarkdownHTML.render(example.markdown, places: false)
		if html.contains("raw HTML omitted") || example.options == "disabled" { continue }
		// Bare addresses are links here, dangerous ones lead nowhere.
		if example.options.isEmpty, html != example.html, html.contains("<a href=\"http") || html.contains("mailto:") || html.contains("href=\"\"") { continue }
		// Code in a language we colour.
		if html.contains("class=\"hl-") { continue }
		#expect(html == example.html, "\(example.markdown)")
		checked += 1
	}
	#expect(checked > 550)
}

@Test func knowsGitHubsAdditions() {
	let html = MarkdownHTML.render("""
		| a | b |
		|---|--:|
		| 1 | ~~2~~ |

		- [x] done
		- [ ] open

		See https://example.com and a note[^1].

		[^1]: The note.
		""", places: false)
	for part in ["<table>", "<td align=\"right\"><del>2</del></td>", "type=\"checkbox\" checked=\"\"", "<a href=\"https://example.com\">", "class=\"footnotes\""] {
		#expect(html.contains(part), "\(part) in \(html)")
	}
}

@Test func nothingThatRunsGetsThrough() {
	let html = MarkdownHTML.render("<script>alert(1)</script>\n\n<b onclick=x>b</b> [l](javascript:alert(1)) ![i](data:text/html,x)\n\n```js\n\"</code><script>\"\n```\n")
	#expect(!html.contains("<script"))
	#expect(!html.contains("onclick"))
	#expect(!html.contains("javascript:"))
	#expect(!html.contains("data:text"))
	// A picture that stands in the text itself stays.
	#expect(MarkdownHTML.render("![i](data:image/png;base64,AAAA)").contains("src=\"data:image/png;base64,AAAA\""))
}

@Test func blocksTellTheirLinesAndCodeIsColoured() {
	let html = MarkdownHTML.render("# Cím\n\nszöveg\n\n```swift\nlet a = \"<ő>\"\n```\n\n```unknown\n<x>\n```\n")
	#expect(html.contains("<h1 data-sourcepos=\"1:1-1:6\">Cím</h1>"))
	#expect(html.contains("<p data-sourcepos=\"3:1-"))
	#expect(html.contains("<pre data-sourcepos=\"5:1-7:3\"><code class=\"language-swift\"><span class=\"hl-k\">let</span>"))
	#expect(html.contains("\"&lt;ő&gt;\"</span>"))
	#expect(html.contains("&lt;x&gt;"))
}

/// What ThinkNodes wants: its page is edited in place, so these must not change by themselves.
private let thinkNodes: MarkdownHTML.Options = {
	var options = MarkdownHTML.Options()
	options.keepsSpaces = true
	options.marksPictures = true
	options.colouredBlockLimit = 100_000
	options.colouredLimit = 1_000_000
	return options
}()

/// Outputs that ThinkNodes gave before it took this engine. Swift's == would take two
/// different spellings of an accented letter for the same, so the bytes are compared.
@Test func givesThinkNodesWhatItHad() throws {
	struct Sample: Decodable { let name, text, plain, placed: String }
	let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
	let samples = try JSONDecoder().decode(
		[Sample].self, from: Data(contentsOf: folder.appendingPathComponent("thinknodes.json")))
	#expect(samples.count > 700)
	for sample in samples {
		let plain = MarkdownHTML.render(sample.text, places: false, options: thinkNodes)
		let placed = MarkdownHTML.render(sample.text, options: thinkNodes)
		#expect(Array(plain.utf8) == Array(sample.plain.utf8), "\(sample.name)")
		#expect(Array(placed.utf8) == Array(sample.placed.utf8), "\(sample.name)")
	}
	// Not in the file: JSONDecoder drops the byte order mark.
	#expect(MarkdownHTML.render("\u{FEFF}# cim", options: thinkNodes) == "<h1 data-sourcepos=\"1:4-1:8\">cim</h1>\n")
}

/// The whole folder of samples, with the big ones: RAWEDIT_MARKDOWN_SAMPLES=folder (in it
/// `in/name`, `vart/name.n` and `vart/name.p`).
@Test(.enabled(if: ProcessInfo.processInfo.environment["RAWEDIT_MARKDOWN_SAMPLES"] != nil))
func givesTheSameForAFolderOfSamples() throws {
	let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["RAWEDIT_MARKDOWN_SAMPLES"]!)
	var different: [String] = []
	let names = try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("in").path).sorted()
	for name in names {
		let text = String(decoding: try Data(contentsOf: folder.appendingPathComponent("in/" + name)), as: UTF8.self)
		for (end, places) in [("n", false), ("p", true)] {
			let wanted = try Data(contentsOf: folder.appendingPathComponent("vart/\(name).\(end)"))
			if Data(MarkdownHTML.render(text, places: places, options: thinkNodes).utf8) != wanted { different.append("\(name).\(end)") }
		}
	}
	print("samples: \(names.count), different: \(different)")
	#expect(Set(different.map { $0.dropLast(2) }).isSubset(of: ["own-langs", "own-pua"]))
}

@Test func marksOnlyWhatIsAsked() {
	let text = "a  b `c  d` ![x  y](p.png)\n\n![x](p.png) [![x](p.png)](l)  \n![x](p.png)\n\n- ![x](p.png)\n\n![x](p.png) z\n\n```\ne  f\n```\n"
	#expect(!MarkdownHTML.render(text).contains("md-"))
	var options = MarkdownHTML.Options()
	options.marksPictures = true
	let pictures = MarkdownHTML.render(text, options: options)
	#expect(pictures.components(separatedBy: "<p class=\"md-images\" data-sourcepos=\"3:1-").count == 2)
	#expect(pictures.components(separatedBy: "md-images").count == 2)
	options.marksPictures = false
	options.keepsSpaces = true
	let spaces = MarkdownHTML.render(text, options: options)
	#expect(spaces.contains("a<span class=\"md-sp\">  </span>b <code>c<span class=\"md-sp\">  </span>d</code>"))
	#expect(spaces.contains("alt=\"x  y\""))
	#expect(spaces.contains("e  f\n"))
	#expect(spaces.components(separatedBy: "md-sp").count == 3)
}

@Test func coloursUpToTheLimits() {
	let block = "```js\nvar a\nvar b\nvar c\n```\n\n"
	func coloured(_ options: MarkdownHTML.Options) -> Int {
		MarkdownHTML.render(block + block, options: options).components(separatedBy: "<span").count - 1
	}
	var options = MarkdownHTML.Options()
	let all = coloured(options)
	#expect(all == 6)
	options.colouredBlockLimit = 7
	#expect(coloured(options) == 4)
	options = MarkdownHTML.Options()
	options.colouredLimit = 20
	#expect(coloured(options) == 3)
	options.colouredLimit = 0
	#expect(coloured(options) == 0)
}

/// Texts made to be slow: twice the length may take about twice the time, not four times.
@Test func slowTextsStayInProportion() {
	// The time of this thread alone: other tests run beside it.
	func now() -> Double {
		var time = timespec()
		clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
		return Double(time.tv_sec) + Double(time.tv_nsec) / 1e9
	}
	func seconds(_ text: String) -> Double {
		let start = now()
		_ = MarkdownHTML.render(text, options: thinkNodes)
		return now() - start
	}
	let shapes: [(String, (Int) -> String)] = [
		("pictures", { String(repeating: "![a](b) ", count: $0) + "x" }),
		("spaces", { String(repeating: "a  ", count: $0) }),
		("code blocks", { String(repeating: "```js\n" + String(repeating: "<a ", count: 50) + "\n```\n", count: $0 / 40) }),
	]
	for (name, make) in shapes {
		let short = seconds(make(20_000)), long = seconds(make(80_000))
		#expect(long < max(0.2, short) * 10, "\(name): \(short) s, \(long) s")
	}
}

@Test func survivesOddInput() {
	#expect(MarkdownHTML.render("") == "")
	_ = MarkdownHTML.render("a\0b\r\nc\rd")
	_ = MarkdownHTML.render(String(repeating: ">", count: 50_000))
	_ = MarkdownHTML.render(String(repeating: "[", count: 50_000))
	_ = MarkdownHTML.render(String(repeating: "*a ", count: 50_000))
	_ = MarkdownHTML.render("| a |\n|---|\n" + String(repeating: "|", count: 50_000))
	// Bytes that are no text come out as text.
	for bytes: [UInt8] in [[], [0xFF], [0x61, 0xC3], [0x60, 0x60, 0x60, 0x6A, 0x73, 0x0A, 0xE2, 0x82]] {
		let html = bytes.withUnsafeBufferPointer { MarkdownHTML.render(utf8: $0) }
		#expect(String(validatingUTF8: html.map { CChar(bitPattern: $0) } + [0]) != nil)
	}
}
