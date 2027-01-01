import Foundation
import RawEditCore
import RawEditSession
import Testing

@testable import RawEditEditor

private func write(_ text: String, _ path: String, atomically: Bool = false) throws {
	try text.write(toFile: path, atomically: atomically, encoding: .utf8)
}

@Test(arguments: [false, true])
func changesOfAnotherProgramLeaveTheCursorTheViewAndUndo(atomically: Bool) throws {
	let dir = TempDir()
	var lines = (1...300).map { "let value\($0) = \"árvíztűrő\"\n" }
	let path = dir.file("a.swift", lines.joined())
	let host = try Harness(path: path), session = host.session
	_ = try host.editor.render()
	host.type("// mine\n")
	session.perform(.save)
	let saved = host.text
	lines.insert("// mine\n", at: 0)
	#expect(try session.goTo(line: 150, column: 7) == .done)
	// Scrolled away from the cursor.
	#expect(try session.scrollTo(line: 200) == .done)
	let top = try host.editor.render().text(row: 0)

	// Changed above, between and below, all at once.
	lines.insert(contentsOf: ["import A\n", "import B\n"], at: 3)
	lines[180] = "changed\n"
	lines.remove(at: 170)
	lines.append("last\n")
	try write(lines.joined(), path, atomically: atomically)
	#expect(session.tick())
	#expect(host.text == lines.joined() && session.message == "File changed on disk: reloaded")
	#expect(!session.statusInfo().isModified && !session.tick())
	let status = try host.editor.status()
	#expect(status.line == 152 && status.column == 7)
	#expect(try host.editor.render().text(row: 0).hasSuffix(String(top.drop { $0 == " " || $0.isNumber })))
	#expect(host.editor.topLine == 201)

	// Undo goes back over what the other program did, and further.
	session.perform(.undo)
	#expect(host.text == saved && session.statusInfo().isModified)
	session.perform(.undo)
	#expect(!host.text.hasPrefix("// mine"))
	session.perform(.redo)
	session.perform(.redo)
	#expect(host.text == lines.joined() && !session.statusInfo().isModified)
	// It is saved like any other edit.
	session.perform(.undo)
	session.perform(.save)
	#expect(contents(path) == saved && !session.statusInfo().isModified)
	#expect(try FileManager.default.contentsOfDirectory(atPath: (path as NSString).deletingLastPathComponent) == ["a.swift"])
}

@Test func theSameContentIsNoChange() throws {
	let dir = TempDir()
	let path = dir.file("a", "one\ntwo\n")
	let host = try Harness(path: path)
	try write("one\ntwo\n", path, atomically: true)
	#expect(!host.session.tick() && host.session.message.isEmpty && !host.session.document.canUndo)
	// Saved into the file that is there now, not taken for another one.
	host.type("x")
	host.session.perform(.save)
	#expect(contents(path) == "xone\ntwo\n")
}

@Test func anEmptyFileIsLookedAtTwice() throws {
	let dir = TempDir()
	let path = dir.file("a", "one\ntwo\n")
	let host = try Harness(path: path)
	try host.editor.goTo(offset: 5)
	try write("", path)
	#expect(!host.session.tick() && host.text == "one\ntwo\n")
	try write("zero\none\ntwo\n", path)
	#expect(host.session.tick())
	#expect(host.text == "zero\none\ntwo\n" && host.editor.cursor == 10)
	try write("", path)
	#expect(!host.session.tick())
	#expect(host.session.tick() && host.text.isEmpty)
}

@Test func reloadedInsteadOfSavedCanBeUndone() throws {
	let dir = TempDir()
	let path = dir.file("a", "one\n")
	let host = try Harness(path: path)
	host.type("mine ")
	try write("theirs\n", path)
	#expect(host.session.tick())
	host.session.perform(.save)
	host.session.answer(choice: "r")
	#expect(host.text == "theirs\n" && !host.session.statusInfo().isModified)
	host.session.perform(.undo)
	#expect(host.text == "mine one\n")
	// The journal is about the file as it is now.
	host.type("2 ")
	host.session.perform(.save)
	#expect(contents(path) == host.text)
}

@Test func manySmallChangesFuzz() throws {
	var seed: UInt64 = 7
	func random(_ n: Int) -> Int {
		seed = seed &* 6364136223846793005 &+ 1442695040888963407
		return Int((seed >> 33) % UInt64(max(n, 1)))
	}
	let dir = TempDir()
	let words = ["a", "é", "őű", "日本", "🙂", "", "  }", "}", "\t", "end"]
	func line() -> String { words[random(words.count)] + words[random(words.count)] + "\n" }
	var lines = (0..<60).map { _ in line() }
	let path = dir.file("a.json", lines.joined())
	let host = try Harness(path: path), session = host.session
	var states = [lines.joined()]
	for round in 0..<200 {
		for _ in 0...random(6) {
			let at = random(lines.count + 1)
			switch random(3) {
			case 0: lines.insert(line(), at: at)
			case 1: if at < lines.count { lines.remove(at: at) }
			default: if at < lines.count { lines[at] = line() }
			}
		}
		try session.editor.goTo(offset: random(session.document.count + 1))
		try write(lines.joined(), path)
		_ = session.tick()
		if lines.isEmpty { _ = session.tick() }
		if lines.joined() != states.last! { states.append(lines.joined()) }
		#expect(host.text == lines.joined(), "round \(round)")
		#expect(!session.document.isModified)
		let fresh = Editor(document: Document(bytes: Array(host.text.utf8)), columns: 80, rows: 10)
		fresh.fixedLanguage = .json
		_ = try host.editor.scroll(toLine: 1)
		#expect(try host.editor.render().cells.prefix(160).map(\.scalar) == fresh.render().cells.prefix(160).map(\.scalar))
	}
	while session.document.canUndo {
		#expect(host.text == states.removeLast())
		session.perform(.undo)
	}
	#expect(states.count == 1 && host.text == states[0])
}

@Test func differencesAreSmall() {
	func hunks(_ a: String, _ b: String) -> [[Range<Int>]] {
		LineDiff.hunks(from: Array(a.utf8), to: Array(b.utf8)).map { [$0.old, $0.new] }
	}
	#expect(hunks("a\nb\nc\n", "a\nb\nc\n").isEmpty)
	#expect(hunks("a\nb\nc\nd\n", "x\nb\nc\ny\nd\n") == [[0..<2, 0..<2], [6..<6, 6..<8]])
	#expect(hunks("a\nb", "b") == [[0..<2, 0..<0]])
	#expect(hunks("", "b") == [[0..<0, 0..<1]])
}
