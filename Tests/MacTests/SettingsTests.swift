import AppKit
import RawEditCore
import RawEditSession
import Testing

@testable import RawEditMac

@MainActor
@Test func theMemoryLimitIsSetInSettingsAndRemembered() throws {
	_ = NSApplication.shared
	let defaults = UserDefaults.standard, keys = ["Memory", "MemoryLimit"]
	let before = keys.map { defaults.object(forKey: $0) }
	defer { for (key, value) in zip(keys, before) { defaults.set(value, forKey: key) } }
	keys.forEach(defaults.removeObject)

	let delegate = AppDelegate()
	delegate.recallMemory(arguments: [])
	#expect(delegate.memoryOptions == (.automatic, 10 << 20))
	let settings = delegate.settingsWindow
	settings.update(memory: .automatic, limit: 10 << 20)
	#expect(settings.sizeField.stringValue == "10" && settings.choices.map(\.state) == [.on, .off, .off])
	settings.sizeField.stringValue = "64"
	settings.sizeEntered(nil)
	#expect(delegate.memoryOptions == (.automatic, 64 << 20))
	settings.sizeField.stringValue = "nonsense"
	settings.sizeEntered(nil)
	#expect(settings.sizeField.stringValue == "64" && delegate.memoryOptions == (.automatic, 64 << 20))
	settings.window.appearance = NSAppearance(named: .aqua)
	_ = snapshot(settings.window.contentView!, "20-settings")
	settings.chosen(settings.choices[2])
	#expect(delegate.memoryOptions == (.never, 64 << 20) && settings.choices.map(\.state) == [.off, .off, .on])

	// The next run; what the command line says counts for that run only.
	let next = AppDelegate()
	next.recallMemory(arguments: ["RawEdit", "--memory"])
	#expect(next.memoryOptions == (.automatic, 10 << 20))
	next.recallMemory(arguments: ["RawEdit"])
	#expect(next.memoryOptions == (.never, 64 << 20))

	#expect(SettingsWindow.bytes("1,5") == 3 << 19 && SettingsWindow.bytes("2G") == 2 << 30 && SettingsWindow.bytes("512K") == 512 << 10)
	#expect(SettingsWindow.bytes("") == nil && SettingsWindow.bytes("0") == nil && SettingsWindow.bytes("-3") == nil)
	#expect(SettingsWindow.megabytes(512 << 10) == "0.5")
}
