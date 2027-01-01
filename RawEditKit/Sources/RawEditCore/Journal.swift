import Foundation

// The edit journal: a file beside the edited one that every edit is appended to
// as it is made. After a crash the file plus its journal give back the unsaved
// edits; and because the journal holds every new byte, a save in place that was
// interrupted can be finished from it.
//
// Layout: a header that says which file (and which state of it) the journal
// belongs to, then records. A record is
//
//     type: 1 byte | payload length: 4 bytes | payload | check: 4 bytes
//
// The check covers type, length and payload and is seeded with the check of the
// record before it, so records are only valid as an unbroken chain from the
// header on. A record that was cut off by a crash fails its check: reading stops
// there and everything before it still counts.

/// A fast, non-cryptographic hash: enough to tell a record that was written
/// completely from one that was not.
struct JournalHasher {
    private var state: UInt64
    private var total = 0

    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }

    /// Every call but the last must pass a multiple of 8 bytes.
    mutating func update(_ bytes: UnsafeRawBufferPointer) {
        var index = 0
        let count = bytes.count
        var h = state
        while index + 8 <= count {
            let word = UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: index, as: UInt64.self))
            h = (h ^ word) &* 0xFF51_AFD7_ED55_8CCD
            h ^= h >> 32
            index += 8
        }
        if index < count {
            var word: UInt64 = 0
            var shift: UInt64 = 0
            while index < count {
                word |= UInt64(bytes[index]) << shift
                shift += 8
                index += 1
            }
            h = (h ^ word) &* 0xFF51_AFD7_ED55_8CCD
            h ^= h >> 32
        }
        state = h
        total += count
    }

    func finish() -> UInt64 {
        var h = state ^ UInt64(truncatingIfNeeded: total)
        h = (h ^ (h >> 33)) &* 0xC4CE_B9FE_1A85_EC53
        return h ^ (h >> 29)
    }

    static func hash(seed: UInt64, _ bytes: UnsafeRawBufferPointer) -> UInt64 {
        var hasher = JournalHasher(seed: seed)
        hasher.update(bytes)
        return hasher.finish()
    }

    static func hash(seed: UInt64, _ bytes: [UInt8]) -> UInt64 {
        bytes.withUnsafeBytes { hash(seed: seed, $0) }
    }
}

/// Builds a record's payload.
struct ByteWriter {
    var bytes: [UInt8] = []

    mutating func byte(_ value: UInt8) { bytes.append(value) }

    mutating func fixed32(_ value: UInt32) {
        for shift in stride(from: 0, to: 32, by: 8) { bytes.append(UInt8(truncatingIfNeeded: value >> UInt32(shift))) }
    }

    mutating func fixed64(_ value: UInt64) {
        for shift in stride(from: 0, to: 64, by: 8) { bytes.append(UInt8(truncatingIfNeeded: value >> UInt64(shift))) }
    }

    /// A non-negative number in as few bytes as it needs (7 bits per byte).
    mutating func number(_ value: Int) {
        precondition(value >= 0)
        var rest = UInt64(value)
        while rest >= 0x80 {
            bytes.append(UInt8(truncatingIfNeeded: rest) | 0x80)
            rest >>= 7
        }
        bytes.append(UInt8(rest))
    }
}

/// Reads a record's payload. Everything it returns has been checked against the
/// payload's length, never against what the numbers claim.
struct ByteReader {
    let bytes: [UInt8]
    var position = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    var isAtEnd: Bool { position == bytes.count }

    mutating func byte() throws -> UInt8 {
        guard position < bytes.count else { throw JournalError.damaged }
        defer { position += 1 }
        return bytes[position]
    }

    mutating func fixed32() throws -> UInt32 {
        guard position + 4 <= bytes.count else { throw JournalError.damaged }
        var value: UInt32 = 0
        for index in 0..<4 { value |= UInt32(bytes[position + index]) << UInt32(index * 8) }
        position += 4
        return value
    }

    mutating func fixed64() throws -> UInt64 {
        guard position + 8 <= bytes.count else { throw JournalError.damaged }
        var value: UInt64 = 0
        for index in 0..<8 { value |= UInt64(bytes[position + index]) << UInt64(index * 8) }
        position += 8
        return value
    }

    mutating func number() throws -> Int {
        var value: UInt64 = 0
        var shift: UInt64 = 0
        while true {
            let next = try byte()
            guard shift < 63 else { throw JournalError.damaged }
            value |= UInt64(next & 0x7F) << shift
            if next & 0x80 == 0 { break }
            shift += 7
        }
        guard value <= UInt64(Int.max) else { throw JournalError.damaged }
        return Int(value)
    }
}

enum JournalError: Error {
    /// A record does not say something that can be done to the document.
    case damaged
}

enum JournalRecord {
    /// Bytes appended to the add buffer.
    static let add: UInt8 = 1
    /// One replacement: offset, removed length, the pieces put in.
    static let edit: UInt8 = 2
    /// Many ranges replaced by the same bytes.
    static let ranges: UInt8 = 3
    static let undo: UInt8 = 4
    static let redo: UInt8 = 5
    static let groupBegin: UInt8 = 6
    static let groupEnd: UInt8 = 7
    /// A save in place of a document that reads its file has begun. The record
    /// is the last one; what follows it in the file are the two progress slots.
    static let saveFile: UInt8 = 8
    /// A save in place of a document in memory is being prepared: the bytes it
    /// will write follow as `write` records, and `saveCommit` ends them.
    static let saveMemory: UInt8 = 9
    static let write: UInt8 = 10
    static let saveCommit: UInt8 = 11
	/// A change from outside: its places (offset, removed length, inserted length), then the
	/// piece that holds all it puts in. Only in shared journals, like the others from here on.
	static let outside: UInt8 = 12
	/// Which parts of the stretches of the next edit, undo or redo stay as they are.
	static let cuts: UInt8 = 16
	/// All that is on its way to others.
	static let outgoing: UInt8 = 13
	static let taken: UInt8 = 14
	static let acknowledged: UInt8 = 15
	/// The whole content is in a copy of its own, and is being written over the file: its length
	/// and the name of the copy (`Document.ownFolder`). The last record.
	static let saveCopy: UInt8 = 17
}

/// Says which file, and which state of it, a journal belongs to.
struct JournalHeader: Equatable {
    static let magic: [UInt8] = Array("RawEdJ01".utf8)
	/// Of a journal that may have records of changes from outside. RawEdit before 2027 would
	/// stop at the first of these and drop the rest; this way it says that it cannot read it.
	static let sharedMagic: [UInt8] = Array("RawEdJ02".utf8)

    /// The edited file (symbolic links resolved).
    var path: String
    var identity: FileIdentity?
    /// Size and modification time of the file the edits are relative to.
    var baseSize: Int
    var modified: Date?
	/// For content that no file holds: a check of all of it, in the place of the time.
	var contentCheck: UInt64? = nil
	var isShared = false

    func encoded() -> [UInt8] {
        var writer = ByteWriter()
        writer.bytes = isShared ? JournalHeader.sharedMagic : JournalHeader.magic
        writer.byte((identity != nil ? 1 : 0) | (modified != nil ? 2 : 0) | (contentCheck != nil ? 4 : 0))
        writer.fixed64(identity?.device ?? 0)
        writer.fixed64(identity?.inode ?? 0)
        writer.fixed64(UInt64(baseSize))
        writer.fixed64(contentCheck ?? (modified?.timeIntervalSinceReferenceDate ?? 0).bitPattern)
        let name = Array(path.utf8)
        writer.fixed32(UInt32(name.count))
        writer.bytes.append(contentsOf: name)
        writer.fixed64(JournalHasher.hash(seed: 0, writer.bytes))
        return writer.bytes
    }

    enum Read {
        /// The header, where the records begin, and the seed of their chain.
        case header(JournalHeader, end: Int, chain: UInt64)
        /// The file ends inside the header: it was being created when the program stopped.
        case incomplete
        /// Not a journal this version can read.
        case foreign
    }

    /// Reads the header at the start of `file`.
    static func read(_ file: any RandomAccessFile, size: Int) -> Read {
        let fixed = magic.count + 1 + 8 * 4 + 4
        guard size >= fixed + 8, let start = try? readBytes(file, 0..<fixed) else {
            let has = min(size, magic.count)
			let bytes = try? readBytes(file, 0..<has)
			let begins = bytes == Array(magic[0..<has]) || bytes == Array(sharedMagic[0..<has])
            return begins ? .incomplete : .foreign
        }
		let isShared = Array(start[0..<magic.count]) == sharedMagic
        guard isShared || Array(start[0..<magic.count]) == magic else { return .foreign }
        var reader = ByteReader(start)
        reader.position = magic.count
        guard let flags = try? reader.byte(), let device = try? reader.fixed64(), let inode = try? reader.fixed64(),
            let baseSize = try? reader.fixed64(), let time = try? reader.fixed64(), let nameLength = try? reader.fixed32(),
            baseSize <= UInt64(Int.max), nameLength <= 1 << 20
        else { return .foreign }
        guard Int(nameLength) <= size - fixed - 8 else { return .incomplete }
        guard let rest = try? readBytes(file, fixed..<fixed + Int(nameLength) + 8) else { return .foreign }
        let name = Array(rest[0..<Int(nameLength)])
        var tail = ByteReader(rest)
        tail.position = Int(nameLength)
        guard let check = try? tail.fixed64(), JournalHasher.hash(seed: 0, start + name) == check else { return .foreign }
        let header = JournalHeader(
            path: String(decoding: name, as: UTF8.self),
            identity: flags & 1 != 0 ? FileIdentity(device: device, inode: inode) : nil,
            baseSize: Int(baseSize),
            modified: flags & 2 != 0 ? Date(timeIntervalSinceReferenceDate: Double(bitPattern: time)) : nil,
			contentCheck: flags & 4 != 0 ? time : nil,
			isShared: isShared)
        return .header(header, end: fixed + Int(nameLength) + 8, chain: check)
    }
}

func readBytes(_ file: any RandomAccessFile, _ range: Range<Int>) throws -> [UInt8] {
    guard !range.isEmpty else { return [] }
    return try [UInt8](unsafeUninitializedCapacity: range.count) { buffer, initialized in
        try file.read(at: range.lowerBound, into: UnsafeMutableRawBufferPointer(buffer))
        initialized = range.count
    }
}

/// Where the journal of a file is kept.
enum JournalLocation {
    static let suffix = ".rawedit-journal"

    /// Beside the edited file: found by whoever opens the file, on any machine
    /// the disk is moved to.
    static func beside(_ target: String) -> String { target + suffix }

    /// For files in folders we cannot write to.
    static func fallback(for target: String, in directory: String?) -> String? {
        guard let directory = directory ?? defaultDirectory else { return nil }
        return (directory as NSString).appendingPathComponent(ownName(for: target) + suffix)
    }

	/// What belongs to that file is called by this in a folder of our own.
	static func ownName(for target: String) -> String {
        let name = (target as NSString).lastPathComponent
        let tag = String(JournalHasher.hash(seed: 1, Array(settled(target).utf8)), radix: 16)
		return "\(name)-\(tag)"
	}

	/// The path without what changes by itself: an app on iOS finds its own folder under another
	/// name after each update (`…/Containers/Data/Application/<UUID>/…`).
	static func settled(_ path: String) -> String {
		var parts = path.split(separator: "/", omittingEmptySubsequences: false)
		var index = 0
		while index + 3 < parts.count {
			if parts[index] == "Containers", ["Data", "Shared", "Bundle"].contains(parts[index + 1]),
				UUID(uuidString: String(parts[index + 3])) != nil
			{
				parts[index + 3] = "*"
			}
			index += 1
		}
		return parts.joined(separator: "/")
	}

    static var defaultDirectory: String? {
        let manager = FileManager.default
        #if canImport(Darwin) || os(Windows)
        guard let support = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return support.appendingPathComponent("RawEdit").appendingPathComponent("Journals").path
        #else
        let state =
            ProcessInfo.processInfo.environment["XDG_STATE_HOME"].flatMap { $0.isEmpty ? nil : $0 }
            ?? (NSHomeDirectory() as NSString).appendingPathComponent(".local/state")
        return ((state as NSString).appendingPathComponent("rawedit") as NSString).appendingPathComponent("journals")
        #endif
    }
}

/// The open journal of one document: appends records, in order.
final class EditJournal {
    let path: String
    let file: any RandomAccessFile
    /// End of what has been written.
    private(set) var position: Int
    /// Check of the last record (the seed of the next one).
    private(set) var chain: UInt64
    /// Small records that have not been handed to the system yet.
    private var pending: [UInt8] = []
    private var needsSync = false
    private let syncLock = NSLock()
    private var syncing = false

    /// Records of up to this size are collected and written together.
    static let smallRecord = 4096

    /// Creates the journal of `header`'s file at `path`. Fails if there is one already.
    init(creatingAt path: String, header: JournalHeader, wrap: ((any RandomAccessFile) -> any RandomAccessFile)?) throws {
        let directory = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let opened = try openFile(path: path, mode: .createNew)
        // Only its owner should read what was typed.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        _ = opened.tryLock()
        file = wrap?(opened) ?? opened
        self.path = path
        let bytes = header.encoded()
        position = 0
        chain = 0
        do {
            try bytes.withUnsafeBytes { try file.write(at: 0, from: $0) }
        } catch {
            try? FileManager.default.removeItem(atPath: path)
            throw error
        }
        position = bytes.count
        // The last 8 bytes of the header are its check.
        var reader = ByteReader(bytes)
        reader.position = bytes.count - 8
        chain = try reader.fixed64()
        needsSync = true
    }

    /// Goes on with a journal that was read back: `position` is the end of its valid records.
    init(continuing file: any RandomAccessFile, path: String, position: Int, chain: UInt64) {
        self.file = file
        self.path = path
        self.position = position
        self.chain = chain
    }

    private static func prefix(_ type: UInt8, _ length: Int) -> [UInt8] {
        var writer = ByteWriter()
        writer.byte(type)
        writer.fixed32(UInt32(length))
        return writer.bytes
    }

    /// The check of a record, as stored (4 bytes), and the chain value after it.
    static func check(chain: UInt64, type: UInt8, length: Int, payload: (inout JournalHasher) throws -> Void) rethrows
        -> UInt64
    {
        var hasher = JournalHasher(seed: JournalHasher.hash(seed: chain, prefix(type, length)))
        try payload(&hasher)
        return hasher.finish()
    }

    /// Adds a record. Small ones wait for `flush()`.
    func append(_ type: UInt8, _ payload: [UInt8] = []) throws {
        guard payload.count <= EditJournal.smallRecord else {
            try payload.withUnsafeBytes { try appendLarge(type, $0) }
            return
        }
        precondition(payload.count <= Int(UInt32.max))
        let next = EditJournal.check(chain: chain, type: type, length: payload.count) { hasher in
            payload.withUnsafeBytes { hasher.update($0) }
        }
        var writer = ByteWriter()
        writer.bytes = EditJournal.prefix(type, payload.count)
        writer.bytes.append(contentsOf: payload)
        writer.fixed32(UInt32(truncatingIfNeeded: next))
        pending.append(contentsOf: writer.bytes)
        chain = next
    }

    /// Writes a record whose payload is too big to copy around.
    func appendLarge(_ type: UInt8, _ payload: UnsafeRawBufferPointer) throws {
        precondition(payload.count <= Int(UInt32.max))
        try flush()
        let next = EditJournal.check(chain: chain, type: type, length: payload.count) { $0.update(payload) }
        let start = position
        try EditJournal.prefix(type, payload.count).withUnsafeBytes { try file.write(at: start, from: $0) }
        try file.write(at: start + 5, from: payload)
        var trailer = ByteWriter()
        trailer.fixed32(UInt32(truncatingIfNeeded: next))
        try trailer.bytes.withUnsafeBytes { try file.write(at: start + 5 + payload.count, from: $0) }
        position = start + 5 + payload.count + 4
        chain = next
        needsSync = true
    }

    /// Hands the collected records to the system: from here on they survive this program.
    func flush() throws {
        guard !pending.isEmpty else { return }
        try pending.withUnsafeBytes { try file.write(at: position, from: $0) }
        position += pending.count
        pending.removeAll(keepingCapacity: true)
        needsSync = true
    }

    /// Makes what was written survive a power cut. Waits for the disk.
    func sync() throws {
        try flush()
        try file.sync()
        needsSync = false
    }

    /// The same without waiting: the disk is asked on another thread. Call it now and then.
    func syncSoon() {
        guard needsSync else { return }
        let start: Bool = syncLock.withLock {
            if syncing { return false }
            syncing = true
            return true
        }
        guard start else { return }
        needsSync = false
        let file = self.file
        let lock = syncLock
        let done = SyncDone { [weak self] in lock.withLock { self?.syncing = false } }
        Thread.detachNewThread {
            try? file.sync()
            done.run()
        }
    }

	/// The program may be stopped without a word from here on: all is on disk, and nothing holds
	/// the file, which iOS does not allow a program that rests in a shared folder.
	func rest() throws {
		defer { file.unlock() }
		try sync()
	}

	func wake() { _ = file.tryLock() }

    /// Takes back the records after `position`: a save's announcement that could
    /// not be completed.
    func rollBack(to position: Int, chain: UInt64) {
        pending.removeAll()
        self.position = position
        self.chain = chain
        try? file.truncate(to: position)
    }

    /// Cuts the file off at `position` (what lies beyond is not part of the chain).
    func truncateToPosition() throws {
        try file.truncate(to: position)
    }

    /// Writes bytes that are not records (the progress slots of a save).
    func writeRaw(at offset: Int, _ bytes: UnsafeRawBufferPointer) throws {
        try file.write(at: offset, from: bytes)
    }

    /// The journal has served its purpose: the file goes.
    func remove() {
        file.unlock()
        try? FileManager.default.removeItem(atPath: path)
    }
}

/// Lets a closure that touches the journal be handed to another thread.
private final class SyncDone: @unchecked Sendable {
    private let body: () -> Void
    init(_ body: @escaping () -> Void) { self.body = body }
    func run() { body() }
}

/// Reads the records of a journal, one after the other, as far as they are whole.
struct JournalReader {
    let file: any RandomAccessFile
    let size: Int
    private(set) var position: Int
    private(set) var chain: UInt64

    init(file: any RandomAccessFile, size: Int, position: Int, chain: UInt64) {
        self.file = file
        self.size = size
        self.position = position
        self.chain = chain
    }

    /// The next record, or nil where the chain ends (the end of the file, or a
    /// record that a crash cut off).
    mutating func next() -> (type: UInt8, payload: [UInt8])? {
        guard position + 9 <= size, let start = try? readBytes(file, position..<position + 5) else { return nil }
        var reader = ByteReader(start)
        guard let type = try? reader.byte(), let length = try? reader.fixed32(),
            Int(length) <= size - position - 9,
            let payload = try? readBytes(file, position + 5..<position + 5 + Int(length)),
            let stored = try? readBytes(file, position + 5 + Int(length)..<position + 9 + Int(length))
        else { return nil }
        let check = EditJournal.check(chain: chain, type: type, length: payload.count) { hasher in
            payload.withUnsafeBytes { hasher.update($0) }
        }
        var trailer = ByteReader(stored)
        guard let value = try? trailer.fixed32(), value == UInt32(truncatingIfNeeded: check) else { return nil }
        position += 9 + payload.count
        chain = check
        return (type, payload)
    }
}
