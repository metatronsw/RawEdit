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
    private static func destination(of path: String) -> String {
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
    @discardableResult
    public func save(
        mode: SaveMode = .inPlace, ignoringExternalChanges: Bool = false,
        progress: ((_ written: Int, _ total: Int) -> Void)? = nil
    ) throws -> SavePlan {
        guard let path else { throw RawEditError.noPath }
        if !ignoringExternalChanges, hasChangedOnDisk() {
            throw RawEditError.fileChangedOnDisk(path: path)
        }
        // In memory, "overwrite it" cannot patch: the file holds something else now.
        let plan = plan(mode: mode, whole: isInMemory && ignoringExternalChanges)
        switch plan.strategy {
        case .nothing:
            savedDepth = undoStack.count
        case .rewrite:
            try rewrite(to: path, progress: progress)
        case .patchInPlace, .shiftInPlace:
            if isInMemory {
                try saveMemoryInPlace(path: path, plan: plan, progress: progress)
            } else {
                try saveInPlace(path: path, plan: plan, progress: progress)
            }
        }
        return plan
    }

    /// "Save as": writes the whole content to `newPath` and continues editing that file.
    public func save(to newPath: String, progress: ((_ written: Int, _ total: Int) -> Void)? = nil) throws {
        try rewrite(to: newPath, progress: progress)
    }

    private func rewrite(to newPath: String, progress: ((Int, Int) -> Void)?) throws {
        let manager = FileManager.default
        // Through a symbolic link the file it points to is replaced, not the link.
        let target = Document.destination(of: newPath)
        let temporary = target + ".rawedit-\(UUID().uuidString).tmp"
        // Whatever can fail in memory happens before the disk is touched.
        let content = staysInMemory ? try bytes(in: 0..<count) : nil
        if content != nil { try keepOriginalBytesForUndo() }
        do {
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
            continueInMemory(content, on: DiskCopy(identity: FileIdentity.of(path: newPath), lockFile: lockFile))
            return
        }
        // Saving does not change where the content lives: a document that reads its
        // file goes on reading it, whatever its size is now.
        let source = try FileSource(path: newPath)
        if isLocked { isLocked = source.file.tryLock() }
        lineIndexer.cancel()
        path = newPath
        diskCopy = nil
        rebase(onto: source, index: NewlineIndex(source: source, shift: tuning.lineChunkShift), keepUndo: false)
    }

    // MARK: Saving a document that is in memory

    /// Writes the changed bytes into the file, which must still hold what was read
    /// from it (or last saved to it).
    private func saveMemoryInPlace(path: String, plan: SavePlan, progress: ((Int, Int) -> Void)?) throws {
        guard let copy = diskCopy else { throw RawEditError.noPath }
        let content = try bytes(in: 0..<count)
        let file = try openFile(path: path, mode: .readWrite)
        // The stamp (size and time) can miss a change; writing a few bytes into a
        // file that holds something else would leave a mixture of the two.
        guard try holdsOriginal(file) else { throw RawEditError.fileChangedOnDisk(path: path) }
        try keepOriginalBytesForUndo()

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
        for group in undoStack + redoStack {
            for record in group {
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

    private func saveInPlace(path: String, plan: SavePlan, progress: ((Int, Int) -> Void)?) throws {
        guard let oldSource = original as? FileSource else { throw RawEditError.noPath }
        let ops = saveOps()
        let file = try openFile(path: path, mode: .readWrite)
        let oldCount = original.count
        let newCount = table.count
        let size = tuning.ioBufferSize
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: size, alignment: 1)
        defer { buffer.deallocate() }
        var done = 0

        // 1. Move original data to its new place. The order makes sure nothing is
        //    overwritten before it has been read: data moving towards the end goes
        //    last-to-first, data moving towards the start goes first-to-last.
        for move in ops.moves.reversed() where move.doc > move.piece.offset {
            var remaining = move.piece.length
            while remaining > 0 {
                let n = min(size, remaining)
                remaining -= n
                let slice = UnsafeMutableRawBufferPointer(rebasing: buffer[0..<n])
                try file.read(at: move.piece.offset + remaining, into: slice)
                try file.write(at: move.doc + remaining, from: UnsafeRawBufferPointer(slice))
                done += n
                progress?(done, plan.bytesToWrite)
            }
        }
        for move in ops.moves where move.doc < move.piece.offset {
            var position = 0
            while position < move.piece.length {
                let n = min(size, move.piece.length - position)
                let slice = UnsafeMutableRawBufferPointer(rebasing: buffer[0..<n])
                try file.read(at: move.piece.offset + position, into: slice)
                try file.write(at: move.doc + position, from: UnsafeRawBufferPointer(slice))
                position += n
                done += n
                progress?(done, plan.bytesToWrite)
            }
        }

        // 2. Write the new bytes. For a pure overwrite we look at the bytes being
        //    replaced: to keep the line index valid without rescanning the file,
        //    and to keep them for undo.
        let oldIndex = indexes[0]
        let sameLayout = newCount == oldCount && ops.moves.isEmpty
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
            for r in undoStack[g].indices { undoStack[g][r].removed = remap(undoStack[g][r].removed) }
        }
        for g in redoStack.indices {
            for r in redoStack[g].indices { redoStack[g][r].removed = remap(redoStack[g][r].removed) }
        }
    }
}
