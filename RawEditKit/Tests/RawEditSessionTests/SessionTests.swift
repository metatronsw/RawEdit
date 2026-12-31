import Foundation
import Testing
import RawEditCore
import RawEditEditor
@testable import RawEditSession

final class TempDir {
    let url: URL
    init() {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("rawedit-tests-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
    func path(_ name: String) -> String { url.appendingPathComponent(name).path }
    func file(_ name: String, _ text: String) -> String {
        FileManager.default.createFile(atPath: path(name), contents: Data(text.utf8))
        return path(name)
    }
}

func contents(_ path: String) -> String { String(decoding: FileManager.default.contents(atPath: path)!, as: UTF8.self) }

/// A session as a front end would run it, with the background work waited for.
final class Harness {
    let session: Session
    private let woke = DispatchSemaphore(value: 0)
    var copied: [UInt8] = []

    init(_ options: LaunchOptions = LaunchOptions(), path: String?) throws {
        session = try options.makeSession(path: path)
        let woke = self.woke
        session.wake = { woke.signal() }
        session.copyToSystemClipboard = { [unowned self] in copied = $0 }
        session.start()
    }

    var editor: Editor { session.editor }
    var text: String { String(decoding: try! session.document.bytes(in: 0..<session.document.count), as: UTF8.self) }

    /// Lets background results arrive until `done` holds (at most a few seconds).
    func settle(until done: () -> Bool = { true }) {
        let deadline = Date().addingTimeInterval(5)
        session.drain()
        while !done() || isBusy, Date() < deadline {
            _ = woke.wait(timeout: .now() + 0.05)
            session.drain()
        }
    }

    var isBusy: Bool {
        if case .busy = session.interaction { return true }
        return false
    }

    var promptLabel: String? {
        if case .prompt(let prompt) = session.interaction { return prompt.label }
        return nil
    }

    var choiceKeys: String? {
        if case .choice(let choice) = session.interaction { return String(choice.options.map { $0.key }) }
        return nil
    }

    func type(_ text: String) { session.perform(.insert(text: text)) }
}

@Test func findAndInteractiveReplace() throws {
    let dir = TempDir()
    let harness = try Harness(path: dir.file("a", "one two one two one\n"))
    let session = harness.session

    session.perform(.find)
    #expect(harness.promptLabel == "Find: ")
    session.answer(prompt: "two")
    harness.settle()
    #expect(harness.editor.selection == 4..<7)
    session.perform(.findNext)
    harness.settle()
    #expect(harness.editor.selection == 12..<15)
    session.perform(.findPrevious)
    harness.settle()
    #expect(harness.editor.selection == 4..<7)

    // Replace: yes for the first, skip the second, all for the rest.
    session.perform(.move(.documentStart))
    session.perform(.replace)
    session.answer(prompt: "one")
    #expect(harness.promptLabel == "Replace with: ")
    session.answer(prompt: "1")
    harness.settle()
    #expect(harness.choiceKeys == "ynaq")
    session.answer(choice: "x")  // not an option: ignored
    #expect(harness.choiceKeys == "ynaq")
    session.answer(choice: "y")
    harness.settle()
    #expect(harness.text == "1 two one two one\n")
    session.answer(choice: "n")
    harness.settle()
    #expect(harness.choiceKeys == "ynaq")
    session.answer(choice: "a")
    harness.settle()
    #expect(harness.text == "1 two 1 two 1\n")
    #expect(session.message.hasPrefix("Replaced 2 occurrences"))

    session.perform(.undo)
    #expect(harness.text == "1 two one two one\n")

    // A search that finds nothing, and one that is cancelled.
    session.perform(.find)
    session.answer(prompt: "zebra")
    harness.settle()
    #expect(session.message == "Not found")
    session.perform(.findNext)
    session.cancelBusy()
    #expect(session.message == "Cancelled")
    harness.settle()
    #expect(session.message == "Cancelled")
}

@Test func savingAndClosing() throws {
    let dir = TempDir()
    let path = dir.file("a", "hello\n")
    let harness = try Harness(path: path)
    let session = harness.session

    // Unchanged: closes at once.
    session.perform(.quit)
    #expect(session.isFinished)

    let second = try Harness(path: path)
    second.session.perform(.toggleOverwrite)
    second.type("J")
    #expect(second.session.statusInfo().isModified)
    second.session.perform(.quit)
    #expect(second.choiceKeys == "sdc")
    second.session.answer(choice: nil)  // Esc: stays open
    #expect(!second.session.isFinished)
    second.session.perform(.quit)
    second.session.answer(choice: "s")
    #expect(second.session.isFinished)
    #expect(contents(path) == "Jello\n")

    // Another program changes the file while there are unsaved edits.
    let third = try Harness(path: path)
    third.type("X")
    try "changed by someone else, and longer\n".write(toFile: path, atomically: false, encoding: .utf8)
    #expect(third.session.tick())
    #expect(third.session.message.hasPrefix("Warning"))
    third.session.perform(.save)
    #expect(third.choiceKeys == "orn")
    third.session.answer(choice: "r")
    #expect(third.text == "changed by someone else, and longer\n")
    #expect(!third.session.statusInfo().isModified)

    // Without edits it is reloaded by itself; growth keeps the cursor at the end.
    third.session.perform(.move(.documentEnd))
    let handle = FileHandle(forWritingAtPath: path)!
    try handle.seekToEnd()
    try handle.write(contentsOf: Data("more\n".utf8))
    try handle.close()
    #expect(third.session.tick())
    #expect(third.session.message == "File grew on disk: reloaded")
    #expect(third.editor.cursor == third.session.document.count)
}

@Test func saveAsAsksBeforeReplacingAFile() throws {
    let dir = TempDir()
    let existing = dir.file("existing", "keep me\n")
    let harness = try Harness(path: nil)
    let session = harness.session
    harness.type("new text")

    session.perform(.save)
    guard case .prompt(let prompt) = session.interaction else {
        Issue.record("no prompt")
        return
    }
    #expect(prompt.kind == .savePath)
    session.answer(prompt: existing)
    #expect(harness.choiceKeys == "on")
    session.answer(choice: "n")
    #expect(contents(existing) == "keep me\n")
    #expect(session.document.path == nil)

    // A front end whose file dialog has asked already.
    session.confirmsOverwrite = false
    session.perform(.saveAs(path: existing))
    #expect(contents(existing) == "new text")
    #expect(session.document.path == existing)
    #expect(session.statusInfo().fileName == "existing")

    // And to a new name later on.
    harness.type("!")
    session.perform(.saveAs(path: dir.path("other")))
    #expect(contents(dir.path("other")) == "new text!")
    #expect(contents(existing) == "new text")
}

@Test func goToPromptsAndStartLine() throws {
    let dir = TempDir()
    let text = (1...500).map { "line \($0)\n" }.joined()
    var options = LaunchOptions()
    options.startLine = 300
    let harness = try Harness(options, path: dir.file("a", text))
    let session = harness.session
    harness.settle { session.statusInfo().position?.line == 300 }
    #expect(session.statusInfo().position?.line == 300)

    session.perform(.goTo)
    session.answer(prompt: "17")
    #expect(session.statusInfo().position?.line == 17)
    session.perform(.goTo)
    session.answer(prompt: "$")
    #expect(harness.editor.cursor == session.document.count)
    session.perform(.goToByte)
    session.answer(prompt: "0x10")
    #expect(harness.editor.cursor == 16)
    session.perform(.goToPercent)
    session.answer(prompt: "0")
    #expect(harness.editor.cursor == 0)
    session.perform(.goToLine)
    session.answer(prompt: "9999")
    #expect(session.message == "There is no line 9999 (the file has 501 lines)")
    session.perform(.goToColumn)
    session.answer(prompt: "3")
    #expect(session.statusInfo().position?.column == 3)
    session.perform(.goTo)
    session.answer(prompt: "what")
    #expect(session.message == "Did not understand \"what\"")

    // A line that does not exist is reported once the index is complete.
    options.startLine = 100_000
    let late = try Harness(options, path: dir.file("b", text))
    late.settle { late.session.message.hasPrefix("There is no line") }
    #expect(late.session.message == "There is no line 100000 (the file has 501 lines)")

    #expect(Session.byteOffset("7Bh") == 123)
    #expect(Session.byteOffset("1 000") == 1000)
    #expect(Session.byteOffset("ff") == 255)
    #expect(Session.byteOffset("x") == nil)
}

@Test func editingCommandsAndViewSwitches() throws {
    let harness = try Harness(path: nil)
    let session = harness.session
    harness.type("abc def")
    session.perform(.newline)
    harness.type("ghi")
    #expect(harness.text == "abc def\nghi")

    // Selecting with plain movement keys.
    session.perform(.move(.documentStart))
    session.perform(.toggleSelecting)
    #expect(session.statusInfo().isSelecting)
    session.perform(.move(.wordRight))
    #expect(harness.editor.selection == 0..<4)
    session.perform(.copy)
    #expect(harness.copied == Array("abc ".utf8))
    session.perform(.escape)
    #expect(!session.statusInfo().isSelecting && harness.editor.selection == nil)

    session.perform(.move(.documentEnd))
    session.perform(.pasteClipboard)
    session.perform(.paste(bytes: Array("!".utf8)))
    #expect(harness.text == "abc def\nghiabc !")
    session.perform(.selectAll)
    session.perform(.cut)
    #expect(harness.text.isEmpty)
    session.perform(.undo)
    #expect(harness.text == "abc def\nghiabc !")
    session.perform(.redo)
    session.perform(.redo)
    #expect(session.message == "Nothing to redo")

    // Hex view starts in overwrite mode; a paste into the hex column is hex digits.
    session.perform(.undo)
    session.perform(.toggleHex)
    #expect(session.statusInfo().mode == .hex && session.statusInfo().overwrite)
    session.perform(.move(.documentStart))
    session.perform(.toggleOverwrite)
    session.perform(.paste(bytes: Array("41 42\n".utf8)))
    #expect(harness.text.hasPrefix("ABabc def"))
    session.perform(.tab)
    #expect(harness.editor.hexPane == .ascii)
    session.perform(.toggleHex)
    #expect(session.statusInfo().mode == .text && !session.statusInfo().overwrite)

    session.perform(.toggleLineNumbers)
    #expect(!harness.editor.showLineNumbers && session.message == "Line numbers: off")
    session.perform(.toggleLineNumbers)
    #expect(harness.editor.showLineNumbers && session.message == "Line numbers: on")

    session.perform(.nextWrap)
    #expect(session.statusInfo().wrap == .character && session.message == "Wrap: character")
    session.perform(.setWrap(.none))
    #expect(harness.editor.wrap == .none)
    session.perform(.setEncoding(.latin2))
    #expect(session.message == "Encoding: Latin-2")
    session.perform(.nextEncoding)
    #expect(harness.editor.encoding == .windows1250)

    // While a question is open, commands wait.
    session.perform(.find)
    harness.type("ignored")
    #expect(harness.promptLabel == "Find: ")
    session.answer(prompt: nil)
    #expect(!harness.text.contains("ignored"))
}

@Test func launchOptionsAreParsed() throws {
    guard case .run(let options) = LaunchOptions.parse(
        ["--hex", "--encoding", "Latin2", "--wrap", "none", "--buffer", "5", "file.txt", "+12", "--safe-save"])
    else {
        Issue.record("not parsed")
        return
    }
    #expect(options.startHex && options.encoding == .latin2 && options.wrap == .none && options.bufferScreens == 5)
    #expect(options.paths == ["file.txt"] && options.startLine == 12 && options.saveMode == .safeRewrite)
    #expect(options.lineNumbers)
    guard case .run(let plain) = LaunchOptions.parse(["--no-line-numbers"]) else {
        Issue.record("not parsed")
        return
    }
    #expect(!plain.lineNumbers)
    #expect(try !plain.makeSession(path: nil).editor.showLineNumbers)
    #expect(options.memory == .automatic)
    if case .run(let always) = LaunchOptions.parse(["--memory"]), case .run(let never) = LaunchOptions.parse(["--no-memory"]) {
        #expect(always.memory == .always && never.memory == .never)
    } else {
        Issue.record("--memory not parsed")
    }
    #expect(LaunchOptions.usage.contains("--memory") && LaunchOptions.usage.contains("--no-memory"))

    if case .failure(let text) = LaunchOptions.parse(["--nope"]) {
        #expect(text.hasPrefix("unknown option --nope"))
    } else {
        Issue.record("unknown option accepted")
    }
    if case .failure(let text) = LaunchOptions.parse(["--encoding"]) {
        #expect(text == "--encoding needs a value")
    } else {
        Issue.record("missing value accepted")
    }
    if case .help = LaunchOptions.parse(["-h"]) {} else { Issue.record("no help") }
    // What the system hands a graphical app is skipped.
    guard case .run(let lenient) = LaunchOptions.parse(["-NSDocumentRevisionsDebugMode", "YES", "--odd", "a.txt"], lenient: true)
    else {
        Issue.record("not lenient")
        return
    }
    #expect(lenient.paths == ["a.txt"])
}

@Test func optionsCanBeChangedWhileOpen() throws {
    let dir = TempDir()
    let path = dir.file("a", "some text that is long enough to wrap somewhere\n")
    let harness = try Harness(path: path)
    let session = harness.session

    // --lock
    #expect(!session.statusInfo().isLocked)
    session.perform(.toggleLock)
    #expect(session.statusInfo().isLocked && session.message == "The file is locked while it is open")
    let other = try Harness(path: path)
    other.session.perform(.toggleLock)
    #expect(!other.session.statusInfo().isLocked && other.session.message.hasPrefix("Cannot lock"))
    session.perform(.toggleLock)
    #expect(!session.statusInfo().isLocked)

    // --safe-save
    #expect(session.saveMode == .inPlace)
    session.perform(.toggleSafeSave)
    #expect(session.saveMode == .safeRewrite)
    session.perform(.toggleSafeSave)
    #expect(session.saveMode == .inPlace)

    // --wrap-column
    session.perform(.wrapColumn)
    #expect(harness.promptLabel?.hasPrefix("Wrap at column") == true)
    session.answer(prompt: "20")
    #expect(harness.editor.wrapColumn == 20 && session.message == "Wrap: at column 20")
    session.perform(.wrapColumn)
    if case .prompt(let prompt) = session.interaction { #expect(prompt.suggestion == "20") }
    session.answer(prompt: "zero")
    #expect(harness.editor.wrapColumn == 20 && session.message == "Did not understand \"zero\"")
    session.perform(.wrapColumn)
    session.answer(prompt: "")
    #expect(harness.editor.wrapColumn == nil && session.message == "Wrap: at the window's width")

    // --buffer
    session.perform(.bufferScreens)
    session.answer(prompt: "7")
    #expect(harness.editor.bufferScreens == 7)
    session.perform(.bufferScreens)
    session.answer(prompt: "5000")
    #expect(harness.editor.bufferScreens == 7)
}

@Test func smallFilesAreEditedInMemory() throws {
    let dir = TempDir()
    let text = (1...500).map { "line \($0)\n" }.joined()
    let path = dir.file("a", text)

    // The whole line index is there before any background work has run.
    let session = try LaunchOptions().makeSession(path: path)
    #expect(session.document.isInMemory && session.statusInfo().isInMemory)
    #expect(session.statusInfo().position?.lineCount == 501)
    #expect(try session.editor.goTo(line: 400))
    #expect(session.statusInfo().position?.line == 400)

    var options = LaunchOptions()
    options.memory = .never
    #expect(try !options.makeSession(path: path).statusInfo().isInMemory)
    // A file that does not exist yet has nowhere else to be until it is saved.
    #expect(try options.makeSession(path: dir.path("b")).statusInfo().isInMemory)
    #expect(try LaunchOptions().makeSession(path: nil).statusInfo().isInMemory)

    // Undo goes back through a save that had to move data.
    let harness = try Harness(path: path)
    harness.type("first ")
    harness.session.perform(.save)
    #expect(harness.session.message.hasPrefix("Saved: moved and wrote"))
    #expect(!harness.session.message.contains("undo history cleared"))
    #expect(contents(path) == "first " + text)
    #expect(!harness.session.statusInfo().isModified)
    harness.session.perform(.undo)
    #expect(harness.text == text && harness.session.statusInfo().isModified)
    harness.session.perform(.save)
    #expect(contents(path) == text)
}

@Test func aFileRemovedWhileOpenIsWrittenAgain() throws {
    let dir = TempDir()
    let path = dir.file("a", "one\ntwo\n")
    let harness = try Harness(path: path)
    let session = harness.session
    try FileManager.default.removeItem(atPath: path)

    // Said once; what is open stays as it is.
    #expect(session.tick())
    #expect(session.message.hasPrefix("Warning: this file was removed"))
    #expect(!session.tick())
    #expect(harness.text == "one\ntwo\n")
    harness.type("zero\n")
    #expect(harness.text == "zero\none\ntwo\n")

    session.perform(.save)
    #expect(harness.choiceKeys == "orn")
    session.answer(choice: "o")
    #expect(contents(path) == "zero\none\ntwo\n")
    #expect(!session.statusInfo().isModified && !session.tick())
    session.perform(.undo)
    #expect(harness.text == "one\ntwo\n")

    // Cut short by another program, with nothing unsaved: shown as it is on disk now.
    session.perform(.redo)
    try "ze".write(toFile: path, atomically: false, encoding: .utf8)
    #expect(session.tick())
    #expect(harness.text == "ze" && session.message == "File changed on disk: reloaded")
}

@Test func memoryLimitOption() throws {
    // Bytes, or with a unit of 1024, 1024² or 1024³, in either case.
    #expect(LaunchOptions.byteSize("12345") == 12345)
    #expect(LaunchOptions.byteSize("0") == 0 && LaunchOptions.byteSize("0M") == 0)
    #expect(LaunchOptions.byteSize("3K") == 3 * 1024 && LaunchOptions.byteSize("3k") == 3 * 1024)
    #expect(LaunchOptions.byteSize("10M") == Document.defaultMemoryLimit)
    #expect(LaunchOptions.byteSize("10m") == 10 * 1024 * 1024)
    #expect(LaunchOptions.byteSize("2G") == 2 * 1024 * 1024 * 1024 && LaunchOptions.byteSize("2g") == 2 << 30)
    #expect(LaunchOptions.byteSize("64MB") == 64 << 20 && LaunchOptions.byteSize("64MiB") == 64 << 20)
    #expect(LaunchOptions.byteSize("1.5K") == 1536 && LaunchOptions.byteSize("0.5g") == 1 << 29)
    for wrong in ["", "M", "abc", "-1", "+5", "1.5", "1e3", "5T", "5 M", "1.2.3M", ".5M", "5.M", "inf", "0x10", "99999999999G"] {
        #expect(LaunchOptions.byteSize(wrong) == nil, "\(wrong)")
    }

    func parsed(_ arguments: String...) -> LaunchOptions? {
        if case .run(let options) = LaunchOptions.parse(arguments) { return options }
        return nil
    }
    #expect(parsed()?.memoryLimit == Document.defaultMemoryLimit)
    #expect(parsed("--memory-limit", "64M")?.memoryLimit == 64 << 20)
    #expect(parsed("--memory-limit", "64M")?.memory == .automatic)
    // Nothing means what --no-memory does.
    #expect(parsed("--memory-limit", "0")?.memory == .never)
    // The last of the three counts.
    #expect(parsed("--memory-limit", "1K", "--memory")?.memory == .always)
    #expect(parsed("--memory", "--memory-limit", "1K")?.memory == .automatic)
    #expect(parsed("--no-memory", "--memory-limit", "1K")?.memory == .automatic)
    #expect(parsed("--memory-limit", "1K", "--no-memory")?.memory == .never)
    #expect(parsed("--memory-limit", "0", "--memory-limit", "2K")?.memory == .automatic)
    #expect(parsed("--memory-limit", "0", "--memory-limit", "2K")?.memoryLimit == 2048)

    if case .failure(let text) = LaunchOptions.parse(["--memory-limit"]) {
        #expect(text == "--memory-limit needs a value")
    } else {
        Issue.record("missing value accepted")
    }
    if case .failure(let text) = LaunchOptions.parse(["--memory-limit", "lots"]) {
        #expect(text.hasPrefix("--memory-limit needs a size") && text.hasSuffix("not lots"))
    } else {
        Issue.record("wrong size accepted")
    }
    #expect(LaunchOptions.usage.contains("--memory-limit SIZE"))

    // Up to the limit in memory, above it read from the file.
    let dir = TempDir()
    let options = parsed("--memory-limit", "1K")!
    let line = String(repeating: "x", count: 15) + "\n"
    let small = dir.file("small", String(repeating: line, count: 64))
    let large = dir.file("large", String(repeating: line, count: 64) + "y")
    #expect(try options.makeSession(path: small).statusInfo().isInMemory)
    #expect(try !options.makeSession(path: large).statusInfo().isInMemory)
    #expect(try !parsed("--memory-limit", "1023")!.makeSession(path: small).statusInfo().isInMemory)
    #expect(try !parsed("--memory-limit", "0")!.makeSession(path: dir.file("empty", "")).statusInfo().isInMemory)
    #expect(try parsed("--memory-limit", "1")!.makeSession(path: dir.path("empty")).statusInfo().isInMemory)

    // Reloading decides by the same limit.
    let harness = try Harness(options, path: small)
    #expect(harness.session.statusInfo().isInMemory)
    let handle = FileHandle(forWritingAtPath: small)!
    try handle.seekToEnd()
    try handle.write(contentsOf: Data("one more line\n".utf8))
    try handle.close()
    #expect(harness.session.tick())
    #expect(harness.session.message == "File grew on disk: reloaded")
    #expect(!harness.session.statusInfo().isInMemory)
    #expect(harness.text.hasSuffix("x\none more line\n"))
    harness.settle { harness.session.statusInfo().position?.lineCount == 66 }
    #expect(harness.session.statusInfo().position?.lineCount == 66)
}

@Test func memoryAndColourOptionsCanBeChangedWhileOpen() throws {
    let dir = TempDir()
    let line = String(repeating: "x", count: 15) + "\n"
    let path = dir.file("a.json", String(repeating: line, count: 64))
    let harness = try Harness(path: path)
    let session = harness.session
    #expect(session.statusInfo().isInMemory)

    // --memory, --no-memory: said at once, counted when a file is next opened or reloaded.
    session.perform(.toggleMemoryNever)
    #expect(session.document.options.memory == .never)
    #expect(session.message == "Memory: no file is read into memory, from the next one opened or reloaded (this one stays as it is)")
    #expect(session.statusInfo().isInMemory)
    // Not even a save moves a file that was read into memory.
    harness.type("first ")
    session.perform(.save)
    #expect(session.statusInfo().isInMemory && !session.statusInfo().isModified)
    session.perform(.undo)
    session.perform(.save)
    #expect(contents(path) == String(repeating: line, count: 64))

    session.perform(.toggleMemoryNever)
    #expect(session.document.options.memory == .automatic)
    session.perform(.toggleMemoryAlways)
    #expect(session.document.options.memory == .always && session.message.hasPrefix("Memory: every file is read into memory, from"))
    session.perform(.toggleMemoryAlways)
    #expect(session.document.options.memory == .automatic)

    // --memory-limit
    session.perform(.memoryLimit)
    #expect(harness.promptLabel?.hasPrefix("Largest file read into memory") == true)
    if case .prompt(let prompt) = session.interaction { #expect(prompt.suggestion == "10M") }
    session.answer(prompt: "lots")
    #expect(session.message == "Did not understand \"lots\"" && session.document.options.memoryLimit == Document.defaultMemoryLimit)
    session.perform(.memoryLimit)
    session.answer(prompt: "1K")
    #expect(session.document.options.memoryLimit == 1024 && session.document.options.memory == .automatic)
    #expect(session.message.hasPrefix("Memory: files up to 1K are read into memory, from the next one"))
    #expect(session.statusInfo().isInMemory)
    session.perform(.memoryLimit)
    session.answer(prompt: "0")
    #expect(session.document.options.memory == .never && session.document.options.memoryLimit == 1024)
    session.perform(.toggleMemoryNever)

    // The file is larger than the new limit: reloading reads it from the disk.
    let handle = FileHandle(forWritingAtPath: path)!
    try handle.seekToEnd()
    try handle.write(contentsOf: Data("one more line\n".utf8))
    try handle.close()
    #expect(session.tick())
    #expect(!session.statusInfo().isInMemory)

    #expect(LaunchOptions.sizeText(10 << 20) == "10M" && LaunchOptions.sizeText(1536) == "1536")
    #expect(LaunchOptions.sizeText(3 << 30) == "3G" && LaunchOptions.sizeText(64 << 10) == "64K")

    // --no-color
    #expect(harness.editor.usesSyntaxColours && harness.editor.language != nil)
    session.perform(.toggleSyntaxColours)
    #expect(!harness.editor.usesSyntaxColours && harness.editor.language == nil && session.message == "Syntax colours: off")
    session.perform(.toggleSyntaxColours)
    #expect(harness.editor.usesSyntaxColours && harness.editor.language != nil && session.message == "Syntax colours: on")
}

@Test(arguments: [true, false]) func markdownIsIndexedInTheBackgroundAndASaveKeepsIt(_ inMemory: Bool) throws {
	let folder = TempDir()
	// A fence that is never closed, and what would be bold without it.
	let path = folder.file("big.md", "# T\n\n```\n" + String(repeating: "a **b** c\n\n", count: 60_000))
	var options = LaunchOptions()
	options.memory = inMemory ? .always : .never
	let harness = try Harness(options, path: path)
	func index() {
		harness.settle { harness.session.scheduleBackgroundWork(); return harness.editor.outline().isWhole }
		#expect(harness.editor.outline().isWhole)
	}
	func bold() throws -> Bool {
		let frame = try harness.editor.render()
		return (0..<frame.rows).contains { row in (0..<frame.columns).contains { frame[$0, row].style.contains(.bold) } }
	}
	try harness.editor.goTo(fraction: 0.8)
	#expect(try bold())  // a guess
	index()
	#expect(try !bold())
	#expect(harness.editor.outline().headings.map(\.offset) == [0])

	// The same content, in the file: nothing has to be found out again.
	try harness.editor.goTo(offset: 0)
	try harness.editor.insert(text: "\n")
	index()
	harness.session.perform(.save)
	harness.settle()
	#expect(!harness.session.document.isModified && harness.editor.outline().isWhole)
	#expect(harness.editor.outline().headings.map(\.offset) == [1])
	try harness.editor.goTo(fraction: 0.8)
	#expect(try !bold())

	// Closed: all of it is different, and is found out while the text is there to be worked with.
	try harness.editor.goTo(offset: 10)
	try harness.editor.insert(text: "```\n")
	#expect(!harness.editor.outline().isWhole)
	index()
	try harness.editor.goTo(fraction: 0.8)
	#expect(try bold())
}
