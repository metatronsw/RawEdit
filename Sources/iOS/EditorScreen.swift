import RawEditCore
import RawEditEditor
import RawEditMarkdown
import RawEditSession
import RawEditViews
import UIKit
import UniformTypeIdentifiers

/// One file: the editor, for a Markdown text the formatted page beside it or in its place, and a line that tells where
/// the cursor is.
final class EditorScreen: UIViewController, EditorPanelDelegate {
	private enum Mode: Int { case text, both, page }

	private let panel: EditorPanel
	private let page: MarkdownView?
	private var mode = Mode.text
	private let stack = UIStackView()
	private let line = UILabel()
	private let close: () -> Void
	private var shownVersion: Int?
	private var pending: Timer?
	private var question: UIAlertController?
	private lazy var save = button("square.and.arrow.down", "Save") { [weak self] in self?.saveNow() }
	private lazy var undoButton = button("arrow.uturn.backward", "Undo") { [weak self] in self?.panel.perform(.undo) }
	private lazy var redoButton = button("arrow.uturn.forward", "Redo") { [weak self] in self?.panel.perform(.redo) }

	/// `close` is called when the file is no longer used.
	init(file: URL, close: @escaping () -> Void) throws {
		var options = LaunchOptions()
		options.tildes = false
		options.lineNumbers = UIDevice.current.userInterfaceIdiom == .pad
		panel = EditorPanel(session: try options.makeSession(path: file.path))
		self.close = close
		if ["md", "markdown"].contains(file.pathExtension.lowercased()) {
			page = MarkdownView(source: MarkdownSource(folder: file.deletingLastPathComponent(), image: { picture(at: $0) }))
		} else {
			page = nil
		}
		super.init(nibName: nil, bundle: nil)
		title = file.lastPathComponent
	}
	required init?(coder: NSCoder) { fatalError("not used") }
	deinit { close() }

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .systemBackground
		stack.spacing = 1
		stack.distribution = .fillEqually
		stack.addArrangedSubview(panel)
		if let page {
			stack.addArrangedSubview(page)
			page.isHidden = true
			page.onShowLine = { [weak self] line in self?.showInText(line) }
		}
		line.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
		line.textColor = .secondaryLabel
		line.numberOfLines = 2
		for part in [stack, line] as [UIView] {
			part.translatesAutoresizingMaskIntoConstraints = false
			view.addSubview(part)
		}
		NSLayoutConstraint.activate([
			stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
			stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
			stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
			line.topAnchor.constraint(equalTo: stack.bottomAnchor, constant: 4),
			line.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 10),
			line.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -10),
			// Above the keyboard, whatever kind it is.
			view.keyboardLayoutGuide.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 4),
		])
		navigationItem.hidesBackButton = true
		navigationItem.leftBarButtonItem = button("chevron.backward", "Files") { [weak self] in self?.panel.perform(.quit) }
		var items = [UIBarButtonItem(title: "Commands", image: UIImage(systemName: "ellipsis.circle"), menu: commands())]
		if page != nil {
			let isWide = UIDevice.current.userInterfaceIdiom == .pad
			let choices: [(Mode, String)] = [(.text, "doc.plaintext")] + (isWide ? [(.both, "rectangle.split.2x1")] : []) + [(.page, "doc.richtext")]
			let control = UISegmentedControl(items: choices.map { UIImage(systemName: $0.1)! })
			control.selectedSegmentIndex = 0
			control.addAction(UIAction { [weak self, weak control] _ in
				if let index = control?.selectedSegmentIndex { self?.show(choices[index].0) }
			}, for: .valueChanged)
			navigationItem.titleView = control
			items.append(button("magnifyingglass", "Find") { [weak self] in self?.find() })
		} else {
			items.append(button("magnifyingglass", "Find") { [weak self] in self?.panel.perform(.find) })
		}
		navigationItem.rightBarButtonItems = items + [save, redoButton, undoButton]
		panel.delegate = self
		panel.refresh()
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		// One that was there from the start, such as what to do with a journal: nothing can be presented before now.
		if question == nil { editorPanel(panel, interactionChanged: panel.session.interaction) }
	}

	private func button(_ image: String, _ title: String, _ action: @escaping () -> Void) -> UIBarButtonItem {
		let button = UIBarButtonItem(title: title, image: UIImage(systemName: image), primaryAction: nil)
		button.primaryAction = UIAction(title: title, image: UIImage(systemName: image)) { _ in action() }
		return button
	}

	/// All that the editor can do, from its own list; the ticks are looked up each time the menu opens.
	private func commands() -> UIMenu {
		func items(_ group: ListedCommand.Group) -> [UIMenuElement] {
			Command.list.filter { $0.group == group }.map { listed in
				let state = panel.session.state(of: listed.command)
				return UIAction(
					title: panel.session.texts.string(CodedText(listed.title)), attributes: state.isAvailable ? [] : .disabled,
					state: state.isOn == true ? .on : .off
				) { [weak self] _ in self?.panel.perform(listed.command) }
			}
		}
		let groups: [(ListedCommand.Group, String)] = [
			(.edit, "Edit"), (.find, "Find"), (.go, "Go"), (.view, "View"), (.wrap, "Wrap"), (.encoding, "Encoding"), (.options, "Options"),
		]
		return UIMenu(children: groups.map { group, title in
			UIMenu(title: title, children: [UIDeferredMenuElement.uncached { $0(items(group)) }])
		})
	}

	// MARK: The page

	private func show(_ mode: Mode) {
		self.mode = mode
		if mode == .page { panel.resignFirstResponder() }
		panel.isHidden = mode == .page
		page?.isHidden = mode == .text
		updatePage()
		follow()
	}

	private func updatePage() {
		pending?.invalidate()
		let document = panel.session.document
		guard let page, mode != .text, shownVersion != document.contentVersion else { return }
		shownVersion = document.contentVersion
		guard document.count <= MarkdownView.limit, let bytes = try? document.bytes(in: 0..<document.count) else {
			return page.show(utf8: Array("This text is too long for a preview.".utf8))
		}
		let encoding = panel.session.editor.encoding
		page.show(utf8: encoding == .utf8 ? bytes : Array(encoding.string(from: bytes).utf8))
	}
	private func follow() {
		if mode == .both, let top = panel.topLinePosition { page?.follow(line: top, atEnd: panel.isAtEnd) }
	}

	private func showInText(_ line: Int) {
		if mode == .page {
			(navigationItem.titleView as? UISegmentedControl)?.selectedSegmentIndex = 0
			show(.text)
		}
		_ = try? panel.session.editor.goTo(line: line)
		panel.refresh()
		panel.becomeFirstResponder()
	}

	private func find() {
		guard mode == .page, let page else { return panel.perform(.find) }
		let alert = UIAlertController(title: "Find on the page", message: nil, preferredStyle: .alert)
		alert.addTextField()
		alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in page.find(nil) })
		alert.addAction(UIAlertAction(title: "Find", style: .default) { [weak alert] _ in page.find(alert?.textFields?.first?.text) })
		present(alert, animated: true)
	}

	// MARK: The editor

	private func saveNow() {
		// If the user leaves the app meanwhile, the save is finished all the same.
		let task = UIApplication.shared.beginBackgroundTask()
		panel.perform(.save)
		UIApplication.shared.endBackgroundTask(task)
	}

	func editorPanel(_ panel: EditorPanel, didRefresh status: Session.StatusInfo, text: String) {
		if panel.session.isFinished {
			panel.stop()
			navigationController?.popViewController(animated: true)
			return
		}
		save.isEnabled = status.isModified
		undoButton.isEnabled = panel.session.state(of: .undo).isAvailable
		redoButton.isEnabled = panel.session.state(of: .redo).isAvailable
		var parts = [(status.fileName ?? "") + (status.isModified ? " •" : "")]
		if let position = status.position {
			if let line = position.line { parts.append("Ln \(line)") }
			if let column = position.column { parts.append("Col \(position.columnIsEstimate ? "~" : "")\(column)") }
			if position.selectionLength > 0 { parts.append("\(position.selectionLength) selected") }
		}
		parts.append(ByteCountFormatter.string(fromByteCount: Int64(status.size), countStyle: .file))
		if status.isInMemory { parts.append("MEM") }
		if status.journalProblem != nil { parts.append("NO-JOURNAL") }
		line.text = text.isEmpty ? parts.joined(separator: "   ") : text
	}
	func editorPanel(_ panel: EditorPanel, showProgress text: String) { line.text = text }
	func editorPanelDidScroll(_ panel: EditorPanel) { follow() }
	func editorPanelDidEdit(_ panel: EditorPanel) {
		pending?.invalidate()
		guard mode != .text else { return }
		pending = .scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in self?.updatePage() }
	}

	func editorPanel(_ panel: EditorPanel, interactionChanged interaction: Session.Interaction) {
		guard viewIfLoaded?.window != nil else { return }
		if let old = question {
			question = nil
			// The next question waits until this one is gone.
			return old.dismiss(animated: false) { [weak self] in
				guard let self else { return }
				self.editorPanel(panel, interactionChanged: panel.session.interaction)
			}
		}
		let session = panel.session
		let alert: UIAlertController
		func answer(_ title: String, _ style: UIAlertAction.Style = .default, _ work: @escaping () -> Void) {
			alert.addAction(UIAlertAction(title: title, style: style) { [weak self] _ in
				self?.question = nil
				work()
				self?.panel.refresh()
			})
		}
		switch interaction {
		case .none: return
		case .busy(_, let text):
			alert = UIAlertController(title: text, message: nil, preferredStyle: .alert)
			answer("Stop", .cancel) { session.cancelBusy() }
		case .choice(let choice):
			alert = UIAlertController(title: nil, message: choice.text, preferredStyle: .alert)
			for option in choice.options { answer(option.title) { session.answer(choice: option.key) } }
			answer("Cancel", .cancel) { session.answer(choice: nil) }
		case .prompt(let prompt):
			alert = UIAlertController(title: prompt.label, message: nil, preferredStyle: .alert)
			alert.addTextField {
				$0.text = prompt.suggestion
				$0.autocapitalizationType = .none
				$0.autocorrectionType = .no
			}
			answer("OK") { [weak alert] in session.answer(prompt: alert?.textFields?.first?.text ?? "") }
			answer("Cancel", .cancel) { session.answer(prompt: nil) }
		}
		question = alert
		present(alert, animated: true)
	}
}

/// Only pictures beside the text or below its folder can be read at all: iOS sees to that.
private func picture(at file: URL) -> MarkdownSource.Image? {
	guard let type = UTType(filenameExtension: file.pathExtension), type.conforms(to: .image), let media = type.preferredMIMEType,
		let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 32 << 20, let data = try? Data(contentsOf: file)
	else { return nil }
	return (data, media)
}
