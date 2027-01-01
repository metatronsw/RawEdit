import AppKit
import RawEditSession

/// The star that says that there are changes that are not saved. Its tooltip tells when.
final class ChangeMark: NSImageView {
	static let size: CGFloat = 12

	init() {
		super.init(frame: NSRect(x: 0, y: 0, width: ChangeMark.size, height: ChangeMark.size))
		image = NSImage(systemSymbolName: "staroflife.fill", accessibilityDescription: "Changes that are not saved")
		symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .regular)
		contentTintColor = .systemOrange
		isHidden = true
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError("not used") }

	func update(_ status: Session.StatusInfo) {
		isHidden = !status.isModified
		let tip = ChangeMark.times(status)
		if toolTip != tip { toolTip = tip }
	}

	private static let format: DateFormatter = {
		let format = DateFormatter()
		format.locale = Locale(identifier: "en_US_POSIX")
		format.dateFormat = "yyyy-MM-dd HH:mm:ss"
		return format
	}()

	static func times(_ status: Session.StatusInfo) -> String {
		var lines = ["Last saved: " + (status.lastSaved.map(format.string) ?? "never")]
		if let modified = status.lastModified { lines.append("Last modified: " + format.string(from: modified)) }
		return lines.joined(separator: "\n")
	}
}

/// The star in the title bar, before the name of the file. The system lays the title out by itself, so the star goes
/// after it; an empty accessory keeps a place free for it where the title fills the whole bar.
@MainActor
final class TitleMark: NSObject {
	let mark = ChangeMark()
	private let room = NSTitlebarAccessoryViewController()
	private weak var window: NSWindow?

	init(window: NSWindow) {
		self.window = window
		super.init()
		room.view = NSView(frame: NSRect(x: 0, y: 0, width: ChangeMark.size + 6, height: 22))
		room.layoutAttribute = .leading
		window.addTitlebarAccessoryViewController(room)
		guard let bar else { return }
		bar.addSubview(mark)
		for view in [title, icon] as [NSView?] {
			guard let view else { continue }
			view.postsFrameChangedNotifications = true
			NotificationCenter.default.addObserver(self, selector: #selector(place), name: NSView.frameDidChangeNotification, object: view)
		}
		NotificationCenter.default.addObserver(self, selector: #selector(place), name: NSWindow.didResizeNotification, object: window)
	}

	private var bar: NSView? { window?.standardWindowButton(.closeButton)?.superview }
	private var title: NSTextField? { bar?.subviews.lazy.compactMap { $0 as? NSTextField }.first }
	private var icon: NSButton? { window?.standardWindowButton(.documentIconButton) }

	func update(_ status: Session.StatusInfo) {
		mark.update(status)
		place()
	}

	@objc private func place() {
		guard let window, let bar, mark.superview === bar else { return }
		let first = (window.standardWindowButton(.zoomButton)?.frame.maxX ?? 60) + 8
		var x = first, middle = bar.bounds.midY
		if let title {
			var start = title.frame.minX
			if let icon, icon.superview === bar, !icon.isHidden, icon.alphaValue > 0 { start = min(start, icon.frame.minX) }
			x = max(first, start - ChangeMark.size - 4)
			middle = title.frame.midY
		}
		mark.setFrameOrigin(NSPoint(x: x, y: (middle - ChangeMark.size / 2).rounded()))
	}
}
