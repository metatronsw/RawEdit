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
	/// `writer` may hold changes from outside and what is on its way to others: older versions
	/// of RawEdit cannot read that, and are told so by the header.
	var isShared = false
	/// Read back, for the next edit.
	var readCuts: [[UInt8]] = []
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

/// A save that writes a whole copy over the file, because nothing can be put beside it.
struct CopySaveInfo {
	var count: Int
	/// Of the copy, in `Document.ownFolder`.
	var name: String
}

struct SealedSave {
    enum Kind {
        case file(FileSaveInfo)
        case memory
		case copy(CopySaveInfo)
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
		case copySave(CopySaveInfo)
        case unusable(CodedText)
    }

    let path: String
    let file: any RandomAccessFile
    var size: Int
    var kind: Kind
	var isShared = false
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
        case .fileSave, .memorySave, .copySave: return .interruptedSave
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
            baseSize: original.count, modified: stamp?.modified, contentCheck: journal.hosted?.check,
			isShared: outgoing != nil || journal.isShared)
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
		journal.isShared = header.isShared
        // Edits made before the journal existed: the whole present state goes in as one edit.
        if differsFromBase || outgoing != nil {
            do {
			  if differsFromBase {
                journal.addBase = 0
                try writeAdd(writer, try add.bytes(in: 0..<add.count))
                var payload = ByteWriter()
                payload.byte(0)
                payload.number(0)
                payload.number(original.count)
                try encode(segments(of: table.pieces, writer), into: &payload)
                try writer.append(JournalRecord.edit, payload.bytes)
			  }
				try writeOutgoing(writer)
                try writer.flush()
            } catch {
                journalFailed(error)
                return nil
            }
        }
        return writer
    }

    fileprivate func journalFailed(_ error: Error) {
        journal.problem = CodedText(.journalWriteFailed, ["error": .error(error)])
    }

    /// Appends `bytes` as `add` records (several if there are very many).
    fileprivate func writeAdd(_ writer: EditJournal, _ bytes: [UInt8]) throws {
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

    fileprivate typealias Segment = (tag: UInt8, offset: Int, length: Int)

    /// Pieces as the journal names them: a range of the original file, or a range
    /// of the bytes the journal itself holds. Bytes that were added before the
    /// journal was started are put into it now.
    fileprivate func segments(of pieces: [Piece], _ writer: EditJournal) throws -> [Segment] {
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

    fileprivate func encode(_ segments: [Segment], into payload: inout ByteWriter) throws {
        payload.number(segments.count)
        for segment in segments {
            payload.byte(segment.tag)
            payload.number(segment.offset)
            payload.number(segment.length)
        }
    }

    fileprivate func journaling(_ body: (EditJournal) throws -> Void) {
        guard let writer = journalWriter() else { return }
        do { try body(writer) } catch { journalFailed(error) }
    }

    /// Has the disk told to keep what was written so far. Does not wait: call it
    /// about once a second.
    public func syncJournal() {
        guard journal.problem == nil, journal.sealed == nil else { return }
        journal.writer?.syncSoon()
    }

	/// Before the program is put to rest (an app that is not in front on iOS): every edit is on
	/// disk when this returns, and the journal is not held.
	public func restJournal() {
		guard journal.problem == nil, let writer = journal.writer else { return }
		do { try writer.rest() } catch { if journal.sealed == nil { journalFailed(error) } }
	}
	/// The program goes on.
	public func wakeJournal() { journal.writer?.wake() }

    /// The content now equals a file again (after a save or a reload): the journal
    /// has nothing left to say, and the next edit starts a new one.
    func journalEpochEnded(keepsAddBuffer: Bool) {
        journal.writer?.remove()
        journal.writer = nil
		journal.isShared = false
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
        guard JournalLocation.settled(header.path) == JournalLocation.settled(target) else {
            found.kind = .unusable(CodedText(.journalOfOtherFile, ["path": .plain(header.path)]))
            return found
        }
		found.isShared = header.isShared
        found.headerEnd = end
        found.headerChain = chain
        found.editsEnd = end
        found.editsChain = chain
        var reader = JournalReader(file: file, size: size, position: end, chain: chain)
        var kind = FoundJournal.Kind.edits
        scan: while let (type, payload) = reader.next() {
            switch type {
            case JournalRecord.edit, JournalRecord.ranges, JournalRecord.undo, JournalRecord.redo, JournalRecord.outside:
                found.edits += 1
                fallthrough
            case JournalRecord.add, JournalRecord.groupBegin, JournalRecord.groupEnd,
				JournalRecord.cuts, JournalRecord.outgoing, JournalRecord.taken, JournalRecord.acknowledged:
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
			case JournalRecord.saveCopy:
				var fields = ByteReader(payload)
				guard let count = try? fields.number() else { break scan }
				kind = .copySave(CopySaveInfo(count: count, name: String(decoding: payload[fields.position...], as: UTF8.self)))
				break scan
            default:
                break scan
            }
        }
        found.kind = kind
        let now = FileIdentity.of(path: target)
		// (The number of the device is not looked at: it can be another one after a restart.)
        if let then = header.identity, let now, then.inode != now.inode {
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
		journal.isShared = found.isShared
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
			journal.readCuts = []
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

	/// The `index`-th replacement of a record.
	private func editAsRead(_ range: Range<Int>, _ new: [Piece], _ index: Int) throws -> EditRecord {
		var cuts: Cuts?
		if index < journal.readCuts.count, !journal.readCuts[index].isEmpty {
			cuts = Cuts(bytes: journal.readCuts[index], old: range.count, new: new.reduce(0) { $0 + $1.length })
			if cuts == nil { throw JournalError.damaged }
		}
		return editAsRead(range, new, cuts: cuts, isExact: journal.isShared)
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
            record(try editAsRead(offset..<offset + removed, new, 0), coalesce: flags & 1 != 0)
			journal.readCuts = []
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
			// Where text came in from outside since, the step has to be worked out again as it was
			// then: what it leaves behind for the steps below it is not in the journal.
			let top = type == JournalRecord.undo ? undoStack.last : redoStack.last
			if let top, top.hasOutside, (type == JournalRecord.undo ? undo() : redo()) != nil {
				journal.readCuts = []
				return true
			}
            let inverse = try parts.enumerated().map { try editAsRead($1.range, $1.new, $0) }
			journal.readCuts = []
            // The history is kept in step where it is known. Where it is not (edits
            // from before a save, which the journal does not hold), the content is
            // still right, and what was undone can be redone.
            if type == JournalRecord.undo {
                if undoStack.isEmpty { savedDepth = savedDepth.map { $0 + 1 } } else { undoStack.removeLast() }
                redoStack.append(UndoStep(edits: inverse))
            } else {
                if !redoStack.isEmpty { redoStack.removeLast() }
                undoStack.append(UndoStep(edits: inverse))
            }
            return true
        case JournalRecord.groupBegin:
            beginGroup()
            return false
        case JournalRecord.groupEnd:
            guard groupDepth > 0 else { throw JournalError.damaged }
            endGroup()
            return false
		case JournalRecord.outside:
			let howMany = try reader.number()
			var places: [(base: Int, removed: Int, inserted: Int)] = []
			for _ in 0..<howMany { places.append((try reader.number(), try reader.number(), try reader.number())) }
			let put = try pieces(&reader, addBase: addBase)
			let length = count - (outgoing?.growth ?? 0)
			var bytes = try put.first.map { try add.bytes(in: $0.sourceRange) } ?? []
			guard reader.isAtEnd, groupDepth == 0, howMany > 0, put.count <= 1, put.first?.source != 0,
				places.reduce(0, { $0 + $1.inserted }) == bytes.count
			else { throw JournalError.damaged }
			var change = Delta<InsertedBytes>.Builder()
			var position = 0
			for place in places {
				guard place.base >= position, place.base <= length, place.removed <= length - place.base else { throw JournalError.damaged }
				change.retain(place.base - position)
				change.insert(InsertedBytes(Array(bytes.prefix(place.inserted))))
				bytes.removeFirst(place.inserted)
				change.remove(place.removed)
				position = place.base + place.removed
			}
			applyOutside(change.finish(), put.first)
			return true
		case JournalRecord.cuts:
			while !reader.isAtEnd {
				let length = try reader.number()
				guard length <= payload.count - reader.position else { throw JournalError.damaged }
				journal.readCuts.append(Array(payload[reader.position..<reader.position + length]))
				reader.position += length
			}
			return false
		case JournalRecord.outgoing:
			outgoing = try readOutgoing(&reader)
			guard reader.isAtEnd else { throw JournalError.damaged }
			return false
		case JournalRecord.taken:
			guard takeChanges() != nil else { throw JournalError.damaged }
			return false
		case JournalRecord.acknowledged:
			let howMany = try reader.number()
			guard let sent = outgoing?.sent, howMany > 0, howMany <= sent.count else { throw JournalError.damaged }
			acknowledge(upTo: sent[howMany - 1].number)
			return false
        default:
            throw JournalError.damaged
        }
    }

	// MARK: What is on its way to others

	/// The state of `takeChanges` and `acknowledge`, as it is at the start of a journal.
	fileprivate func writeOutgoing(_ writer: EditJournal) throws {
		guard journal.isShared else { return }
		var payload = ByteWriter()
		payload.byte(outgoing == nil ? 0 : 1)
		func put(_ delta: Delta<InsertedBytes>) {
			payload.number(delta.hunks.count)
			for hunk in delta.hunks {
				payload.number(hunk.base)
				payload.number(hunk.removed)
				payload.number(hunk.inserted.count)
				payload.bytes.append(contentsOf: hunk.inserted.bytes)
			}
		}
		if let outgoing {
			payload.number(outgoing.lastNumber)
			payload.number(outgoing.sent.count)
			for batch in outgoing.sent {
				payload.number(batch.number)
				put(batch.delta)
			}
			put(outgoing.pending)
		}
		try writer.append(JournalRecord.outgoing, payload.bytes)
	}

	private func readOutgoing(_ reader: inout ByteReader) throws -> Outgoing? {
		guard try reader.byte() != 0 else { return nil }
		func delta(_ reader: inout ByteReader) throws -> Delta<InsertedBytes> {
			var result = Delta<InsertedBytes>.Builder()
			var position = 0
			for _ in 0..<(try reader.number()) {
				let base = try reader.number(), removed = try reader.number(), inserted = try reader.number()
				guard base >= position, inserted <= reader.bytes.count - reader.position else { throw JournalError.damaged }
				result.retain(base - position)
				result.insert(InsertedBytes(Array(reader.bytes[reader.position..<reader.position + inserted])))
				reader.position += inserted
				result.remove(removed)
				position = base + removed
			}
			return result.finish()
		}
		var result = Outgoing()
		result.lastNumber = try reader.number()
		for _ in 0..<(try reader.number()) { result.sent.append((try reader.number(), try delta(&reader))) }
		result.pending = try delta(&reader)
		return result
	}

	/// The journal was started as one that has nothing from outside: starts it again, with the
	/// present state as one edit.
	private func shareJournal() {
		guard !journal.isShared, journal.writer != nil, journal.sealed == nil else { return }
		journal.isShared = true
		journal.writer?.remove()
		journal.writer = nil
		// What was added so far is not in the new one (unless the present state needs it).
		journal.addBase = add.count
		_ = journalWriter()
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

	/// Announces that the copy `name` is about to be written over the file.
	func sealCopySave(name: String) throws -> CopySaveInfo {
        guard let writer = journalWriter() else {
            throw RawEditError.saveNotProtected(reason: journal.problem ?? CodedText(.journalNone))
        }
		let info = CopySaveInfo(count: count, name: name)
		var payload = ByteWriter()
		payload.number(info.count)
		payload.bytes.append(contentsOf: Array(name.utf8))
		var rollback: (Int, UInt64)?
		do {
			try writer.flush()
			rollback = (writer.position, writer.chain)
			try writer.append(JournalRecord.saveCopy, payload.bytes)
			try writer.sync()
		} catch {
			if let rollback { writer.rollBack(to: rollback.0, chain: rollback.1) }
            throw RawEditError.saveNotProtected(reason: CodedText(.journalWriteFailed, ["error": .error(error)]))
		}
		journal.sealed = SealedSave(kind: .copy(info), version: version)
		return info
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
		var used: String?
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
		case .copySave(let info):
			guard let copy = ownFile(info.name), FileStamp.read(copy)?.size == info.count else {
				throw RawEditError.journal(CodedText(.journalDoesNotMatch))
			}
			try writeCopy(copy, over: target, progress: progress)
			used = copy
        case .edits, .unusable:
            throw RawEditError.journal(CodedText(.journalNoSaveToFinish))
        }
        found.file.unlock()
        try? FileManager.default.removeItem(atPath: found.path)
		if let used { try? FileManager.default.removeItem(atPath: used) }
        journal.found = nil
        try reloadFromDisk()
    }
}

// Every edit of the text comes by here, before it is made.
extension Document: EditRecorder {
	package func willEdit() -> Bool { journalWriter() != nil }

	/// Bytes were appended to the add buffer.
	package func didAdd(_ bytes: [UInt8]) {
		journaling { try writeAdd($0, bytes) }
	}

	private func write(_ cuts: [Cuts?], _ writer: EditJournal) throws {
		guard journal.isShared, cuts.contains(where: { $0 != nil }) else { return }
		var payload = ByteWriter()
		for cuts in cuts {
			let bytes = cuts?.bytes ?? []
			payload.number(bytes.count)
			payload.bytes.append(contentsOf: bytes)
		}
		try writer.append(JournalRecord.cuts, payload.bytes)
	}

	package func willReplace(_ range: Range<Int>, with pieces: [Piece], coalesce: Bool, cuts: Cuts?) {
		journaling { writer in
			try write([cuts], writer)
			let segments = try segments(of: pieces, writer)
			var payload = ByteWriter()
			payload.byte(coalesce ? 1 : 0)
			payload.number(range.lowerBound)
			payload.number(range.count)
			try encode(segments, into: &payload)
			try writer.append(JournalRecord.edit, payload.bytes)
		}
	}

	package func willReplace(_ ranges: [Range<Int>], with replacement: Piece?) {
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

	/// The journal gets what an undo or a redo does to the content, so reading it back needs
	/// no history.
	package func willRevert(_ edits: [EditRecord], isUndo: Bool) {
		journaling { writer in
			try write(edits.reversed().map { $0.cuts?.swapped }, writer)
			var parts: [(offset: Int, removed: Int, segments: [Segment])] = []
			for edit in edits.reversed() {
				parts.append((edit.offset, edit.insertedLength, try segments(of: edit.removed, writer)))
			}
			var payload = ByteWriter()
			payload.number(parts.count)
			for part in parts {
				payload.number(part.offset)
				payload.number(part.removed)
				try encode(part.segments, into: &payload)
			}
			try writer.append(isUndo ? JournalRecord.undo : JournalRecord.redo, payload.bytes)
		}
	}

	package func group(begins: Bool) {
		journaling { try $0.append(begins ? JournalRecord.groupBegin : JournalRecord.groupEnd) }
	}

	package func willApplyOutside(_ change: Delta<InsertedLength>, _ piece: Piece?) {
		shareJournal()
		journaling { writer in
			let segments = try segments(of: piece.map { [$0] } ?? [], writer)
			var payload = ByteWriter()
			payload.number(change.hunks.count)
			for hunk in change.hunks {
				payload.number(hunk.base)
				payload.number(hunk.removed)
				payload.number(hunk.inserted.count)
			}
			try encode(segments, into: &payload)
			try writer.append(JournalRecord.outside, payload.bytes)
		}
	}

	package func outgoingChanged() {
		// A journal that starts later begins with the state as it is then.
		guard journal.writer != nil, !journal.replaying else { return }
		if !journal.isShared { return shareJournal() }
		journaling { try writeOutgoing($0) }
		journalFlush()
	}

	package func didTakeChanges() {
		guard journal.writer != nil, !journal.replaying else { return }
		journaling { try $0.append(JournalRecord.taken) }
		journalFlush()
	}

	package func didAcknowledge(_ count: Int) {
		guard journal.writer != nil, !journal.replaying else { return }
		journaling { writer in
			var payload = ByteWriter()
			payload.number(count)
			try writer.append(JournalRecord.acknowledged, payload.bytes)
		}
		journalFlush()
	}

	package func didEdit() { journalFlush() }

	/// At the end of every edit what was collected goes to the system, and from then on
	/// survives this program.
	func journalFlush() {
		guard let writer = journal.writer, journal.problem == nil, journal.sealed == nil else { return }
		do { try writer.flush() } catch { journalFailed(error) }
	}
}
