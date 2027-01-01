import Foundation

/// The document's name for a frozen view of its text.
public typealias DocumentSnapshot = TextSnapshot

extension TextSnapshot {
    /// Streams the whole content into a new file at `path`.
    public func write(
        to path: String, bufferSize: Int = 1 << 20,
        progress: ((_ written: Int, _ total: Int) -> Void)? = nil
    ) throws {
        let file = try openFile(path: path, mode: .create)
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: bufferSize, alignment: 1)
        defer { buffer.deallocate() }
        var position = 0
        while position < count {
            let n = min(bufferSize, count - position)
            let slice = UnsafeMutableRawBufferPointer(rebasing: buffer[0..<n])
            try read(position..<position + n, into: slice)
            try file.write(at: position, from: UnsafeRawBufferPointer(slice))
            position += n
            progress?(position, count)
        }
        try file.sync()
    }

	/// The same with every piece changed on its way, to any length. False, with nothing left behind, if it was cancelled.
	public func write(
		to path: String, pieces: Int = 1 << 20, isCancelled: () -> Bool, progress: (_ read: Int) -> Void,
		changing change: (_ bytes: [UInt8], _ isLast: Bool) -> [UInt8]
	) throws -> Bool {
		do {
			let file = try openFile(path: path, mode: .create)
			var position = 0, end = 0
			repeat {
				if isCancelled() {
					try? FileManager.default.removeItem(atPath: path)
					return false
				}
				let next = min(position + pieces, count)
				let new = change(try bytes(in: position..<next), next == count)
				try new.withUnsafeBytes { try file.write(at: end, from: $0) }
				position = next
				end += new.count
				progress(position)
			} while position < count
			try file.sync()
			return true
		} catch {
			try? FileManager.default.removeItem(atPath: path)
			throw error
		}
	}
}
