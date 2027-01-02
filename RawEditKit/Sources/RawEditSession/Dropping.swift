import Foundation
import RawEditCore
import RawEditEditor

/// Where the content of a file goes that is dropped on an editor.
public enum DropPlace: String, Sendable, CaseIterable {
	/// To the cursor, in place of what is selected, as when it is pasted.
	case cursor
	/// To the place of the mouse.
	case mouse

	public var other: DropPlace { self == .cursor ? .mouse : .cursor }
}

/// The content of files, for putting it into the document.
extension Session {
	/// How much is in them together. Throws for what is no file, such as a folder.
	public static func size(ofFiles paths: [String]) throws -> Int {
		try paths.reduce(0) { sum, path in
			let values = try URL(fileURLWithPath: path).resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
			guard values.isRegularFile == true else { throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: path]) }
			return sum + (values.fileSize ?? 0)
		}
	}

	/// The files one after the other, as they fit into the document: in the hex view their bytes, otherwise UTF-8 text
	/// in the encoding of the document (what is no UTF-8 stays as it is) and without a mark at its start. `lost`: how
	/// many characters that encoding does not have.
	public func content(ofFiles paths: [String]) throws -> (bytes: [UInt8], lost: Int) {
		var all: [UInt8] = [], lost = 0
		for path in paths {
			let data = try Data(contentsOf: URL(fileURLWithPath: path))
			guard editor.mode == .text, String(data: data, encoding: .utf8) != nil else {
				all += data
				continue
			}
			let text = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data
			if editor.encoding == .utf8 {
				all += text
			} else {
				var converter = TextConverter(from: .utf8, to: editor.encoding)
				all += converter.convert([UInt8](text), isLast: true)
				lost += converter.lost
			}
		}
		return (all, lost)
	}
}
