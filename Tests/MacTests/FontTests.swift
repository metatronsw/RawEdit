import AppKit
import RawEditEditor
import RawEditSession
import RawEditViews
import Testing
@testable import RawEditMac

@MainActor
@Test func theFontIsChosenForEveryWindow() throws {
	_ = NSApplication.shared
	let defaults = UserDefaults.standard, before = (defaults.string(forKey: "FontName"), defaults.object(forKey: "FontSize"))
	defer {
		defaults.set(before.0, forKey: "FontName")
		defaults.set(before.1, forKey: "FontSize")
	}
	defaults.removeObject(forKey: "FontName")
	let path = settingsPath()
	let app = AppDelegate(settingsPath: path)
	app.frameName = "RawEditFontTests"
	defer { NSWindow.removeFrame(usingName: app.frameName) }
	_ = app.makeMenus()
	app.newDocument(nil)
	let page = app.settingsWindow.theme
	page.update()
	func item(_ title: String) -> NSMenuItem? { page.fonts.item(withTitle: title) }
	#expect(page.fonts.titleOfSelectedItem == "System" && item("Menlo") != nil)
	// No font whose letters differ in width.
	#expect(item("Helvetica") == nil && item("Apple Color Emoji") == nil)

	page.fonts.select(try #require(item("Menlo")))
	page.fontChosen(page.fonts)
	#expect(page.fonts.titleOfSelectedItem == "Menlo")
	app.newDocument(nil)
	#expect(app.controllers.map(\.panel.fontName) == ["Menlo", "Menlo"])
	// In the next run too.
	#expect(AppDelegate(settingsPath: settingsPath()).fontName == "Menlo")
	app.setFontSize(17)
	#expect(app.controllers.allSatisfy { $0.panel.fontSize == 17 } && page.fontSize.value == 17)

	// Comments with letters of their own, in the same grid.
	let cells = app.controllers[0].panel.renderer.cellSize
	let family = try #require(page.families[.comment]), face = try #require(page.faces[.comment])
	#expect(family.indexOfSelectedItem == 0 && face.titleOfSelectedItem == "Regular")
	face.selectItem(withTitle: "Bold Italic")
	page.faceChosen(face)
	#expect(app.tokenFonts(of: nil) == [.comment: LetterFont(family: nil, face: "Bold Italic")])
	family.selectItem(withTitle: "Courier New")
	page.familyChosen(family)
	#expect(app.tokenFonts(of: nil)[.comment]?.family == "Courier New")
	#expect(app.controllers.allSatisfy { $0.panel.tokenFonts == app.tokenFonts(of: nil) && $0.panel.renderer.cellSize == cells })
	#expect(try Settings(contentsOf: path).fonts()["comment"]?["font"] == "Courier New")
	family.selectItem(at: 0)
	page.familyChosen(family)
	face.selectItem(withTitle: "Regular")
	page.faceChosen(face)
	#expect(app.tokenFonts(of: nil).isEmpty || app.tokenFonts(of: nil)[.comment] == LetterFont())

	page.fonts.select(try #require(item("System")))
	page.fontChosen(page.fonts)
	#expect(app.controllers.allSatisfy { $0.panel.fontName == nil } && AppDelegate(settingsPath: settingsPath()).fontName == nil)
	for controller in app.controllers { controller.window.orderOut(nil) }
}

@MainActor
@Test func onlyFixedWidthFontsFitTheGrid() throws {
	#expect(AppDelegate.isFixedWidth(.monospacedSystemFont(ofSize: 13, weight: .regular)))
	#expect(AppDelegate.isFixedWidth(try #require(NSFont(name: "Menlo-Bold", size: 13))))
	#expect(!AppDelegate.isFixedWidth(.systemFont(ofSize: 13)))
}
