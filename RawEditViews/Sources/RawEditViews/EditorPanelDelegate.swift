#if canImport(AppKit) || canImport(UIKit)
import RawEditEditor
import RawEditSession

/// What a panel tells the program around it. Every method has an empty default.
@MainActor
public protocol EditorPanelDelegate: AnyObject {
	/// The panel was drawn anew: the title, a status line and the like can follow.
	/// `text` is what the session has to say at the moment (may be empty).
	func editorPanel(_ panel: EditorPanel, didRefresh status: Session.StatusInfo, text: String)
	/// The session began, ended or replaced a question to the user, or some slow work.
	/// Show it in your own way and answer with the session's `answer(prompt:)`,
	/// `answer(choice:)` or `cancelBusy()`, then call the panel's `refresh()`.
	func editorPanel(_ panel: EditorPanel, interactionChanged interaction: Session.Interaction)
	/// The content changed: an edit, undo, redo, new content from outside, a reload.
	func editorPanelDidEdit(_ panel: EditorPanel)
	/// Other lines are at the top of the view now; see `topLine` and `isAtEnd`.
	func editorPanelDidScroll(_ panel: EditorPanel)
	/// A save that takes long; called on the main thread, which it keeps busy.
	func editorPanel(_ panel: EditorPanel, showProgress text: String)
	func editorPanel(_ panel: EditorPanel, droppedFiles paths: [String])
	/// The same with the place that `EditorPanel.dropPlace` and the keys say; nil: the cursor's. Without it the one above
	/// is called. `panel.controller.insertFiles` puts their content there.
	func editorPanel(_ panel: EditorPanel, droppedFiles paths: [String], at offset: Int?)
	func editorPanelShowHelp(_ panel: EditorPanel)
	/// Lets the program carry out a command itself. True: it did, the panel does nothing.
	func editorPanel(_ panel: EditorPanel, handles command: Command) -> Bool
}

extension EditorPanelDelegate {
	public func editorPanel(_ panel: EditorPanel, didRefresh status: Session.StatusInfo, text: String) {}
	public func editorPanel(_ panel: EditorPanel, interactionChanged interaction: Session.Interaction) {}
	public func editorPanelDidEdit(_ panel: EditorPanel) {}
	public func editorPanelDidScroll(_ panel: EditorPanel) {}
	public func editorPanel(_ panel: EditorPanel, showProgress text: String) {}
	public func editorPanel(_ panel: EditorPanel, droppedFiles paths: [String]) {}
	public func editorPanel(_ panel: EditorPanel, droppedFiles paths: [String], at offset: Int?) {
		editorPanel(panel, droppedFiles: paths)
	}
	public func editorPanelShowHelp(_ panel: EditorPanel) {}
	public func editorPanel(_ panel: EditorPanel, handles command: Command) -> Bool { false }
}
#endif
