import AppKit
import RawEditHighlight
import RawEditMarkdown
import RawEditMarkdownEngine
import UniformTypeIdentifiers

/// What RawEdit gives to the Markdown preview: its own engine, and pictures from the disk.
extension MarkdownPreview.Source {
	@MainActor
	static func file(at path: String?, open: @escaping (String) -> Void) -> MarkdownPreview.Source {
		var source = MarkdownPreview.Source(
			html: { MarkdownHTML.render($0) }, image: { picture(at: $0) },
			folder: path.map { URL(fileURLWithPath: $0).deletingLastPathComponent() })
		source.openFile = { file in
			// Another text opens here; anything else is only shown where it is.
			if isMarkdown(file.path), FileManager.default.fileExists(atPath: file.path) {
				open(file.path)
			} else {
				NSWorkspace.shared.activateFileViewerSelecting([file])
			}
		}
		return source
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
