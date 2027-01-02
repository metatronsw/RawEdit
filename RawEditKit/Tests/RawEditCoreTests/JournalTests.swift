import Foundation
import Testing
@testable import RawEditCore
@testable import RawEditText

func journalPath(_ path: String) -> String { path + ".rawedit-journal" }
func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

/// A journaled document over a file, in memory or reading the file.
func journaled(_ path: String, inMemory: Bool, tuning: Document.Tuning = smallTuning) throws -> Document {
    try Document(path: path, options: .init(memory: inMemory ? .always : .never, journal: true), tuning: tuning)
}

func content(_ doc: Document) throws -> [UInt8] { try doc.bytes(in: 0..<doc.count) }

/// One random edit, undo, redo, batch replacement or group of edits, on the
/// document and on the model. Returns false if it did nothing (nothing to undo).
func randomStep(_ doc: Document, _ model: inout [UInt8], _ rng: inout SplitMix, groups: Bool = true) throws -> Bool {
    switch Int.random(in: 0..<10, using: &rng) {
    case 0, 1:
        guard doc.undo() != nil else { return false }
    case 2:
        guard doc.redo() != nil else { return false }
    case 3:
        // Sorted, disjoint ranges replaced by the same bytes.
        var ranges: [Range<Int>] = []
        var position = 0
        while position < model.count, ranges.count < 4 {
            let lower = position + Int.random(in: 0...6, using: &rng)
            let upper = lower + Int.random(in: 0...3, using: &rng)
            guard upper <= model.count else { break }
            ranges.append(lower..<upper)
            position = upper
        }
        guard !ranges.isEmpty else { return false }
		if Bool.random(using: &rng) {
			let bytes = randomBytes(Int.random(in: 0...3, using: &rng), &rng)
			if Bool.random(using: &rng) {
				doc.replace(ranges: ranges, with: bytes)
			} else {
				// As when one types at several places.
				var expected = model
				for range in ranges.reversed() { expected.replaceSubrange(range, with: bytes) }
				doc.replace(ranges: ranges, withEach: bytes, coalesce: Bool.random(using: &rng))
				#expect(try content(doc) == expected)
			}
		} else {
			// Other bytes for each of them.
			var bytes: [UInt8] = [], ends: [Int] = [], expected = model
			var parts: [[UInt8]] = []
			for _ in ranges {
				parts.append(randomBytes(Int.random(in: 0...3, using: &rng), &rng))
				bytes += parts[parts.count - 1]
				ends.append(bytes.count)
			}
			for (range, part) in zip(ranges, parts).reversed() { expected.replaceSubrange(range, with: part) }
			doc.replace(ranges: ranges, with: bytes, ends: ends, coalesce: Bool.random(using: &rng))
			#expect(try content(doc) == expected)
		}
    case 4 where groups:
        doc.groupingUndo {
            for _ in 0..<3 { randomEdit(doc, &model, &rng) }
        }
    default:
        randomEdit(doc, &model, &rng)
    }
    model = try content(doc)
    return true
}

@Test func theJournalBringsBackUnsavedEdits() throws {
    var rng = SplitMix(700)
    for round in 0..<40 {
        let inMemory = round % 2 == 0
        let dir = TempDir()
        let initial = randomBytes(Int.random(in: 0...300, using: &rng), &rng)
        let path = dir.file("a", initial)
        let doc = try journaled(path, inMemory: inMemory)
        // The same steps on a twin without a journal, to compare the history with.
        let twin = try openDocument(dir.file("twin", initial), inMemory: inMemory)
        #expect(!exists(journalPath(path)), "nothing is written before the first edit")

        var model = initial
        var twinModel = initial
        // The count is drawn before the generator is copied, so both make the same steps.
        let steps = Int.random(in: 1...40, using: &rng)
        var twinRNG = rng
        for _ in 0..<steps {
            _ = try randomStep(doc, &model, &rng)
            _ = try randomStep(twin, &twinModel, &twinRNG)
        }
        #expect(model == twinModel)
        #expect(doc.journalProblem == nil)
        doc.abandonJournal()  // as a crash would

        #expect(contents(path) == initial, "the file itself is not touched by editing")
        let again = try journaled(path, inMemory: inMemory)
        guard exists(journalPath(path)) else {
            // Every step was undone again or did nothing.
            #expect(model == initial && again.foundJournal == nil)
            continue
        }
        guard case .edits(let count, _) = again.foundJournal else {
            Issue.record("expected journaled edits, found \(String(describing: again.foundJournal))")
            continue
        }
        #expect(try content(again) == initial, "nothing happens before the user decides")
        let restored = try again.restoreFoundJournal()
        #expect(restored.edits == count && restored.complete)
        #expect(try content(again) == model, "round \(round)")
        #expect(again.foundJournal == nil)
        if model != initial { #expect(again.isModified) }

        // The history came back too: undo and redo go the same way as on the twin.
        for _ in 0..<60 {
            let undo = Bool.random(using: &rng)
            let a = undo ? again.undo() : again.redo()
            let b = undo ? twin.undo() : twin.redo()
            #expect((a == nil) == (b == nil))
            #expect(try content(again) == content(twin))
        }
        // And the journal goes on: a second crash loses nothing either.
        var more = try content(again)
        for _ in 0..<10 { _ = try randomStep(again, &more, &rng) }
        again.abandonJournal()
        let third = try journaled(path, inMemory: inMemory)
        if third.foundJournal != nil { try third.restoreFoundJournal() }
        #expect(try content(third) == more, "round \(round), second crash")
    }
}

@Test func aJournalCutOffAnywhereRestoresTheEditsBeforeTheCut() throws {
    var rng = SplitMix(701)
    for inMemory in [true, false] {
        let dir = TempDir()
        let initial = randomBytes(200, &rng)
        let path = dir.file("a", initial)
        let doc = try journaled(path, inMemory: inMemory)
        // states[n] is the content after n journaled edits.
        var states = [initial]
        var model = initial
        while states.count < 30 {
            if try randomStep(doc, &model, &rng, groups: false) { states.append(model) }
        }
        doc.abandonJournal()
        let whole = contents(journalPath(path))

        for cut in Array(stride(from: 0, to: whole.count, by: 3)) + [whole.count] {
            FileManager.default.createFile(atPath: journalPath(path), contents: Data(whole[0..<cut]))
            let again = try journaled(path, inMemory: inMemory)
            var edits = 0
            switch again.foundJournal {
            case .edits(let count, _):
                let restored = try again.restoreFoundJournal()
                #expect(restored.edits == count)
                edits = restored.edits
            case nil:
                #expect(!exists(journalPath(path)), "a journal with nothing in it is removed")
            default:
                Issue.record("cut at \(cut): \(String(describing: again.foundJournal))")
            }
            #expect(try content(again) == states[edits], "cut at \(cut) of \(whole.count)")
            if cut == whole.count { #expect(edits == states.count - 1) }
            again.closeJournal()
        }
    }
}

@Test func theJournalLivesFromTheFirstEditToTheSaveOrTheClose() throws {
    var rng = SplitMix(702)
    for inMemory in [true, false] {
        let dir = TempDir()
        let initial = randomBytes(150, &rng)
        let path = dir.file("a", initial)
        var model = initial

        // Closing in an orderly way removes it.
        do {
            let doc = try journaled(path, inMemory: inMemory)
            randomEdit(doc, &model, &rng)
            #expect(exists(journalPath(path)))
            doc.closeJournal()
            #expect(!exists(journalPath(path)))
        }
        // So does letting go of the document, and switching journaling off.
        do {
            let doc = try journaled(path, inMemory: inMemory)
            doc.insert([0x41], at: 0)
            #expect(exists(journalPath(path)))
            doc.setJournaling(false)
            #expect(!exists(journalPath(path)) && !doc.isJournaling)
            // Switched on again with edits made: all of them go into a new journal.
            doc.insert([0x42], at: 1)
            doc.setJournaling(true)
            #expect(exists(journalPath(path)))
            doc.insert([0x43], at: 2)
            let expected = try content(doc)
            doc.abandonJournal()
            let again = try journaled(path, inMemory: inMemory)
            try again.restoreFoundJournal()
            #expect(try content(again) == expected)
            #expect(again.undo() != nil)
        }
        #expect(!exists(journalPath(path)), "a document that is let go of takes its journal with it")

        // A save ends it; the next edit starts a new one, relative to the saved file.
        model = initial
        let doc = try journaled(path, inMemory: inMemory)
        randomEdit(doc, &model, &rng)
        try doc.save()
        #expect(!exists(journalPath(path)) && contents(path) == model)
        randomEdit(doc, &model, &rng)
        #expect(exists(journalPath(path)))
        // Undoing past the save (where the history survives it) is journaled as well.
        let undone = doc.undo() != nil && doc.undo() != nil
        let expected = try content(doc)
        doc.abandonJournal()
        let again = try journaled(path, inMemory: inMemory)
        if again.foundJournal != nil { try again.restoreFoundJournal() }
        #expect(try content(again) == expected, "inMemory \(inMemory), undone past the save: \(undone)")
        if undone, inMemory {
            // What was undone can be done again after the restore.
            #expect(again.redo() != nil && again.redo() != nil)
            #expect(try content(again) == model)
        }
    }
}

@Test func aJournalThatDoesNotFitTheFileIsNotApplied() throws {
    var rng = SplitMix(703)
    for change in ["grown", "replaced", "another journal"] {
        let dir = TempDir()
        let initial = randomBytes(120, &rng)
        let path = dir.file("a", initial)
        let doc = try journaled(path, inMemory: false)
        var model = initial
        randomEdit(doc, &model, &rng)
        doc.abandonJournal()
        switch change {
        case "grown":
            try append([0x21], to: path)
        case "replaced":
            try FileManager.default.removeItem(atPath: path)
            _ = dir.file("a", initial)
        default:
            // The journal of another file, put in this one's place.
            let other = dir.file("b", initial)
            let second = try journaled(other, inMemory: false)
            second.insert([0x41], at: 0)
            second.abandonJournal()
            try FileManager.default.removeItem(atPath: journalPath(path))
            try FileManager.default.moveItem(atPath: journalPath(other), toPath: journalPath(path))
        }
        let again = try journaled(path, inMemory: false)
        guard case .unusable = again.foundJournal else {
            Issue.record("\(change): \(String(describing: again.foundJournal))")
            continue
        }
        #expect(throws: (any Error).self) { try again.restoreFoundJournal() }
        #expect(exists(journalPath(path)), "it stays until the user says so")
        again.discardFoundJournal()
        #expect(!exists(journalPath(path)) && again.foundJournal == nil)
        again.insert([0x42], at: 0)
        #expect(exists(journalPath(path)), "and then a new one can start")
    }
}

@Test func aSecondDocumentOnTheSameFileDoesNotTouchTheFirstOnesJournal() throws {
    let dir = TempDir()
    let path = dir.file("a", Array("hello\n".utf8))
    let first = try journaled(path, inMemory: false)
    first.insert([0x41], at: 0)
    let second = try journaled(path, inMemory: false)
    #expect(second.foundJournal == nil, "a journal in use is not offered")
    #expect(second.journalProblem != nil)
    second.insert([0x42], at: 0)  // not journaled, and the first one's journal is intact
    first.insert([0x43], at: 0)
    let expected = try content(first)
    first.abandonJournal()
    second.closeJournal()
    let again = try journaled(path, inMemory: false)
    try again.restoreFoundJournal()
    #expect(try content(again) == expected)
}

@Test func theJournalGoesElsewhereWhenTheFolderCannotBeWrittenTo() throws {
    let dir = TempDir()
    let folder = dir.url.appendingPathComponent("locked")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let path = folder.appendingPathComponent("a").path
    FileManager.default.createFile(atPath: path, contents: Data("some text\n".utf8))
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }

    var tuning = smallTuning
    tuning.journalDirectory = dir.url.appendingPathComponent("journals").path
    let doc = try journaled(path, inMemory: false, tuning: tuning)
    doc.insert(Array("more ".utf8), at: 0)
    #expect(doc.journalProblem == nil)
    #expect(!exists(journalPath(path)))
    let kept = try FileManager.default.contentsOfDirectory(atPath: tuning.journalDirectory!)
    #expect(kept.count == 1 && kept[0].hasPrefix("a-"))
    doc.abandonJournal()

    let again = try journaled(path, inMemory: false, tuning: tuning)
    try again.restoreFoundJournal()
    #expect(try content(again) == Array("more some text\n".utf8))
    again.closeJournal()
    #expect(try FileManager.default.contentsOfDirectory(atPath: tuning.journalDirectory!).isEmpty)

    // Nowhere to write at all: the edit still happens, and the document says so.
    tuning.journalDirectory = folder.appendingPathComponent("nope").path
    let unprotected = try journaled(path, inMemory: false, tuning: tuning)
    unprotected.insert([0x41], at: 0)
    #expect(unprotected.count == 11 && unprotected.journalProblem != nil)
    #expect(throws: RawEditError.self) { try unprotected.save() }
    #expect(contents(path) == Array("some text\n".utf8), "a save that cannot be protected does not start")
}

// MARK: Interrupted saves

/// Lets a number of writes through, then fails: the write it fails leaves its
/// first half behind, as a crash in the middle of it would. Everything after
/// that fails too.
final class Fault: @unchecked Sendable {
    var armed = false
    var allowed = 0
    private(set) var tripped = false

    func arm(allowing writes: Int) {
        armed = true
        allowed = writes
        tripped = false
    }

    /// True if the write may go through.
    func take() -> Bool {
        guard armed else { return true }
        if tripped { return false }
        if allowed > 0 {
            allowed -= 1
            return true
        }
        tripped = true
        return false
    }
}

struct Crash: Error {}

final class FaultyFile: RandomAccessFile, @unchecked Sendable {
    let base: any RandomAccessFile
    let fault: Fault
    init(_ base: any RandomAccessFile, _ fault: Fault) {
        self.base = base
        self.fault = fault
    }

    var path: String { base.path }
    func identity() -> FileIdentity? { base.identity() }
    func size() throws -> Int { try base.size() }
    func read(at offset: Int, into buffer: UnsafeMutableRawBufferPointer) throws { try base.read(at: offset, into: buffer) }
    func write(at offset: Int, from buffer: UnsafeRawBufferPointer) throws {
        let wasTripped = fault.tripped
        if fault.take() {
            try base.write(at: offset, from: buffer)
            return
        }
        if !wasTripped, buffer.count > 1 {
            try base.write(at: offset, from: UnsafeRawBufferPointer(rebasing: buffer[0..<buffer.count / 2]))
        }
        throw Crash()
    }
    func truncate(to length: Int) throws {
        guard fault.take() else { throw Crash() }
        try base.truncate(to: length)
    }
    func sync() throws {
        if fault.tripped { throw Crash() }
        try base.sync()
    }
    func tryLock() -> Bool { base.tryLock() }
    func unlock() { base.unlock() }
}

/// Small steps, so that a save of a few hundred bytes takes many of them.
func faultyTuning(_ fault: Fault) -> Document.Tuning {
    var tuning = smallTuning
    tuning.journalBatchSize = 5
    tuning.journalMaxEntries = 3
    tuning.wrapFile = { FaultyFile($0, fault) }
    return tuning
}

/// Saves `edit`ed content with a crash after every possible number of writes,
/// and each time finishes the job from what is on disk. Returns how many
/// different crash points there were.
func crashEverywhere(
    _ initial: [UInt8], inMemory: Bool, crashRecoveryToo: Bool = false, _ edit: (Document) throws -> Void
) throws -> Int {
    var points = 0
    while true {
        let dir = TempDir()
        let path = dir.file("a", initial)
        let fault = Fault()
        let doc = try journaled(path, inMemory: inMemory, tuning: faultyTuning(fault))
        try edit(doc)
        let expected = try content(doc)
        fault.arm(allowing: points)
        do {
            try doc.save()
            #expect(contents(path) == expected)
            #expect(!exists(journalPath(path)), "a finished save leaves no journal")
            return points
        } catch {
            // A crash, or the report that the journal could not be written (which a
            // crash inside the journal looks like to the program).
            #expect(fault.tripped, "\(error)")
        }
        doc.abandonJournal()
        let label = "crash after \(points) writes, inMemory \(inMemory)"

        if crashRecoveryToo {
            // The recovery crashes too, at every point of its own, and is done again.
            let fileThen = contents(path)
            let journalThen = contents(journalPath(path))
            var again = 0
            while true {
                try putBack(fileThen, path)
                FileManager.default.createFile(atPath: journalPath(path), contents: Data(journalThen))
                let second = Fault()
                let recovering = try journaled(path, inMemory: inMemory, tuning: faultyTuning(second))
                guard case .interruptedSave = recovering.foundJournal else {
                    recovering.abandonJournal()
                    break
                }
                second.arm(allowing: again)
                do {
                    try recovering.finishInterruptedSave()
                    #expect(contents(path) == expected, "\(label), recovery uninterrupted")
                    break
                } catch {
                }
                recovering.abandonJournal()
                let last = try journaled(path, inMemory: inMemory)
                #expect(last.foundJournal == .interruptedSave, "\(label), recovery crashed after \(again)")
                try last.finishInterruptedSave()
                #expect(contents(path) == expected, "\(label), recovery crashed after \(again)")
                #expect(try content(last) == expected)
                again += 1
                if again > 5000 { Issue.record("the recovery never finishes") ; break }
            }
            try putBack(fileThen, path)
            FileManager.default.createFile(atPath: journalPath(path), contents: Data(journalThen))
        }

        let again = try journaled(path, inMemory: inMemory)
        switch again.foundJournal {
        case .interruptedSave:
            try again.finishInterruptedSave()
            #expect(contents(path) == expected, "\(label)")
            #expect(try content(again) == expected, "\(label)")
            #expect(!again.isModified && again.foundJournal == nil)
        case .edits:
            // The save had not touched the file yet.
            #expect(contents(path) == initial, "\(label)")
            try again.restoreFoundJournal()
            #expect(try content(again) == expected, "\(label)")
            try again.save()
            #expect(contents(path) == expected, "\(label)")
        default:
            Issue.record("\(label): \(String(describing: again.foundJournal))")
        }
        #expect(!exists(journalPath(path)), "\(label)")
        points += 1
        if points > 5000 { Issue.record("the save never finishes") ; return points }
    }
}

/// Puts `bytes` back into the file at `path` without making it another file.
func putBack(_ bytes: [UInt8], _ path: String) throws {
    var before = stat()
    let known = stat(path, &before) == 0
    let handle = FileHandle(forWritingAtPath: path)!
    try handle.truncate(atOffset: 0)
    try handle.write(contentsOf: Data(bytes))
    try handle.close()
    // A journal of edits only fits a file with the time it had then.
    // (Set from the raw time: a Date would round the nanoseconds.)
    if known {
        #if canImport(Darwin)
        var times = [before.st_atimespec, before.st_mtimespec]
        #else
        var times = [before.st_atim, before.st_mtim]
        #endif
        #expect(utimensat(AT_FDCWD, path, &times, 0) == 0)
    }
}

@Test func anInterruptedSaveIsFinishedFromTheJournal() throws {
    let text = Array("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ\n".utf8)
    let initial = text + text + text
    let edits: [(String, (Document) -> Void)] = [
        ("overwrite", { $0.overwrite(at: 10, with: Array("##########".utf8)); $0.overwrite(at: 100, with: [0x2A]) }),
        ("insert at the start", { $0.insert(Array("NEW ".utf8), at: 0) }),
        ("delete near the start", { $0.delete(3..<20) }),
        ("grow and shrink", { $0.insert(Array("<<<<<<<<<<<<".utf8), at: 30); $0.delete(120..<150); $0.replace(60..<62, with: Array("++++".utf8)) }),
        ("shrink and grow", { $0.delete(5..<40); $0.insert(Array(">>>>>>>>>>>>>>>>>>>>".utf8), at: 100) }),
        ("append", { $0.insert(Array("the end\n".utf8), at: $0.count) }),
        ("cut the end off", { $0.delete(150..<$0.count) }),
        ("many small moves", { doc in for index in stride(from: 180, to: 0, by: -9) { doc.insert([0x5F], at: index) } }),
        ("empty it", { $0.delete(0..<$0.count) }),
    ]
    for inMemory in [false, true] {
        for (name, edit) in edits {
            let points = try crashEverywhere(initial, inMemory: inMemory, edit)
            // A save that only cuts the file has two points: the announcement and the truncation.
            #expect(points >= 2, "\(name): the save should have been interrupted a few times at least")
        }
    }
    // Data that changes places can only be saved in place from memory.
    let swapped = try crashEverywhere(initial, inMemory: true) { doc in
        let moved = try doc.bytes(in: 0..<40)
        doc.delete(0..<40)
        doc.insert(moved, at: 100)
        doc.undo()
        doc.redo()
    }
    #expect(swapped > 2)
}

@Test func aRecoveryThatIsInterruptedCanBeDoneAgain() throws {
    let initial = Array(String(repeating: "abcdefghij", count: 12).utf8)
    for inMemory in [false, true] {
        _ = try crashEverywhere(initial, inMemory: inMemory, crashRecoveryToo: true) { doc in
            doc.insert(Array("12345".utf8), at: 7)
            doc.delete(60..<75)
            doc.overwrite(at: 100, with: Array("XYZ".utf8))
        }
    }
}

@Test func interruptedSavesOfRandomEditsAreFinished() throws {
    var rng = SplitMix(704)
    for round in 0..<60 {
        let inMemory = round % 3 == 0
        let dir = TempDir()
        let initial = randomBytes(Int.random(in: 0...400, using: &rng), &rng)
        let path = dir.file("a", initial)
        let fault = Fault()
        let doc = try journaled(path, inMemory: inMemory, tuning: faultyTuning(fault))
        var model = initial
        for _ in 0..<Int.random(in: 1...12, using: &rng) { _ = try randomStep(doc, &model, &rng) }
        let plan = doc.savePlan()
        fault.arm(allowing: Int.random(in: 0...60, using: &rng))
        do {
            try doc.save()
            #expect(contents(path) == model)
            continue
        } catch {
            #expect(fault.tripped, "\(error)")
        }
        doc.abandonJournal()
        let again = try journaled(path, inMemory: inMemory)
        switch again.foundJournal {
        case .interruptedSave:
            try again.finishInterruptedSave()
        case .edits:
            #expect(contents(path) == initial)
            try again.restoreFoundJournal()
            try again.save()
        default:
            // A save that writes a new copy needs no journal: the file is the old one or the new one.
            #expect(plan.strategy == .rewrite, "round \(round): \(String(describing: again.foundJournal))")
            #expect(contents(path) == initial || contents(path) == model)
            continue
        }
        #expect(contents(path) == model, "round \(round), \(plan.strategy), inMemory \(inMemory)")
        #expect(try content(again) == model)
        #expect(!exists(journalPath(path)))
    }
}

@Test func aSaveWithoutAJournalIsOnlyDoneWhenAskedFor() throws {
    let dir = TempDir()
    let folder = dir.url.appendingPathComponent("locked")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let paths = ["a", "b"].map { folder.appendingPathComponent($0).path }
    for path in paths { FileManager.default.createFile(atPath: path, contents: Data("some text\n".utf8)) }
    var tuning = smallTuning
    tuning.journalDirectory = folder.appendingPathComponent("no/such/place").path
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }

    for (path, inMemory) in zip(paths, [false, true]) {
        let doc = try journaled(path, inMemory: inMemory, tuning: tuning)
        doc.overwrite(at: 0, with: Array("S".utf8))
        #expect(doc.journalProblem != nil)
        do {
            try doc.save()
            Issue.record("the save should have been refused")
        } catch RawEditError.saveNotProtected {
        }
        #expect(contents(path) == Array("some text\n".utf8))
        try doc.save(unprotected: true)
        #expect(contents(path) == Array("Some text\n".utf8))
        // After the save the journal is tried again (and fails again, here).
        doc.overwrite(at: 1, with: Array("O".utf8))
        #expect(doc.journalProblem != nil)
        // Without journaling nothing is asked.
        doc.setJournaling(false)
        try doc.save()
        #expect(contents(path) == Array("SOme text\n".utf8))
    }
}
