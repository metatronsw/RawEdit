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
	/// A double or triple click there: the whole word or line. `extend` drags on by such.
	case select(Editor.SelectionUnit, column: Int, row: Int, extend: Bool = false)

    // Editing
    case insert(text: String)
    /// Text from outside (the system clipboard, a terminal paste). In the hex column
    /// of the hex view it is read as hex digits.
    case paste(bytes: [UInt8])
    /// Bytes to put in exactly as they are.
    case pasteRaw(bytes: [UInt8])
    case newline
    case tab
	/// Shift-Tab: `outdent` in the text view, the other column in the hex view.
	case backTab
	/// The lines that the selection (or the cursor) touches, one level in or out (text
	/// view only); see `Editor.indentText`.
	case indent
	case outdent
    case deleteBackward
    case deleteForward
	/// Deletes what is selected; does nothing if nothing is.
	case deleteSelection
    case toggleOverwrite
    case escape
    case undo
    case redo
    case selectAll
	/// The whole lines that the selection (or the cursor) touches.
	case selectLine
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
	/// Whether finding tells upper from lower case.
	case toggleIgnoreCase
	/// Whether what is searched for is read as a regular expression.
	case toggleRegex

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
	/// The `~` in front of rows past the end of the document, on or off.
	case toggleEndMarks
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
		/// What the title says, for a program that has words of its own for it.
		public let text: CodedText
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
		public let text: CodedText
        /// Shown at first; the first typed character replaces it.
        public let suggestion: String
        public let kind: PromptKind
        fileprivate let done: (String?) -> Void
    }

    /// One of a few answers is wanted.
    public struct Choice {
        public let id: Int
        public let text: String
		public let coded: CodedText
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

		/// Tells one question (or piece of slow work) from the next; nil for `.none`.
		public var id: Int? {
			switch self {
			case .none: return nil
			case .prompt(let prompt): return prompt.id
			case .choice(let choice): return choice.id
			case .busy(let id, _): return id
			}
		}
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
		/// Commands that would change the content are refused.
		public var isReadOnly: Bool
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
	/// The content changed: an edit, undo, redo, new content, a reload. Called on the
	/// session's thread, once for each thing the user (or the program) did.
	public var contentChanged: () -> Void = {}
    /// "Save as" asks before replacing an existing file. Off where the front end's
    /// own file dialog has asked already.
    public var confirmsOverwrite = true

    public private(set) var interaction: Interaction = .none
    /// Shown until the next command.
	public var message = "" {
		didSet { if !isSaying { messageTexts = [] } }
	}
	/// What `message` is made of, with codes; empty if a front end wrote it.
	public private(set) var messageTexts: [CodedText] = []
	private var isSaying = false
	/// The language of messages and questions.
	public var texts = TextTable.english
    /// The document was closed by the user.
    public private(set) var isFinished = false
    public private(set) var isSelecting = false
	/// Commands that would change the content are refused. `replaceContent` still
	/// works: it is for the program that provides the content.
	public var isReadOnly = false

	/// Finding and replacing do not tell upper from lower case, for the user's searches
	/// and the program's alike.
	public var ignoresCase = false

	/// How the text of a search is read, for the user's searches and the program's alike.
	public var searchSyntax = Editor.SearchSyntax.plain

	/// The document's `contentVersion` that `contentChanged` was last called for.
	private var reportedContent: Int
	/// The search a program started with `find` or `replaceAll`, and who waits for it.
	private var request: (id: Int, cancel: CancelFlag, done: (Result<RequestResult, Error>, Int) -> Void)?
	private var requestID = 0
	/// The count that is running, and who waits for it.
	private var counting: (id: Int, cancel: CancelFlag, done: (CountResult) -> Void)?

    private let mailbox = Mailbox<Note>()
    private var lastFindText = ""
	/// The same text as a pattern that tells upper from lower case, and one that does not.
	private var lastPatterns: (exact: SearchPattern, anyCase: SearchPattern)?
	/// How `lastPatterns` were read from the text.
	private var lastSyntax = Editor.SearchSyntax.plain
	private var lastPattern: SearchPattern? { lastPatterns.map { ignoresCase ? $0.anyCase : $0.exact } }
	/// What the hit that is shown was found with.
	private var foundWith: SearchPattern?
    /// Set while an interactive replace is going on.
    private var replacement: Editor.Replacement?
	/// The question for what to find, while it is open.
	private var findPrompt: (id: Int, thenReplace: Bool)?
    private var jobID = 0
    private var busyCancel: CancelFlag?
    private var interactionID = 0
    private var prefetching = false
    private var measuring = false
    private var runningIndexer: LineIndexer?
    private var warnedAboutExternalChange = false
    /// The journal problem the user has been told about.
    private var reportedJournalProblem: CodedText?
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
		reportedContent = document.contentVersion
        pendingLine = startLine.flatMap { $0 > 0 ? $0 : nil }
    }

    /// Starts the background work. Call once, after setting `wake`.
    public func start() {
        startIndexer()
        rememberTail()
        goToPendingLine()
        askAboutFoundJournal()
    }

	// MARK: Texts

	private func say(_ code: TextCode, _ values: [String: CodedText.Value] = [:]) { say(CodedText(code, values)) }

	private func say(_ text: CodedText) {
		isSaying = true
		defer { isSaying = false }
		messageTexts = [text]
		message = texts.string(text)
	}

	/// Shows an error that came up outside the session (while drawing, for example).
	public func report(_ error: Error) { say(.error, ["error": .error(error)]) }

	/// Goes on with the message that is there.
	private func sayMore(_ code: TextCode) {
		isSaying = true
		defer { isSaying = false }
		let text = CodedText(code)
		messageTexts.append(text)
		message += texts.string(text)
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
			var values: [String: CodedText.Value] = ["count": .number(count)]
			if let lastChange {
				let format = DateFormatter()
				format.dateFormat = "yyyy-MM-dd HH:mm"
				values["time"] = .plain(format.string(from: lastChange))
			}
			let code: TextCode =
				lastChange == nil
				? (count == 1 ? .askRestoreOne : .askRestoreMany) : (count == 1 ? .askRestoreOneFrom : .askRestoreManyFrom)
            choose(
				CodedText(code, values),
				[("r", CodedText(.answerRestore)), ("d", CodedText(.answerDiscard)), ("c", CodedText(.answerClose))]
            ) { [self] answer in
                switch answer {
                case "r":
                    do {
                        let restored = try document.restoreFoundJournal()
                        try editor.reveal()
						say(restored.complete ? .restored : .restoredPartly, ["count": .number(restored.edits)])
                    } catch {
                        say(.restoreFailed, ["error": .error(error)])
                    }
                case "d":
                    document.discardFoundJournal()
                    say(.editsDiscarded)
                default:
                    finish()
                }
            }
        case .interruptedSave:
            choose(
				CodedText(.askFinishSave), [("f", CodedText(.answerFinishSave)), ("c", CodedText(.answerClose))]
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
                    say(.saveFinished)
                } catch {
                    say(.finishFailed, ["error": .error(error)])
                    // The journal is still there and still undecided.
                    if document.foundJournal != nil { askAboutFoundJournal() }
                }
            }
        case .unusable(let reason):
            choose(
				CodedText(.askDeleteJournal, ["reason": .text(reason)]),
				[("d", CodedText(.answerDeleteJournal)), ("c", CodedText(.answerClose))]
            ) { [self] answer in
                if answer == "d" {
                    document.discardFoundJournal()
                    say(.journalDeleted)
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
        say(.notJournaled, ["reason": .text(problem)])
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
                try goToOrSay(line: line)  // says that there is no such line
            } else {
                let indexer = document.lineIndexer
                let percent = indexer.totalBytes > 0 ? indexer.indexedBytes * 100 / indexer.totalBytes : 0
                say(.waitingForLine, ["line": .number(line), "percent": .number(percent)])
            }
        } catch {
            pendingLine = nil
            say(.error, ["error": .error(error)])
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

    private func beginBusy(_ code: TextCode) -> (id: Int, cancel: CancelFlag) {
        jobID += 1
        interactionID += 1
        let cancel = CancelFlag()
        busyCancel = cancel
        interaction = .busy(id: interactionID, text: texts.string(CodedText(code)))
        return (jobID, cancel)
    }

    private func startSearch(backward: Bool, wraps: Bool = true) {
		// After a change of the syntax the same text means something else.
		if lastSyntax != searchSyntax, !lastFindText.isEmpty {
			do {
				_ = try remember(lastFindText)
			} catch {
				replacement = nil
				say(.error, ["error": .error(error)])
				return
			}
		}
        guard let pattern = lastPattern else {
            say(.nothingToSearch)
            return
        }
		foundWith = pattern
		let job = editor.searchJob(pattern: pattern, backward: backward, wraps: wraps)
        let (id, cancel) = beginBusy(.searching)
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
        guard let pattern = lastPattern, let replacement else { return }
		let job = editor.findAllJob(pattern: pattern)
        let (id, cancel) = beginBusy(.findingAll)
        background { post in
            do {
				guard let found = try job.run(replacingWith: replacement, isCancelled: { cancel.isSet }) else { return }
                post(.foundAll(id: id, found: found, version: job.version))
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
        say(.cancelled)
    }

    private var isBusy: Bool {
        if case .busy = interaction { return true }
        return false
    }

    /// Takes over what background work has finished. Returns true if what is shown changed.
    @discardableResult
    public func drain() -> Bool {
		defer { reportChange() }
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
		case .requested(let id, let result, let version):
			guard let request, request.id == id else { return false }
			self.request = nil
			request.done(result, version)
			return true
		case .counted(let id, let result):
			guard let counting, counting.id == id else { return false }
			self.counting = nil
			switch result {
			case .success(let n): counting.done(n.map { .counted($0) } ?? .cancelled)
			case .failure(let error): counting.done(.failed("\(error)"))
			}
			return true
        case .failed(let id, let text):
            guard id == jobID else { return false }
            interaction = .none
            replacement = nil
            say(.error, ["error": .plain(text)])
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
                    say(replacement != nil ? .noMore : .notFound)
                    replacement = nil
                }
            } catch {
                say(.error, ["error": .error(error)])
            }
            return true
        case .foundAll(let id, let found, let version):
            guard id == jobID, isBusy else { return false }
            interaction = .none
            replacement = nil
            do {
                if found.ranges.isEmpty {
                    say(.notFound)
                } else if try editor.replaceAll(found, version: version) {
                    say(.replaced, ["count": .number(found.ranges.count)])
                } else {
                    say(.changedMeanwhile)
                }
            } catch {
                say(.error, ["error": .error(error)])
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
		defer { reportChange() }
        document.syncJournal()
        if case .none = interaction, message.isEmpty, noteJournalProblem() { return true }
        guard document.path != nil, document.hasChangedOnDisk() else { return false }
        // Nothing to reload when the file is gone; what is open stays as it is.
        let removed = document.sizeOnDisk() == nil
        if document.isModified || removed {
            guard !warnedAboutExternalChange else { return false }
            warnedAboutExternalChange = true
			say(removed ? .fileRemoved : .fileChanged)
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
            say(appended ? .fileGrew : .fileReloaded)
            warnedAboutExternalChange = false
            rememberTail()
            startIndexer()
        } catch {
            say(.reloadFailed, ["error": .error(error)])
        }
        return true
    }

    // MARK: Questions

    private func ask(
        _ code: TextCode, suggestion: String = "", kind: PromptKind = .text, done: @escaping (String?) -> Void
    ) {
        interactionID += 1
        let text = CodedText(code)
		interaction = .prompt(Prompt(
			id: interactionID, label: texts.string(text), text: text, suggestion: suggestion, kind: kind, done: done))
    }

    private func choose(_ text: CodedText, _ options: [(Character, CodedText)], done: @escaping (Character) -> Void) {
        interactionID += 1
        interaction = .choice(Choice(
            id: interactionID, text: texts.string(text), coded: text,
			options: options.map { Option(key: $0.0, title: texts.string($0.1), text: $0.1) }, done: done))
    }

    /// The user's answer to the prompt that `interaction` shows; nil if they cancelled.
    public func answer(prompt text: String?) {
        guard case .prompt(let prompt) = interaction else { return }
        cancelPendingLine()
        interaction = .none
		defer { reportChange() }
        prompt.done(text)
    }

    /// The user's answer to the choice that `interaction` shows; nil if they
    /// cancelled. A key that is not one of the options is ignored.
    public func answer(choice key: Character?) {
        guard case .choice(let choice) = interaction else { return }
        if let key, !choice.options.contains(where: { $0.key == key }) { return }
        cancelPendingLine()
        interaction = .none
		defer { reportChange() }
        choice.done(key ?? "\u{1B}")
    }

    // MARK: Commands

    /// Carries out a command. Ignored while a question is open or something is busy.
    public func perform(_ command: Command) {
        cancelPendingLine()
        guard case .none = interaction else { return }
        message = ""
		defer { reportChange() }
		if isReadOnly, changesContent(command) {
			say(.editReadOnly)
			return
		}
        do {
            try run(command)
        } catch {
            say(.error, ["error": .error(error)])
        }
        if let notice = editor.notice {
			say(notice)
            editor.notice = nil
        }
        if message.isEmpty { _ = noteJournalProblem() }
    }

	private func changesContent(_ command: Command) -> Bool {
		switch command {
		case .insert, .paste, .pasteRaw, .deleteBackward, .deleteForward, .deleteSelection, .undo, .redo, .cut,
			.pasteClipboard, .replace, .toggleOverwrite:
			return true
		// In the hex view these two only move.
		case .newline, .tab, .backTab, .indent, .outdent: return editor.mode == .text
		default: return false
		}
	}

	func reportChange() {
		guard document.contentVersion != reportedContent else { return }
		reportedContent = document.contentVersion
		contentChanged()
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
            try editor.scroll(toOffset: offset)
        case .click(let column, let row, let extend):
            try editor.click(column: column, row: row, extend: extend)
		case .select(let unit, let column, let row, let extend):
			try editor.select(unit, column: column, row: row, extend: extend)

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
		case .backTab:
			if editor.mode == .hex {
				editor.hexPane = editor.hexPane == .hex ? .ascii : .hex
			} else {
				try editor.shiftLines(outwards: true)
			}
		case .indent: try editor.shiftLines(outwards: false)
		case .outdent: try editor.shiftLines(outwards: true)
        case .deleteBackward:
            isSelecting = false
            try editor.deleteBackward()
        case .deleteForward:
            isSelecting = false
            try editor.deleteForward()
		case .deleteSelection:
			isSelecting = false
			try editor.deleteSelection()
        case .toggleOverwrite:
            editor.overwrite.toggle()
        case .escape:
            isSelecting = false
            editor.clearSelection()
        case .undo:
            if try !editor.undo() { say(.nothingToUndo) }
        case .redo:
            if try !editor.redo() { say(.nothingToRedo) }
        case .selectAll:
            editor.selectAll()
		case .selectLine:
			if try !editor.selectLines() { say(.thisLineNotIndexed) }
        case .copy:
            if let bytes = try editor.copy() {
                copyToSystemClipboard(bytes)
                say(.copied, ["bytes": .number(bytes.count)])
            }
        case .cut:
            if let bytes = try editor.copy() { copyToSystemClipboard(bytes) }
            try editor.cut()
        case .pasteClipboard:
            try editor.paste()
        case .toggleSelecting:
            isSelecting.toggle()
            if isSelecting { say(.selecting) } else { message = "" }
            if !isSelecting { editor.clearSelection() }

        case .save: save()
        case .saveAs(let path): saveAs(path)
        case .quit: quit()

        case .find: promptFind(thenReplace: false)
        case .replace: promptFind(thenReplace: true)
        case .findNext: startSearch(backward: false)
        case .findPrevious: startSearch(backward: true)
		case .toggleIgnoreCase:
			ignoresCase.toggle()
			say(ignoresCase ? .ignoreCaseOn : .ignoreCaseOff)
		case .toggleRegex:
			searchSyntax = searchSyntax == .plain ? .regularExpression : .plain
			say(searchSyntax == .plain ? .regexOff : .regexOn)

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
            say(editor.showInvisibles ? .signsShown : .dotsShown)
        case .toggleLineNumbers:
            editor.showLineNumbers.toggle()
            try editor.reveal()
            say(editor.showLineNumbers ? .lineNumbersOn : .lineNumbersOff)
		case .toggleEndMarks:
			editor.showEndMarks.toggle()
			say(editor.showEndMarks ? .endMarksOn : .endMarksOff)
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
                say(document.isLocked ? .locked : .unlocked)
            } catch {
                say(.cannotLock, ["error": .error(error)])
            }
        case .toggleSafeSave:
            saveMode = saveMode == .inPlace ? .safeRewrite : .inPlace
            say(saveMode == .safeRewrite ? .safeSaveOn : .safeSaveOff)
        case .toggleMemoryAlways:
            document.setMemory(document.options.memory == .always ? .automatic : .always)
            say(memoryText)
        case .toggleMemoryNever:
            document.setMemory(document.options.memory == .never ? .automatic : .never)
            say(memoryText)
        case .memoryLimit: promptMemoryLimit()
        case .toggleSyntaxColours:
            editor.usesSyntaxColours.toggle()
            editor.chooseLanguage(forPath: document.path)
            say(editor.usesSyntaxColours ? .coloursOn : .coloursOff)
        case .toggleJournal:
            document.setJournaling(!document.isJournaling)
            reportedJournalProblem = nil
            if document.isJournaling {
                if !noteJournalProblem() {
                    say(.journalOn)
                }
            } else {
                say(.journalOff)
            }
        }
    }

    /// True when a save in place would be announced in the journal first.
    private var savesAreProtected: Bool { document.isJournaling && document.journalProblem == nil }

    /// What the memory options say now, and that the open document is not touched:
    /// they count when a file is opened or reloaded.
	public var memoryNotice: String { texts.string(memoryText) }

	private var memoryText: CodedText {
		switch document.options.memory {
		case .always: return CodedText(.memoryAlways)
		case .never: return CodedText(.memoryNever)
		case .automatic:
			return CodedText(.memoryUpTo, ["size": .plain(LaunchOptions.sizeText(document.options.memoryLimit))])
		}
	}

    private func promptMemoryLimit() {
        ask(
            .askMemoryLimit,
            suggestion: LaunchOptions.sizeText(document.options.memoryLimit)
        ) { [self] answer in
            guard let text = answer?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return }
            guard let size = LaunchOptions.byteSize(text) else {
                say(.notUnderstood, ["text": .plain(text)])
                return
            }
            document.setMemory(size == 0 ? .never : .automatic, limit: size)
            say(memoryText)
        }
    }

    private func promptWrapColumn() {
        ask(
            .askWrapColumn,
            suggestion: editor.wrapColumn.map { "\($0)" } ?? ""
        ) { [self] answer in
            guard let text = answer?.trimmingCharacters(in: .whitespaces) else { return }
            if text.isEmpty {
                editor.wrapColumn = nil
                say(.wrapAtWindow)
            } else if let column = Int(text), column > 0 {
                editor.wrapColumn = column
                say(.wrapAtColumn, ["column": .number(column)])
            } else {
                say(.notUnderstood, ["text": .plain(text)])
                return
            }
            do { try editor.reveal() } catch { say(.error, ["error": .error(error)]) }
        }
    }

    private func promptBufferScreens() {
        ask(.askBufferScreens, suggestion: "\(editor.bufferScreens)") { [self] answer in
            guard let text = answer?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return }
            guard let screens = Int(text), (0...1000).contains(screens) else {
                say(.notUnderstood, ["text": .plain(text)])
                return
            }
            editor.bufferScreens = screens
            say(.bufferScreens, ["count": .number(screens)])
        }
    }

    private func setWrap(_ mode: WrapMode) throws {
        editor.wrap = mode
        try editor.reveal()
        say(.wrapMode, ["mode": .plain(mode.rawValue)])
    }

    private func setEncoding(_ encoding: TextEncoding) throws {
        editor.encoding = encoding
        try editor.reveal()
        say(.encoding, ["name": .plain(encoding.displayName)])
    }

    // MARK: Search and go to

	/// While the question for what to find is open: asks it anew with the other syntax
	/// and `typed` as the answer so far. False if it is not open.
	@discardableResult
	public func togglePromptSyntax(typed: String) -> Bool {
		guard let findPrompt, findPrompt.id == interaction.id else { return false }
		searchSyntax = searchSyntax == .plain ? .regularExpression : .plain
		promptFind(thenReplace: findPrompt.thenReplace, suggestion: typed)
		return true
	}

    private func promptFind(thenReplace: Bool, suggestion: String? = nil) {
		let isRegex = searchSyntax == .regularExpression
        let hex = editor.mode == .hex && editor.hexPane == .hex && !isRegex
		defer { findPrompt = interaction.id.map { ($0, thenReplace) } }
        ask(isRegex ? .askFindRegex : hex ? .askFindHex : .askFind, suggestion: suggestion ?? lastFindText) { [self] answer in
			guard let answer, !answer.isEmpty else { return }
			let pattern: SearchPattern
			do {
				guard let made = try remember(answer) else { return }
				pattern = made
			} catch {
				say(.error, ["error": .error(error)])
				return
			}
            guard thenReplace else {
                startSearch(backward: false)
                return
            }
            ask(hex ? .askReplaceWithHex : .askReplaceWith) { [self] answer in
                guard let answer else { return }
				do {
					replacement = try editor.replacement(for: answer, of: pattern)
				} catch {
					say(.error, ["error": .error(error)])
					return
				}
                startSearch(backward: false, wraps: false)
            }
        }
    }

    private func askReplace() {
        choose(
			CodedText(.askReplaceThis),
			[
				("y", CodedText(.answerYes)), ("n", CodedText(.answerSkip)), ("a", CodedText(.answerAllInFile)),
				("q", CodedText(.answerStop)),
			]
		) { [self] answer in
            do {
                switch answer {
                case "y":
					if let replacement { try editor.replaceMatch(with: replacement) }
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
                say(.error, ["error": .error(error)])
            }
        }
    }

    private func promptGoTo() {
        ask(.askGoTo) { [self] answer in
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
                        try goToOrSay(line: number)
                    }
                } else {
                    say(.notUnderstood, ["text": .plain(text)])
                }
            } catch {
                say(.error, ["error": .error(error)])
            }
        }
    }

    /// Go to an exact byte offset, typed as a plain number or in hex.
    private func promptGoToByte() {
        ask(.askGoToByte) { [self] answer in
            guard let text = answer?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return }
            guard let offset = Session.byteOffset(text) else {
                say(.notUnderstood, ["text": .plain(text)])
                return
            }
            do {
                try editor.goTo(offset: offset)
                if offset > document.count { say(.fileEndsAt, ["offset": .number(document.count)]) }
            } catch {
                say(.error, ["error": .error(error)])
            }
        }
    }

    private func promptGoToPercent() {
        ask(.askGoToPercent) { [self] answer in
            guard var text = answer?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return }
            if text.hasSuffix("%") { text.removeLast() }
            guard let percent = Session.number(text) else {
                say(.notUnderstood, ["text": .plain(text)])
                return
            }
            do { try editor.goTo(fraction: percent / 100) } catch { say(.error, ["error": .error(error)]) }
        }
    }

    private func promptGoToLine() {
        ask(.askGoToLine) { [self] answer in
            guard let text = answer?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return }
            guard let number = Int(text), number > 0 else {
                say(.notUnderstood, ["text": .plain(text)])
                return
            }
            do { try goToOrSay(line: number) } catch { say(.error, ["error": .error(error)]) }
        }
    }

    private func promptGoToColumn() {
        ask(.askGoToColumn) { [self] answer in
            guard let text = answer?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return }
            guard let number = Int(text), number > 0 else {
                say(.notUnderstood, ["text": .plain(text)])
                return
            }
            do {
                if try !editor.goTo(column: number) { say(.thisLineNotIndexed) }
            } catch {
                say(.error, ["error": .error(error)])
            }
        }
    }

	// MARK: Searching for a program

	public enum FindResult: Sendable, Equatable {
		/// Found, selected and shown.
		case found(Range<Int>)
		case notFound
		/// The content changed while the search ran, or another one was started.
		case cancelled
		case failed(String)
	}

	public enum ReplaceResult: Sendable, Equatable {
		case replaced(count: Int)
		case notFound
		case cancelled
		case refused
		case failed(String)
	}

	/// Searches from the cursor, on another thread, without questions or messages.
	/// `done` is called on the session's thread, from `drain()` (at once if there is
	/// nothing to search for). A new search ends the one that is running. Afterwards
	/// `.findNext` and `.findPrevious` go on with the same text.
	public func find(
		_ text: String, backward: Bool = false, wraps: Bool = true, done: @escaping (FindResult) -> Void
	) {
		cancelRequest()
		let pattern: SearchPattern
		do {
			guard let made = try remember(text) else { return done(.notFound) }
			pattern = made
		} catch {
			return done(.failed("\(error)"))
		}
		let job = editor.searchJob(pattern: pattern, backward: backward, wraps: wraps)
		foundWith = pattern
		start({ .one(try job.run(isCancelled: $0)) }, version: job.version) { [self] result, version in
			do {
				guard case .one(let range?) = try result.get() else {
					return done(version == document.snapshotVersion ? .notFound : .cancelled)
				}
				done(try editor.show(match: range, version: version) ? .found(range) : .cancelled)
			} catch is CancellationError {
				done(.cancelled)
			} catch {
				done(.failed("\(error)"))
			}
		}
	}

	/// Replaces the hit that `find` selected. False if there is none, if the document is
	/// read-only, or if it was refused (`message` tells why). For a regular expression
	/// `text` can have groups in it ($1); throws if it has one that is not there.
	@discardableResult
	public func replaceFound(with text: String) throws -> Bool {
		guard !isReadOnly, editor.isMatchSelected, let foundWith else { return false }
		defer { reportChange() }
		try editor.replaceMatch(with: try editor.replacement(for: text, of: foundWith))
		if let notice = editor.notice {
			// Refused: another length while overwriting in the hex view.
			say(notice)
			editor.notice = nil
			return false
		}
		return true
	}

	/// Replaces every occurrence in one undo step. `done` is called as for `find`.
	public func replaceAll(_ text: String, with replacement: String, done: @escaping (ReplaceResult) -> Void) {
		cancelRequest()
		guard !isReadOnly else { return done(.refused) }
		let pattern: SearchPattern
		let made: Editor.Replacement
		do {
			guard let known = try remember(text) else { return done(.notFound) }
			pattern = known
			made = try editor.replacement(for: replacement, of: pattern)
		} catch {
			return done(.failed("\(error)"))
		}
		let job = editor.findAllJob(pattern: pattern)
		start({
			guard let all = try job.run(replacingWith: made, isCancelled: $0) else { throw CancellationError() }
			return .all(all)
		}, version: job.version) { [self] result, version in
			do {
				guard case .all(let found) = try result.get() else { return done(.notFound) }
				guard version == document.snapshotVersion else { return done(.cancelled) }
				if found.ranges.isEmpty { return done(.notFound) }
				guard !isReadOnly else { return done(.refused) }
				done(try editor.replaceAll(found, version: version) ? .replaced(count: found.ranges.count) : .cancelled)
			} catch is CancellationError {
				done(.cancelled)
			} catch {
				done(.failed("\(error)"))
			}
		}
	}

	/// Ends a search that `find` or `replaceAll` started; it reports `.cancelled`.
	public func cancelRequest() {
		guard let request else { return }
		self.request = nil
		request.cancel.set()
		request.done(.failure(CancellationError()), document.snapshotVersion)
	}

	/// Makes `text` what is searched for from now on. Nil if there is nothing in it.
	private func remember(_ text: String) throws -> SearchPattern? {
		guard !text.isEmpty, let exact = try editor.searchPattern(for: text, syntax: searchSyntax),
			let anyCase = try editor.searchPattern(for: text, syntax: searchSyntax, ignoresCase: true)
		else { return nil }
		lastFindText = text
		lastPatterns = (exact, anyCase)
		lastSyntax = searchSyntax
		return lastPattern
	}

	/// What was last searched for, to offer it again.
	public var lastSearchText: String { lastFindText }

	public enum CountResult: Sendable, Equatable {
		case counted(Int)
		/// `cancelCount` was called, or another count was started.
		case cancelled
		case failed(String)
	}

	/// Counting reads the whole document: worth doing unasked only up to the size that
	/// is read into memory as well (`Document.Options.memoryLimit`).
	public var countsUnasked: Bool { document.count <= document.options.memoryLimit }

	/// Counts the occurrences of `text` in the content as it is now, on another thread,
	/// without questions, messages or getting in the way of a search. `done` is called
	/// as for `find`.
	public func count(_ text: String, done: @escaping (CountResult) -> Void) {
		cancelCount()
		let pattern: SearchPattern
		do {
			guard !text.isEmpty,
				let made = try editor.searchPattern(for: text, syntax: searchSyntax, ignoresCase: ignoresCase)
			else { return done(.counted(0)) }
			pattern = made
		} catch {
			return done(.failed("\(error)"))
		}
		requestID += 1
		let id = requestID
		let cancel = CancelFlag()
		let snapshot = document.snapshot()
		counting = (id, cancel, done)
		background { post in
			post(.counted(id: id, result: Result { try snapshot.matchCount(of: pattern) { cancel.isSet } }))
		}
	}

	/// Ends a running `count`; it reports `.cancelled`.
	public func cancelCount() {
		guard let counting else { return }
		self.counting = nil
		counting.cancel.set()
		counting.done(.cancelled)
	}

	private func start(
		_ work: @escaping @Sendable (_ isCancelled: () -> Bool) throws -> RequestResult, version: Int,
		done: @escaping (Result<RequestResult, Error>, Int) -> Void
	) {
		requestID += 1
		let id = requestID
		let cancel = CancelFlag()
		request = (id, cancel, done)
		background { post in
			let result = Result { try work { cancel.isSet } }
			post(.requested(id: id, result: result, version: version))
		}
	}

	/// Makes `bytes` the whole content (it changed elsewhere), as one undo step. The
	/// cursor and the view stay with the text they are at. Works in a read-only
	/// document too. False if this is the content already.
	@discardableResult
	public func replaceContent(with bytes: [UInt8]) throws -> Bool {
		defer { reportChange() }
		return try editor.replaceContent(with: bytes)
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

    private func goToOrSay(line number: Int) throws {
        if try !editor.goTo(line: number) {
            let status = try editor.status()
            if let lines = status.lineCount {
				say(.noSuchLine, ["line": .number(number), "count": .number(lines)])
			} else {
				say(.lineNotIndexed, ["line": .number(number), "percent": .number(Int(status.indexedFraction * 100))])
			}
        }
    }

    // MARK: Saving and closing

    private func save(then: (() -> Void)? = nil) {
        guard document.path != nil else {
            ask(.askSaveAs, kind: .savePath) { [self] answer in
                guard let path = answer, !path.isEmpty else { return }
                saveAs(path, then: then)
            }
            return
        }
        let plan = document.savePlan(mode: saveMode)
        switch plan.strategy {
        case .shiftInPlace where plan.bytesToWrite >= Session.bigSave:
            choose(
				CodedText(
					savesAreProtected ? .askMoveProtected : .askMoveUnprotected,
					["size": .plain(humanSize(plan.bytesToWrite))]),
				[
					("y", CodedText(.answerGo)),
					("s", CodedText(.answerSafeCopy, ["size": .plain(humanSize(document.count))])),
					("n", CodedText(.answerCancel)),
				]
            ) { [self] answer in
                if answer == "y" { performSave(mode: .inPlace, then: then) }
                if answer == "s" { performSave(mode: .safeRewrite, then: then) }
            }
        case .rewrite where plan.bytesToWrite >= Session.bigSave:
			choose(
				CodedText(.askRewrite, ["size": .plain(humanSize(plan.bytesToWrite))]),
				[("y", CodedText(.answerGo)), ("n", CodedText(.answerCancel))]
			) { [self] answer in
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
                say(.savedAs, ["size": .plain(humanSize(document.count)), "path": .plain(path)])
                warnedAboutExternalChange = false
                rememberTail()
                startIndexer()
                then?()
            } catch {
                say(.saveFailed, ["error": .error(error)])
            }
        }
        guard confirmsOverwrite, FileManager.default.fileExists(atPath: target) else {
            write()
            return
        }
        choose(
			CodedText(.askFileExists, ["path": .plain(path)]),
			[("o", CodedText(.answerOverwrite)), ("n", CodedText(.answerCancel))]
		) { answer in
            if answer == "o" { write() }
        }
    }

    /// The save runs on this thread, so progress is handed straight to the front end.
    private func progressReporter() -> (Int, Int) -> Void {
        var last = Date()
        return { [showProgress, texts] done, total in
            guard Date().timeIntervalSince(last) > 0.1, total > 0 else { return }
            last = Date()
            showProgress(texts.string(CodedText(
				.saving, ["percent": .number(done * 100 / total), "size": .plain(humanSize(total))])))
        }
    }

    private func performSave(mode: SaveMode, force: Bool = false, unprotected: Bool = false, then: (() -> Void)? = nil) {
        do {
            let plan = try document.save(
                mode: mode, ignoringExternalChanges: force, unprotected: unprotected, progress: progressReporter())
			let size: [String: CodedText.Value] = ["size": .plain(humanSize(plan.bytesToWrite))]
            switch plan.strategy {
            case .nothing: say(.nothingToSave)
            case .patchInPlace: say(.savedInPlace, size)
            case .shiftInPlace: say(.savedMoving, size)
            case .rewrite: say(.savedCopy, size)
            }
            if !plan.keepsUndo { sayMore(.undoCleared) }
            // A `#!` line typed since the file was opened counts from now on.
            editor.chooseLanguage(forPath: document.path)
            warnedAboutExternalChange = false
            rememberTail()
            startIndexer()
            then?()
        } catch RawEditError.fileChangedOnDisk {
            choose(
				CodedText(.askChangedOnDisk),
				[("o", CodedText(.answerOverwrite)), ("r", CodedText(.answerReload)), ("n", CodedText(.answerCancel))]
            ) { [self] answer in
                if answer == "o" { performSave(mode: mode, force: true, unprotected: unprotected, then: then) }
                if answer == "r" {
                    do {
                        try document.reloadFromDisk()
                        editor.chooseLanguage(forPath: document.path)
                        try editor.reveal()
                        rememberTail()
                        startIndexer()
                        say(.reloaded)
                    } catch {
                        say(.reloadFailed, ["error": .error(error)])
                    }
                }
            }
        } catch RawEditError.saveNotProtected(let reason) {
            // Nothing was touched yet.
            choose(
				CodedText(.askNotProtected, ["reason": .text(reason)]),
				[("y", CodedText(.answerSaveAnyway)), ("n", CodedText(.answerCancel))]
            ) { [self] answer in
                if answer == "y" { performSave(mode: mode, force: force, unprotected: true, then: then) }
            }
        } catch {
            say(.saveFailed, ["error": .error(error)])
            _ = noteJournalProblem()
        }
    }

    private func quit() {
        guard document.isModified else {
            finish()
            return
        }
        choose(
			CodedText(.askUnsaved),
			[("s", CodedText(.answerSaveAndQuit)), ("d", CodedText(.answerDiscard)), ("c", CodedText(.answerCancel))]
		) { [self] answer in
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
            isInMemory: document.isInMemory, isSelecting: isSelecting, isReadOnly: isReadOnly,
            isJournaling: document.isJournaling, journalProblem: document.journalProblem.map(texts.string),
            position: try? editor.status())
    }
}

// MARK: Plumbing

/// Messages from worker threads.
enum Note: Sendable {
    case prefetched(Editor.PrefetchResult?)
    case measured(Editor.ColumnResult?)
    case found(id: Int, range: Range<Int>?, version: Int)
    case foundAll(id: Int, found: Editor.Replacements, version: Int)
    case failed(id: Int, text: String)
    case indexProgress
	/// The result of a `find` or `replaceAll` that a program asked for.
	case requested(id: Int, result: Result<RequestResult, Error>, version: Int)
	case counted(id: Int, result: Result<Int?, Error>)
}

/// What a `find` or `replaceAll` came to.
enum RequestResult: Sendable {
	case one(Range<Int>?)
	case all(Editor.Replacements)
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
