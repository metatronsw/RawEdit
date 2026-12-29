import Foundation

/// Size and modification time of the file as we last saw it.
struct FileStamp: Equatable {
    var size: Int
    var modified: Date?

    static func read(_ path: String) -> FileStamp? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        return FileStamp(
            size: (attributes[.size] as? NSNumber)?.intValue ?? -1,
            modified: attributes[.modificationDate] as? Date)
    }
}

/// How to undo one edit: replace [offset, offset + insertedLength) with `removed`.
/// Reverting a record yields the record that redoes it.
struct EditRecord {
    var offset: Int
    var insertedLength: Int
    var removed: [Piece]
}

/// An editable sequence of bytes backed by a file. A large file is never loaded
/// into memory; a small one (see `Options.memoryLimit`) is read once when it is
/// opened and the document then no longer depends on the file ("memory mode").
///
/// Not thread-safe: use it from one thread (or actor). For background work take a
/// `snapshot()`, and run `lineIndexer` on a background thread.
public final class Document {
    public struct Options: Sendable {
        /// Whether an opened file is read into memory as a whole.
        public enum Memory: Sendable {
            /// Files up to `memoryLimit` bytes are.
            case automatic
            case always
            case never
        }

        /// Hold an exclusive advisory lock on the file while it is open.
        public var lock: Bool
        public var memory: Memory
        /// The largest file, in bytes, that `.automatic` reads into memory.
        public var memoryLimit: Int
        /// Every edit is written at once to a journal beside the file, so that
        /// unsaved edits survive a crash and an interrupted save can be finished.
        public var journal: Bool

        public init(
            lock: Bool = false, memory: Memory = .automatic, memoryLimit: Int = Document.defaultMemoryLimit,
            journal: Bool = false
        ) {
            self.lock = lock
            self.memory = memory
            self.memoryLimit = memoryLimit
            self.journal = journal
        }

        func loadsIntoMemory(size: Int) -> Bool {
            switch memory {
            case .automatic: return size <= memoryLimit
            case .always: return true
            case .never: return false
            }
        }
    }

    /// Files up to this size are edited in memory unless asked otherwise: 10 MiB.
    public static let defaultMemoryLimit = 10 << 20

    /// What a document in memory knows about its file.
    struct DiskCopy {
        /// Which file was read or written; nil if it cannot be told on this platform.
        var identity: FileIdentity?
        /// The file is closed once it is in memory; it stays open only to hold a lock.
        var lockFile: (any RandomAccessFile)?
    }

    struct Tuning {
        var lineChunkShift = 16
        var ioBufferSize = 1 << 20
        /// Largest amount of overwritten data kept in memory so undo survives a save.
        var undoKeepLimit = 256 << 20
        /// A protected save moves data in steps of this size; each step goes through the journal.
        var journalBatchSize = 8 << 20
        /// The most separate runs of data in one such step.
        var journalMaxEntries = 4096
        /// Where journals go when they cannot be written beside the file; nil = the usual place.
        var journalDirectory: String?
        /// Stands between the document and the files it writes (tests: failures on demand).
        var wrapFile: (@Sendable (any RandomAccessFile) -> any RandomAccessFile)?
    }

    var table = PieceTable()
    var original: any ByteSource
    var add = AppendBuffer()
    /// Line indexes of [original, add].
    var indexes: [NewlineIndex]
    let tuning: Tuning
    public private(set) var options: Options
    /// Set while `original` is a copy in memory of the file at `path`.
    var diskCopy: DiskCopy?

    public internal(set) var path: String?
    /// Drives the line index of the file; run it in the background. Replaced after a
    /// save or reload, so always fetch it from the document.
    public internal(set) var lineIndexer: LineIndexer
    public internal(set) var isLocked = false
    /// Increases on every content change (edit, undo, redo, reload).
    public internal(set) var version = 0
	/// Increases when the content changes; unlike `version`, not when a save only
	/// moves where the same content is kept.
	public private(set) var contentVersion = 0
	/// What a snapshot is good for: as long as this is the same, one taken earlier still
	/// shows the content. A save changes it too if it may rewrite the file that the
	/// snapshot reads from, but not where the content is in memory.
	public private(set) var snapshotVersion = 0
    var stamp: FileStamp?

    var undoStack: [[EditRecord]] = []
    var redoStack: [[EditRecord]] = []
    private(set) var groupDepth = 0
    private var openGroup: [EditRecord] = []
    var journal = JournalState()
    /// Undo depth that matches the content on disk; nil when that state can no longer be reached.
    var savedDepth: Int? = 0

    /// lineCum[i] = line feeds in pieces[0..<i], for as many pieces as are known so far.
    private var lineCum: [Int] = [0]

    var sources: [any ByteSource] { [original, add] }

    // MARK: Opening

    init(source: any ByteSource, path: String?, options: Options = Options(), tuning: Tuning) {
        original = source
        self.path = path
        self.options = options
        self.tuning = tuning
        let originalIndex = NewlineIndex(source: source, shift: tuning.lineChunkShift)
        indexes = [originalIndex, NewlineIndex(source: add, shift: tuning.lineChunkShift)]
        lineIndexer = LineIndexer(index: originalIndex)
        if source.count > 0 {
            table = PieceTable([Piece(source: 0, offset: 0, length: source.count)])
        }
        if let path { stamp = FileStamp.read(path) }
        journal.enabled = options.journal
    }

    deinit { closeJournal() }

    /// New, empty, unnamed document.
    public convenience init(options: Options = Options()) {
        self.init(source: MemorySource([]), path: nil, options: options, tuning: Tuning())
    }

    /// Empty document that will be written to `path` on its first save. Nothing is created until then.
    public convenience init(newFileAt path: String, options: Options = Options()) {
        self.init(source: MemorySource([]), path: path, options: options, tuning: Tuning())
    }

    /// Document over bytes in memory (no file). Lines are indexed right away.
    public convenience init(bytes: [UInt8]) {
        self.init(source: MemorySource(bytes), path: nil, tuning: Tuning())
        _ = try? lineIndexer.run()
    }

	/// Content that the program around the document keeps, with an edit journal at
	/// `journalPath`: unsaved edits survive a crash. `name` tells the program's texts
	/// apart; after a crash, give the same name and the same bytes to get the edits
	/// back (see `foundJournal`). Each time the program has stored the content, say so
	/// with `markSaved`: the journal then starts afresh.
	public convenience init(bytes: [UInt8], journalPath: String, name: String) {
		self.init(
			source: MemorySource(bytes), path: nil, options: Options(memory: .always, journal: true), tuning: Tuning())
		_ = try? lineIndexer.run()
		journal.hosted = HostedContent(journalPath: journalPath, name: name, content: bytes)
		lookForJournal()
	}

    /// Opens a file. A file that goes into memory (see `Options`) is read now and
    /// its lines are indexed; of any other nothing is read yet, so this is instant
    /// for any file size.
    public convenience init(path: String, options: Options = Options()) throws {
        try self.init(path: path, options: options, tuning: Tuning())
    }

    convenience init(path: String, options: Options = Options(), tuning: Tuning) throws {
        let before = FileStamp.read(path)
        let file = try FileSource(path: path)
        if options.lock, !file.file.tryLock() { throw RawEditError.fileLocked(path: path) }
        let loaded = try Document.load(file, options: options, locked: options.lock)
        self.init(source: loaded.source, path: path, options: options, tuning: tuning)
        isLocked = options.lock
        adopt(loaded, stampBefore: before)
        lookForJournal()
    }

    /// True when the content is held in memory and the file on disk is not read
    /// any more: a small file, or a document that has no file yet.
    public var isInMemory: Bool { !(original is FileSource) }

    /// The open file that holds the lock, if there is one.
    var heldFile: (any RandomAccessFile)? { (original as? FileSource)?.file ?? diskCopy?.lockFile }

    typealias Loaded = (source: any ByteSource, copy: DiskCopy?)

    /// Decides where source 0 lives: the open file itself, or a copy of it in memory.
    static func load(_ file: FileSource, options: Options, locked: Bool) throws -> Loaded {
        guard options.loadsIntoMemory(size: file.count) else { return (file, nil) }
        let bytes = try file.bytes(in: 0..<file.count)
        return (MemorySource(bytes), DiskCopy(identity: file.file.identity(), lockFile: locked ? file.file : nil))
    }

    /// Call after `loaded.source` became source 0. `stampBefore` is the file's stamp
    /// from before it was read, so a change made while reading is noticed later.
    func adopt(_ loaded: Loaded, stampBefore: FileStamp?) {
        diskCopy = loaded.copy
        guard loaded.copy != nil else { return }
        if let stampBefore { stamp = stampBefore }
        // Everything is at hand: no background pass, no line numbers that are not known yet.
        _ = try? lineIndexer.run()
    }

    /// Takes or gives up the exclusive lock on the file while the document is open.
    /// A document without a file yet takes the lock when it is first saved.
    public func setLocked(_ locked: Bool) throws {
        guard locked != isLocked else { return }
        if let source = original as? FileSource {
            if locked {
                guard source.file.tryLock() else { throw RawEditError.fileLocked(path: source.path) }
            } else {
                source.file.unlock()
            }
        } else if var copy = diskCopy, let path {
            // In memory the file is closed: it is opened again only to hold the lock.
            if locked {
                let file = try openFile(path: path, mode: .read)
                guard file.tryLock() else { throw RawEditError.fileLocked(path: path) }
                copy.lockFile = file
            } else {
                copy.lockFile?.unlock()
                copy.lockFile = nil
            }
            diskCopy = copy
        }
        isLocked = locked
    }

    /// Changes what decides whether a file goes into memory. It counts the next
    /// time the file is opened or reloaded: the open document stays where it is.
    public func setMemory(_ memory: Options.Memory, limit: Int? = nil) {
        options.memory = memory
        if let limit, limit > 0 { options.memoryLimit = limit }
    }

    // MARK: Reading

    public var count: Int { table.count }

    /// Number of pieces the document currently consists of (diagnostics).
    public var pieceCount: Int { table.pieces.count }

    /// Frozen view for background reading, searching or exporting.
    public func snapshot() -> DocumentSnapshot {
        DocumentSnapshot(table: table, sources: sources, indexes: indexes)
    }

    public func read(_ range: Range<Int>, into buffer: UnsafeMutableRawBufferPointer) throws {
        try snapshot().read(range, into: buffer)
    }

    public func bytes(in range: Range<Int>) throws -> [UInt8] {
        try snapshot().bytes(in: range)
    }

    // MARK: Editing

    /// Puts bytes at the end of the add buffer, without telling the journal.
    func appendToAdd(_ bytes: [UInt8]) -> (range: Range<Int>, newlines: Int) {
        let range = add.append(bytes)
        let newlines = bytes.withUnsafeBytes { buffer -> Int in
            indexes[1].feed(buffer)
            return countNewlines(buffer)
        }
        return (range, newlines)
    }

    func addPiece(_ bytes: [UInt8]) -> Piece {
        // First: a journal that starts now must see the add buffer as it was.
        let journaled = journalWriter() != nil
        let (range, newlines) = appendToAdd(bytes)
        if journaled { journalAdd(bytes) }
        return Piece(source: 1, offset: range.lowerBound, length: range.count, newlines: newlines)
    }

    /// The single mutation primitive; everything else is built on it.
    func apply(_ range: Range<Int>, _ new: [Piece]) -> EditRecord {
        let removed = table.splice(range, with: new)
        lineCum = [0]
        version += 1
		contentVersion += 1
		snapshotVersion += 1
        return EditRecord(
            offset: range.lowerBound,
            insertedLength: new.reduce(0) { $0 + $1.length },
            removed: removed)
    }

    func record(_ edit: EditRecord, coalesce: Bool = false) {
        if groupDepth > 0 {
            openGroup.append(edit)
        } else {
            commit([edit], coalesce: coalesce)
        }
    }

    private func commit(_ group: [EditRecord], coalesce: Bool) {
        redoStack.removeAll()
        if let saved = savedDepth, saved > undoStack.count { savedDepth = nil }
        if coalesce, !undoStack.isEmpty {
            if savedDepth == undoStack.count { savedDepth = nil }
            undoStack[undoStack.count - 1].append(contentsOf: group)
        } else {
            undoStack.append(group)
        }
    }

    /// Replaces `range` with `bytes`. Covers insert (empty range), delete (empty bytes) and overwrite.
    /// With `coalesce` the edit joins the previous undo step (used for runs of typing).
    public func replace(_ range: Range<Int>, with bytes: [UInt8], coalesce: Bool = false) {
        precondition(range.lowerBound >= 0 && range.upperBound <= count, "range out of bounds")
        if range.isEmpty && bytes.isEmpty { return }
        _ = journalWriter()
        let new = bytes.isEmpty ? [] : [addPiece(bytes)]
        journalEdit(offset: range.lowerBound, removed: range.count, pieces: new, coalesce: coalesce)
        record(apply(range, new), coalesce: coalesce)
        journalFlush()
    }

    public func insert(_ bytes: [UInt8], at offset: Int) {
        replace(offset..<offset, with: bytes)
    }

    public func delete(_ range: Range<Int>) {
        replace(range, with: [])
    }

    /// Overwrites bytes starting at `offset`; past the end of the document it appends.
    public func overwrite(at offset: Int, with bytes: [UInt8]) {
        replace(offset..<min(offset + bytes.count, count), with: bytes)
    }

    /// Replaces many ranges with the same bytes in one pass and one undo step.
    /// `ranges` must be sorted and must not overlap.
    public func replace(ranges: [Range<Int>], with bytes: [UInt8]) {
        guard !ranges.isEmpty else { return }
        _ = journalWriter()
        let replacement = bytes.isEmpty ? nil : addPiece(bytes)
        journalRanges(ranges, replacement: replacement)
        replaceRanges(ranges, replacement: replacement)
        journalFlush()
    }

	/// The same with other bytes for each range: `bytes` holds them all, one after the
	/// other, and `ends` tells where each of them ends in there.
	public func replace(ranges: [Range<Int>], with bytes: [UInt8], ends: [Int]) {
		precondition(ranges.count == ends.count && (ends.last ?? 0) == bytes.count)
		guard let first = ranges.first, let last = ranges.last else { return }
		_ = journalWriter()
		let all = bytes.isEmpty ? nil : addPiece(bytes)
		var new: [Piece] = []
		var position = first.lowerBound
		var used = 0
		for (range, end) in zip(ranges, ends) {
			precondition(range.lowerBound >= position && range.upperBound <= count, "ranges must be sorted and disjoint")
			if range.lowerBound > position { new.append(contentsOf: table.slices(in: position..<range.lowerBound)) }
			if let all, end > used { new.append(Piece(source: all.source, offset: all.offset + used, length: end - used)) }
			used = end
			position = range.upperBound
		}
		let whole = first.lowerBound..<last.upperBound
		journalEdit(offset: whole.lowerBound, removed: whole.count, pieces: new, coalesce: false)
		record(apply(whole, new))
		journalFlush()
	}

    func replaceRanges(_ ranges: [Range<Int>], replacement: Piece?) {
        guard let first = ranges.first, let last = ranges.last else { return }
        var new: [Piece] = []
        var position = first.lowerBound
        for range in ranges {
            precondition(range.lowerBound >= position && range.upperBound <= count, "ranges must be sorted and disjoint")
            if range.lowerBound > position {
                new.append(contentsOf: table.slices(in: position..<range.lowerBound))
            }
            if let replacement { new.append(replacement) }
            position = range.upperBound
        }
        record(apply(first.lowerBound..<last.upperBound, new))
    }

    // MARK: Undo

    public struct UndoResult: Sendable {
        /// Lowest offset whose content changed.
        public var lowestOffset: Int
        /// The range that now holds the restored content of the last reverted edit.
        public var affected: Range<Int>
        /// The smallest range that now holds everything that changed (what was restored
        /// and whatever lies between the places it was restored to).
        public var changed: Range<Int>
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    /// True when the content differs from what is on disk.
    public var isModified: Bool { savedDepth != undoStack.count }

    /// Makes all edits performed inside `body` a single undo step.
    public func groupingUndo<T>(_ body: () throws -> T) rethrows -> T {
        beginGroup()
        defer { endGroup() }
        return try body()
    }

    func beginGroup() {
        if groupDepth == 0 { journalGroup(begin: true) }
        groupDepth += 1
    }

    func endGroup() {
        groupDepth -= 1
        guard groupDepth == 0 else { return }
        if !openGroup.isEmpty {
            let group = openGroup
            openGroup = []
            commit(group, coalesce: false)
        }
        journalGroup(begin: false)
        journalFlush()
    }

    private func revert(_ group: [EditRecord]) -> (inverse: [EditRecord], result: UndoResult) {
        var inverse: [EditRecord] = []
        var lowest = Int.max
        var affected = 0..<0
        var changed: Range<Int>?
        for edit in group.reversed() {
            let restoredLength = edit.removed.reduce(0) { $0 + $1.length }
            // Follow the changed range through this replacement of `insertedLength`
            // bytes at `offset` by `restoredLength` bytes.
            let newEnd = edit.offset + restoredLength
            if let range = changed {
                let oldEnd = edit.offset + edit.insertedLength
                let upper =
                    range.upperBound >= oldEnd
                    ? range.upperBound + restoredLength - edit.insertedLength
                    : (range.upperBound <= edit.offset ? range.upperBound : newEnd)
                changed = min(range.lowerBound, edit.offset)..<max(upper, newEnd)
            } else {
                changed = edit.offset..<newEnd
            }
            inverse.append(apply(edit.offset..<edit.offset + edit.insertedLength, edit.removed))
            lowest = min(lowest, edit.offset)
            affected = edit.offset..<edit.offset + restoredLength
        }
        return (inverse, UndoResult(lowestOffset: lowest, affected: affected, changed: changed ?? affected))
    }

    @discardableResult
    public func undo() -> UndoResult? {
        guard groupDepth == 0, let group = undoStack.popLast() else { return nil }
        journalRevert(JournalRecord.undo, group)
        let (inverse, result) = revert(group)
        redoStack.append(inverse)
        journalFlush()
        return result
    }

    @discardableResult
    public func redo() -> UndoResult? {
        guard groupDepth == 0, let group = redoStack.popLast() else { return nil }
        journalRevert(JournalRecord.redo, group)
        let (inverse, result) = revert(group)
        undoStack.append(inverse)
        journalFlush()
        return result
    }

    func clearUndo() {
        undoStack.removeAll()
        redoStack.removeAll()
        savedDepth = 0
    }

    // MARK: Lines

    public struct LineSummary: Sendable {
        /// Lines in the part of the document indexed so far (line feeds + 1).
        public var lineCount: Int
        /// How many bytes from the start that part covers.
        public var coveredBytes: Int
        public var isComplete: Bool
    }

    func invalidateLines() { lineCum = [0] }

    private func ensureLines() throws {
        while lineCum.count - 1 < table.pieces.count {
            let i = lineCum.count - 1
            let piece = table.pieces[i]
            var n = piece.newlines
            if n < 0 {
                guard let counted = try indexes[piece.source].count(in: piece.sourceRange) else { return }
                n = counted
                table.setNewlines(counted, at: i)
            }
            lineCum.append(lineCum[i] + n)
        }
    }

    public func lineSummary() throws -> LineSummary {
        try ensureLines()
        let known = lineCum.count - 1
        return LineSummary(
            lineCount: lineCum[known] + 1,
            coveredBytes: table.starts[known],
            isComplete: known == table.pieces.count)
    }

    /// Offset where the 0-based `line` starts; nil if it does not exist or is not indexed yet.
    public func offset(ofLine line: Int) throws -> Int? {
        guard line >= 0 else { return nil }
        if line == 0 { return 0 }
        try ensureLines()
        let target = line - 1
        let known = lineCum.count - 1
        guard target < lineCum[known] else {
            // Past the fully counted pieces: the line may still lie in the part of the
            // next piece that the background indexer has already covered.
            guard known < table.pieces.count else { return nil }
            let piece = table.pieces[known]
            let index = indexes[piece.source]
            // (After a deletion the next piece can begin beyond what the indexer has covered.)
            let coveredEnd = min(piece.offset + piece.length, index.indexedLength)
            guard coveredEnd > piece.offset,
                let found = try index.offsetOfNewline(target - lineCum[known], in: piece.offset..<coveredEnd)
            else { return nil }
            return table.starts[known] + (found - piece.offset) + 1
        }
        var low = 0
        var high = lineCum.count - 2
        while low < high {
            let mid = (low + high) >> 1
            if lineCum[mid + 1] > target { high = mid } else { low = mid + 1 }
        }
        let piece = table.pieces[low]
        guard let found = try indexes[piece.source].offsetOfNewline(target - lineCum[low], in: piece.sourceRange)
        else { return nil }
        return table.starts[low] + (found - piece.offset) + 1
    }

    /// 0-based number of the line containing `offset`; nil if the index has not reached it yet.
    public func line(at offset: Int) throws -> Int? {
        precondition(offset >= 0 && offset <= count, "offset out of bounds")
        try ensureLines()
        let known = lineCum.count - 1
        if offset == count {
            return known == table.pieces.count ? lineCum[known] : nil
        }
        let i = table.pieceIndex(containing: offset)
        // A piece that is not counted to its end yet still answers for the part the
        // background indexer has covered (`count(in:)` returns nil beyond that).
        guard i <= known else { return nil }
        let piece = table.pieces[i]
        let inner = offset - table.starts[i]
        guard let counted = try indexes[piece.source].count(in: piece.offset..<piece.offset + inner) else { return nil }
        return lineCum[i] + counted
    }

    // MARK: Changes made by other programs

    /// True if the file's size or modification time differs from what we opened or last saved.
    public func hasChangedOnDisk() -> Bool {
        guard let path else { return false }
        return FileStamp.read(path) != stamp
    }

    /// Current size of the file on disk, if it exists.
    public func sizeOnDisk() -> Int? {
        guard let path else { return nil }
        return FileStamp.read(path)?.size
    }

    /// Drops all edits and undo history and shows the file as it is on disk now.
    /// Its size now decides again whether it goes into memory.
    /// With `assumeAppendOnly` (log following) a file that only grew keeps its line index.
    public func reloadFromDisk(assumeAppendOnly: Bool = false) throws {
        guard let path else { throw RawEditError.noPath }
        let oldIndex = indexes[0]
        let before = FileStamp.read(path)
        // Opened first: if the file is gone, the document (and its lock) stays as it is.
        let file = try FileSource(path: path)
        let held = heldFile
        held?.unlock()
        let loaded: Loaded
        do {
            if isLocked, !file.file.tryLock() { throw RawEditError.fileLocked(path: path) }
            loaded = try Document.load(file, options: options, locked: isLocked)
        } catch {
            if isLocked {
                file.file.unlock()
                _ = held?.tryLock()
            }
            throw error
        }
        lineIndexer.cancel()
        let source = loaded.source
        let index: NewlineIndex
        if assumeAppendOnly, source.count >= original.count {
            index = NewlineIndex(source: source, continuing: oldIndex)
        } else {
            index = NewlineIndex(source: source, shift: tuning.lineChunkShift)
        }
        rebase(onto: source, index: index, keepUndo: false)
		contentVersion += 1
		snapshotVersion += 1
        adopt(loaded, stampBefore: before)
    }

    /// Points the document at `source`, whose content must equal the current document content
    /// (after a save) or replace it (after a reload).
    func rebase(onto source: any ByteSource, index: NewlineIndex, keepUndo: Bool) {
		if original is FileSource { snapshotVersion += 1 }
        original = source
        if !keepUndo {
            add = AppendBuffer()
            indexes = [index, NewlineIndex(source: add, shift: tuning.lineChunkShift)]
            clearUndo()
        } else {
            indexes[0] = index
            savedDepth = undoStack.count
        }
        journalEpochEnded(keepsAddBuffer: keepUndo)
        table = source.count > 0 ? PieceTable([Piece(source: 0, offset: 0, length: source.count)]) : PieceTable()
        lineIndexer = LineIndexer(index: index)
        invalidateLines()
        version += 1
        if let path { stamp = FileStamp.read(path) }
    }
}
