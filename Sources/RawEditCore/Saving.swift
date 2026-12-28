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
        guard let path, let source = original as? FileSource else { return false }
        guard let opened = source.file.identity() else { return true }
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
        let total = count
        guard path != nil, original is FileSource, fileIsStillInPlace else {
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
        let plan = savePlan(mode: mode)
        switch plan.strategy {
        case .nothing:
            savedDepth = undoStack.count
        case .rewrite:
            try rewrite(to: path, progress: progress)
        case .patchInPlace, .shiftInPlace:
            try saveInPlace(path: path, plan: plan, progress: progress)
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
        (original as? FileSource)?.file.unlock()
        let source = try FileSource(path: newPath)
        if isLocked { isLocked = source.file.tryLock() }
        lineIndexer.cancel()
        path = newPath
        rebase(onto: source, index: NewlineIndex(source: source, shift: tuning.lineChunkShift), keepUndo: false)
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
