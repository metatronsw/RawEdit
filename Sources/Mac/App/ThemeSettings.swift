import AppKit
import RawEditCore
import RawEditEditor
import RawEditSession
import RawEditViews

/// Settings > Theme: the colours of the text, for light and dark windows.
@MainActor
final class ThemeSettings: NSObject, SettingsPage {
	let title = "Theme", symbol = "paintpalette"
	let view = NSView()
	private weak var app: AppDelegate?

	let look = NSSegmentedControl(labels: ["Light", "Dark"], trackingMode: .selectOne, target: nil, action: nil)
	let themes = NSPopUpButton()
	let fonts = NSPopUpButton()
	let fontSize = NumberField(8...40, label: "Size of the font")
	private(set) var wells: [EditorPalette.Part: NSColorWell] = [:]
	private(set) var families: [EditorPalette.Part: NSPopUpButton] = [:]
	private(set) var faces: [EditorPalette.Part: NSPopUpButton] = [:]
	/// A piece of code in these colours.
	private let sample: EditorPanel

	private static let code = """
		import Foundation

		/// What a file is made of.
		struct Document {
			let name = "notes.txt"
			var size = 10_240

			func describe() -> String {
				// A comment.
				return "\\(name): \\(size)"
			}
		}
		"""

	init(app: AppDelegate) {
		self.app = app
		let document = Document(bytes: Array(ThemeSettings.code.utf8))
		let editor = Editor(document: document)
		editor.chooseLanguage(forPath: "sample.swift")
		editor.showEndMarks = false
		// What has a colour here is seen in it.
		editor.foldingStyle = .ribbon
		editor.marksCursorLine = true
		editor.marksWords = true
		let text = ThemeSettings.code
		if let word = text.range(of: "name") { try? editor.goTo(offset: text.utf8.distance(from: text.startIndex, to: word.lowerBound)) }
		_ = try? editor.markWord()
		let session = Session(document: document, editor: editor)
		session.isReadOnly = true
		sample = EditorPanel(session: session, fontSize: 12)
		sample.showsScroller = false
		super.init()

		look.target = self
		look.action = #selector(lookChosen(_:))
		look.selectedSegment = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? 1 : 0
		themes.target = self
		themes.action = #selector(themeChosen(_:))
		let top = SettingsWindow.row([
			NSTextField(labelWithString: "For windows that are:"), look, NSTextField(labelWithString: "   Theme:"), themes,
		])
		top.alignment = .centerY

		fonts.target = self
		fonts.action = #selector(fontChosen(_:))
		fontSize.onChange = { [weak app] in app?.setFontSize(CGFloat($0)) }
		let fontRow = SettingsWindow.row([NSTextField(labelWithString: "Font:"), fonts, fontSize.view, NSTextField(labelWithString: "pt")])
		fontRow.alignment = .centerY

		func cell(_ part: EditorPalette.Part) -> [NSView] {
			let well = NSColorWell()
			well.target = self
			well.action = #selector(colourChosen(_:))
			well.setAccessibilityLabel(part.title)
			well.widthAnchor.constraint(equalToConstant: 40).isActive = true
			well.heightAnchor.constraint(equalToConstant: 20).isActive = true
			wells[part] = well
			return [well, NSTextField(labelWithString: part.title)]
		}
		func grid(_ rows: [[NSView]]) -> NSGridView {
			let grid = NSGridView(views: rows)
			grid.rowSpacing = 8
			grid.columnSpacing = 8
			grid.rowAlignment = .none
			for index in 0..<rows.count {
				grid.row(at: index).yPlacement = .center
				grid.row(at: index).height = 20
			}
			grid.setContentHuggingPriority(.required, for: .vertical)
			return grid
		}
		// Code can have letters of its own beside its colour.
		func letters(_ part: EditorPalette.Part) -> [NSView] {
			let family = NSPopUpButton(), face = NSPopUpButton()
			for (popup, width, label) in [(family, 150.0, "Font"), (face, 120.0, "Style")] {
				popup.controlSize = .small
				popup.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
				popup.target = self
				popup.setAccessibilityLabel("\(label) of \(part.title)")
				popup.widthAnchor.constraint(equalToConstant: width).isActive = true
			}
			family.action = #selector(familyChosen(_:))
			face.action = #selector(faceChosen(_:))
			family.addItem(withTitle: "Same Font")
			family.menu?.addItem(.separator())
			family.addItems(withTitles: [LetterFont.systemFamily] + AppDelegate.fixedFamilies)
			families[part] = family
			faces[part] = face
			return [family, face]
		}
		let parts = EditorPalette.Part.allCases
		let general = grid(parts.filter { $0.token == nil }.map { cell($0) })
		let code = grid(parts.filter { $0.token != nil }.map { cell($0) + letters($0) })
		let middle = NSStackView(views: [general, code])
		middle.spacing = 28
		middle.alignment = .top

		let box = NSBox()
		box.boxType = .custom
		box.borderColor = .separatorColor
		box.contentViewMargins = .zero
		box.contentView = sample
		box.widthAnchor.constraint(equalToConstant: 640).isActive = true
		box.heightAnchor.constraint(equalToConstant: 210).isActive = true
		let stack = SettingsWindow.column([
			fontRow, top, middle, box,
			SettingsWindow.note("The theme “RawEdit” has the system's own colours. The terminal version keeps the colours of the terminal.", width: 600),
		])
		stack.spacing = 16
		SettingsWindow.fill(view, with: stack)
	}

	private var isDark: Bool { look.selectedSegment == 1 }
	private var colours: [String: String] { app?.settings.colours(isDark: isDark) ?? [:] }

	func update() {
		let isDark = isDark, colours = colours
		let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
		var palette = EditorPalette.system(isDark: isDark)
		appearance?.performAsCurrentDrawingAppearance { palette = EditorPalette.system(isDark: isDark).themed(colours) }
		for (part, well) in wells { well.color = NSColor(cgColor: palette[part: part]) ?? .black }
		sample.appearance = appearance
		sample.palette = { EditorPalette.system(isDark: $0).themed(colours) }
		if let app { showFont(app) }
		sample.refresh()

		themes.removeAllItems()
		themes.addItems(withTitles: EditorTheme.all.map(\.name))
		if let index = EditorTheme.all.firstIndex(where: { (isDark ? $0.dark : $0.light) == colours }) {
			themes.selectItem(at: index)
		} else {
			themes.addItem(withTitle: "Your Own")
			themes.selectItem(at: EditorTheme.all.count)
		}
	}

	private func showFont(_ app: AppDelegate) {
		sample.fontName = app.fontName
		sample.fontSize = app.fontSize
		showLetters(app)
		fontSize.value = Int(app.fontSize.rounded())
		let menu = NSMenu()
		func add(_ title: String, _ name: String?) {
			let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
			item.representedObject = name
			menu.addItem(item)
		}
		add("System", nil)
		menu.addItem(.separator())
		// A single face, chosen in the system's panel, or a family that does not say it is of fixed width.
		if let name = app.fontName, !AppDelegate.fixedFamilies.contains(name) { add(app.fontTitle, name) }
		for family in AppDelegate.fixedFamilies { add(family, family) }
		menu.addItem(.separator())
		menu.addItem(NSMenuItem(title: "Other…", action: nil, keyEquivalent: ""))
		fonts.menu = menu
		fonts.select(menu.items.first { $0.representedObject as? String == app.fontName && !$0.isSeparatorItem })
	}

	private func showLetters(_ app: AppDelegate) {
		let fonts = app.tokenFonts
		sample.tokenFonts = fonts
		for (part, popup) in families {
			guard let token = part.token, let face = faces[part] else { continue }
			let chosen = fonts[token] ?? LetterFont()
			if let family = chosen.family {
				if popup.item(withTitle: family) == nil { popup.addItem(withTitle: family) }
				popup.selectItem(withTitle: family)
			} else {
				popup.selectItem(at: 0)
			}
			face.removeAllItems()
			face.addItems(withTitles: LetterFont.faces(ofFamily: chosen.family ?? app.fontFamily))
			let name = chosen.face ?? "Regular"
			if face.item(withTitle: name) == nil { face.insertItem(withTitle: name, at: 0) }
			face.selectItem(withTitle: name)
		}
	}

	private func letters(_ part: EditorPalette.Part) -> LetterFont {
		let family = families[part]?.indexOfSelectedItem == 0 ? nil : families[part]?.titleOfSelectedItem
		let face = faces[part]?.titleOfSelectedItem
		return LetterFont(family: family, face: face == "Regular" ? nil : face)
	}

	@objc func familyChosen(_ sender: NSPopUpButton) {
		guard let app, let part = families.first(where: { $0.value === sender })?.key else { return }
		var chosen = letters(part)
		// The style stays, if the other family has it.
		if let face = chosen.face, !LetterFont.faces(ofFamily: chosen.family ?? app.fontFamily).contains(face) { chosen.face = nil }
		app.setFont(chosen, for: part)
	}

	@objc func faceChosen(_ sender: NSPopUpButton) {
		guard let app, let part = faces.first(where: { $0.value === sender })?.key else { return }
		app.setFont(letters(part), for: part)
	}

	@objc func fontChosen(_ sender: Any?) {
		guard let app, let item = fonts.selectedItem else { return }
		if item === fonts.lastItem {
			showFont(app)
			app.showFonts(sender)
		} else {
			app.setFont(item.representedObject as? String)
		}
	}

	@objc func lookChosen(_ sender: Any?) { update() }

	/// For light and dark windows at once: they belong together.
	@objc func themeChosen(_ sender: Any?) {
		guard EditorTheme.all.indices.contains(themes.indexOfSelectedItem) else { return }
		let theme = EditorTheme.all[themes.indexOfSelectedItem]
		app?.setColours(light: theme.light, dark: theme.dark)
	}

	@objc func colourChosen(_ sender: NSColorWell) {
		guard let app, let part = wells.first(where: { $0.value === sender })?.key else { return }
		var changed = colours
		changed[part.rawValue] = EditorPalette.text(of: sender.color.cgColor)
		app.setColours(light: isDark ? app.settings.colours(isDark: false) : changed, dark: isDark ? changed : app.settings.colours(isDark: true))
	}
}
