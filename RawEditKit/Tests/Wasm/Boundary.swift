// What check.mjs calls.
nonisolated(unsafe) private var trial: Trial!

@_cdecl("t_buffer") public func buffer(_ count: Int) -> UnsafeMutableRawPointer {
	.allocate(byteCount: max(1, count), alignment: 1)
}

@_cdecl("t_free") public func release(_ pointer: UnsafeMutableRawPointer) { pointer.deallocate() }

private func bytes(_ pointer: UnsafeRawPointer, _ count: Int) -> [UInt8] {
	[UInt8](UnsafeRawBufferPointer(start: pointer, count: count))
}

@_cdecl("t_open") public func open(
	_ text: UnsafeRawPointer, _ count: Int, _ path: UnsafeRawPointer, _ pathCount: Int, _ wraps: Int, _ seed: Int
) {
	trial = nil
	trial = try! Trial(
		bytes(text, count), path: String(decoding: bytes(path, pathCount), as: UTF8.self), wraps: wraps, columns: 100,
		rows: 40, seed: seed)
}

@_cdecl("t_steps") public func steps(_ count: Int) { for _ in 0..<count { try! trial.step() } }
@_cdecl("t_mark") public func mark() -> UInt64 { try! trial.all() }
@_cdecl("t_size") public func size() -> Int { trial.size }
@_cdecl("t_pieces") public func pieces() -> Int { trial.pieces }
@_cdecl("t_count") public func count(_ index: Int) -> Int { trial.counts[index] }
@_cdecl("t_page") public func page(_ text: UnsafeRawPointer, _ count: Int) -> UInt64 { pageMark(bytes(text, count)) }
@_cdecl("t_colours") public func colours(_ text: UnsafeRawPointer, _ count: Int, _ ext: UnsafeRawPointer, _ extCount: Int) -> UInt32 {
	colourSum(bytes(text, count), ext: bytes(ext, extCount))
}
