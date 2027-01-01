import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// What a save will do, so a UI can show it before the user commits.
public struct SavePlan: Sendable, Equatable {
    public enum Strategy: Sendable {
        /// Content equals the file; nothing is written.
        case nothing
        /// Only the changed bytes are written; the rest of the file is not touched.
        case patchInPlace
        /// Data after the first insertion/deletion is moved inside the file, then the new bytes are written.
        case shiftInPlace
        /// The whole content is written to a new file that then replaces the old one.
        case rewrite
    }

    public var strategy: Strategy
    public var bytesToWrite: Int
    /// Whether undo history survives this save.
    public var keepsUndo: Bool
}

public enum SaveMode: Sendable {
    /// Never needs extra disk space. An interrupted save that had to move data can leave the file damaged.
    case inPlace
    /// Saves that have to move data write a new file instead (needs free space for a full copy).
    /// Pure overwrites are still patched in place.
    case safeRewrite
}

extension Document {
    private struct SaveOps {
        var moves: [(doc: Int, piece: Piece)] = []
        var writes: [(doc: Int, piece: Piece)] = []
        /// Original data appears in its original order, without repeats.
        var monotonic = true
    }

    private func saveOps() -> SaveOps {
        var ops = SaveOps()
        var doc = 0
        var lastEnd = 0
        for piece in table.pieces {
            if piece.source == 0 {
                if piece.offset < lastEnd { ops.monotonic = false }
                lastEnd = piece.offset + piece.length
                if piece.offset != doc { ops.moves.append((doc, piece)) }
            } else {
                ops.writes.append((doc, piece))
            }
            doc += piece.length
        }
        return ops
    }

    /// False when `path` no longer names the file this document reads from: another
    /// program removed it or put a new file in its place. Saving in place would then
    /// write our changes into a file that holds something else.
    private var fileIsStillInPlace: Bool {
        guard let path else { return false }
        let opened: FileIdentity?
        if let source = original as? FileSource {
            opened = source.file.identity()
        } else if let diskCopy {
            opened = diskCopy.identity
        } else {
            return false
        }
        guard let opened else { return true }
        return FileIdentity.of(path: path) == opened
    }

    /// Where a write to `path` really goes: the file a symbolic link points to.
    static func destination(of path: String) -> String {
        #if os(Windows)
        return path
        #else
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
        #endif
    }

    public func savePlan(mode: SaveMode = .inPlace) -> SavePlan {
        plan(mode: mode, whole: false)
    }

    /// A document in memory stays there when it is saved, and then nothing that undo
    /// needs is lost. Only a new document under `.never` moves to its file; one that
    /// was read from a file stays even if `.never` was chosen while it was open.
    private var staysInMemory: Bool { isInMemory && (diskCopy != nil || options.memory != .never) }

    /// With `whole` the file is not trusted to hold what was read from it.
    private func plan(mode: SaveMode, whole: Bool) -> SavePlan {
        let total = count
        if isInMemory {
            // Changed bytes alone can only be written into a file that still holds the rest.
            guard !whole, diskCopy != nil, fileIsStillInPlace, !hasChangedOnDisk() else {
                return SavePlan(strategy: .rewrite, bytesToWrite: total, keepsUndo: staysInMemory)
            }
            // Nothing is read from the file, so data may move in any direction.
            let ops = saveOps()
            let bytes = ops.moves.reduce(0) { $0 + $1.piece.length } + ops.writes.reduce(0) { $0 + $1.piece.length }
            if ops.moves.isEmpty {
                if ops.writes.isEmpty, total == original.count {
                    return SavePlan(strategy: .nothing, bytesToWrite: 0, keepsUndo: true)
                }
                return SavePlan(strategy: .patchInPlace, bytesToWrite: bytes, keepsUndo: true)
            }
            if mode == .safeRewrite {
                return SavePlan(strategy: .rewrite, bytesToWrite: total, keepsUndo: true)
            }
            return SavePlan(strategy: .shiftInPlace, bytesToWrite: bytes, keepsUndo: true)
        }
        guard path != nil, fileIsStillInPlace else {
            return SavePlan(strategy: .rewrite, bytesToWrite: total, keepsUndo: false)
        }
        let ops = saveOps()
        guard ops.monotonic else {
            return SavePlan(strategy: .rewrite, bytesToWrite: total, keepsUndo: false)
        }
        let bytes = ops.moves.reduce(0) { $0 + $1.piece.length } + ops.writes.reduce(0) { $0 + $1.piece.length }
        if ops.moves.isEmpty {
            if ops.writes.isEmpty, total == original.count {
                return SavePlan(strategy: .nothing, bytesToWrite: 0, keepsUndo: true)
            }
            let keeps = total == original.count && bytes <= tuning.undoKeepLimit
            return SavePlan(strategy: .patchInPlace, bytesToWrite: bytes, keepsUndo: keeps)
        }
        if mode == .safeRewrite {
            return SavePlan(strategy: .rewrite, bytesToWrite: total, keepsUndo: false)
        }
        return SavePlan(strategy: .shiftInPlace, bytesToWrite: bytes, keepsUndo: false)
    }

    /// Saves to the document's file. Returns what was done.
    ///
    /// After an in-place save, snapshots taken earlier are invalid and `lineIndexer`
    /// may be a new object that needs to be run again.
    ///
    /// With journaling on, a save in place is announced in the journal first, so
    /// that it can be finished if it is interrupted. If the journal cannot be
    /// written, the save throws `saveNotProtected` and nothing is touched; pass
    /// `unprotected` to save anyway.
    @discardableResult
    public func save(
        mode: SaveMode = .inPlace, ignoringExternalChanges: Bool = false, unprotected: Bool = false,
        progress: ((_ written: Int, _ total: Int) -> Void)? = nil
    ) throws -> SavePlan {
        guard let path else { throw RawEditError.noPath }
		// Goes on where an earlier attempt stopped, which has changed the file itself.
		if let sealed = journal.sealed, case .copy = sealed.kind {
			try Document.coordinated(path, options, writes: true) {
				try rewrite(to: path, unprotected: unprotected, progress: progress)
			}
			return SavePlan(strategy: .rewrite, bytesToWrite: count, keepsUndo: staysInMemory)
		}
        if !ignoringExternalChanges, hasChangedOnDisk() {
            throw RawEditError.fileChangedOnDisk(path: path)
        }
        // In memory, "overwrite it" cannot patch: the file holds something else now.
        let plan = plan(mode: mode, whole: isInMemory && ignoringExternalChanges)
        switch plan.strategy {
        case .nothing:
            savedDepth = undoStack.count
        case .rewrite:
			try Document.coordinated(path, options, writes: true) {
				try rewrite(to: path, unprotected: unprotected, progress: progress)
			}
        case .patchInPlace, .shiftInPlace:
            let protected = try protectsSaveInPlace(unprotected: unprotected)
            journal.unprotectedSave = !protected
            defer { journal.unprotectedSave = false }
            do {
				try Document.coordinated(path, options, writes: true) {
                  if isInMemory {
                    try saveMemoryInPlace(path: path, plan: plan, protected: protected, progress: progress)
                  } else {
                    try saveInPlace(path: path, plan: plan, protected: protected, progress: progress)
                  }
				}
            } catch {
                saveWasInterrupted(error)
                throw error
            }
        }
        return plan
    }

    /// "Save as": writes the whole content to `newPath` and continues editing that file.
    public func save(to newPath: String, progress: ((_ written: Int, _ total: Int) -> Void)? = nil) throws {
		try Document.coordinated(newPath, options, writes: true) {
			try rewrite(to: newPath, unprotected: true, progress: progress)
		}
    }

	// MARK: Content that is not the document's any more

	/// Where to write what `save(to:written:)` is to put in place: beside the file, or in a folder of our own.
	public func placeForNewContent(of newPath: String) throws -> String {
		let target = Document.destination(of: newPath), name = ".rawedit-\(UUID().uuidString).tmp"
		if Document.canCreate(target + name) { return target + name }
		guard FileManager.default.isWritableFile(atPath: target), let own = ownFile(JournalLocation.ownName(for: target) + name) else {
			throw RawEditError.io(operation: "create", path: target, reason: String(cString: strerror(EACCES)))
		}
		try FileManager.default.createDirectory(
			atPath: (own as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
		return own
	}

	/// "Save as" with other bytes than the document has: the same text in another encoding. They are in the file
	/// `written` already, which becomes `newPath`. The document goes on with that, and its undo history ends.
	public func save(to newPath: String, written: String) throws {
		let manager = FileManager.default, target = Document.destination(of: newPath)
		try Document.coordinated(newPath, options, writes: true) {
			if let permissions = (try? manager.attributesOfItem(atPath: target))?[.posixPermissions] {
				try? manager.setAttributes([.posixPermissions: permissions], ofItemAtPath: written)
			}
			if (written as NSString).deletingLastPathComponent != (target as NSString).deletingLastPathComponent {
				try writeCopy(written, over: target, progress: nil)
				try? manager.removeItem(atPath: written)
				return
			}
			#if os(Windows)
			if manager.fileExists(atPath: target) {
				_ = try manager.replaceItemAt(URL(fileURLWithPath: target), withItemAt: URL(fileURLWithPath: written))
			} else {
				try manager.moveItem(atPath: written, toPath: target)
			}
			#else
			if rename(written, target) != 0 {
				throw RawEditError.io(operation: "rename", path: target, reason: String(cString: strerror(errno)))
			}
			#endif
		}
		let before = path
		path = newPath
		do {
			try reloadFromDisk()
			journal.hosted = nil
		} catch {
			path = before
			throw error
		}
	}

	// MARK: Where nothing can be put beside the file

	/// A folder of our own, for what cannot be beside the file.
	private var ownFolder: String? { tuning.journalDirectory ?? JournalLocation.defaultDirectory }
	func ownFile(_ name: String) -> String? { ownFolder.map { ($0 as NSString).appendingPathComponent(name) } }

	/// Whether a new file can be put at this place.
	private static func canCreate(_ path: String) -> Bool {
		guard (try? openFile(path: path, mode: .createNew)) != nil else { return false }
		try? FileManager.default.removeItem(atPath: path)
		return true
	}

	/// Writes a whole copy of the content over a file, which stays the same file.
	func writeCopy(_ copy: String, over target: String, progress: ((Int, Int) -> Void)?) throws {
		let from = try openFile(path: copy, mode: .read)
		let total = try from.size()
		let opened = try openFile(path: target, mode: .readWrite)
		let file = tuning.wrapFile?(opened) ?? opened
		let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: max(tuning.ioBufferSize, 1), alignment: 1)
		defer { buffer.deallocate() }
		var position = 0
		while position < total {
			let part = UnsafeMutableRawBufferPointer(rebasing: buffer[0..<min(buffer.count, total - position)])
			try from.read(at: position, into: part)
			try file.write(at: position, from: UnsafeRawBufferPointer(part))
			position += part.count
			progress?(position, total)
		}
		try file.truncate(to: total)
		try file.sync()
	}

	/// The same as a rename of a new file over the old one, for a program that may use the file
	/// but not its folder (one that the user has picked on iOS, or in a sandbox): the new content
	/// is first written into a folder of our own, and then over the file. An interruption of that
	/// is finished from the copy, which the journal names.
	private func rewriteByCopy(to target: String, unprotected: Bool, progress: ((Int, Int) -> Void)?) throws {
		var name = JournalLocation.ownName(for: target) + ".rawedit-copy"
		if let sealed = journal.sealed, case .copy(let info) = sealed.kind, sealed.version == version, info.name == name {
			guard let copy = ownFile(name), FileStamp.read(copy)?.size == info.count else {
				throw RawEditError.journal(CodedText(.journalDoesNotMatch))
			}
			try writeCopy(copy, over: target, progress: progress)
			return copyIsWritten(copy)
		}
		if journal.sealed != nil {
			// What the document reads is not what it was, unless it is all in memory.
			guard isInMemory else { throw RawEditError.journal(CodedText(.journalHalfWritten)) }
			journal.writer?.remove()
			journal.writer = nil
			journal.sealed = nil
			journal.problem = nil
		}
		// Of another file than the document's own, nothing is lost with it.
		let isProtected = journalTarget == target ? try protectsSaveInPlace(unprotected: unprotected) : false
		if !isProtected { name += "-\(UUID().uuidString)" }
		guard let copy = ownFile(name) else { throw RawEditError.noPath }
		try? FileManager.default.createDirectory(
			atPath: (copy as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
		do {
			try snapshot().write(to: copy, bufferSize: tuning.ioBufferSize, progress: progress)
			if isProtected { _ = try sealCopySave(name: name) }
		} catch {
			try? FileManager.default.removeItem(atPath: copy)
			throw error
		}
		do {
			try writeCopy(copy, over: target, progress: progress)
		} catch {
			if isProtected { saveWasInterrupted(error) } else { try? FileManager.default.removeItem(atPath: copy) }
			throw error
		}
		copyIsWritten(copy)
	}

	/// The file has all of it. The journal goes first: it must not name a copy that is gone.
	private func copyIsWritten(_ copy: String) {
		if let sealed = journal.sealed, case .copy = sealed.kind {
			journal.writer?.remove()
			journal.writer = nil
			journal.sealed = nil
			journal.problem = nil
		}
		try? FileManager.default.removeItem(atPath: copy)
	}

    private func rewrite(to newPath: String, unprotected: Bool, progress: ((Int, Int) -> Void)?) throws {
        let manager = FileManager.default
        // Through a symbolic link the file it points to is replaced, not the link.
        let target = Document.destination(of: newPath)
        let temporary = target + ".rawedit-\(UUID().uuidString).tmp"
        // Whatever can fail in memory happens before the disk is touched.
        let content = staysInMemory ? try bytes(in: 0..<count) : nil
        if content != nil { try keepOriginalBytesForUndo() }
		var isCopying = false
		if let sealed = journal.sealed, case .copy = sealed.kind { isCopying = true }
        do {
		  if isCopying || (manager.isWritableFile(atPath: target) && !Document.canCreate(temporary)) {
			try rewriteByCopy(to: target, unprotected: unprotected, progress: progress)
		  } else {
            try snapshot().write(to: temporary, bufferSize: tuning.ioBufferSize, progress: progress)
            if let permissions = (try? manager.attributesOfItem(atPath: target))?[.posixPermissions] {
                try? manager.setAttributes([.posixPermissions: permissions], ofItemAtPath: temporary)
            }
            #if os(Windows)
            if manager.fileExists(atPath: target) {
                _ = try manager.replaceItemAt(URL(fileURLWithPath: target), withItemAt: URL(fileURLWithPath: temporary))
            } else {
                try manager.moveItem(atPath: temporary, toPath: target)
            }
            #else
            if rename(temporary, target) != 0 {
                throw RawEditError.io(operation: "rename", path: target, reason: String(cString: strerror(errno)))
            }
            #endif
		  }
        } catch {
            try? manager.removeItem(atPath: temporary)
            throw error
        }
        heldFile?.unlock()
        if let content {
            var lockFile: (any RandomAccessFile)?
            if isLocked {
                lockFile = try? openFile(path: newPath, mode: .read)
                isLocked = lockFile?.tryLock() ?? false
                if !isLocked { lockFile = nil }
            }
            path = newPath
			journal.hosted = nil
            continueInMemory(content, on: DiskCopy(identity: FileIdentity.of(path: newPath), lockFile: lockFile))
            return
        }
        // Saving does not change where the content lives: a document that reads its
        // file goes on reading it, whatever its size is now.
        let source = try FileSource(path: newPath)
        if isLocked { isLocked = source.file.tryLock() }
        lineIndexer.cancel()
        path = newPath
		journal.hosted = nil
        diskCopy = nil
        rebase(onto: source, index: NewlineIndex(source: source, shift: tuning.lineChunkShift), keepUndo: false)
    }

	// MARK: Content that is saved by someone else

	/// Of a document without a file: past this many pieces `markSaved` joins them.
	static let piecesBeforeJoining = 2000

	/// For a program that keeps the content itself (`Document(bytes:)`): it has saved
	/// what the document held when its `contentVersion` was `savedVersion`. If that is
	/// still the content, the document is unmodified from now on, with its undo history
	/// as it was. False if it was edited meanwhile: it stays modified.
	@discardableResult
	public func markSaved(contentVersion savedVersion: Int) throws -> Bool {
		guard path == nil else { throw RawEditError.hasFile }
		guard savedVersion == contentVersion, groupDepth == 0 else { return false }
		if pieceCount > Document.piecesBeforeJoining || (journal.hosted != nil && differsFromBase) {
			// Every edit costs as much as there are pieces: without a file no save
			// would ever make them few again. And a journal is relative to what was
			// stored last, so from here on that has to be the original.
			let content = try bytes(in: 0..<count)
			if let hosted = journal.hosted {
				journal.hosted = HostedContent(journalPath: hosted.journalPath, name: hosted.name, content: content)
			}
			try keepOriginalBytesForUndo()
			let source = MemorySource(content)
			lineIndexer.cancel()
			rebase(onto: source, index: NewlineIndex(source: source, shift: tuning.lineChunkShift), keepUndo: true)
			_ = try? lineIndexer.run()
		} else if journal.hosted != nil {
			// Edited and back at what was stored before: nothing to restore.
			journalEpochEnded(keepsAddBuffer: true)
		}
		savedDepth = undoStack.count
		return true
	}

    // MARK: Saving a document that is in memory

    /// Writes the changed bytes into the file, which must still hold what was read
    /// from it (or last saved to it).
    private func saveMemoryInPlace(
        path: String, plan: SavePlan, protected: Bool, progress: ((Int, Int) -> Void)?
    ) throws {
        guard let copy = diskCopy else { throw RawEditError.noPath }
        let content = try bytes(in: 0..<count)
        let opened = try openFile(path: path, mode: .readWrite)
        let file = tuning.wrapFile?(opened) ?? opened
        // The stamp (size and time) can miss a change; writing a few bytes into a
        // file that holds something else would leave a mixture of the two.
        guard try holdsOriginal(file) else { throw RawEditError.fileChangedOnDisk(path: path) }
        try keepOriginalBytesForUndo()
        if protected {
            if journal.sealed != nil {
                // An earlier attempt that never got as far as the file: start over.
                journal.writer?.remove()
                journal.writer = nil
                journal.sealed = nil
                journal.problem = nil
            }
            // Moved data is not read back from the file here, so the journal must
            // hold every byte that is about to be written.
            try sealMemorySave(content: content)
        }

        var done = 0
        var doc = 0
        for piece in table.pieces {
            let end = doc + piece.length
            // Original data that is still at its place is already in the file.
            if piece.source != 0 || piece.offset != doc {
                try content.withUnsafeBytes { bytes in
                    var position = doc
                    while position < end {
                        let n = min(tuning.ioBufferSize, end - position)
                        try file.write(at: position, from: UnsafeRawBufferPointer(rebasing: bytes[position..<position + n]))
                        position += n
                        done += n
                        progress?(done, plan.bytesToWrite)
                    }
                }
            }
            doc = end
        }
        if content.count != original.count { try file.truncate(to: content.count) }
        try file.sync()
        continueInMemory(content, on: DiskCopy(identity: file.identity() ?? copy.identity, lockFile: copy.lockFile))
    }

    /// True if `file` is the file that was read into memory and still has that content.
    private func holdsOriginal(_ file: any RandomAccessFile) throws -> Bool {
        let total = original.count
        guard try file.size() == total else { return false }
        if let known = diskCopy?.identity, let now = file.identity(), now != known { return false }
        let size = tuning.ioBufferSize
        let fromFile = UnsafeMutableRawBufferPointer.allocate(byteCount: size, alignment: 1)
        let fromMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: size, alignment: 1)
        defer {
            fromFile.deallocate()
            fromMemory.deallocate()
        }
        var position = 0
        while position < total {
            let n = min(size, total - position)
            do {
                try file.read(at: position, into: UnsafeMutableRawBufferPointer(rebasing: fromFile[0..<n]))
            } catch RawEditError.unexpectedEndOfFile {
                return false
            }
            try original.read(position..<position + n, into: UnsafeMutableRawBufferPointer(rebasing: fromMemory[0..<n]))
            if memcmp(fromFile.baseAddress!, fromMemory.baseAddress!, n) != 0 { return false }
            position += n
        }
        return true
    }

    /// Undo and redo records point at parts of `original`, which a save replaces by
    /// the saved content. Copies those parts (each once) into the add buffer and
    /// points the records there.
    private func keepOriginalBytesForUndo() throws {
        var ranges: [Range<Int>] = []
        for step in undoStack + redoStack {
            for record in step.edits {
                for piece in record.removed where piece.source == 0 && piece.length > 0 {
                    ranges.append(piece.sourceRange)
                }
            }
        }
        guard !ranges.isEmpty else { return }
        ranges.sort { $0.lowerBound < $1.lowerBound }
        var merged: [Range<Int>] = []
        for range in ranges {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        var saved: [(range: Range<Int>, addOffset: Int)] = []
        for range in merged {
            saved.append((range, addPiece(try original.bytes(in: range)).offset))
        }
        redirectUndo(toSavedBytes: saved)
    }

    /// After a save: goes on from `content`, which is what the file holds now.
    /// The table shrinks to one piece again and the undo history stays.
    private func continueInMemory(_ content: [UInt8], on copy: DiskCopy) {
        let source = MemorySource(content)
        lineIndexer.cancel()
        rebase(onto: source, index: NewlineIndex(source: source, shift: tuning.lineChunkShift), keepUndo: true)
        diskCopy = copy
        _ = try? lineIndexer.run()
    }

    /// What `saveInPlace` is doing when it finishes a save that was begun earlier.
    func resumedPlan() -> SavePlan {
        let ops = saveOps()
        let bytes = ops.moves.reduce(0) { $0 + $1.piece.length } + ops.writes.reduce(0) { $0 + $1.piece.length }
        return SavePlan(strategy: ops.moves.isEmpty ? .patchInPlace : .shiftInPlace, bytesToWrite: bytes, keepsUndo: false)
    }

    func saveInPlace(path: String, plan: SavePlan, protected: Bool, progress: ((Int, Int) -> Void)?) throws {
        guard let oldSource = original as? FileSource else { throw RawEditError.noPath }
        let ops = saveOps()
        let opened = try openFile(path: path, mode: .readWrite)
        let file = tuning.wrapFile?(opened) ?? opened
        let oldCount = original.count
        let newCount = table.count
        let movedBytes = ops.moves.reduce(0) { $0 + $1.piece.length }

        // Protected: the journal is told before the file is touched. Its two
        // slots then carry each step of moving data, so that the save can be
        // taken up again wherever it stops.
        var slots: SaveSlots?
        var resuming = false
        if let sealed = journal.sealed {
            guard case .file(let info) = sealed.kind, sealed.version == version, info.oldCount == oldCount,
                info.newCount == newCount, let writer = journal.writer
            else {
                throw RawEditError.journal(
                    CodedText(.journalHalfWritten))
            }
            slots = SaveSlots(journal: writer, info: info)
            resuming = true
        } else if protected {
            slots = try sealFileSave(oldCount: oldCount, newCount: newCount, movedBytes: movedBytes, moves: ops.moves.count)
        }

        let size = tuning.ioBufferSize
        let batchSize = slots.map { max($0.info.batchSize, 1) } ?? size
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: max(size, batchSize), alignment: 1)
        defer { buffer.deallocate() }
        var done = 0

        // 1. Move original data to its new place. The order makes sure nothing is
        //    overwritten before it has been read: data moving towards the end goes
        //    last-to-first, data moving towards the start goes first-to-last.
        var planner = MovePlanner(
            moves: ops.moves.map { MoveChunk(source: $0.piece.offset, dest: $0.doc, length: $0.piece.length) },
            chunk: batchSize, maxEntries: slots?.info.maxEntries ?? 1)
        var sequence = 0
        var firstToDo = 0
        // File writes that the disk has not confirmed yet.
        var unsynced = false
        if resuming, let last = slots?.latest() {
            // The step that was under way: done again from its slot. The steps
            // before it are complete; the ones after it have not begun.
            try last.data.withUnsafeBytes { data in
                var at = 0
                for entry in last.entries {
                    try file.write(at: entry.dest, from: UnsafeRawBufferPointer(rebasing: data[at..<at + entry.length]))
                    at += entry.length
                }
            }
            firstToDo = last.sequence + 1
            unsynced = true
        }
        while let batch = planner.nextBatch() {
            let bytes = batch.reduce(0) { $0 + $1.length }
            if sequence >= firstToDo {
                var at = 0
                for chunk in batch {
                    try file.read(at: chunk.source, into: UnsafeMutableRawBufferPointer(rebasing: buffer[at..<at + chunk.length]))
                    at += chunk.length
                }
                if let slots {
                    // A slot is reused two steps later: by then its step must be on disk.
                    if unsynced {
                        try file.sync()
                        unsynced = false
                    }
                    try slots.write(sequence: sequence, entries: batch, data: UnsafeRawBufferPointer(rebasing: buffer[0..<bytes]))
                }
                at = 0
                for chunk in batch {
                    try file.write(at: chunk.dest, from: UnsafeRawBufferPointer(rebasing: buffer[at..<at + chunk.length]))
                    at += chunk.length
                }
                unsynced = true
            }
            sequence += 1
            done += bytes
            progress?(done, plan.bytesToWrite)
        }

        // 2. Write the new bytes. For a pure overwrite we look at the bytes being
        //    replaced: to keep the line index valid without rescanning the file,
        //    and to keep them for undo.
        let oldIndex = indexes[0]
        // (Not when taking a save up again: the old bytes may be gone already.)
        let sameLayout = newCount == oldCount && ops.moves.isEmpty && !resuming
        let trackLines = sameLayout && oldIndex.isComplete
        let keepUndo = plan.keepsUndo && sameLayout
        let oldBuffer: UnsafeMutableRawBufferPointer? =
            (trackLines || keepUndo) ? .allocate(byteCount: size, alignment: 1) : nil
        defer { oldBuffer?.deallocate() }
        var chunkDeltas: [Int: Int] = [:]
        var saved: [(range: Range<Int>, addOffset: Int)] = []
        let shift = oldIndex.shift
        let sources = self.sources

        for write in ops.writes {
            var position = 0
            while position < write.piece.length {
                let target = write.doc + position
                var n = min(size, write.piece.length - position)
                if trackLines { n = min(n, (((target >> shift) + 1) << shift) - target) }
                let slice = UnsafeMutableRawBufferPointer(rebasing: buffer[0..<n])
                let from = write.piece.offset + position
                try sources[write.piece.source].read(from..<from + n, into: slice)
                if let oldBuffer {
                    let oldSlice = UnsafeMutableRawBufferPointer(rebasing: oldBuffer[0..<n])
                    try file.read(at: target, into: oldSlice)
                    if trackLines {
                        let delta = countNewlines(UnsafeRawBufferPointer(slice)) - countNewlines(UnsafeRawBufferPointer(oldSlice))
                        if delta != 0 { chunkDeltas[target >> shift, default: 0] += delta }
                    }
                    if keepUndo {
                        let kept = addPiece(Array(UnsafeRawBufferPointer(oldSlice)))
                        saved.append((target..<target + n, kept.offset))
                    }
                }
                try file.write(at: target, from: UnsafeRawBufferPointer(slice))
                position += n
                done += n
                progress?(done, plan.bytesToWrite)
            }
        }

        if newCount != oldCount { try file.truncate(to: newCount) }
        try file.sync()

        // 3. The file now holds exactly the document content: continue from it.
        let source = try FileSource(reusing: oldSource.file)
        let index: NewlineIndex
        if trackLines {
            index = NewlineIndex(source: source, patching: oldIndex, chunkDeltas: chunkDeltas)
        } else {
            // Everything before the first byte we touched is unchanged, and so is its part of the index.
            var firstChange = min(newCount, oldCount)
            for move in ops.moves { firstChange = min(firstChange, move.doc, move.piece.offset) }
            for write in ops.writes { firstChange = min(firstChange, write.doc) }
            lineIndexer.cancel()
            index = NewlineIndex(source: source, keepingPrefixOf: oldIndex, before: firstChange)
        }
        if keepUndo { redirectUndo(toSavedBytes: saved) }
        rebase(onto: source, index: index, keepUndo: keepUndo)
    }

    /// Undo records still point at parts of the file that were just overwritten.
    /// Point them at the copies of the old bytes kept in the add buffer instead.
    private func redirectUndo(toSavedBytes saved: [(range: Range<Int>, addOffset: Int)]) {
        guard !saved.isEmpty else { return }
        func remap(_ pieces: [Piece]) -> [Piece] {
            var out: [Piece] = []
            for piece in pieces {
                guard piece.source == 0 else {
                    out.append(piece)
                    continue
                }
                let end = piece.offset + piece.length
                var position = piece.offset
                var low = 0
                var high = saved.count
                while low < high {
                    let mid = (low + high) >> 1
                    if saved[mid].range.upperBound > position { high = mid } else { low = mid + 1 }
                }
                var i = low
                var touched = false
                while position < end {
                    if i < saved.count, saved[i].range.lowerBound < end {
                        let entry = saved[i]
                        if entry.range.lowerBound > position {
                            out.append(Piece(source: 0, offset: position, length: entry.range.lowerBound - position))
                            position = entry.range.lowerBound
                        }
                        let stop = min(end, entry.range.upperBound)
                        out.append(Piece(
                            source: 1, offset: entry.addOffset + (position - entry.range.lowerBound),
                            length: stop - position))
                        position = stop
                        i += 1
                        touched = true
                    } else {
                        out.append(touched ? Piece(source: 0, offset: position, length: end - position) : piece)
                        position = end
                    }
                }
            }
            return out
        }
        for g in undoStack.indices {
            for r in undoStack[g].edits.indices { undoStack[g].edits[r].removed = remap(undoStack[g].edits[r].removed) }
        }
        for g in redoStack.indices {
            for r in redoStack[g].edits.indices { redoStack[g].edits[r].removed = remap(redoStack[g].edits[r].removed) }
        }
    }
}

/// Where a run of original data is, and where the save puts it.
struct MoveChunk {
    var source: Int
    var dest: Int
    var length: Int
}

/// Deals out the data a save has to move, in steps and in an order in which no
/// step overwrites what a later one still has to read. The steps depend only on
/// the moves and the two limits, so an interrupted save finds its place again.
struct MovePlanner {
    private let moves: [MoveChunk]
    private let chunk: Int
    private let maxEntries: Int
    private var towardsEnd = true
    private var index: Int
    /// How much of `moves[index]` has been dealt out.
    private var taken = 0
    private var carried: MoveChunk?

    init(moves: [MoveChunk], chunk: Int, maxEntries: Int) {
        self.moves = moves
        self.chunk = max(chunk, 1)
        self.maxEntries = max(maxEntries, 1)
        index = moves.count - 1
    }

    private mutating func nextChunk() -> MoveChunk? {
        if towardsEnd {
            while index >= 0 {
                let move = moves[index]
                if move.dest > move.source, taken < move.length {
                    let remaining = move.length - taken
                    let n = min(chunk, remaining)
                    taken += n
                    return MoveChunk(source: move.source + remaining - n, dest: move.dest + remaining - n, length: n)
                }
                index -= 1
                taken = 0
            }
            towardsEnd = false
            index = 0
            taken = 0
        }
        while index < moves.count {
            let move = moves[index]
            if move.dest < move.source, taken < move.length {
                let n = min(chunk, move.length - taken)
                let at = taken
                taken += n
                return MoveChunk(source: move.source + at, dest: move.dest + at, length: n)
            }
            index += 1
            taken = 0
        }
        return nil
    }

    /// The next step: runs of data that are read first and then all written.
    mutating func nextBatch() -> [MoveChunk]? {
        var batch: [MoveChunk] = []
        var bytes = 0
        while batch.count < maxEntries {
            guard let next = carried ?? nextChunk() else { break }
            carried = nil
            if !batch.isEmpty, bytes + next.length > chunk {
                carried = next
                break
            }
            batch.append(next)
            bytes += next.length
        }
        return batch.isEmpty ? nil : batch
    }
}
