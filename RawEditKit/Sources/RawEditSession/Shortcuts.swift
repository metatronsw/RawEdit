import Foundation
import RawEditEditor

/// A key with what is held down: `cmd+shift+d`, `ctrl+left`, `f3`.
///
/// The key is what it types (`{`, not Shift and `[`; a letter small, with Shift named), or one of `names`.
public struct KeyChord: Hashable, Sendable, CustomStringConvertible {
	public struct Modifiers: OptionSet, Hashable, Sendable {
		public let rawValue: UInt8
		public init(rawValue: UInt8) { self.rawValue = rawValue }
		public static let control = Modifiers(rawValue: 1)
		public static let option = Modifiers(rawValue: 2)
		public static let shift = Modifiers(rawValue: 4)
		public static let command = Modifiers(rawValue: 8)
	}

	public let key: String
	public let modifiers: Modifiers

	/// Keys that type nothing, or nothing that could be written down.
	public static let names: Set<String> = Set([
		"up", "down", "left", "right", "home", "end", "pageup", "pagedown", "tab", "return", "escape", "space", "backspace", "delete",
		"insert", "plus",
	] + (1...24).map { "f\($0)" })

	/// Nil for what is no single key.
	public init?(key: String, _ modifiers: Modifiers = []) {
		var key = key == " " ? "space" : key == "+" ? "plus" : key, modifiers = modifiers
		if !KeyChord.names.contains(key) {
			guard key.count == 1, let first = key.unicodeScalars.first, first.value > 0x20, first.value != 0x7F else { return nil }
			let small = key.lowercased()
			if small != key {
				modifiers.insert(.shift)
				key = small
			} else if small == key.uppercased() {
				// Shift is part of what the key types.
				modifiers.remove(.shift)
			}
		} else if key == "plus" {
			modifiers.remove(.shift)
		}
		self.key = key
		self.modifiers = modifiers
	}

	private static let words: [(Modifiers, String, [String], String)] = [
		(.control, "ctrl", ["ctrl", "control"], "⌃"), (.option, "alt", ["alt", "opt", "option"], "⌥"),
		(.shift, "shift", ["shift"], "⇧"), (.command, "cmd", ["cmd", "command"], "⌘"),
	]

	/// As it is written in the settings.
	public init?(_ text: String) {
		var parts = text.lowercased().split(separator: "+", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
		guard let key = parts.popLast() else { return nil }
		var modifiers: Modifiers = []
		for part in parts {
			guard let word = KeyChord.words.first(where: { $0.2.contains(part) }) else { return nil }
			modifiers.insert(word.0)
		}
		self.init(key: key, modifiers)
	}

	public var description: String {
		(KeyChord.words.filter { modifiers.contains($0.0) }.map(\.1) + [key]).joined(separator: "+")
	}

	private static let signs = [
		"up": "↑", "down": "↓", "left": "←", "right": "→", "home": "Home", "end": "End", "pageup": "Page Up", "pagedown": "Page Down",
		"tab": "⇥", "return": "↩", "escape": "Esc", "space": "Space", "backspace": "⌫", "delete": "⌦", "insert": "Insert", "plus": "+",
	]
	/// As a Mac shows it.
	public var symbols: String {
		KeyChord.words.filter { modifiers.contains($0.0) }.map(\.3).joined() + (KeyChord.signs[key] ?? key.uppercased())
	}

	/// Typing, and moving by single steps, have to stay possible: these cannot be given to anything else.
	public var isReserved: Bool {
		guard modifiers.subtracting(.shift).isEmpty else { return false }
		if key.first == "f", KeyChord.names.contains(key) { return false }
		return !["home", "end", "pageup", "pagedown", "insert"].contains(key)
	}
}

/// Which keys do what, by the ids of `Command.list` (a program can add ids of its own).
public struct Shortcuts: Equatable, Sendable {
	public var keys: [String: [KeyChord]]
	public init(_ keys: [String: [KeyChord]] = [:]) { self.keys = keys }

	/// Keys that more than one thing has, with the ids.
	public var conflicts: [KeyChord: [String]] {
		var owners: [KeyChord: [String]] = [:]
		for (id, chords) in keys { for chord in Set(chords) { owners[chord, default: []].append(id) } }
		return owners.filter { $0.value.count > 1 }.mapValues { $0.sorted() }
	}

	/// With the ones of `other` in place of these, where it has any (even none for an id).
	public func replaced(by other: Shortcuts) -> Shortcuts { Shortcuts(keys.merging(other.keys) { $1 }) }

	/// Only what is different from `other`: what is worth writing down.
	public func differing(from other: Shortcuts) -> Shortcuts { Shortcuts(keys.filter { other.keys[$0.key] != $0.value }) }

	/// The id that a key belongs to.
	public var byChord: [KeyChord: String] {
		var result: [KeyChord: String] = [:]
		for id in keys.keys.sorted() { for chord in keys[id] ?? [] where result[chord] == nil { result[chord] = id } }
		return result
	}

	// MARK: JSON

	/// `{"deleteLine": ["cmd+shift+backspace"], …}`; a single key may stand without the brackets.
	public var json: [String: [String]] { keys.mapValues { $0.map(\.description) } }

	public struct Unreadable: Error, Equatable, CustomStringConvertible {
		public let id: String
		public let text: String
		public var description: String { "\(id): “\(text)” is not a key" }
	}

	/// With `strict`, something that is no key is an error; otherwise it is left out.
	public init(json: [String: Any], strict: Bool = false) throws {
		keys = [:]
		for (id, value) in json {
			guard let texts = value as? [String] ?? (value as? String).map({ $0.isEmpty ? [] : [$0] }) else {
				if strict { throw Unreadable(id: id, text: "\(value)") }
				continue
			}
			var chords: [KeyChord] = []
			for text in texts {
				if let chord = KeyChord(text) {
					if !chords.contains(chord) { chords.append(chord) }
				} else if strict {
					throw Unreadable(id: id, text: text)
				}
			}
			// Nothing but mistakes is not the same as no key.
			if texts.isEmpty || !chords.isEmpty { keys[id] = chords }
		}
	}

	/// A file of its own, to take along: `{"shortcuts": {…}}`, as in the settings.
	public func exported() throws -> Data { try Settings.data(["shortcuts": json]) }

	public init(exported data: Data) throws {
		let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
		guard let table = object?["shortcuts"] as? [String: Any] else { throw Unreadable(id: "shortcuts", text: "") }
		try self.init(json: table, strict: true)
	}

	// MARK: What they are at first

	private static func table(_ rows: [(String, String)]) -> Shortcuts {
		var keys: [String: [KeyChord]] = [:]
		for (id, text) in rows { keys[id] = text.split(separator: " ").compactMap { KeyChord(String($0)) } }
		return Shortcuts(keys)
	}

	/// The keys of the terminal version, which work in the others too. (What they do with Shift or in single steps is
	/// not here: that is part of moving.)
	public static let terminal = table([
		("save", "ctrl+s"), ("close", "ctrl+q"), ("undo", "ctrl+z"), ("redo", "ctrl+y"), ("find", "ctrl+f"), ("replace", "ctrl+r"),
		("findNext", "ctrl+n f3"), ("findPrevious", "ctrl+p shift+f3"), ("goTo", "ctrl+g"), ("goToByte", "ctrl+b"), ("hex", "ctrl+h f4"),
		("invisibles", "ctrl+k"), ("lineNumbers", "ctrl+t"), ("nextWrap", "ctrl+w"), ("nextEncoding", "ctrl+e"), ("overwrite", "ctrl+o insert"),
		("selectAll", "ctrl+a"), ("copy", "ctrl+c"), ("cut", "ctrl+x"), ("paste", "ctrl+v"), ("selecting", "ctrl+space"),
		("back1", "ctrl+up"), ("forward1", "ctrl+down"), ("back10", "ctrl+pageup alt+pageup"), ("forward10", "ctrl+pagedown alt+pagedown"),
		("scrollUp", "alt+up"), ("scrollDown", "alt+down"), ("wordLeft", "ctrl+left alt+left"), ("wordRight", "ctrl+right alt+right"),
		("lineStart", "home"), ("lineEnd", "end"), ("pageUp", "pageup"), ("pageDown", "pagedown"),
		("documentStart", "ctrl+home"), ("documentEnd", "ctrl+end"),
		("selectWordLeft", "ctrl+shift+left alt+shift+left"), ("selectWordRight", "ctrl+shift+right alt+shift+right"),
		("selectLineStart", "shift+home"), ("selectLineEnd", "shift+end"),
		("selectPageUp", "shift+pageup alt+shift+pageup"), ("selectPageDown", "shift+pagedown alt+shift+pagedown"),
		("selectDocumentStart", "ctrl+shift+home"), ("selectDocumentEnd", "ctrl+shift+end"),
	])

	/// What a Mac has besides, where no menu shows it.
	public static let mac = table([
		("lineStart", "cmd+left"), ("lineEnd", "cmd+right"), ("documentStart", "cmd+up cmd+home"), ("documentEnd", "cmd+down cmd+end"),
		("selectLineStart", "cmd+shift+left"), ("selectLineEnd", "cmd+shift+right"),
		("selectDocumentStart", "cmd+shift+up cmd+shift+home"), ("selectDocumentEnd", "cmd+shift+down cmd+shift+end"),
		("deleteWordLeft", "alt+backspace"), ("deleteWordRight", "alt+delete"), ("deleteToLineStart", "cmd+backspace"),
		("deleteToLineEnd", "cmd+delete"),
	])
}
