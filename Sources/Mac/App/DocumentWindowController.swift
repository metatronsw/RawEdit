import AppKit
import RawEditCore
import RawEditEditor
import RawEditMarkdown
import RawEditSession
import RawEditViews

/// One window showing one document: the editor panel with a status bar under it, the
/// menu commands, and the session's questions as sheets.
@MainActor
final class DocumentWindowController: NSObject, NSWindowDelegate, EditorPanelDelegate, NSMenuItemValidation {
    let session: Session
    let window: NSWindow
	let panel: EditorPanel
	/// Holds the panel, and the formatted page of a Markdown file beside it.
	let split: MarkdownSplitPanel
	/// The file the page was last set up for.
	private var pagePath: String?
	var gridView: GridView { panel.gridView }
    let statusBar = StatusBarView()
    private var closeRequested = false
    private var isClosed = false

    var onClose: ((DocumentWindowController) -> Void)?
    /// A close that was asked for through `requestClose` has been settled.
    var onCloseRequestEnded: ((_ closed: Bool) -> Void)?
    var onOpenFiles: (([String]) -> Void)?
    /// Line numbers are switched for every window at once.
    var onToggleLineNumbers: (() -> Void)?
	/// So are the tildes past the end.
	var onToggleEndMarks: (() -> Void)?
	/// The user chose what is shown of a Markdown file.
	var onMarkdownMode: ((MarkdownSplitPanel.Mode) -> Void)?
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
		split = MarkdownSplitPanel(editor: panel, source: .file(at: nil) { _ in })
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        super.init()

        _ = memoryOptions
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 360, height: 200)
        window.backgroundColor = .textBackgroundColor
        window.delegate = self

        let content = NSView()
        window.contentView = content
        for view in [split, statusBar] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            statusBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: StatusBarView.height),
			split.leadingAnchor.constraint(equalTo: content.leadingAnchor),
			split.trailingAnchor.constraint(equalTo: content.trailingAnchor),
			split.topAnchor.constraint(equalTo: content.topAnchor),
			split.bottomAnchor.constraint(equalTo: statusBar.topAnchor),
        ])
		panel.delegate = self
		split.zoom = fontSize / AppDelegate.defaultFontSize
		split.tooLargeText = "Files over \(LaunchOptions.sizeText(split.limit)) have no preview."
        statusBar.onClick = { [weak self] field in
            switch field {
            case .line: self?.perform(.goToLine)
            case .column: self?.perform(.goToColumn)
            case .offset: self?.perform(.goToByte)
            case .percent: self?.perform(.goToPercent)
            }
        }

        window.layoutIfNeeded()
        window.makeFirstResponder(gridView)
        refresh()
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
		statusBar.update(status, text: text)
		window.title = status.fileName ?? "Untitled"
		window.subtitle = session.document.path.map { ($0 as NSString).deletingLastPathComponent } ?? ""
		window.representedURL = session.document.path.map { URL(fileURLWithPath: $0) }
		window.isDocumentEdited = status.isModified
		if hasFindPanel { findPanel.update() }
		if session.document.path != pagePath { pathChanged() }

		if session.isFinished {
			close()
		} else if closeRequested, case .none = session.interaction {
			// The question about unsaved changes was cancelled, or saving did not work.
			closeRequested = false
			onCloseRequestEnded?(false)
		}
	}

	func setFontSize(_ size: CGFloat) {
		panel.fontSize = size
		split.zoom = size / AppDelegate.defaultFontSize
	}

	// MARK: Markdown

	var isMarkdown: Bool { session.document.path.map(MarkdownPreview.Source.isMarkdown) ?? false }

	private func pathChanged() {
		pagePath = session.document.path
		split.source = .file(at: pagePath) { [weak self] path in self?.onOpenFiles?([path]) }
		if !isMarkdown { split.mode = .source }
	}

	/// Shows a Markdown file this way; any other file has only its text.
	func setMarkdownMode(_ mode: MarkdownSplitPanel.Mode) {
		guard isMarkdown else { return }
		split.mode = mode
	}

	@objc func chooseMarkdownMode(_ sender: NSMenuItem) {
		let mode = MarkdownSplitPanel.Mode.allCases[sender.tag]
		setMarkdownMode(mode)
		onMarkdownMode?(mode)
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
		default: return false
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

	func editorPanel(_ panel: EditorPanel, droppedFiles paths: [String]) { onOpenFiles?(paths) }
	func editorPanelShowHelp(_ panel: EditorPanel) { onShowHelp?() }

    // MARK: Questions

	func editorPanel(_ panel: EditorPanel, interactionChanged interaction: Session.Interaction) {
		guard !isClosed else { return }
		switch interaction {
		case .none, .busy: break
		case .prompt(let prompt): if prompt.kind == .savePath { askForSavePath() } else { askForText(prompt) }
		case .choice(let choice): askToChoose(choice)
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
			.answerSaveAndQuit: "Save", .answerDiscard: "Don't Save", .answerGo: "Continue",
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

    private func askForSavePath() {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: window) { [weak self] response in
            onMainThread {
                guard let self else { return }
                self.session.answer(prompt: response == .OK ? panel.url?.path : nil)
                self.afterAnswer()
            }
        }
    }

    // MARK: Menu commands

    @objc func saveDocument(_ sender: Any?) { perform(.save) }

    @objc func saveDocumentAs(_ sender: Any?) {
        guard case .none = session.interaction else { return }
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        if let path = session.document.path {
            panel.directoryURL = URL(fileURLWithPath: path).deletingLastPathComponent()
            panel.nameFieldStringValue = (path as NSString).lastPathComponent
        }
        panel.beginSheetModal(for: window) { [weak self] response in
            onMainThread {
                guard let self, response == .OK, let path = panel.url?.path else { return }
                self.perform(.saveAs(path: path))
            }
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

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)): return session.document.canUndo
        case #selector(redo(_:)): return session.document.canRedo
		case #selector(cut(_:)), #selector(copy(_:)), #selector(delete(_:)): return editor.selection != nil
        case #selector(toggleOverwrite(_:)): item.state = editor.overwrite ? .on : .off
        case #selector(toggleHex(_:)): item.state = editor.mode == .hex ? .on : .off
        case #selector(switchHexColumn(_:)): return editor.mode == .hex
        case #selector(toggleInvisibles(_:)): item.state = editor.showInvisibles ? .on : .off
        case #selector(toggleLineNumbers(_:)): item.state = editor.showLineNumbers ? .on : .off
		case #selector(toggleEndMarks(_:)): item.state = editor.showEndMarks ? .on : .off
        case #selector(chooseWrap(_:)): item.state = WrapMode.allCases[item.tag] == editor.wrap ? .on : .off
        case #selector(chooseEncoding(_:)):
            item.state = TextEncoding.allCases[item.tag] == editor.encoding ? .on : .off
		case #selector(chooseMarkdownMode(_:)):
			item.state = isMarkdown && MarkdownSplitPanel.Mode.allCases[item.tag] == split.mode ? .on : .off
			return isMarkdown
        case #selector(toggleSafeSave(_:)): item.state = session.saveMode == .safeRewrite ? .on : .off
        case #selector(toggleLock(_:)): item.state = session.document.isLocked ? .on : .off
        case #selector(chooseWrapColumn(_:)):
            item.state = editor.wrapColumn == nil ? .off : .on
            item.title = "Wrap at Column" + (editor.wrapColumn.map { " \($0)" } ?? "") + "…"
            return editor.mode == .text
        case #selector(chooseBufferScreens(_:)):
            item.title = "Screens Kept Ready (\(editor.bufferScreens))…"
        case #selector(toggleMemoryAlways(_:)): item.state = session.document.options.memory == .always ? .on : .off
        case #selector(toggleMemoryNever(_:)): item.state = session.document.options.memory == .never ? .on : .off
        case #selector(chooseMemoryLimit(_:)):
            item.state = session.document.options.memory == .automatic ? .on : .off
            item.title = "Largest File Read into Memory (\(LaunchOptions.sizeText(session.document.options.memoryLimit)))…"
        case #selector(toggleSyntaxColours(_:)): item.state = editor.usesSyntaxColours ? .on : .off
        case #selector(toggleJournal(_:)): item.state = session.document.isJournaling ? .on : .off
		case #selector(toggleIgnoreCase(_:)): item.state = session.ignoresCase ? .on : .off
		case #selector(toggleRegex(_:)): item.state = session.searchSyntax == .regularExpression ? .on : .off
        case #selector(goToLine(_:)), #selector(goToColumn(_:)), #selector(indentLines(_:)), #selector(outdentLines(_:)): return editor.mode == .text
        default: break
        }
        return true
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
