import Foundation
import Testing
@testable import RawEditCore
@testable import RawEditText
import RawEditEditor
import RawEditHighlight
@testable import RawEditSession

/// A session as another program would make one: from bytes, without `LaunchOptions`.
final class Host {
	let session: Session
	private let woke = DispatchSemaphore(value: 0)
	var changes = 0

	init(_ document: Document, rows: Int = 10) {
		session = Session(document: document, editor: Editor(document: document, columns: 60, rows: rows))
		let woke = self.woke
		session.wake = { woke.signal() }
		session.contentChanged = { [unowned self] in changes += 1 }
		session.start()
	}

	convenience init(_ text: String, rows: Int = 10) { self.init(Document(bytes: Array(text.utf8)), rows: rows) }

	var editor: Editor { session.editor }
	var text: String { String(decoding: try! session.content().bytes, as: UTF8.self) }

	func wait(until done: () -> Bool) {
		let deadline = Date().addingTimeInterval(20)
		while !done(), Date() < deadline {
			_ = woke.wait(timeout: .now() + 0.05)
			session.drain()
		}
	}

	func find(_ text: String, backward: Bool = false, wraps: Bool = true) -> Session.FindResult? {
		var result: Session.FindResult?
		session.find(text, backward: backward, wraps: wraps) { result = $0 }
		wait { result != nil }
		return result
	}

	func replaceAll(_ text: String, with new: String) -> Session.ReplaceResult? {
		var result: Session.ReplaceResult?
		session.replaceAll(text, with: new) { result = $0 }
		wait { result != nil }
		return result
	}
}

@Test func theProgramAroundTheEditorKeepsTheContent() throws {
	let host = Host("one\ntwo\n")
	let session = host.session
	#expect(!session.document.isModified && !session.document.isJournaling)
	session.perform(.insert(text: "zero\n"))
	#expect(session.document.isModified && host.changes == 1)

	// Stored, and nothing changed meanwhile: unmodified, and undo is still there.
	var stored = try session.content()
	#expect(String(decoding: stored.bytes, as: UTF8.self) == "zero\none\ntwo\n")
	#expect(try session.markSaved(version: stored.version))
	#expect(!session.document.isModified && session.document.canUndo && host.changes == 1)

	// Typing goes on after storing: undo comes back to exactly what was stored.
	session.perform(.insert(text: "a"))
	stored = try session.content()
	#expect(try session.markSaved(version: stored.version))
	session.perform(.insert(text: "b"))
	session.perform(.insert(text: "c"))
	#expect(host.text == "zero\nabcone\ntwo\n")
	session.perform(.undo)
	#expect(host.text == "zero\naone\ntwo\n" && !session.document.isModified)
	session.perform(.redo)
	#expect(session.document.isModified)

	// Edited while it was being stored: it stays modified.
	stored = try session.content()
	session.perform(.insert(text: "!"))
	#expect(try !session.markSaved(version: stored.version))
	#expect(session.document.isModified)
	// Moving about, and commands that do nothing, are no changes.
	let before = host.changes
	session.perform(.move(.documentStart))
	session.perform(.selectAll)
	session.perform(.toggleHex)
	session.perform(.toggleHex)
	#expect(host.changes == before)

	// A document with a file is saved, not declared to be.
	let dir = TempDir()
	let file = try LaunchOptions().makeSession(path: dir.file("a", "x"))
	#expect(throws: RawEditError.self) { try file.markSaved(version: file.document.contentVersion) }
}

@Test func storingJoinsThePiecesOfALongSession() throws {
	let host = Host(String(repeating: "0123456789\n", count: 2000))
	let document = host.session.document
	var model = Array(host.text.utf8)
	for index in 0..<1500 {
		let offset = (index * 7919) % model.count
		document.replace(offset..<offset, with: [0x2E])
		model.insert(0x2E, at: offset)
	}
	#expect(document.pieceCount > Document.piecesBeforeJoining)
	#expect(try document.markSaved(contentVersion: document.contentVersion))
	#expect(document.pieceCount == 1 && !document.isModified)
	#expect(Array(host.text.utf8) == model)
	#expect(try document.lineSummary().isComplete && document.lineSummary().lineCount == 2001)
	for _ in 0..<1500 { document.undo() }
	#expect(host.text == String(repeating: "0123456789\n", count: 2000))
}

@Test func newContentLeavesTheCursorAndTheViewWithTheirText() throws {
	let lines = (1...300).map { "line \($0) árvíztűrő\n" }
	let host = Host(lines.joined())
	let session = host.session
	#expect(try session.goTo(line: 150, column: 3) == .done)
	#expect(try session.scrollTo(line: 145) == .done)
	#expect(host.editor.topLine == 145)
	func here() throws -> (line: Int?, column: Int?, top: Int?) {
		let status = try host.editor.status()
		return (status.line, status.column, host.editor.topLine)
	}

	// Two lines more above the view.
	var new = lines
	new.insert(contentsOf: ["new\n", "newer\n"], at: 20)
	#expect(try session.replaceContent(with: Array(new.joined().utf8)))
	#expect(host.text == new.joined() && host.changes == 1)
	#expect(try here() == (152, 3, 147))
	// The same again changes nothing and is no undo step.
	#expect(try !session.replaceContent(with: Array(new.joined().utf8)))
	#expect(host.changes == 1)
	// A change below leaves everything where it is.
	new[250] = "changed\n"
	#expect(try session.replaceContent(with: Array(new.joined().utf8)))
	#expect(try here() == (152, 3, 147))
	// One step each; what is drawn is what a fresh editor draws.
	let fresh = Editor(document: Document(bytes: Array(new.joined().utf8)), columns: 60, rows: 10)
	_ = try fresh.scroll(toLine: 147)
	#expect(try (0..<10).map { try host.editor.render().text(row: $0) } == (0..<10).map { try fresh.render().text(row: $0) })
	session.perform(.undo)
	session.perform(.undo)
	#expect(host.text == lines.joined() && !session.document.isModified)

	// The cursor's own text goes: it stays at the place where that was.
	#expect(try session.replaceContent(with: Array("short é".utf8)))
	#expect(host.editor.cursor <= session.document.count && host.editor.topLine == 1)
	#expect(try session.replaceContent(with: []))
	#expect(host.editor.cursor == 0 && host.text.isEmpty)
}

@Test func newContentFuzz() throws {
	var seed: UInt64 = 99
	func random(_ n: Int) -> Int {
		seed = seed &* 6364136223846793005 &+ 1442695040888963407
		return Int((seed >> 33) % UInt64(max(n, 1)))
	}
	let alphabet = ["a", "b", "é", "ő", "日", "🙂", "\n", " ", "\t"]
	func text() -> String { (0..<random(200)).map { _ in alphabet[random(alphabet.count)] }.joined() }
	let host = Host("")
	host.editor.fixedLanguage = .json
	var states = [""]
	for round in 0..<300 {
		var new = Array(states.last!)
		if random(4) == 0 {
			new = Array(text())
		} else {
			let from = random(new.count + 1), to = from + random(new.count - from + 1)
			new.replaceSubrange(from..<to, with: Array(text().prefix(random(30))))
		}
		let wanted = String(new)
		try host.editor.goTo(offset: random(host.session.document.count + 1))
		let changed = try host.session.replaceContent(with: Array(wanted.utf8))
		#expect(changed == (Array(wanted.utf8) != Array(states.last!.utf8)), "round \(round)")
		if changed { states.append(wanted) }
		#expect(host.text == wanted, "round \(round)")
		let cursor = host.editor.cursor
		#expect(cursor <= wanted.utf8.count)
		let fresh = Editor(document: Document(bytes: Array(wanted.utf8)), columns: 60, rows: 10)
		fresh.fixedLanguage = .json
		_ = try host.editor.scroll(toLine: 1)
		_ = try host.editor.status()
		_ = try fresh.status()
		#expect(try host.editor.render().cells.map(\.scalar) == fresh.render().cells.map(\.scalar), "round \(round)")
	}
	while host.session.document.canUndo {
		host.session.perform(.undo)
		states.removeLast()
		#expect(Array(host.text.utf8) == Array(states.last!.utf8))
	}
	#expect(states.count == 1)
}

@Test func theLanguageGivenFromOutsideStays() throws {
	let host = Host("{\"a\": 1}")
	host.editor.fixedLanguage = CodeHighlight.language(forPath: "x.json")
	#expect(host.editor.language == .json)
	host.session.perform(.toggleSyntaxColours)
	#expect(host.editor.language == nil)
	host.session.perform(.toggleSyntaxColours)
	#expect(host.editor.language == .json)
	host.editor.usesSyntaxColours = false
	host.editor.fixedLanguage = .css
	#expect(host.editor.language == nil)
	host.editor.usesSyntaxColours = true
	host.editor.chooseLanguage(forPath: "other.xml")
	#expect(host.editor.language == .css)
}

@Test func aReadOnlyDocumentIsNotEdited() throws {
	let host = Host("alpha beta\n")
	let session = host.session
	session.perform(.insert(text: "x"))
	session.isReadOnly = true
	let text = host.text
	let refused: [Command] = [
		.insert(text: "y"), .paste(bytes: [65]), .pasteRaw(bytes: [65]), .newline, .tab, .deleteBackward, .deleteForward,
		.undo, .cut, .pasteClipboard, .replace, .toggleOverwrite,
	]
	for command in refused {
		session.perform(command)
		#expect(host.text == text && session.messageTexts.first?.code == .editReadOnly, "\(command)")
		guard case .none = session.interaction else {
			Issue.record("\(command) asked a question")
			return
		}
	}
	session.perform(.selectAll)
	session.perform(.copy)
	#expect(host.editor.clipboard == Array(text.utf8))
	#expect(host.find("beta") == .found(7..<11))
	#expect(try !session.replaceFound(with: "x"))
	#expect(host.replaceAll("beta", with: "x") == .refused)
	#expect(host.text == text && session.statusInfo().isReadOnly)
	// New content from the program still comes through.
	#expect(try session.replaceContent(with: [65]))
	#expect(host.text == "A")
}

@Test func searchingWithoutQuestions() throws {
	let host = Host("one two one two one\n")
	let session = host.session
	#expect(host.find("two") == .found(4..<7))
	#expect(host.editor.match == 4..<7 && session.message.isEmpty)
	#expect(host.find("two") == .found(12..<15))
	#expect(host.find("two") == .found(4..<7), "wraps around")
	#expect(host.find("two", wraps: false) == .found(12..<15))
	#expect(host.find("two", wraps: false) == .notFound)
	#expect(host.find("one", backward: true) == .found(8..<11))
	#expect(host.find("nothing") == .notFound && host.find("") == .notFound)
	guard case .none = session.interaction else {
		Issue.record("a question was asked")
		return
	}

	#expect(host.find("one") == .found(16..<19), "goes on after the hit that is selected")
	#expect(try session.replaceFound(with: "1"))
	#expect(host.text == "one two one two 1\n" && host.changes == 1)
	#expect(try !session.replaceFound(with: "1"), "the hit is gone")
	#expect(host.replaceAll("two", with: "") == .replaced(count: 2))
	#expect(host.text == "one  one  1\n" && host.changes == 2)
	session.perform(.undo)
	#expect(host.text == "one two one two 1\n")
	#expect(host.replaceAll("x", with: "y") == .notFound)

	// A search that is overtaken: by another one, and by an edit.
	var first: Session.FindResult?, second: Session.FindResult?
	session.find("one") { first = $0 }
	session.find("two") { second = $0 }
	#expect(first == .cancelled)
	host.wait { second != nil }
	#expect(second == .found(4..<7))
	var overtaken: Session.FindResult?
	session.find("one") { overtaken = $0 }
	session.perform(.insert(text: "z"))
	host.wait { overtaken != nil }
	#expect(overtaken == .cancelled)
}

@Test func goingToLines() throws {
	let host = Host((1...100).map { "line \($0)\n" }.joined())
	let session = host.session
	#expect(try session.goTo(line: 40) == .done)
	let cursor = host.editor.cursor
	#expect(try session.scrollTo(line: 90) == .done)
	#expect(host.editor.topLine == 90 && host.editor.cursor == cursor)
	#expect(try session.goTo(line: 5, column: 6) == .done)
	#expect(try host.editor.status().column == 6)
	#expect(try session.goTo(line: 5, column: 600) == .done)
	#expect(try host.editor.status().line == 5)
	#expect(try session.goTo(line: 500) == .noSuchLine(count: 101))
	#expect(try session.scrollTo(line: 0) == .noSuchLine(count: 101))

	// A file whose line index has not begun.
	let dir = TempDir()
	let document = try Document(path: dir.file("a", "a\nb\nc\n"), options: .init(memory: .never))
	let session2 = Session(document: document, editor: Editor(document: document))
	#expect(try session2.goTo(line: 3) == .notIndexedYet)
}

@Test func unsavedEditsOfHostedContentSurviveACrash() throws {
	let dir = TempDir()
	let journal = dir.path("journals/note.journal")
	let base = "first\nsecond\n"
	func open(_ text: String, name: String = "note") -> Host {
		Host(Document(bytes: Array(text.utf8), journalPath: journal, name: name))
	}
	func exists() -> Bool { FileManager.default.fileExists(atPath: journal) }

	do {
		let host = open(base)
		#expect(!exists())
		host.session.perform(.insert(text: "zero\n"))
		#expect(exists())
		// Stored: the journal goes, and the next one is relative to what was stored.
		#expect(try host.session.markSaved(version: host.session.content().version))
		#expect(!exists())
		host.session.perform(.insert(text: "more "))
		host.session.perform(.undo)
		host.session.perform(.undo)
		host.session.perform(.redo)
		host.session.perform(.redo)
		#expect(host.text == "zero\nmore first\nsecond\n")
		crash(host, journal)
	}
	// The same content again: the edits are offered and come back.
	let again = open("zero\nfirst\nsecond\n")
	guard case .choice(let choice) = again.session.interaction else {
		Issue.record("nothing was asked")
		return
	}
	#expect(choice.coded.code == .askRestoreManyFrom && choice.options.map(\.text.code).first == .answerRestore)
	#expect(again.text == "zero\nfirst\nsecond\n")
	again.session.answer(choice: "r")
	#expect(again.text == "zero\nmore first\nsecond\n" && again.changes == 1 && again.session.document.isModified)
	crash(again, journal)

	// Other content, or content of another name: not applied, and kept until decided.
	for (text, name) in [("something else\n", "note"), ("zero\nfirst\nsecond\n", "other")] {
		let other = open(text, name: name)
		guard case .unusable = other.session.document.foundJournal else {
			Issue.record("\(name): \(String(describing: other.session.document.foundJournal))")
			continue
		}
		other.session.answer(choice: "c")
		#expect(other.session.isFinished && exists() && other.text == text)
		crash(other, journal)
	}
	let last = open("something else\n")
	last.session.answer(choice: "d")
	#expect(!exists())
	last.session.perform(.insert(text: "x"))
	#expect(exists())
	last.session.document.closeJournal()
	#expect(!exists())
}

/// Leaves the journal as a crash would: a copy of it survives the orderly end.
private func crash(_ host: Host, _ journal: String) {
	let bytes = FileManager.default.contents(atPath: journal)
	host.session.document.setJournaling(false)
	host.session.document.discardFoundJournal()
	try? FileManager.default.removeItem(atPath: journal)
	if let bytes { FileManager.default.createFile(atPath: journal, contents: bytes) }
}

@Test func theLanguageFileHasTheTextsOfTheProgram() throws {
	let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
		.deletingLastPathComponent().appendingPathComponent("Texts/en.json")
	let json = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))
	let own = Dictionary(uniqueKeysWithValues: TextCode.allCases.map { ($0.rawValue, $0.english) })
	#expect(json == own, "RawEditKit/Texts/en.json must be the same as TextCode.english")
	#expect(try TextTable(json: Data(contentsOf: url)).problems().isEmpty)
}

@Test func messagesComeInAnotherLanguage() throws {
	let table = try TextTable(json: Data("""
		{"message.notFound": "Nincs találat", "message.noSuchLine": "Nincs {line}. sor ({count} van)",
		"ask.goToLine": "Sor: ", "message.error": "Hiba: {error}", "error.locked": "zárolt: {path}", "x.y": "?"}
		""".utf8))
	#expect(table.problems().contains("x.y: unknown code") && table.problems().contains("message.copied: missing"))
	#expect(!table.problems().contains { $0.hasPrefix("message.noSuchLine") })
	let host = Host("a\nb\n")
	host.session.texts = table
	host.session.perform(.goToLine)
	guard case .prompt(let prompt) = host.session.interaction else {
		Issue.record("nothing was asked")
		return
	}
	#expect(prompt.label == "Sor: " && prompt.text.code == .askGoToLine)
	host.session.answer(prompt: "9")
	#expect(host.session.message == "Nincs 9. sor (3 van)")
	#expect(host.session.messageTexts == [CodedText(.noSuchLine, ["line": "9", "count": "3"])])
	// What is missing is English; an error inside a text is translated too.
	host.session.perform(.undo)
	#expect(host.session.message == "Nothing to undo")
	let error = RawEditError.fileLocked(path: "/a{line}b")
	#expect(table.string(CodedText(.error, ["error": .error(error)])) == "Hiba: zárolt: /a{line}b")
	#expect("\(error)" == "the file is locked by another program (or locking is not supported here): /a{line}b")
	host.session.message = "mine"
	#expect(host.session.messageTexts.isEmpty)
}

@Test func storingDoesNotEndASearch() throws {
	// Big enough for `markSaved` to join the pieces, and with a journal, where it always does.
	let dir = TempDir()
	let text = String(repeating: "{\"a\": 1}\n", count: 3000) + "needle\n"
	let many = Host(text)
	for index in 0..<1500 { many.session.document.replace(index * 9..<index * 9 + 1, with: [0x7B]) }
	#expect(many.session.document.pieceCount > Document.piecesBeforeJoining)
	let journaled = Host(Document(bytes: Array(text.utf8), journalPath: dir.path("j"), name: "n"))
	for host in [many, journaled] {
		let session = host.session
		host.editor.fixedLanguage = .json
		session.perform(.insert(text: " "))
		let before = try host.editor.render()
		var found: Session.FindResult?
		session.find("needle") { found = $0 }
		#expect(try session.markSaved(version: session.content().version))
		// What is on screen is the same, colours included.
		#expect(try host.editor.render().cells == before.cells)
		host.wait { found != nil }
		#expect(found == .found(text.utf8.count - 6..<text.utf8.count))
		var replaced: Session.ReplaceResult?
		session.perform(.insert(text: "needle"))
		session.replaceAll("needle", with: "x") { replaced = $0 }
		#expect(try session.markSaved(version: session.content().version))
		host.wait { replaced != nil }
		#expect(replaced == .replaced(count: 1))
		session.document.closeJournal()
	}

	// A save of a file that is read from the disk does end it: the file was rewritten.
	let document = try Document(path: dir.file("f", "one needle\n"), options: .init(memory: .never))
	let host = Host(document)
	host.session.perform(.insert(text: "longer "))
	var found: Session.FindResult?
	host.session.find("needle") { found = $0 }
	host.session.perform(.save)
	host.wait { found != nil }
	#expect(found == .cancelled)
}

@Test func selectingAndDeletingFromOutside() throws {
	let host = Host("one\ntwő\r\nthree\n\nfive")
	let session = host.session
	func selected() throws -> String? { try host.editor.selection.map { String(decoding: try session.document.bytes(in: $0), as: UTF8.self) } }

	#expect(try session.selectLine(2) == .done)
	#expect(try selected() == "twő\r\n")
	session.perform(.selectLine)
	#expect(try selected() == "twő\r\n", "the same again")
	#expect(try session.selectLine(4) == .done)
	#expect(try selected() == "\n")
	#expect(try session.selectLine(5) == .done)
	#expect(try selected() == "five")
	#expect(try session.selectLine(6) == .noSuchLine(count: 5))
	try session.select(1..<5)
	session.perform(.selectLine)
	#expect(try selected() == "one\ntwő\r\n", "every line that is touched")

	// Never half a character, never outside.
	try session.select(4..<7)
	#expect(try selected() == "twő")
	try session.select(7..<9)
	#expect(try selected() == "ő\r")
	try session.select(-5..<1000)
	#expect(host.editor.selection == 0..<session.document.count)
	try session.select(3..<3)
	#expect(host.editor.selection == nil && host.editor.cursor == 3)

	// Nothing selected: nothing is deleted.
	#expect(try !session.deleteSelection())
	session.perform(.deleteSelection)
	#expect(host.changes == 0)
	#expect(try session.selectLine(2) == .done)
	#expect(try session.deleteSelection())
	#expect(host.text == "one\nthree\n\nfive" && host.changes == 1 && host.editor.cursor == 4)
	session.selectAll()
	session.isReadOnly = true
	#expect(try !session.deleteSelection())
	session.perform(.deleteSelection)
	#expect(session.messageTexts.first?.code == .editReadOnly && host.changes == 1)
	session.isReadOnly = false
	session.perform(.deleteSelection)
	#expect(host.text.isEmpty && host.changes == 2)
	session.perform(.undo)
	session.perform(.undo)
	#expect(host.text == "one\ntwő\r\nthree\n\nfive" && !session.document.isModified)

	let empty = Host("")
	#expect(try empty.session.selectLine(1) == .done)
	empty.session.selectAll()
	#expect(try empty.editor.selection == nil && !empty.session.deleteSelection())
}

@Test func twoSessionsKeepTheSameText() throws {
	func make() -> Session {
		let document = Document(bytes: Array("shared text\n".utf8))
		return Session(document: document, editor: Editor(document: document))
	}
	let one = make(), two = make()
	one.collectsChanges = true
	two.collectsChanges = true
	var reports = 0
	two.contentChanged = { reports += 1 }
	one.perform(.insert(text: "My "))
	let batch = try #require(one.takeChanges())
	// Meanwhile here too, at the same place.
	two.perform(.insert(text: "Our "))
	#expect(reports == 1)
	two.isReadOnly = true
	try two.apply(batch.changes)
	#expect(reports == 2)
	#expect(try two.content().bytes == Array("My Our shared text\n".utf8))
	one.acknowledge(upTo: batch.number)
	#expect(one.unacknowledged.isEmpty)
	// What the first one accepted is in the way of what the second one sends.
	let other = try #require(two.takeChanges())
	try one.apply(other.changes)
	#expect(try one.content().bytes == two.content().bytes)
	one.perform(.undo)
	#expect(try one.content().bytes == Array("Our shared text\n".utf8))
}

@Test func problemsAreToldFromNews() throws {
	let document = Document(bytes: Array("abc".utf8)), session = Session(document: document, editor: Editor(document: document))
	session.perform(.undo)
	#expect(!session.message.isEmpty && !session.isProblem)
	session.report(RawEditError.noPath)
	#expect(session.isProblem)
	session.message = "news"
	#expect(!session.isProblem)
	session.report(problem: "own words")
	#expect(session.isProblem && session.message == "own words" && session.messageTexts.isEmpty)
	session.perform(.move(.right))
	#expect(session.message.isEmpty && !session.isProblem)
}
