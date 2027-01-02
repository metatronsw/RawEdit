import AppKit
import RawEditCore
import RawEditEditor
import RawEditHTML
import RawEditMarkdown
import RawEditSession
import RawEditViews
import UniformTypeIdentifiers

extension WrapMode {
	var menuTitle: String {
		switch self {
		case .word: return "At Words"
		case .character: return "At Any Character"
		case .none: return "Off"
		}
	}
}

/// The application: the menu bar, the open windows, opening files and quitting.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private(set) var controllers: [DocumentWindowController] = []
    var options = LaunchOptions()
    var launchProblem: String?
	/// What is remembered, as it is in the file at `settingsPath`.
	var settings = Settings()
	let settingsPath: String
	/// What the user has given to the app in the sandbox; nil without one.
	var folders: FolderAccess? {
		didSet {
			folders?.onChange = { [weak self] in
				guard let self else { return }
				if hasSettings { settingsWindow.folders?.update() }
				for controller in controllers { controller.foldersChanged() }
			}
		}
	}
    private var hasLaunched = false
    private var isTerminating = false
    private var helpWindow: NSWindow?

	init(settingsPath: String = Settings.path()) {
		self.settingsPath = settingsPath
		super.init()
	}

    private static let fontSizeKey = "FontSize"
    /// One choice for every window, remembered between runs. --no-line-numbers
    /// switches them off for this run without changing what is remembered.
    var lineNumbers = true {
        didSet {
            for controller in controllers { controller.setLineNumbers(lineNumbers) }
        }
    }

	/// The tildes past the end of a document: remembered in the same way.
	var endMarks = true {
		didSet {
			for controller in controllers { controller.setEndMarks(endMarks) }
		}
	}

	/// Folding, the lines at the top, what is lit up, brackets.
	var aids = CodeAids()

	/// How the next file of this kind is shown: as the last one was.
	private func pageMode(_ kind: DocumentWindowController.PageKind) -> MarkdownSplitPanel.Mode {
		UserDefaults.standard.string(forKey: kind.rawValue).flatMap(MarkdownSplitPanel.Mode.init) ?? .source
	}

	private static let pageLookKey = "HTMLLook"

	private(set) var hasSettings = false
	private(set) lazy var settingsWindow: SettingsWindow = {
		hasSettings = true
		return SettingsWindow(app: self)
	}()

	@objc func showSettings(_ sender: Any?) { settingsWindow.show() }

	/// What has which key. Made with the menus.
	private(set) lazy var shortcutTable: ShortcutTable = {
		if let made = madeTable { return made }
		_ = makeMenus()
		return madeTable!
	}()
	private var madeTable: ShortcutTable?

	/// Markdown pages are shown in WebKit instead of by RawEdit itself.
	private static let webKitKey = "MarkdownWebKit"
	private var usesWebKit: Bool { UserDefaults.standard.bool(forKey: AppDelegate.webKitKey) }

	private func toggleWebKit() {
		UserDefaults.standard.set(!usesWebKit, forKey: AppDelegate.webKitKey)
		for controller in controllers { controller.setWebKit(usesWebKit) }
	}

    static let defaultFontSize: CGFloat = 13
    private(set) var fontSize: CGFloat {
        get {
            let stored = UserDefaults.standard.double(forKey: AppDelegate.fontSizeKey)
            return stored >= 8 && stored <= 40 ? CGFloat(stored) : AppDelegate.defaultFontSize
        }
        set {
            let size = min(max(newValue, 8), 40)
            UserDefaults.standard.set(Double(size), forKey: AppDelegate.fontSizeKey)
            for controller in controllers { controller.setFontSize(size) }
			settingsChanged()
        }
    }

	private static let fontNameKey = "FontName"
	/// A family or one face of it, for the text of every window; nil is the system's own fixed-width font. Of a font that
	/// is not installed any more the name is kept, and the system's is shown.
	private(set) var fontName = UserDefaults.standard.string(forKey: AppDelegate.fontNameKey) {
		didSet {
			UserDefaults.standard.set(fontName, forKey: AppDelegate.fontNameKey)
			for controller in controllers { controller.panel.fontName = fontName(of: controller.fileKind) }
			settingsChanged()
		}
	}
	/// The one in use for files of this kind (see `Settings.fontName`).
	func fontName(of kind: FileKind?) -> String? {
		guard let name = kind.flatMap({ settings.fontName(of: $0) }) else { return fontName }
		return name.isEmpty ? nil : name
	}
	func fontFamily(of kind: FileKind?) -> String { font(of: kind)?.familyName ?? LetterFont.systemFamily }
	func fontTitle(of kind: FileKind?) -> String { font(of: kind).map { $0.displayName ?? $0.fontName } ?? "System" }

	private func font(of kind: FileKind?) -> NSFont? {
		guard let name = fontName(of: kind) else { return nil }
		return NSFont(name: name, size: fontSize) ?? NSFontManager.shared.font(withFamily: name, traits: [], weight: 5, size: fontSize)
	}

	/// The text is drawn in a grid. What the font says of itself is not always so, hence the measuring.
	static func isFixedWidth(_ font: NSFont) -> Bool {
		var letters = Array("iMW0.".utf16), glyphs = [CGGlyph](repeating: 0, count: 5), widths = [CGSize](repeating: .zero, count: 5)
		guard CTFontGetGlyphsForCharacters(font, &letters, &glyphs, 5) else { return false }
		CTFontGetAdvancesForGlyphs(font, .horizontal, &glyphs, &widths, 5)
		return widths[0].width > 0 && widths.allSatisfy { abs($0.width - widths[0].width) < 0.01 }
	}

	/// The families that fit the grid. (Every installed font is measured: once in a run.)
	static let fixedFamilies: [String] = {
		var families = Set<String>()
		for name in NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? [] where !name.hasPrefix(".") {
			guard let font = NSFont(name: name, size: 12), let family = font.familyName, !families.contains(family), isFixedWidth(font)
			else { continue }
			families.insert(family)
		}
		return families.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
	}()

	/// From Settings > Theme. Nil is the system's own font.
	func setFont(_ name: String?, of kind: FileKind? = nil) {
		if let kind { changeTheme { $0.setFontName(name ?? "", of: kind) } } else { fontName = name }
	}
	func setFontSize(_ size: CGFloat) { fontSize = size }

	/// What the font panel was opened for.
	private var fontPanelKind: FileKind?

	/// The system's font panel: single faces, and the size.
	func showFonts(_ sender: Any?, of kind: FileKind?) {
		fontPanelKind = kind
		let manager = NSFontManager.shared
		manager.target = self
		manager.setSelectedFont(font(of: kind) ?? .monospacedSystemFont(ofSize: fontSize, weight: .regular), isMultiple: false)
		manager.orderFrontFontPanel(sender)
	}

	@objc func changeFont(_ sender: NSFontManager?) {
		let old = font(of: fontPanelKind) ?? .monospacedSystemFont(ofSize: fontSize, weight: .regular)
		guard let new = sender?.convert(old) else { return }
		guard AppDelegate.isFixedWidth(new) else { return NSSound.beep() }
		// The system's own has no name that could be asked for.
		if new.fontName != old.fontName { setFont(new.fontName.hasPrefix(".") ? nil : new.fontName, of: fontPanelKind) }
		if new.pointSize != fontSize { fontSize = new.pointSize }
	}

    // MARK: Starting

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Read before the system hands over any file, so that the options apply to it.
		if FolderAccess.isSandboxed { folders = FolderAccess() }
		takeOverOldChoices()
		readSettings(arguments: CommandLine.arguments)
        NSApp.mainMenu = makeMenus()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        for path in options.paths { open(path: path) }
        if controllers.isEmpty { newDocument(nil) }
        hasLaunched = true
        NSApp.activate(ignoringOtherApps: true)
        if let launchProblem { show(problem: launchProblem) }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.isFileURL { open(path: url.path) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if controllers.isEmpty { newDocument(nil) }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    // MARK: Documents

    private func show(problem text: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = text
        alert.runModal()
    }

    /// Opens `path` in a window of its own (a file that does not exist yet is
    /// created on its first save). A file that is open already comes to the front.
	/// `dropped` is the window it was dropped on.
    func open(path: String, on dropped: DocumentWindowController? = nil) {
        let full = URL(fileURLWithPath: path).standardizedFileURL.path
        if let existing = controllers.first(where: { $0.session.document.path == full }) {
            existing.window.makeKeyAndOrderFront(nil)
            return
        }
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: full, isDirectory: &isDirectory), isDirectory.boolValue {
            show(problem: "\(full) is a folder.")
            return
        }
        var settings = options
        settings.lineNumbers = lineNumbers
		settings.tildes = endMarks
        // The line given when starting is for the files given with it.
        if hasLaunched { settings.startLine = nil }
        do {
            let session = try settings.makeSession(path: full)
            // An untouched empty window makes way.
            let blank = controllers.filter {
                $0.session.document.path == nil && $0.session.document.count == 0 && !$0.session.document.isModified
            }
			let place = blank.first { $0 === dropped } ?? blank.first { $0.window.isMainWindow } ?? blank.last
			add(session, inPlaceOf: place)
            for controller in blank { controller.requestClose() }
			noteRecent(full)
        } catch {
            show(problem: "\(full) cannot be opened: \(error)")
        }
    }

	// MARK: Recent files

	/// The system's list: it is also in the Dock menu, and System Settings says how long it is.
	var recentFiles: () -> [URL] = { NSDocumentController.shared.recentDocumentURLs }
	var addRecentFile: (URL) -> Void = { NSDocumentController.shared.noteNewRecentDocumentURL($0) }

	private func noteRecent(_ path: String) {
		if FileManager.default.fileExists(atPath: path) { addRecentFile(URL(fileURLWithPath: path)) }
	}

	@objc func openRecent(_ sender: NSMenuItem) {
		guard let file = sender.representedObject as? URL else { return }
		// A path without a file would open as a new, empty document.
		guard FileManager.default.fileExists(atPath: file.path) else {
			return show(problem: "\(file.path) is not there any more.")
		}
		open(path: file.path)
	}

	@objc func clearRecentFiles(_ sender: Any?) { NSDocumentController.shared.clearRecentDocuments(sender) }

	private func fillRecentMenu() {
		recentMenu.removeAllItems()
		let files = recentFiles()
		for file in files {
			let name = file.lastPathComponent
			let isAlone = files.filter { $0.lastPathComponent == name }.count == 1
			let title = isAlone ? name : "\(name) — \(file.deletingLastPathComponent().path)"
			let item = NSMenuItem(title: title, action: #selector(openRecent(_:)), keyEquivalent: "")
			item.representedObject = file
			item.toolTip = file.path
			// By its name only: nothing waits here for a disk that does not answer.
			let icon = NSWorkspace.shared.icon(for: UTType(filenameExtension: file.pathExtension) ?? .plainText)
			icon.size = NSSize(width: 16, height: 16)
			item.image = icon
			recentMenu.addItem(item)
		}
		if !files.isEmpty { recentMenu.addItem(.separator()) }
		recentMenu.addItem(NSMenuItem(
			title: "Clear Menu", action: files.isEmpty ? nil : #selector(clearRecentFiles(_:)), keyEquivalent: ""))
	}

	// MARK: Where windows are

	/// The place and size of the window used last, kept between runs. Not by `setFrameAutosaveName`: that serves only
	/// one window at a time.
	var frameName = "Document"

	private func noteFrame(of window: NSWindow) {
		guard window.isVisible, !window.styleMask.contains(.fullScreen) else { return }
		window.saveFrame(usingName: frameName)
	}

	private func place(_ window: NSWindow, inPlaceOf blank: NSWindow?) {
		if let blank, !blank.styleMask.contains(.fullScreen) { return window.setFrame(blank.frame, display: false) }
		if !window.setFrameUsingName(frameName) { window.center() }
		guard let front = (controllers.first { $0.window.isMainWindow } ?? controllers.last)?.window, front !== blank,
			!front.styleMask.contains(.fullScreen) else { return }
		// As large as the one before and next to it, not on top of it.
		window.setFrame(front.frame, display: false)
		let corner = NSPoint(x: front.frame.minX, y: front.frame.maxY)
		var next = window.cascadeTopLeft(from: corner)
		// Once in a while the system gives the same place again.
		if next == corner { next = NSPoint(x: corner.x + 28, y: corner.y - 28) }
		window.setFrameTopLeftPoint(next)
		guard let room = (front.screen ?? NSScreen.main)?.visibleFrame else { return }
		var origin = window.frame.origin
		origin.x = max(min(origin.x, room.maxX - window.frame.width), room.minX)
		origin.y = max(min(origin.y, room.maxY - window.frame.height), room.minY)
		window.setFrameOrigin(origin)
	}

	/// `blank` is an empty window that this one replaces.
    private func add(_ session: Session, inPlaceOf blank: DocumentWindowController? = nil) {
        let controller = DocumentWindowController(session: session, fontSize: fontSize)
        controller.onClose = { [weak self] closed in
            self?.controllers.removeAll { $0 === closed }
        }
        controller.onCloseRequestEnded = { [weak self] closed in self?.closeRequestEnded(closed) }
        controller.onOpenFiles = { [weak self, weak controller] paths in
            for path in paths { self?.open(path: path, on: controller) }
        }
		controller.recentFolders = { [weak self] in
			var seen = Set<URL>()
			return (self?.recentFiles() ?? []).map { $0.deletingLastPathComponent() }.filter { seen.insert($0).inserted }
		}
		controller.onPathChanged = { [weak self] in self?.noteRecent($0) }
		controller.onFrameChanged = { [weak self] in self?.noteFrame(of: $0) }
        controller.onShowHelp = { [weak self] in self?.showKeys(nil) }
        controller.onToggleLineNumbers = { [weak self] in self?.toggleLineNumbers() }
		controller.onToggleEndMarks = { [weak self] in self?.toggleEndMarks() }
        controller.onMemoryChanged = { [weak self] changed in
			let chosen = changed.session.document.options
			self?.setMemory(chosen.memory, limit: chosen.memoryLimit)
		}
		controller.folders = folders
		apply(to: controller)
		controller.onPageMode = { UserDefaults.standard.set($1.rawValue, forKey: $0.rawValue) }
		controller.onToggleWebKit = { [weak self] in self?.toggleWebKit() }
		controller.setWebKit(usesWebKit)
		// So is light or dark for a web page.
		controller.pageLook = UserDefaults.standard.string(forKey: AppDelegate.pageLookKey).flatMap(HTMLPreview.Look.init) ?? .auto
		controller.onPageLook = { UserDefaults.standard.set($0.rawValue, forKey: AppDelegate.pageLookKey) }
		if let kind = controller.pageKind { controller.setPageMode(pageMode(kind)) }
        let window = controller.window
		place(window, inPlaceOf: blank?.window)
        controllers.append(controller)
        window.makeKeyAndOrderFront(nil)
    }

    @objc func newDocument(_ sender: Any?) {
        var settings = options
        settings.lineNumbers = lineNumbers
		settings.tildes = endMarks
        settings.startLine = nil
        if hasLaunched { settings.startHex = false }
        if let session = try? settings.makeSession(path: nil) { add(session) }
    }

    @objc func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { open(path: url.path) }
    }

    // MARK: Quitting

    /// An orderly end needs no journals (those of undecided or interrupted work stay).
    func applicationWillTerminate(_ notification: Notification) {
        for controller in controllers { controller.session.document.closeJournal() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let unsaved = controllers.first(where: { $0.session.document.isModified }) else { return .terminateNow }
        // Each window with changes asks in turn; the first "cancel" keeps the app open.
        isTerminating = true
        unsaved.requestClose()
        return .terminateLater
    }

    private func closeRequestEnded(_ closed: Bool) {
        guard isTerminating else { return }
        if !closed {
            isTerminating = false
            NSApp.reply(toApplicationShouldTerminate: false)
        } else if let next = controllers.first(where: { $0.session.document.isModified }) {
            next.requestClose()
        } else {
            isTerminating = false
            NSApp.reply(toApplicationShouldTerminate: true)
        }
    }

    // MARK: View

    @objc func biggerText(_ sender: Any?) { fontSize += 1 }
    @objc func smallerText(_ sender: Any?) { fontSize -= 1 }
    @objc func actualSizeText(_ sender: Any?) { fontSize = AppDelegate.defaultFontSize }

    // MARK: Help

    static let keys = """
        These are the keys at first. RawEdit > Settings (⌘,) > Shortcuts has all of them, and changes them.

        Files
          ⌘N  new          ⌘O  open          ⌘S  save          ⇧⌘S  save as          ⌘W  close
          File > Open Recent has the last ones; files dropped on the icon in the Dock are opened too.
          A file dropped on a window: its content goes to the cursor, with ⌥ to the mouse (Settings > Editor).
          Save As can write another encoding: the text is converted, and undo begins anew. It asks first if
          there are characters that the encoding does not have.

        Editing
          ⌘Z  undo         ⇧⌘Z  redo         ⌘X ⌘C ⌘V  cut, copy, paste      ⌘A  select all
          ⌥⌘O  insert <-> overwrite          Shift with any movement selects; so does dragging
          ⌘]  indent lines     ⌘[ / ⇧Tab  outdent lines     ⌃I  indent lines by their brackets
          An opening bracket brings its closing one along, and Return keeps the indentation (Settings > Editor).
          ⌥↩  new line without indentation     ⌃↩  new line with that of the line, whatever is set
          Double click  a word     Triple click  a line     ⇧⌘B  inside of the { } around the cursor; again, the next ones
          ⌥⌘B  the function, class, element, rule or section that the cursor is in; again, the next one around it

          Several cursors: typing, deleting, pasting and moving work at all of them, Esc goes back to one
          Ctrl and drag over lines  a cursor in each line that has text, at the column of the mouse
          Ctrl-Shift-click  one more cursor, or takes one away     Ctrl-Shift-↑ ↓  one more above or below
          Option and drag  selects columns     Copied lines are pasted one to each cursor if there are as many

        Lines (the one of the cursor, or those of the selection)
          ⌘D  duplicate        ⇧⌘⌫  delete       ⌥⌘[  ⌥⌘]  move up, down       ⌘↩  ⇧⌘↩  insert below, above
          ⌃⌘C  ⌃⌘X  copy, cut   ⌃⌘V  paste below                ⌃⇧⌘V  overwrite with the clipboard
          ⌘J  join             ⇧⌘J  split at a text (nothing typed: at spaces)
          ⌘/  comment or uncomment, with the sign of the language                  ⌥⌘/  the same with ///
          ⌃⌘U  ⌃⇧⌘U  UPPERCASE, lowercase    Edit > Text has more, and sorting; Edit > Lines removes empty lines.
          ⌃⌘]  ⌃⌘[  next, previous empty line

        Folding
          ⌥⌘←  fold or unfold   ⌥⇧⌘←  fold all    ⌥⇧⌘→  unfold all     The ribbon beside the text does it too.
          At the top of the window are the lines that the code is part of; a click goes there.

        Finding
          ⌘F  find         ⌘R  replace         ⌘G / F3  next        ⇧⌘G / ⇧F3  previous
          The panel stays open for Next and Prev; OK finds and closes it, Replace changes the hit that is
          selected and closes it. Matches are counted at once in files up to the size that is read into
          memory (Options), in bigger ones with the Count button. Esc stops a search that is running.
          Regular Expression:  .  any character    \\d \\w \\s  digit, letter, space    [a-z] [^,]  one of, none of
            * + ? {2,5}  how often (with ? after it: as few as possible)    a|b  or    ( )  group    ^ $  line start, end
            \\b  word edge    \\n \\t \\xFF  characters. In the replacement $1 is what the first group matched,
            $0 the whole match, \\n a new line.

        Moving
          ⌥← ⌥→  by word            ⌘← ⌘→ (Home, End)  start / end of line
          ⌘↑ ⌘↓  start / end of file           Page Up / Page Down  by screen
          ⌥⌘↑ ⌥⌘↓  jump 1%          ⌃⌘↑ ⌃⌘↓ (⌥Page Up / Down)  jump 10%
          ⌘L  go to line, 0xOFFSET, @offset, 50% or $ (the end)        ⌥⌘L  go to byte
          Click Ln, Col, the offset or the % in the status bar to type a new value.

        View
          ⇧⌘H / F4  text <-> hex view        Tab (hex view)  switch between hex and text column
          ⇧⌘K  hex view: line feed, carriage return, tab and other control characters as signs / dots
          ⇧⌘L  line numbers on / off (for every window, and remembered)
          ⌘+  ⌘-  ⌘0  text size      Settings > Theme  the font: any installed one of fixed width
          ⌥⌘1  ⌥⌘2  ⌥⌘3  Markdown files: the text, the text and its preview, only the preview. The preview
          follows the text; Go to Heading (Go menu) moves both, Show in Text (right click) goes back to the text.
          With only the preview in view ⌘F finds on it; ⌘P prints it. Pictures come from the disk or the text, nothing
          is loaded from the network, and raw HTML is left out. The preview is drawn by RawEdit itself; View > Preview
          can show it in WebKit instead (up to 2 MB).
          HTML files have their web page there in the same way, made from the text as it is, saved or not. Styles,
          pictures and scripts come from the folder of the site: the outermost one above the file with an index.html.
          At first no script runs and nothing comes from the network; View > Preview allows both for the window.
          ⌥⌘R loads the page again after another file of the site has changed. View > Preview > HTML: Appearance
          shows the page as in light or dark mode, if it has a look for both; the text keeps its colours.
          Syntax colours by file extension, name or #! line: JSON, XML, HTML, CSS, Markdown, shell scripts,
          configuration files; JavaScript, Swift up to 256 KB.

        Options
          Everything a command-line option of the terminal version sets is in a menu. In View: hex view,
          control characters, line numbers, tildes past the end, syntax colours, wrap mode and column.
          In Options: encoding, locking the file, safe save (saves that have to move data write a new copy
          instead of shifting it inside the file), the screens of text kept ready, which files are read
          into memory, finding in any case and by regular expressions, and the edit journal.
          The memory choices are for every window and remembered; they are in RawEdit > Settings (⌘,) too, with
          saving by itself, the tab width, the colours and the shortcuts.
          They count from the next file that is opened or reloaded: a file that is open stays as it is.

        The terminal version's keys work here too
          Ctrl-S save   Ctrl-Q close   Ctrl-Z / Ctrl-Y undo / redo   Ctrl-F find   Ctrl-R replace
          Ctrl-N / Ctrl-P next / previous   Ctrl-G go to   Ctrl-B go to byte   Ctrl-H hex view
          Ctrl-K control characters   Ctrl-W next wrap mode   Ctrl-E next encoding   Ctrl-T line numbers
          Insert / Ctrl-O overwrite   Ctrl-A select all   Ctrl-C Ctrl-X Ctrl-V copy, cut, paste
          Ctrl-Space select with plain movement keys   Ctrl-←/→ by word   Ctrl-Home/End file
          Ctrl-↑/↓ jump 1%   Ctrl-Page Up/Down jump 10%   ⌥↑ ⌥↓ scroll without moving the cursor
          (Ctrl with arrows or Space only arrives if the system does not use it itself:
          System Settings > Keyboard > Keyboard Shortcuts, Mission Control and Input Sources.)

        Col 23/50: the cursor's character in its line and the line's length in characters
        (~ estimated, ? not counted yet: very long lines are counted in the background).

        Overwriting bytes saves only those bytes. Inserting or deleting moves the rest of
        the file when saving; the message after a save tells how much was written.

        A star before the name and at the left of the status bar: there are changes that are not
        saved. Point at it to see when the file was last saved and modified.

        The icons at the left of the status bar show how the file is edited, and a click changes it: text
        or hex, insert or overwrite, encoding, wrapping, memory (the settings), lock, edit journal. Point
        at one to read what it says.

        The chip in the status bar: the file was read into memory and no longer depends on the
        file on disk; undo survives every save. When another program changes the file, what differs
        is taken over within a second (if nothing is unsaved): the cursor and the view stay with
        their text, and undo brings the old text back. Files up to 10 MB are in memory, or as
        RawEdit > Settings says; on the command line
        --memory-limit SIZE (64M) sets another limit, --memory reads any file, --no-memory none.

        Edit journal (Options menu): every edit is written at once to NAME.rawedit-journal
        beside the file. After a crash the unsaved edits can be brought back when the file is
        opened again, and a save that was interrupted is finished. Saving and closing remove
        the journal. A warning sign in the status bar: it cannot be written, edits are not protected.
        """

    @objc func showKeys(_ sender: Any?) {
        if helpWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 780, height: 740),
                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
            window.title = "RawEdit Keys"
            window.isReleasedWhenClosed = false
            let scroll = NSTextView.scrollableTextView()
            if let text = scroll.documentView as? NSTextView {
                text.isEditable = false
                text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
                text.textContainerInset = NSSize(width: 14, height: 14)
                text.string = AppDelegate.keys
            }
            window.contentView = scroll
            window.center()
            helpWindow = window
        }
        helpWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: Menus

	private var headingMenu = NSMenu()
	private(set) var recentMenu = NSMenu()

	/// The recent files, and the headings of the front window's Markdown preview.
	func menuNeedsUpdate(_ menu: NSMenu) {
		if menu === recentMenu { return fillRecentMenu() }
		guard menu === headingMenu else { return }
		menu.removeAllItems()
		let front = controllers.first { $0.window.isMainWindow }
		for (index, heading) in (front?.split.headings ?? []).enumerated() {
			let item = NSMenuItem(title: heading.title, action: #selector(DocumentWindowController.goToHeading(_:)), keyEquivalent: "")
			item.tag = index
			item.indentationLevel = heading.level - 1
			menu.addItem(item)
		}
		if menu.items.isEmpty {
			menu.addItem(NSMenuItem(title: "Shown with a Markdown Preview", action: nil, keyEquivalent: ""))
		}
	}

    func makeMenus() -> NSMenu {
        let bar = NSMenu()
        func menu(_ title: String) -> NSMenu {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            item.submenu = menu
            bar.addItem(item)
            return menu
        }
        @discardableResult
        func add(
            _ menu: NSMenu, _ title: String, _ action: Selector?, _ key: String = "",
            _ modifiers: NSEvent.ModifierFlags = .command, tag: Int = 0
        ) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.tag = tag
            menu.addItem(item)
            return item
        }
        func arrow(_ key: Int) -> String { String(Character(Unicode.Scalar(UInt16(key))!)) }
        typealias Window = DocumentWindowController

        let app = menu("RawEdit")
        add(app, "About RawEdit", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        app.addItem(.separator())
		add(app, "Settings…", #selector(showSettings(_:)), ",")
		app.addItem(.separator())
        add(app, "Hide RawEdit", #selector(NSApplication.hide(_:)), "h")
        add(app, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        add(app, "Show All", #selector(NSApplication.unhideAllApplications(_:)))
        app.addItem(.separator())
        add(app, "Quit RawEdit", #selector(NSApplication.terminate(_:)), "q")

        let file = menu("File")
        add(file, "New", #selector(newDocument(_:)), "n")
        add(file, "Open…", #selector(openDocument(_:)), "o")
		recentMenu = NSMenu(title: "Open Recent")
		recentMenu.delegate = self
		add(file, "Open Recent", nil).submenu = recentMenu
        file.addItem(.separator())
        add(file, "Close", #selector(NSWindow.performClose(_:)), "w")
        add(file, "Save", #selector(Window.saveDocument(_:)), "s")
        add(file, "Save As…", #selector(Window.saveDocumentAs(_:)), "s", [.command, .shift])
		file.addItem(.separator())
		add(file, "Print Markdown Preview…", #selector(Window.printDocument(_:)), "p")

        let edit = menu("Edit")
        add(edit, "Undo", #selector(Window.undo(_:)), "z")
        add(edit, "Redo", #selector(Window.redo(_:)), "z", [.command, .shift])
        edit.addItem(.separator())
        add(edit, "Cut", #selector(Window.cut(_:)), "x")
        add(edit, "Copy", #selector(Window.copy(_:)), "c")
        add(edit, "Paste", #selector(Window.paste(_:)), "v")
		add(edit, "Delete", #selector(Window.delete(_:)))
        add(edit, "Select All", #selector(Window.selectAll(_:)), "a")
		add(edit, "Select Line", #selector(Window.selectLine(_:)))
		addListed(edit, Command.list.filter { $0.id == "selectBlock" || $0.id == "selectUnit" })
		addListed(edit, Command.list.filter { ["addCaretAbove", "addCaretBelow", "splitSelection"].contains($0.id) }, lineBefore: ["addCaretAbove"])
        edit.addItem(.separator())
        add(edit, "Find…", #selector(Window.findText(_:)), "f")
        add(edit, "Replace…", #selector(Window.replaceText(_:)), "r")
        add(edit, "Find Next", #selector(Window.findNext(_:)), "g")
        add(edit, "Find Previous", #selector(Window.findPrevious(_:)), "g", [.command, .shift])
        edit.addItem(.separator())
		add(edit, "Indent Lines", #selector(Window.indentLines(_:)), "]")
		add(edit, "Outdent Lines", #selector(Window.outdentLines(_:)), "[")
		let all = Command.list
		addListed(edit, all.filter { $0.id == "autoIndent" })
		addListed(edit, all.filter { ["plainNewline", "indentedNewline", "keepIndentation", "closingBrackets"].contains($0.id) }, lineBefore: ["plainNewline"])
        add(edit, "Overwrite Mode", #selector(Window.toggleOverwrite(_:)), "o", [.command, .option])
		edit.addItem(.separator())
		let listed = Dictionary(grouping: Command.list) { $0.group }
		let lines = NSMenu(title: "Lines"), text = NSMenu(title: "Text")
		add(edit, "Lines", nil).submenu = lines
		addListed(lines, listed[.lines] ?? [], lineBefore: ["duplicateLine", "insertLineAbove", "joinLines", "removeEmptyLines", "comment"])
		add(edit, "Text", nil).submenu = text
		addListed(text, listed[.text] ?? [], lineBefore: ["camelCase", "sortLines"])

        // Everything a command-line option sets is here or, if it is about how the
        // document looks, in the View menu, so that nothing needs a terminal. Each
        // item names its option; a test holds the two lists together.
        let options = menu("Options")
        func option(_ item: NSMenuItem, _ name: String) { item.representedObject = name }
        let encoding = NSMenu(title: "Encoding")
        let encodingItem = add(options, "Encoding", nil)
        encodingItem.submenu = encoding
        option(encodingItem, "--encoding")
        for (index, one) in TextEncoding.allCases.enumerated() {
            add(encoding, one.displayName, #selector(Window.chooseEncoding(_:)), tag: index)
        }
        options.addItem(.separator())
        option(add(options, "Lock File While Open", #selector(Window.toggleLock(_:))), "--lock")
        option(add(options, "Safe Save (Write a New Copy)", #selector(Window.toggleSafeSave(_:))), "--safe-save")
        options.addItem(.separator())
        option(add(options, "Screens Kept Ready…", #selector(Window.chooseBufferScreens(_:))), "--buffer")
        options.addItem(.separator())
        option(add(options, "Read Every File into Memory", #selector(Window.toggleMemoryAlways(_:))), "--memory")
        option(add(options, "Read No File into Memory", #selector(Window.toggleMemoryNever(_:))), "--no-memory")
        option(add(options, "Largest File Read into Memory…", #selector(Window.chooseMemoryLimit(_:))), "--memory-limit")
        options.addItem(.separator())
		option(add(options, "Ignore Case When Finding", #selector(Window.toggleIgnoreCase(_:))), "--ignore-case")
		option(add(options, "Find by Regular Expressions", #selector(Window.toggleRegex(_:))), "--regex")
        options.addItem(.separator())
        option(add(options, "Edit Journal (Recover After a Crash)", #selector(Window.toggleJournal(_:))), "--no-journal")

        let view = menu("View")
        option(add(view, "Hex View", #selector(Window.toggleHex(_:)), "h", [.command, .shift]), "--hex")
        add(view, "Switch Between Hex and Text Column", #selector(Window.switchHexColumn(_:)))
        option(
            add(view, "Control Characters as Signs", #selector(Window.toggleInvisibles(_:)), "k", [.command, .shift]),
            "--hide-invisibles")
        option(add(view, "Line Numbers", #selector(Window.toggleLineNumbers(_:)), "l", [.command, .shift]), "--no-line-numbers")
		option(add(view, "Tildes Past the End", #selector(Window.toggleEndMarks(_:))), "--no-tildes")
		option(add(view, "Syntax Colours", #selector(Window.toggleSyntaxColours(_:))), "--no-color")
		addListed(view, all.filter { ["cursorLine", "sameWords"].contains($0.id) })
        view.addItem(.separator())
        let wrap = NSMenu(title: "Wrap")
        let wrapItem = add(view, "Wrap", nil)
        wrapItem.submenu = wrap
        option(wrapItem, "--wrap")
        for (index, mode) in WrapMode.allCases.enumerated() {
            add(wrap, mode.menuTitle, #selector(Window.chooseWrap(_:)), tag: index)
        }
        option(add(view, "Wrap at Column…", #selector(Window.chooseWrapColumn(_:))), "--wrap-column")
		let folding = NSMenu(title: "Folding")
		add(view, "Folding", nil).submenu = folding
		addListed(folding, listed[.folding] ?? [], lineBefore: ["foldingSigns"])
        view.addItem(.separator())
		// Of Markdown and HTML files; which one it was is remembered for each by itself.
		let preview = NSMenu(title: "Preview")
		add(view, "Preview", nil).submenu = preview
		add(preview, "Text Only", #selector(Window.choosePageMode(_:)), "1", [.command, .option], tag: 0)
		add(preview, "Text and Preview", #selector(Window.choosePageMode(_:)), "2", [.command, .option], tag: 1)
		add(preview, "Preview Only", #selector(Window.choosePageMode(_:)), "3", [.command, .option], tag: 2)
		preview.addItem(.separator())
		add(preview, "HTML: Reload Page", #selector(Window.reloadPage(_:)), "r", [.command, .option])
		let look = NSMenu(title: "HTML: Appearance")
		add(preview, "HTML: Appearance", nil).submenu = look
		for (index, name) in ["Auto", "Light", "Dark"].enumerated() {
			add(look, name, #selector(Window.choosePageLook(_:)), tag: index)
		}
		add(preview, "HTML: Run Scripts (This Window)", #selector(Window.toggleScripts(_:)))
		add(preview, "HTML: Load from the Network (This Window)", #selector(Window.toggleNetwork(_:)))
		preview.addItem(.separator())
		add(preview, "Markdown: Show in WebKit", #selector(Window.toggleWebKit(_:)))
        view.addItem(.separator())
        add(view, "Bigger", #selector(biggerText(_:)), "+")
        add(view, "Smaller", #selector(smallerText(_:)), "-")
        add(view, "Actual Size", #selector(actualSizeText(_:)), "0")

        let go = menu("Go")
        add(go, "Go To…", #selector(Window.goToAnything(_:)), "l")
        add(go, "Go to Byte…", #selector(Window.goToByte(_:)), "l", [.command, .option])
        add(go, "Go to Line…", #selector(Window.goToLine(_:)))
        add(go, "Go to Column…", #selector(Window.goToColumn(_:)))
        add(go, "Go to Percent…", #selector(Window.goToPercent(_:)))
		headingMenu = NSMenu(title: "Go to Heading")
		headingMenu.delegate = self
		add(go, "Go to Heading", nil).submenu = headingMenu
        go.addItem(.separator())
		addListed(go, (listed[.go] ?? []).filter { ["nextEmptyLine", "previousEmptyLine"].contains($0.id) })
        go.addItem(.separator())
        let up = arrow(NSUpArrowFunctionKey)
        let down = arrow(NSDownArrowFunctionKey)
        add(go, "Back 1%", #selector(Window.jumpByPercent(_:)), up, [.command, .option], tag: -1)
        add(go, "Forward 1%", #selector(Window.jumpByPercent(_:)), down, [.command, .option], tag: 1)
        add(go, "Back 10%", #selector(Window.jumpByPercent(_:)), up, [.command, .control], tag: -10)
        add(go, "Forward 10%", #selector(Window.jumpByPercent(_:)), down, [.command, .control], tag: 10)

        let window = menu("Window")
        add(window, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        add(window, "Zoom", #selector(NSWindow.performZoom(_:)))
        NSApp.windowsMenu = window

        let help = menu("Help")
        add(help, "RawEdit Keys", #selector(showKeys(_:)), "?")
        NSApp.helpMenu = help
		let table = ShortcutTable(bar)
		table.apply(settings.shortcuts)
		madeTable = table
		shortcutTable = table
        return bar
    }
}
