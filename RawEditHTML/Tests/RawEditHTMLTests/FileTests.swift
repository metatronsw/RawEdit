import Foundation
import Testing
@testable import RawEditHTML

/// A folder of its own with these files in it; `body` gets the folder.
@MainActor
func withSite(_ files: [String: String], _ body: @MainActor (URL) async throws -> Void) async throws {
	let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("rawedit-html-\(UUID().uuidString)")
	defer { try? FileManager.default.removeItem(at: folder) }
	for (name, text) in files {
		let file = folder.appendingPathComponent(name)
		try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
		try Data(text.utf8).write(to: file)
	}
	try await body(folder)
}

@MainActor
@Test func theSiteBeginsAtTheOutermostIndex() async throws {
	try await withSite(["site/index.html": "", "site/blog/posts/one.html": "", "site/blog/index.html": "", "alone/page.html": ""]) { folder in
		let site = folder.appendingPathComponent("site").standardizedFileURL
		#expect(HTMLFiles.site(of: site.appendingPathComponent("blog/posts/one.html")).path == site.path)
		#expect(HTMLFiles.site(of: site.appendingPathComponent("index.html")).path == site.path)
		let alone = folder.appendingPathComponent("alone")
		#expect(HTMLFiles.site(of: alone.appendingPathComponent("page.html")).path == alone.standardizedFileURL.path)
	}
}

@MainActor
@Test func nothingOutsideOfTheSiteIsRead() async throws {
	try await withSite([
		"site/pages/a.html": "", "site/style.css": "p {}", "site/.env": "secret", "site/.git/config": "secret", "outside.txt": "secret",
	]) { folder in
		let site = folder.appendingPathComponent("site")
		try FileManager.default.createSymbolicLink(at: site.appendingPathComponent("link.txt"), withDestinationURL: folder.appendingPathComponent("outside.txt"))
		try FileManager.default.createSymbolicLink(at: site.appendingPathComponent("up"), withDestinationURL: folder)
		var files = HTMLFiles(file: site.appendingPathComponent("pages/a.html"), folder: site)
		let style = files.read(site.appendingPathComponent("style.css"))
		#expect(style.map { String(decoding: $0.data, as: UTF8.self) } == "p {}" && style?.type == "text/css")
		for name in ["../outside.txt", "pages/../../outside.txt", "link.txt", "up/outside.txt", ".env", ".git/config", "pages", "none.css", ""] {
			#expect(files.read(site.appendingPathComponent(name)) == nil, "\(name)")
		}
		files.largest = 3
		#expect(files.read(site.appendingPathComponent("style.css")) == nil)
		// A folder that the page is not in does not become the site.
		#expect(HTMLFiles(file: folder.appendingPathComponent("outside.txt"), folder: site).folder?.path == folder.path)
		#expect(HTMLFiles(file: nil).read(folder.appendingPathComponent("outside.txt")) == nil)
	}
}

@Test func marksAreTheBodyAndTheNames() {
	let marks = HTMLMarks(Array("""
		<!DOCTYPE html>
		<html id=top><head>
		<!-- <body id="no"> -->
		<style>
		a::after { content: '<p id="no">' }
		</style>
		</head>
		<BODY class="x">
		<h1 data-id="no" title='<b id="no">' id="one">1</h1>
		<script>const t = '<p id="no">' </script>
		<p
			ID = 'two'>a < b</p>
		<img id=three />
		</body></html>
		""".utf8))
	#expect(marks.start == 8 && marks.end == 14)
	#expect(marks.names.map { "\($0.name) \($0.line)" } == ["top 2", "one 9", "two 11", "three 13"])
	// Whatever is unfinished comes to an end.
	for text in ["", "<", "<!--", "<p", "<p id", "<p id=", "<p id='x", "<script>", "</body", "<body"] { #expect(HTMLMarks(Array(text.utf8)).end > 1) }
}

@Test func linksThatOnlyConnectAreTakenOut() {
	func clean(_ text: String) -> String { String(decoding: HTMLMarks.withoutConnections(Data(text.utf8)), as: UTF8.self) }
	#expect(clean("<!--><LINK href=x REL='PreConnect'>") == "<!--><LINK href=x REL='----------'>")
	#expect(clean("<link rel=dns-prefetch>") == "<link rel=------------>")
	#expect(clean("<link rel='&#112;reconnect'>") == "<link rel='---------------'>")
	for text in ["<link rel=stylesheet href=preconnect.css>", "<p rel=preconnect>preconnect</p>", "<!-- <link rel=preconnect> -->"] { #expect(clean(text) == text) }
}
