import Foundation
import Testing
@testable import RawEditCore
@testable import RawEditText
import RawEditEditor
@testable import RawEditSession

private func journalOf(_ path: String) -> String { path + ".rawedit-journal" }
private func has(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

/// A session over a document with its own tuning (to send journals elsewhere, or
/// to make writes fail).
private func session(_ path: String, memory: Document.Options.Memory = .automatic, tuning: Document.Tuning) throws -> Session {
    let document = try Document(path: path, options: .init(memory: memory, journal: true), tuning: tuning)
    let session = Session(document: document, editor: Editor(document: document))
    session.start()
    return session
}

private func choiceKeys(_ session: Session) -> String? {
    if case .choice(let choice) = session.interaction { return String(choice.options.map { $0.key }) }
    return nil
}

private func text(_ session: Session) -> String {
    String(decoding: try! session.document.bytes(in: 0..<session.document.count), as: UTF8.self)
}

@Test func unsavedEditsAreOfferedWhenTheFileIsOpenedAgain() throws {
    for memory in [LaunchOptions().memory, .never] {
        var options = LaunchOptions()
        options.memory = memory
        let dir = TempDir()
        let path = dir.file("a", "hello\n")

        // Looking at a file leaves nothing beside it; the first edit does.
        let first = try Harness(options, path: path)
        #expect(first.session.statusInfo().isJournaling)
        first.session.perform(.move(.documentEnd))
        #expect(!has(journalOf(path)))
        first.type("more\n")
        first.type("and more\n")
        first.session.perform(.undo)
        #expect(has(journalOf(path)))
        let expected = first.text
        first.session.document.abandonJournal()  // as a crash would
        #expect(contents(path) == "hello\n")

        // Esc (or "close") decides nothing: the journal stays.
        let undecided = try Harness(options, path: path)
        #expect(choiceKeys(undecided.session) == "rdc")
        undecided.type("X")  // nothing can be done before the answer
        #expect(undecided.text == "hello\n")
        undecided.session.answer(choice: nil)
        #expect(undecided.session.isFinished && has(journalOf(path)))
        undecided.session.document.abandonJournal()

        // Restored: the edits and their history are back, and go on being journaled.
        let second = try Harness(options, path: path)
        second.session.answer(choice: "r")
        // (The undo took back both lines if they were typed as one step.)
        #expect(second.text == expected && second.session.statusInfo().isModified == (expected != "hello\n"))
        #expect(second.session.message.hasPrefix("Restored"))
        second.session.perform(.redo)
        #expect(second.text == "hello\nmore\nand more\n" && second.session.statusInfo().isModified)
        second.session.perform(.save)
        #expect(contents(path) == "hello\nmore\nand more\n" && !has(journalOf(path)))

        // Discarded: the file is opened as it is, the journal is gone.
        second.type("again")
        second.session.document.abandonJournal()
        let third = try Harness(options, path: path)
        third.session.answer(choice: "d")
        #expect(third.text == "hello\nmore\nand more\n" && !has(journalOf(path)))
        #expect(!third.session.statusInfo().isModified)

        // Closing in an orderly way removes the journal, saved or not.
        third.type("Z")
        #expect(has(journalOf(path)))
        third.session.perform(.quit)
        third.session.answer(choice: "d")
        #expect(third.session.isFinished && !has(journalOf(path)))
    }
}

@Test func theJournalCanBeSwitchedOff() throws {
    let dir = TempDir()
    let path = dir.file("a", "hello\n")
    guard case .run(let options) = LaunchOptions.parse(["--no-journal", path]) else {
        Issue.record("not parsed")
        return
    }
    #expect(!options.journal && LaunchOptions().journal)
    #expect(LaunchOptions.usage.contains("--no-journal"))
    let harness = try Harness(options, path: path)
    harness.type("X")
    #expect(!has(journalOf(path)) && !harness.session.statusInfo().isJournaling)

    // Switched on while open: what was typed so far goes into the journal too.
    harness.session.perform(.toggleJournal)
    #expect(has(journalOf(path)) && harness.session.statusInfo().isJournaling)
    harness.type("Y")
    harness.session.document.abandonJournal()
    let again = try Harness(path: path)
    again.session.answer(choice: "r")
    #expect(again.text == "XYhello\n")
    again.session.perform(.toggleJournal)
    #expect(!has(journalOf(path)))
    #expect(again.session.message.hasPrefix("Edit journal: off"))
}

@Test func aJournalThatDoesNotFitIsDeletedOnlyWhenTheUserSaysSo() throws {
    let dir = TempDir()
    let path = dir.file("a", "hello\n")
    let first = try Harness(path: path)
    first.type("X")
    first.session.document.abandonJournal()
    try "something else entirely\n".write(toFile: path, atomically: false, encoding: .utf8)

    let closed = try Harness(path: path)
    #expect(choiceKeys(closed.session) == "dc")
    closed.session.answer(choice: "c")
    #expect(closed.session.isFinished && has(journalOf(path)))
    closed.session.document.abandonJournal()

    let second = try Harness(path: path)
    second.session.answer(choice: "d")
    #expect(!has(journalOf(path)) && second.text == "something else entirely\n")
    second.type("Y")
    #expect(has(journalOf(path)))
    second.session.perform(.quit)
    second.session.answer(choice: "d")
}

@Test func aSaveThatCannotBeProtectedAsksFirst() throws {
    let dir = TempDir()
    let folder = dir.url.appendingPathComponent("locked")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let path = folder.appendingPathComponent("a").path
    _ = FileManager.default.createFile(atPath: path, contents: Data("some text\n".utf8))
    var tuning = Document.Tuning()
    tuning.journalDirectory = folder.appendingPathComponent("no/such/place").path
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }

    for memory in [Document.Options.Memory.never, .always] {
        try "some text\n".write(toFile: path, atomically: false, encoding: .utf8)
        let session = try session(path, memory: memory, tuning: tuning)
        session.perform(.toggleOverwrite)
        session.perform(.insert(text: "S"))
        // The edit is made, and the user is told that it is not protected.
        #expect(text(session) == "Some text\n")
        #expect(session.message.hasPrefix("Warning: edits are not journaled"))
        #expect(session.statusInfo().journalProblem != nil)

        session.perform(.save)
        #expect(choiceKeys(session) == "yn")
        session.answer(choice: "n")
        #expect(contents(path) == "some text\n" && session.statusInfo().isModified)
        session.perform(.save)
        session.answer(choice: "y")
        #expect(contents(path) == "Some text\n" && !session.statusInfo().isModified)
    }
}

/// Lets a number of writes through, then fails every one.
private final class FailingFile: RandomAccessFile, @unchecked Sendable {
    let base: any RandomAccessFile
    let allowed: Counter
    init(_ base: any RandomAccessFile, _ allowed: Counter) {
        self.base = base
        self.allowed = allowed
    }
    struct Failure: Error {}
    final class Counter: @unchecked Sendable {
        var left = Int.max
        func take() -> Bool {
            guard left > 0 else { return false }
            left -= 1
            return true
        }
    }

    var path: String { base.path }
    func identity() -> FileIdentity? { base.identity() }
    func size() throws -> Int { try base.size() }
    func read(at offset: Int, into buffer: UnsafeMutableRawBufferPointer) throws { try base.read(at: offset, into: buffer) }
    func write(at offset: Int, from buffer: UnsafeRawBufferPointer) throws {
        guard allowed.take() else { throw Failure() }
        try base.write(at: offset, from: buffer)
    }
    func truncate(to length: Int) throws {
        guard allowed.take() else { throw Failure() }
        try base.truncate(to: length)
    }
    func sync() throws {
        guard allowed.left > 0 else { throw Failure() }
        try base.sync()
    }
    func tryLock() -> Bool { base.tryLock() }
    func unlock() { base.unlock() }
}

@Test func anInterruptedSaveIsFinishedWhenTheFileIsOpenedAgain() throws {
    let line = "0123456789abcdefghijklmnopqrstuvwxyz\n"
    let initial = String(repeating: line, count: 8)
    for memory in [Document.Options.Memory.never, .always] {
        var finished = 0
        // Stop the save after more and more writes, until one gets through.
        for writes in 0..<200 {
            let dir = TempDir()
            let path = dir.file("a", initial)
            let counter = FailingFile.Counter()
            var tuning = Document.Tuning()
            tuning.journalBatchSize = 16
            tuning.journalMaxEntries = 4
            tuning.wrapFile = { FailingFile($0, counter) }
            let session = try session(path, memory: memory, tuning: tuning)
            session.perform(.insert(text: "NEW "))
            session.perform(.move(.documentEnd))
            session.perform(.insert(text: "the end\n"))
            let expected = text(session)
            counter.left = writes
            session.perform(.save)
            if contents(path) == expected, !session.statusInfo().isModified {
                #expect(!has(journalOf(path)))
                break
            }
            #expect(session.statusInfo().isModified, "a save that failed leaves the document modified")
            session.document.abandonJournal()

            let again = try Harness(path: path)
            switch choiceKeys(again.session) {
            case "fc":
                // Closing leaves everything for the next time.
                again.session.answer(choice: "c")
                #expect(again.session.isFinished && has(journalOf(path)))
                again.session.document.abandonJournal()
                let last = try Harness(path: path)
                last.session.answer(choice: "f")
                #expect(last.text == expected && contents(path) == expected, "stopped after \(writes) writes")
                #expect(!last.session.statusInfo().isModified && !has(journalOf(path)))
                finished += 1
            case "rdc":
                // The save had not touched the file yet.
                #expect(contents(path) == initial)
                again.session.answer(choice: "r")
                #expect(again.text == expected)
                again.session.perform(.quit)
                again.session.answer(choice: "d")
            default:
                Issue.record("stopped after \(writes) writes: \(String(describing: choiceKeys(again.session)))")
            }
        }
        #expect(finished > 2, "memory \(memory): the save should have been interrupted a few times")
    }
}

@Test func whatSeveralCursorsTypedIsBroughtBackToo() throws {
	let dir = TempDir()
	let path = dir.file("a", "one\n\ntwo\nthree\n")
	let first = try Harness(path: path)
	let editor = first.session.editor
	editor.allowsSeveralCarets = true
	editor.showLineNumbers = false
	_ = try editor.render()
	first.session.perform(.selectColumns(column: 0, row: 0, selects: false))
	first.session.perform(.selectColumns(column: 0, row: 3, selects: false, extend: true))
	first.type("- ")
	first.session.perform(.move(.lineEnd))
	first.type("é!")
	let expected = "- oneé!\n\n- twoé!\n- threeé!\n"
	#expect(first.text == expected && first.session.statusInfo().position?.caretCount == 3)
	first.session.document.abandonJournal()

	let second = try Harness(path: path)
	second.session.answer(choice: "r")
	#expect(second.text == expected)
	second.session.perform(.undo)
	second.session.perform(.undo)
	#expect(second.text == "one\n\ntwo\nthree\n")
	second.session.perform(.redo)
	second.session.perform(.redo)
	second.session.perform(.save)
	#expect(contents(path) == expected && !has(journalOf(path)))
}
