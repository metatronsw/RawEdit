import AppKit
import RawEditEditor
import RawEditSession
import RawEditViews

/// A command in a menu item's `representedObject`.
final class ListedItem: NSObject {
	let command: Command
	init(_ command: Command) { self.command = command }
}

/// Everything that can have a key: what is in the menus, and what only keys do. Knows what the keys are at first, puts
/// the chosen ones into the menus, and tells what the others mean.
@MainActor
final class ShortcutTable {
	struct Action {
		let id: String
		let title: String
		/// The menu it is in.
		let group: String
		let defaults: [KeyChord]
		let command: Command?
		let item: NSMenuItem?
	}

	let actions: [Action]
	let defaults: Shortcuts
	/// What holds now.
	private(set) var keys: Shortcuts
	private var byChord: [KeyChord: String] = [:]
	private var byID: [String: Action] = [:]
	/// Keys that mean something at first: whoever takes them away wants them to do nothing.
	private let known: Set<KeyChord>

	/// Keys besides the ones in the menus.
	private static let more = ["app.rawEditKeys": [KeyChord("f1")!]]

	/// From menus that are just made.
	init(_ bar: NSMenu) {
		var actions: [Action] = []
		func chords(_ id: String, _ item: NSMenuItem?) -> [KeyChord] {
			var found: [KeyChord] = []
			if let item, !item.keyEquivalent.isEmpty, let chord = KeyChord(menuKey: item.keyEquivalent, modifiers: item.keyEquivalentModifierMask) {
				found.append(chord)
			}
			for chord in (Shortcuts.mac.keys[id] ?? []) + (Shortcuts.terminal.keys[id] ?? []) + (ShortcutTable.more[id] ?? [])
			where !found.contains(chord) { found.append(chord) }
			return found
		}
		let listed = Command.list
		func walk(_ menu: NSMenu, _ group: String, _ prefix: String) {
			for item in menu.items {
				if let inner = item.submenu {
					walk(inner, prefix.isEmpty ? group : group + " > " + inner.title, prefix + inner.title + " ")
				} else if item.action != nil {
					let match = listed.first { $0.group != .keys && $0.title.english == item.title }
					let words = (prefix + item.title).filter { $0.isLetter || $0.isNumber || $0 == " " || $0 == "%" }
					let id = match?.id ?? "app." + LetterCase.camel.applied(to: words)
					let title = prefix.isEmpty || match != nil ? item.title : prefix.trimmingCharacters(in: .whitespaces) + ": " + item.title
					actions.append(Action(id: id, title: title, group: group, defaults: chords(id, item), command: match?.command, item: item))
				}
			}
		}
		for top in bar.items { if let menu = top.submenu { walk(menu, menu.title, "") } }
		for one in listed where !actions.contains(where: { $0.id == one.id }) {
			actions.append(Action(id: one.id, title: one.title.english, group: "Keys Only", defaults: chords(one.id, nil), command: one.command, item: nil))
		}
		self.actions = actions
		defaults = Shortcuts(Dictionary(actions.map { ($0.id, $0.defaults) }) { first, _ in first })
		keys = defaults
		known = Set(actions.flatMap(\.defaults))
		byID = Dictionary(actions.map { ($0.id, $0) }) { first, _ in first }
		byChord = defaults.byChord
	}

	/// `own`: what the user chose; of anything else the keys are the first ones.
	func apply(_ own: Shortcuts) {
		keys = defaults.replaced(by: Shortcuts(own.keys.filter { byID[$0.key] != nil }))
		// A key that the user gave to something belongs there, even if it also is someone's from the start.
		byChord = keys.byChord.merging(own.byChord.filter { byID[$0.value] != nil }) { $1 }
		for action in actions {
			guard let item = action.item else { continue }
			let chords = (keys.keys[action.id] ?? []).filter { byChord[$0] == action.id }
			// The menu bar answers to keys everywhere, in text fields too: of the first ones only those with ⌘ are for it.
			let isOwn = own.keys[action.id] != nil
			let shown = chords.first { $0.modifiers.contains(.command) } ?? (isOwn ? chords.first { !$0.isReserved } : nil)
			let (key, modifiers) = shown?.menuKey ?? ("", [])
			item.keyEquivalent = key
			item.keyEquivalentModifierMask = modifiers
		}
	}

	/// What a key does in the editor. Nil: it is none of these. `.some(nil)`: nothing, and the key's first meaning is gone.
	func meaning(of chord: KeyChord) -> Action?? {
		if let id = byChord[chord], let action = byID[id] { return action }
		return known.contains(chord) ? .some(nil) : nil
	}

	/// What to write down of a whole table.
	func own(_ table: Shortcuts, keeping old: Shortcuts) -> Shortcuts {
		// (What another front end, or a later version, has keys for.)
		let others = old.keys.filter { byID[$0.key] == nil }
		return Shortcuts(table.keys.filter { byID[$0.key] != nil && defaults.keys[$0.key] != $0.value }.merging(others) { first, _ in first })
	}

	func title(of id: String) -> String { byID[id]?.title ?? id }
}
