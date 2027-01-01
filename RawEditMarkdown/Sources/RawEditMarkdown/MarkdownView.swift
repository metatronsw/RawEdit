#if canImport(AppKit)
import AppKit
import RawEditPage

/// The formatted page of a Markdown text, drawn by itself: only what is in view is laid out, so its length hardly
/// matters. Nothing in the text can run, and nothing is loaded from the network.
public final class MarkdownView: NSView, MarkdownPage, NSMenuItemValidation {
	public static let limit = 64 << 20

	public var source: MarkdownSource {
		get { page.source }
		set { page.source = newValue }
	}
	public var fonts: MarkdownFonts {
		get { page.fonts }
		set { page.fonts = newValue }
	}
	/// Asked for the colours each time the page is drawn, with the view's appearance in effect.
	public var palette: (_ isDark: Bool) -> PagePalette = { $0 ? .dark : .light } { didSet { needsDisplay = true } }
	/// The user wants to see where something is in the text: its line, from 1. Without this there is no menu item for it.
	public var onShowLine: ((_ line: Int) -> Void)?

	let page: PageController
	let surface = PageSurface()
	private let scroller = NSScroller(frame: NSRect(x: 0, y: 0, width: 16, height: 200))
	private var scrollerWidth: CGFloat { NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) }

	public init(source: MarkdownSource = MarkdownSource()) {
		page = PageController(source: source)
		super.init(frame: .zero)
		scroller.scrollerStyle = .legacy
		scroller.target = self
		scroller.action = #selector(scrolled(_:))
		surface.owner = self
		addSubview(surface)
		addSubview(scroller)
		page.onChange = { [weak self] in self?.pageChanged() }
		page.isSeen = { [weak self] in self?.window?.occlusionState.contains(.visible) ?? false }
		page.onMatches = { [weak self] in
			self?.findBar?.update()
			self?.onFound?()
		}
		page.openOutside = { NSWorkspace.shared.open($0) }
	}

	@available(*, unavailable)
	public required init?(coder: NSCoder) { fatalError("not used") }

	public override var isFlipped: Bool { true }

	public override func layout() {
		super.layout()
		placeParts()
	}
	/// Not only when the window gets to it: whoever changes the size may go on to scroll the page.
	public override func setFrameSize(_ size: NSSize) {
		super.setFrameSize(size)
		placeParts()
	}

	private func placeParts() {
		let width = min(scrollerWidth, bounds.width)
		let top = findBar == nil ? 0 : min(FindBar.height, bounds.height)
		findBar?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: top)
		surface.frame = NSRect(x: 0, y: top, width: bounds.width - width, height: bounds.height - top)
		scroller.frame = NSRect(x: bounds.width - width, y: top, width: width, height: bounds.height - top)
		page.resize(surface.bounds.size)
	}

	private func pageChanged() {
		surface.needsDisplay = true
		surface.accessibilityChanged()
		let scroll = page.scrollPart
		scroller.isEnabled = scroll != nil
		scroller.knobProportion = CGFloat(max(scroll?.proportion ?? 1, 0.05))
		scroller.doubleValue = scroll?.part ?? 0
	}

	@objc private func scrolled(_ sender: NSScroller) {
		let view = surface.bounds.height
		switch sender.hitPart {
		case .knob, .knobSlot: page.scroll(toPart: sender.doubleValue)
		case .decrementPage: page.scroll(by: -view * 0.9)
		case .incrementPage: page.scroll(by: view * 0.9)
		default: break
		}
	}

	public override var acceptsFirstResponder: Bool { true }
	public override func becomeFirstResponder() -> Bool { window?.makeFirstResponder(surface) ?? false }

	// MARK: The page

	public func show(utf8 text: [UInt8]) { page.show(text) }
	public var headings: [MarkdownHeading] { page.headings }
	public var onHeadingsChanged: (() -> Void)? {
		get { page.onHeadingsChanged }
		set { page.onHeadingsChanged = newValue }
	}
	public var hasFailed: Bool { false }
	public var onFailureChanged: (() -> Void)?
	public var zoom: CGFloat {
		get { page.zoom }
		set { page.zoom = newValue }
	}
	public func follow(line: Double, atEnd: Bool) { page.follow(line: line, atEnd: atEnd) }
	public func scroll(toHeading index: Int) { page.scroll(toHeading: index) }

	// MARK: Searching

	/// Marks a text wherever it is on the page, whatever its case, and goes to the first one from here on; nil ends it.
	public func find(_ text: String?) { page.find(text) }
	public func findNext(backward: Bool = false) { page.findNext(backward: backward) }
	/// How many there are, and which one it is at (from 1).
	public var found: (count: Int, current: Int?) { (page.matches.count, page.current.map { $0 + 1 }) }
	public var onFound: (() -> Void)?

	private var findBar: FindBar?

	/// Opens a line above the page to type in what to look for.
	public func showFind() {
		let bar = findBar ?? FindBar(self)
		if findBar == nil {
			findBar = bar
			addSubview(bar)
			placeParts()
		}
		if let text = selectedText, !text.contains("\n") { bar.field.stringValue = text; find(text) }
		window?.makeFirstResponder(bar.field)
	}
	public func hideFind() {
		guard let bar = findBar else { return }
		let hadKeyboard = (window?.firstResponder as? NSView)?.isDescendant(of: bar) ?? false
		bar.removeFromSuperview()
		findBar = nil
		placeParts()
		find(nil)
		if hadKeyboard { window?.makeFirstResponder(surface) }
	}

	// MARK: Menus

	public var selectedText: String? { page.selection.map(page.text) }

	@objc public func copy(_ sender: Any?) {
		guard let text = selectedText else { return NSSound.beep() }
		NSPasteboard.general.clearContents()
		NSPasteboard.general.setString(text, forType: .string)
	}
	public override func selectAll(_ sender: Any?) { page.selectAll() }

	public func validateMenuItem(_ item: NSMenuItem) -> Bool {
		item.action == #selector(copy(_:) as (Any?) -> Void) ? page.selection != nil : true
	}

	/// What prints the whole page; run it, or show its panel as a sheet.
	public func printPage(_ info: NSPrintInfo = .shared) -> NSPrintOperation {
		let info = info.copy() as! NSPrintInfo
		info.horizontalPagination = .clip
		info.verticalPagination = .clip
		info.isHorizontallyCentered = false
		info.isVerticallyCentered = false
		let room = CGSize(
			width: info.paperSize.width - info.leftMargin - info.rightMargin,
			height: info.paperSize.height - info.topMargin - info.bottomMargin)
		return NSPrintOperation(view: SheetView(page, room), printInfo: info)
	}
}

/// The page itself: draws, and takes the mouse and the keys.
final class PageSurface: NSView {
	weak var owner: MarkdownView?
	private var page: PageController? { owner?.page }
	private var pressed: (address: [UInt8], at: NSPoint)?
	private var dragging: Timer?
	private var elements: [PageElement] = []

	override var isFlipped: Bool { true }
	override var isOpaque: Bool { true }
	override var acceptsFirstResponder: Bool { true }
	override func becomeFirstResponder() -> Bool { needsDisplay = true; return true }
	override func resignFirstResponder() -> Bool { needsDisplay = true; return true }

	private var isActive: Bool { window.map { $0.isKeyWindow && $0.firstResponder === self } ?? false }

	override func draw(_ dirtyRect: NSRect) {
		guard let context = NSGraphicsContext.current?.cgContext, let owner else { return }
		let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
		owner.page.draw(in: context, scale: window?.backingScaleFactor ?? 2, palette: owner.palette(isDark), isActive: isActive)
	}

	override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

	override func viewWillMove(toWindow new: NSWindow?) {
		super.viewWillMove(toWindow: new)
		let center = NotificationCenter.default
		for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
			if let window { center.removeObserver(self, name: name, object: window) }
			if let new { center.addObserver(self, selector: #selector(keyWindowChanged), name: name, object: new) }
		}
	}
	@objc private func keyWindowChanged() { needsDisplay = true }

	// MARK: Mouse

	private func point(_ event: NSEvent) -> NSPoint { convert(event.locationInWindow, from: nil) }

	override func scrollWheel(with event: NSEvent) {
		let unit: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 40
		let x = event.scrollingDeltaX * unit, y = event.scrollingDeltaY * unit
		// Along the one it is more in: a table does not shake while the page moves.
		if abs(x) > abs(y) { _ = page?.scrollAside(at: point(event), by: -x) } else if y != 0 { page?.scroll(by: -y) }
		follow(point(event))
	}

	override func mouseDown(with event: NSEvent) {
		window?.makeFirstResponder(self)
		guard let page else { return }
		let at = point(event)
		pressed = nil
		guard let place = page.place(at: at) else { return }
		if event.modifierFlags.contains(.shift) { return page.extendSelection(to: place) }
		if event.clickCount == 1, let link = page.link(at: at) { pressed = (link.address, at) }
		page.beginSelection(at: place, by: event.clickCount == 1 ? .character : event.clickCount == 2 ? .word : .item)
	}

	override func mouseDragged(with event: NSEvent) {
		guard let page else { return }
		let at = point(event)
		if let pressed, hypot(at.x - pressed.at.x, at.y - pressed.at.y) < 4 { return }
		pressed = nil
		if let place = page.place(at: at) { page.extendSelection(to: place) }
		if at.y >= 0, at.y <= bounds.height { dragging?.invalidate(); dragging = nil; return }
		// Past the edge the page moves on while the button is held.
		guard dragging == nil else { return }
		let timer = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in onMain { self?.dragOn() } }
		RunLoop.main.add(timer, forMode: .common)
		dragging = timer
	}

	private func dragOn() {
		guard let page, let window, NSEvent.pressedMouseButtons & 1 != 0 else { dragging?.invalidate(); dragging = nil; return }
		let at = convert(window.mouseLocationOutsideOfEventStream, from: nil)
		let past = at.y < 0 ? at.y : max(at.y - bounds.height, 0)
		guard past != 0 else { return }
		page.scroll(by: past)
		if let place = page.place(at: NSPoint(x: at.x, y: min(max(at.y, 0), bounds.height))) { page.extendSelection(to: place) }
	}

	override func mouseUp(with event: NSEvent) {
		dragging?.invalidate()
		dragging = nil
		if let pressed { page?.open(pressed.address) }
		pressed = nil
	}

	override func updateTrackingAreas() {
		super.updateTrackingAreas()
		for area in trackingAreas { removeTrackingArea(area) }
		addTrackingArea(NSTrackingArea(
			rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect, .cursorUpdate], owner: self))
	}
	override func mouseMoved(with event: NSEvent) { follow(point(event)) }
	override func cursorUpdate(with event: NSEvent) { follow(point(event)) }
	override func mouseExited(with event: NSEvent) { page?.hovered = nil }

	private func follow(_ at: NSPoint) {
		guard let page, bounds.contains(at) else { return }
		let link = page.link(at: at)
		page.hovered = link.map { ($0.item, $0.range) }
		toolTip = link.flatMap { PageLayout.item(ofNote: $0.address) == nil ? String(decoding: $0.address, as: UTF8.self) : nil }
		(link != nil ? NSCursor.pointingHand : page.isText(at: at) ? .iBeam : .arrow).set()
	}

	override func menu(for event: NSEvent) -> NSMenu? {
		guard let owner, let page else { return nil }
		window?.makeFirstResponder(self)
		let at = point(event), menu = NSMenu()
		if let link = page.link(at: at), PageLayout.item(ofNote: link.address) == nil {
			let item = NSMenuItem(title: "Copy Link", action: #selector(copyLink(_:)), keyEquivalent: "")
			item.target = self
			item.representedObject = String(decoding: link.address, as: UTF8.self)
			menu.addItem(item)
		}
		if page.selection == nil, let place = page.place(at: at), page.isText(at: at) { page.beginSelection(at: place, by: .word) }
		let copy = NSMenuItem(title: "Copy", action: #selector(MarkdownView.copy(_:) as (MarkdownView) -> (Any?) -> Void), keyEquivalent: "")
		copy.target = owner
		menu.addItem(copy)
		if owner.onShowLine != nil, let line = page.line(atHeight: at.y) {
			menu.addItem(.separator())
			let item = NSMenuItem(title: "Show in Text", action: #selector(showLine(_:)), keyEquivalent: "")
			item.target = self
			item.tag = line
			menu.addItem(item)
		}
		return menu
	}
	@objc private func copyLink(_ item: NSMenuItem) {
		guard let text = item.representedObject as? String else { return }
		NSPasteboard.general.clearContents()
		NSPasteboard.general.setString(text, forType: .string)
	}
	@objc private func showLine(_ item: NSMenuItem) { owner?.onShowLine?(item.tag) }

	// MARK: Keys

	override func keyDown(with event: NSEvent) {
		guard let page else { return super.keyDown(with: event) }
		let view = bounds.height, command = event.modifierFlags.contains(.command)
		switch event.specialKey {
		case .upArrow? where command, .home?: page.scroll(toPart: 0)
		case .downArrow? where command, .end?: page.scroll(toPart: 1)
		case .upArrow?: page.scroll(by: -40)
		case .downArrow?: page.scroll(by: 40)
		case .pageUp?: page.scroll(by: -view * 0.9)
		case .pageDown?: page.scroll(by: view * 0.9)
		default:
			if event.charactersIgnoringModifiers == " ", !command {
				page.scroll(by: event.modifierFlags.contains(.shift) ? -view * 0.9 : view * 0.9)
			} else if event.keyCode == 53, page.selection != nil {
				page.select(nil)
			} else {
				super.keyDown(with: event)
			}
		}
	}

	// MARK: For those who do not see it

	override func isAccessibilityElement() -> Bool { false }
	override func accessibilityRole() -> NSAccessibility.Role? { .group }
	override func accessibilityLabel() -> String? { "Formatted page" }

	func accessibilityChanged() { elements = [] }

	/// The items in view, each with its text; what is further is reached by scrolling, as VoiceOver does by itself.
	override func accessibilityChildren() -> [Any]? {
		guard let page, let layout = page.layout else { return [] }
		if elements.isEmpty {
			elements = layout.visible(from: page.position, view: bounds.height).filter { $0.box.length > 0 }.map { box, y in
				let element = PageElement()
				element.setAccessibilityParent(self)
				element.surface = self
				element.item = box.item
				element.setAccessibilityFrameInParentSpace(
					NSRect(x: box.left, y: bounds.height - y - box.height, width: min(box.width, box.room), height: box.height))
				let place = PageController.Place(item: box.item, offset: 0)
				let text = page.text(place..<PageController.Place(item: box.item, offset: box.length))
				if box.level > 0 {
					element.setAccessibilityRole(NSAccessibility.Role(rawValue: "AXHeading"))
					element.setAccessibilityLabel(text)
					element.setAccessibilityValue(box.level)
				} else {
					element.setAccessibilityRole(.staticText)
					element.setAccessibilityValue(text)
				}
				element.setAccessibilityCustomActions(page.links(box).map { link in
					NSAccessibilityCustomAction(name: "Open link \(link.title)") { [weak self] in
						self?.page?.open(link.address)
						return true
					}
				})
				return element
			}
		}
		return elements
	}

	override func accessibilityPerformIncrement() -> Bool { page?.scroll(by: bounds.height * 0.9); return true }
	override func accessibilityPerformDecrement() -> Bool { page?.scroll(by: -bounds.height * 0.9); return true }

	/// VoiceOver went to an item that is only partly in view.
	fileprivate func focus(_ item: Int) {
		guard let page, let layout = page.layout,
			let one = layout.visible(from: page.position, view: bounds.height).first(where: { $0.box.item == item })
		else { return }
		if one.y < 0 || one.y + one.box.height > bounds.height - 40 { page.scroll(toItem: item) }
	}
}

private final class PageElement: NSAccessibilityElement {
	weak var surface: PageSurface?
	var item = 0
	override func setAccessibilityFocused(_ isFocused: Bool) { if isFocused { let surface = surface, item = item; onMain { surface?.focus(item) } } }
}

/// The page on paper.
private final class SheetView: NSView {
	private let page: PageController
	private let sheet: CGSize
	private let sheets: (layout: PageLayout, starts: [PagePosition])?

	init(_ page: PageController, _ sheet: CGSize) {
		self.page = page
		self.sheet = sheet
		sheets = page.sheets(sheet)
		super.init(frame: NSRect(x: 0, y: 0, width: sheet.width, height: sheet.height * CGFloat(max(sheets?.starts.count ?? 1, 1))))
	}
	required init?(coder: NSCoder) { fatalError("not used") }

	override var isFlipped: Bool { true }
	override func knowsPageRange(_ range: NSRangePointer) -> Bool {
		range.pointee = NSRange(location: 1, length: max(sheets?.starts.count ?? 1, 1))
		return true
	}
	override func rectForPage(_ number: Int) -> NSRect {
		NSRect(x: 0, y: CGFloat(number - 1) * sheet.height, width: sheet.width, height: sheet.height)
	}
	override func draw(_ dirtyRect: NSRect) {
		guard let sheets, let context = NSGraphicsContext.current?.cgContext else { return }
		for number in sheets.starts.indices {
			let rect = rectForPage(number + 1)
			guard rect.insetBy(dx: 0, dy: 1).intersects(dirtyRect) else { continue }
			context.saveGState()
			context.translateBy(x: 0, y: rect.minY)
			page.drawSheet(number, of: sheets, size: sheet, in: context)
			context.restoreGState()
		}
	}
}
#endif
