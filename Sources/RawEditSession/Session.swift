import Foundation
import RawEditCore
import RawEditEditor

public func humanSize(_ bytes: Int) -> String {
    let units = ["B", "KB", "MB", "GB", "TB"]
    var value = Double(bytes)
    var unit = 0
    while value >= 1024, unit < units.count - 1 {
        value /= 1024
        unit += 1
    }
    return unit == 0 ? "\(bytes) B" : String(format: "%.1f %@", value, units[unit])
}

/// Something the user asked for. Front ends turn keys, menu items and mouse
/// events into commands; what a command does is the same everywhere.
public enum Command {
    // Cursor and view
    case move(Editor.Movement, extend: Bool = false)
    /// Moves by a fraction of the document's size (0.01 = 1%).
    case jump(byFraction: Double, extend: Bool = false)
    case scrollRows(Int)
    case scrollColumns(Int)
    /// Puts the view at this byte offset (scroll bar).
    case scrollTo(offset: Int)
    /// A click (or, with `extend`, a drag or shift-click) at a cell of the editor's frame.
    case click(column: Int, row: Int, extend: Bool = false)

    // Editing
    case insert(text: String)
    /// Text from outside (the system clipboard, a terminal paste). In the hex column
    /// of the hex view it is read as hex digits.
    case paste(bytes: [UInt8])
    /// Bytes to put in exactly as they are.
    case pasteRaw(bytes: [UInt8])
    case newline
    case tab
    case deleteBackward
    case deleteForward
    case toggleOverwrite
    case escape
    case undo
    case redo
    case selectAll
    case copy
    case cut
    /// Inserts what `copy` or `cut` last took (the editor's own clipboard).
    case pasteClipboard
    /// Selecting with plain movement keys (for terminals that do not report Shift).
    case toggleSelecting

    // File
    case save
    case saveAs(path: String)
    /// Close this document; asks first if there are unsaved changes.
    case quit

    // Search
    case find
    case replace
    case findNext
    case findPrevious

    // Go to
    case goTo
    case goToByte
    case goToLine
    case goToColumn
    case goToPercent

    // View
    case toggleHex
    case toggleInvisibles
    /// The column of line numbers in the text view, on or off.
    case toggleLineNumbers
    case nextWrap
    case setWrap(WrapMode)
    case nextEncoding
    case setEncoding(TextEncoding)

    // Options (what the command line can also set)
    /// Asks for the column to wrap at (nothing = the window's width).
    case wrapColumn
    /// Asks how many screens of text to keep ready around the view.
    case bufferScreens
    /// The exclusive lock on the file, taken or given up.
    case toggleLock
    /// Whether saves that have to move data write a new copy instead.
    case toggleSafeSave
    /// Every file is read into memory, or back to deciding by size.
    case toggleMemoryAlways
    /// No file is read into memory, or back to deciding by size.
    case toggleMemoryNever
    /// Asks for the largest file that is read into memory.
    case memoryLimit
    /// Syntax colours in the text view, on or off.
    case toggleSyntaxColours
    /// The edit journal (every edit written beside the file at once), on or off.
    case toggleJournal
}

/// One open document and everything that happens to it, independent of how it is
/// shown: commands, questions to the user, background work, saving, changes made
/// by other programs. A front end (terminal, macOS, ...) shows `editor.render()`,
/// the status and the current `interaction`, and passes on what the user does.
///
/// Not thread-safe: use it from one thread. Background work reports back through
/// `wake`, after which that thread calls `drain()`.
public final class Session {
    public struct Option: Sendable {
        /// The key that picks it (lowercase).
        public let key: Character
        public let title: String
    }

    public enum PromptKind: Sendable {
        case text
        /// A file to save to.
        case savePath
    }

    /// A line of text is wanted from the user.
    public struct Prompt {
        public let id: Int
        public let label: String
        /// Shown at first; the first typed character replaces it.
        public let suggestion: String
        public let kind: PromptKind
        fileprivate let done: (String?) -> Void
    }

    /// One of a few answers is wanted.
    public struct Choice {
        public let id: Int
        public let text: String
        public let options: [Option]
        fileprivate let done: (Character) -> Void
    }

    /// What the user has to deal with before anything else.
    public enum Interaction {
        case none
        case prompt(Prompt)
        case choice(Choice)
        /// Something slow is running and can be cancelled.
        case busy(id: Int, text: String)
    }

    /// What a status line shows, besides the message.
    public struct StatusInfo {
        /// Nil for a document that has no file yet.
        public var fileName: String?
        public var isModified: Bool
        public var size: Int
        public var mode: Editor.Mode
        public var overwrite: Bool
        public var encoding: TextEncoding
        public var wrap: WrapMode
        public var isLocked: Bool
        /// The content is held in memory; the file on disk is not read any more.
        public var isInMemory: Bool
        public var isSelecting: Bool
        /// Edits are meant to go to a journal beside the file.
        public var isJournaling: Bool
        /// Why they do not, although they are meant to; nil when all is well.
        public var journalProblem: String?
        /// Nil if it could not be worked out (a read error).
        public var position: Editor.Status?
    }

    public let document: Document
    public let editor: Editor
    public var saveMode: SaveMode

    // What the front end provides.

    /// Called from any thread when results are waiting: have `drain()` called on the session's thread.
    public var wake: @Sendable () -> Void = {}
    /// Puts copied bytes on the system clipboard.
    public var copyToSystemClipboard: ([UInt8]) -> Void = { _ in }
    /// Shows progress of a save, which runs on the session's thread.
    public var showProgress: (String) -> Void = { _ in }
    /// "Save as" asks before replacing an existing file. Off where the front end's
    /// own file dialog has asked already.
    public var confirmsOverwrite = true

    public private(set) var interaction: Interaction = .none
    /// Shown until the next command.
    public var message = ""
    /// The document was closed by the user.
    public private(set) var isFinished = false
    public private(set) var isSelecting = false

    private let mailbox = Mailbox<Note>()
    private var lastFindText = ""
    private var lastPattern: [UInt8]?
    /// Set while an interactive replace is going on.
    private var replacement: [UInt8]?
    private var jobID = 0
    private var busyCancel: CancelFlag?
    private var interactionID = 0
    private var prefetching = false
    private var measuring = false
    private var runningIndexer: LineIndexer?
    private var warnedAboutExternalChange = false
    /// The journal problem the user has been told about.
    private var reportedJournalProblem: String?
    /// Last bytes of the file as we know it, to tell "appended to" from "rewritten".
    private var tailSample: (range: Range<Int>, bytes: [UInt8])?
    /// The line asked for when starting, until the line index has got there or the
    /// user does something else.
    private var pendingLine: Int?

    /// Saves that move or rewrite more than this ask first.
    static let bigSave = 256 << 20

    public init(document: Document, editor: Editor, saveMode: SaveMode = .inPlace, startLine: Int? = nil) {
        self.document = document
        self.editor = editor
        self.saveMode = saveMode
        pendingLine = startLine.flatMap { $0 > 0 ? $0 : nil }
    }

    /// Starts the background work. Call once, after setting `wake`.
    public func start() {
        startIndexer()
        rememberTail()
        goToPendingLine()
        askAboutFoundJournal()
    }

    // MARK: Edit journal

    /// A journal that an earlier run left behind: the user decides before anything
    /// else happens. Escape closes the document and leaves the journal where it is.
    private func askAboutFoundJournal() {
        guard let found = document.foundJournal else {
            _ = noteJournalProblem()
            return
        }
        pendingLine = nil
        switch found {
        case .edits(let count, let lastChange):
            var when = ""
            if let lastChange {
                let format = DateFormatter()
                format.dateFormat = "yyyy-MM-dd HH:mm"
                when = " from " + format.string(from: lastChange)
            }
            choose(
                "Not closed properly last time: \(count) unsaved edit\(count == 1 ? "" : "s")\(when).",
                [("r", "restore"), ("d", "discard"), ("c", "close")]
            ) { [self] answer in
                switch answer {
                case "r":
                    do {
                        let restored = try document.restoreFoundJournal()
                        try editor.reveal()
                        message = restored.complete
                            ? "Restored \(restored.edits) unsaved edits (undo takes them back; the file is not saved yet)"
                            : "The journal was damaged at its end: restored the \(restored.edits) edits before that"
                    } catch {
                        message = "Could not restore: \(error)"
                    }
                case "d":
                    document.discardFoundJournal()
                    message = "The unsaved edits of the earlier run were discarded"
                default:
                    finish()
                }
            }
        case .interruptedSave:
            choose(
                "A save of this file was interrupted.",
                [("f", "finish it from the journal"), ("c", "close")]
            ) { [self] answer in
                guard answer == "f" else {
                    finish()
                    return
                }
                do {
                    try document.finishInterruptedSave(progress: progressReporter())
                    try editor.reveal()
                    warnedAboutExternalChange = false
                    rememberTail()
                    startIndexer()
                    message = "The interrupted save was finished: the file is as it was saved"
                } catch {
                    message = "Could not finish the save: \(error)"
                    // The journal is still there and still undecided.
                    if document.foundJournal != nil { askAboutFoundJournal() }
                }
            }
        case .unusable(let reason):
            choose(
                "The edit journal found cannot be used: \(reason).",
                [("d", "delete it"), ("c", "close")]
            ) { [self] answer in
                if answer == "d" {
                    document.discardFoundJournal()
                    message = "The journal was deleted"
                } else {
                    finish()
                }
            }
        }
    }

    /// Tells the user, once, when edits stop being journaled. Returns true if it did.
    private func noteJournalProblem() -> Bool {
        let problem = document.journalProblem
        guard problem != reportedJournalProblem else { return false }
        reportedJournalProblem = problem
        guard let problem else { return false }
        message = "Warning: edits are not journaled: \(problem)"
        return true
    }

    /// The document is closed: an orderly end needs no journal.
    private func finish() {
        document.closeJournal()
        isFinished = true
    }

    // MARK: Background work

    /// Runs `work` on a thread of its own; what it posts arrives through `drain()`.
    private func background(_ work: @escaping @Sendable (_ post: @escaping @Sendable (Note) -> Void) -> Void) {
        let mailbox = self.mailbox
        let wake = self.wake
        Thread.detachNewThread {
            work { note in
                mailbox.post(note)
                wake()
            }
        }
    }

    private func startIndexer() {
        let indexer = document.lineIndexer
        guard indexer !== runningIndexer, !indexer.isComplete else { return }
        runningIndexer = indexer
        background { post in
            var last = Date.distantPast
            _ = try? indexer.run { _, _ in
                // Refresh the status a few times per second while indexing.
                if Date().timeIntervalSince(last) > 0.25 {
                    last = Date()
                    post(.indexProgress)
                }
            }
            post(.indexProgress)
        }
    }

    /// Goes to the line given at the start as soon as the line index knows where it
    /// is, without holding up the start for a file of any size.
    private func goToPendingLine() {
        guard let line = pendingLine else { return }
        do {
            if try editor.goTo(line: line) {
                pendingLine = nil
                message = ""
            } else if document.lineIndexer.isComplete {
                pendingLine = nil
                try goTo(line: line)  // says that there is no such line
            } else {
                let indexer = document.lineIndexer
                let percent = indexer.totalBytes > 0 ? indexer.indexedBytes * 100 / indexer.totalBytes : 0
                message = "Line \(line): waiting for the line index (\(percent)%); any key cancels"
            }
        } catch {
            pendingLine = nil
            message = "Error: \(error)"
        }
    }

    private func cancelPendingLine() {
        guard pendingLine != nil else { return }
        pendingLine = nil
        message = ""
    }

    /// Keeps rows around the visible part laid out, and the columns of very long
    /// unwrapped lines measured, in the background. Call after handling events.
    public func scheduleBackgroundWork() {
        guard case .none = interaction else { return }
        if !prefetching, let job = editor.prefetchJob() {
            prefetching = true
            background { post in post(.prefetched(try? job.run())) }
        }
        if !measuring, let job = editor.columnJob() {
            measuring = true
            background { post in post(.measured(try? job.run())) }
        }
    }

    private func beginBusy(_ text: String) -> (id: Int, cancel: CancelFlag) {
        jobID += 1
        interactionID += 1
        let cancel = CancelFlag()
        busyCancel = cancel
        interaction = .busy(id: interactionID, text: text)
        return (jobID, cancel)
    }

    private func startSearch(backward: Bool, wraps: Bool = true) {
        guard let pattern = lastPattern else {
            message = "Nothing to search for yet"
            return
        }
        let job = editor.searchJob(pattern: pattern, backward: backward, wraps: wraps)
        let (id, cancel) = beginBusy("Searching… (Esc cancels)")
        background { post in
            do {
                let found = try job.run(isCancelled: { cancel.isSet })
                post(.found(id: id, range: found, version: job.version))
            } catch {
                post(.failed(id: id, text: "\(error)"))
            }
        }
    }

    private func startReplaceAll() {
        guard let pattern = lastPattern else { return }
        let job = editor.findAllJob(pattern: pattern)
        let (id, cancel) = beginBusy("Finding all occurrences… (Esc cancels)")
        background { post in
            do {
                let ranges = try job.run(isCancelled: { cancel.isSet })
                post(.foundAll(id: id, ranges: ranges, version: job.version))
            } catch {
                post(.failed(id: id, text: "\(error)"))
            }
        }
    }

    /// Stops the search (or other slow work) that `interaction` shows as busy.
    public func cancelBusy() {
        guard case .busy = interaction else { return }
        busyCancel?.set()
        busyCancel = nil
        jobID += 1
        replacement = nil
        interaction = .none
        message = "Cancelled"
    }

    private var isBusy: Bool {
        if case .busy = interaction { return true }
        return false
    }

    /// Takes over what background work has finished. Returns true if what is shown changed.
    @discardableResult
    public func drain() -> Bool {
        var changed = false
        for note in mailbox.drain() { changed = handle(note) || changed }
        return changed
    }

    private func handle(_ note: Note) -> Bool {
        switch note {
        case .prefetched(let result):
            prefetching = false
            if let result { editor.apply(result) }
            return false
        case .measured(let result):
            measuring = false
            return result.map { editor.apply($0) } ?? false
        case .indexProgress:
            goToPendingLine()
            return true
        case .failed(let id, let text):
            guard id == jobID else { return false }
            interaction = .none
            replacement = nil
            message = "Error: \(text)"
            return true
        case .found(let id, let range, let version):
            guard id == jobID, isBusy else { return false }
            interaction = .none
            do {
                if let range, try editor.show(match: range, version: version) {
                    if replacement != nil {
                        askReplace()
                    } else {
                        message = ""
                    }
                } else {
                    message = replacement != nil ? "No more occurrences" : "Not found"
                    replacement = nil
                }
            } catch {
                message = "Error: \(error)"
            }
            return true
        case .foundAll(let id, let ranges, let version):
            guard id == jobID, isBusy else { return false }
            interaction = .none
            let bytes = replacement ?? []
            replacement = nil
            do {
                if ranges.isEmpty {
                    message = "Not found"
                } else if try editor.replaceAll(ranges, with: bytes, version: version) {
                    message = "Replaced \(ranges.count) occurrences (undo takes all of them back)"
                } else {
                    message = "The document changed meanwhile; nothing replaced"
                }
            } catch {
                message = "Error: \(error)"
            }
            return true
        }
    }

    // MARK: Changes made by other programs

    private func rememberTail() {
        let count = document.count
        let range = max(0, count - 64)..<count
        tailSample = (try? document.bytes(in: range)).map { (range, $0) }
    }

    /// Call about once a second: notices when another program changed the file.
    /// Returns true if what is shown changed.
    public func tick() -> Bool {
        document.syncJournal()
        if case .none = interaction, message.isEmpty, noteJournalProblem() { return true }
        guard document.path != nil, document.hasChangedOnDisk() else { return false }
        // Nothing to reload when the file is gone; what is open stays as it is.
        let removed = document.sizeOnDisk() == nil
        if document.isModified || removed {
            guard !warnedAboutExternalChange else { return false }
            warnedAboutExternalChange = true
            message =
                removed
                ? "Warning: this file was removed from disk (saving writes it again)"
                : "Warning: another program changed this file on disk"
            return true
        }
        guard case .none = interaction else { return false }
        do {
            let wasAtEnd = editor.cursor == document.count
            // Only growth with an unchanged old tail is treated as "appended" (keeps the line index).
            var appended = false
            if let sample = tailSample, let size = document.sizeOnDisk(), size >= document.count,
                let path = document.path, let fresh = try? FileSource(path: path),
                sample.range.upperBound <= fresh.count, (try? fresh.bytes(in: sample.range)) == sample.bytes
            {
                appended = true
            }
            try document.reloadFromDisk(assumeAppendOnly: appended)
            if wasAtEnd { try editor.goTo(offset: document.count) } else { try editor.reveal() }
            // What was reloaded may begin with another `#!` line.
            editor.chooseLanguage(forPath: document.path)
            message = appended ? "File grew on disk: reloaded" : "File changed on disk: reloaded"
            warnedAboutExternalChange = false
            rememberTail()
            startIndexer()
        } catch {
            message = "Reload failed: \(error)"
        }
        return true
    }

    // MARK: Questions

    private func ask(
        _ label: String, suggestion: String = "", kind: PromptKind = .text, done: @escaping (String?) -> Void
    ) {
        interactionID += 1
        interaction = .prompt(Prompt(id: interactionID, label: label, suggestion: suggestion, kind: kind, done: done))
    }

    private func choose(_ text: String, _ options: [(Character, String)], done: @escaping (Character) -> Void) {
        interactionID += 1
        interaction = .choice(Choice(
            id: interactionID, text: text, options: options.map { Option(key: $0.0, title: $0.1) }, done: done))
    }

    /// The user's answer to the prompt that `interaction` shows; nil if they cancelled.
    public func answer(prompt text: String?) {
        guard case .prompt(let prompt) = interaction else { return }
        cancelPendingLine()
        interaction = .none
        prompt.done(text)
    }

    /// The user's answer to the choice that `interaction` shows; nil if they
    /// cancelled. A key that is not one of the options is ignored.
    public func answer(choice key: Character?) {
        guard case .choice(let choice) = interaction else { return }
        if let key, !choice.options.contains(where: { $0.key == key }) { return }
        cancelPendingLine()
        interaction = .none
        choice.done(key ?? "\u{1B}")
    }

    // MARK: Commands

    /// Carries out a command. Ignored while a question is open or something is busy.
    public func perform(_ command: Command) {
        cancelPendingLine()
        guard case .none = interaction else { return }
        message = ""
        do {
            try run(command)
        } catch {
            message = "Error: \(error)"
        }
        if let notice = editor.notice {
            message = notice
            editor.notice = nil
        }
        if message.isEmpty { _ = noteJournalProblem() }
    }

    private func run(_ command: Command) throws {
        switch command {
        case .move(let movement, let extend):
            try editor.move(movement, extend: extend || isSelecting)
        case .jump(let fraction, let extend):
            try editor.jump(byFraction: fraction, extend: extend || isSelecting)
        case .scrollRows(let rows):
            try editor.scroll(rows: rows)
        case .scrollColumns(let columns):
            editor.scroll(columns: columns)
        case .scrollTo(let offset):
            let count = document.count
            try editor.scroll(toFraction: count == 0 ? 0 : Double(offset) / Double(count))
        case .click(let column, let row, let extend):
            try editor.click(column: column, row: row, extend: extend)

        case .insert(let text):
            isSelecting = false
            try editor.insert(text: text)
        case .paste(let bytes):
            if editor.mode == .hex, editor.hexPane == .hex {
                try editor.insert(text: String(decoding: bytes, as: UTF8.self).filter { !$0.isWhitespace })
            } else {
                try editor.insert(bytes: bytes)
            }
        case .pasteRaw(let bytes):
            try editor.insert(bytes: bytes)
        case .newline:
            isSelecting = false
            if editor.mode == .text { try editor.insert(text: "\n") } else { try editor.move(.down) }
        case .tab:
            if editor.mode == .hex {
                editor.hexPane = editor.hexPane == .hex ? .ascii : .hex
            } else {
                try editor.insert(text: "\t")
            }
        case .deleteBackward:
            isSelecting = false
            try editor.deleteBackward()
        case .deleteForward:
            isSelecting = false
            try editor.deleteForward()
        case .toggleOverwrite:
            editor.overwrite.toggle()
        case .escape:
            isSelecting = false
            editor.clearSelection()
        case .undo:
            if try !editor.undo() { message = "Nothing to undo" }
        case .redo:
            if try !editor.redo() { message = "Nothing to redo" }
        case .selectAll:
            editor.selectAll()
        case .copy:
            if let bytes = try editor.copy() {
                copyToSystemClipboard(bytes)
                message = "Copied \(bytes.count) bytes"
            }
        case .cut:
            if let bytes = try editor.copy() { copyToSystemClipboard(bytes) }
            try editor.cut()
        case .pasteClipboard:
            try editor.paste()
        case .toggleSelecting:
            isSelecting.toggle()
            message = isSelecting ? "Selecting: move the cursor, Esc ends" : ""
            if !isSelecting { editor.clearSelection() }

        case .save: save()
        case .saveAs(let path): saveAs(path)
        case .quit: quit()

        case .find: promptFind(thenReplace: false)
        case .replace: promptFind(thenReplace: true)
        case .findNext: startSearch(backward: false)
        case .findPrevious: startSearch(backward: true)

        case .goTo: promptGoTo()
        case .goToByte: promptGoToByte()
        case .goToLine: promptGoToLine()
        case .goToColumn: promptGoToColumn()
        case .goToPercent: promptGoToPercent()

        case .toggleHex:
            try editor.setMode(editor.mode == .text ? .hex : .text)
            // Hex editing starts in overwrite mode so the file length is not changed by accident.
            editor.overwrite = editor.mode == .hex
        case .toggleInvisibles:
            editor.showInvisibles.toggle()
            message = "Hex view: control characters shown as " + (editor.showInvisibles ? "signs" : "dots")
        case .toggleLineNumbers:
            editor.showLineNumbers.toggle()
            try editor.reveal()
            message = "Line numbers: " + (editor.showLineNumbers ? "on" : "off")
        case .nextWrap:
            let modes = WrapMode.allCases
            try setWrap(modes[(modes.firstIndex(of: editor.wrap)! + 1) % modes.count])
        case .setWrap(let mode):
            try setWrap(mode)
        case .nextEncoding:
            let all = TextEncoding.allCases
            try setEncoding(all[(all.firstIndex(of: editor.encoding)! + 1) % all.count])
        case .setEncoding(let encoding):
            try setEncoding(encoding)

        case .wrapColumn: promptWrapColumn()
        case .bufferScreens: promptBufferScreens()
        case .toggleLock:
            do {
                try document.setLocked(!document.isLocked)
                message = document.isLocked
                    ? "The file is locked while it is open" : "The file is no longer locked"
            } catch {
                message = "Cannot lock: \(error)"
            }
        case .toggleSafeSave:
            saveMode = saveMode == .inPlace ? .safeRewrite : .inPlace
            message = saveMode == .safeRewrite
                ? "Saves that have to move data write a new copy of the file"
                : "Saves that have to move data shift it inside the file"
        case .toggleMemoryAlways:
            document.setMemory(document.options.memory == .always ? .automatic : .always)
            message = memoryNotice
        case .toggleMemoryNever:
            document.setMemory(document.options.memory == .never ? .automatic : .never)
            message = memoryNotice
        case .memoryLimit: promptMemoryLimit()
        case .toggleSyntaxColours:
            editor.usesSyntaxColours.toggle()
            editor.chooseLanguage(forPath: document.path)
            message = "Syntax colours: " + (editor.usesSyntaxColours ? "on" : "off")
        case .toggleJournal:
            document.setJournaling(!document.isJournaling)
            reportedJournalProblem = nil
            if document.isJournaling {
                if !noteJournalProblem() {
                    message = "Edit journal: on (unsaved edits survive a crash; an interrupted save can be finished)"
                }
            } else {
                message = "Edit journal: off (a crash loses unsaved edits; an interrupted save in place damages the file)"
            }
        }
    }

    /// True when a save in place would be announced in the journal first.
    private var savesAreProtected: Bool { document.isJournaling && document.journalProblem == nil }

    /// What the memory options say now, and that the open document is not touched:
    /// they count when a file is opened or reloaded.
    public var memoryNotice: String {
        let what: String
        switch document.options.memory {
        case .always: what = "every file is read into memory"
        case .never: what = "no file is read into memory"
        case .automatic: what = "files up to \(LaunchOptions.sizeText(document.options.memoryLimit)) are read into memory"
        }
        return "Memory: \(what), from the next one opened or reloaded (this one stays as it is)"
    }

    private func promptMemoryLimit() {
        ask(
            "Largest file read into memory (bytes, or with K, M, G; 0 = none): ",
            suggestion: LaunchOptions.sizeText(document.options.memoryLimit)
        ) { [self] answer in
            guard let text = answer?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return }
            guard let size = LaunchOptions.byteSize(text) else {
                message = "Did not understand \"\(text)\""
                return
            }
            document.setMemory(size == 0 ? .never : .automatic, limit: size)
            message = memoryNotice
        }
    }

    private func promptWrapColumn() {
        ask(
            "Wrap at column (a number; nothing = the window's width): ",
            suggestion: editor.wrapColumn.map { "\($0)" } ?? ""
        ) { [self] answer in
            guard let text = answer?.trimmingCharacters(in: .whitespaces) else { return }
            if text.isEmpty {
                editor.wrapColumn = nil
                message = "Wrap: at the window's width"
            } else if let column = Int(text), column > 0 {
                editor.wrapColumn = column
                message = "Wrap: at column \(column)"
            } else {
                message = "Did not understand \"\(text)\""
                return
            }
            do { try editor.reveal() } catch { message = "Error: \(error)" }
        }
    }

    private func promptBufferScreens() {
        ask("Screens of text kept ready around the view (0-1000): ", suggestion: "\(editor.bufferScreens)") { [self] answer in
            guard let text = answer?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return }
            guard let screens = Int(text), (0...1000).contains(screens) else {
                message = "Did not understand \"\(text)\""
                return
            }
            editor.bufferScreens = screens
            message = "Keeping \(screens) screens of text ready before and after the view"
        }
    }

    private func setWrap(_ mode: WrapMode) throws {
        editor.wrap = mode
        try editor.reveal()
        message = "Wrap: \(mode.rawValue)"
    }

    private func setEncoding(_ encoding: TextEncoding) throws {
        editor.encoding = encoding
        try editor.reveal()
        message = "Encoding: \(encoding.displayName)"
    }

    // MARK: Search and go to

    private func promptFind(thenReplace: Bool) {
        let hex = editor.mode == .hex && editor.hexPane == .hex
        ask(hex ? "Find (hex bytes): " : "Find: ", suggestion: lastFindText) { [self] answer in
            guard let answer, !answer.isEmpty, let pattern = editor.pattern(from: answer) else { return }
            lastFindText = answer
            lastPattern = pattern
            guard thenReplace else {
                startSearch(backward: false)
                return
            }
            ask(hex ? "Replace with (hex bytes): " : "Replace with: ") { [self] answer in
                guard let answer else { return }
                replacement = editor.pattern(from: answer) ?? []
                startSearch(backward: false, wraps: false)
            }
        }
    }

    private func askReplace() {
        choose("Replace this one?", [("y", "yes"), ("n", "skip"), ("a", "all in file"), ("q", "stop")]) { [self] answer in
            do {
                switch answer {
                case "y":
                    try editor.replaceSelection(with: replacement ?? [])
                    startSearch(backward: false, wraps: false)
                case "n":
                    startSearch(backward: false, wraps: false)
                case "a":
                    startReplaceAll()
                default:
                    replacement = nil
                }
            } catch {
                replacement = nil
                message = "Error: \(error)"
            }
        }
    }

    private func promptGoTo() {
        ask("Go to (line, 0xOFFSET, @offset, 50%, $ = end): ") { [self] answer in
            guard let text = answer?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return }
            do {
                if text == "$" {
                    try editor.goTo(offset: document.count)
                } else if text.hasSuffix("%"), let percent = Session.number(String(text.dropLast())) {
                    try editor.goTo(fraction: percent / 100)
                } else if text.lowercased().hasPrefix("0x"), let offset = Int(text.dropFirst(2), radix: 16) {
                    try editor.goTo(offset: offset)
                } else if text.hasPrefix("@"), let offset = Int(text.dropFirst()) {
                    try editor.goTo(offset: offset)
                } else if let number = Int(text), number > 0 {
                    if editor.mode == .hex {
                        try editor.goTo(offset: number)
                    } else {
                        try goTo(line: number)
                    }
                } else {
                    message = "Did not understand \"\(text)\""
                }
            } catch {
                message = "Error: \(error)"
            }
        }
    }

    /// Go to an exact byte offset, typed as a plain number or in hex.
    private func promptGoToByte() {
        ask("Go to byte (123 = decimal; 0x7B, 7Bh or any A-F digit = hex): ") { [self] answer in
            guard let text = answer?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return }
            guard let offset = Session.byteOffset(text) else {
                message = "Did not understand \"\(text)\""
                return
            }
            do {
                try editor.goTo(offset: offset)
                if offset > document.count { message = "The file ends at byte \(document.count)" }
            } catch {
                message = "Error: \(error)"
            }
        }
    }

    private func promptGoToPercent() {
        ask("Go to percent (0-100): ") { [self] answer in
            guard var text = answer?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return }
            if text.hasSuffix("%") { text.removeLast() }
            guard let percent = Session.number(text) else {
                message = "Did not understand \"\(text)\""
                return
            }
            do { try editor.goTo(fraction: percent / 100) } catch { message = "Error: \(error)" }
        }
    }

    private func promptGoToLine() {
        ask("Go to line: ") { [self] answer in
            guard let text = answer?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return }
            guard let number = Int(text), number > 0 else {
                message = "Did not understand \"\(text)\""
                return
            }
            do { try goTo(line: number) } catch { message = "Error: \(error)" }
        }
    }

    private func promptGoToColumn() {
        ask("Go to column (character in this line): ") { [self] answer in
            guard let text = answer?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return }
            guard let number = Int(text), number > 0 else {
                message = "Did not understand \"\(text)\""
                return
            }
            do {
                if try !editor.goTo(column: number) { message = "This line is not indexed yet" }
            } catch {
                message = "Error: \(error)"
            }
        }
    }

    /// A byte offset as typed: decimal, or hex when marked with 0x, a trailing h, or by its digits.
    static func byteOffset(_ text: String) -> Int? {
        var digits = text.lowercased().filter { !" _'.,".contains($0) }
        var hex = false
        if digits.hasPrefix("0x") {
            digits.removeFirst(2)
            hex = true
        } else if digits.hasSuffix("h") {
            digits.removeLast()
            hex = true
        } else if digits.contains(where: { "abcdef".contains($0) }) {
            hex = true
        }
        guard !digits.isEmpty else { return nil }
        return Int(digits, radix: hex ? 16 : 10)
    }

    /// A number as people type it: decimal comma or point.
    static func number(_ text: String) -> Double? {
        Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
    }

    private func goTo(line number: Int) throws {
        if try !editor.goTo(line: number) {
            let status = try editor.status()
            message = status.lineCount == nil
                ? "Line \(number) is not indexed yet (\(Int(status.indexedFraction * 100))% done)"
                : "There is no line \(number) (the file has \(status.lineCount!) lines)"
        }
    }

    // MARK: Saving and closing

    private func save(then: (() -> Void)? = nil) {
        guard document.path != nil else {
            ask("Save as: ", kind: .savePath) { [self] answer in
                guard let path = answer, !path.isEmpty else { return }
                saveAs(path, then: then)
            }
            return
        }
        let plan = document.savePlan(mode: saveMode)
        switch plan.strategy {
        case .shiftInPlace where plan.bytesToWrite >= Session.bigSave:
            choose(
                savesAreProtected
                    ? "Saving moves \(humanSize(plan.bytesToWrite)) inside the file (protected by the journal)."
                    : "Saving moves \(humanSize(plan.bytesToWrite)) inside the file; interrupting it damages the file.",
                [("y", "go"), ("s", "safe copy (needs \(humanSize(document.count)) free)"), ("n", "cancel")]
            ) { [self] answer in
                if answer == "y" { performSave(mode: .inPlace, then: then) }
                if answer == "s" { performSave(mode: .safeRewrite, then: then) }
            }
        case .rewrite where plan.bytesToWrite >= Session.bigSave:
            choose("Saving writes a new \(humanSize(plan.bytesToWrite)) copy of the file.", [("y", "go"), ("n", "cancel")]) {
                [self] answer in
                if answer == "y" { performSave(mode: saveMode, then: then) }
            }
        default:
            performSave(mode: saveMode, then: then)
        }
    }

    /// Writes the whole document to another file and goes on with that one.
    private func saveAs(_ path: String, then: (() -> Void)? = nil) {
        let target = (path as NSString).expandingTildeInPath
        let write = { [self] in
            do {
                try document.save(to: target, progress: progressReporter())
                editor.chooseLanguage(forPath: target)
                message = "Saved \(humanSize(document.count)) to \(path)"
                warnedAboutExternalChange = false
                rememberTail()
                startIndexer()
                then?()
            } catch {
                message = "Save failed: \(error)"
            }
        }
        guard confirmsOverwrite, FileManager.default.fileExists(atPath: target) else {
            write()
            return
        }
        choose("\(path) already exists.", [("o", "overwrite it"), ("n", "cancel")]) { answer in
            if answer == "o" { write() }
        }
    }

    /// The save runs on this thread, so progress is handed straight to the front end.
    private func progressReporter() -> (Int, Int) -> Void {
        var last = Date()
        return { [showProgress] done, total in
            guard Date().timeIntervalSince(last) > 0.1, total > 0 else { return }
            last = Date()
            showProgress("Saving… \(done * 100 / total)% of \(humanSize(total))")
        }
    }

    private func performSave(mode: SaveMode, force: Bool = false, unprotected: Bool = false, then: (() -> Void)? = nil) {
        do {
            let plan = try document.save(
                mode: mode, ignoringExternalChanges: force, unprotected: unprotected, progress: progressReporter())
            switch plan.strategy {
            case .nothing: message = "No changes to save"
            case .patchInPlace: message = "Saved: wrote \(humanSize(plan.bytesToWrite)) in place, the rest of the file was not touched"
            case .shiftInPlace: message = "Saved: moved and wrote \(humanSize(plan.bytesToWrite)) in place"
            case .rewrite: message = "Saved: wrote a new copy (\(humanSize(plan.bytesToWrite)))"
            }
            if !plan.keepsUndo { message += " (undo history cleared)" }
            // A `#!` line typed since the file was opened counts from now on.
            editor.chooseLanguage(forPath: document.path)
            warnedAboutExternalChange = false
            rememberTail()
            startIndexer()
            then?()
        } catch RawEditError.fileChangedOnDisk {
            choose(
                "Another program changed the file.",
                [("o", "overwrite it"), ("r", "reload from disk (lose my edits)"), ("n", "cancel")]
            ) { [self] answer in
                if answer == "o" { performSave(mode: mode, force: true, unprotected: unprotected, then: then) }
                if answer == "r" {
                    do {
                        try document.reloadFromDisk()
                        editor.chooseLanguage(forPath: document.path)
                        try editor.reveal()
                        rememberTail()
                        startIndexer()
                        message = "Reloaded from disk"
                    } catch {
                        message = "Reload failed: \(error)"
                    }
                }
            }
        } catch RawEditError.saveNotProtected(let reason) {
            // Nothing was touched yet.
            choose(
                "This save cannot be protected (\(reason)); interrupting it would damage the file.",
                [("y", "save anyway"), ("n", "cancel")]
            ) { [self] answer in
                if answer == "y" { performSave(mode: mode, force: force, unprotected: true, then: then) }
            }
        } catch {
            message = "Save failed: \(error)"
            _ = noteJournalProblem()
        }
    }

    private func quit() {
        guard document.isModified else {
            finish()
            return
        }
        choose("There are unsaved changes.", [("s", "save and quit"), ("d", "discard"), ("c", "cancel")]) { [self] answer in
            if answer == "d" { finish() }
            if answer == "s" { save { [self] in finish() } }
        }
    }

    // MARK: Status

    /// What a status line shows. Ask before rendering: counting the cursor line's
    /// characters can settle an estimate that the view is positioned by.
    public func statusInfo() -> StatusInfo {
        StatusInfo(
            fileName: document.path.map { ($0 as NSString).lastPathComponent },
            isModified: document.isModified, size: document.count, mode: editor.mode, overwrite: editor.overwrite,
            encoding: editor.encoding, wrap: editor.wrap, isLocked: document.isLocked,
            isInMemory: document.isInMemory, isSelecting: isSelecting,
            isJournaling: document.isJournaling, journalProblem: document.journalProblem,
            position: try? editor.status())
    }
}

// MARK: Plumbing

/// Messages from worker threads.
enum Note: Sendable {
    case prefetched(Editor.PrefetchResult?)
    case measured(Editor.ColumnResult?)
    case found(id: Int, range: Range<Int>?, version: Int)
    case foundAll(id: Int, ranges: [Range<Int>], version: Int)
    case failed(id: Int, text: String)
    case indexProgress
}

/// Results posted by worker threads for the session's thread.
final class Mailbox<Item: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Item] = []

    func post(_ item: Item) {
        lock.withLock { items.append(item) }
    }

    func drain() -> [Item] {
        lock.withLock {
            let result = items
            items.removeAll()
            return result
        }
    }
}

final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
