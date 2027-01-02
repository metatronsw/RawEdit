import Foundation
import RawEditCore
import RawEditEditor
import RawEditHighlight

/// What is remembered between runs: one JSON file for every front end, which people may edit too.
///
///     {
///       "editor":    { "tabWidth": 4, "indentWithSpaces": false, "lineNumbers": true, … },
///       "files":     { "memory": "automatic", "memoryLimit": "10M", "autosave": "off", … },
///       "theme":     { "light": { "paper": "#FFFFFF", … }, "dark": { … }, "kinds": { "swift": { "dark": { … } }, … } },
///       "shortcuts": { "deleteLine": ["cmd+shift+backspace"], … }
///     }
///
/// Everything may be missing, and what is not known is kept when the file is written.
public struct Settings {
	private var sections: [String: Any]
	public init() { sections = [:] }

	// MARK: The file

	/// `$RAWEDIT_CONFIG`, or `rawedit/config.json` in `$XDG_CONFIG_HOME` or `~/.config`; the same on every system.
	public static func path(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
		if let path = environment["RAWEDIT_CONFIG"], !path.isEmpty { return (path as NSString).expandingTildeInPath }
		let folder = environment["XDG_CONFIG_HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? NSHomeDirectory() + "/.config"
		return folder + "/rawedit/config.json"
	}

	public struct NotSettings: LocalizedError {
		public var errorDescription: String? { "It is not a JSON object." }
	}

	/// Empty if there is no such file.
	public init(contentsOf path: String) throws {
		self.init()
		guard FileManager.default.fileExists(atPath: path) else { return }
		let data = try Data(contentsOf: URL(fileURLWithPath: path))
		guard let found = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw NotSettings() }
		sections = found
	}

	/// Changes the file as it is now, so that what was written there by someone else in the meantime stays. One that
	/// cannot be read is kept beside it as `….unreadable`. Returns what is in it then.
	@discardableResult
	public static func update(_ path: String, _ change: (inout Settings) -> Void) throws -> Settings {
		let files = FileManager.default
		var settings: Settings
		do {
			settings = try Settings(contentsOf: path)
		} catch {
			settings = Settings()
			try? files.removeItem(atPath: path + ".unreadable")
			try files.copyItem(atPath: path, toPath: path + ".unreadable")
		}
		change(&settings)
		// A link (to where someone keeps such files) stays one.
		let target = URL(fileURLWithPath: path).resolvingSymlinksInPath()
		try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
		try data(settings.sections).write(to: target, options: .atomic)
		return settings
	}

	static func data(_ object: [String: Any]) throws -> Data {
		var data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
		data.append(0x0A)
		return data
	}

	// MARK: Values

	private subscript(section: String, key: String) -> Any? {
		get { (sections[section] as? [String: Any])?[key] }
		set {
			var values = sections[section] as? [String: Any] ?? [:]
			values[key] = newValue
			sections[section] = values.isEmpty ? nil : values
		}
	}
	/// (`true` is no number, and 1 is not `true`.)
	private func bool(_ section: String, _ key: String) -> Bool? {
		guard let number = self[section, key] as? NSNumber, number === kTrue || number === kFalse else { return nil }
		return number.boolValue
	}
	private func int(_ section: String, _ key: String, _ range: ClosedRange<Int>) -> Int? {
		guard bool(section, key) == nil, let value = self[section, key] as? Int, range.contains(value) else { return nil }
		return value
	}

	/// How wide a tab is, and how far a line is indented.
	public var tabWidth: Int? {
		get { int("editor", "tabWidth", 1...16) }
		set { self["editor", "tabWidth"] = newValue }
	}
	public var indentWithSpaces: Bool? {
		get { bool("editor", "indentWithSpaces") }
		set { self["editor", "indentWithSpaces"] = newValue }
	}
	public var lineNumbers: Bool? {
		get { bool("editor", "lineNumbers") }
		set { self["editor", "lineNumbers"] = newValue }
	}
	public var tildes: Bool? {
		get { bool("editor", "tildes") }
		set { self["editor", "tildes"] = newValue }
	}
	public var syntaxColours: Bool? {
		get { bool("editor", "syntaxColours") }
		set { self["editor", "syntaxColours"] = newValue }
	}
	public var wrap: WrapMode? {
		get { (self["editor", "wrap"] as? String).flatMap(WrapMode.init) }
		set { self["editor", "wrap"] = newValue?.rawValue }
	}
	/// What beside the text folds lines: `off`, `triangle` or `ribbon`. (Not in the terminal, as all that follows here.)
	public var folding: FoldingStyle? {
		get {
			// (It was only on or off at first.)
			if let isOn = bool("editor", "folding") { return isOn ? .triangle : .off }
			return (self["editor", "folding"] as? String).flatMap(FoldingStyle.init)
		}
		set { self["editor", "folding"] = newValue?.rawValue }
	}
	/// The line of the cursor has a colour of its own.
	public var cursorLine: Bool? {
		get { bool("editor", "cursorLine") }
		set { self["editor", "cursorLine"] = newValue }
	}
	/// Words in view that are the same as the one at the cursor are lit up, after so many milliseconds.
	public var sameWords: Bool? {
		get { bool("editor", "sameWords") }
		set { self["editor", "sameWords"] = newValue }
	}
	public var sameWordsDelay: Int? {
		get { int("editor", "sameWordsDelay", 0...10_000) }
		set { self["editor", "sameWordsDelay"] = newValue }
	}
	/// Return indents the new line like the one before it. (Not in the terminal.)
	public var keepIndentation: Bool? {
		get { bool("editor", "keepIndentation") }
		set { self["editor", "keepIndentation"] = newValue }
	}
	/// Where the content of a file goes that is dropped on a window. (Not in the terminal.)
	public var droppedFiles: DropPlace? {
		get { (self["editor", "droppedFiles"] as? String).flatMap(DropPlace.init) }
		set { self["editor", "droppedFiles"] = newValue?.rawValue }
	}
	/// An opening bracket brings its closing one along.
	public var closingBrackets: Bool? {
		get { bool("editor", "closingBrackets") }
		set { self["editor", "closingBrackets"] = newValue }
	}
	/// How many of the lines that the top of the view is part of stay there. (Not in the terminal.)
	public var enclosingLines: Int? {
		get { int("editor", "enclosingLines", 0...20) }
		set { self["editor", "enclosingLines"] = newValue }
	}

	public var memory: Document.Options.Memory? {
		get { (self["files", "memory"] as? String).flatMap { name in Settings.memoryNames.first { $0.0 == name }?.1 } }
		set { self["files", "memory"] = newValue.flatMap { kind in Settings.memoryNames.first { $0.1 == kind }?.0 } }
	}
	private static let memoryNames: [(String, Document.Options.Memory)] = [("automatic", .automatic), ("always", .always), ("never", .never)]
	/// In bytes; written as `64M` where it is even.
	public var memoryLimit: Int? {
		get {
			let value = self["files", "memoryLimit"]
			guard let size = (value as? String).flatMap(LaunchOptions.byteSize) ?? value as? Int, size > 0 else { return nil }
			return size
		}
		set { self["files", "memoryLimit"] = newValue.map(LaunchOptions.sizeText) }
	}
	public var autosave: Session.Autosave? {
		get {
			guard let when = (self["files", "autosave"] as? String).flatMap(Session.Autosave.When.init) else { return nil }
			return Session.Autosave(when, seconds: int("files", "autosaveSeconds", 1...86400) ?? Session.Autosave.usualSeconds)
		}
		set {
			self["files", "autosave"] = newValue?.when.rawValue
			self["files", "autosaveSeconds"] = newValue?.seconds
		}
	}
	public var safeSave: Bool? {
		get { bool("files", "safeSave") }
		set { self["files", "safeSave"] = newValue }
	}
	public var journal: Bool? {
		get { bool("files", "journal") }
		set { self["files", "journal"] = newValue }
	}

	/// Only what differs from what the keys are at first.
	public var shortcuts: Shortcuts {
		get { (try? Shortcuts(json: sections["shortcuts"] as? [String: Any] ?? [:])) ?? Shortcuts() }
		set { sections["shortcuts"] = newValue.keys.isEmpty ? nil : newValue.json }
	}

	/// Colours by name, as `#RRGGBB`; only what differs from the usual ones. Those of a kind of file take the place of
	/// the common ones as a whole (an empty list is the usual colours); without any it has the common ones.
	public func colours(isDark: Bool, of kind: FileKind? = nil) -> [String: String] {
		let name = isDark ? "dark" : "light"
		let theme = kind.flatMap { self[$0, name] } ?? self["theme", name]
		return (theme as? [String: Any] ?? [:]).compactMapValues { $0 as? String }
	}
	public mutating func setColours(_ colours: [String: String], isDark: Bool, of kind: FileKind? = nil) {
		let name = isDark ? "dark" : "light"
		if let kind { self[kind, name] = colours } else { self["theme", name] = colours.isEmpty ? nil : colours }
	}

	/// Other letters for some kinds of text: by the same names, the `font` (a family) and the `style` (`Bold Italic`).
	public func fonts(of kind: FileKind? = nil) -> [String: [String: String]] {
		(kind.flatMap { self[$0, "fonts"] } ?? self["theme", "fonts"]) as? [String: [String: String]] ?? [:]
	}
	public mutating func setFonts(_ fonts: [String: [String: String]], of kind: FileKind? = nil) {
		if let kind { self[kind, "fonts"] = fonts } else { self["theme", "fonts"] = fonts.isEmpty ? nil : fonts }
	}

	/// The font of the text in files of this kind; nil for the common one, and empty for the system's.
	public func fontName(of kind: FileKind) -> String? { self[kind, "font"] as? String }
	public mutating func setFontName(_ name: String?, of kind: FileKind) { self[kind, "font"] = name }

	public func hasTheme(_ kind: FileKind) -> Bool { !((kinds[kind.rawValue] as? [String: Any]) ?? [:]).isEmpty }
	/// Back to the common colours and letters.
	public mutating func removeTheme(of kind: FileKind) { kinds[kind.rawValue] = nil }

	private var kinds: [String: Any] {
		get { self["theme", "kinds"] as? [String: Any] ?? [:] }
		set { self["theme", "kinds"] = newValue.isEmpty ? nil : newValue }
	}
	private subscript(kind: FileKind, key: String) -> Any? {
		get { (kinds[kind.rawValue] as? [String: Any])?[key] }
		set {
			var values = kinds[kind.rawValue] as? [String: Any] ?? [:]
			values[key] = newValue
			kinds[kind.rawValue] = values.isEmpty ? nil : values
		}
	}
}

/// The kinds of files that can have colours and letters of their own.
public enum FileKind: String, CaseIterable, Sendable {
	case text, swift, javaScript, html, css, xml, json, markdown, shell, conf

	/// Of a file in this language; without one it is plain text.
	public init(_ language: CodeLanguageKind?) {
		switch language {
		case nil: self = .text
		case .swift: self = .swift
		case .javaScript, .jsx: self = .javaScript
		case .html: self = .html
		case .css: self = .css
		case .xml: self = .xml
		case .json: self = .json
		case .markdown: self = .markdown
		case .shell: self = .shell
		case .conf: self = .conf
		}
	}
}

private let kTrue = NSNumber(value: true), kFalse = NSNumber(value: false)

extension LaunchOptions {
	/// As remembered; what the command line says comes on top of it.
	public init(_ settings: Settings) {
		self.init()
		if let value = settings.tabWidth { tabWidth = value }
		if let value = settings.indentWithSpaces { indentsWithSpaces = value }
		if let value = settings.lineNumbers { lineNumbers = value }
		if let value = settings.tildes { tildes = value }
		if let value = settings.syntaxColours { syntaxColors = value }
		if let value = settings.wrap { wrap = value }
		if let value = settings.memory { memory = value }
		if let value = settings.memoryLimit { memoryLimit = value }
		if let value = settings.autosave { autosave = value }
		if let value = settings.safeSave { saveMode = value ? .safeRewrite : .inPlace }
		if let value = settings.journal { journal = value }
	}
}
