import Foundation
import Testing
@testable import RawEditCore
@testable import RawEditText

struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Bytes with plenty of line feeds so line logic gets exercised.
func randomBytes(_ n: Int, _ rng: inout SplitMix) -> [UInt8] {
    (0..<n).map { _ in
        let r = Int.random(in: 0..<8, using: &rng)
        return r == 0 ? 0x0A : UInt8(0x61 + r)
    }
}

final class TempDir {
    let url: URL
    init() {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("rawedit-tests-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
    func file(_ name: String, _ bytes: [UInt8]) -> String {
        let path = url.appendingPathComponent(name).path
        FileManager.default.createFile(atPath: path, contents: Data(bytes))
        return path
    }
}

func contents(_ path: String) -> [UInt8] { [UInt8](FileManager.default.contents(atPath: path)!) }
func inode(_ path: String) -> Int {
    ((try! FileManager.default.attributesOfItem(atPath: path))[.systemFileNumber] as! NSNumber).intValue
}

let smallTuning = Document.Tuning(lineChunkShift: 4, ioBufferSize: 7, undoKeepLimit: 1 << 20)
/// These files are tiny, but most tests here are about a document that reads its file.
let onDisk = Document.Options(memory: .never)
/// The same file read into memory, or left on disk.
func openDocument(_ path: String, inMemory: Bool, lock: Bool = false) throws -> Document {
    try Document(path: path, options: .init(lock: lock, memory: inMemory ? .always : .never), tuning: smallTuning)
}

/// Applies one random edit to both the document and the reference model.
func randomEdit(_ doc: Document, _ model: inout [UInt8], _ rng: inout SplitMix) {
    let lower = Int.random(in: 0...model.count, using: &rng)
    let upper = min(model.count, lower + Int.random(in: 0...12, using: &rng))
    var bytes = randomBytes(Int.random(in: 0...12, using: &rng), &rng)
    if lower == upper, bytes.isEmpty { bytes = [0x2E] }  // never a no-op
    doc.replace(lower..<upper, with: bytes)
    model.replaceSubrange(lower..<upper, with: bytes)
}

func lineStarts(_ model: [UInt8]) -> [Int] {
    var starts = [0]
    for (i, byte) in model.enumerated() where byte == 0x0A { starts.append(i + 1) }
    return starts
}

func checkLines(_ doc: Document, _ model: [UInt8], _ rng: inout SplitMix) throws {
    let starts = lineStarts(model)
    let summary = try doc.lineSummary()
    #expect(summary.isComplete)
    #expect(summary.lineCount == starts.count)
    for (line, start) in starts.enumerated() {
        #expect(try doc.offset(ofLine: line) == start)
    }
    #expect(try doc.offset(ofLine: starts.count) == nil)
    for _ in 0..<40 {
        let offset = Int.random(in: 0...model.count, using: &rng)
        let expected = model[0..<offset].reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) }
        #expect(try doc.line(at: offset) == expected)
    }
}

@Test func editsUndoRedoMatchModel() throws {
    var rng = SplitMix(1)
    for round in 0..<30 {
        let dir = TempDir()
        let initial = randomBytes(Int.random(in: 0...300, using: &rng), &rng)
        let doc = try Document(path: dir.file("a", initial), options: onDisk, tuning: smallTuning)
        try doc.lineIndexer.run(bufferSize: 5)
        var model = initial
        var history = [model]
        for _ in 0..<40 {
            randomEdit(doc, &model, &rng)
            history.append(model)
            #expect(try doc.bytes(in: 0..<doc.count) == model, "round \(round)")
        }
        try checkLines(doc, model, &rng)
        #expect(doc.isModified)
        for step in stride(from: history.count - 2, through: 0, by: -1) {
            #expect(doc.undo() != nil)
            #expect(try doc.bytes(in: 0..<doc.count) == history[step])
        }
        #expect(doc.undo() == nil)
        #expect(!doc.isModified)
        try checkLines(doc, initial, &rng)
        for step in 1..<history.count {
            #expect(doc.redo() != nil)
            #expect(try doc.bytes(in: 0..<doc.count) == history[step])
        }
        try checkLines(doc, model, &rng)
    }
}

@Test func partialReads() throws {
    var rng = SplitMix(2)
    let doc = Document(bytes: randomBytes(500, &rng))
    var model = try doc.bytes(in: 0..<500)
    for _ in 0..<50 { randomEdit(doc, &model, &rng) }
    for _ in 0..<200 {
        let lower = Int.random(in: 0...model.count, using: &rng)
        let upper = Int.random(in: lower...model.count, using: &rng)
        #expect(try doc.bytes(in: lower..<upper) == Array(model[lower..<upper]))
    }
}

@Test func overwriteSavesOnlyChangedBytesAndKeepsUndo() throws {
    var rng = SplitMix(3)
    let dir = TempDir()
    let initial = randomBytes(1000, &rng)
    let path = dir.file("a", initial)
    let node = inode(path)
    let doc = try Document(path: path, options: onDisk, tuning: smallTuning)
    try doc.lineIndexer.run()
    var model = initial

    doc.overwrite(at: 500, with: [0x0A])
    model[500] = 0x0A
    doc.overwrite(at: 17, with: [0x58, 0x59])
    model[17] = 0x58
    model[18] = 0x59
    let plan = doc.savePlan()
    #expect(plan.strategy == .patchInPlace)
    #expect(plan.bytesToWrite == 3)
    #expect(plan.keepsUndo)
    try doc.save()
    #expect(contents(path) == model)
    #expect(inode(path) == node)
    #expect(!doc.isModified)
    #expect(doc.savePlan().strategy == .nothing)
    // The line index was patched, not rebuilt.
    #expect(doc.lineIndexer.isComplete)
    try checkLines(doc, model, &rng)

    // Undo still works after the save and can be saved again.
    #expect(doc.undo() != nil)
    #expect(doc.undo() != nil)
    #expect(try doc.bytes(in: 0..<doc.count) == initial)
    #expect(doc.isModified)
    #expect(doc.savePlan().bytesToWrite == 3)
    try doc.save()
    #expect(contents(path) == initial)
    try checkLines(doc, initial, &rng)
    #expect(doc.redo() != nil)
    #expect(doc.redo() != nil)
    #expect(try doc.bytes(in: 0..<doc.count) == model)
}

@Test func overwriteSaveFuzzKeepsUndoHistory() throws {
    var rng = SplitMix(4)
    for _ in 0..<25 {
        let dir = TempDir()
        let initial = randomBytes(Int.random(in: 50...400, using: &rng), &rng)
        let path = dir.file("a", initial)
        let doc = try Document(path: path, options: onDisk, tuning: smallTuning)
        try doc.lineIndexer.run()
        var model = initial
        var history = [model]
        for _ in 0..<4 {
            for _ in 0..<6 {
                let at = Int.random(in: 0..<model.count, using: &rng)
                let bytes = randomBytes(min(model.count - at, Int.random(in: 1...9, using: &rng)), &rng)
                doc.overwrite(at: at, with: bytes)
                model.replaceSubrange(at..<at + bytes.count, with: bytes)
                history.append(model)
            }
            // Sometimes step back before saving so redo records get redirected too.
            var redoable = 0
            if Bool.random(using: &rng) {
                doc.undo()
                redoable = 1
            }
            let current = history[history.count - 1 - redoable]
            let plan = try doc.save()
            #expect(plan.strategy == .patchInPlace || plan.strategy == .nothing)
            #expect(contents(path) == current)
            try checkLines(doc, current, &rng)
            if redoable == 1 { doc.redo() }
            #expect(try doc.bytes(in: 0..<doc.count) == model)
        }
        for step in stride(from: history.count - 2, through: 0, by: -1) {
            #expect(doc.undo() != nil)
            #expect(try doc.bytes(in: 0..<doc.count) == history[step])
        }
        try doc.save()
        #expect(contents(path) == initial)
    }
}

@Test func insertAndDeleteSaveInPlace() throws {
    var rng = SplitMix(5)
    for round in 0..<60 {
        let dir = TempDir()
        let initial = randomBytes(Int.random(in: 0...400, using: &rng), &rng)
        let path = dir.file("a", initial)
        let node = inode(path)
        let doc = try Document(path: path, options: onDisk, tuning: smallTuning)
        var model = initial
        for _ in 0..<3 {
            for _ in 0..<Int.random(in: 1...10, using: &rng) { randomEdit(doc, &model, &rng) }
            let plan = try doc.save()
            #expect(plan.strategy != .rewrite, "round \(round)")
            #expect(contents(path) == model, "round \(round)")
            #expect(inode(path) == node)
            #expect(!doc.isModified)
            #expect(try doc.bytes(in: 0..<doc.count) == model)
            try doc.lineIndexer.run()
            try checkLines(doc, model, &rng)
        }
    }
}

@Test func safeModeAndReorderedDataRewrite() throws {
    var rng = SplitMix(6)
    let dir = TempDir()
    let initial = randomBytes(300, &rng)
    let path = dir.file("a", initial)
    let doc = try Document(path: path, options: onDisk, tuning: smallTuning)
    doc.insert([0x41], at: 100)
    #expect(doc.savePlan(mode: .inPlace).strategy == .shiftInPlace)
    #expect(doc.savePlan(mode: .inPlace).bytesToWrite == 201)
    #expect(doc.savePlan(mode: .safeRewrite).strategy == .rewrite)
    try doc.save(mode: .safeRewrite)
    var model = initial
    model.insert(0x41, at: 100)
    #expect(contents(path) == model)

    // Original data moved in front of itself cannot be shifted in place.
    let moved = doc.table.slices(in: 200..<250)
    doc.record(doc.apply(10..<10, moved))
    model.insert(contentsOf: model[200..<250], at: 10)
    #expect(doc.savePlan().strategy == .rewrite)
    try doc.save()
    #expect(contents(path) == model)
    #expect(try doc.bytes(in: 0..<doc.count) == model)
}

@Test func saveAsAndNewDocument() throws {
    let dir = TempDir()
    let doc = Document()
    doc.insert(Array("hello\nworld".utf8), at: 0)
    #expect(throws: RawEditError.self) { try doc.save() }
    let path = dir.url.appendingPathComponent("new.txt").path
    try doc.save(to: path)
    #expect(contents(path) == Array("hello\nworld".utf8))
    #expect(doc.path == path)
    doc.insert(Array("!".utf8), at: doc.count)
    // A new document is in memory and stays there, so its history survives saving.
    #expect(doc.isInMemory)
    #expect(doc.savePlan() == SavePlan(strategy: .patchInPlace, bytesToWrite: 1, keepsUndo: true))
    try doc.save()
    #expect(contents(path) == Array("hello\nworld!".utf8))
    #expect(doc.undo() != nil && doc.undo() != nil)
    #expect(doc.count == 0 && doc.isModified)

    // Unless memory was ruled out: then it goes on from its file, as any other.
    let other = Document(options: .init(memory: .never))
    other.insert(Array("abc".utf8), at: 0)
    try other.save(to: path)
    #expect(!other.isInMemory && !other.canUndo)
    #expect(contents(path) == Array("abc".utf8))
}

@Test func batchReplace() throws {
    var rng = SplitMix(7)
    let doc = Document(bytes: randomBytes(2000, &rng))
    var model = try doc.bytes(in: 0..<2000)
    for _ in 0..<10 { randomEdit(doc, &model, &rng) }
    let before = model
    var ranges: [Range<Int>] = []
    var position = 0
    while position + 5 < model.count {
        let lower = position + Int.random(in: 0...20, using: &rng)
        let upper = lower + Int.random(in: 0...4, using: &rng)
        guard upper <= model.count else { break }
        ranges.append(lower..<upper)
        position = upper
    }
    let replacement = Array("<>\n".utf8)
    doc.replace(ranges: ranges, with: replacement)
    for range in ranges.reversed() { model.replaceSubrange(range, with: replacement) }
    #expect(try doc.bytes(in: 0..<doc.count) == model)
    try checkLines(doc, model, &rng)
    doc.undo()
    #expect(try doc.bytes(in: 0..<doc.count) == before)
}

@Test func searchMatchesNaive() throws {
    var rng = SplitMix(8)
    let doc = Document(bytes: randomBytes(3000, &rng))
    var model = try doc.bytes(in: 0..<3000)
    for _ in 0..<30 { randomEdit(doc, &model, &rng) }
    let snapshot = doc.snapshot()
    func naiveFirst(_ pattern: [UInt8], _ range: Range<Int>) -> Int? {
        guard range.count >= pattern.count else { return nil }
        for i in range.lowerBound...(range.upperBound - pattern.count)
        where Array(model[i..<i + pattern.count]) == pattern { return i }
        return nil
    }
    func naiveLast(_ pattern: [UInt8], _ range: Range<Int>) -> Int? {
        guard range.count >= pattern.count else { return nil }
        for i in stride(from: range.upperBound - pattern.count, through: range.lowerBound, by: -1)
        where Array(model[i..<i + pattern.count]) == pattern { return i }
        return nil
    }
    for _ in 0..<300 {
        let at = Int.random(in: 0..<model.count - 6, using: &rng)
        var pattern = Array(model[at..<at + Int.random(in: 1...6, using: &rng)])
        if Int.random(in: 0..<5, using: &rng) == 0 { pattern[0] = 0x5A }
        let lower = Int.random(in: 0...model.count, using: &rng)
        let upper = Int.random(in: lower...model.count, using: &rng)
        // Tiny blocks force matches to straddle block boundaries.
        #expect(try snapshot.firstRange(of: pattern, in: lower..<upper, blockSize: 1)?.lowerBound == naiveFirst(pattern, lower..<upper))
        #expect(try snapshot.lastRange(of: pattern, in: lower..<upper, blockSize: 1)?.lowerBound == naiveLast(pattern, lower..<upper))
    }
}

@Test func lineIndexIsIncremental() throws {
    var rng = SplitMix(9)
    let dir = TempDir()
    let initial = randomBytes(5000, &rng)
    let doc = try Document(path: dir.file("a", initial), options: onDisk, tuning: smallTuning)
    #expect(try doc.lineSummary().isComplete == false)
    #expect(try doc.offset(ofLine: 3) == nil)
    #expect(try doc.line(at: 100) == nil)
    doc.lineIndexer.cancel()
    #expect(try doc.lineIndexer.run() == false)
    #expect(try doc.lineSummary().coveredBytes == 0)
    // Editing before the index exists is fine.
    var model = initial
    doc.insert([0x0A], at: 10)
    model.insert(0x0A, at: 10)
    try doc.save()
    try doc.lineIndexer.run(bufferSize: 3)
    try checkLines(doc, model, &rng)
}

@Test func externalChangesAndReload() throws {
    let dir = TempDir()
    let path = dir.file("log", Array("one\ntwo\n".utf8))
    let doc = try Document(path: path, options: onDisk, tuning: smallTuning)
    try doc.lineIndexer.run()
    #expect(!doc.hasChangedOnDisk())

    let handle = FileHandle(forWritingAtPath: path)!
    try handle.seekToEnd()
    try handle.write(contentsOf: Data("three\n".utf8))
    try handle.close()
    #expect(doc.hasChangedOnDisk())
    doc.insert([0x41], at: 0)
    #expect(throws: RawEditError.self) { try doc.save() }

    try doc.reloadFromDisk(assumeAppendOnly: true)
    #expect(!doc.hasChangedOnDisk())
    #expect(!doc.isModified)
    #expect(try doc.bytes(in: 0..<doc.count) == Array("one\ntwo\nthree\n".utf8))
    try doc.lineIndexer.run()
    #expect(try doc.lineSummary().lineCount == 4)
    #expect(try doc.offset(ofLine: 2) == 8)
}

@Test(arguments: [false, true]) func fileLockIsExclusive(inMemory: Bool) throws {
    let dir = TempDir()
    let path = dir.file("a", Array("abc".utf8))
    let first = try openDocument(path, inMemory: inMemory, lock: true)
    #expect(first.isLocked && first.isInMemory == inMemory)
    #expect(throws: RawEditError.self) { _ = try Document(path: path, options: .init(lock: true)) }
    // The lock survives saving and is released when the document goes away.
    first.insert([0x41], at: 1)
    try first.save()
    #expect(throws: RawEditError.self) { _ = try Document(path: path, options: .init(lock: true)) }
    first.insert([0x42], at: 0)
    try first.save(mode: .safeRewrite)
    #expect(throws: RawEditError.self) { _ = try Document(path: path, options: .init(lock: true)) }
    #expect(contents(path) == Array("BaAbc".utf8))
    // Reloading takes the lock again, on whatever the file is by then.
    try first.reloadFromDisk()
    #expect(first.isLocked && first.isInMemory == inMemory)
    #expect(throws: RawEditError.self) { _ = try Document(path: path, options: .init(lock: true)) }
}

@Test(arguments: [false, true]) func lockIsReleasedOnClose(inMemory: Bool) throws {
    let dir = TempDir()
    let path = dir.file("a", Array("abc".utf8))
    do {
        let first = try openDocument(path, inMemory: inMemory, lock: true)
        #expect(first.isLocked)
    }
    let second = try Document(path: path, options: .init(lock: true))
    #expect(second.isLocked)
}

@Test func foundationFileMatchesPosixFile() throws {
    let dir = TempDir()
    let path = dir.url.appendingPathComponent("f").path
    let file = try FoundationFile(path: path, mode: .create)
    let data = Array("0123456789".utf8)
    try data.withUnsafeBytes { try file.write(at: 0, from: $0) }
    try Array("XY".utf8).withUnsafeBytes { try file.write(at: 4, from: $0) }
    try file.truncate(to: 8)
    try file.sync()
    #expect(try file.size() == 8)
    var back = [UInt8](repeating: 0, count: 5)
    try back.withUnsafeMutableBytes { try file.read(at: 2, into: $0) }
    #expect(back == Array("23XY6".utf8))
    #expect(contents(path) == Array("0123XY67".utf8))
    #expect(throws: RawEditError.self) {
        try back.withUnsafeMutableBytes { try file.read(at: 6, into: $0) }
    }
}

@Test func linesAreKnownAsFarAsTheIndexHasReached() throws {
    let dir = TempDir()
    // 1000 lines of 10 bytes each.
    let bytes = Array((0..<1000).map { String(format: "line %04d", $0) + "\n" }.joined().utf8)
    let doc = try Document(path: dir.file("a", bytes), options: onDisk, tuning: smallTuning)
    #expect(try doc.line(at: 500) == nil)

    // Stop the background pass after about a third of the file.
    let indexer = doc.lineIndexer
    try indexer.run(bufferSize: 100) { indexed, _ in if indexed >= 3000 { indexer.cancel() } }
    let covered = indexer.indexedBytes
    #expect(covered >= 3000 && covered < 4000)
    #expect(try !doc.lineSummary().isComplete)

    #expect(try doc.line(at: 0) == 0)
    #expect(try doc.line(at: 2995) == 299)
    #expect(try doc.line(at: covered - 1) == (covered - 1) / 10)
    #expect(try doc.line(at: covered + 50) == nil)
    #expect(try doc.line(at: doc.count) == nil)
    #expect(try doc.offset(ofLine: 1) == 10)
    #expect(try doc.offset(ofLine: 250) == 2500)
    #expect(try doc.offset(ofLine: covered / 10 + 5) == nil)

    // The same holds after an edit inside the covered part.
    doc.insert([0x58, 0x0A], at: 1005)
    #expect(try doc.line(at: 1000) == 100)
    #expect(try doc.line(at: 1007) == 101)
    #expect(try doc.line(at: 2502) == 251)
    #expect(try doc.offset(ofLine: 251) == 2502)
    #expect(try doc.line(at: covered + 50) == nil)
}

@Test func lineFeedsAreFoundThroughTheIndexBeyondDirectReach() throws {
    let dir = TempDir()
    var rng = SplitMix(5)
    for round in 0..<30 {
        // Long stretches without line feeds, so most lookups have to go through the index.
        var bytes = [UInt8](repeating: 0x61, count: Int.random(in: 200...3000, using: &rng))
        for _ in 0..<Int.random(in: 0...6, using: &rng) { bytes[Int.random(in: 0..<bytes.count, using: &rng)] = 0x0A }
        let doc = try Document(path: dir.file("f\(round)", bytes), options: onDisk, tuning: smallTuning)
        var model = bytes
        func check(_ note: String, complete: Bool) throws {
            let snapshot = doc.snapshot()
            for _ in 0..<40 {
                let at = Int.random(in: 0...model.count, using: &rng)
                let reach = [0, 3, 50, 100_000].randomElement(using: &rng)!
                let next = model[at...].firstIndex(of: 0x0A)
                let previous = model[..<at].lastIndex(of: 0x0A)
                let forward = try snapshot.lineFeed(atOrAfter: at, directScan: reach)
                let backward = try snapshot.lineFeed(before: at, directScan: reach)
                if complete {
                    #expect(forward == next.map { .found($0) } ?? .none, "\(note) forward from \(at) reach \(reach)")
                    #expect(backward == previous.map { .found($0) } ?? .none, "\(note) backward from \(at) reach \(reach)")
                } else {
                    // Without a complete index the answer may be "unknown", but never wrong.
                    if forward != .unknown { #expect(forward == next.map { .found($0) } ?? .none, "\(note)") }
                    if backward != .unknown { #expect(backward == previous.map { .found($0) } ?? .none, "\(note)") }
                }
            }
        }
        if round % 3 == 0 {
            let indexer = doc.lineIndexer
            let stop = bytes.count / 2
            try indexer.run(bufferSize: 16) { indexed, _ in if indexed >= stop { indexer.cancel() } }
            try check("round \(round) partial", complete: false)
            continue
        }
        try doc.lineIndexer.run(bufferSize: 16)
        try check("round \(round)", complete: true)
        for _ in 0..<12 { randomEdit(doc, &model, &rng) }
        try check("round \(round) edited", complete: true)
    }
}

@Test func lineLookupBeyondADeletionThatTheIndexHasNotReached() throws {
    let dir = TempDir()
    var rng = SplitMix(11)
    let bytes = randomBytes(4000, &rng)
    let doc = try Document(path: dir.file("a", bytes), options: onDisk, tuning: smallTuning)
    // The indexer stops after its first 1000 bytes.
    let indexer = doc.lineIndexer
    _ = try indexer.run(bufferSize: 1000) { _, _ in indexer.cancel() }
    #expect(indexer.indexedBytes == 1000)
    // What follows the deletion begins beyond the indexed part.
    doc.delete(500..<3000)
    #expect(try doc.offset(ofLine: 100_000) == nil)
    let known = lineStarts(Array(bytes[0..<500]))
    #expect(try doc.offset(ofLine: known.count - 1) == known[known.count - 1])
}

@Test(arguments: [false, true]) func savingOverAFileThatWasReplacedWritesTheWholeDocument(inMemory: Bool) throws {
    let dir = TempDir()
    let path = dir.file("a", Array("0123456789".utf8))
    let doc = try openDocument(path, inMemory: inMemory)
    doc.overwrite(at: 0, with: Array("X".utf8))
    #expect(doc.savePlan().strategy == .patchInPlace)

    // Another program puts a different file in its place (as most editors save).
    #expect(rename(dir.file("b", Array("abcdefghijKLMNOP".utf8)), path) == 0)
    #expect(doc.hasChangedOnDisk())
    #expect(throws: RawEditError.self) { try doc.save() }
    #expect(doc.savePlan().strategy == .rewrite)
    try doc.save(ignoringExternalChanges: true)
    #expect(contents(path) == Array("X123456789".utf8))
    #expect(try doc.bytes(in: 0..<doc.count) == Array("X123456789".utf8))
    #expect(!doc.isModified)

    // From here on it is the document's own file again.
    doc.overwrite(at: 9, with: Array("Y".utf8))
    #expect(try doc.save().strategy == .patchInPlace)
    #expect(contents(path) == Array("X12345678Y".utf8))
}

@Test(arguments: [false, true]) func savingAfterTheFileWasDeletedWritesItAgain(inMemory: Bool) throws {
    let dir = TempDir()
    let path = dir.file("a", Array("0123456789".utf8))
    let doc = try openDocument(path, inMemory: inMemory)
    doc.overwrite(at: 0, with: Array("X".utf8))
    try FileManager.default.removeItem(atPath: path)
    #expect(throws: RawEditError.self) { try doc.save() }
    try doc.save(ignoringExternalChanges: true)
    #expect(contents(path) == Array("X123456789".utf8))
    #expect(!doc.hasChangedOnDisk())
}

@Test(arguments: [false, true]) func rewritingThroughASymbolicLinkKeepsTheLink(inMemory: Bool) throws {
    let dir = TempDir()
    let real = dir.file("real", Array("0123456789".utf8))
    let link = dir.url.appendingPathComponent("link").path
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)
    let doc = try openDocument(link, inMemory: inMemory)
    doc.insert(Array("X".utf8), at: 0)
    #expect(try doc.save(mode: .safeRewrite).strategy == .rewrite)
    let type = (try FileManager.default.attributesOfItem(atPath: link))[.type] as? FileAttributeType
    #expect(type == .typeSymbolicLink)
    #expect(contents(real) == Array("X0123456789".utf8))
    #expect(doc.path == link)
    #expect(!doc.hasChangedOnDisk())
    // And it goes on as that file.
    doc.overwrite(at: 0, with: Array("Y".utf8))
    #expect(try doc.save().strategy == .patchInPlace)
    #expect(contents(real) == Array("Y0123456789".utf8))
}

@Test(arguments: [false, true]) func lockCanBeTakenAndGivenUpWhileOpen(inMemory: Bool) throws {
    let dir = TempDir()
    let path = dir.file("a", Array("abc".utf8))
    let first = try openDocument(path, inMemory: inMemory, lock: false)
    #expect(!first.isLocked && first.isInMemory == inMemory)
    try first.setLocked(true)
    #expect(first.isLocked)
    #expect(throws: RawEditError.self) { _ = try Document(path: path, options: .init(lock: true)) }

    // Somebody else has it: asking for it fails and changes nothing.
    let second = try openDocument(path, inMemory: inMemory, lock: false)
    #expect(throws: RawEditError.self) { try second.setLocked(true) }
    #expect(!second.isLocked)
    try first.setLocked(false)
    #expect(!first.isLocked)
    try second.setLocked(true)
    #expect(second.isLocked)
    // It stays through a save.
    second.insert([0x41], at: 0)
    try second.save(mode: .safeRewrite)
    #expect(second.isLocked)
    #expect(throws: RawEditError.self) { _ = try Document(path: path, options: .init(lock: true)) }

    // A document without a file yet takes the lock when it is first saved.
    let newPath = dir.url.appendingPathComponent("new").path
    let fresh = Document(newFileAt: newPath)
    try fresh.setLocked(true)
    fresh.insert([0x42], at: 0)
    try fresh.save()
    #expect(fresh.isLocked)
    #expect(throws: RawEditError.self) { _ = try Document(path: newPath, options: .init(lock: true)) }
}
