#if canImport(UIKit)
import UIKit

/// The view whose text is selected by touch.
@MainActor
public protocol TouchSelectionHost: UIView {
	/// Where the selection begins and ends: a line as high as the letters there, in the view. Nil: nothing is selected.
	var selectionEdges: (start: CGRect, end: CGRect)? { get }
	func selectWord(at point: CGPoint)
	/// Begins to select at a point, with a mouse.
	func beginSelection(at point: CGPoint)
	/// Moves one end of the selection, or the end that `beginSelection` left open, to a point. True: the two
	/// have changed places, `isStart` is the other one from now on.
	func moveSelection(isStart: Bool, to point: CGPoint) -> Bool
	/// While the finger is held at the edge.
	func scrollSelection(by points: CGFloat)
	/// What the menu offers. `suggested`: what the system puts there by itself, for the first responder.
	func selectionMenu(_ suggested: [UIMenuElement]) -> [UIMenuElement]
}

/// Selecting with fingers: a long press or a double tap takes a word, two handles move its ends, and a menu offers what
/// can be done with it. A mouse selects by dragging. Both the editor and the Markdown page use this, as their text
/// is not in a form that the system's own text views could take.
@MainActor
public final class TouchSelection: NSObject, UIGestureRecognizerDelegate {
	private weak var host: (any TouchSelectionHost)?
	private let start = Handle(isStart: true), end = Handle(isStart: false)
	private lazy var menu = UIEditMenuInteraction(delegate: self)
	private var held: (isStart: Bool, at: CGPoint)?
	/// Between the finger and the place it moves.
	private var grip = CGPoint.zero
	private var timer: Timer?
	/// Long presses and handles are off, such as while a hidden view is in front.
	public var isEnabled = true { didSet { update() } }

	public init(_ host: any TouchSelectionHost) {
		self.host = host
		super.init()
		for handle in [start, end] {
			handle.isHidden = true
			host.addSubview(handle)
			let pan = UIPanGestureRecognizer(target: self, action: #selector(dragged(_:)))
			pan.delegate = self
			handle.addGestureRecognizer(pan)
		}
		let press = UILongPressGestureRecognizer(target: self, action: #selector(pressed(_:)))
		press.delegate = self
		host.addGestureRecognizer(press)
		let twice = UITapGestureRecognizer(target: self, action: #selector(tappedTwice(_:)))
		twice.numberOfTapsRequired = 2
		twice.delegate = self
		host.addGestureRecognizer(twice)
		let mouse = UIPanGestureRecognizer(target: self, action: #selector(mouseDragged(_:)))
		mouse.allowedTouchTypes = [UITouch.TouchType.indirectPointer.rawValue as NSNumber]
		mouse.allowedScrollTypesMask = []
		mouse.delegate = self
		host.addGestureRecognizer(mouse)
		host.addInteraction(menu)
	}

	/// The selection or the view has changed: puts the handles where they belong.
	public func update() {
		guard let host else { return }
		guard isEnabled, let edges = host.selectionEdges else {
			start.isHidden = true
			end.isHidden = true
			return
		}
		for (handle, edge) in [(start, edges.start), (end, edges.end)] {
			// One that is out of view has nothing to hold.
			handle.isHidden = edge.maxY < 0 || edge.minY > host.bounds.height
			handle.show(edge, host.tintColor)
			host.bringSubviewToFront(handle)
		}
	}

	public func showMenu() {
		guard let host, isEnabled else { return }
		let edges = host.selectionEdges
		let at = edges.map { CGPoint(x: ($0.start.midX + min($0.end.midX, host.bounds.width)) / 2, y: max($0.start.minY, 0)) }
		showMenu(at: at ?? CGPoint(x: host.bounds.midX, y: host.bounds.midY))
	}
	public func showMenu(at point: CGPoint) {
		menu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point))
	}
	public func hideMenu() { menu.dismissMenu() }

	public func editMenuInteraction(
		_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration, suggestedActions: [UIMenuElement]
	) -> UIMenu? { host.map { UIMenu(children: $0.selectionMenu(suggestedActions)) } }

	// MARK: Gestures

	@objc private func pressed(_ gesture: UILongPressGestureRecognizer) {
		guard let host, isEnabled else { return }
		let point = gesture.location(in: host)
		switch gesture.state {
		case .began:
			hideMenu()
			host.selectWord(at: point)
			UISelectionFeedbackGenerator().selectionChanged()
			held = (false, point)
			grip = .zero
		case .changed: hold(at: point)
		default: finish()
		}
	}

	@objc private func tappedTwice(_ gesture: UITapGestureRecognizer) {
		guard let host, isEnabled else { return }
		host.selectWord(at: gesture.location(in: host))
		update()
		if host.selectionEdges != nil { showMenu() }
	}

	@objc private func dragged(_ gesture: UIPanGestureRecognizer) {
		guard let host, let handle = gesture.view as? Handle else { return }
		let point = gesture.location(in: host)
		switch gesture.state {
		case .began:
			hideMenu()
			guard let edges = host.selectionEdges else { return }
			let edge = handle === start ? edges.start : edges.end
			let from = gesture.translation(in: host)
			grip = CGPoint(x: edge.midX - (point.x - from.x), y: edge.midY - (point.y - from.y))
			held = (handle === start, point)
			hold(at: point)
		case .changed: hold(at: point)
		default: finish()
		}
	}

	@objc private func mouseDragged(_ gesture: UIPanGestureRecognizer) {
		guard let host, isEnabled else { return }
		let point = gesture.location(in: host)
		switch gesture.state {
		case .began:
			let from = gesture.translation(in: host)
			host.beginSelection(at: CGPoint(x: point.x - from.x, y: point.y - from.y))
			grip = .zero
			held = (false, point)
			hold(at: point)
		case .changed: hold(at: point)
		default:
			held = nil
			timer?.invalidate()
			timer = nil
		}
	}

	private func hold(at point: CGPoint) {
		guard let host, var held else { return }
		held.at = point
		let place = CGPoint(x: point.x + grip.x, y: min(max(point.y + grip.y, 0), host.bounds.height - 1))
		if host.moveSelection(isStart: held.isStart, to: place) { held.isStart.toggle() }
		self.held = held
		update()
		let isAtEdge = point.y < 24 || point.y > host.bounds.height - 24
		if !isAtEdge { timer?.invalidate(); timer = nil }
		guard isAtEdge, timer == nil else { return }
		let new = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in onMainThread { self?.moveOn() } }
		RunLoop.main.add(new, forMode: .common)
		timer = new
	}

	private func moveOn() {
		guard let host, let held else { timer?.invalidate(); timer = nil; return }
		let past = held.at.y < 24 ? held.at.y - 24 : max(held.at.y - host.bounds.height + 24, 0)
		host.scrollSelection(by: past / 2)
		hold(at: held.at)
	}

	private func finish() {
		held = nil
		timer?.invalidate()
		timer = nil
		update()
		if host?.selectionEdges != nil { showMenu() }
	}

	public func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool { isEnabled }
	public func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
		gesture.view is Handle || !(touch.view is Handle)
	}
}

/// A line at the end of the selection, with a knob to hold.
private final class Handle: UIView {
	private let isStart: Bool
	private let line = UIView(), knob = UIView()

	init(isStart: Bool) {
		self.isStart = isStart
		super.init(frame: .zero)
		knob.bounds.size = CGSize(width: 11, height: 11)
		knob.layer.cornerRadius = 5.5
		addSubview(line)
		addSubview(knob)
		isAccessibilityElement = false
	}
	required init?(coder: NSCoder) { fatalError("not used") }

	func show(_ edge: CGRect, _ colour: UIColor) {
		line.backgroundColor = colour
		knob.backgroundColor = colour
		// Fingers need more room than this shows.
		frame = CGRect(x: edge.midX - 20, y: edge.minY - (isStart ? 26 : 6), width: 40, height: edge.height + 32)
		let top = isStart ? 26.0 : 6
		line.frame = CGRect(x: 19, y: top, width: 2, height: edge.height)
		knob.center = CGPoint(x: 20, y: isStart ? top - 4 : top + edge.height + 4)
	}
}
#endif

// Older SDKs do not say that this is only called on the main thread. (See `GridView`.)
#if canImport(UIKit) && compiler(>=6.0)
extension TouchSelection: @preconcurrency UIEditMenuInteractionDelegate {}
#elseif canImport(UIKit)
extension TouchSelection: UIEditMenuInteractionDelegate {}
#endif
