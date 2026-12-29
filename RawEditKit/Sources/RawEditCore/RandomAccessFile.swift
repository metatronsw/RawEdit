import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

public enum RawEditError: Error, CustomStringConvertible {
    case io(operation: String, path: String, reason: String)
    case unexpectedEndOfFile(path: String)
    case noPath
	/// The content belongs to a file, which only a save brings up to date.
	case hasFile
    case fileChangedOnDisk(path: String)
    case fileLocked(path: String)
    /// Something about the edit journal.
    case journal(CodedText)
    /// A save in place would run without the journal that lets an interrupted save be finished.
    case saveNotProtected(reason: CodedText)
	/// Something is wrong with a regular expression, or with what is to replace its matches.
	case regex(CodedText)

	/// In English; `text` has the code for other languages.
	public var description: String { text.description }

	public var text: CodedText {
		switch self {
		case .io(let operation, let path, let reason):
			return CodedText(
				.errorIO, ["operation": .plain(operation), "path": .plain(path), "reason": .plain(reason)])
		case .unexpectedEndOfFile(let path): return CodedText(.errorUnexpectedEnd, ["path": .plain(path)])
		case .noPath: return CodedText(.errorNoPath)
		case .hasFile: return CodedText(.errorHasFile)
		case .fileChangedOnDisk(let path): return CodedText(.errorChangedOnDisk, ["path": .plain(path)])
		case .fileLocked(let path): return CodedText(.errorLocked, ["path": .plain(path)])
		case .journal(let text), .regex(let text): return text
		case .saveNotProtected(let reason): return CodedText(.errorNotProtected, ["reason": .text(reason)])
		}
	}
}

enum FileMode {
    case read
    case readWrite
    /// Create or truncate, read-write.
    case create
    /// Create, read-write; fails if the file exists already.
    case createNew
}

/// Which file this is, whatever it is called: the same after a rename, different
/// for a new file that was put in its place.
struct FileIdentity: Equatable, Sendable {
    var device: UInt64
    var inode: UInt64

    /// Of the file that `path` names now (through symbolic links); nil if there is
    /// none, or if it cannot be told on this platform.
    static func of(path: String) -> FileIdentity? {
        #if os(Windows)
        return nil
        #else
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return FileIdentity(
            device: UInt64(truncatingIfNeeded: info.st_dev), inode: UInt64(truncatingIfNeeded: info.st_ino))
        #endif
    }
}

/// Positioned file I/O. Reads and writes never depend on a shared file cursor.
protocol RandomAccessFile: AnyObject, Sendable {
    var path: String { get }
    /// Of the open file; nil if it cannot be told on this platform.
    func identity() -> FileIdentity?
    func size() throws -> Int
    /// Fills the whole buffer or throws.
    func read(at offset: Int, into buffer: UnsafeMutableRawBufferPointer) throws
    func write(at offset: Int, from buffer: UnsafeRawBufferPointer) throws
    func truncate(to length: Int) throws
    func sync() throws
    /// Takes an exclusive advisory lock without waiting. False if someone else holds it
    /// or the platform layer has no locking.
    func tryLock() -> Bool
    func unlock()
}

func openFile(path: String, mode: FileMode) throws -> any RandomAccessFile {
    #if os(Windows)
    return try FoundationFile(path: path, mode: mode)
    #else
    return try PosixFile(path: path, mode: mode)
    #endif
}

#if !os(Windows)
/// pread/pwrite based file: lock-free concurrent reads.
final class PosixFile: RandomAccessFile {
    let path: String
    private let fd: Int32

    init(path: String, mode: FileMode) throws {
        self.path = path
        let flags: Int32
        switch mode {
        case .read: flags = O_RDONLY
        case .readWrite: flags = O_RDWR
        case .create: flags = O_RDWR | O_CREAT | O_TRUNC
        case .createNew: flags = O_RDWR | O_CREAT | O_EXCL
        }
        fd = open(path, flags | O_CLOEXEC, 0o644)
        if fd < 0 { throw PosixFile.error("open", path) }
    }

    deinit { close(fd) }

    private static func error(_ operation: String, _ path: String) -> RawEditError {
        .io(operation: operation, path: path, reason: String(cString: strerror(errno)))
    }

    func identity() -> FileIdentity? {
        var info = stat()
        guard fstat(fd, &info) == 0 else { return nil }
        return FileIdentity(
            device: UInt64(truncatingIfNeeded: info.st_dev), inode: UInt64(truncatingIfNeeded: info.st_ino))
    }

    func size() throws -> Int {
        // lseek instead of fstat so block devices report their real size too.
        let end = lseek(fd, 0, SEEK_END)
        if end < 0 { throw PosixFile.error("lseek", path) }
        return Int(end)
    }

    func read(at offset: Int, into buffer: UnsafeMutableRawBufferPointer) throws {
        var done = 0
        while done < buffer.count {
            let n = pread(fd, buffer.baseAddress! + done, buffer.count - done, off_t(offset + done))
            if n < 0 {
                if errno == EINTR { continue }
                throw PosixFile.error("read", path)
            }
            if n == 0 { throw RawEditError.unexpectedEndOfFile(path: path) }
            done += n
        }
    }

    func write(at offset: Int, from buffer: UnsafeRawBufferPointer) throws {
        var done = 0
        while done < buffer.count {
            let n = pwrite(fd, buffer.baseAddress! + done, buffer.count - done, off_t(offset + done))
            if n < 0 {
                if errno == EINTR { continue }
                throw PosixFile.error("write", path)
            }
            done += n
        }
    }

    func truncate(to length: Int) throws {
        if ftruncate(fd, off_t(length)) != 0 { throw PosixFile.error("truncate", path) }
    }

    func sync() throws {
        if fsync(fd) != 0 { throw PosixFile.error("fsync", path) }
    }

    func tryLock() -> Bool { flock(fd, LOCK_EX | LOCK_NB) == 0 }
    func unlock() { _ = flock(fd, LOCK_UN) }
}
#endif

/// Portable fallback built on FileHandle (used on Windows). Serialises access with a lock.
final class FoundationFile: RandomAccessFile, @unchecked Sendable {
    let path: String
    private let handle: FileHandle
    private let lock = NSLock()

    init(path: String, mode: FileMode) throws {
        self.path = path
        let url = URL(fileURLWithPath: path)
        do {
            switch mode {
            case .read:
                handle = try FileHandle(forReadingFrom: url)
            case .readWrite:
                handle = try FileHandle(forUpdating: url)
            case .create, .createNew:
                if mode == .createNew, FileManager.default.fileExists(atPath: path) {
                    throw RawEditError.io(operation: "create", path: path, reason: "the file exists already")
                }
                guard FileManager.default.createFile(atPath: path, contents: nil) else {
                    throw RawEditError.io(operation: "create", path: path, reason: "cannot create file")
                }
                handle = try FileHandle(forUpdating: url)
            }
        } catch let error as RawEditError {
            throw error
        } catch {
            throw RawEditError.io(operation: "open", path: path, reason: error.localizedDescription)
        }
    }

    deinit { try? handle.close() }

    private func wrap<T>(_ operation: String, _ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        do { return try body() } catch let error as RawEditError {
            throw error
        } catch {
            throw RawEditError.io(operation: operation, path: path, reason: error.localizedDescription)
        }
    }

    func identity() -> FileIdentity? { nil }

    func size() throws -> Int {
        try wrap("seek") { Int(try handle.seekToEnd()) }
    }

    func read(at offset: Int, into buffer: UnsafeMutableRawBufferPointer) throws {
        try wrap("read") {
            try handle.seek(toOffset: UInt64(offset))
            var done = 0
            while done < buffer.count {
                guard let data = try handle.read(upToCount: buffer.count - done), !data.isEmpty else {
                    throw RawEditError.unexpectedEndOfFile(path: path)
                }
                data.withUnsafeBytes { source in
                    UnsafeMutableRawBufferPointer(rebasing: buffer[done...]).copyMemory(from: source)
                }
                done += data.count
            }
        }
    }

    func write(at offset: Int, from buffer: UnsafeRawBufferPointer) throws {
        try wrap("write") {
            try handle.seek(toOffset: UInt64(offset))
            try handle.write(contentsOf: Data(buffer))
        }
    }

    func truncate(to length: Int) throws {
        try wrap("truncate") { try handle.truncate(atOffset: UInt64(length)) }
    }

    func sync() throws {
        try wrap("sync") { try handle.synchronize() }
    }

    // TODO(Windows): open with a restrictive share mode instead; FileHandle cannot express it.
    func tryLock() -> Bool { false }
    func unlock() {}
}

/// A file opened for reading. Its length is fixed at open time; bytes are only
/// read on demand, so opening a 100 GB file costs nothing.
public final class FileSource: ByteSource {
    public let path: String
    public let count: Int
    let file: any RandomAccessFile

    public init(path: String) throws {
        self.path = path
        file = try openFile(path: path, mode: .read)
        count = try file.size()
    }

    /// The file as it was when it had `declaredCount` bytes: used to finish a save
    /// that was interrupted, when the file's present length says nothing.
    init(path: String, declaredCount: Int) throws {
        self.path = path
        file = try openFile(path: path, mode: .read)
        count = declaredCount
    }

    /// Same open file, new length: used after the file was saved in place.
    init(reusing file: any RandomAccessFile) throws {
        path = file.path
        self.file = file
        count = try file.size()
    }

    public func read(_ range: Range<Int>, into buffer: UnsafeMutableRawBufferPointer) throws {
        precondition(range.lowerBound >= 0 && range.upperBound <= count)
        precondition(buffer.count >= range.count)
        guard !range.isEmpty else { return }
        try file.read(at: range.lowerBound, into: UnsafeMutableRawBufferPointer(rebasing: buffer[0..<range.count]))
    }
}
