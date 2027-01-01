import Foundation
import RawEditCore
import RawEditEditor
import RawEditSession

func fail(_ text: String) -> Never {
	FileHandle.standardError.write(Data((text + "\n").utf8))
	exit(1)
}

// What the macOS app keeps too; here it is only read.
var settings = Settings()
var problem: String?
do {
	settings = try Settings(contentsOf: Settings.path())
} catch {
	problem = TextTable.english.string(CodedText(
		.settingsUnreadable, ["path": .plain(Settings.path()), "error": .plain(error.localizedDescription)]))
}

let options: LaunchOptions
switch LaunchOptions.parse(Array(CommandLine.arguments.dropFirst()), settings: settings) {
case .help:
	print(LaunchOptions.usage)
	exit(0)
case .failure(let text):
	fail(text)
case .run(let parsed):
	options = parsed
}
if options.paths.count > 1 { fail("only one file can be opened") }

#if os(Windows)
fail("The terminal interface is not available on Windows yet.")
#else
let session: Session
do {
	session = try options.makeSession(path: options.paths.first)
} catch {
	fail("rawedit: \(error)")
}

let terminal: Terminal
do {
	terminal = try Terminal()
} catch {
	fail("rawedit: \(error)")
}

if let problem { session.message = problem }
App(terminal: terminal, session: session, shortcuts: settings.shortcuts).run()
terminal.restore()
#endif
