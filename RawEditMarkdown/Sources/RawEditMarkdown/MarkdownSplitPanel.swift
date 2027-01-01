#if canImport(AppKit)
import AppKit
import RawEditEditor
import RawEditSession
import RawEditViews

/// An editor panel with the formatted page beside it, instead of it, or not at all. The
/// panel stays the same one in every mode, with its undo, cursor and place in the text.
/// It keeps its own delegate; this view listens as its `companion`.
public final class MarkdownSplitPanel: NSView, NSSplitViewDelegate, EditorPanelDelegate {
	public enum Mode: String, CaseIterable, Sendable {
		/// Only the text.
		case source
		/// The text and the page side by side.
		case both
		/// Only the page.
		case page
	}

	public let editor: EditorPanel

	public var mode = Mode.source { didSet { if mode != oldValue { modeChanged() } } }

	/// Makes the page when it is first needed. Another function makes another page in its place, for another document or
	/// of another kind.
	public var makePage: @MainActor () -> any MarkdownPage {
		didSet {
			guard let old = page else { return }
			let hadKeyboard = (window?.firstResponder as? NSView)?.isDescendant(of: old) ?? false
			old.onHeadingsChanged = nil
			old.onFailureChanged = nil
			old.removeFromSuperview()
			page = nil
			shown = nil
			if hadKeyboard { window?.makeFirstResponder(pageSide) }
			update(after: 0)
		}
	}

	/// In bytes; a longer text has `tooLargeText` in place of its page. The page's own limit holds in any case.
	public var limit = Int.max { didSet { update(after: 0) } }
	public var tooLargeText = "This text is too long for a preview." { didSet { showNote() } }
	/// Shown when the page cannot cope with the text.
	public var failureText = "The preview of this text could not be shown." { didSet { showNote() } }

	/// The page is also made while only the text is shown, for `headings`.
	public var keepsHeadings = false { didSet { if keepsHeadings { update(after: 0) } } }
	public var headings: [MarkdownHeading] { isTooLarge ? [] : page?.headings ?? [] }
	public var onHeadingsChanged: (() -> Void)?

	/// The size of the page; 1 is the ordinary one.
	public var zoom: CGFloat = 1 { didSet { page?.zoom = zoom } }

	/// How long after the last edit the page is made anew.
	public var delay: TimeInterval = 0.3

	/// The page, once it was needed.
	public private(set) var page: (any MarkdownPage)?
	public private(set) var isTooLarge = false

	private let split = NSSplitView()
	private let pageSide = NSView()
	private let note = NSTextField(wrappingLabelWithString: "")
	/// The editor's part of the width.
	private var share: CGFloat = 0.5
	private var isPlacing = false
	private var pending: Task<Void, Never>?
	/// What the page was last made from.
	private var shown: (version: Int, encoding: TextEncoding)?
	private var isJumping = false

	/// With RawEdit's own page (`MarkdownView`).
	public convenience init(editor: EditorPanel, source: MarkdownSource) {
		self.init(editor: editor) { MarkdownView(source: source) }
	}

	public init(editor: EditorPanel, makePage: @escaping @MainActor () -> any MarkdownPage) {
		self.editor = editor
		self.makePage = makePage
		super.init(frame: .zero)
		split.isVertical = true
		split.dividerStyle = .thin
		split.delegate = self
		split.addSubview(editor)
		split.addSubview(pageSide)
		split.autoresizingMask = [.width, .height]
		addSubview(split)

		note.alignment = .center
		note.textColor = .secondaryLabelColor
		note.isHidden = true
		note.translatesAutoresizingMaskIntoConstraints = false
		pageSide.addSubview(note)
		let width = note.widthAnchor.constraint(lessThanOrEqualTo: pageSide.widthAnchor, constant: -24)
		width.priority = .defaultHigh
		NSLayoutConstraint.activate([
			note.centerXAnchor.constraint(equalTo: pageSide.centerXAnchor),
			note.centerYAnchor.constraint(equalTo: pageSide.centerYAnchor), width,
		])
		pageSide.isHidden = true
		editor.companion = self
	}

	@available(*, unavailable)
	public required init?(coder: NSCoder) { fatalError("not used") }

	// MARK: Which sides are there

	private func modeChanged() {
		let hadKeyboard = (window?.firstResponder as? NSView)?.isDescendant(of: self) ?? false
		editor.isHidden = mode == .page
		pageSide.isHidden = mode == .source
		place()
		if mode != .source {
			update(after: 0)
			follow()
		}
		if hadKeyboard {
			window?.makeFirstResponder(mode == .page ? page ?? pageSide : editor.gridView)
		}
		if mode != .page { editor.refresh() }
	}

	public override func layout() {
		super.layout()
		place()
	}

	private func place() {
		isPlacing = true
		split.frame = bounds
		split.adjustSubviews()
		if mode == .both, bounds.width > 0 { split.setPosition((bounds.width * share).rounded(), ofDividerAt: 0) }
		isPlacing = false
	}

	public func splitViewDidResizeSubviews(_ notification: Notification) {
		guard !isPlacing, mode == .both, split.bounds.width > 0 else { return }
		share = editor.frame.width / split.bounds.width
	}

	private func least(_ split: NSSplitView) -> CGFloat { min(180, split.bounds.width / 3) }

	public func splitView(_ split: NSSplitView, constrainMinCoordinate at: CGFloat, ofSubviewAt index: Int) -> CGFloat {
		least(split)
	}

	public func splitView(_ split: NSSplitView, constrainMaxCoordinate at: CGFloat, ofSubviewAt index: Int) -> CGFloat {
		split.bounds.width - least(split)
	}

	// With one side alone the divider would stay at the edge, where it takes the mouse from the window's own edge and can
	// be dragged to bring the empty side into view.
	public func splitView(_ split: NSSplitView, shouldHideDividerAt index: Int) -> Bool { mode != .both }
	public func splitView(
		_ split: NSSplitView, effectiveRect proposed: NSRect, forDrawnRect drawn: NSRect, ofDividerAt index: Int
	) -> NSRect { mode == .both ? proposed : .zero }

	// MARK: The page

	/// Makes the page again if the text is another one than it shows.
	private func update(after delay: TimeInterval) {
		guard mode != .source || keepsHeadings else { return }
		pending?.cancel()
		pending = Task { [weak self] in
			if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1e9)) }
			guard !Task.isCancelled else { return }
			self?.render()
		}
	}

	private func render() {
		guard mode != .source || keepsHeadings else { return }
		let session = editor.session
		let wasTooLarge = isTooLarge
		let page = page ?? newPage()
		isTooLarge = session.document.count > min(limit, type(of: page).limit)
		showNote()
		if isTooLarge != wasTooLarge { onHeadingsChanged?() }
		let version = session.document.contentVersion, encoding = session.editor.encoding
		if isTooLarge || shown.map({ $0 == (version, encoding) }) ?? false { return }
		guard let bytes = try? session.content().bytes else { return }
		shown = (version, encoding)
		page.show(utf8: encoding == .utf8 ? bytes : Array(encoding.string(from: bytes).utf8))
	}

	private func showNote() {
		let hasFailed = page?.hasFailed ?? false
		note.stringValue = isTooLarge ? tooLargeText : failureText
		note.isHidden = !isTooLarge && !hasFailed
		page?.isHidden = isTooLarge || hasFailed
	}

	private func newPage() -> any MarkdownPage {
		let page = makePage()
		page.zoom = zoom
		page.frame = pageSide.bounds
		page.autoresizingMask = [.width, .height]
		page.onHeadingsChanged = { [weak self] in self?.onHeadingsChanged?() }
		page.onFailureChanged = { [weak self] in self?.showNote() }
		pageSide.addSubview(page)
		self.page = page
		(page as? MarkdownView)?.onShowLine = { [weak self] line in self?.showInText(line) }
		if mode == .page, window?.firstResponder === pageSide { window?.makeFirstResponder(page) }
		follow()
		return page
	}

	private func follow() {
		guard !isJumping, mode != .source, let line = editor.topLinePosition else { return }
		// A text that fits is at its start and its end at once.
		page?.follow(line: line, atEnd: editor.isAtEnd && line > 1)
	}

	/// Puts one of `headings` at the top of both sides.
	public func scroll(toHeading index: Int) {
		guard headings.indices.contains(index) else { return }
		page?.scroll(toHeading: index)
		guard let line = headings[index].line else { return }
		showLine(line)
	}

	/// The same place in the text; the page stays where it is.
	private func showInText(_ line: Int) {
		if mode == .page { mode = .both }
		showLine(line)
		window?.makeFirstResponder(editor.gridView)
	}

	private func showLine(_ line: Int) {
		isJumping = true
		_ = try? editor.session.goTo(line: line)
		_ = try? editor.session.scrollTo(line: line)
		editor.refresh()
		isJumping = false
	}

	/// Makes no more pages. Call it with the panel's own `stop()`.
	public func stop() {
		pending?.cancel()
		editor.companion = nil
		page?.onHeadingsChanged = nil
		page?.onFailureChanged = nil
	}

	// MARK: What the editor tells

	public func editorPanelDidEdit(_ panel: EditorPanel) { update(after: delay) }
	public func editorPanelDidScroll(_ panel: EditorPanel) { follow() }
	public func editorPanel(_ panel: EditorPanel, didRefresh status: Session.StatusInfo, text: String) {
		if let shown, shown.encoding != panel.session.editor.encoding { update(after: 0) }
	}
}
#endif
