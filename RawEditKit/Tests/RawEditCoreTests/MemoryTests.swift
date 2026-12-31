import Foundation
import Testing
@testable import RawEditCore
@testable import RawEditText

/// Files up to 100 bytes go into memory.
let smallLimit = Document.Options(memoryLimit: 100)

func append(_ bytes: [UInt8], to path: String) throws {
    let handle = FileHandle(forWritingAtPath: path)!
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(bytes))
    try handle.close()
}

@Test func theSizeDecidesWhetherAFileGoesIntoMemory() throws {
    var rng = SplitMix(20)
    let dir = TempDir()
    #expect(Document.defaultMemoryLimit == 10 * 1024 * 1024)
    #expect(Document.Options().memoryLimit == Document.defaultMemoryLimit)

    for (size, expected) in [(0, true), (99, true), (100, true), (101, false), (5000, false)] {
        let bytes = randomBytes(size, &rng)
        let doc = try Document(path: dir.file("f\(size)", bytes), options: smallLimit, tuning: smallTuning)
        #expect(doc.isInMemory == expected, "size \(size)")
        #expect(try doc.bytes(in: 0..<doc.count) == bytes)
        // In memory the whole line index is there at once; a file waits for the indexer.
        #expect(doc.lineIndexer.isComplete == expected, "size \(size)")
        if expected {
            try checkLines(doc, bytes, &rng)
        } else {
            #expect(try !doc.lineSummary().isComplete)
            #expect(try doc.line(at: size) == nil)
        }
    }

    // Asked for, or ruled out, whatever the size.
    let big = randomBytes(5000, &rng)
    let always = try Document(
        path: dir.file("always", big), options: .init(memory: .always, memoryLimit: 100), tuning: smallTuning)
    #expect(always.isInMemory && always.lineIndexer.isComplete)
    try checkLines(always, big, &rng)
    let never = try Document(
        path: dir.file("never", Array("ab\n".utf8)), options: .init(memory: .never, memoryLimit: 100), tuning: smallTuning)
    #expect(!never.isInMemory && !never.lineIndexer.isComplete)

    // Documents without a file have nowhere else to be.
    #expect(Document().isInMemory && Document(bytes: big).isInMemory)
    #expect(Document(newFileAt: dir.url.appendingPathComponent("new").path).isInMemory)
}

@Test func aDocumentInMemoryDoesNotNeedItsFile() throws {
    var rng = SplitMix(21)
    for damage in ["truncate", "delete", "replace", "overwrite"] {
        let dir = TempDir()
        let initial = randomBytes(90, &rng)
        let path = dir.file("a", initial)
        let doc = try Document(path: path, options: smallLimit, tuning: smallTuning)
        var model = initial
        randomEdit(doc, &model, &rng)

        switch damage {
        case "truncate": FileManager.default.createFile(atPath: path, contents: Data(initial[0..<7]))
        case "delete": try FileManager.default.removeItem(atPath: path)
        case "replace": #expect(rename(dir.file("b", randomBytes(300, &rng)), path) == 0)
        default: FileManager.default.createFile(atPath: path, contents: Data(randomBytes(90, &rng) + [0x21]))
        }
        #expect(doc.hasChangedOnDisk(), "\(damage)")

        // Everything is still there, can be read, edited and undone.
        #expect(try doc.bytes(in: 0..<doc.count) == model, "\(damage)")
        try checkLines(doc, model, &rng)
        for _ in 0..<5 { randomEdit(doc, &model, &rng) }
        #expect(try doc.bytes(in: 0..<doc.count) == model)
        #expect(doc.undo() != nil && doc.redo() != nil)

        // Saving asks first, then writes all of it, not only what changed.
        #expect(throws: RawEditError.self) { try doc.save() }
        #expect(doc.savePlan().strategy == .rewrite && doc.savePlan().keepsUndo)
        let plan = try doc.save(ignoringExternalChanges: true)
        #expect(plan.strategy == .rewrite && plan.bytesToWrite == model.count)
        #expect(contents(path) == model, "\(damage)")
        #expect(!doc.isModified && !doc.hasChangedOnDisk() && doc.isInMemory)

        // From here on it is the document's own file again, and nothing was forgotten.
        doc.insert([0x41], at: 0)
        #expect(try doc.save().strategy != .rewrite)
        #expect(contents(path) == [0x41] + model)
        while doc.canUndo { doc.undo() }
        #expect(try doc.bytes(in: 0..<doc.count) == initial, "\(damage)")
    }
}

@Test func savingFromMemoryWritesOnlyWhatChanged() throws {
    var rng = SplitMix(22)
    let dir = TempDir()
    let initial = randomBytes(1000, &rng)
    let path = dir.file("a", initial)
    let node = inode(path)
    let doc = try Document(path: path, options: .init(memory: .always), tuning: smallTuning)
    var model = initial

    doc.overwrite(at: 500, with: [0x0A])
    doc.overwrite(at: 17, with: [0x58, 0x59])
    model[500] = 0x0A
    model.replaceSubrange(17..<19, with: [0x58, 0x59])
    #expect(doc.savePlan() == SavePlan(strategy: .patchInPlace, bytesToWrite: 3, keepsUndo: true))
    // The progress reports add up to exactly the bytes that were written.
    var written = 0
    try doc.save { done, total in
        written = done
        #expect(total == 3)
    }
    #expect(written == 3)
    #expect(contents(path) == model && inode(path) == node)
    #expect(!doc.isModified && doc.pieceCount == 1)
    #expect(doc.savePlan().strategy == .nothing)
    try checkLines(doc, model, &rng)

    // An insertion: what follows it is written again, what precedes it is not.
    doc.insert([0x41], at: 900)
    model.insert(0x41, at: 900)
    #expect(doc.savePlan() == SavePlan(strategy: .shiftInPlace, bytesToWrite: 101, keepsUndo: true))
    #expect(doc.savePlan(mode: .safeRewrite) == SavePlan(strategy: .rewrite, bytesToWrite: 1001, keepsUndo: true))
    try doc.save()
    #expect(contents(path) == model && inode(path) == node)

    // Original data moved in front of itself: no problem when nothing is read from the file.
    let moved = doc.table.slices(in: 200..<250)
    doc.record(doc.apply(10..<10, moved))
    model.insert(contentsOf: model[200..<250], at: 10)
    #expect(doc.savePlan().strategy == .shiftInPlace)
    try doc.save()
    #expect(contents(path) == model && inode(path) == node)

    // A shorter document cuts the file.
    doc.delete(100..<1000)
    model.removeSubrange(100..<1000)
    try doc.save()
    #expect(contents(path) == model && inode(path) == node)

    // All of it can still be taken back, and saved again.
    while doc.canUndo { doc.undo() }
    #expect(try doc.bytes(in: 0..<doc.count) == initial)
    #expect(doc.isModified)
    try doc.save()
    #expect(contents(path) == initial && !doc.isModified)
    try checkLines(doc, initial, &rng)
}

@Test(arguments: [SaveMode.inPlace, .safeRewrite]) func undoSurvivesEverySaveFromMemory(mode: SaveMode) throws {
    var rng = SplitMix(mode == .inPlace ? 23 : 24)
    for round in 0..<40 {
        let dir = TempDir()
        let initial = randomBytes(Int.random(in: 0...100, using: &rng), &rng)
        let path = dir.file("a", initial)
        let node = inode(path)
        let doc = try Document(path: path, options: smallLimit, tuning: smallTuning)
        #expect(doc.isInMemory)
        var history = [initial]
        // Where in `history` the document is, and which of its states is on disk.
        var at = 0
        var saved = 0
        for _ in 0..<5 {
            for _ in 0..<Int.random(in: 1...8, using: &rng) {
                var model = history[at]
                history.removeSubrange((at + 1)...)
                if saved > at { saved = -1 }
                randomEdit(doc, &model, &rng)
                history.append(model)
                at += 1
            }
            // Sometimes step back before saving, so that there is something to redo.
            for _ in 0..<Int.random(in: 0...3, using: &rng) where at > 0 {
                doc.undo()
                at -= 1
            }
            #expect(doc.isModified == (saved != at), "round \(round)")
            let plan = try doc.save(mode: mode)
            saved = at
            #expect(plan.keepsUndo)
            if mode == .inPlace {
                #expect(plan.strategy != .rewrite && inode(path) == node)
            }
            #expect(contents(path) == history[at], "round \(round)")
            #expect(try doc.bytes(in: 0..<doc.count) == history[at])
            #expect(!doc.isModified && !doc.hasChangedOnDisk() && doc.isInMemory)
            #expect(doc.pieceCount <= 1)
            try checkLines(doc, history[at], &rng)
            #expect(try doc.save(mode: mode).strategy == .nothing)
        }
        // Forward to the newest state and back to the very first, through all the saves.
        while at < history.count - 1 {
            #expect(doc.redo() != nil)
            at += 1
            #expect(try doc.bytes(in: 0..<doc.count) == history[at], "round \(round)")
        }
        #expect(doc.redo() == nil)
        while at > 0 {
            #expect(doc.undo() != nil)
            at -= 1
            #expect(try doc.bytes(in: 0..<doc.count) == history[at], "round \(round)")
            #expect(doc.isModified == (saved != at))
        }
        #expect(doc.undo() == nil)
        try checkLines(doc, initial, &rng)
        try doc.save(mode: mode)
        #expect(contents(path) == initial)
    }
}

@Test func aChangeThatTheStampMissesIsNotPatchedOver() throws {
    let dir = TempDir()
    let path = dir.file("a", Array("0123456789".utf8))
    let node = inode(path)
    // A whole second, so that setting it again gives exactly the same time.
    let time: [FileAttributeKey: Any] = [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)]
    try FileManager.default.setAttributes(time, ofItemAtPath: path)
    let doc = try Document(path: path, options: smallLimit, tuning: smallTuning)
    doc.overwrite(at: 0, with: Array("X".utf8))

    // Same file, same size, same time, other content.
    let handle = FileHandle(forWritingAtPath: path)!
    try handle.write(contentsOf: Data("abcdefghij".utf8))
    try handle.close()
    try FileManager.default.setAttributes(time, ofItemAtPath: path)
    #expect(inode(path) == node && !doc.hasChangedOnDisk())
    #expect(doc.savePlan().strategy == .patchInPlace)
    #expect(throws: RawEditError.self) { try doc.save() }
    #expect(contents(path) == Array("abcdefghij".utf8))
    #expect(doc.isModified)

    try doc.save(ignoringExternalChanges: true)
    #expect(contents(path) == Array("X123456789".utf8))
    #expect(doc.undo() != nil)
    #expect(try doc.bytes(in: 0..<doc.count) == Array("0123456789".utf8))
}

@Test func reloadingDecidesAgainByTheSizeOfTheFile() throws {
    var rng = SplitMix(25)
    let dir = TempDir()
    var model = randomBytes(60, &rng)
    let path = dir.file("log", model)
    let doc = try Document(path: path, options: smallLimit, tuning: smallTuning)
    #expect(doc.isInMemory && !doc.hasChangedOnDisk())

    // Still small after growing: stays in memory.
    let more = randomBytes(30, &rng)
    try append(more, to: path)
    model += more
    #expect(doc.hasChangedOnDisk())
    try doc.reloadFromDisk(assumeAppendOnly: true)
    #expect(doc.isInMemory && doc.lineIndexer.isComplete && !doc.hasChangedOnDisk())
    try checkLines(doc, model, &rng)

    // Grown past the limit: read from the file from now on.
    let muchMore = randomBytes(400, &rng)
    try append(muchMore, to: path)
    model += muchMore
    try doc.reloadFromDisk(assumeAppendOnly: true)
    #expect(!doc.isInMemory && !doc.hasChangedOnDisk())
    #expect(try doc.bytes(in: 0..<doc.count) == model)
    try doc.lineIndexer.run()
    try checkLines(doc, model, &rng)
    // It saves as a file does.
    doc.overwrite(at: 3, with: [0x0A])
    model[3] = 0x0A
    #expect(try doc.save().strategy == .patchInPlace)
    #expect(contents(path) == model)

    // Small again: back into memory.
    model = randomBytes(40, &rng)
    FileManager.default.createFile(atPath: path, contents: Data(model))
    try doc.reloadFromDisk()
    #expect(doc.isInMemory && doc.lineIndexer.isComplete)
    try checkLines(doc, model, &rng)

    // A file that is gone leaves the document as it was.
    try FileManager.default.removeItem(atPath: path)
    #expect(throws: RawEditError.self) { try doc.reloadFromDisk() }
    #expect(try doc.bytes(in: 0..<doc.count) == model)
}

@Test func aDocumentThatOutgrowsTheLimitStaysInMemory() throws {
    var rng = SplitMix(26)
    let dir = TempDir()
    let initial = randomBytes(80, &rng)
    let path = dir.file("a", initial)
    let doc = try Document(path: path, options: smallLimit, tuning: smallTuning)
    let added = randomBytes(500, &rng)
    doc.insert(added, at: 40)
    let model = Array(initial[0..<40]) + added + Array(initial[40...])
    #expect(try doc.save().keepsUndo)
    #expect(doc.isInMemory && contents(path) == model)
    try checkLines(doc, model, &rng)
    #expect(doc.undo() != nil)
    #expect(try doc.bytes(in: 0..<doc.count) == initial)
    // Only reading the file again looks at its size.
    #expect(doc.redo() != nil)
    try doc.reloadFromDisk()
    #expect(!doc.isInMemory)
    #expect(try doc.bytes(in: 0..<doc.count) == model)
}

@Test func savingFromMemoryUnderAnotherName() throws {
    let dir = TempDir()
    let path = dir.file("a", Array("one\ntwo\n".utf8))
    let other = dir.url.appendingPathComponent("b").path
    let doc = try Document(path: path, options: .init(lock: true, memoryLimit: 100), tuning: smallTuning)
    doc.insert(Array("zero\n".utf8), at: 0)
    try doc.save(to: other)
    #expect(doc.path == other && doc.isInMemory && doc.isLocked && !doc.isModified)
    #expect(contents(other) == Array("zero\none\ntwo\n".utf8))
    #expect(contents(path) == Array("one\ntwo\n".utf8))
    // The lock moved with it.
    #expect(throws: RawEditError.self) { _ = try Document(path: other, options: .init(lock: true)) }
    _ = try Document(path: path, options: .init(lock: true))
    // And so did the history.
    #expect(doc.undo() != nil)
    #expect(try doc.bytes(in: 0..<doc.count) == Array("one\ntwo\n".utf8))
    #expect(try doc.save().strategy == .shiftInPlace)
    #expect(contents(other) == Array("one\ntwo\n".utf8))
}
