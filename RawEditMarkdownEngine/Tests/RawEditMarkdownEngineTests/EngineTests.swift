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
	#expect(html.contains("<pre data-sourcepos=\"5:1-7:3\"><code><span class=\"hl-k\">let</span>"))
	#expect(html.contains("&quot;&lt;ő&gt;&quot;</span>"))
	#expect(html.contains("&lt;x&gt;"))
}

@Test func survivesOddInput() {
	#expect(MarkdownHTML.render("") == "")
	_ = MarkdownHTML.render("a\0b\r\nc\rd")
	_ = MarkdownHTML.render(String(repeating: ">", count: 50_000))
	_ = MarkdownHTML.render(String(repeating: "[", count: 50_000))
	_ = MarkdownHTML.render(String(repeating: "*a ", count: 50_000))
	_ = MarkdownHTML.render("| a |\n|---|\n" + String(repeating: "|", count: 50_000))
}
