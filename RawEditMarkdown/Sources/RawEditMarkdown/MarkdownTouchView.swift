#if canImport(UIKit)
import RawEditPage
import RawEditViews
#if compiler(>=6.0)
@preconcurrency import UIKit
#else
import UIKit
#endif

/// The formatted page of a Markdown text, drawn by itself: only what is in view is laid out, so its length hardly
/// matters. Nothing in the text can run, and nothing is loaded from the network.
public final class MarkdownView: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
	/// The longest text that it can cope with, in bytes.
	public static let limit = 32 << 20

	public var source: MarkdownSource {
		get { page.source }
		set { page.source = newValue }
	}
	public var fonts: MarkdownFonts {
		get { page.fonts }
		set { page.fonts = newValue }
	}
	/// Asked for the colours each time the page is drawn.
	public var palette: (_ isDark: Bool) -> PagePalette = { $0 ? .dark : .light } { didSet { surface.setNeedsDisplay() } }
	/// The user wants to see where something is in the text: its line, from 1. Without this there is no menu item for it.
	public var onShowLine: ((_ line: Int) -> Void)?

	let page: PageController
	/// Only gives the movement: its content is as high as the page is believed to be, and `surface`, which draws what
	/// is in view, always stays where the view is.
	let scroll = UIScrollView()
	let surface = PageSurface()
	private var selecting: TouchSelection!
	private var isFollowing = false
	private var drift: CADisplayLink?
	private var speed = 0.0, driftPoint = CGPoint.zero

	public init(source: MarkdownSource = MarkdownSource()) {
		page = PageController(source: source)
		super.init(frame: .zero)
		scroll.delegate = self
		scroll.alwaysBounceVertical = true
		scroll.contentInsetAdjustmentBehavior = .never
		// The mouse selects; its wheel scrolls all the same.
		scroll.panGestureRecognizer.allowedTouchTypes = [UITouch.TouchType.direct, .pencil].map { $0.rawValue as NSNumber }
		surface.owner = self
		surface.isOpaque = true
		surface.contentMode = .redraw
		addSubview(scroll)
		scroll.addSubview(surface)
		selecting = TouchSelection(surface)
		let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
		surface.addGestureRecognizer(tap)
		let sideways = UIPanGestureRecognizer(target: self, action: #selector(movedSideways(_:)))
		sideways.allowedTouchTypes = scroll.panGestureRecognizer.allowedTouchTypes
		sideways.allowedScrollTypesMask = .continuous
		sideways.delegate = self
		surface.addGestureRecognizer(sideways)
		scroll.panGestureRecognizer.require(toFail: sideways)
		surface.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:))))
		page.onChange = { [weak self] in self?.pageChanged() }
		page.isSeen = { [weak self] in self?.window != nil }
		page.openOutside = { UIApplication.shared.open($0) }
	}

	@available(*, unavailable)
	public required init?(coder: NSCoder) { fatalError("not used") }

	public override func layoutSubviews() {
		super.layoutSubviews()
		scroll.frame = bounds
		surface.bounds.size = bounds.size
		page.resize(bounds.size)
		align()
	}

	private var selected: Range<PageController.Place>?
	private func pageChanged() {
		align()
		surface.setNeedsDisplay()
		surface.accessibilityElements = nil
		selecting.update()
		if page.selection == nil, selected != nil { selecting.hideMenu() }
		selected = page.selection
	}

	/// Brings the scroll view in line with the page: its height is only known exactly where it was in view.
	private func align() {
		guard let layout = page.layout else { return }
		isFollowing = true
		defer { isFollowing = false }
		let size = CGSize(width: bounds.width, height: layout.height)
		if scroll.contentSize != size { scroll.contentSize = size }
		let y = layout.y(of: page.position), shown = scroll.contentOffset.y
		let most = max(layout.height - bounds.height, 0)
		// Past an end it is on its way back by itself.
		let isPast = (shown < 0 && y <= 0.5) || (shown > most && y >= most - 0.5)
		if !isPast, abs(shown - y) > 0.5 { scroll.contentOffset.y = y }
		surface.center = CGPoint(x: bounds.midX, y: (isPast ? min(max(shown, 0), most) : scroll.contentOffset.y) + bounds.height / 2)
	}

	public func scrollViewDidScroll(_ scrollView: UIScrollView) {
		guard !isFollowing, let layout = page.layout else { return }
		let most = max(layout.height - bounds.height, 0)
		let wanted = min(max(scroll.contentOffset.y, 0), most)
		let before = page.position
		page.scroll(by: wanted - layout.y(of: page.position))
		if page.position == before { align() }
	}
	public func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { selecting.hideMenu() }
	public func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool { page.scroll(toPart: 0); return false }

	// MARK: The page

	/// Shows this text (UTF-8). The page is made in the background; where it is scrolled to stays.
	public func show(utf8 text: [UInt8]) { page.show(text) }
	/// The headings of the text that is shown, in order.
	public var headings: [MarkdownHeading] { page.headings }
	public var onHeadingsChanged: (() -> Void)? {
		get { page.onHeadingsChanged }
		set { page.onHeadingsChanged = newValue }
	}
	/// 1 is the ordinary size.
	public var zoom: CGFloat {
		get { page.zoom }
		set { page.zoom = newValue }
	}
	/// Goes along with an editor: `line` (from 1, with a fraction) is at the top of it.
	public func follow(line: Double, atEnd: Bool) { page.follow(line: line, atEnd: atEnd) }
	/// Puts one of `headings` at the top.
	public func scroll(toHeading index: Int) { page.scroll(toHeading: index) }

	/// Marks a text wherever it is on the page, whatever its case, and goes to the first one from here on; nil ends it.
	public func find(_ text: String?) { page.find(text) }
	public func findNext(backward: Bool = false) { page.findNext(backward: backward) }
	/// How many there are, and which one it is at (from 1).
	public var found: (count: Int, current: Int?) { (page.matches.count, page.current.map { $0 + 1 }) }
	public var onFound: (() -> Void)? {
		get { page.onMatches }
		set { page.onMatches = newValue }
	}

	public var selectedText: String? { page.selection.map(page.text) }

	/// For a `UIPrintInteractionController`.
	public var printRenderer: UIPrintPageRenderer { SheetRenderer(page) }

	// MARK: Touches

	@objc private func tapped(_ gesture: UITapGestureRecognizer) {
		surface.becomeFirstResponder()
		if page.selection != nil { return page.select(nil) }
		if let link = page.link(at: gesture.location(in: surface)) { page.open(link.address) }
	}

	@objc private func hovered(_ gesture: UIHoverGestureRecognizer) {
		let isOn = gesture.state == .began || gesture.state == .changed
		page.hovered = isOn ? page.link(at: gesture.location(in: surface)).map { ($0.item, $0.range) } : nil
	}

	public override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool { shouldBegin(gesture) }
	func shouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
		guard let pan = gesture as? UIPanGestureRecognizer, pan.view === surface else { return true }
		let speed = pan.velocity(in: surface)
		return abs(speed.x) > abs(speed.y) && page.movesSideways(at: pan.location(in: surface))
	}

	@objc private func movedSideways(_ gesture: UIPanGestureRecognizer) {
		let point = gesture.location(in: surface)
		switch gesture.state {
		case .began:
			stopDrifting()
			driftPoint = point
		case .changed:
			_ = page.scrollAside(at: driftPoint, by: -gesture.translation(in: surface).x)
			gesture.setTranslation(.zero, in: surface)
		case .ended:
			speed = -gesture.velocity(in: surface).x
			let link = CADisplayLink(target: self, selector: #selector(drifted(_:)))
			link.add(to: .main, forMode: .common)
			drift = link
		default: break
		}
	}

	/// Goes on a little after the finger has left.
	@objc private func drifted(_ link: CADisplayLink) {
		let time = max(link.targetTimestamp - link.timestamp, 1 / 120)
		speed *= pow(0.002, time)
		if abs(speed) < 12 || !page.scrollAside(at: driftPoint, by: speed * time) { stopDrifting() }
	}
	private func stopDrifting() {
		drift?.invalidate()
		drift = nil
	}
	public override func willMove(toWindow new: UIWindow?) {
		super.willMove(toWindow: new)
		if new == nil { stopDrifting() }
	}
}

/// What is in view of the page.
final class PageSurface: UIView, TouchSelectionHost {
	weak var owner: MarkdownView?
	private var page: PageController? { owner?.page }

	override var canBecomeFirstResponder: Bool { true }

	override func draw(_ rect: CGRect) {
		guard let context = UIGraphicsGetCurrentContext(), let owner else { return }
		var palette = owner.palette(traitCollection.userInterfaceStyle == .dark)
		palette.selection = tintColor.withAlphaComponent(0.25).cgColor
		owner.page.draw(in: context, scale: contentScaleFactor, palette: palette, isActive: true)
	}
	override func traitCollectionDidChange(_ previous: UITraitCollection?) {
		super.traitCollectionDidChange(previous)
		setNeedsDisplay()
	}

	override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool { true }

	// MARK: Selection

	private typealias Place = PageController.Place

	var selectionEdges: (start: CGRect, end: CGRect)? {
		guard let page, let range = page.selection else { return nil }
		func edge(_ place: Place, _ isEnd: Bool) -> CGRect {
			let letter = isEnd ? max(place.offset - 1, 0) : place.offset
			let rects = page.rects(Place(item: place.item, offset: letter)..<Place(item: place.item, offset: letter + 1))
			// Out of view, on the side where it is.
			guard let rect = rects.first else {
				let isAbove = place.item < page.position.item || (place.item == page.position.item && !isEnd)
				return CGRect(x: 0, y: isAbove ? -1000 : bounds.height + 1000, width: 0, height: 20)
			}
			return CGRect(x: isEnd ? rect.maxX : rect.minX, y: rect.minY, width: 0, height: rect.height)
		}
		return (edge(range.lowerBound, false), edge(range.upperBound, true))
	}
	func selectWord(at point: CGPoint) {
		becomeFirstResponder()
		if let place = page?.place(at: point) { page?.beginSelection(at: place, by: .word) }
	}
	func beginSelection(at point: CGPoint) {
		becomeFirstResponder()
		if let place = page?.place(at: point) { page?.beginSelection(at: place, by: .character) }
	}
	func moveSelection(isStart: Bool, to point: CGPoint) -> Bool {
		guard let page, let place = page.place(at: point) else { return false }
		guard let old = page.selection else { page.extendSelection(to: place); return false }
		let other = isStart ? old.upperBound : old.lowerBound
		// Something stays selected.
		guard place != other else { return false }
		page.select(min(place, other)..<max(place, other))
		return isStart ? place > other : place < other
	}
	func scrollSelection(by points: CGFloat) { page?.scroll(by: points) }

	func selectionMenu(_ suggested: [UIMenuElement]) -> [UIMenuElement] {
		guard let page else { return [] }
		var actions: [UIMenuElement] = []
		if page.selection != nil { actions.append(UIAction(title: "Copy") { [weak self] _ in self?.copy(nil) }) }
		actions.append(UIAction(title: "Select All") { [weak self] _ in self?.selectAll(nil) })
		if let show = owner?.onShowLine, let edge = selectionEdges, let line = page.line(atHeight: edge.start.midY) {
			actions.append(UIAction(title: "Show in Text") { _ in show(line) })
		}
		return actions
	}

	override func copy(_ sender: Any?) { if let text = owner?.selectedText { UIPasteboard.general.string = text } }
	override func selectAll(_ sender: Any?) { page?.selectAll() }
	override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
		switch action {
		case #selector(copy(_:)): return page?.selection != nil
		case #selector(selectAll(_:)): return true
		default: return false
		}
	}

	// MARK: A keyboard

	override var keyCommands: [UIKeyCommand]? {
		let keys: [(String, UIKeyModifierFlags)] = [
			(UIKeyCommand.inputUpArrow, []), (UIKeyCommand.inputDownArrow, []), (UIKeyCommand.inputPageUp, []), (UIKeyCommand.inputPageDown, []),
			(UIKeyCommand.inputHome, []), (UIKeyCommand.inputEnd, []), (UIKeyCommand.inputUpArrow, .command), (UIKeyCommand.inputDownArrow, .command),
			(" ", []), (" ", .shift), (UIKeyCommand.inputEscape, []),
		]
		return keys.map {
			let command = UIKeyCommand(input: $0.0, modifierFlags: $0.1, action: #selector(key(_:)))
			command.wantsPriorityOverSystemBehavior = true
			return command
		}
	}
	@objc private func key(_ command: UIKeyCommand) {
		guard let page else { return }
		let view = bounds.height * 0.9
		switch command.input {
		case UIKeyCommand.inputUpArrow?: if command.modifierFlags.contains(.command) { page.scroll(toPart: 0) } else { page.scroll(by: -40) }
		case UIKeyCommand.inputDownArrow?: if command.modifierFlags.contains(.command) { page.scroll(toPart: 1) } else { page.scroll(by: 40) }
		case UIKeyCommand.inputPageUp?: page.scroll(by: -view)
		case UIKeyCommand.inputPageDown?: page.scroll(by: view)
		case UIKeyCommand.inputHome?: page.scroll(toPart: 0)
		case UIKeyCommand.inputEnd?: page.scroll(toPart: 1)
		case " "?: page.scroll(by: command.modifierFlags.contains(.shift) ? -view : view)
		default: page.select(nil)
		}
	}

	// MARK: For those who do not see it

	override var isAccessibilityElement: Bool { get { false } set {} }
	private var elements: [Any]?
	override var accessibilityElements: [Any]? {
		get {
			if elements == nil { elements = makeElements() }
			return elements
		}
		set { elements = newValue }
	}

	private func makeElements() -> [Any] {
		guard let page, let layout = page.layout else { return [] }
		return layout.visible(from: page.position, view: bounds.height).filter { $0.box.length > 0 }.map { box, y in
			let element = UIAccessibilityElement(accessibilityContainer: self)
			element.accessibilityFrameInContainerSpace = CGRect(x: box.left, y: y, width: min(box.width, box.room), height: box.height)
			element.accessibilityLabel = page.text(Place(item: box.item, offset: 0)..<Place(item: box.item, offset: box.length))
			element.accessibilityTraits = box.level > 0 ? .header : .staticText
			element.accessibilityCustomActions = page.links(box).map { link in
				UIAccessibilityCustomAction(name: "Open link \(link.title)") { [weak self] _ in
					self?.page?.open(link.address)
					return true
				}
			}
			return element
		}
	}
	// (Older SDKs do not say that it is called on the main thread.)
	override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool { onMain { turn(direction) } }
	private func turn(_ direction: UIAccessibilityScrollDirection) -> Bool {
		guard let page else { return false }
		switch direction {
		case .down, .next: page.scroll(by: bounds.height * 0.9)
		case .up, .previous: page.scroll(by: -bounds.height * 0.9)
		default: return false
		}
		UIAccessibility.post(notification: .pageScrolled, argument: nil)
		return true
	}
}

/// The page on paper.
private final class SheetRenderer: UIPrintPageRenderer {
	private let page: PageController
	private var sheets: (layout: PageLayout, starts: [PagePosition])?

	init(_ page: PageController) { self.page = page }

	private var room: CGRect { printableRect.insetBy(dx: 20, dy: 20) }
	override func prepare(forDrawingPages range: NSRange) { if sheets == nil { sheets = page.sheets(room.size) } }
	override var numberOfPages: Int {
		if sheets == nil { sheets = page.sheets(room.size) }
		return max(sheets?.starts.count ?? 1, 1)
	}
	override func drawPage(at index: Int, in rect: CGRect) {
		guard let sheets, let context = UIGraphicsGetCurrentContext() else { return }
		context.saveGState()
		context.translateBy(x: room.minX, y: room.minY)
		page.drawSheet(index, of: sheets, size: room.size, in: context)
		context.restoreGState()
	}
}
#endif
