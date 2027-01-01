import AppKit
import RawEditSession

/// The star in the status bar that says that there are changes that are not saved. Its tooltip tells when.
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
