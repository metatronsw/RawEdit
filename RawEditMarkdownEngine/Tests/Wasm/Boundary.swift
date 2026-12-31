// What check.mjs calls.

nonisolated(unsafe) private var result: [UInt8] = []

@_cdecl("md_buffer")
public func buffer(_ count: Int) -> UnsafeMutableRawPointer {
	UnsafeMutableRawPointer.allocate(byteCount: max(1, count), alignment: 1)
}

/// Takes the buffer back; the HTML stays where `md_result` tells until the next call.
@_cdecl("md_render")
public func render(_ text: UnsafeMutableRawPointer, _ count: Int, _ places: Int32) -> Int {
	var options = MarkdownHTML.Options()
	options.keepsSpaces = true
	options.marksPictures = true
	options.colouredBlockLimit = 100_000
	options.colouredLimit = 1_000_000
	let bytes = UnsafeBufferPointer(start: UnsafePointer(text.assumingMemoryBound(to: UInt8.self)), count: count)
	result = MarkdownHTML.render(utf8: bytes, places: places != 0, options: options)
	text.deallocate()
	return result.count
}

@_cdecl("md_result")
public func resultAddress() -> UnsafeRawPointer? { result.withUnsafeBytes { $0.baseAddress } }
