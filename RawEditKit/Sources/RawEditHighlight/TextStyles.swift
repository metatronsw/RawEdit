/// RawEdit: how letters look besides their colour. Kept apart from the tokens, so that whoever only uses those
/// (ThinkNodes, its WebAssembly module) sees no difference.

/// Several can hold at once.
public struct CodeTextStyle: OptionSet, Sendable, Hashable {
	public let rawValue: UInt8
	public init(rawValue: UInt8) { self.rawValue = rawValue }

	public static let bold = CodeTextStyle(rawValue: 1 << 0)
	public static let italic = CodeTextStyle(rawValue: 1 << 1)
	/// No language gives this one yet: Markdown has no underlining.
	public static let underline = CodeTextStyle(rawValue: 1 << 2)
}

public struct CodeStyledRange: Equatable, Sendable {
	public var style: CodeTextStyle
	/// UTF-8 byte offsets in the source.
	public var range: Range<Int>

	public init(style: CodeTextStyle, range: Range<Int>) {
		self.style = style
		self.range = range
	}
}

public struct CodeTextStyles: Equatable, Sendable {
	/// In order, without overlaps; text that has no style is not in it.
	public var ranges: [CodeStyledRange] = []
	/// What comes after the source can change nothing before this offset. (After it, it can: the
	/// `**` that closes a bold part may be further down in the same paragraph.)
	public var settled = 0

	public init() {}
}

extension CodeLanguageKind {
	/// The styles of a source that begins where a file begins; nil for a language that has none.
	public func textStyles(in bytes: [UInt8]) -> CodeTextStyles? {
		guard self == .markdown else { return nil }
		var blocks = MarkdownStyles(bytes)
		return blocks.run()
	}
}
