import CoreGraphics
import Foundation
import RawEditEditor

/// The colours of a page.
public struct PagePalette {
	public var paper: CGColor
	public var ink: CGColor
	public var link: CGColor
	/// Of lines: under headings, around cells, beside quotes.
	public var line: CGColor
	/// Behind code, and behind every second row of a table.
	public var soft: CGColor
	/// How strong the letters in quotes and in footnotes are.
	public var quiet: CGFloat
	public var selection: CGColor
	/// While the page does not have the keyboard.
	public var inactiveSelection: CGColor
	/// What was searched for, and the one of these that it is at.
	public var match: CGColor
	public var currentMatch: CGColor
	/// By `TokenClass.rawValue`; the ink is used where one is missing.
	public var tokens: [CGColor]

	/// Everything else is made from these.
	public init(paper: CGColor, ink: CGColor, selection: CGColor? = nil) {
		self.paper = paper
		self.ink = ink
		func thin(_ alpha: CGFloat) -> CGColor { ink.copy(alpha: ink.alpha * alpha) ?? ink }
		func tint(_ rgb: UInt32) -> CGColor { PagePalette.mix(ink, 0.35, rgb) }
		link = tint(0x0969DA)
		line = thin(0.18)
		soft = thin(0.07)
		quiet = 0.65
		self.selection = selection ?? CGColor(srgbRed: 0.25, green: 0.55, blue: 1, alpha: 0.35)
		inactiveSelection = thin(0.15)
		match = CGColor(srgbRed: 1, green: 0.8, blue: 0, alpha: 0.35)
		currentMatch = CGColor(srgbRed: 1, green: 0.65, blue: 0, alpha: 0.75)
		tokens = [CGColor](repeating: ink, count: TokenClass.allCases.count)
		for (token, colour) in [
			(TokenClass.comment, thin(0.55)), (.punctuation, thin(0.65)), (.string, tint(0x2F9E44)), (.number, tint(0xE8750A)),
			(.keyword, tint(0xD6336C)), (.name, tint(0x1C7ED6)), (.type, tint(0x0C9AA6)), (.function, tint(0x7950F2)),
		] { tokens[Int(token.rawValue)] = colour }
	}

	/// The same as the web page's style sheet: GitHub's look, and RawEdit's syntax colours.
	public static var light: PagePalette { PagePalette(
		paper: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1), ink: CGColor(srgbRed: 0.11, green: 0.11, blue: 0.118, alpha: 1)) }
	public static var dark: PagePalette { PagePalette(
		paper: CGColor(srgbRed: 0.118, green: 0.118, blue: 0.118, alpha: 1), ink: CGColor(srgbRed: 0.922, green: 0.922, blue: 0.922, alpha: 1)) }

	/// So much of the first colour, and the rest of the second, as the eye sees it (Oklab), so that a tint is
	/// readable on light and dark paper alike.
	static func mix(_ ink: CGColor, _ part: Double, _ rgb: UInt32) -> CGColor {
		let space = CGColorSpace(name: CGColorSpace.sRGB)!
		let own = ink.converted(to: space, intent: .defaultIntent, options: nil)?.components ?? [0, 0, 0, 1]
		func line(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
		func curve(_ value: Double) -> Double {
			let value = min(max(value, 0), 1)
			return value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055
		}
		func lab(_ r: Double, _ g: Double, _ b: Double) -> [Double] {
			let r = line(r), g = line(g), b = line(b)
			let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
			let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
			let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
			return [
				0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s, 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
				0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s,
			]
		}
		let one = lab(Double(own[0]), Double(own.count > 2 ? own[1] : own[0]), Double(own.count > 2 ? own[2] : own[0]))
		let other = lab(Double(rgb >> 16) / 255, Double(rgb >> 8 & 255) / 255, Double(rgb & 255) / 255)
		let mixed = (0..<3).map { one[$0] * part + other[$0] * (1 - part) }
		let l = pow(mixed[0] + 0.3963377774 * mixed[1] + 0.2158037573 * mixed[2], 3)
		let m = pow(mixed[0] - 0.1055613458 * mixed[1] - 0.0638541728 * mixed[2], 3)
		let s = pow(mixed[0] - 0.0894841775 * mixed[1] - 1.2914855480 * mixed[2], 3)
		return CGColor(
			srgbRed: curve(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
			green: curve(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
			blue: curve(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s), alpha: ink.alpha)
	}
}
