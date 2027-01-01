#if canImport(UIKit)
import RawEditCore
import RawEditEditor
import RawEditSession
#if compiler(>=6.0)
@preconcurrency import UIKit
#else
import UIKit
#endif

/// An editor for iPad and iPhone: an `EditorController` with UIKit around it. Fingers scroll, tap and select, the
/// screen's keyboard and a real one type, a mouse works as on a Mac. Bars, menus, questions to the user and settings are
/// up to the program around it (see `EditorPanelDelegate`); so is making the panel smaller when the keyboard comes
/// (`keyboardLayoutGuide`): it then keeps the cursor in view.
///
/// Call `stop()` when it is no longer needed.
public final class EditorPanel: UIView, EditorSurface, EditorControllerDelegate, UIScrollViewDelegate, UIGestureRecognizerDelegate {
	/// What the panel does that has nothing to do with UIKit.
	public let controller: EditorController
	/// Draws the grid, and has the keyboard.
	public let gridView = GridTouchView()
	public weak var delegate: EditorPanelDelegate?
	/// Is told of drawing, edits and scrolling besides the delegate (and before it), but is asked nothing.
	public weak var companion: EditorPanelDelegate?

	public var session: Session { controller.session }
	private var editor: Editor { session.editor }

	/// Only gives the movement. How high the document is in points nobody knows (that would take laying out all of it), so
	/// the content is just far more than a finger can cross at once, and is put back to its middle when an end comes near.
	private let scroller = UIScrollView()
	/// How far the content goes on, up and down from its middle.
	private static let reach: CGFloat = 50_000
	private var lastOffset: CGFloat = 0
	private var isSettling = false
	private let knob = ScrollKnob()
	private var sideways: UIPanGestureRecognizer!
	private var restColumns: CGFloat = 0
	private var drift: CADisplayLink?
	private var driftSpeed: CGFloat = 0
	private var pinchedFrom: CGFloat = 0

	/// Shows `session`, which must not have been started yet.
	public init(session: Session, fontSize: CGFloat = 14) {
		controller = EditorController(session: session)
		self.fontSize = fontSize
		super.init(frame: .zero)
		clipsToBounds = true
		scroller.delegate = self
		scroller.alwaysBounceVertical = true
		scroller.showsVerticalScrollIndicator = false
		scroller.showsHorizontalScrollIndicator = false
		scroller.contentInsetAdjustmentBehavior = .never
		// The mouse selects; its wheel scrolls all the same.
		scroller.panGestureRecognizer.allowedTouchTypes = [UITouch.TouchType.direct, .pencil].map { $0.rawValue as NSNumber }
		addSubview(scroller)
		scroller.addSubview(gridView)
		addSubview(knob)
		knob.onMove = { [weak self] in self?.controller.scroll(to: $0) }
		sideways = UIPanGestureRecognizer(target: self, action: #selector(movedSideways(_:)))
		sideways.allowedTouchTypes = scroller.panGestureRecognizer.allowedTouchTypes
		sideways.allowedScrollTypesMask = .continuous
		sideways.delegate = self
		gridView.addGestureRecognizer(sideways)
		scroller.panGestureRecognizer.require(toFail: sideways)
		gridView.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:))))
		gridView.owner = self
		loadFont()
		controller.delegate = self
		let center = NotificationCenter.default
		center.addObserver(self, selector: #selector(goesToRest), name: UIApplication.didEnterBackgroundNotification, object: nil)
		center.addObserver(self, selector: #selector(comesBack), name: UIApplication.willEnterForegroundNotification, object: nil)
		controller.start(on: self)
	}

	@available(*, unavailable)
	public required init?(coder: NSCoder) { fatalError("not used") }

	/// Ends the timers and lets go of the session. The panel shows nothing new after this.
	public func stop() {
		stopDrifting()
		controller.stop()
	}

	@objc private func goesToRest() { controller.rest() }
	@objc private func comesBack() { controller.goOn() }

	/// See `EditorController.exchangesRawBytes`.
	public var exchangesRawBytes: Bool {
		get { controller.exchangesRawBytes }
		set { controller.exchangesRawBytes = newValue }
	}
	public typealias PastedLineEnds = EditorController.PastedLineEnds
	public var pastedLineEnds: PastedLineEnds {
		get { controller.pastedLineEnds }
		set { controller.pastedLineEnds = newValue }
	}

	// MARK: Look

	public var fontSize: CGFloat { didSet { if fontSize != oldValue { loadFont() } } }
	/// The name of a fixed-width font or family; nil for the system's own.
	public var fontName: String? { didSet { if fontName != oldValue { loadFont() } } }
	/// Whether two fingers change the size of the font, and within what.
	public var pinchedFontSizes: ClosedRange<CGFloat>? = 8...40

	private func loadFont() {
		let font = fontName.flatMap { UIFont(name: $0, size: fontSize) } ?? .monospacedSystemFont(ofSize: fontSize, weight: .regular)
		gridView.painter.font = font
		refresh()
	}

	/// The size of the cells, where the font's own is not wanted.
	public var cellShape: CellShape {
		get { gridView.painter.cellShape }
		set {
			gridView.painter.cellShape = newValue
			refresh()
		}
	}
	/// Room around the grid. A touch there counts for the nearest cell.
	public var margins: GridMargins {
		get { gridView.margins }
		set {
			gridView.margins = newValue
			refresh()
		}
	}
	/// Asked for the colours each time something is drawn.
	public var palette: (_ isDark: Bool) -> EditorPalette {
		get { gridView.palette }
		set { gridView.palette = newValue }
	}
	/// Off for a view that has a scroll bar of its own, or none.
	public var showsScroller = true { didSet { knob.isHidden = !showsScroller } }

	// MARK: Showing the document

	/// The editor has the keyboard.
	public var isActive: Bool { gridView.isFirstResponder }
	/// 1-based number of the line at the top of the view; nil while the line index of a big file has not got there.
	public var topLine: Int? { controller.topLine }
	/// The same with the part of a wrapped line that has gone past the top (12.5).
	public var topLinePosition: Double? { controller.topLinePosition }
	/// The end of the text is in view.
	public var isAtEnd: Bool { controller.isAtEnd }
	/// Brings everything on screen in line with the session. Call it after using the session or its editor directly.
	public func refresh() { controller.refresh() }
	/// Carries out a command and shows the result. `pasteClipboard` pastes what the system's pasteboard has.
	public func perform(_ command: Command) { controller.perform(command) }

	public var gridSize: (columns: Int, rows: Int) { (gridView.box.columns, gridView.box.rows) }
	public var rowRoom: Double { gridView.box.rowRoom }
	public var isCursorVisible: Bool {
		get { gridView.isCursorVisible }
		set { gridView.isCursorVisible = newValue }
	}
	public func show(_ frame: Frame, cursor: CursorShape, isActive: Bool) { gridView.show(frame, cursor: cursor, isActive: isActive) }
	public func composingEnded() { gridView.composingEnded() }

	public override func layoutSubviews() {
		super.layoutSubviews()
		guard gridView.bounds.size != bounds.size else { return }
		// The keyboard takes half of the screen: the cursor must not be behind it.
		let showsCursor = gridView.cursorIsShown && gridView.isFirstResponder
		isSettling = true
		scroller.frame = bounds
		gridView.bounds.size = bounds.size
		isSettling = false
		refresh()
		if showsCursor, !gridView.cursorIsShown {
			try? editor.reveal()
			refresh()
		}
	}

	public func show(scroll: EditorController.Scroll?) {
		if showsScroller { knob.show(scroll, in: bounds) }
		settle(isAtStart: scroll == nil || editor.topPosition <= 0, isAtEnd: scroll.map { $0.position >= 1 } ?? true)
	}

	// MARK: Scrolling

	private var most: CGFloat { max(scroller.contentSize.height - scroller.bounds.height, 0) }

	/// Brings the scroll view in line with the editor, so that it ends where the text does.
	private func settle(isAtStart: Bool, isAtEnd: Bool) {
		isSettling = true
		defer { isSettling = false }
		let height = bounds.height + (isAtStart && isAtEnd ? 0 : EditorPanel.reach * 2)
		if scroller.contentSize != CGSize(width: bounds.width, height: height) {
			scroller.contentSize = CGSize(width: bounds.width, height: height)
		}
		let shown = scroller.contentOffset.y
		var wanted = shown
		if isAtStart {
			// Pulled past the end, it is on its way back by itself.
			if shown > 0, !(isAtEnd && shown > most) { wanted = 0 }
		} else if isAtEnd {
			if shown < most { wanted = most }
		} else if shown < EditorPanel.reach / 2 || shown > EditorPanel.reach * 1.5 {
			wanted = EditorPanel.reach
		}
		if wanted != shown { scroller.contentOffset.y = wanted }
		place()
	}

	/// The grid stays where the view is, except for what the user has pulled past an end.
	private func place() {
		lastOffset = min(max(scroller.contentOffset.y, 0), most)
		gridView.center = CGPoint(x: bounds.midX, y: lastOffset + bounds.height / 2)
	}

	public func scrollViewDidScroll(_ scrollView: UIScrollView) {
		guard !isSettling else { return }
		let moved = min(max(scroller.contentOffset.y, 0), most) - lastOffset
		place()
		if moved != 0 { perform(.scrollBy(rows: Double(moved / gridView.painter.cellSize.height))) }
	}
	public func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
		stopDrifting()
		gridView.selecting.hideMenu()
	}
	public func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
		perform(.scrollTo(offset: 0))
		return false
	}

	/// The text can be wider than the view.
	private var movesSideways: Bool { editor.mode == .text && (editor.wrap == .none || editor.wrapColumn != nil) }

	public override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
		guard gesture === sideways else { return true }
		let speed = sideways.velocity(in: gridView)
		return movesSideways && abs(speed.x) > abs(speed.y)
	}

	@objc private func movedSideways(_ gesture: UIPanGestureRecognizer) {
		switch gesture.state {
		case .began:
			stopDrifting()
			restColumns = 0
			gridView.selecting.hideMenu()
		case .changed:
			moveSideways(by: -gesture.translation(in: gridView).x)
			gesture.setTranslation(.zero, in: gridView)
		case .ended:
			driftSpeed = -gesture.velocity(in: gridView).x
			let link = CADisplayLink(target: self, selector: #selector(drifted(_:)))
			link.add(to: .main, forMode: .common)
			drift = link
		default: break
		}
	}
	/// Sideways the grid moves by whole cells; what is less is kept for later.
	private func moveSideways(by points: CGFloat) {
		restColumns += points / gridView.painter.cellSize.width
		let whole = restColumns.rounded(.towardZero)
		guard whole != 0 else { return }
		restColumns -= whole
		perform(.scrollColumns(Int(whole)))
	}
	@objc private func drifted(_ link: CADisplayLink) {
		let time = max(link.targetTimestamp - link.timestamp, 1 / 120)
		driftSpeed *= pow(0.002, time)
		let before = editor.horizontalScroll
		moveSideways(by: driftSpeed * time)
		if abs(driftSpeed) < 40 || (before == 0 && driftSpeed < 0) { stopDrifting() }
	}
	private func stopDrifting() {
		drift?.invalidate()
		drift = nil
	}
	public override func willMove(toWindow new: UIWindow?) {
		super.willMove(toWindow: new)
		if new == nil { stopDrifting() }
	}

	@objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
		guard let sizes = pinchedFontSizes else { return }
		if gesture.state == .began { pinchedFrom = fontSize }
		guard gesture.state == .changed else { return }
		// Half points: each new size has to load its letters.
		fontSize = min(max((pinchedFrom * gesture.scale * 2).rounded() / 2, sizes.lowerBound), sizes.upperBound)
	}

	// MARK: What the controller tells

	public func editorController(_ controller: EditorController, didRefresh status: Session.StatusInfo, text: String) {
		gridView.isEditable = !session.isReadOnly
		companion?.editorPanel(self, didRefresh: status, text: text)
		delegate?.editorPanel(self, didRefresh: status, text: text)
	}
	public func editorController(_ controller: EditorController, interactionChanged interaction: Session.Interaction) {
		delegate?.editorPanel(self, interactionChanged: interaction)
	}
	public func editorControllerDidEdit(_ controller: EditorController) {
		companion?.editorPanelDidEdit(self)
		delegate?.editorPanelDidEdit(self)
	}
	public func editorControllerDidScroll(_ controller: EditorController) {
		companion?.editorPanelDidScroll(self)
		delegate?.editorPanelDidScroll(self)
	}
	public func editorController(_ controller: EditorController, showProgress text: String) {
		delegate?.editorPanel(self, showProgress: text)
	}
	public func editorController(_ controller: EditorController, handles command: Command) -> Bool {
		delegate?.editorPanel(self, handles: command) ?? false
	}

	// MARK: Pasteboard

	public func copy(text: String, raw: [UInt8]?) {
		var item: [String: Any] = ["public.utf8-plain-text": text]
		if let raw { item[EditorController.rawType] = Data(raw) }
		UIPasteboard.general.items = [item]
	}
	public func pasteboard() -> (text: String?, raw: [UInt8]?) {
		let pasteboard = UIPasteboard.general
		return (pasteboard.string, pasteboard.data(forPasteboardType: EditorController.rawType).map { [UInt8]($0) })
	}
	/// Pastes what is on the system's pasteboard. (Unless the user has just chosen Paste in a menu of the system's,
	/// iOS asks whether it may.)
	public func pasteFromPasteboard() { controller.pasteFromPasteboard() }

	/// The keyboard goes to the grid.
	public override var canBecomeFirstResponder: Bool { false }
	@discardableResult
	public override func becomeFirstResponder() -> Bool { gridView.becomeFirstResponder() }
	@discardableResult
	public override func resignFirstResponder() -> Bool { gridView.resignFirstResponder() }
}

/// Where the view is in the document. Shows while something moves, and can be taken hold of then: the only way through
/// a file of millions of lines by hand.
private final class ScrollKnob: UIView {
	var onMove: ((_ position: Double) -> Void)?
	private let bar = UIView()
	private var shown: EditorController.Scroll?
	private var track = CGRect.zero
	private var heldAt: CGFloat?
	private var fade: Timer?

	init() {
		super.init(frame: .zero)
		bar.backgroundColor = .secondaryLabel
		addSubview(bar)
		alpha = 0
		isAccessibilityElement = false
		addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(moved(_:))))
	}
	required init?(coder: NSCoder) { fatalError("not used") }

	func show(_ scroll: EditorController.Scroll?, in bounds: CGRect) {
		let hasMoved = scroll?.position != shown?.position && shown != nil && bounds.size == track.size
		shown = scroll
		track = bounds
		guard let scroll else { return alpha = 0 }
		place(scroll.position)
		if hasMoved { appear() }
	}

	private var height: CGFloat { max(track.height * CGFloat(shown?.proportion ?? 1), 44) }
	private func place(_ position: Double) {
		guard track.height > height else { return }
		frame = CGRect(x: track.maxX - 26, y: (track.height - height) * CGFloat(position), width: 26, height: height)
		let width: CGFloat = heldAt == nil ? 4 : 9
		bar.frame = CGRect(x: 26 - width - 3, y: 3, width: width, height: height - 6)
		bar.layer.cornerRadius = width / 2
	}

	private func appear() {
		alpha = 1
		fade?.invalidate()
		guard heldAt == nil else { return }
		fade = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: false) { [weak self] _ in
			onMainThread { UIView.animate(withDuration: 0.3, delay: 0, options: .allowUserInteraction) { self?.alpha = 0 } }
		}
	}

	@objc private func moved(_ gesture: UIPanGestureRecognizer) {
		guard let superview, track.height > height else { return }
		let y = gesture.location(in: superview).y
		switch gesture.state {
		case .began:
			heldAt = y - gesture.translation(in: superview).y - frame.minY
			UISelectionFeedbackGenerator().selectionChanged()
			fallthrough
		case .changed:
			let position = min(max(Double((y - (heldAt ?? 0)) / (track.height - height)), 0), 1)
			onMove?(position)
			// Where the finger holds it, whatever the editor makes of that.
			shown?.position = position
			appear()
			place(position)
		default:
			heldAt = nil
			if let shown { place(shown.position) }
			appear()
		}
	}
}

extension EditorPalette {
	/// RawEdit's own look: the system's text colours, and for the syntax hues that read well on either background.
	public static func system(isDark: Bool) -> EditorPalette {
		let traits = UITraitCollection(userInterfaceStyle: isDark ? .dark : .light)
		func colour(_ colour: UIColor) -> CGColor { colour.resolvedColor(with: traits).cgColor }
		var palette = EditorPalette(paper: colour(.systemBackground), ink: colour(.label))
		palette.faint = colour(.tertiaryLabel)
		palette.control = colour(.systemRed)
		palette.selectionPaper = colour(.systemBlue.withAlphaComponent(0.25))
		palette.inactiveSelectionPaper = colour(.systemGray.withAlphaComponent(0.25))
		palette.matchPaper = colour(.systemYellow)
		palette.matchInk = CGColor(gray: 0, alpha: 1)
		palette.cursor = colour(.systemBlue)
		palette.setTints(isDark: isDark)
		palette[.comment] = colour(.secondaryLabel)
		return palette
	}
}
#endif
