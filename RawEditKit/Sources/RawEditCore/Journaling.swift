import Foundation

/// What a journal is about when no file holds the content: the program around the
/// document keeps it, and gives it again after a crash.
struct HostedContent {
	/// Where the journal goes; nowhere else.
	var journalPath: String
	/// What the program calls the content (a path, an identifier).
	var name: String
	/// Size and check of the content the edits are relative to.
	var size: Int
	var check: UInt64

	init(journalPath: String, name: String, content: [UInt8]) {
		self.journalPath = journalPath
		self.name = name
		size = content.count
		check = JournalHasher.hash(seed: 2, content)
	}
}

/// What the document knows about its edit journal.
struct JournalState {
    /// Edits are journaled (when the document has a file to journal against).
    var enabled = false
    /// The journal being written; nil until the first edit.
    var writer: EditJournal?
    /// Where in the add buffer the bytes of this journal begin: the journal only
    /// holds what was added since it was started.
    var addBase = 0
    /// Why edits are not journaled although they should be.
    var problem: CodedText?
    /// A journal an earlier session left behind, until it is decided what to do with it.
    var found: FoundJournal?
    /// Records are being read back: nothing is written.
    var replaying = false
    /// A save that the user allowed without protection is running.
    var unprotectedSave = false
    /// A save in place was announced in the journal; nothing more is appended to it.
    var sealed: SealedSave?
	/// Set for content that the program around the document keeps.
	var hosted: HostedContent?
}

/// A save in place of a document that reads its file, as the journal announces it.
struct FileSaveInfo {
    var oldCount: Int
    var newCount: Int
    /// Bytes moved per step, and the most separate runs in one step.
    var batchSize: Int
    var maxEntries: Int
    /// Where the two progress slots begin in the journal file, and the seed of their checks.
    var slotBase: Int
    var sealChain: UInt64
}

/// A save in place of a document in memory: every byte it writes is in the journal.
struct MemorySaveInfo {
    var newCount: Int
    /// Where the `write` records begin, and the chain there.
    var writesStart: Int
    var chain: UInt64
}

struct SealedSave {
    enum Kind {
        case file(FileSaveInfo)
        case memory
    }
    var kind: Kind
    /// `Document.version` when the save was announced.
    var version: Int
}

/// A journal found beside a file when it was opened.
struct FoundJournal {
    enum Kind {
        /// Edits that were never saved.
        case edits
        /// A save in place did not finish; the file is in between.
        case fileSave(FileSaveInfo)
        case memorySave(MemorySaveInfo)
        case unusable(CodedText)
    }

    let path: String
    let file: any RandomAccessFile
    var size: Int
    var kind: Kind
    var headerEnd = 0
    var headerChain: UInt64 = 0
    /// How many edits it holds, and where they end (a save's records come after).
    var edits = 0
    var editsEnd = 0
    var editsChain: UInt64 = 0
    /// When the journal was last written.
    var lastChange: Date?
}

/// Moving data inside a file can be picked up again after an interruption because
/// each step is first written here, in one of two alternating slots, and only then
/// into the file. A step that was cut off is done again from its slot; the steps
/// before it are complete and the ones after it have not touched anything yet.
struct SaveSlots {
    let journal: EditJournal
    let info: FileSaveInfo

    private static let headerSize = 16
    private static let entrySize = 16

    var slotSize: Int { SaveSlots.headerSize + info.maxEntries * SaveSlots.entrySize + info.batchSize + 8 }

    /// Takes the room both slots need, so that no step fails later for lack of it.
    func reserve() throws {
        let total = slotSize * 2
        let zeros = [UInt8](repeating: 0, count: min(total, 1 << 20))
        var written = 0
        try zeros.withUnsafeBytes { buffer in
            while written < total {
                let n = min(buffer.count, total - written)
                try journal.writeRaw(at: info.slotBase + written, UnsafeRawBufferPointer(rebasing: buffer[0..<n]))
                written += n
            }
        }
        try journal.file.sync()
    }

    /// Records step `sequence`: where its bytes go and the bytes themselves. Returns
    /// once this is safely on disk.
    func write(sequence: Int, entries: [MoveChunk], data: UnsafeRawBufferPointer) throws {
        precondition(entries.count <= info.maxEntries && data.count <= info.batchSize)
        var head = ByteWriter()
        head.fixed64(UInt64(sequence))
        head.fixed32(UInt32(entries.count))
        head.fixed32(UInt32(data.count))
        for entry in entries {
            head.fixed64(UInt64(entry.dest))
            head.fixed64(UInt64(entry.length))
        }
        var hasher = JournalHasher(seed: info.sealChain)
        head.bytes.withUnsafeBytes { hasher.update($0) }
        hasher.update(data)
        var tail = ByteWriter()
        tail.fixed64(hasher.finish())
        let start = info.slotBase + (sequence % 2) * slotSize
        try head.bytes.withUnsafeBytes { try journal.writeRaw(at: start, $0) }
        try journal.writeRaw(at: start + head.bytes.count, data)
        try tail.bytes.withUnsafeBytes { try journal.writeRaw(at: start + head.bytes.count + data.count, $0) }
        try journal.file.sync()
    }

    /// The last step that was recorded completely.
    func latest() -> (sequence: Int, entries: [(dest: Int, length: Int)], data: [UInt8])? {
        var best: (sequence: Int, entries: [(dest: Int, length: Int)], data: [UInt8])?
        for slot in 0..<2 {
            let start = info.slotBase + slot * slotSize
            guard let head = try? readBytes(journal.file, start..<start + SaveSlots.headerSize) else { continue }
            var reader = ByteReader(head)
            guard let sequence = try? reader.fixed64(), let count = try? reader.fixed32(), let length = try? reader.fixed32(),
                sequence <= UInt64(Int.max), Int(count) <= info.maxEntries, Int(length) <= info.batchSize,
                Int(sequence) % 2 == slot
            else { continue }
            let entriesSize = Int(count) * SaveSlots.entrySize
            guard
                let rest = try? readBytes(
                    journal.file, start + SaveSlots.headerSize..<start + SaveSlots.headerSize + entriesSize + Int(length) + 8)
            else { continue }
            var hasher = JournalHasher(seed: info.sealChain)
            (head + rest[0..<entriesSize]).withUnsafeBytes { hasher.update($0) }
            rest.withUnsafeBytes { hasher.update(UnsafeRawBufferPointer(rebasing: $0[entriesSize..<entriesSize + Int(length)])) }
            var body = ByteReader(rest)
            var entries: [(dest: Int, length: Int)] = []
            var total = 0
            var valid = true
            for _ in 0..<Int(count) {
                guard let dest = try? body.fixed64(), let size = try? body.fixed64(),
                    dest <= UInt64(Int.max) / 2, size <= UInt64(length)
                else {
                    valid = false
                    break
                }
                entries.append((Int(dest), Int(size)))
                total += Int(size)
            }
            body.position = entriesSize + Int(length)
            guard valid, total == Int(length), let check = try? body.fixed64(), check == hasher.finish() else { continue }
            if best == nil || Int(sequence) > best!.sequence {
                best = (Int(sequence), entries, Array(rest[entriesSize..<entriesSize + Int(length)]))
            }
        }
        return best
    }
}

/// What was found beside a file that was opened, for the user to decide about.
public enum JournalFinding: Sendable, Equatable {
    /// Edits that were made and never saved (the program was closed without them).
    case edits(count: Int, lastChange: Date?)
    /// A save was interrupted: the file on disk is half old, half new.
    case interruptedSave
    /// A journal that cannot be applied to the file as it is now.
    case unusable(reason: CodedText)
}

extension Document {
    // MARK: State

    /// Whether edits are written to a journal beside the file as they are made.
    public var isJournaling: Bool { journal.enabled }

    /// Why edits are not journaled although `isJournaling`: the journal cannot be
    /// written, or the file is open elsewhere. Nil when all is well.
    public var journalProblem: CodedText? { journal.enabled ? journal.problem : nil }

    /// A journal that an earlier session left beside the file. Until it is restored,
    /// finished or discarded, the document must not be edited.
    public var foundJournal: JournalFinding? {
        guard let found = journal.found else { return nil }
        switch found.kind {
        case .edits: return .edits(count: found.edits, lastChange: found.lastChange)
        case .fileSave, .memorySave: return .interruptedSave
        case .unusable(let reason): return .unusable(reason: reason)
        }
    }

    /// Switches journaling. Switching it off removes the journal; switching it on
    /// for a document with unsaved edits writes them all into a new one.
    public func setJournaling(_ on: Bool) {
        guard on != journal.enabled else { return }
        journal.enabled = on
        journal.problem = nil
        if on {
            if differsFromBase { _ = journalWriter() }
        } else if journal.sealed == nil {
            journal.writer?.remove()
            journal.writer = nil
        }
    }

    /// The file a journal would describe; nil while the document has no file.
    var journalTarget: String? {
		if let hosted = journal.hosted { return hosted.name }
        guard let path, original is FileSource || diskCopy != nil else { return nil }
        return Document.destination(of: path)
    }

    /// True when the content is not simply the original, start to end.
    var differsFromBase: Bool {
        if table.pieces.isEmpty { return original.count != 0 }
        guard table.pieces.count == 1 else { return true }
        let piece = table.pieces[0]
        return piece.source != 0 || piece.offset != 0 || piece.length != original.count
    }

    private var journalCandidates: [String] {
		if let hosted = journal.hosted { return [hosted.journalPath] }
        guard let target = journalTarget else { return [] }
        return [JournalLocation.beside(target), JournalLocation.fallback(for: target, in: tuning.journalDirectory)]
            .compactMap { $0 }
    }

    // MARK: Writing

    /// The journal to append to, created on first use; nil when edits are not journaled.
    func journalWriter() -> EditJournal? {
        guard journal.enabled, !journal.replaying, !journal.unprotectedSave, journal.problem == nil, journal.found == nil,
            journal.sealed == nil
        else { return nil }
        if let writer = journal.writer { return writer }
        guard let target = journalTarget else { return nil }
        let candidates = journalCandidates
        if let taken = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) {
            journal.problem = CodedText(.journalTaken, ["path": .plain(taken)])
            return nil
        }
        let header = JournalHeader(
            path: target, identity: (original as? FileSource)?.file.identity() ?? diskCopy?.identity,
            baseSize: original.count, modified: stamp?.modified, contentCheck: journal.hosted?.check)
        var failure: Error?
        for candidate in candidates {
            do {
                journal.writer = try EditJournal(creatingAt: candidate, header: header, wrap: tuning.wrapFile)
                break
            } catch {
                failure = failure ?? error
            }
        }
        guard let writer = journal.writer else {
            journal.problem = failure.map { CodedText(.journalWriteFailed, ["error": .error($0)]) } ?? CodedText(.journalNotWritable)
            return nil
        }
        // Edits made before the journal existed: the whole present state goes in as one edit.
        if differsFromBase {
            do {
                journal.addBase = 0
                try writeAdd(writer, try add.bytes(in: 0..<add.count))
                var payload = ByteWriter()
                payload.byte(0)
                payload.number(0)
                payload.number(original.count)
                try encode(segments(of: table.pieces, writer), into: &payload)
                try writer.append(JournalRecord.edit, payload.bytes)
                try writer.flush()
            } catch {
                journalFailed(error)
                return nil
            }
        }
        return writer
    }

    private func journalFailed(_ error: Error) {
        journal.problem = CodedText(.journalWriteFailed, ["error": .error(error)])
    }

    /// Appends `bytes` as `add` records (several if there are very many).
    private func writeAdd(_ writer: EditJournal, _ bytes: [UInt8]) throws {
        let most = 64 << 20
        guard bytes.count > most else {
            if !bytes.isEmpty { try writer.append(JournalRecord.add, bytes) }
            return
        }
        try bytes.withUnsafeBytes { buffer in
            var position = 0
            while position < buffer.count {
                let n = min(most, buffer.count - position)
                try writer.appendLarge(JournalRecord.add, UnsafeRawBufferPointer(rebasing: buffer[position..<position + n]))
                position += n
            }
        }
    }

    private typealias Segment = (tag: UInt8, offset: Int, length: Int)

    /// Pieces as the journal names them: a range of the original file, or a range
    /// of the bytes the journal itself holds. Bytes that were added before the
    /// journal was started are put into it now.
    private func segments(of pieces: [Piece], _ writer: EditJournal) throws -> [Segment] {
        var result: [Segment] = []
        for piece in pieces where piece.length > 0 {
            guard piece.source == 1 else {
                result.append((0, piece.offset, piece.length))
                continue
            }
            var offset = piece.offset
            var length = piece.length
            if offset < journal.addBase {
                let early = min(length, journal.addBase - offset)
                let bytes = try add.bytes(in: offset..<offset + early)
                let copy = appendToAdd(bytes).range
                try writeAdd(writer, bytes)
                result.append((1, copy.lowerBound - journal.addBase, early))
                offset += early
                length -= early
            }
            if length > 0 { result.append((1, offset - journal.addBase, length)) }
        }
        return result
    }

    private func encode(_ segments: [Segment], into payload: inout ByteWriter) throws {
        payload.number(segments.count)
        for segment in segments {
            payload.byte(segment.tag)
            payload.number(segment.offset)
            payload.number(segment.length)
        }
    }

    private func journaling(_ body: (EditJournal) throws -> Void) {
        guard let writer = journalWriter() else { return }
        do { try body(writer) } catch { journalFailed(error) }
    }

    /// Bytes were appended to the add buffer.
    func journalAdd(_ bytes: [UInt8]) {
        journaling { try writeAdd($0, bytes) }
    }

    /// `removed` bytes at `offset` are about to be replaced by `pieces`.
    func journalEdit(offset: Int, removed: Int, pieces: [Piece], coalesce: Bool) {
        journaling { writer in
            let segments = try segments(of: pieces, writer)
            var payload = ByteWriter()
            payload.byte(coalesce ? 1 : 0)
            payload.number(offset)
            payload.number(removed)
            try encode(segments, into: &payload)
            try writer.append(JournalRecord.edit, payload.bytes)
        }
    }

    func journalRanges(_ ranges: [Range<Int>], replacement: Piece?) {
        journaling { writer in
            let segments = try segments(of: replacement.map { [$0] } ?? [], writer)
            var payload = ByteWriter()
            payload.number(ranges.count)
            var position = 0
            for range in ranges {
                payload.number(range.lowerBound - position)
                payload.number(range.count)
                position = range.upperBound
            }
            try encode(segments, into: &payload)
            try writer.append(JournalRecord.ranges, payload.bytes)
        }
    }

    /// `group` is about to be reverted (an undo or a redo). The journal gets what
    /// that does to the content, so reading it back needs no history.
    func journalRevert(_ type: UInt8, _ group: [EditRecord]) {
        journaling { writer in
            var parts: [(offset: Int, removed: Int, segments: [Segment])] = []
            for edit in group.reversed() {
                parts.append((edit.offset, edit.insertedLength, try segments(of: edit.removed, writer)))
            }
            var payload = ByteWriter()
            payload.number(parts.count)
            for part in parts {
                payload.number(part.offset)
                payload.number(part.removed)
                try encode(part.segments, into: &payload)
            }
            try writer.append(type, payload.bytes)
        }
    }

    func journalGroup(begin: Bool) {
        journaling { try $0.append(begin ? JournalRecord.groupBegin : JournalRecord.groupEnd) }
    }

    /// Call at the end of every edit: what was collected goes to the system, and
    /// from then on survives this program.
    func journalFlush() {
        guard let writer = journal.writer, journal.problem == nil, journal.sealed == nil else { return }
        do { try writer.flush() } catch { journalFailed(error) }
    }

    /// Has the disk told to keep what was written so far. Does not wait: call it
    /// about once a second.
    public func syncJournal() {
        guard journal.problem == nil, journal.sealed == nil else { return }
        journal.writer?.syncSoon()
    }

    /// The content now equals a file again (after a save or a reload): the journal
    /// has nothing left to say, and the next edit starts a new one.
    func journalEpochEnded(keepsAddBuffer: Bool) {
        journal.writer?.remove()
        journal.writer = nil
        journal.sealed = nil
        journal.problem = nil
        journal.addBase = keepsAddBuffer ? add.count : 0
    }

    /// The document is being closed in an orderly way: its journal is not needed.
    /// A journal that was found and not decided about stays.
    public func closeJournal() {
        // A save that stopped half-way can still be finished from it.
        guard journal.sealed == nil else { return }
        journal.writer?.remove()
        journal.writer = nil
    }

    /// Lets go of the journal as a crash would: the file stays as it is.
    func abandonJournal() {
        try? journal.writer?.flush()
        journal.writer?.file.unlock()
        journal.found?.file.unlock()
        journal.writer = nil
        journal.found = nil
        journal.sealed = nil
        journal.enabled = false
    }

    // MARK: Finding a journal

    /// Looks for a journal that an earlier session left for this file.
    func lookForJournal() {
        guard journal.enabled, journal.found == nil, let target = journalTarget else { return }
        for candidate in journalCandidates where FileManager.default.fileExists(atPath: candidate) {
            guard let opened = try? openFile(path: candidate, mode: .readWrite) else {
                journal.problem = CodedText(.journalCannotOpen, ["path": .plain(candidate)])
                return
            }
            let file = tuning.wrapFile?(opened) ?? opened
            #if !os(Windows)
            guard file.tryLock() else {
                journal.problem = CodedText(.journalFileOpenElsewhere)
                return
            }
            #endif
            if let found = Document.examine(file, path: candidate, target: target, hosted: journal.hosted) {
                journal.found = found
                return
            }
            // Nothing in it: as good as none.
            file.unlock()
            try? FileManager.default.removeItem(atPath: candidate)
        }
    }

    /// Reads a journal through and says what it is. Nil if it holds nothing.
    static func examine(
		_ file: any RandomAccessFile, path: String, target: String, hosted: HostedContent? = nil
	) -> FoundJournal? {
        let size = (try? file.size()) ?? 0
        var found = FoundJournal(path: path, file: file, size: size, kind: .edits)
        found.lastChange = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        let header: JournalHeader
        let end: Int
        let chain: UInt64
        switch JournalHeader.read(file, size: size) {
        case .header(let read, let headerEnd, let headerChain):
            (header, end, chain) = (read, headerEnd, headerChain)
        case .incomplete:
            return nil
        case .foreign:
            found.kind = .unusable(CodedText(.journalDamaged))
            return found
        }
        guard header.path == target else {
            found.kind = .unusable(CodedText(.journalOfOtherFile, ["path": .plain(header.path)]))
            return found
        }
        found.headerEnd = end
        found.headerChain = chain
        found.editsEnd = end
        found.editsChain = chain
        var reader = JournalReader(file: file, size: size, position: end, chain: chain)
        var kind = FoundJournal.Kind.edits
        scan: while let (type, payload) = reader.next() {
            switch type {
            case JournalRecord.edit, JournalRecord.ranges, JournalRecord.undo, JournalRecord.redo:
                found.edits += 1
                fallthrough
            case JournalRecord.add, JournalRecord.groupBegin, JournalRecord.groupEnd:
                found.editsEnd = reader.position
                found.editsChain = reader.chain
            case JournalRecord.saveFile:
                var fields = ByteReader(payload)
                guard let oldCount = try? fields.number(), let newCount = try? fields.number(),
                    let batchSize = try? fields.number(), let maxEntries = try? fields.number(),
                    batchSize <= 1 << 30, maxEntries <= 1 << 20
                else { break scan }
                kind = .fileSave(
                    FileSaveInfo(
                        oldCount: oldCount, newCount: newCount, batchSize: batchSize, maxEntries: maxEntries,
                        slotBase: reader.position, sealChain: reader.chain))
                break scan
            case JournalRecord.saveMemory:
                var fields = ByteReader(payload)
                guard let newCount = try? fields.number() else { break scan }
                let info = MemorySaveInfo(newCount: newCount, writesStart: reader.position, chain: reader.chain)
                // Only a list of writes that was completed counts: before that the file was not touched.
                while let (next, _) = reader.next() {
                    if next == JournalRecord.saveCommit { kind = .memorySave(info) }
                    if next != JournalRecord.write { break }
                }
                break scan
            default:
                break scan
            }
        }
        found.kind = kind
        let now = FileIdentity.of(path: target)
        if let then = header.identity, let now, then != now {
            found.kind = .unusable(CodedText(.journalFileReplaced))
            return found
        }
        if case .edits = kind {
            guard found.edits > 0 else { return nil }
			if let hosted {
				if header.contentCheck != hosted.check || header.baseSize != hosted.size {
					found.kind = .unusable(CodedText(.journalContentChanged))
				}
				return found
			}
            let stamp = FileStamp.read(target)
            if stamp?.size != header.baseSize || (header.modified != nil && stamp?.modified != header.modified) {
                found.kind = .unusable(CodedText(.journalFileChanged))
            }
        }
        return found
    }

    /// Removes the journal that was found: its edits are given up.
    public func discardFoundJournal() {
        guard let found = journal.found else { return }
        found.file.unlock()
        try? FileManager.default.removeItem(atPath: found.path)
        journal.found = nil
    }

    // MARK: Reading a journal back

    /// Applies the edits of the journal that was found to this document, which
    /// must be untouched. The journal then goes on as this document's own.
    /// Returns how many edits came back, and whether that was all of them (a
    /// journal can be damaged at its end; what comes before still counts).
    @discardableResult
    public func restoreFoundJournal() throws -> (edits: Int, complete: Bool) {
        guard let found = journal.found, case .edits = found.kind else {
            throw RawEditError.journal(CodedText(.journalNothingToRestore))
        }
        guard !differsFromBase, undoStack.isEmpty, redoStack.isEmpty else {
            throw RawEditError.journal(CodedText(.journalAlreadyEdited))
        }
        let base = add.count
        var reader = JournalReader(file: found.file, size: found.editsEnd, position: found.headerEnd, chain: found.headerChain)
        let result = replay(&reader, addBase: base)
        let writer = EditJournal(continuing: found.file, path: found.path, position: result.end, chain: result.chain)
        try? writer.truncateToPosition()
        journal.writer = writer
        journal.addBase = base
        journal.found = nil
        return (result.edits, !result.damaged && result.end == found.editsEnd)
    }

    /// Reads records and does what they say. Stops at the first one that cannot
    /// be done; `end` and `chain` are where the journal is good up to.
    func replay(_ reader: inout JournalReader, addBase: Int) -> (edits: Int, end: Int, chain: UInt64, damaged: Bool) {
        journal.replaying = true
        defer {
            // A crash inside a group of edits: the group ends where the journal does.
            while groupDepth > 0 { endGroup() }
            journal.replaying = false
        }
        var edits = 0
        var end = reader.position
        var chain = reader.chain
        while let (type, payload) = reader.next() {
            do {
                if try perform(type, payload, addBase: addBase) { edits += 1 }
            } catch {
                return (edits, end, chain, true)
            }
            end = reader.position
            chain = reader.chain
        }
        return (edits, end, chain, false)
    }

    private func pieces(_ reader: inout ByteReader, addBase: Int) throws -> [Piece] {
        let count = try reader.number()
        var result: [Piece] = []
        for _ in 0..<count {
            let tag = try reader.byte()
            let offset = try reader.number()
            let length = try reader.number()
            guard length > 0 else { throw JournalError.damaged }
            switch tag {
            case 0:
                guard offset <= original.count, length <= original.count - offset else { throw JournalError.damaged }
                result.append(Piece(source: 0, offset: offset, length: length))
            case 1:
                let held = add.count - addBase
                guard offset <= held, length <= held - offset else { throw JournalError.damaged }
                result.append(Piece(source: 1, offset: addBase + offset, length: length))
            default:
                throw JournalError.damaged
            }
        }
        return result
    }

    /// Does what one record says. Returns true if it was an edit.
    private func perform(_ type: UInt8, _ payload: [UInt8], addBase: Int) throws -> Bool {
        var reader = ByteReader(payload)
        switch type {
        case JournalRecord.add:
            _ = appendToAdd(payload)
            return false
        case JournalRecord.edit:
            let flags = try reader.byte()
            let offset = try reader.number()
            let removed = try reader.number()
            let new = try pieces(&reader, addBase: addBase)
            guard reader.isAtEnd, offset <= count, removed <= count - offset else { throw JournalError.damaged }
            if removed == 0, new.isEmpty { return false }
            record(apply(offset..<offset + removed, new), coalesce: flags & 1 != 0)
            return true
        case JournalRecord.ranges:
            let howMany = try reader.number()
            guard howMany > 0 else { throw JournalError.damaged }
            var ranges: [Range<Int>] = []
            var position = 0
            for _ in 0..<howMany {
                let gap = try reader.number()
                let length = try reader.number()
                guard gap <= count - position, length <= count - position - gap else { throw JournalError.damaged }
                ranges.append(position + gap..<position + gap + length)
                position += gap + length
            }
            let replacement = try pieces(&reader, addBase: addBase)
            guard reader.isAtEnd, replacement.count <= 1 else { throw JournalError.damaged }
            replaceRanges(ranges, replacement: replacement.first)
            return true
        case JournalRecord.undo, JournalRecord.redo:
            let howMany = try reader.number()
            var parts: [(range: Range<Int>, new: [Piece])] = []
            var length = count
            for _ in 0..<howMany {
                let offset = try reader.number()
                let removed = try reader.number()
                let new = try pieces(&reader, addBase: addBase)
                guard offset <= length, removed <= length - offset else { throw JournalError.damaged }
                length += new.reduce(0) { $0 + $1.length } - removed
                parts.append((offset..<offset + removed, new))
            }
            guard reader.isAtEnd, groupDepth == 0, !parts.isEmpty else { throw JournalError.damaged }
            let inverse = parts.map { apply($0.range, $0.new) }
            // The history is kept in step where it is known. Where it is not (edits
            // from before a save, which the journal does not hold), the content is
            // still right, and what was undone can be redone.
            if type == JournalRecord.undo {
                if undoStack.isEmpty { savedDepth = savedDepth.map { $0 + 1 } } else { undoStack.removeLast() }
                redoStack.append(inverse)
            } else {
                if !redoStack.isEmpty { redoStack.removeLast() }
                undoStack.append(inverse)
            }
            return true
        case JournalRecord.groupBegin:
            beginGroup()
            return false
        case JournalRecord.groupEnd:
            guard groupDepth > 0 else { throw JournalError.damaged }
            endGroup()
            return false
        default:
            throw JournalError.damaged
        }
    }

    // MARK: Protecting a save in place

    /// Whether the save in place that is about to start can be finished from the
    /// journal if it is interrupted. Throws when it should be but cannot, unless
    /// `unprotected` says the user accepts that.
    func protectsSaveInPlace(unprotected: Bool) throws -> Bool {
        guard journal.enabled else { return false }
        if journal.sealed != nil { return true }
        if journalWriter() != nil { return true }
        guard unprotected else {
            throw RawEditError.saveNotProtected(reason: journal.problem ?? CodedText(.journalNone))
        }
        // A journal that stopped being written says nothing true about this save.
        journal.writer?.remove()
        journal.writer = nil
        return false
    }

    /// Announces a save in place of a document that reads its file. From here on
    /// the journal is what an interrupted save is finished from.
    func sealFileSave(oldCount: Int, newCount: Int, movedBytes: Int, moves: Int) throws -> SaveSlots {
        guard let writer = journalWriter() else {
            throw RawEditError.saveNotProtected(reason: journal.problem ?? CodedText(.journalNone))
        }
        let batchSize = min(tuning.journalBatchSize, movedBytes)
        let maxEntries = min(tuning.journalMaxEntries, max(moves, 1))
        var payload = ByteWriter()
        payload.number(oldCount)
        payload.number(newCount)
        payload.number(batchSize)
        payload.number(maxEntries)
        do {
            try writer.flush()
        } catch {
            throw RawEditError.saveNotProtected(reason: CodedText(.journalWriteFailed, ["error": .error(error)]))
        }
        let rollback = (writer.position, writer.chain)
        do {
            try writer.append(JournalRecord.saveFile, payload.bytes)
            try writer.flush()
            let slots = SaveSlots(
                journal: writer,
                info: FileSaveInfo(
                    oldCount: oldCount, newCount: newCount, batchSize: batchSize, maxEntries: maxEntries,
                    slotBase: writer.position, sealChain: writer.chain))
            // Either way the announcement is on disk before the file is touched.
            if movedBytes > 0 { try slots.reserve() } else { try writer.sync() }
            journal.sealed = SealedSave(kind: .file(slots.info), version: version)
            return slots
        } catch {
            writer.rollBack(to: rollback.0, chain: rollback.1)
            throw RawEditError.saveNotProtected(reason: CodedText(.journalWriteFailed, ["error": .error(error)]))
        }
    }

    /// Announces a save in place of a document in memory: everything it writes
    /// goes into the journal first.
    func sealMemorySave(content: [UInt8]) throws {
        guard let writer = journalWriter() else {
            throw RawEditError.saveNotProtected(reason: journal.problem ?? CodedText(.journalNone))
        }
        do {
            try writer.flush()
        } catch {
            throw RawEditError.saveNotProtected(reason: CodedText(.journalWriteFailed, ["error": .error(error)]))
        }
        let rollback = (writer.position, writer.chain)
        do {
            var begin = ByteWriter()
            begin.number(content.count)
            try writer.append(JournalRecord.saveMemory, begin.bytes)
            let most = 16 << 20
            var doc = 0
            for piece in table.pieces {
                let end = doc + piece.length
                if piece.source != 0 || piece.offset != doc {
                    var position = doc
                    while position < end {
                        let n = min(most, end - position)
                        var record = ByteWriter()
                        record.number(position)
                        record.bytes.append(contentsOf: content[position..<position + n])
                        try writer.append(JournalRecord.write, record.bytes)
                        position += n
                    }
                }
                doc = end
            }
            try writer.append(JournalRecord.saveCommit)
            try writer.sync()
        } catch {
            writer.rollBack(to: rollback.0, chain: rollback.1)
            throw RawEditError.saveNotProtected(reason: CodedText(.journalWriteFailed, ["error": .error(error)]))
        }
        journal.sealed = SealedSave(kind: .memory, version: version)
    }

    /// A protected save failed after it had begun: the journal stays, so that
    /// opening the file again can finish it.
    func saveWasInterrupted(_ error: Error) {
        guard journal.sealed != nil else { return }
        journal.problem = CodedText(.journalSaveInterrupted, ["error": .error(error)])
    }

    // MARK: Finishing an interrupted save

    /// Finishes the save that the found journal says was interrupted, then shows
    /// the file as it is after that save.
    public func finishInterruptedSave(progress: ((_ written: Int, _ total: Int) -> Void)? = nil) throws {
        guard let found = journal.found, let target = journalTarget else {
            throw RawEditError.journal(CodedText(.journalNoSaveToFinish))
        }
        switch found.kind {
        case .memorySave(let info):
            let opened = try openFile(path: target, mode: .readWrite)
            let file = tuning.wrapFile?(opened) ?? opened
            var reader = JournalReader(file: found.file, size: found.size, position: info.writesStart, chain: info.chain)
            var done = 0
            let total = max(found.size - info.writesStart, 1)
            while let (type, payload) = reader.next(), type == JournalRecord.write {
                var fields = ByteReader(payload)
                let position = try fields.number()
                try payload.withUnsafeBytes { bytes in
                    try file.write(at: position, from: UnsafeRawBufferPointer(rebasing: bytes[fields.position...]))
                }
                done += payload.count
                progress?(min(done, total), total)
            }
            try file.truncate(to: info.newCount)
            try file.sync()
        case .fileSave(let info):
            let source = try FileSource(path: target, declaredCount: info.oldCount)
            let helper = Document(source: source, path: path, options: Options(memory: .never), tuning: tuning)
            var reader = JournalReader(
                file: found.file, size: found.editsEnd, position: found.headerEnd, chain: found.headerChain)
            let result = helper.replay(&reader, addBase: 0)
            guard !result.damaged, result.end == found.editsEnd, helper.count == info.newCount else {
                throw RawEditError.journal(CodedText(.journalDoesNotMatch))
            }
            helper.journal.enabled = true
            helper.journal.writer = EditJournal(
                continuing: found.file, path: found.path, position: info.slotBase, chain: info.sealChain)
            helper.journal.sealed = SealedSave(kind: .file(info), version: helper.version)
            // Ends with the journal removed.
            try helper.saveInPlace(path: target, plan: helper.resumedPlan(), protected: true, progress: progress)
        case .edits, .unusable:
            throw RawEditError.journal(CodedText(.journalNoSaveToFinish))
        }
        found.file.unlock()
        try? FileManager.default.removeItem(atPath: found.path)
        journal.found = nil
        try reloadFromDisk()
    }
}
