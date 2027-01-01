import AppKit
import Testing
@testable import RawEditMac

@MainActor
@Test func theFontIsChosenForEveryWindow() throws {
	_ = NSApplication.shared
	let defaults = UserDefaults.standard, before = defaults.string(forKey: "FontName")
	defer { defaults.set(before, forKey: "FontName") }
	defaults.removeObject(forKey: "FontName")
	let app = AppDelegate(settingsPath: settingsPath())
	app.frameName = "RawEditFontTests"
	defer { NSWindow.removeFrame(usingName: app.frameName) }
	_ = app.makeMenus()
	app.newDocument(nil)
	func item(_ title: String) -> NSMenuItem? {
		app.menuNeedsUpdate(app.fontMenu)
		return app.fontMenu.items.first { $0.title == title }
	}
	#expect(item("System")?.state == .on && item("Menlo")?.state == .off)
	// No font whose letters differ in width.
	#expect(item("Helvetica") == nil && item("Apple Color Emoji") == nil)

	app.chooseFont(try #require(item("Menlo")))
	#expect(item("System")?.state == .off && item("Menlo")?.state == .on)
	app.newDocument(nil)
	#expect(app.controllers.map(\.panel.fontName) == ["Menlo", "Menlo"])
	// In the next run too.
	#expect(AppDelegate(settingsPath: settingsPath()).fontName == "Menlo")
	_ = snapshot(app.controllers[0].window.contentView!, "font-menlo")

	app.chooseFont(try #require(item("System")))
	#expect(app.controllers.allSatisfy { $0.panel.fontName == nil } && AppDelegate(settingsPath: settingsPath()).fontName == nil)
	for controller in app.controllers { controller.window.orderOut(nil) }
}

@MainActor
@Test func onlyFixedWidthFontsFitTheGrid() throws {
	#expect(AppDelegate.isFixedWidth(.monospacedSystemFont(ofSize: 13, weight: .regular)))
	#expect(AppDelegate.isFixedWidth(try #require(NSFont(name: "Menlo-Bold", size: 13))))
	#expect(!AppDelegate.isFixedWidth(.systemFont(ofSize: 13)))
}
