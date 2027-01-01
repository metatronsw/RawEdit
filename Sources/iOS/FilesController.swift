import UIKit
import UniformTypeIdentifiers

/// The files in the app's own folder, which the Files app shows too, and the way to any other. (Not a
/// `UIDocumentBrowserViewController`: that wants to read and write the files itself, as a whole.)
final class FilesController: UITableViewController, UIDocumentPickerDelegate {
	static let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
	private var files: [(url: URL, size: Int)] = []

	init() {
		super.init(style: .insetGrouped)
		title = "RawEdit"
		navigationItem.leftBarButtonItem = UIBarButtonItem(
			title: "Open…", image: UIImage(systemName: "folder"), target: self, action: #selector(pick))
		navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .add, target: self, action: #selector(create))
	}
	required init?(coder: NSCoder) { fatalError("not used") }

	/// The example of the app in its own folder, where it can be changed; made again if it is not there.
	static func example() -> URL? {
		let url = folder.appendingPathComponent("Welcome.md")
		if !FileManager.default.fileExists(atPath: url.path) {
			guard let original = Bundle.main.url(forResource: "Welcome", withExtension: "md"),
				(try? Data(contentsOf: original).write(to: url)) != nil
			else { return nil }
		}
		return url
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
		let all = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)) ?? []
		files = all.compactMap { url in
			guard let facts = try? url.resourceValues(forKeys: Set(keys)), facts.isRegularFile == true,
				!url.lastPathComponent.hasSuffix(".rawedit-journal")
			else { return nil }
			return (url, facts.fileSize ?? 0)
		}.sorted { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }
		tableView.reloadData()
	}

	override func tableView(_ table: UITableView, numberOfRowsInSection section: Int) -> Int { files.count }
	override func tableView(_ table: UITableView, titleForFooterInSection section: Int) -> String? {
		files.isEmpty ? "No files yet. Make one with +, or open one from anywhere with the folder." : nil
	}
	override func tableView(_ table: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
		let cell = table.dequeueReusableCell(withIdentifier: "file") ?? UITableViewCell(style: .value1, reuseIdentifier: "file")
		var content = UIListContentConfiguration.valueCell()
		content.text = files[path.row].url.lastPathComponent
		content.secondaryText = ByteCountFormatter.string(fromByteCount: Int64(files[path.row].size), countStyle: .file)
		cell.contentConfiguration = content
		cell.accessoryType = .disclosureIndicator
		return cell
	}
	override func tableView(_ table: UITableView, didSelectRowAt path: IndexPath) {
		table.deselectRow(at: path, animated: true)
		open(files[path.row].url)
	}

	@objc private func pick() {
		let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: false)
		picker.delegate = self
		present(picker, animated: true)
	}
	func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
		if let url = urls.first { open(url) }
	}

	@objc private func create() {
		let alert = UIAlertController(title: "New File", message: nil, preferredStyle: .alert)
		alert.addTextField { $0.text = "Untitled.txt" }
		alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
		alert.addAction(UIAlertAction(title: "Create", style: .default) { [weak self, weak alert] _ in
			let name = (alert?.textFields?.first?.text ?? "").replacingOccurrences(of: "/", with: ":")
			if !name.isEmpty, !name.hasPrefix(".") { self?.open(Self.folder.appendingPathComponent(name)) }
		})
		present(alert, animated: true)
	}

	func open(_ url: URL, animated: Bool = true) {
		let isOurs = url.startAccessingSecurityScopedResource()
		func done(_ problem: String?) {
			do {
				if let problem { throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: problem]) }
				let screen = try EditorScreen(file: url) { if isOurs { url.stopAccessingSecurityScopedResource() } }
				navigationController?.popToRootViewController(animated: false)
				navigationController?.pushViewController(screen, animated: animated)
			} catch {
				if isOurs { url.stopAccessingSecurityScopedResource() }
				let alert = UIAlertController(title: "The file cannot be opened.", message: "\(error)", preferredStyle: .alert)
				alert.addAction(UIAlertAction(title: "OK", style: .default))
				present(alert, animated: true)
			}
		}
		guard !url.path.hasPrefix(Self.folder.path) else { return done(nil) }
		// It may have to come from iCloud first: not on the main thread.
		DispatchQueue.global(qos: .userInitiated).async {
			var problem: NSError?
			NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &problem) { _ in }
			let text = problem?.localizedDescription
			DispatchQueue.main.async { done(text) }
		}
	}
}
