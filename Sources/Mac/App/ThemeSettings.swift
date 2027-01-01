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
	private(set) var wells: [EditorPalette.Part: NSColorWell] = [:]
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
		let parts = EditorPalette.Part.allCases, half = 9
		var rows: [[NSView]] = []
		for index in 0..<half {
			rows.append(cell(parts[index]) + (index + half < parts.count ? cell(parts[index + half]) : [NSView(), NSView()]))
		}
		let grid = NSGridView(views: rows)
		grid.rowSpacing = 8
		grid.columnSpacing = 8
		grid.column(at: 2).leadingPadding = 16
		grid.rowAlignment = .none
		for index in 0..<rows.count { grid.row(at: index).yPlacement = .center }

		let box = NSBox()
		box.boxType = .custom
		box.borderColor = .separatorColor
		box.contentViewMargins = .zero
		box.contentView = sample
		box.widthAnchor.constraint(equalToConstant: 300).isActive = true
		box.heightAnchor.constraint(equalToConstant: 244).isActive = true
		let middle = NSStackView(views: [grid, box])
		middle.spacing = 20
		middle.alignment = .top
		let stack = SettingsWindow.column([
			top, middle,
			SettingsWindow.note("The theme “RawEdit” has the system's own colours. The terminal version keeps the colours of the terminal.", width: 600),
		])
		stack.spacing = 16
		SettingsWindow.fill(view, with: stack, width: 680)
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
