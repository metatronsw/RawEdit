import Foundation
import Testing
@testable import RawEditCore
@testable import RawEditText
@testable import RawEditEditor
@testable import RawEditSession

@Test func findingInAnyCase() throws {
	let host = Host("Árvíztűrő TÜKÖRFÚRÓGÉP árvíztűrő ÿ ø\n")
	let session = host.session
	func text(_ result: Session.FindResult?) throws -> String? {
		guard case .found(let range) = result else { return nil }
		return String(decoding: try session.document.bytes(in: range), as: UTF8.self)
	}
	#expect(host.find("tükörfúrógép") == .notFound, "exact unless asked")
	session.ignoresCase = true
	#expect(try text(host.find("tükörfúrógép")) == "TÜKÖRFÚRÓGÉP")
	#expect(try text(host.find("ÁRVÍZTŰRŐ")) == "árvíztűrő")
	#expect(try text(host.find("ÁRVÍZTŰRŐ")) == "Árvíztűrő", "wraps around")
	#expect(try text(host.find("ÁRVÍZTŰRŐ", backward: true)) == "árvíztűrő")
	// ÿ is C3 BF and Ÿ is C5 B8: C3 B8 (ø) is neither.
	#expect(try text(host.find("Ÿ")) == "ÿ")
	#expect(host.find("Ÿ ø ") == .notFound)
	#expect(host.replaceAll("árvíztűrő", with: "x") == .replaced(count: 2))
	#expect(host.text == "x TÜKÖRFÚRÓGÉP x ÿ ø\n")

	// The user's own search, and switching while it goes on.
	session.ignoresCase = false
	session.perform(.move(.documentStart))
	session.perform(.find)
	session.answer(prompt: "tük")
	func settle() { host.wait { if case .busy = session.interaction { return false } else { return true } } }
	settle()
	#expect(session.messageTexts.first?.code == .notFound)
	session.perform(.toggleIgnoreCase)
	#expect(session.ignoresCase && session.messageTexts.first?.code == .ignoreCaseOn)
	session.perform(.findNext)
	settle()
	#expect(host.editor.selection?.lowerBound == 2)

	// A one-byte encoding has other pairs; hex digits have none.
	#expect(host.editor.foldedPattern(from: "12 .") == nil)
	host.editor.encoding = .latin2
	#expect(host.editor.foldedPattern(from: "ő") == FoldedPattern(characters: [([0xF5], [0xD5])]))
	#expect(host.editor.foldedPattern(from: "ÿ") == nil, "not in Latin-2")
	try host.editor.setMode(.hex)
	#expect(host.editor.foldedPattern(from: "ab") == nil)

	guard case .run(let options) = LaunchOptions.parse(["--ignore-case"]) else {
		Issue.record("not understood")
		return
	}
	#expect(try options.makeSession(path: nil).ignoresCase)
}

@Test func findingAndReplacingByRegularExpressions() throws {
	let host = Host("a=1\nbb=22\nccc=x\n")
	let session = host.session
	func settle() { host.wait { if case .busy = session.interaction { return false } else { return true } } }
	#expect(host.find("\\w+=\\d+") == .notFound)
	session.perform(.toggleRegex)
	#expect(session.messageTexts.first?.code == .regexOn)
	#expect(host.find("(\\w+)=(\\d+)") == .found(0..<3))
	#expect(host.find("(\\w+)=(\\d+)") == .found(4..<9), "not the rest of the same one")
	#expect(host.find("(\\w+)=(\\d+)", backward: true) == .found(0..<3))
	#expect(try session.replaceFound(with: "$2=$1"))
	#expect(host.text == "1=a\nbb=22\nccc=x\n")
	#expect(throws: RawEditError.self) { _ = host.find("(\\w+)=(\\d+)"); try session.replaceFound(with: "$3") }
	#expect(host.replaceAll("(\\w+)=(\\d+)", with: "$2=$1") == .replaced(count: 1))
	#expect(host.text == "1=a\n22=bb\nccc=x\n")
	session.perform(.undo)
	#expect(host.text == "1=a\nbb=22\nccc=x\n")
	guard case .failed(let why) = host.find("(") else {
		Issue.record("accepted")
		return
	}
	#expect(why.contains("not closed"))

	// Matches of nothing, one after the other and around the end.
	session.perform(.move(.documentStart))
	var places: [Range<Int>] = []
	for _ in 0..<5 { if case .found(let range) = host.find("$") { places.append(range) } }
	#expect(places == [3..<3, 9..<9, 15..<15, 16..<16, 3..<3])
	#expect(host.find("$", backward: true) == .found(16..<16))
	#expect(host.find("$", backward: true) == .found(15..<15))

	// The user's questions: yes, skip, then all the rest, with groups.
	session.perform(.move(.documentStart))
	session.perform(.replace)
	#expect(session.togglePromptSyntax(typed: "x") && session.searchSyntax == .plain)
	guard case .prompt(let again) = session.interaction else {
		Issue.record("no question")
		return
	}
	#expect(again.suggestion == "x" && again.text.code == .askFind)
	#expect(session.togglePromptSyntax(typed: "x"))
	session.answer(prompt: "^(\\w)")
	#expect(!session.togglePromptSyntax(typed: "x"), "only in the question for what to find")
	session.answer(prompt: "<$1>")
	settle()
	session.answer(choice: "y")
	settle()
	#expect(host.text.hasPrefix("<1>=a\nbb"))
	session.answer(choice: "n")
	settle()
	session.answer(choice: "a")
	settle()
	#expect(host.text == "<1>=a\n<b>b=22\n<c>cc=x\n")

	// The same text read the other way after switching.
	#expect(host.replaceAll("nothing.", with: "") == .notFound)
	session.perform(.toggleRegex)
	session.perform(.findNext)
	settle()
	#expect(session.messageTexts.first?.code == .notFound && session.searchSyntax == .plain)

	// In the hex column an expression is about bytes.
	let bytes = Host("")
	try bytes.session.replaceContent(with: [0, 0xFF, 0xFE, 0x41])
	try bytes.editor.setMode(.hex)
	bytes.session.searchSyntax = .regularExpression
	#expect(bytes.find("[\\x80-\\xFF]+") == .found(1..<3))

	guard case .run(let options) = LaunchOptions.parse(["--regex"]) else {
		Issue.record("not understood")
		return
	}
	#expect(try options.makeSession(path: nil).searchSyntax == .regularExpression)
}

@Test func findingInAnyCaseFuzz() throws {
	var seed: UInt64 = 5
	func random(_ n: Int) -> Int {
		seed = seed &* 6364136223846793005 &+ 1442695040888963407
		return Int((seed >> 33) % UInt64(n))
	}
	let letters = Array("aAbBéÉőŐÿŸøжЖ")
	for round in 0..<400 {
		func text(_ n: Int) -> String { String((0..<n).map { _ in letters[random(letters.count)] }) }
		let content = text(random(80)), wanted = text(1 + random(3))
		let document = Document(bytes: Array(content.utf8))
		document.insert(Array("éA".utf8), at: 0)  // more than one piece
		let editor = Editor(document: document)
		let pattern = try #require(editor.foldedPattern(from: wanted.replacingOccurrences(of: "ø", with: "Ø")))
		let snapshot = document.snapshot()
		// Every place, found the simple way: characters, lowercased.
		let characters = Array("éA" + content), low = wanted.lowercased()
		let length = wanted.count
		var places: [Range<Int>] = []
		var at = 0
		for i in characters.indices {
			if i + length <= characters.count, String(characters[i..<i + length]).lowercased() == low {
				places.append(at..<at + wanted.utf8.count)
			}
			at += String(characters[i]).utf8.count
		}
		var apart: [Range<Int>] = []
		for place in places where place.lowerBound >= apart.last?.upperBound ?? 0 { apart.append(place) }
		let block = 1 + random(12)
		#expect(try snapshot.ranges(of: pattern, blockSize: block) == apart, "round \(round): \(wanted) in \(content)")
		#expect(try snapshot.firstRange(of: pattern, blockSize: block) == places.first, "round \(round)")
		#expect(try snapshot.lastRange(of: pattern, blockSize: block) == places.last, "round \(round)")
	}
}

@Test func indentingLines() throws {
	let host = Host("one\n\ntwo\r\n  three\nfour")
	let session = host.session, editor = host.editor
	func selected() throws -> String? { try editor.selection.map { String(decoding: try session.document.bytes(in: $0), as: UTF8.self) } }

	// The selection ends at the start of "four": that line is not touched, and empty
	// lines get nothing.
	try session.select(1..<18)
	session.perform(.indent)
	#expect(host.text == "\tone\n\n\ttwo\r\n\t  three\nfour" && host.changes == 1)
	#expect(try selected() == "ne\n\n\ttwo\r\n\t  three\n")
	session.perform(.outdent)
	#expect(host.text == "one\n\ntwo\r\n  three\nfour")
	#expect(try selected() == "ne\n\ntwo\r\n  three\n")
	session.perform(.backTab)
	#expect(host.text == "one\n\ntwo\r\nthree\nfour")
	session.perform(.outdent)
	#expect(host.changes == 3, "nothing left to take away")
	for _ in 0..<3 { session.perform(.undo) }
	#expect(host.text == "one\n\ntwo\r\n  three\nfour" && !session.document.isModified)

	// Whole lines stay whole; spaces instead of a tab; the cursor stays at its end.
	editor.indentText = "  "
	#expect(try session.selectLine(1) == .done)
	session.perform(.indent)
	#expect(try selected() == "  one\n")
	session.perform(.indent)
	#expect(try selected() == "    one\n" && editor.cursor == 8)
	session.perform(.outdent)
	#expect(try selected() == "  one\n")
	try session.select(4..<4)
	session.perform(.indent)
	#expect(editor.cursor == 6 && editor.selection == nil)
	try session.select(1..<1)
	session.perform(.outdent)
	#expect(editor.cursor == 0 && host.text.hasPrefix("  one\n"))

	// Refused: read-only, too large, hex view.
	session.isReadOnly = true
	for command in [Command.indent, .outdent, .backTab] {
		session.perform(command)
		#expect(session.messageTexts.first?.code == .editReadOnly)
	}
	session.isReadOnly = false
	let before = host.text
	editor.indentLimit = 5
	session.selectAll()
	session.perform(.indent)
	#expect(session.messageTexts.first?.code == .editTooLargeToIndent && host.text == before)
	session.perform(.toggleHex)
	let pane = editor.hexPane
	session.perform(.indent)
	session.perform(.outdent)
	#expect(host.text == before && editor.hexPane == pane)
	session.perform(.backTab)
	#expect(host.text == before && editor.hexPane != pane)

	let empty = Host("")
	empty.session.perform(.indent)
	#expect(empty.text == "\t")
	empty.session.perform(.outdent)
	#expect(empty.text.isEmpty)
}

@Test func typingAfterUndoneIndentKeepsCharactersWhole() throws {
	for (text, command, place) in [
		("a\nérik", Command.indent, 2), ("érik", .indent, 0), ("\ta\n  érik", .outdent, 5), ("\ta\nérik", .outdent, 3),
	] {
		let host = Host(text)
		host.session.selectAll()
		host.session.perform(command)
		host.session.perform(.undo)
		#expect(host.text == text && host.editor.cursor == place, "\(text.debugDescription)")
		host.session.perform(.insert(text: "X"))
		var expected = Array(text.utf8)
		expected.insert(0x58, at: place)
		#expect(try host.session.document.bytes(in: 0..<host.session.document.count) == expected)
	}
}

@Test func indentingFuzz() throws {
	var seed: UInt64 = 77
	func random(_ n: Int) -> Int {
		seed = seed &* 6364136223846793005 &+ 1442695040888963407
		return Int((seed >> 33) % UInt64(n))
	}
	let alphabet = ["a", "ő", "\n", "\n", "\t", " ", " "]
	for round in 0..<300 {
		let text = (0..<random(60)).map { _ in alphabet[random(alphabet.count)] }.joined()
		let host = Host(text)
		_ = try host.editor.render()
		let count = text.utf8.count
		let a = random(count + 1), b = random(count + 1)
		try host.session.select(min(a, b)..<max(a, b))
		let range = host.editor.selection ?? host.editor.cursor..<host.editor.cursor
		let outwards = random(2) == 0
		// The simple way: line by line.
		var expected: [String] = []
		var start = 0
		let lines = text.components(separatedBy: "\n")
		func touched(_ start: Int, _ end: Int) -> Bool {
			range.isEmpty ? start <= range.lowerBound && range.lowerBound <= end
				: start < range.upperBound && end >= range.lowerBound
		}
		let several = {
			var start = 0, n = 0
			for line in lines { if touched(start, start + line.utf8.count) { n += 1 }; start += line.utf8.count + 1 }
			return n > 1
		}()
		for line in lines {
			let end = start + line.utf8.count
			var new = line
			if touched(start, end) {
				if !outwards {
					if !line.isEmpty || !several { new = "\t" + line }
				} else if line.hasPrefix("\t") {
					new.removeFirst()
				} else {
					new.removeFirst(min(line.prefix { $0 == " " }.count, 4))
				}
			}
			expected.append(new)
			start = end + 1
		}
		host.session.perform(outwards ? .outdent : .indent)
		#expect(host.text == expected.joined(separator: "\n"), "round \(round): \(text.debugDescription) \(range) \(outwards)")
		let fresh = Editor(document: Document(bytes: Array(host.text.utf8)), columns: 60, rows: 10)
		_ = try host.editor.scroll(toLine: 1)
		_ = try host.editor.status()
		_ = try fresh.status()
		#expect(try host.editor.render().cells.map(\.scalar) == fresh.render().cells.map(\.scalar), "round \(round)")
		if host.session.document.canUndo {
			host.session.perform(.undo)
			let bytes = Array(text.utf8), cursor = host.editor.cursor
			#expect(cursor == bytes.count || bytes[cursor] & 0xC0 != 0x80, "round \(round): inside a character")
		}
		#expect(host.text == text)
	}
}

@Test func wordsAndLinesUnderTheMouse() throws {
	let host = Host("„Árvíz” foo_bar1   x+=2\nsecond line\n\nlast")
	let editor = host.editor
	let gutter = editor.gutterWidth
	func pick(_ unit: Editor.SelectionUnit, _ column: Int, _ row: Int, extend: Bool = false) throws -> String {
		host.session.perform(.select(unit, column: gutter + column, row: row, extend: extend))
		let range = editor.selection ?? editor.cursor..<editor.cursor
		return String(decoding: try host.session.document.bytes(in: range), as: UTF8.self)
	}
	#expect(try pick(.word, 3, 0) == "Árvíz", "without the quotes")
	#expect(try pick(.word, 0, 0) == "„")
	#expect(try pick(.word, 10, 0) == "foo_bar1")
	#expect(try pick(.word, 17, 0) == "   ")
	#expect(try pick(.word, 20, 0) == "+")
	#expect(try pick(.word, 50, 0) == "2", "past the end: the last word")
	#expect(try pick(.word, 0, 2) == "")
	#expect(try pick(.word, 50, 3) == "last")

	// Dragging on goes by words, in both directions, and always keeps the first one.
	#expect(try pick(.word, 10, 0) == "foo_bar1")
	#expect(try pick(.word, 2, 1, extend: true) == "foo_bar1   x+=2\nsecond")
	#expect(try pick(.word, 2, 0, extend: true) == "Árvíz” foo_bar1" && editor.cursor < 5)
	#expect(try pick(.word, 11, 0, extend: true) == "foo_bar1")

	#expect(try pick(.line, 3, 1) == "second line\n")
	#expect(try pick(.line, 0, 2, extend: true) == "second line\n\n")
	#expect(try pick(.line, 5, 0, extend: true).hasSuffix("x+=2\nsecond line\n"))
	#expect(try pick(.line, 1, 3) == "last")

	// A word without an end is not read to its end.
	let long = Host(String(repeating: "ő", count: 20000))
	try long.editor.goTo(offset: 20000)
	long.session.perform(.select(.word, column: long.editor.gutterWidth, row: 3))
	let part = try #require(long.editor.selection)
	#expect(part.count <= 8200 && part.lowerBound % 2 == 0 && part.upperBound % 2 == 0)
	host.session.perform(.toggleHex)
	host.session.perform(.select(.word, column: 12, row: 0))
	#expect(editor.selection == nil)
}

@Test func draggingAfterALineThatIsNotIndexed() throws {
	let dir = TempDir()
	let path = dir.file("long", "one two\n" + String(repeating: "x", count: 3 << 20))
	let editor = Editor(document: try Document(path: path, options: .init(memory: .never)), columns: 60, rows: 10)
	let gutter = editor.gutterWidth
	try editor.select(.word, column: gutter, row: 0)
	#expect(editor.selection == 0..<3)
	try editor.select(.line, column: gutter, row: 1)
	#expect(editor.notice?.code == .thisLineNotIndexed && editor.selection == nil)
	try editor.select(.word, column: gutter + 5, row: 0, extend: true)
	#expect(editor.selection == 4..<7, "not from the word picked before")
}

// MARK: The list of commands

@Test func theListOfCommandsHasWhatMenusNeed() throws {
	let ids = Command.list.map(\.id)
	#expect(Set(ids).count == ids.count && ids.count > 40)
	for listed in Command.list {
		#expect(Command(id: listed.id) == listed.command)
		#expect(listed.title.rawValue == "command." + listed.id && !listed.title.english.isEmpty)
	}
	#expect(Command(id: "nonsense") == nil && Command(id: "undo") == .undo && Command(id: "command.undo") == nil)
	// Every choice there is.
	for mode in WrapMode.allCases { #expect(Command.list.contains { $0.command == .setWrap(mode) }) }
	for encoding in TextEncoding.allCases {
		#expect(Command.list.contains { $0.command == .setEncoding(encoding) && $0.title.english == encoding.displayName })
	}
	// Every code of a command is of one in the list.
	#expect(TextCode.allCases.filter { $0.rawValue.hasPrefix("command.") }.count == ids.count)
}

@Test func menusCanAskHowACommandStands() throws {
	let document = Document(bytes: Array("one two\nthree\n".utf8))
	let session = Session(document: document, editor: Editor(document: document))
	session.start()
	func state(_ id: String) -> CommandState { session.state(of: Command(id: id)!) }
	#expect(!state("undo").isAvailable && !state("copy").isAvailable && state("save").isAvailable)
	session.perform(.insert(text: "x"))
	session.perform(.selectAll)
	#expect(state("undo").isAvailable && !state("redo").isAvailable && state("copy").isAvailable)
	// Each of them that switches something switches what it shows.
	for listed in Command.list where !["lock", "journal"].contains(listed.id) {
		guard let before = session.state(of: listed.command).isOn else { continue }
		session.perform(listed.command)
		if case .none = session.interaction {} else { continue }
		let after = session.state(of: listed.command).isOn
		switch listed.group {
		case .wrap, .encoding: #expect(after == true, "\(listed.id)")
		default: #expect(after == !before, "\(listed.id)")
		}
		if listed.command == .toggleHex {
			#expect(!state("goToLine").isAvailable && !state("indent").isAvailable)
			session.perform(.toggleHex)
		}
	}
	session.isReadOnly = true
	#expect(!state("undo").isAvailable && !state("paste").isAvailable && !state("indent").isAvailable)
	#expect(state("find").isAvailable && state("copy").isAvailable)
}

@Test func anEditorAloneCarriesOutWhatIsItsOwn() throws {
	let editor = Editor(document: TextBuffer(bytes: Array("one two\nthree\n".utf8)))
	func text() throws -> String { String(decoding: try editor.document.bytes(in: 0..<editor.document.count), as: UTF8.self) }
	#expect(try editor.perform(.selectLine) && editor.perform(.cut))
	#expect(try text() == "three\n" && editor.clipboard == Array("one two\n".utf8))
	#expect(try editor.perform(.move(.documentEnd)) && editor.perform(.pasteClipboard) && text() == "three\none two\n")
	#expect(try editor.perform(.undo) && editor.perform(.undo) && text() == "one two\nthree\n")
	#expect(try editor.perform(.undo) && editor.notice?.code == .nothingToUndo)
	// Not its own: nothing happens.
	for command in [Command.save, .find, .goTo, .toggleLock, .quit] { #expect(try !editor.perform(command)) }
}
