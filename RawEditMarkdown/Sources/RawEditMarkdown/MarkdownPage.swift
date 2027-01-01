import CoreGraphics
import Foundation

/// A heading of the text that a page shows.
public struct MarkdownHeading: Sendable, Equatable {
	/// 1 to 6.
	public var level: Int
	public var title: String
	/// The line it is at in the text, from 1; nil if the page does not tell.
	public var line: Int?

	public init(level: Int, title: String, line: Int?) {
		self.level = level
		self.title = title
		self.line = line
	}
}

/// What a page of a Markdown text needs from the program around it. Nothing is loaded from the network.
public struct MarkdownSource {
	public typealias Image = (data: Data, type: String)

	/// The file that a picture's address leads to, and its media type; nil leaves the
	/// picture out. Whether the file may be shown is for this function to decide.
	public var image: @Sendable (_ file: URL) async -> Image?
	/// Where addresses in the text start from: the folder of the document.
	public var folder: URL?
	/// A link to another file.
	public var openFile: (_ file: URL) -> Void
	/// A link to the web or a mail address; nil hands it to the system.
	public var openAddress: ((_ address: URL) -> Void)?

	public init(
		folder: URL? = nil, image: @escaping @Sendable (_ file: URL) async -> Image? = { _ in nil },
		openFile: @escaping (_ file: URL) -> Void = { _ in }, openAddress: ((_ address: URL) -> Void)? = nil
	) {
		self.folder = folder
		self.image = image
		self.openFile = openFile
		self.openAddress = openAddress
	}
}

/// Where an address in a text leads.
enum MarkdownAddress: Equatable {
	/// A place on the same page.
	case anchor(String)
	case file(URL)
	case outside(URL)
	/// A picture in the text itself.
	case data(Data)

	init?(_ bytes: [UInt8], folder: URL?) {
		let text = String(decoding: bytes, as: UTF8.self)
		if text.hasPrefix("#") {
			self = .anchor(text.dropFirst().removingPercentEncoding ?? String(text.dropFirst()))
			return
		}
		// (A letter before the colon could be a disk, but not on the systems this is for.)
		if let colon = text.firstIndex(of: ":"), !text[..<colon].isEmpty,
			text[..<colon].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) })
		{
			switch text[..<colon].lowercased() {
			case "http", "https", "mailto":
				guard let url = URL(string: text) ?? URL(string: Self.escaped(text)) else { return nil }
				self = .outside(url)
			case "data":
				guard let comma = text.firstIndex(of: ",") else { return nil }
				let rest = text[text.index(after: comma)...]
				let plain = rest.removingPercentEncoding ?? String(rest)
				if text[..<comma].hasSuffix(";base64") {
					guard let data = Data(base64Encoded: plain, options: .ignoreUnknownCharacters) else { return nil }
					self = .data(data)
				} else {
					self = .data(Data(plain.utf8))
				}
			default: return nil
			}
			return
		}
		// Not another computer's file.
		guard !text.isEmpty, !text.hasPrefix("//") else { return nil }
		var path = text.prefix { $0 != "#" && $0 != "?" }[...]
		if path.isEmpty { path = "." }
		let name = path.removingPercentEncoding ?? String(path)
		let file = name.hasPrefix("/") ? URL(fileURLWithPath: name) : (folder ?? URL(fileURLWithPath: "/")).appendingPathComponent(name)
		self = .file(file.standardizedFileURL)
	}

	private static func escaped(_ text: String) -> String {
		text.addingPercentEncoding(withAllowedCharacters: CharacterSet.urlFragmentAllowed.union(CharacterSet(charactersIn: "#%"))) ?? text
	}
}

#if canImport(AppKit)
import AppKit

/// The formatted page beside the editor in a `MarkdownSplitPanel`: a `MarkdownView`, or another view that does the same.
@MainActor
public protocol MarkdownPage: NSView {
	/// Shows this text (UTF-8). The page is made in the background; where it is scrolled to stays.
	func show(utf8 text: [UInt8])
	/// The headings of the text that is shown, in order.
	var headings: [MarkdownHeading] { get }
	var onHeadingsChanged: (() -> Void)? { get set }
	/// The page could not be made: nothing is shown until another text comes.
	var hasFailed: Bool { get }
	var onFailureChanged: (() -> Void)? { get set }
	/// 1 is the ordinary size.
	var zoom: CGFloat { get set }
	/// Goes along with the text: `line` (from 1, with a fraction) is at the top of the editor.
	func follow(line: Double, atEnd: Bool)
	/// Puts one of `headings` at the top.
	func scroll(toHeading index: Int)
	/// The longest text that it can cope with, in bytes.
	static var limit: Int { get }
}
#endif
