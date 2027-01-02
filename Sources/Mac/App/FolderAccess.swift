import AppKit
import RawEditViews

/// The folders that the user has given to the app in the sandbox: everything in them can be opened and saved, in the next
/// runs too. The version without a sandbox has no such object, and nothing of this runs there.
///
/// Access is taken once for each folder, at launch, and held until the app quits. An open document reads its file all the
/// time, so taking it for single operations would be of no use here.
@MainActor
final class FolderAccess: NSObject {
	struct Folder: Equatable {
		/// Where it is now; if it cannot be reached, where it was.
		var url: URL
		fileprivate var bookmark: Data
		/// False: it was deleted, or its disk is not there. It is kept, as the disk may come back.
		fileprivate(set) var isOpen = false
	}

	private struct Kept: Codable {
		var path: String
		var bookmark: Data
	}

	nonisolated static let isSandboxed = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil

	private(set) var folders: [Folder] = []
	/// Called after every change of the list.
	var onChange: (() -> Void)?
	private let file: URL
	/// The tests run outside of the sandbox, with ordinary bookmarks.
	private let isScoped: Bool

	nonisolated static var usualFile: URL {
		FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("RawEdit/folders.json")
	}

	init(file: URL = FolderAccess.usualFile, isScoped: Bool = true) {
		self.file = file
		self.isScoped = isScoped
		super.init()
		if let data = try? Data(contentsOf: file), let kept = try? JSONDecoder().decode([Kept].self, from: data) {
			folders = kept.map { Folder(url: URL(fileURLWithPath: $0.path), bookmark: $0.bookmark) }
		}
		openAll()
		NSWorkspace.shared.notificationCenter.addObserver(
			self, selector: #selector(diskMounted(_:)), name: NSWorkspace.didMountNotification, object: nil)
	}

	@objc private func diskMounted(_ notification: Notification) { openAll() }

	/// Takes access to those that are not open yet.
	func openAll() {
		var isChanged = false
		for index in folders.indices where !folders[index].isOpen {
			let old = folders[index]
			open(&folders[index])
			if folders[index] != old { isChanged = true }
		}
		guard isChanged else { return }
		try? save()
		onChange?()
	}

	private func open(_ folder: inout Folder) {
		var isStale = false
		// No disk is mounted and nothing is asked because of a folder that may not be needed at all.
		var options: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
		if isScoped { options.insert(.withSecurityScope) }
		guard let url = try? URL(resolvingBookmarkData: folder.bookmark, options: options, relativeTo: nil, bookmarkDataIsStale: &isStale),
			!isScoped || url.startAccessingSecurityScopedResource()
		else { return }
		folder.url = url
		folder.isOpen = true
		// The folder was moved or renamed: the old bookmark may not find it much longer.
		if isStale, let new = try? bookmark(of: url) { folder.bookmark = new }
	}

	private func close(_ folder: Folder) {
		if folder.isOpen, isScoped { folder.url.stopAccessingSecurityScopedResource() }
	}

	private func bookmark(of url: URL) throws -> Data {
		try url.bookmarkData(options: isScoped ? .withSecurityScope : [], includingResourceValuesForKeys: nil, relativeTo: nil)
	}

	/// Adds folders that the user has just chosen or dropped. One that is inside of another needs no place of its own.
	func add(_ urls: [URL]) throws {
		var added: [Folder] = []
		for url in urls where !covers(url) {
			var new = Folder(url: url, bookmark: try bookmark(of: url))
			open(&new)
			added.append(new)
			for inner in folders where FolderAccess.path(inner.url, isIn: url) { close(inner) }
			folders.removeAll { FolderAccess.path($0.url, isIn: url) }
			folders.append(new)
		}
		guard !added.isEmpty else { return }
		folders.sort { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
		onChange?()
		try save()
	}

	func remove(_ urls: [URL]) throws {
		for folder in folders where urls.contains(folder.url) { close(folder) }
		folders.removeAll { urls.contains($0.url) }
		onChange?()
		try save()
	}

	/// Whether the file or folder is one of these or in one of them.
	func covers(_ url: URL) -> Bool { folders.contains { $0.isOpen && FolderAccess.path(url, isIn: $0.url) } }

	nonisolated private static func path(_ url: URL, isIn folder: URL) -> Bool {
		let inner = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
		return inner.starts(with: folder.resolvingSymlinksInPath().standardizedFileURL.pathComponents)
	}

	private func save() throws {
		try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
		try JSONEncoder().encode(folders.map { Kept(path: $0.url.path, bookmark: $0.bookmark) }).write(to: file, options: .atomic)
	}

	/// Whether it was the sandbox that refused this file. (A file that is not there, or whose permissions forbid it, gives
	/// other errors.)
	nonisolated static func isDenied(_ file: URL) -> Bool {
		let handle = Darwin.open(file.path, O_RDONLY | O_NONBLOCK)
		let error = errno
		if handle >= 0 { Darwin.close(handle) }
		return handle < 0 && error == EPERM
	}

	/// The panel for choosing folders, which is also what gives them to the app.
	static func choosePanel(at folder: URL? = nil) -> NSOpenPanel {
		let panel = NSOpenPanel()
		panel.canChooseFiles = false
		panel.canChooseDirectories = true
		panel.allowsMultipleSelection = true
		panel.prompt = "Allow"
		panel.message = "RawEdit may open and save everything in the folder you choose, from now on."
		panel.directoryURL = folder
		return panel
	}
}

/// Settings > Folders. Only in the version with a sandbox.
@MainActor
final class FolderSettings: NSObject, SettingsPage, NSTableViewDataSource, NSTableViewDelegate {
	let title = "Folders", symbol = "folder"
	let view = NSView()
	let table = NSTableView()
	let addButton = NSButton(title: "Add…", target: nil, action: nil)
	let removeButton = NSButton(title: "Remove", target: nil, action: nil)
	private let access: FolderAccess
	private var shown: [FolderAccess.Folder] = []

	init(access: FolderAccess) {
		self.access = access
		super.init()
		let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("folder"))
		column.resizingMask = .autoresizingMask
		table.addTableColumn(column)
		table.headerView = nil
		table.allowsMultipleSelection = true
		table.usesAlternatingRowBackgroundColors = true
		table.rowHeight = 22
		table.dataSource = self
		table.delegate = self
		table.registerForDraggedTypes([.fileURL])
		table.setAccessibilityLabel("Folders that RawEdit may use")
		let scroll = NSScrollView()
		scroll.documentView = table
		scroll.hasVerticalScroller = true
		scroll.borderType = .bezelBorder
		scroll.widthAnchor.constraint(equalToConstant: 600).isActive = true
		scroll.heightAnchor.constraint(equalToConstant: 220).isActive = true
		addButton.target = self
		addButton.action = #selector(choose(_:))
		removeButton.target = self
		removeButton.action = #selector(remove(_:))
		SettingsWindow.fill(view, with: SettingsWindow.column([
			SettingsWindow.note(
				"macOS lets RawEdit use only the files that you open yourself. Everything in these folders can be used as well: files "
					+ "behind links, and the pictures and styles of Markdown and HTML pages. Folders can also be dropped on the list.",
				width: 600),
			scroll, SettingsWindow.row([addButton, removeButton]),
		]))
		update()
	}

	func update() {
		guard shown != access.folders || table.numberOfRows != shown.count else { return updateButtons() }
		shown = access.folders
		table.reloadData()
		updateButtons()
	}

	@objc private func choose(_ sender: Any?) {
		guard let window = view.window else { return }
		let panel = FolderAccess.choosePanel()
		panel.beginSheetModal(for: window) { [weak self] response in
			onMainThread { [weak self] in if response == .OK { self?.add(panel.urls) } }
		}
	}

	func add(_ urls: [URL]) {
		do { try access.add(urls) } catch { show(error) }
	}

	@objc func remove(_ sender: Any?) {
		do { try access.remove(table.selectedRowIndexes.map { shown[$0].url }) } catch { show(error) }
	}

	private func show(_ error: Error) {
		let alert = NSAlert(error: error)
		if let window = view.window { alert.beginSheetModal(for: window) } else { alert.runModal() }
	}

	func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

	func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
		let folder = shown[row], path = (folder.url.path as NSString).abbreviatingWithTildeInPath
		let label = NSTextField(labelWithString: folder.isOpen ? path : path + " (not available now)")
		label.lineBreakMode = .byTruncatingMiddle
		label.textColor = folder.isOpen ? .labelColor : .secondaryLabelColor
		label.toolTip = folder.url.path
		return label
	}

	func tableViewSelectionDidChange(_ notification: Notification) { updateButtons() }

	private func updateButtons() { removeButton.isEnabled = !table.selectedRowIndexes.isEmpty }

	private func dropped(_ info: NSDraggingInfo) -> [URL] {
		let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
		return urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
	}

	func tableView(
		_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation
	) -> NSDragOperation {
		guard !dropped(info).isEmpty else { return [] }
		tableView.setDropRow(-1, dropOperation: .on)
		return .copy
	}

	func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
		let urls = dropped(info)
		add(urls)
		return !urls.isEmpty
	}
}

/// The line over a page whose pictures or styles the sandbox refused.
@MainActor
final class FolderBar: NSView {
	static let height: CGFloat = 32
	let allowButton = NSButton(title: "Allow Folder…", target: nil, action: nil)
	let closeButton = NSButton()

	init(target: AnyObject, allow: Selector, close: Selector) {
		super.init(frame: .zero)
		clipsToBounds = true
		let label = NSTextField(labelWithString: "Some files of this page cannot be shown: RawEdit may not use their folder.")
		label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
		label.textColor = .secondaryLabelColor
		label.lineBreakMode = .byTruncatingTail
		label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		allowButton.controlSize = .small
		allowButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
		allowButton.bezelStyle = .rounded
		allowButton.target = target
		allowButton.action = allow
		closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close")
		closeButton.isBordered = false
		closeButton.target = target
		closeButton.action = close
		let row = NSStackView(views: [label, allowButton, closeButton])
		row.translatesAutoresizingMaskIntoConstraints = false
		addSubview(row)
		NSLayoutConstraint.activate([
			row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
			row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
			row.centerYAnchor.constraint(equalTo: centerYAnchor),
		])
	}

	required init?(coder: NSCoder) { nil }
}
