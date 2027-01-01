import Foundation
import RawEditCore
import RawEditEditor
import Testing

@testable import RawEditSession

@Test func keysAreWrittenAndRead() {
	#expect(KeyChord("cmd+shift+d")?.description == "shift+cmd+d" && KeyChord("Ctrl+Alt+Left")?.symbols == "⌃⌥←")
	#expect(KeyChord(key: "D", .command) == KeyChord("shift+cmd+d") && KeyChord(key: "{", [.command, .shift]) == KeyChord("cmd+{"))
	#expect(KeyChord(key: "+", .command)?.description == "cmd+plus" && KeyChord(key: " ", .control)?.description == "ctrl+space")
	#expect(KeyChord("hyper+x") == nil && KeyChord("cmd+") == nil && KeyChord("cmd+xy") == nil && KeyChord("") == nil)
	#expect(KeyChord("é") != nil && KeyChord(key: "É", .command)?.description == "shift+cmd+é")
	#expect(KeyChord("a")!.isReserved && KeyChord("shift+left")!.isReserved && KeyChord("f")!.isReserved)
	#expect(!KeyChord("f3")!.isReserved && !KeyChord("home")!.isReserved && !KeyChord("ctrl+a")!.isReserved)
}

@Test func keysOfTwoThingsAreAConflict() throws {
	let known = Set(Command.list.map(\.id))
	for table in [Shortcuts.terminal, Shortcuts.mac] {
		#expect(table.conflicts.isEmpty)
		for (id, chords) in table.keys { #expect(known.contains(id) && !chords.isEmpty, "\(id)") }
	}
	var keys = Shortcuts.terminal
	keys.keys["deleteLine"] = [KeyChord("ctrl+s")!]
	#expect(keys.conflicts == [KeyChord("ctrl+s")!: ["deleteLine", "save"]])
	#expect(keys.differing(from: .terminal).keys.keys.sorted() == ["deleteLine"])

	let copy = try Shortcuts(exported: keys.exported())
	#expect(copy == keys)
	#expect(throws: (any Error).self) { try Shortcuts(exported: Data(#"{"shortcuts": {"save": ["cmd+nonsense"]}}"#.utf8)) }
	#expect(throws: (any Error).self) { try Shortcuts(exported: Data("[]".utf8)) }
	let lenient = try Shortcuts(json: ["save": ["cmd+nonsense", "f5"], "find": "f6", "undo": [String](), "redo": ["?!"]])
	#expect(lenient.keys == ["save": [KeyChord("f5")!], "find": [KeyChord("f6")!], "undo": []])
}

@Test func settingsAreOneFileForEveryFrontEnd() throws {
	#expect(Settings.path(environment: ["XDG_CONFIG_HOME": "/x"]) == "/x/rawedit/config.json")
	#expect(Settings.path(environment: [:]).hasSuffix("/.config/rawedit/config.json"))
	#expect(Settings.path(environment: ["RAWEDIT_CONFIG": "/y.json"]) == "/y.json")

	let dir = TempDir()
	let path = dir.path("sub/config.json")
	#expect(try Settings(contentsOf: path).tabWidth == nil)
	try Settings.update(path) {
		$0.tabWidth = 8
		$0.memoryLimit = 64 << 20
		$0.memory = .automatic
		$0.autosave = .init(.pause, seconds: 5)
		$0.shortcuts = Shortcuts(["save": [KeyChord("f2")!]])
		$0.setColours(["paper": "#102030"], isDark: true)
	}
	// Something that someone else wrote there stays.
	var text = try String(contentsOfFile: path, encoding: .utf8)
	#expect(text.contains("\"64M\""))
	text = text.replacingOccurrences(of: "{\n  \"editor\" : {", with: "{\n  \"own\" : 1,\n  \"editor\" : {\n    \"mine\" : \"x\",")
	try text.write(toFile: path, atomically: true, encoding: .utf8)
	try Settings.update(path) { $0.lineNumbers = false }
	text = try String(contentsOfFile: path, encoding: .utf8)
	#expect(text.contains("\"own\" : 1") && text.contains("\"mine\" : \"x\""))
	let settings = try Settings(contentsOf: path)
	#expect(settings.tabWidth == 8 && settings.lineNumbers == false && settings.autosave == .init(.pause, seconds: 5))
	#expect(settings.colours(isDark: true) == ["paper": "#102030"] && settings.colours(isDark: false).isEmpty)
	#expect(settings.shortcuts.keys["save"] == [KeyChord("f2")!])

	// The command line counts more.
	guard case .run(let options) = LaunchOptions.parse(["--memory"], settings: settings) else { return #expect(Bool(false)) }
	#expect(options.memory == .always && options.memoryLimit == 64 << 20 && options.tabWidth == 8 && !options.lineNumbers)
	let harness = try Harness(options, path: nil)
	#expect(harness.editor.tabWidth == 8 && harness.session.autosave.when == .pause)

	// Values that make no sense are as if they were missing; a file that cannot be read is not lost.
	try #"{"editor": {"tabWidth": true, "lineNumbers": 1, "wrap": "x"}, "files": {"memoryLimit": "-1"}}"#.write(toFile: path, atomically: true, encoding: .utf8)
	let odd = try Settings(contentsOf: path)
	#expect(odd.tabWidth == nil && odd.lineNumbers == nil && odd.wrap == nil && odd.memoryLimit == nil)
	try "{ broken".write(toFile: path, atomically: true, encoding: .utf8)
	#expect(throws: (any Error).self) { try Settings(contentsOf: path) }
	try Settings.update(path) { $0.tabWidth = 2 }
	#expect(try Settings(contentsOf: path).tabWidth == 2)
	#expect(try String(contentsOfFile: path + ".unreadable", encoding: .utf8) == "{ broken")
}

@Test func aDocumentIsSavedByItself() throws {
	let dir = TempDir()
	let path = dir.file("a.txt", "one\n")
	func disk() throws -> String { try String(contentsOfFile: path, encoding: .utf8) }
	let harness = try Harness(path: path)
	let session = harness.session
	harness.type("x")
	#expect(try !session.tick() && disk() == "one\n")
	session.autosave = .init(.pause, seconds: 1)
	_ = session.tick()
	#expect(try disk() == "one\n", "not at once")
	Thread.sleep(forTimeInterval: 1.05)
	#expect(try session.tick() && disk() == "xone\n" && !session.document.isModified)
	// It can still be undone.
	session.perform(.undo)
	#expect(harness.text == "one\n")

	// An open question, or a change by another program, comes first.
	session.autosave = .init(.interval, seconds: 1)
	session.perform(.find)
	Thread.sleep(forTimeInterval: 1.05)
	_ = session.tick()
	#expect(try disk() == "xone\n")
	session.answer(prompt: nil)
	try "other, longer\n".write(toFile: path, atomically: true, encoding: .utf8)
	_ = session.tick()
	_ = session.tick()
	#expect(try disk() == "other, longer\n")
}

@Test func splittingAsksForTheSeparator() throws {
	let harness = try Harness(path: nil)
	harness.type("a;b;c")
	harness.session.perform(.splitLines)
	#expect(harness.promptLabel != nil)
	harness.session.answer(prompt: ";")
	#expect(harness.text == "a\nb\nc")
	harness.session.perform(.copyLines)
	#expect(harness.copied == Array("c\n".utf8))
	harness.session.perform(.selectAll)
	harness.session.perform(.insert(text: "item10\nitem9\nÁron\nAlma\nbéla\n"))
	harness.session.perform(.selectAll)
	harness.session.perform(.sortLines(descending: false))
	#expect(harness.text == "Alma\nÁron\nbéla\nitem9\nitem10\n")
}

@Test(arguments: [0, 1, 2, 511, 513, 5000])
func linesAreSortedAsTheSystemSortsNames(count: Int) {
	var random = SystemRandomNumberGenerator()
	let words = ["alma", "Alma", "ábel", "körte", "file 9", "file 10", "File 9", "zokni", "", "örs", "ÓRA", "a\u{301}bel"]
	let lines = (0..<count).map { _ in words.randomElement(using: &random)! + (Bool.random(using: &random) ? "" : " \(Int.random(in: 0...30, using: &random))") }
	for descending in [false, true] {
		let wanted = lines.indices.sorted { a, b in
			let order = lines[a].localizedStandardCompare(lines[b])
			return order == .orderedSame ? a < b : (order == .orderedAscending) != descending
		}
		#expect(LineSorting.order(lines, descending: descending) == wanted)
	}
}

/// Only with RAWEDIT_MEASURE=12 (megabytes), in a release build.
@Test(.enabled(if: ProcessInfo.processInfo.environment["RAWEDIT_MEASURE"] != nil))
func measureSorting() {
	let size = (Int(ProcessInfo.processInfo.environment["RAWEDIT_MEASURE"] ?? "") ?? 12) << 20
	var random = SystemRandomNumberGenerator()
	let lines = (0..<(size / 24)).map { _ in "Item \(UInt32.random(in: 0..<(.max), using: &random)) árvíz" }
	let start = DispatchTime.now().uptimeNanoseconds
	_ = LineSorting.order(lines, descending: false)
	print("sort \(lines.count) lines: \((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000) ms")
}
