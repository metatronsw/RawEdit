#if canImport(AppKit)
import AppKit
import RawEditHTML
import RawEditMarkdown
import RawEditViews

/// The split panel asks nothing more of a page than this; it does not have to be one of Markdown.
extension HTMLPreview: MarkdownPage {
	/// A web page has none to go to.
	public var headings: [MarkdownHeading] { [] }
	public var onHeadingsChanged: (() -> Void)? { get { nil } set {} }
	public func scroll(toHeading index: Int) {}
}

extension MarkdownSplitPanel {
	/// An HTML text with its web page beside it, instead of it, or not at all.
	public convenience init(editor: EditorPanel, html source: HTMLPreview.Source) {
		self.init(editor: editor) { HTMLPreview(source: source) }
	}
	/// The page, if it is there and is a web page.
	public var webPage: HTMLPreview? { page as? HTMLPreview }
}
#endif
