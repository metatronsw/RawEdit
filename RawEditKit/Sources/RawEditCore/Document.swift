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

/// An editable sequence of bytes backed by a file. A large file is never loaded
/// into memory; a small one (see `Options.memoryLimit`) is read once when it is
/// opened and the document then no longer depends on the file ("memory mode").
///
/// Not thread-safe: use it from one thread (or actor). For background work take a
/// `snapshot()`, and run `lineIndexer` on a background thread.
public final class Document: TextBuffer {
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
		/// Opening and saving are announced to the other programs that use the file
		/// (`NSFileCoordinator`): needed on iOS, where a file can be another program's or be
		/// on its way from iCloud. Only on Apple's systems. It can take as long as the others do.
		public var coordinates = Options.coordinatesByDefault

		static var coordinatesByDefault: Bool {
			#if os(iOS)
			return true
			#else
			return false
			#endif
		}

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
		/// With more than this typed, pasted and kept of earlier content, a reload ends the undo history: otherwise a
		/// file that is written again and again by another program would take ever more memory.
		var reloadKeepLimit = 64 << 20
        /// A protected save moves data in steps of this size; each step goes through the journal.
        var journalBatchSize = 8 << 20
        /// The most separate runs of data in one such step.
        var journalMaxEntries = 4096
        /// Where journals go when they cannot be written beside the file; nil = the usual place.
        var journalDirectory: String?
        /// Stands between the document and the files it writes (tests: failures on demand).
        var wrapFile: (@Sendable (any RandomAccessFile) -> any RandomAccessFile)?
    }

    let tuning: Tuning
    public private(set) var options: Options
    /// Set while `original` is a copy in memory of the file at `path`.
    var diskCopy: DiskCopy?

    public internal(set) var path: String?
    public internal(set) var isLocked = false
    var stamp: FileStamp?

    var journal = JournalState()

    // MARK: Opening

    init(source: any ByteSource, path: String?, options: Options = Options(), tuning: Tuning) {
        self.path = path
        self.options = options
        self.tuning = tuning
		super.init(source: source, lineChunkShift: tuning.lineChunkShift)
		recorder = self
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
		let (before, loaded) = try Document.coordinated(path, options, writes: false) {
          let before = FileStamp.read(path)
          let file = try FileSource(path: path)
          if options.lock, !file.file.tryLock() { throw RawEditError.fileLocked(path: path) }
          return (before, try Document.load(file, options: options, locked: options.lock))
		}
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

	/// Does `work` while the other programs that use the file leave it alone, if `options` says so.
	static func coordinated<Result>(_ path: String, _ options: Options, writes: Bool, _ work: () throws -> Result) throws -> Result {
		#if canImport(Darwin)
		guard options.coordinates else { return try work() }
		let url = URL(fileURLWithPath: path)
		var refused: NSError?
		var outcome: Swift.Result<Result, Error>?
		let coordinator = NSFileCoordinator()
		// (The file is used by the path that it was opened by: its place is known to the user by that.)
		let run = { (_: URL) in outcome = Swift.Result(catching: work) }
		withoutActuallyEscaping(run) { run in
			if writes {
				coordinator.coordinate(writingItemAt: url, options: [], error: &refused, byAccessor: run)
			} else {
				coordinator.coordinate(readingItemAt: url, options: [], error: &refused, byAccessor: run)
			}
		}
		if let outcome { return try outcome.get() }
		throw RawEditError.io(operation: "coordinate", path: path, reason: refused?.localizedDescription ?? "refused")
		#else
		return try work()
		#endif
	}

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

    // MARK: Changes made by other programs

    /// True if the file's size or modification time differs from what we opened or last saved.
    public func hasChangedOnDisk() -> Bool {
        guard let path else { return false }
        return FileStamp.read(path) != stamp
    }

	/// When the file was written last, as far as it was read or saved here. Nil if there is no file yet.
	public var lastSaved: Date? { path == nil ? nil : stamp?.modified }

    /// Current size of the file on disk, if it exists.
    public func sizeOnDisk() -> Int? {
        guard let path else { return nil }
        return FileStamp.read(path)?.size
    }

    /// Drops all edits and undo history and shows the file as it is on disk now.
    /// Its size now decides again whether it goes into memory.
    /// With `assumeAppendOnly` (log following) a file that only grew keeps its line index.
	///
	/// A document that is in memory and stays there can do better: `asEdit` is given the new content and makes it the
	/// document's by edits. Then the undo history goes on, and undo brings the old content back.
	public func reloadFromDisk(assumeAppendOnly: Bool = false, asEdit edit: (([UInt8]) throws -> Void)? = nil) throws {
        guard let path else { throw RawEditError.noPath }
        let oldIndex = indexes[0]
        // Opened first: if the file is gone, the document (and its lock) stays as it is.
		let (before, file) = try Document.coordinated(path, options, writes: false) {
			(FileStamp.read(path), try FileSource(path: path))
		}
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
		if let edit, diskCopy != nil, loaded.copy != nil, groupDepth == 0, journal.sealed == nil,
			let source = loaded.source as? MemorySource
		{
			// The file has the new content already: nothing for the journal to keep.
			let journals = journal.enabled
			journalEpochEnded(keepsAddBuffer: true)
			journal.enabled = false
			defer { journal.enabled = journals }
			try edit(source.bytes)
			try keepOriginalBytesForUndo()
			let keepsUndo = add.count <= tuning.reloadKeepLimit
			lineIndexer.cancel()
			rebase(onto: source, index: NewlineIndex(source: source, shift: tuning.lineChunkShift), keepUndo: keepsUndo)
			if !keepsUndo { snapshotVersion += 1 }
			adopt(loaded, stampBefore: before)
			return
		}
        lineIndexer.cancel()
		let oldCount = count
        let source = loaded.source
        let index: NewlineIndex
        if assumeAppendOnly, source.count >= original.count {
            index = NewlineIndex(source: source, continuing: oldIndex)
        } else {
            index = NewlineIndex(source: source, shift: tuning.lineChunkShift)
        }
        rebase(onto: source, index: index, keepUndo: false)
		collectAll(replacing: oldCount)
		contentVersion += 1
		snapshotVersion += 1
        adopt(loaded, stampBefore: before)
    }

    /// Points the document at `source`, whose content must equal the current document content
    /// (after a save) or replace it (after a reload).
    func rebase(onto source: any ByteSource, index: NewlineIndex, keepUndo: Bool) {
		if original is FileSource { snapshotVersion += 1 }
		replaceOriginal(with: source, index: index, keepUndo: keepUndo)
        journalEpochEnded(keepsAddBuffer: keepUndo)
        if let path { stamp = FileStamp.read(path) }
    }
}
