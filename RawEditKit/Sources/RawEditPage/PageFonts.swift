#if canImport(RawEditEditor)
import RawEditEditor
#endif

/// Which letters of a family: its regular ones, or bold, italic, of one width.
public struct PageFace: OptionSet, Hashable, Sendable {
	public let rawValue: UInt8
	public init(rawValue: UInt8) { self.rawValue = rawValue }
	public static let bold = PageFace(rawValue: 1 << 0)
	public static let italic = PageFace(rawValue: 1 << 1)
	/// For code.
	public static let mono = PageFace(rawValue: 1 << 2)
}

/// The widths of a font in one size: all that breaking text into lines needs. The same widths
/// give the same lines on every system, however the letters are drawn there, as long as they
/// are drawn one by one: without kerning and ligatures.
public final class PageFont {
	public let face: PageFace
	/// In points, like all the measures here.
	public let size: Double
	/// From the line that the letters stand on, up and down.
	public let ascent: Double
	public let descent: Double

	/// The widths of 256 characters from this one on; less than 0 for one that the font does not have.
	private let widths: (_ first: UInt32) -> [Float]
	/// The width of a word whose letters are joined or placed by the rules of their script, or
	/// that the font lacks, in whatever font has it. Systems may differ in this.
	private let measure: (_ word: [Unicode.Scalar]) -> Double
	/// By the high part of the character.
	private var pages: [[Float]] = []

	public init(
		face: PageFace, size: Double, ascent: Double, descent: Double, widths: @escaping (_ first: UInt32) -> [Float],
		measure: @escaping (_ word: [Unicode.Scalar]) -> Double
	) {
		self.face = face
		self.size = size
		self.ascent = ascent
		self.descent = descent
		self.widths = widths
		self.measure = measure
	}

	/// Less than 0 if the font has no such character.
	@inline(__always)
	func width(of scalar: Unicode.Scalar) -> Float {
		let page = Int(scalar.value >> 8)
		// (No page of the fonts that programs ship is further than this.)
		guard page < 0x100 else { return -1 }
		if page < pages.count, !pages[page].isEmpty { return pages[page][Int(scalar.value & 0xFF)] }
		return load(page)[Int(scalar.value & 0xFF)]
	}

	private func load(_ page: Int) -> [Float] {
		while pages.count <= page { pages.append([]) }
		var new = widths(UInt32(page) << 8)
		while new.count < 256 { new.append(-1) }
		pages[page] = new
		return new
	}

	func width(ofWord word: ArraySlice<Unicode.Scalar>) -> Double { measure(Array(word)) }
}

/// The fonts of a page, made when they are first needed.
public final class PageFonts {
	private let make: (_ face: PageFace, _ size: Double) -> PageFont
	private var fonts: [PageFont] = []

	public init(_ make: @escaping (_ face: PageFace, _ size: Double) -> PageFont) { self.make = make }

	public func font(_ face: PageFace, _ size: Double) -> PageFont {
		// There are a dozen of them at most.
		for font in fonts where font.face == face && font.size == size { return font }
		let font = make(face, size)
		fonts.append(font)
		return font
	}
}

/// What the characters of a script ask for.
enum PageScript {
	/// Letters that are joined, or placed around each other: a word has to be measured and drawn as a whole.
	static func isShaped(_ scalar: Unicode.Scalar) -> Bool {
		let value = scalar.value
		guard value >= 0x0590 else { return false }
		switch value {
		case 0x0590...0x109F, 0x1780...0x18AF, 0x1900...0x1CFF, 0xA800...0xABFF, 0xFB1D...0xFDFF, 0xFE70...0xFEFE, 0x10800...0x11FFF,
			0x1E800...0x1EFFF:
			return true
		default: return false
		}
	}

	/// Written from right to left.
	static func isRightToLeft(_ scalar: Unicode.Scalar) -> Bool {
		switch scalar.value {
		case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFE, 0x10800...0x10FFF, 0x1E800...0x1EFFF: return true
		default: return false
		}
	}

	/// Goes with the character before it.
	static func isJoined(_ scalar: Unicode.Scalar) -> Bool { scalar.value >= 0x300 && gridWidth(of: scalar) == 0 }
	static func isWide(_ scalar: Unicode.Scalar) -> Bool { scalar.value >= 0x1100 && gridWidth(of: scalar) == 2 }

	/// Punctuation that no line begins with, and that no line ends with, in Chinese and Japanese.
	static func isClosing(_ value: UInt32) -> Bool {
		switch value {
		case 0x3001, 0x3002, 0x3005, 0x3009, 0x300B, 0x300D, 0x300F, 0x3011, 0x3015, 0x3017, 0x301F, 0x30FB, 0x30FC, 0xFF01, 0xFF09, 0xFF0C,
			0xFF0E, 0xFF1A, 0xFF1B, 0xFF1F, 0xFF3D, 0xFF5D:
			return true
		default: return false
		}
	}
	static func isOpening(_ value: UInt32) -> Bool {
		switch value {
		case 0x3008, 0x300A, 0x300C, 0x300E, 0x3010, 0x3014, 0x3016, 0x301D, 0xFF08, 0xFF3B, 0xFF5B: return true
		default: return false
		}
	}
}
