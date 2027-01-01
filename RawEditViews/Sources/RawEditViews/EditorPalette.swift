import CoreGraphics
import RawEditEditor

/// The colours the grid is drawn with.
///
/// A renderer asks for its palette each time it draws, so colours that differ between
/// light and dark windows, or that the user changes, are always the present ones.
public struct EditorPalette {
	/// Behind the text, and the text itself.
	public var paper: CGColor
	public var ink: CGColor
	/// Line numbers, offsets and placeholders; also the outline of an inactive cursor.
	public var faint: CGColor
	/// Signs that stand for control characters.
	public var control: CGColor
	public var selectionPaper: CGColor
	public var selectionInk: CGColor
	/// The selection while the editor does not have the keyboard.
	public var inactiveSelectionPaper: CGColor
	public var inactiveSelectionInk: CGColor
	/// The current search hit.
	public var matchPaper: CGColor
	public var matchInk: CGColor
	public var cursor: CGColor
	/// Behind the line of the cursor, and behind the words that are the same as the one at it.
	public var cursorLine: CGColor
	public var words: CGColor
	/// The blocks beside the text; each that is inside of another adds to its colour.
	public var ribbon: CGColor
	/// Syntax colours by `TokenClass.rawValue - 1`; the ink is used where one is missing.
	private(set) var tokens: [CGColor]

	/// With only paper and ink given, everything else is made from those two.
	public init(paper: CGColor, ink: CGColor) {
		self.paper = paper
		self.ink = ink
		func thin(_ alpha: CGFloat) -> CGColor { ink.copy(alpha: ink.alpha * alpha) ?? ink }
		faint = thin(0.4)
		control = ink
		selectionPaper = thin(0.25)
		selectionInk = ink
		inactiveSelectionPaper = thin(0.12)
		inactiveSelectionInk = ink
		matchPaper = CGColor(red: 1, green: 0.8, blue: 0, alpha: 1)
		matchInk = CGColor(gray: 0, alpha: 1)
		cursor = ink
		cursorLine = thin(0.07)
		words = thin(0.16)
		ribbon = thin(0.6)
		tokens = Array(repeating: ink, count: TokenClass.allCases.count - 1)
	}

	/// The colour of one class of syntax (`.none` is the ink).
	public subscript(token: TokenClass) -> CGColor {
		get {
			let index = Int(token.rawValue) - 1
			return tokens.indices.contains(index) ? tokens[index] : ink
		}
		set {
			let index = Int(token.rawValue) - 1
			if tokens.indices.contains(index) { tokens[index] = newValue } else { ink = newValue }
		}
	}
}

extension EditorPalette {
	/// What is made from paper and ink, without anything that can be seen through where the paper is not.
	mutating func blend() {
		cursorLine = mixed(0.07)
		words = mixed(0.17)
		ribbon = mixed(0.6)
	}

	/// The paper with so much of the ink in it.
	private func mixed(_ part: CGFloat) -> CGColor {
		paper.mixed(with: ink, part)
	}

	/// RawEdit's syntax colours, on black or white.
	mutating func setTints(isDark: Bool) {
		for (token, colour) in isDark ? EditorPalette.darkTints : EditorPalette.lightTints { self[token] = colour }
	}

	private static let lightTints = tints(isDark: false)
	private static let darkTints = tints(isDark: true)

	/// The hue mixed with a third of the text colour (black or white).
	private static func tints(isDark: Bool) -> [(TokenClass, CGColor)] {
		func tint(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> CGColor {
			func mix(_ value: CGFloat) -> CGFloat { (value * 0.65 + (isDark ? 255 * 0.35 : 0)) / 255 }
			return CGColor(srgbRed: mix(red), green: mix(green), blue: mix(blue), alpha: 1)
		}
		return [
			(.string, tint(0x2F, 0x9E, 0x44)),  // green
			(.number, tint(0xE8, 0x75, 0x0A)),  // orange
			(.keyword, tint(0xD6, 0x33, 0x6C)),  // pink
			(.name, tint(0x1C, 0x7E, 0xD6)),  // blue
			(.type, tint(0x0C, 0x9A, 0xA6)),  // teal
			(.function, tint(0x79, 0x50, 0xF2)),  // violet
			(.punctuation, CGColor(gray: isDark ? 1 : 0, alpha: 0.7)),
		]
	}
}

extension CGColor {
	/// This colour with so much of the other one laid over it. One that can be seen through gives a thin layer of the other.
	func mixed(with colour: CGColor, _ part: CGFloat) -> CGColor {
		guard alpha >= 1, let space = CGColorSpace(name: CGColorSpace.sRGB),
			let under = converted(to: space, intent: .defaultIntent, options: nil)?.components, under.count >= 3,
			let over = colour.converted(to: space, intent: .defaultIntent, options: nil)?.components, over.count >= 3
		else { return colour.copy(alpha: colour.alpha * part) ?? colour }
		let share = part * colour.alpha
		func mix(_ index: Int) -> CGFloat { under[index] * (1 - share) + over[index] * share }
		return CGColor(srgbRed: mix(0), green: mix(1), blue: mix(2), alpha: 1)
	}
}
