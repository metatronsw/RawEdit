import AppKit
import RawEditCore
import RawEditEditor
import RawEditHTML
import RawEditHTMLPanel
import RawEditMarkdown
import RawEditMarkdownWeb
import RawEditSession
import RawEditViews

/// One window showing one document: the editor panel with a status bar under it, the
/// menu commands, and the session's questions as sheets.
@MainActor
final class DocumentWindowController: NSObject, NSWindowDelegate, EditorPanelDelegate, NSMenuItemValidation {
    let session: Session
    let window: NSWindow
	let panel: EditorPanel
	/// Holds the panel, and the page of a Markdown or HTML file beside it.
	let split: MarkdownSplitPanel
	/// The file the page was last set up for.
	private var pagePath: String?
	/// What the app may use in the sandbox; nil without one.
	var folders: FolderAccess? { didSet { if folders !== oldValue { makePage() } } }
	/// The sandbox refused a file of the page.
	private(set) var isPageRefused = false
	private var isFolderBarClosed = false
	private(set) lazy var folderBar = FolderBar(target: self, allow: #selector(allowFolder(_:)), close: #selector(closeFolderBar(_:)))
	private var folderBarHeight: NSLayoutConstraint?
	var gridView: GridView { panel.gridView }
    let statusBar = StatusBarView()
    private var closeRequested = false
    private var isClosed = false

    var onClose: ((DocumentWindowController) -> Void)?
    /// A close that was asked for through `requestClose` has been settled.
    var onCloseRequestEnded: ((_ closed: Bool) -> Void)?
    var onOpenFiles: (([String]) -> Void)?
	/// The document was saved under another name.
	var onPathChanged: ((String) -> Void)?
	/// The window was moved, resized or brought to the front.
	var onFrameChanged: ((NSWindow) -> Void)?
    /// Line numbers are switched for every window at once.
    var onToggleLineNumbers: (() -> Void)?
	/// So are the tildes past the end.
	var onToggleEndMarks: (() -> Void)?
	/// So is what helps with code (see `CodeAids`). False: it is no such command.
	var onToggleAid: ((Command) -> Bool)?
	/// The file is of another kind than before, which can have another theme.
	var onKindChanged: ((DocumentWindowController) -> Void)?
	var fileKind: FileKind { FileKind(editor.fileLanguage) }
	private lazy var shownKind = fileKind
	/// The user chose what is shown of files of this kind.
	var onPageMode: ((PageKind, MarkdownSplitPanel.Mode) -> Void)?
	/// The user chose light or dark for a web page.
	var onPageLook: ((HTMLPreview.Look) -> Void)?
    /// The memory options of this window's document were changed (they are the app's).
    var onMemoryChanged: ((DocumentWindowController) -> Void)?
    var onShowHelp: (() -> Void)?

    private var editor: Editor { session.editor }

	private(set) lazy var findPanel = FindPanel(session: session, parent: window) { [weak self] in self?.refresh() }
	private var hasFindPanel = false

    init(session: Session, fontSize: CGFloat) {
        self.session = session
		// The save panel asks about replacing a file itself.
		session.confirmsOverwrite = false
		panel = EditorPanel(session: session, fontSize: fontSize)
		split = MarkdownSplitPanel(editor: panel, source: MarkdownSource())
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        super.init()

        _ = memoryOptions
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 360, height: 200)
        window.backgroundColor = .textBackgroundColor
        window.delegate = self
		addToolbar()

        let content = NSView()
        window.contentView = content
        for view in [folderBar, split, statusBar] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
		let barHeight = folderBar.heightAnchor.constraint(equalToConstant: 0)
		folderBarHeight = barHeight
		folderBar.isHidden = true
        NSLayoutConstraint.activate([
			barHeight,
			folderBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
			folderBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
			folderBar.topAnchor.constraint(equalTo: content.topAnchor),
            statusBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: StatusBarView.height),
			split.leadingAnchor.constraint(equalTo: content.leadingAnchor),
			split.trailingAnchor.constraint(equalTo: content.trailingAnchor),
			split.topAnchor.constraint(equalTo: folderBar.bottomAnchor),
			split.bottomAnchor.constraint(equalTo: statusBar.topAnchor),
        ])
		panel.delegate = self
		split.zoom = fontSize / AppDelegate.defaultFontSize
        statusBar.onClick = { [weak self] field in
            switch field {
            case .line: self?.perform(.goToLine)
            case .column: self?.perform(.goToColumn)
            case .offset: self?.perform(.goToByte)
            case .percent: self?.perform(.goToPercent)
			case .mode: self?.perform(.toggleHex)
			case .overwrite: self?.perform(.toggleOverwrite)
			case .encoding, .wrap: self?.showMenu(for: field)
			case .memory: NSApp.sendAction(#selector(AppDelegate.showSettings(_:)), to: nil, from: self)
			case .lock: self?.perform(.toggleLock)
			case .journal: self?.perform(.toggleJournal)
			case .selecting: self?.perform(.toggleSelecting)
            }
        }

        window.layoutIfNeeded()
        window.makeFirstResponder(gridView)
        refresh()
    }

	/// The choices behind an icon of the status bar, as in the menu bar.
	func menu(for field: StatusBarView.Field) -> NSMenu {
		let menu = NSMenu()
		func add(_ title: String, _ action: Selector, _ tag: Int = 0) {
			let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
			item.tag = tag
			item.target = self
			menu.addItem(item)
		}
		if field == .encoding {
			for (index, one) in TextEncoding.allCases.enumerated() { add(one.displayName, #selector(chooseEncoding(_:)), index) }
		} else if field == .wrap {
			for (index, mode) in WrapMode.allCases.enumerated() { add(mode.menuTitle, #selector(chooseWrap(_:)), index) }
			menu.addItem(.separator())
			add("Wrap at Column…", #selector(chooseWrapColumn(_:)))
		}
		return menu
	}

	private func showMenu(for field: StatusBarView.Field) {
		guard let button = statusBar.icons[field] else { return }
		let menu = menu(for: field), chosen = menu.items.first { validateMenuItem($0) && $0.state == .on }
		menu.popUp(positioning: chosen, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
	}

    // MARK: Showing the document

	/// Brings everything on screen in line with the session.
	func refresh() {
		guard !isClosed else { return }
		noteMemoryOptions()
		panel.refresh()
	}

	func editorPanel(_ panel: EditorPanel, didRefresh status: Session.StatusInfo, text: String) {
		guard !isClosed else { return }
		noteMemoryOptions()
		var isProblem = session.isProblem
		if case .busy = session.interaction { isProblem = false }
		statusBar.update(status, text: text, isProblem: isProblem)
		let name = status.fileName ?? "Untitled"
		window.title = status.isModified ? "* " + name : name
		window.subtitle = session.document.path.map { ($0 as NSString).deletingLastPathComponent } ?? ""
		window.representedURL = session.document.path.map { URL(fileURLWithPath: $0) }
		window.isDocumentEdited = status.isModified
		// The window has no tooltip for its title; without the field there is only the one in the status bar.
		titleField?.toolTip = status.isModified ? ChangeMark.times(status) : nil
		if hasFindPanel { findPanel.update() }
		if session.document.path != pagePath { pathChanged() }
		if fileKind != shownKind {
			shownKind = fileKind
			onKindChanged?(self)
		}
		pageStateChanged()
		setChosenTags()

		if session.isFinished {
			close()
		} else if closeRequested, case .none = session.interaction {
			// The question about unsaved changes was cancelled, or saving did not work.
			closeRequested = false
			onCloseRequestEnded?(false)
		}
	}

	/// The name in the title bar: somewhere in there, where depends on the system.
	var titleField: NSTextField? {
		func field(in view: NSView) -> NSTextField? {
			if let field = view as? NSTextField, field.stringValue.hasPrefix(window.title) { return field }
			for one in view.subviews { if let found = field(in: one) { return found } }
			return nil
		}
		return window.standardWindowButton(.closeButton)?.superview.flatMap(field(in:))
	}

	func setFontSize(_ size: CGFloat) {
		panel.fontSize = size
		split.zoom = size / AppDelegate.defaultFontSize
	}

	/// Of the text only; nil is the system's own fixed-width font.

	// MARK: The page beside the text

	/// The files that have one.
	enum PageKind: String { case markdown = "MarkdownMode", html = "HTMLMode" }

	var pageKind: PageKind? {
		guard let path = session.document.path else { return nil }
		if MarkdownSource.isMarkdown(path) { return .markdown }
		return ["html", "htm", "xhtml"].contains((path as NSString).pathExtension.lowercased()) ? .html : nil
	}

	private func pathChanged() {
		pagePath = session.document.path
		isPageRefused = false
		isFolderBarClosed = false
		if let pagePath { onPathChanged?(pagePath) }
		makePage()
		if pageKind == nil { split.mode = .source }
	}

	// MARK: Folders in the sandbox

	/// Notes that the page did not get this file, if it was the sandbox that refused it. From any thread.
	private var refused: @Sendable (URL) -> Void {
		guard folders != nil else { return { _ in } }
		let path = pagePath
		return { [weak self] file in
			guard FolderAccess.isDenied(file) else { return }
			Task { @MainActor [weak self] in self?.pageRefused(path: path) }
		}
	}

	func pageRefused(path: String?) {
		guard path == pagePath, folders != nil else { return }
		isPageRefused = true
		pageStateChanged()
	}

	/// What is around the page follows it: the bar over it, the warning under it, the button at the top.
	private func pageStateChanged() {
		updateFolderBar()
		let isOff = pageKind == .html && split.mode != .source && !runsScripts && split.webPage?.hasScripts == true
		if isOff != (statusBar.warning != nil) {
			statusBar.warning = isOff ? (
				"JavaScript is not allowed on this page",
				"This page has scripts, and they do not run. View > Preview > HTML: Run Scripts allows them for this window."
			) : nil
		}
		window.toolbar?.validateVisibleItems()
	}

	private func updateFolderBar() {
		let isShown = isPageRefused && !isFolderBarClosed && pageKind != nil && split.mode != .source
		guard folderBar.isHidden == isShown else { return }
		folderBar.isHidden = !isShown
		folderBarHeight?.constant = isShown ? FolderBar.height : 0
	}

	@objc private func closeFolderBar(_ sender: Any?) {
		isFolderBarClosed = true
		pageStateChanged()
	}

	@objc private func allowFolder(_ sender: Any?) {
		let choose = FolderAccess.choosePanel(at: pagePath.map { URL(fileURLWithPath: $0).deletingLastPathComponent() })
		choose.message = "Choose the folder of this file, or one above it that holds the whole site. RawEdit may use everything in it from now on."
		choose.beginSheetModal(for: window) { [weak self] response in
			onMainThread { [weak self] in
				guard let self, response == .OK else { return }
				do { try self.folders?.add(choose.urls) } catch { NSAlert(error: error).beginSheetModal(for: self.window) }
			}
		}
	}

	/// The page is made anew, as it may get now what it was refused before.
	func foldersChanged() {
		guard isPageRefused else { return }
		isPageRefused = false
		makePage()
		pageStateChanged()
	}

	/// What a web page may do; only for this window and never remembered, so that a file from elsewhere begins without.
	private(set) var runsScripts = false
	private(set) var usesNetwork = false

	@objc func toggleScripts(_ sender: Any?) {
		runsScripts.toggle()
		split.webPage?.runsScripts = runsScripts
		pageStateChanged()
	}
	@objc func toggleNetwork(_ sender: Any?) {
		usesNetwork.toggle()
		split.webPage?.usesNetwork = usesNetwork
	}
	/// Of the web page only; the text keeps its own colours.
	var pageLook = HTMLPreview.Look.auto { didSet { split.webPage?.look = pageLook } }

	@objc func choosePageLook(_ sender: NSMenuItem) {
		pageLook = HTMLPreview.Look.allCases[sender.tag]
		onPageLook?(pageLook)
	}
	/// For when another file of the site has changed.
	@objc func reloadPage(_ sender: Any?) { split.webPage?.reload() }

	private func makeWebPage(_ path: String) {
		let file = URL(fileURLWithPath: path)
		let files = HTMLFiles(file: file, folder: HTMLFiles.site(of: file))
		var source = HTMLPreview.Source(files: files)
		if folders != nil {
			let refused = refused
			source.load = { file in
				let found = files.read(file)
				if found == nil { refused(file) }
				return found
			}
		}
		source.openFile = { [weak self] file in
			// As in Markdown: what has a page opens here, anything else is only shown where it is.
			if ["html", "htm", "xhtml"].contains(file.pathExtension.lowercased()), FileManager.default.fileExists(atPath: file.path) {
				self?.onOpenFiles?([file.path])
			} else {
				NSWorkspace.shared.activateFileViewerSelecting([file])
			}
		}
		// Another file begins without what this one was allowed.
		runsScripts = false
		usesNetwork = false
		split.tooLargeText = "Files over \(LaunchOptions.sizeText(HTMLPreview.limit)) have no preview."
		split.makePage = { [weak self] in
			let page = HTMLPreview(source: source)
			page.look = self?.pageLook ?? .auto
			page.onScriptsChanged = { [weak self] in self?.pageStateChanged() }
			return page
		}
	}

	/// The page is WebKit's instead of RawEdit's own.
	private(set) var usesWebKit = false
	/// For every window at once.
	var onToggleWebKit: (() -> Void)?

	func setWebKit(_ isOn: Bool) {
		guard isOn != usesWebKit else { return }
		usesWebKit = isOn
		if pageKind != .html { makePage() }
	}

	private func makePage() {
		if pageKind == .html, let path = pagePath { return makeWebPage(path) }
		let source = MarkdownSource.file(at: pagePath, refused: refused) { [weak self] path in self?.onOpenFiles?([path]) }
		let usesWebKit = usesWebKit
		split.tooLargeText = "Files over \(LaunchOptions.sizeText(usesWebKit ? MarkdownPreview.limit : MarkdownView.limit)) have no preview."
		split.makePage = { () -> any MarkdownPage in
			if usesWebKit { return source.webPage() }
			return MarkdownView(source: source)
		}
	}

	@objc func toggleWebKit(_ sender: Any?) { onToggleWebKit?() }

	/// RawEdit's own page, while it is in view.
	private var ownPage: MarkdownView? { split.mode == .source || split.isTooLarge ? nil : split.page as? MarkdownView }

	@objc func printDocument(_ sender: Any?) {
		guard let page = ownPage else { return }
		let print = page.printPage()
		print.jobTitle = session.statusInfo().fileName ?? "Untitled"
		print.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
	}

	/// With only the page in view, finding is done on it.
	private func findOnPage(_ command: Command) -> Bool {
		guard split.mode == .page, let page = ownPage else { return false }
		switch command {
		case .find: page.showFind()
		case .findNext where page.found.count > 0: page.findNext()
		case .findPrevious where page.found.count > 0: page.findNext(backward: true)
		case .findNext, .findPrevious: page.showFind()
		default: return false
		}
		return true
	}

	/// Shows a file that has a page this way; any other has only its text.
	func setPageMode(_ mode: MarkdownSplitPanel.Mode) {
		guard pageKind != nil else { return }
		split.mode = mode
		pageStateChanged()
	}

	@objc func choosePageMode(_ sender: NSMenuItem) {
		guard let kind = pageKind else { return }
		let mode = MarkdownSplitPanel.Mode.allCases[sender.tag]
		setPageMode(mode)
		onPageMode?(kind, mode)
	}

	/// The button at the top right: the page comes beside the text, or goes.
	@objc func togglePage(_ sender: Any?) {
		guard let kind = pageKind else { return }
		let mode: MarkdownSplitPanel.Mode = split.mode == .source ? .both : .source
		setPageMode(mode)
		onPageMode?(kind, mode)
	}

	/// The item's tag is the heading's place in the list.
	@objc func goToHeading(_ sender: NSMenuItem) { split.scroll(toHeading: sender.tag) }

	/// With only the page in view, what works on the text brings the text back first.
	private func showText(for command: Command) {
		guard split.mode == .page else { return }
		switch command {
		case .save, .saveAs, .quit, .copy, .toggleLock, .toggleSafeSave, .toggleJournal, .toggleMemoryAlways, .toggleMemoryNever,
			.memoryLimit, .bufferScreens, .setEncoding, .toggleSyntaxColours, .toggleIgnoreCase, .toggleRegex, .undo, .redo: break
		default: split.mode = .both
		}
	}

	func editorPanel(_ panel: EditorPanel, showProgress text: String) {
		statusBar.update(session.statusInfo(), text: text)
		window.displayIfNeeded()
	}

    // MARK: Events

	func perform(_ command: Command) { panel.perform(command) }

	/// Finding and replacing have a window of their own here, and some settings are the
	/// app's choice, for every window at once.
	func editorPanel(_ panel: EditorPanel, handles command: Command) -> Bool {
		guard case .none = session.interaction else { return false }
		if findOnPage(command) { return true }
		showText(for: command)
		switch command {
		case .find: showFindPanel(.find)
		case .replace: showFindPanel(.replace)
		case .findNext where hasFindPanel && findPanel.isVisible: findPanel.find(backward: false)
		case .findPrevious where hasFindPanel && findPanel.isVisible: findPanel.find(backward: true)
		case .toggleLineNumbers:
			guard let onToggleLineNumbers else { return false }
			onToggleLineNumbers()
		case .toggleEndMarks:
			guard let onToggleEndMarks else { return false }
			onToggleEndMarks()
		default: return onToggleAid?(command) ?? false
		}
		return true
	}

	private func showFindPanel(_ kind: FindPanel.Kind) {
		hasFindPanel = true
		findPanel.show(kind)
	}

    /// The memory options as they were last seen: a change (a menu item, or the
    /// answer to the question about the limit) is passed on to the app.
    private lazy var memoryOptions = currentMemoryOptions
    private var currentMemoryOptions: (Document.Options.Memory, Int) {
        (session.document.options.memory, session.document.options.memoryLimit)
    }

    private func noteMemoryOptions() {
        let now = currentMemoryOptions
        guard now != memoryOptions else { return }
        memoryOptions = now
        onMemoryChanged?(self)
    }

    /// The app's choice, made in another window.
    func setMemoryOptions(_ memory: Document.Options.Memory, limit: Int) {
        session.document.setMemory(memory, limit: limit)
        memoryOptions = currentMemoryOptions
    }

	/// More than this is asked about before it goes into the document: all of it is kept in memory and in the journal.
	static let dropLimit = 64 << 20

	/// The content of dropped files goes into the document.
	func editorPanel(_ panel: EditorPanel, droppedFiles paths: [String], at offset: Int?) {
		do {
			// (Each of several cursors gets all of it.)
			let size = try Session.size(ofFiles: paths), copies = offset == nil ? editor.caretCount : 1
			guard size > DocumentWindowController.dropLimit / copies else { return insertFiles(paths, at: offset) }
			let alert = NSAlert()
			let name = paths.count == 1 ? "“\((paths[0] as NSString).lastPathComponent)”" : "\(paths.count) files"
			alert.messageText = "Insert \(name) into this document?"
			alert.informativeText = "\(humanSize(size))\(copies > 1 ? " at each of \(copies) cursors" : "") would be kept in memory and in the edit journal, and the window does not answer until it is done."
			alert.addButton(withTitle: "Insert")
			alert.addButton(withTitle: paths.count == 1 ? "Open in New Window" : "Open in New Windows")
			alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1B}"
			alert.beginSheetModal(for: window) { [weak self] response in
				switch response {
				case .alertFirstButtonReturn: self?.insertFiles(paths, at: offset)
				case .alertSecondButtonReturn: self?.onOpenFiles?(paths)
				default: break
				}
			}
		} catch {
			sayDropFailed(paths, error)
		}
	}

	private func insertFiles(_ paths: [String], at offset: Int?) {
		do {
			let lost = try panel.controller.insertFiles(paths, at: offset)
			window.makeFirstResponder(panel.gridView)
			guard lost > 0 else { return }
			session.report(problem: "\(lost) characters that \(editor.encoding.displayName) does not have became ?")
			refresh()
		} catch {
			sayDropFailed(paths, error)
		}
	}

	private func sayDropFailed(_ paths: [String], _ error: Error) {
		let path = (error as NSError).userInfo[NSFilePathErrorKey] as? String
		var isFolder: ObjCBool = false
		if let path, FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue {
			session.report(problem: "“\((path as NSString).lastPathComponent)” is a folder: only files can be inserted")
		} else {
			session.report(problem: "Nothing was inserted: \(error.localizedDescription)")
		}
		refresh()
	}
	func editorPanelShowHelp(_ panel: EditorPanel) { onShowHelp?() }

    // MARK: Questions

	func editorPanel(_ panel: EditorPanel, interactionChanged interaction: Session.Interaction) {
		guard !isClosed else { return }
		switch interaction {
		case .none, .busy: break
		case .prompt(let prompt): if prompt.kind == .savePath { askForSavePath() } else { askForText(prompt) }
		case .choice(let choice):
			if choice.coded.code == .askUnsaved { askToSaveChanges() } else { askToChoose(choice) }
		}
	}

    /// After an answer: the next question, if there is one, once this sheet is gone.
    private func afterAnswer() {
        Task { @MainActor in self.refresh() }
    }

    /// "Go to (line, 0xOFFSET): " becomes a title and an explanation.
    static func titleAndDetail(_ label: String) -> (title: String, detail: String) {
        let text = label.trimmingCharacters(in: CharacterSet(charactersIn: ": "))
        guard text.hasSuffix(")"), let open = text.firstIndex(of: "(") else { return (text, "") }
        let title = text[..<open].trimmingCharacters(in: .whitespaces)
        return (title, String(text[text.index(after: open)...].dropLast()))
    }

    private func askForText(_ prompt: Session.Prompt) {
        let alert = NSAlert()
        let (title, detail) = DocumentWindowController.titleAndDetail(prompt.label)
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = prompt.suggestion
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            onMainThread {
                guard let self else { return }
                self.session.answer(prompt: response == .alertFirstButtonReturn ? field.stringValue : nil)
                self.afterAnswer()
            }
        }
    }

    private func askToChoose(_ choice: Session.Choice) {
        let alert = NSAlert()
        alert.messageText = choice.text
        // The words a Mac user expects, where the session's own are those of a terminal.
        let usual: [TextCode: String] = [
			.answerGo: "Continue",
		]
        for (index, option) in choice.options.enumerated() {
            let title = usual[option.text.code] ?? option.title.prefix(1).uppercased() + option.title.dropFirst()
            let button = alert.addButton(withTitle: title)
            // The last answer is always the one that changes nothing: Esc picks it.
            if index == choice.options.count - 1 { button.keyEquivalent = "\u{1B}" }
        }
        let keys = choice.options.map { $0.key }
        alert.beginSheetModal(for: window) { [weak self] response in
            onMainThread {
                guard let self else { return }
                let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
                self.session.answer(choice: keys.indices.contains(index) ? keys[index] : nil)
                self.afterAnswer()
            }
        }
    }

	/// The sheet about saving that is up.
	private(set) var saveSheet: SaveSheet?
	/// Folders of files that were used lately, for that sheet.
	var recentFolders: () -> [URL] = { [] }
	/// Tags go onto the file once it is there.
	private var chosenTags: (path: String, tags: [String])?

	private func showSaveSheet(_ purpose: SaveSheet.Purpose = .save, done: @escaping (SaveSheet.Answer) -> Void) {
		let sheet = SaveSheet(
			file: session.document.path.map { URL(fileURLWithPath: $0) }, encoding: session.editor.encoding, purpose: purpose,
			recentFolders: recentFolders())
		saveSheet = sheet
		sheet.begin(on: window) { [weak self] answer in
			guard let self else { return }
			self.saveSheet = nil
			if case .save(let choice) = answer { self.chosenTags = (choice.file.path, choice.tags) }
			done(answer)
		}
	}

	private func setChosenTags() {
		guard let (path, tags) = chosenTags, case .none = session.interaction else { return }
		chosenTags = nil
		// Saving did not work, or was given up.
		guard session.document.path == path, !session.document.isModified else { return }
		let file = NSURL(fileURLWithPath: path)
		var before: AnyObject?
		try? file.getResourceValue(&before, forKey: .tagNamesKey)
		if tags != before as? [String] ?? [] { try? file.setResourceValue(tags, forKey: .tagNamesKey) }
	}

	private func askForSavePath() {
		showSaveSheet { [weak self] answer in
			guard let self else { return }
			if case .save(let choice) = answer {
				self.session.answer(savePath: choice.file.path, encoding: choice.encoding)
			} else {
				self.session.answer(prompt: nil)
			}
			self.afterAnswer()
		}
	}

	/// A document with changes is being closed: whether to save it, and where, is one question.
	private func askToSaveChanges() {
		showSaveSheet(session.document.path == nil ? .closeNew : .closeChanged) { [weak self] answer in
			guard let self else { return }
			switch answer {
			case .save(let choice):
				self.session.answerUnsaved(savePath: choice.file.path, encoding: choice.encoding)
			case .discard: self.session.answer(choice: "d")
			case .cancel: self.session.answer(choice: "c")
			}
			self.afterAnswer()
		}
	}

    // MARK: Menu commands

    @objc func saveDocument(_ sender: Any?) { perform(.save) }

    @objc func saveDocumentAs(_ sender: Any?) {
        guard case .none = session.interaction, saveSheet == nil else { return }
		showSaveSheet { [weak self] answer in
			guard case .save(let choice) = answer else { return }
			self?.perform(.saveAs(path: choice.file.path, encoding: choice.encoding))
		}
    }

    @objc func undo(_ sender: Any?) { perform(.undo) }
    @objc func redo(_ sender: Any?) { perform(.redo) }
    @objc func cut(_ sender: Any?) { perform(.cut) }
    @objc func copy(_ sender: Any?) { perform(.copy) }
    @objc func paste(_ sender: Any?) {
		if split.mode == .page { split.mode = .both }
		panel.pasteFromPasteboard()
	}
    @objc func selectAll(_ sender: Any?) { perform(.selectAll) }
	@objc func indentLines(_ sender: Any?) { perform(.indent) }
	@objc func outdentLines(_ sender: Any?) { perform(.outdent) }
	@objc func toggleIgnoreCase(_ sender: Any?) { perform(.toggleIgnoreCase) }
	@objc func toggleRegex(_ sender: Any?) { perform(.toggleRegex) }
	@objc func selectLine(_ sender: Any?) { perform(.selectLine) }
	@objc func delete(_ sender: Any?) { perform(.deleteSelection) }
    @objc func toggleOverwrite(_ sender: Any?) { perform(.toggleOverwrite) }

    @objc func findText(_ sender: Any?) { perform(.find) }
    @objc func replaceText(_ sender: Any?) { perform(.replace) }
    @objc func findNext(_ sender: Any?) { perform(.findNext) }
    @objc func findPrevious(_ sender: Any?) { perform(.findPrevious) }

    @objc func goToAnything(_ sender: Any?) { perform(.goTo) }
    @objc func goToByte(_ sender: Any?) { perform(.goToByte) }
    @objc func goToLine(_ sender: Any?) { perform(.goToLine) }
    @objc func goToColumn(_ sender: Any?) { perform(.goToColumn) }
    @objc func goToPercent(_ sender: Any?) { perform(.goToPercent) }
    /// The item's tag is the step in percent (negative = towards the start).
    @objc func jumpByPercent(_ sender: NSMenuItem) { perform(.jump(byFraction: Double(sender.tag) / 100)) }

    @objc func toggleHex(_ sender: Any?) { perform(.toggleHex) }
    @objc func switchHexColumn(_ sender: Any?) { if editor.mode == .hex { perform(.tab) } }
    @objc func toggleInvisibles(_ sender: Any?) { perform(.toggleInvisibles) }
    @objc func toggleLineNumbers(_ sender: Any?) { perform(.toggleLineNumbers) }

    /// Shows or hides the line numbers of this window (the choice itself is the app's).
    func setLineNumbers(_ shown: Bool) {
        guard editor.showLineNumbers != shown else { return }
        editor.showLineNumbers = shown
        try? editor.reveal()
        session.message = "Line numbers: " + (shown ? "on" : "off")
        refresh()
    }
	@objc func toggleEndMarks(_ sender: Any?) { perform(.toggleEndMarks) }

	func setEndMarks(_ shown: Bool) {
		guard editor.showEndMarks != shown else { return }
		editor.showEndMarks = shown
		session.message = "Tildes past the end: " + (shown ? "on" : "off")
		refresh()
	}
	func setAids(_ aids: CodeAids) {
		if editor.foldingStyle != aids.folding {
			editor.foldingStyle = aids.folding
			if aids.folding == .off { try? editor.foldAll(false) }
			try? editor.reveal()
		}
		editor.pinnedLines = aids.pinnedLines
		editor.marksCursorLine = aids.cursorLine
		editor.marksWords = aids.sameWords
		editor.allowsSeveralCarets = true
		panel.gridView.putsSeveralCarets = true
		editor.closesBrackets = aids.closingBrackets
		editor.keepsIndentation = aids.keepIndentation
		panel.dropPlace = aids.droppedFiles
		panel.wordDelay = Double(aids.sameWordsDelay) / 1000
		refresh()
	}

	func setPalette(_ palette: @escaping (_ isDark: Bool) -> EditorPalette) { panel.palette = palette }

	/// Any command of `Command.list`, from an item that `AppDelegate.addListed` made.
	@objc func performListed(_ sender: NSMenuItem) {
		if let listed = sender.representedObject as? ListedItem { perform(listed.command) }
	}

    @objc func chooseWrap(_ sender: NSMenuItem) { perform(.setWrap(WrapMode.allCases[sender.tag])) }
    @objc func chooseEncoding(_ sender: NSMenuItem) { perform(.setEncoding(TextEncoding.allCases[sender.tag])) }

    @objc func toggleSafeSave(_ sender: Any?) { perform(.toggleSafeSave) }
    @objc func toggleLock(_ sender: Any?) { perform(.toggleLock) }
    @objc func chooseWrapColumn(_ sender: Any?) { perform(.wrapColumn) }
    @objc func chooseBufferScreens(_ sender: Any?) { perform(.bufferScreens) }
    @objc func toggleMemoryAlways(_ sender: Any?) { perform(.toggleMemoryAlways) }
    @objc func toggleMemoryNever(_ sender: Any?) { perform(.toggleMemoryNever) }
    @objc func chooseMemoryLimit(_ sender: Any?) { perform(.memoryLimit) }
    @objc func toggleSyntaxColours(_ sender: Any?) { perform(.toggleSyntaxColours) }
    @objc func toggleJournal(_ sender: Any?) { perform(.toggleJournal) }

	/// The command of a menu item, where the item's action is no more than that.
	private func command(of item: NSMenuItem) -> Command? {
		switch item.action {
		case #selector(undo(_:)): return .undo
		case #selector(redo(_:)): return .redo
		case #selector(cut(_:)): return .cut
		case #selector(copy(_:)): return .copy
		case #selector(delete(_:)): return .deleteSelection
		case #selector(indentLines(_:)): return .indent
		case #selector(outdentLines(_:)): return .outdent
		case #selector(toggleOverwrite(_:)): return .toggleOverwrite
		case #selector(toggleIgnoreCase(_:)): return .toggleIgnoreCase
		case #selector(toggleRegex(_:)): return .toggleRegex
		case #selector(goToLine(_:)): return .goToLine
		case #selector(goToColumn(_:)): return .goToColumn
		case #selector(toggleHex(_:)): return .toggleHex
		case #selector(toggleInvisibles(_:)): return .toggleInvisibles
		case #selector(toggleLineNumbers(_:)): return .toggleLineNumbers
		case #selector(toggleEndMarks(_:)): return .toggleEndMarks
		case #selector(toggleSyntaxColours(_:)): return .toggleSyntaxColours
		case #selector(chooseWrap(_:)): return .setWrap(WrapMode.allCases[item.tag])
		case #selector(chooseWrapColumn(_:)): return .wrapColumn
		case #selector(chooseEncoding(_:)): return .setEncoding(TextEncoding.allCases[item.tag])
		case #selector(toggleLock(_:)): return .toggleLock
		case #selector(toggleSafeSave(_:)): return .toggleSafeSave
		case #selector(toggleMemoryAlways(_:)): return .toggleMemoryAlways
		case #selector(toggleMemoryNever(_:)): return .toggleMemoryNever
		case #selector(chooseMemoryLimit(_:)): return .memoryLimit
		case #selector(toggleJournal(_:)): return .toggleJournal
		default: return (item.representedObject as? ListedItem)?.command
		}
	}

	func validateMenuItem(_ item: NSMenuItem) -> Bool {
		// Items that show a value as well.
		switch item.action {
		case #selector(toggleWebKit(_:)):
			item.state = usesWebKit ? .on : .off
			return true
		case #selector(printDocument(_:)): return ownPage != nil
		case #selector(choosePageMode(_:)):
			item.state = pageKind != nil && MarkdownSplitPanel.Mode.allCases[item.tag] == split.mode ? .on : .off
			return pageKind != nil
		case #selector(toggleScripts(_:)):
			item.state = runsScripts ? .on : .off
			return split.webPage != nil && split.mode != .source
		case #selector(toggleNetwork(_:)):
			item.state = usesNetwork ? .on : .off
			return split.webPage != nil && split.mode != .source
		case #selector(choosePageLook(_:)):
			item.state = HTMLPreview.Look.allCases[item.tag] == pageLook ? .on : .off
			return split.webPage != nil && split.mode != .source
		case #selector(reloadPage(_:)): return split.webPage != nil && split.mode != .source
		case #selector(switchHexColumn(_:)): return editor.mode == .hex
		case #selector(chooseWrapColumn(_:)):
			item.title = "Wrap at Column" + (editor.wrapColumn.map { " \($0)" } ?? "") + "…"
		case #selector(chooseBufferScreens(_:)):
			item.title = "Screens Kept Ready (\(editor.bufferScreens))…"
		case #selector(chooseMemoryLimit(_:)):
			item.title = "Largest File Read into Memory (\(LaunchOptions.sizeText(session.document.options.memoryLimit)))…"
		default: break
		}
		guard let command = command(of: item) else { return true }
		let state = session.state(of: command)
		if let isOn = state.isOn { item.state = isOn ? .on : .off }
		return state.isAvailable
	}

    // MARK: Closing

    /// Closes the window, asking first if there are unsaved changes; `onCloseRequestEnded` tells how it went.
    func requestClose() {
        guard !isClosed else { return }
        if case .none = session.interaction {} else {
            // A question is already open: that one first.
            window.makeKeyAndOrderFront(nil)
            onCloseRequestEnded?(false)
            return
        }
        closeRequested = true
        window.makeKeyAndOrderFront(nil)
        session.perform(.quit)
        refresh()
    }

	func windowDidMove(_ notification: Notification) { onFrameChanged?(window) }
	func windowDidBecomeMain(_ notification: Notification) { onFrameChanged?(window) }
	func windowDidEndLiveResize(_ notification: Notification) { onFrameChanged?(window) }
	func windowDidResize(_ notification: Notification) { if !window.inLiveResize { onFrameChanged?(window) } }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if session.isFinished { return true }
        requestClose()
        return false
    }

    private func close() {
        guard !isClosed else { return }
        isClosed = true
		if hasFindPanel { findPanel.close() }
		split.stop()
		panel.stop()
        window.delegate = nil
        window.close()
        let requested = closeRequested
        closeRequested = false
        onClose?(self)
        if requested { onCloseRequestEnded?(true) }
    }
}
