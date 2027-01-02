/// An editable sequence of bytes with its undo history and line numbers: what every document
/// is, wherever its bytes come from. This knows nothing of files, saving and journals; the
/// `Document` of RawEditCore adds those. It needs nothing but the standard library, so it also
/// runs in a browser.
///
/// Not thread-safe: use it from one thread (or actor). For background work take a
/// `snapshot()`, and run `lineIndexer` on a background thread.
open class TextBuffer {
	/// One step of the undo history.
	package struct UndoStep {
		package var edits: [EditRecord]
		/// What has come in from outside since the step was made (for the topmost step: up to
		/// now; for the others: up to the step above it).
		var outside: Delta<InsertedLength>?

		package init(edits: [EditRecord]) { self.edits = edits }

		package var hasOutside: Bool { outside != nil }

		mutating func meet(_ change: Delta<InsertedLength>) {
			guard !change.isEmpty else { return }
			outside = outside?.then(change) ?? change
		}
	}

    package var table = PieceTable()
    package var original: any ByteSource
    package var add = AppendBuffer()
    /// Line indexes of [original, add].
    package var indexes: [NewlineIndex]
	/// The size of the stretches that a line index counts, as a power of two.
	package let lineChunkShift: Int
	/// Hears of every edit before it is made, in order; it must live as long as the buffer.
	package unowned(unsafe) var recorder: (any EditRecorder)?

    /// Drives the line index of the original content; run it in the background. Replaced after
    /// a save or reload, so always fetch it from here.
    public package(set) var lineIndexer: LineIndexer
    /// Increases on every content change (edit, undo, redo, reload).
    public package(set) var version = 0
	/// Increases when the content changes; unlike `version`, not when a save only
	/// moves where the same content is kept.
	public package(set) var contentVersion = 0
	/// What a snapshot is good for: as long as this is the same, one taken earlier still
	/// shows the content. A save changes it too if it may rewrite the file that the
	/// snapshot reads from, but not where the content is in memory.
	public package(set) var snapshotVersion = 0

    package var undoStack: [UndoStep] = []
    package var redoStack: [UndoStep] = []
    package private(set) var groupDepth = 0
    private var openGroup: [EditRecord] = []
    /// Undo depth that matches what was saved last; nil when that state can no longer be reached.
    package var savedDepth: Int? = 0
	/// What is to be sent to others; nil if nobody asks for it.
	package var outgoing: Outgoing?

    /// lineCum[i] = line feeds in pieces[0..<i], for as many pieces as are known so far.
    private var lineCum: [Int] = [0]

    package var sources: [any ByteSource] { [original, add] }

	package init(source: any ByteSource, lineChunkShift: Int = 16) {
        original = source
		self.lineChunkShift = lineChunkShift
        let originalIndex = NewlineIndex(source: source, shift: lineChunkShift)
        indexes = [originalIndex, NewlineIndex(source: add, shift: lineChunkShift)]
        lineIndexer = LineIndexer(index: originalIndex)
        if source.count > 0 {
            table = PieceTable([Piece(source: 0, offset: 0, length: source.count)])
        }
    }

    /// Text over bytes in memory. Lines are indexed right away.
	public convenience init(bytes: [UInt8]) {
		self.init(source: MemorySource(bytes))
		_ = try? lineIndexer.run()
	}

	/// Puts `source` in the place of the original content. It must equal the present content
	/// (after a save) or replace it (after a reload).
	package func replaceOriginal(with source: any ByteSource, index: NewlineIndex, keepUndo: Bool) {
        original = source
        if !keepUndo {
            add = AppendBuffer()
            indexes = [index, NewlineIndex(source: add, shift: lineChunkShift)]
            clearUndo()
        } else {
            indexes[0] = index
            savedDepth = undoStack.count
        }
        table = source.count > 0 ? PieceTable([Piece(source: 0, offset: 0, length: source.count)]) : PieceTable()
        lineIndexer = LineIndexer(index: index)
        invalidateLines()
        version += 1
	}

    // MARK: Reading

    public var count: Int { table.count }

    /// Number of pieces the document currently consists of (diagnostics).
    public var pieceCount: Int { table.pieces.count }

    /// Frozen view for background reading, searching or exporting.
    public func snapshot() -> TextSnapshot {
        TextSnapshot(table: table, sources: sources, indexes: indexes)
    }

    public func read(_ range: Range<Int>, into buffer: UnsafeMutableRawBufferPointer) throws {
        try snapshot().read(range, into: buffer)
    }

    public func bytes(in range: Range<Int>) throws -> [UInt8] {
        try snapshot().bytes(in: range)
    }

    // MARK: Editing

    /// Puts bytes at the end of the add buffer, without telling the recorder.
    package func appendToAdd(_ bytes: [UInt8]) -> (range: Range<Int>, newlines: Int) {
        let range = add.append(bytes)
        let newlines = bytes.withUnsafeBytes { buffer -> Int in
            indexes[1].feed(buffer)
            return countNewlines(buffer)
        }
        return (range, newlines)
    }

    package func addPiece(_ bytes: [UInt8]) -> Piece {
        // First: a journal that starts now must see the add buffer as it was.
        let journaled = recorder?.willEdit() ?? false
        let (range, newlines) = appendToAdd(bytes)
        if journaled { recorder?.didAdd(bytes) }
        return Piece(source: 1, offset: range.lowerBound, length: range.count, newlines: newlines)
    }

    /// The single mutation primitive; everything else is built on it. `cuts` tells which parts
    /// of a longer stretch stay as they are.
    func apply(_ range: Range<Int>, _ new: [Piece], cuts: Cuts? = nil) -> EditRecord {
        let removed = table.splice(range, with: new)
        lineCum = [0]
        version += 1
		contentVersion += 1
		snapshotVersion += 1
        var record = EditRecord(
            offset: range.lowerBound,
            insertedLength: new.reduce(0) { $0 + $1.length },
            removed: removed)
		record.cuts = cuts
		return record
    }

	/// An edit that is made here (not one from outside): goes to the others too.
	private func edit(_ range: Range<Int>, _ new: [Piece], cuts: Cuts? = nil) -> EditRecord {
		let record = apply(range, new, cuts: cuts)
		if outgoing != nil { collect(record, new) }
		return record
	}

	/// For edits read back from a journal. `isExact`: it says what stayed, if anything did.
	package func editAsRead(_ range: Range<Int>, _ new: [Piece], cuts: Cuts?, isExact: Bool) -> EditRecord {
		edit(range, new, cuts: isExact ? cuts : Cuts(from: table.slices(in: range), to: new))
	}

	package func record(_ edit: EditRecord, coalesce: Bool = false) {
        if groupDepth > 0 {
            openGroup.append(edit)
        } else {
            commit([edit], coalesce: coalesce)
        }
    }

    private func commit(_ group: [EditRecord], coalesce: Bool) {
        redoStack.removeAll()
        if let saved = savedDepth, saved > undoStack.count { savedDepth = nil }
		// After a change from outside a new step begins.
        if coalesce, let last = undoStack.last, last.outside == nil {
            if savedDepth == undoStack.count { savedDepth = nil }
            undoStack[undoStack.count - 1].edits.append(contentsOf: group)
        } else {
            undoStack.append(UndoStep(edits: group))
        }
    }

    /// Replaces `range` with `bytes`. Covers insert (empty range), delete (empty bytes) and overwrite.
    /// With `coalesce` the edit joins the previous undo step (used for runs of typing).
    public func replace(_ range: Range<Int>, with bytes: [UInt8], coalesce: Bool = false) {
        precondition(range.lowerBound >= 0 && range.upperBound <= count, "range out of bounds")
        if range.isEmpty && bytes.isEmpty { return }
        _ = recorder?.willEdit()
        let new = bytes.isEmpty ? [] : [addPiece(bytes)]
        recorder?.willReplace(range, with: new, coalesce: coalesce, cuts: nil)
        record(edit(range, new), coalesce: coalesce)
        recorder?.didEdit()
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
        _ = recorder?.willEdit()
        let replacement = bytes.isEmpty ? nil : addPiece(bytes)
        recorder?.willReplace(ranges, with: replacement)
        replaceRanges(ranges, replacement: replacement)
        recorder?.didEdit()
    }

	/// The same with other bytes for each range: `bytes` holds them all, one after the
	/// other, and `ends` tells where each of them ends in there.
	/// With `coalesce` it joins the previous undo step.
	public func replace(ranges: [Range<Int>], with bytes: [UInt8], ends: [Int], coalesce: Bool = false) {
		precondition(ranges.count == ends.count && (ends.last ?? 0) == bytes.count)
		replace(ranges, bytes, ends: ends, coalesce: coalesce)
	}

	/// The same bytes for each range, for typing at many places: what is typed next there goes on in the same pieces.
	public func replace(ranges: [Range<Int>], withEach bytes: [UInt8], coalesce: Bool = false) {
		replace(ranges, bytes, ends: nil, coalesce: coalesce)
	}

	private func replace(_ ranges: [Range<Int>], _ bytes: [UInt8], ends: [Int]?, coalesce: Bool) {
		guard let first = ranges.first, let last = ranges.last else { return }
		_ = recorder?.willEdit()
		let all = bytes.isEmpty ? nil : addPiece(bytes)
		var new: [Piece] = []
		var position = first.lowerBound
		var used = 0
		var cuts = Cuts()
		for (index, range) in ranges.enumerated() {
			if ends == nil { used = 0 }
			let end = ends?[index] ?? bytes.count
			precondition(range.lowerBound >= position && range.upperBound <= count, "ranges must be sorted and disjoint")
			if range.lowerBound > position { new.append(contentsOf: table.slices(in: position..<range.lowerBound)) }
			if let all, end > used { new.append(Piece(source: all.source, offset: all.offset + used, length: end - used)) }
			cuts.append(kept: range.lowerBound - position, put: end - used, taken: range.count)
			used = end
			position = range.upperBound
		}
		let whole = first.lowerBound..<last.upperBound
		recorder?.willReplace(whole, with: new, coalesce: coalesce, cuts: cuts)
		record(edit(whole, new, cuts: cuts), coalesce: coalesce)
		recorder?.didEdit()
	}

    package func replaceRanges(_ ranges: [Range<Int>], replacement: Piece?) {
        guard let first = ranges.first, let last = ranges.last else { return }
        var new: [Piece] = []
        var position = first.lowerBound
		var cuts = Cuts()
        for range in ranges {
            precondition(range.lowerBound >= position && range.upperBound <= count, "ranges must be sorted and disjoint")
            if range.lowerBound > position {
                new.append(contentsOf: table.slices(in: position..<range.lowerBound))
            }
            if let replacement { new.append(replacement) }
			cuts.append(kept: range.lowerBound - position, put: replacement?.length ?? 0, taken: range.count)
            position = range.upperBound
        }
        record(edit(first.lowerBound..<last.upperBound, new, cuts: cuts))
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

    /// How many steps can be undone, with the one that is being made.
	package var undoDepth: Int { undoStack.count + (openGroup.isEmpty ? 0 : 1) }
    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    /// True when the content differs from what is on disk.
    public var isModified: Bool { savedDepth != undoStack.count }

    /// Makes all edits performed inside `body` a single undo step.
    public final func groupingUndo<T>(_ body: () throws -> T) rethrows -> T {
        beginGroup()
        defer { endGroup() }
        return try body()
    }

    package func beginGroup() {
        if groupDepth == 0 { recorder?.group(begins: true) }
        groupDepth += 1
    }

    package func endGroup() {
        groupDepth -= 1
        guard groupDepth == 0 else { return }
        if !openGroup.isEmpty {
            let group = openGroup
            openGroup = []
            commit(group, coalesce: false)
        }
        recorder?.group(begins: false)
        recorder?.didEdit()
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
            inverse.append(self.edit(edit.offset..<edit.offset + edit.insertedLength, edit.removed, cuts: edit.cuts?.swapped))
            lowest = min(lowest, edit.offset)
            affected = edit.offset..<edit.offset + restoredLength
        }
        return (inverse, UndoResult(lowestOffset: lowest, affected: affected, changed: changed ?? affected))
    }

    /// Reverts the last step that was made here. Changes from outside stay: of what the step
    /// put in, only what is still there goes away again, and nothing that others wrote.
    @discardableResult
    public func undo() -> UndoResult? { revertStep(isUndo: true) }

    @discardableResult
    public func redo() -> UndoResult? { revertStep(isUndo: false) }

	private func revertStep(isUndo: Bool) -> UndoResult? {
		guard groupDepth == 0 else { return nil }
		while let step = isUndo ? undoStack.popLast() : redoStack.popLast() {
			var edits = step.edits
			if let outside = step.outside {
				// The step was made before these changes came in: carried over them, and they over it.
				let own = delta(of: edits)
				let below = isUndo ? undoStack.count - 1 : redoStack.count - 1
				if below >= 0 {
					let moved = outside.moved(over: own, otherFirst: false)
					if isUndo { undoStack[below].meet(moved) } else { redoStack[below].meet(moved) }
				}
				let present = own.moved(over: outside, otherFirst: true)
				// The others have removed all that it did.
				if present.isEmpty { continue }
				edits = [reverting(present)]
			}
			recorder?.willRevert(edits, isUndo: isUndo)
			let (inverse, result) = revert(edits)
			if isUndo { redoStack.append(UndoStep(edits: inverse)) } else { undoStack.append(UndoStep(edits: inverse)) }
			recorder?.didEdit()
			return result
		}
		return nil
	}

	/// What reverting a step does, as one change.
	private func delta(of edits: [EditRecord]) -> Delta<InsertedPieces> {
		edits.reversed().reduce(Delta()) { $0.then($1.delta) }
	}

	/// The record that does this when it is reverted: one stretch from the first place to the last.
	private func reverting(_ delta: Delta<InsertedPieces>) -> EditRecord {
		let (range, new) = stretch(delta) { $0.pieces }
		var record = EditRecord(offset: range.lowerBound, insertedLength: range.count, removed: new)
		record.cuts = Cuts(delta).swapped
		return record
	}

	/// The bytes from the first place of a change to its last one, and what is to be there.
	private func stretch<Insert>(_ delta: Delta<Insert>, _ pieces: (Insert) -> [Piece]) -> (range: Range<Int>, new: [Piece]) {
		guard let first = delta.hunks.first else { return (0..<0, []) }
		var new: [Piece] = []
		var position = first.base
		for hunk in delta.hunks {
			if hunk.base > position { new.append(contentsOf: table.slices(in: position..<hunk.base)) }
			new.append(contentsOf: pieces(hunk.inserted))
			position = hunk.base + hunk.removed
		}
		return (first.base..<position, new)
	}

	// MARK: Changes that go out and come in

	/// Whether what is changed here is kept for `takeChanges`. Off unless somebody asks for the
	/// changes; what was not taken is dropped when it is switched off. It switches itself off
	/// if something that has to be sent cannot be read any more (the file is gone): better
	/// than sending something else.
	public var collectsChanges: Bool {
		get { outgoing != nil }
		set {
			guard newValue != (outgoing != nil) else { return }
			outgoing = newValue ? Outgoing() : nil
			recorder?.outgoingChanged()
		}
	}

	/// What was changed here since the last call: typing, replacing, undo and redo, but not
	/// what came from outside. Nil if nothing was. The batch counts as being on its way until
	/// it is acknowledged.
	public func takeChanges() -> ChangeBatch? {
		guard let now = outgoing, !now.pending.isEmpty else { return nil }
		let number = now.lastNumber + 1
		outgoing?.sent.append((number, now.pending))
		outgoing?.pending = Delta()
		outgoing?.lastNumber = number
		recorder?.didTakeChanges()
		return ChangeBatch(number: number, changes: now.pending.changes)
	}

	/// The others have the batches up to this one: what comes in from now on was made to a
	/// text that has them.
	public func acknowledge(upTo number: Int) {
		guard let count = outgoing?.sent.prefix(while: { $0.number <= number }).count, count > 0 else { return }
		outgoing?.sent.removeFirst(count)
		recorder?.didAcknowledge(count)
	}

	/// The batches that are on their way, as they are to be made to the text that the others
	/// have now (after all that came in through `apply`): for sending them again.
	public var unacknowledged: [ChangeBatch] {
		outgoing?.sent.map { ChangeBatch(number: $0.number, changes: $0.delta.changes) } ?? []
	}

	/// Makes changes that somebody else made, as one step of theirs. They are for the text as
	/// the others have it: with the batches of this buffer that were acknowledged, and with
	/// everything that came in here before, but without anything else that was changed here. It
	/// is carried over that, and that over it. At the same place the text from outside stands
	/// first.
	///
	/// It does not become a step to undo, and `takeChanges` does not give it back. Not to be
	/// called inside `groupingUndo`. Returns the changes as they were made to this text (in the
	/// order of `ChangeBatch.changes`), for places in it to be moved along.
	@discardableResult
	public func apply(_ changes: [TextChange]) throws -> [TextChange] {
		precondition(groupDepth == 0, "changes from outside inside a group")
		try TextChange.check(changes, count: count - (outgoing?.growth ?? 0))
		let outside = Delta(changes)
		guard !outside.isEmpty else { return [] }
		var all: [UInt8] = []
		for hunk in outside.hunks { all.append(contentsOf: hunk.inserted.bytes) }
		let piece = all.isEmpty ? nil : addPiece(all)
		_ = recorder?.willEdit()
		recorder?.willApplyOutside(outside.lengths, piece)
		let here = applyOutside(outside, piece)
		recorder?.didEdit()
		return here.changes
	}

	/// `piece` holds all that `outside` puts in, in order.
	@discardableResult
	package func applyOutside(_ outside: Delta<InsertedBytes>, _ piece: Piece?) -> Delta<InsertedBytes> {
		let here = outgoing?.meet(outside) ?? outside
		// All of it was removed here too.
		guard !here.isEmpty else { return here }
		var used = 0
		let (range, new) = stretch(here) { inserted in
			guard let piece, inserted.count > 0 else { return [] }
			used += inserted.count
			return [Piece(source: piece.source, offset: piece.offset + used - inserted.count, length: inserted.count)]
		}
		_ = apply(range, new)
		savedDepth = nil
		let lengths = here.lengths
		if !undoStack.isEmpty { undoStack[undoStack.count - 1].meet(lengths) }
		if !redoStack.isEmpty { redoStack[redoStack.count - 1].meet(lengths) }
		return here
	}

	private func collect(_ record: EditRecord, _ new: [Piece]) {
		var out = Delta<InsertedBytes>.Builder()
		var isReadable = true
		func bytes(_ pieces: [Piece]) -> InsertedBytes {
			var all: [UInt8] = []
			for piece in pieces {
				if let part = try? sources[piece.source].bytes(in: piece.sourceRange) {
					all.append(contentsOf: part)
				} else {
					isReadable = false
				}
			}
			return InsertedBytes(all)
		}
		out.retain(record.offset)
		if let cuts = record.cuts {
			var reader = PieceReader(new)
			cuts.forEach { kept, put, taken in
				out.retain(kept)
				reader.skip(kept)
				out.insert(bytes(reader.take(put)))
				out.remove(taken)
			}
		} else {
			out.insert(bytes(new))
			out.remove(record.removed.reduce(0) { $0 + $1.length })
		}
		if isReadable { collect(out.finish()) } else { collectsChanges = false }
	}

	private func collect(_ change: Delta<InsertedBytes>) {
		guard let pending = outgoing?.pending else { return }
		outgoing?.pending = pending.then(change)
	}

	/// The whole content was replaced by something else (a file that was read again).
	package func collectAll(replacing count: Int) {
		guard outgoing != nil else { return }
		guard let all = try? bytes(in: 0..<self.count) else {
			collectsChanges = false
			return
		}
		collect(Delta(at: 0, removing: count, inserting: InsertedBytes(all)))
	}

    package func clearUndo() {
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

    package func invalidateLines() { lineCum = [0] }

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
}

/// Who writes down the edits of a buffer as they are made (the journal of a document).
package protocol EditRecorder: AnyObject {
	/// Something is about to be edited. True if it is going to be written down.
	func willEdit() -> Bool
	func didAdd(_ bytes: [UInt8])
	func willReplace(_ range: Range<Int>, with pieces: [Piece], coalesce: Bool, cuts: Cuts?)
	func willReplace(_ ranges: [Range<Int>], with replacement: Piece?)
	func willRevert(_ edits: [EditRecord], isUndo: Bool)
	func group(begins: Bool)
	/// `piece` holds all that the change puts in, in order. As it came in, not yet carried
	/// over what was changed here.
	func willApplyOutside(_ change: Delta<InsertedLength>, _ piece: Piece?)
	/// Collecting was switched on or off.
	func outgoingChanged()
	func didTakeChanges()
	func didAcknowledge(_ count: Int)
	/// The end of every edit.
	func didEdit()
}
