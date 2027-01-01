import CoreGraphics
import RawEditEditor

extension EditorPalette {
	/// The colours that a theme sets, by the names they have in the settings.
	public enum Part: String, CaseIterable, Sendable {
		case paper, ink, faint, control, selection, selectionInk, match, matchInk, cursor, cursorLine, words, ribbon
		case comment, string, number, keyword, name, type, function, punctuation

		public var title: String {
			switch self {
			case .paper: return "Background"
			case .ink: return "Text"
			case .faint: return "Line Numbers"
			case .control: return "Control Characters"
			case .selection: return "Selection"
			case .selectionInk: return "Selected Text"
			case .match: return "Found"
			case .matchInk: return "Found Text"
			case .cursor: return "Cursor"
			case .cursorLine: return "Cursor's Line"
			case .words: return "Same Words"
			case .ribbon: return "Folding Ribbon"
			case .comment: return "Comments"
			case .string: return "Strings"
			case .number: return "Numbers"
			case .keyword: return "Keywords"
			case .name: return "Names"
			case .type: return "Types"
			case .function: return "Functions"
			case .punctuation: return "Punctuation"
			}
		}

		/// The kind of token, for the parts that are code.
		public var token: TokenClass? {
			switch self {
			case .comment: return .comment
			case .string: return .string
			case .number: return .number
			case .keyword: return .keyword
			case .name: return .name
			case .type: return .type
			case .function: return .function
			case .punctuation: return .punctuation
			default: return nil
			}
		}
	}

	public subscript(part part: Part) -> CGColor {
		get {
			if let token = part.token { return self[token] }
			switch part {
			case .paper: return paper
			case .faint: return faint
			case .control: return control
			case .selection: return selectionPaper
			case .selectionInk: return selectionInk
			case .match: return matchPaper
			case .matchInk: return matchInk
			case .cursor: return cursor
			case .cursorLine: return cursorLine
			case .words: return words
			case .ribbon: return ribbon
			default: return ink
			}
		}
		set {
			if let token = part.token { return self[token] = newValue }
			switch part {
			case .paper: paper = newValue
			case .faint: faint = newValue
			case .control: control = newValue
			case .selection:
				selectionPaper = newValue
				inactiveSelectionPaper = newValue.copy(alpha: newValue.alpha * 0.5) ?? newValue
			case .selectionInk:
				selectionInk = newValue
				inactiveSelectionInk = newValue
			case .match: matchPaper = newValue
			case .matchInk: matchInk = newValue
			case .cursor: cursor = newValue
			case .cursorLine: cursorLine = newValue
			case .words: words = newValue
			case .ribbon: ribbon = newValue
			default:
				// What was drawn in the colour of the text goes along with it.
				let old = ink
				ink = newValue
				if cursor == old { cursor = newValue }
				if selectionInk == old { selectionInk = newValue }
				if inactiveSelectionInk == old { inactiveSelectionInk = newValue }
			}
		}
	}

	/// With these colours (`#RRGGBB`, by the names of `Part`) in place of its own. What is no colour is left out.
	public func themed(_ colours: [String: String]) -> EditorPalette {
		var palette = self
		// (In this order: the text's colour comes before those that go along with it.)
		for part in Part.allCases {
			if let colour = colours[part.rawValue].flatMap(EditorPalette.colour) { palette[part: part] = colour }
			// (So do those that are made from paper and ink, which are the first two.)
			if part == .ink, colours[Part.paper.rawValue] != nil || colours[Part.ink.rawValue] != nil { palette.blend() }
		}
		return palette
	}

	public static func colour(_ text: String) -> CGColor? {
		let digits = text.hasPrefix("#") ? text.dropFirst() : Substring(text)
		guard digits.count == 6, digits.allSatisfy({ $0.isASCII && $0.isHexDigit }), let value = Int(digits, radix: 16) else { return nil }
		func part(_ shift: Int) -> CGFloat { CGFloat(value >> shift & 0xFF) / 255 }
		return CGColor(srgbRed: part(16), green: part(8), blue: part(0), alpha: 1)
	}

	/// `#RRGGBB`, without how far it can be seen through.
	public static func text(of colour: CGColor) -> String {
		guard let space = CGColorSpace(name: CGColorSpace.sRGB), let parts = colour.converted(to: space, intent: .defaultIntent, options: nil)?.components,
			parts.count >= 3 else { return "#000000" }
		let digits = "0123456789ABCDEF".map(String.init)
		return "#" + parts.prefix(3).map { part in
			let value = Int((min(max(part, 0), 1) * 255).rounded())
			return digits[value >> 4] + digits[value & 15]
		}.joined()
	}
}

/// Colours that go together, for light and for dark windows.
public struct EditorTheme: Sendable {
	public let name: String
	public let light: [String: String]
	public let dark: [String: String]

	private static func table(_ values: [(EditorPalette.Part, String)]) -> [String: String] {
		var table: [String: String] = [:]
		for (part, colour) in values { table[part.rawValue] = colour }
		return table
	}

	public static let all: [EditorTheme] = [
		// The system's colours.
		EditorTheme(name: "RawEdit", light: [:], dark: [:]),
		EditorTheme(
			name: "Solarized",
			light: table([
				(.paper, "#FDF6E3"), (.ink, "#586E75"), (.faint, "#93A1A1"), (.control, "#DC322F"), (.selection, "#EEE8D5"),
				(.match, "#F2D58A"), (.matchInk, "#073642"), (.comment, "#93A1A1"), (.string, "#2AA198"), (.number, "#D33682"),
				(.keyword, "#859900"), (.name, "#268BD2"), (.type, "#B58900"), (.function, "#6C71C4"), (.punctuation, "#657B83"),
			]),
			dark: table([
				(.paper, "#002B36"), (.ink, "#93A1A1"), (.faint, "#586E75"), (.control, "#DC322F"), (.selection, "#0A4352"),
				(.match, "#B58900"), (.matchInk, "#002B36"), (.comment, "#657B83"), (.string, "#2AA198"), (.number, "#D33682"),
				(.keyword, "#859900"), (.name, "#268BD2"), (.type, "#B58900"), (.function, "#6C71C4"), (.punctuation, "#839496"),
			])),
		EditorTheme(
			name: "Paper",
			light: table([
				(.paper, "#F7F3EA"), (.ink, "#33302A"), (.faint, "#A79F8D"), (.selection, "#E3D9BF"), (.comment, "#8C8472"),
				(.string, "#4F7A3A"), (.number, "#A85B14"), (.keyword, "#A03050"), (.name, "#2F6690"), (.type, "#1F7A74"),
				(.function, "#6B4FA0"), (.punctuation, "#6B6558"),
			]),
			dark: table([
				(.paper, "#26231E"), (.ink, "#DDD5C4"), (.faint, "#7A7364"), (.selection, "#4A4333"), (.comment, "#8F8775"),
				(.string, "#A3BE7C"), (.number, "#DDA15E"), (.keyword, "#E07A93"), (.name, "#83B5D6"), (.type, "#77BDB4"),
				(.function, "#B7A1DE"), (.punctuation, "#AAA292"),
			])),
		EditorTheme(
			name: "High Contrast",
			light: table([
				(.paper, "#FFFFFF"), (.ink, "#000000"), (.faint, "#595959"), (.control, "#B00000"), (.selection, "#B3D7FF"),
				(.match, "#FFE000"), (.comment, "#4A4A4A"), (.string, "#00600F"), (.number, "#8A3A00"), (.keyword, "#9B0045"),
				(.name, "#003E9C"), (.type, "#00595E"), (.function, "#4A1FB8"), (.punctuation, "#000000"),
			]),
			dark: table([
				(.paper, "#000000"), (.ink, "#FFFFFF"), (.faint, "#A6A6A6"), (.control, "#FF6B6B"), (.selection, "#1F4E8C"),
				(.match, "#FFE000"), (.comment, "#B8B8B8"), (.string, "#7CFC8A"), (.number, "#FFB454"), (.keyword, "#FF7EB6"),
				(.name, "#7CC7FF"), (.type, "#5FE3E8"), (.function, "#C9A6FF"), (.punctuation, "#FFFFFF"),
			])),
	]
}
