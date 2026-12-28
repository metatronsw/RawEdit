import Foundation
import RawEditSession

func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(1)
}

let options: LaunchOptions
switch LaunchOptions.parse(Array(CommandLine.arguments.dropFirst())) {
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

App(terminal: terminal, session: session).run()
terminal.restore()
#endif
