import AppKit
import RawEditHighlight
import RawEditMarkdown
import RawEditMarkdownEngine
import RawEditMarkdownWeb
import UniformTypeIdentifiers

/// What RawEdit gives to the Markdown preview: pictures from the disk, and what a link to a file does.
extension MarkdownSource {
	@MainActor
	static func file(
		at path: String?, refused: @escaping @Sendable (URL) -> Void = { _ in }, open: @escaping (String) -> Void
	) -> MarkdownSource {
		MarkdownSource(
			folder: path.map { URL(fileURLWithPath: $0).deletingLastPathComponent() },
			image: { file in
				let picture = picture(at: file)
				if picture == nil { refused(file) }
				return picture
			},
			openFile: { file in
				// Another text opens here; anything else is only shown where it is.
				if isMarkdown(file.path), FileManager.default.fileExists(atPath: file.path) {
					open(file.path)
				} else {
					NSWorkspace.shared.activateFileViewerSelecting([file])
				}
			})
	}

	/// The page in WebKit, from the HTML of RawEdit's engine.
	@MainActor
	func webPage() -> MarkdownPreview {
		var web = MarkdownPreview.Source(html: { MarkdownHTML.render($0) }, image: image, folder: folder)
		web.openFile = openFile
		return MarkdownPreview(source: web)
	}

	static func isMarkdown(_ path: String) -> Bool { CodeHighlight.language(forPath: path) == .markdown }

	private static let largestPicture = 32 << 20

	/// Only ordinary files that are pictures by their name.
	private static func picture(at file: URL) -> Image? {
		guard let type = UTType(filenameExtension: file.pathExtension), type.conforms(to: .image),
			let media = type.preferredMIMEType,
			let facts = try? file.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
			facts.isRegularFile == true, facts.fileSize ?? .max <= largestPicture, let data = try? Data(contentsOf: file)
		else { return nil }
		return (data, media)
	}
}
