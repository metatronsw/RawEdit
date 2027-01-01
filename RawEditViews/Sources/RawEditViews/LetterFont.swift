#if canImport(AppKit)
import AppKit

/// The letters of one kind of text (comments, keywords, …): another family than the grid has, another face, or both.
/// The size is the grid's.
public struct LetterFont: Equatable, Sendable {
	/// The system's own fixed-width font, as a family.
	public static let systemFamily = "System"

	/// Nil: the family of the grid's font.
	public var family: String?
	/// `Medium`, `Bold Italic`, …: one of `faces(ofFamily:)`. Nil: the regular one.
	public var face: String?

	public init(family: String? = nil, face: String? = nil) {
		self.family = family
		self.face = face
	}

	private static let weights: [(name: String, weight: NSFont.Weight, number: Int)] = [
		("Regular", .regular, 5), ("Light", .light, 3), ("Medium", .medium, 6), ("Semibold", .semibold, 8), ("Bold", .bold, 9), ("Heavy", .heavy, 11),
	]
	private static func isSlanted(_ face: String) -> Bool { face.contains("Italic") || face.contains("Oblique") }
	/// `Bold Italic` without the second word; `Italic` alone is `Regular`.
	private static func upright(_ face: String) -> String {
		let left = face.split(separator: " ").filter { !isSlanted(String($0)) }.joined(separator: " ")
		return left.isEmpty ? "Regular" : left
	}
	private static func members(_ family: String) -> [(font: String, face: String)] {
		(NSFontManager.shared.availableMembers(ofFontFamily: family) ?? []).compactMap { member in
			guard member.count > 1, let font = member[0] as? String, let face = member[1] as? String else { return nil }
			return (font, face)
		}
	}

	/// What a family has. One without italics gets them by slanting.
	public static func faces(ofFamily family: String) -> [String] {
		var faces = family == systemFamily ? weights.map(\.name) : members(family).map(\.face)
		if !faces.contains(where: isSlanted) { faces += faces.map { $0 == "Regular" ? "Italic" : $0 + " Italic" } }
		return faces
	}

	/// `main` is the font of the grid.
	func font(main: NSFont) -> NSFont {
		let size = main.pointSize, face = face ?? "Regular"
		let family = family ?? (main.fontName.hasPrefix(".") ? LetterFont.systemFamily : main.familyName ?? LetterFont.systemFamily)
		let plain = LetterFont.upright(face), isSlanted = LetterFont.isSlanted(face)
		let weight = LetterFont.weights.first { $0.name == plain } ?? LetterFont.weights[0]
		func slanted(_ font: NSFont) -> NSFont {
			let found = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.italic)), size: size)
			if let found, found.fontDescriptor.symbolicTraits.contains(.italic), found.familyName == font.familyName { return found }
			var slant = CGAffineTransform(a: 1, b: 0, c: 0.2, d: 1, tx: 0, ty: 0)
			return CTFontCreateCopyWithAttributes(font, 0, &slant, nil) as NSFont
		}
		if family != LetterFont.systemFamily {
			let members = LetterFont.members(family)
			if let name = members.first(where: { $0.face == face })?.font, let font = NSFont(name: name, size: size) { return font }
			if isSlanted, let name = members.first(where: { $0.face == plain })?.font, let font = NSFont(name: name, size: size) { return slanted(font) }
			// The family has changed, and calls its faces something else.
			if let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: weight.number, size: size) {
				return isSlanted ? slanted(font) : font
			}
		}
		let font = NSFont.monospacedSystemFont(ofSize: size, weight: weight.weight)
		return isSlanted ? slanted(font) : font
	}
}
#endif
