import AppKit
import RawEditCore
import RawEditEditor
import RawEditSession

/// One window showing one document: connects the session (what happens) with the
/// grid view, the scroll bar, the status bar and the system's dialogs.
@MainActor
final class DocumentWindowController: NSObject, NSWindowDelegate, GridViewDelegate, NSMenuItemValidation {
    let session: Session
    let window: NSWindow
    let gridView: GridView
    private var renderer: FrameRenderer
    private let scroller = NSScroller(frame: NSRect(x: 0, y: 0, width: 16, height: 200))
    let statusBar = StatusBarView()
    private var tickTimer: Timer?
    private var blinkTimer: Timer?
    /// The question that a sheet has been put up for.
    private var presentedInteraction = 0
    private var closeRequested = false
    private var isClosed = false

    var onClose: ((DocumentWindowController) -> Void)?
    /// A close that was asked for through `requestClose` has been settled.
    var onCloseRequestEnded: ((_ closed: Bool) -> Void)?
    var onOpenFiles: (([String]) -> Void)?
    /// Line numbers are switched for every window at once.
    var onToggleLineNumbers: (() -> Void)?
    /// The memory options of this window's document were changed (they are the app's).
    var onMemoryChanged: ((DocumentWindowController) -> Void)?
    var onShowHelp: (() -> Void)?

    /// Bytes copied here are kept on the pasteboard exactly, besides their text.
    private static let rawType = NSPasteboard.PasteboardType("org.rawedit.bytes")

    private var editor: Editor { session.editor }

    init(session: Session, fontSize: CGFloat) {
        self.session = session
        renderer = CoreTextRenderer(fontSize: fontSize)
        gridView = GridView(renderer: renderer)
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
        scroller.scrollerStyle = .legacy
        scroller.target = self
        scroller.action = #selector(scrolled(_:))
        for view in [gridView, scroller, statusBar] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            statusBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: StatusBarView.height),
            scroller.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroller.topAnchor.constraint(equalTo: content.topAnchor),
            scroller.bottomAnchor.constraint(equalTo: statusBar.topAnchor),
            scroller.widthAnchor.constraint(
                equalToConstant: NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)),
            gridView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 4),
            gridView.topAnchor.constraint(equalTo: content.topAnchor, constant: 2),
            gridView.trailingAnchor.constraint(equalTo: scroller.leadingAnchor),
            gridView.bottomAnchor.constraint(equalTo: statusBar.topAnchor),
        ])
        gridView.delegate = self
        statusBar.onClick = { [weak self] field in
            switch field {
            case .line: self?.perform(.goToLine)
            case .column: self?.perform(.goToColumn)
            case .offset: self?.perform(.goToByte)
            case .percent: self?.perform(.goToPercent)
            }
        }

        // The save panel asks about replacing a file itself.
        session.confirmsOverwrite = false
        session.wake = { [weak self] in
            Task { @MainActor in self?.backgroundWorkArrived() }
        }
        session.copyToSystemClipboard = { [weak self] bytes in self?.copyToPasteboard(bytes) }
        session.showProgress = { [weak self] text in self?.showProgress(text) }
        session.start()

        let tick = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(tick, forMode: .common)
        tickTimer = tick
        let blink = Timer(timeInterval: 0.55, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.blink() }
        }
        RunLoop.main.add(blink, forMode: .common)
        blinkTimer = blink

        window.layoutIfNeeded()
        window.makeFirstResponder(gridView)
        refresh()
    }

    // MARK: Showing the document

    /// Brings everything on screen in line with the session.
    func refresh(syncScroller: Bool = true) {
        guard !isClosed else { return }
        noteMemoryOptions()
        let size = gridView.gridSize
        editor.resize(columns: size.columns, rows: size.rows)
        // The status first: counting the line's characters can settle an estimate that
        // the view is positioned by.
        let status = session.statusInfo()
        let isActive = window.isKeyWindow && window.firstResponder === gridView
        do {
            let frame = try editor.render()
            renderer.isCursorVisible = true
            renderer.show(frame, cursor: editor.overwrite ? .block : .bar, isActive: isActive)
        } catch {
            session.message = "Error: \(error)"
        }
        var text = session.message
        if case .busy(_, let busy) = session.interaction { text = busy }
        statusBar.update(status, text: text)
        if syncScroller { updateScroller() }

        window.title = status.fileName ?? "Untitled"
        window.subtitle = session.document.path.map { ($0 as NSString).deletingLastPathComponent } ?? ""
        window.representedURL = session.document.path.map { URL(fileURLWithPath: $0) }
        window.isDocumentEdited = status.isModified

        presentInteraction()
        session.scheduleBackgroundWork()

        if session.isFinished {
            close()
        } else if closeRequested, case .none = session.interaction {
            // The question about unsaved changes was cancelled, or saving did not work.
            closeRequested = false
            onCloseRequestEnded?(false)
        }
    }

    private func updateScroller() {
        let count = session.document.count
        let top = editor.topOffset
        let visible = max(editor.visibleEnd - top, 1)
        guard count > 0, !(top == 0 && editor.visibleEnd >= count) else {
            scroller.isEnabled = false
            scroller.knobProportion = 1
            scroller.doubleValue = 0
            return
        }
        scroller.isEnabled = true
        scroller.knobProportion = CGFloat(min(max(Double(visible) / Double(count), 0.02), 1))
        scroller.doubleValue = count > visible ? min(Double(top) / Double(count - visible), 1) : 0
    }

    @objc private func scrolled(_ sender: NSScroller) {
        let rows = max(gridView.gridSize.rows - 1, 1)
        switch sender.hitPart {
        case .knob, .knobSlot:
            let count = session.document.count
            let visible = max(editor.visibleEnd - editor.topOffset, 1)
            session.perform(.scrollTo(offset: Int(sender.doubleValue * Double(max(count - visible, 0)))))
            // The knob stays where the user holds it.
            refresh(syncScroller: false)
        case .decrementPage: perform(.scrollRows(-rows))
        case .incrementPage: perform(.scrollRows(rows))
        case .decrementLine: perform(.scrollRows(-1))
        case .incrementLine: perform(.scrollRows(1))
        default: break
        }
    }

    func setFontSize(_ size: CGFloat) {
        renderer.fontSize = size
        refresh()
    }

    /// Exchanges what draws the grid (for another `FrameRenderer`, such as a Metal one).
    func setRenderer(_ new: FrameRenderer) {
        renderer = new
        gridView.renderer = new
        refresh()
    }

    private func showProgress(_ text: String) {
        statusBar.update(session.statusInfo(), text: text)
        window.displayIfNeeded()
    }

    // MARK: Events

    func perform(_ command: Command) {
        if case .toggleLineNumbers = command, case .none = session.interaction, let onToggleLineNumbers {
            onToggleLineNumbers()
            return
        }
        if case .busy = session.interaction {
            // Only Esc gets through while something slow is running.
            if case .escape = command { session.cancelBusy() }
        } else {
            session.perform(command)
        }
        refresh()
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

    private func backgroundWorkArrived() {
        guard !isClosed else { return }
        if session.drain() {
            refresh()
        } else {
            session.scheduleBackgroundWork()
        }
    }

    private func tick() {
        guard !isClosed else { return }
        if session.tick() { refresh() }
    }

    private func blink() {
        guard !isClosed, window.isKeyWindow, window.firstResponder === gridView else { return }
        renderer.isCursorVisible.toggle()
    }

    func gridView(_ view: GridView, perform command: Command) { perform(command) }
    func gridViewDidResize(_ view: GridView) { refresh() }
    func gridViewFocusChanged(_ view: GridView) {
        // Asked while the first responder is changing: look again when it has.
        Task { @MainActor in self.refresh() }
    }
    func gridView(_ view: GridView, openFiles paths: [String]) { onOpenFiles?(paths) }
    func gridViewShowHelp(_ view: GridView) { onShowHelp?() }
    func gridViewPaste(_ view: GridView) { pasteFromPasteboard() }

    func windowDidBecomeKey(_ notification: Notification) { refresh() }
    func windowDidResignKey(_ notification: Notification) { refresh() }

    // MARK: Questions

    private func presentInteraction() {
        switch session.interaction {
        case .none, .busy:
            return
        case .prompt(let prompt):
            guard prompt.id != presentedInteraction else { return }
            presentedInteraction = prompt.id
            if prompt.kind == .savePath { askForSavePath() } else { askForText(prompt) }
        case .choice(let choice):
            guard choice.id != presentedInteraction else { return }
            presentedInteraction = choice.id
            askToChoose(choice)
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
            MainActor.assumeIsolated {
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
        let usual = ["save and quit": "Save", "discard": "Don't Save", "go": "Continue"]
        for (index, option) in choice.options.enumerated() {
            let title = usual[option.title] ?? option.title.prefix(1).uppercased() + option.title.dropFirst()
            let button = alert.addButton(withTitle: title)
            // The last answer is always the one that changes nothing: Esc picks it.
            if index == choice.options.count - 1 { button.keyEquivalent = "\u{1B}" }
        }
        let keys = choice.options.map { $0.key }
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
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
            MainActor.assumeIsolated {
                guard let self else { return }
                self.session.answer(prompt: response == .OK ? panel.url?.path : nil)
                self.afterAnswer()
            }
        }
    }

    // MARK: Pasteboard

    private func copyToPasteboard(_ bytes: [UInt8]) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(editor.encoding.string(from: bytes), forType: .string)
        pasteboard.setData(Data(bytes), forType: DocumentWindowController.rawType)
    }

    private func pasteFromPasteboard() {
        let pasteboard = NSPasteboard.general
        let text = pasteboard.string(forType: .string)
        if let raw = pasteboard.data(forType: DocumentWindowController.rawType) {
            // Copied in this app: the bytes themselves, whatever the encoding makes of them.
            // (Except into the hex column, where text is read as hex digits.)
            if editor.mode == .hex, editor.hexPane == .hex, let text, editor.pattern(from: text) != nil,
                text.unicodeScalars.allSatisfy({ $0 == " " || $0.properties.isASCIIHexDigit })
            {
                perform(.paste(bytes: Array(text.utf8)))
            } else {
                perform(.pasteRaw(bytes: [UInt8](raw)))
            }
        } else if let text {
            if editor.mode == .hex, editor.hexPane == .hex {
                perform(.paste(bytes: Array(text.utf8)))
            } else {
                perform(.paste(bytes: editor.encoding.encode(text)))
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
            MainActor.assumeIsolated {
                guard let self, response == .OK, let path = panel.url?.path else { return }
                self.perform(.saveAs(path: path))
            }
        }
    }

    @objc func undo(_ sender: Any?) { perform(.undo) }
    @objc func redo(_ sender: Any?) { perform(.redo) }
    @objc func cut(_ sender: Any?) { perform(.cut) }
    @objc func copy(_ sender: Any?) { perform(.copy) }
    @objc func paste(_ sender: Any?) { pasteFromPasteboard() }
    @objc func selectAll(_ sender: Any?) { perform(.selectAll) }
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
        case #selector(cut(_:)), #selector(copy(_:)): return editor.selection != nil
        case #selector(toggleOverwrite(_:)): item.state = editor.overwrite ? .on : .off
        case #selector(toggleHex(_:)): item.state = editor.mode == .hex ? .on : .off
        case #selector(switchHexColumn(_:)): return editor.mode == .hex
        case #selector(toggleInvisibles(_:)): item.state = editor.showInvisibles ? .on : .off
        case #selector(toggleLineNumbers(_:)): item.state = editor.showLineNumbers ? .on : .off
        case #selector(chooseWrap(_:)): item.state = WrapMode.allCases[item.tag] == editor.wrap ? .on : .off
        case #selector(chooseEncoding(_:)):
            item.state = TextEncoding.allCases[item.tag] == editor.encoding ? .on : .off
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
        case #selector(goToLine(_:)), #selector(goToColumn(_:)): return editor.mode == .text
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
        tickTimer?.invalidate()
        blinkTimer?.invalidate()
        session.wake = {}
        window.delegate = nil
        window.close()
        let requested = closeRequested
        closeRequested = false
        onClose?(self)
        if requested { onCloseRequestEnded?(true) }
    }
}
