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
}
