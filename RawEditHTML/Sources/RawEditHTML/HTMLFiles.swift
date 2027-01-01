import Foundation
import UniformTypeIdentifiers

/// The files that a page may load: those of one folder, as if a web server stood in front of it.
public struct HTMLFiles: Sendable {
	public typealias File = (data: Data, type: String)

	/// The page itself; nil: a text that has no file yet.
	public let file: URL?
	/// Nothing outside of this folder is given out. It is also where addresses that begin with `/` start.
	public let folder: URL?
	/// In bytes; a larger file is left out.
	public var largest = 64 << 20

	/// - Parameter folder: the folder of the site; without it, the one the file is in.
	public init(file: URL?, folder: URL? = nil) {
		let file = file?.resolvingSymlinksInPath().standardizedFileURL
		let own = file?.deletingLastPathComponent()
		let wanted = folder?.resolvingSymlinksInPath().standardizedFileURL ?? own
		self.file = file
		// A page outside of the folder could not be reached in it.
		self.folder = file.map { one in wanted.map { Self.path(of: one, in: $0) != nil } ?? false } ?? true ? wanted : own
	}

	/// The outermost folder above the file that has an `index.html`: from there on, `../css/site.css` and `/css/site.css`
	/// lead where they will on the server. Without one it is the file's own folder. The user's home and the folders where
	/// anything can lie (Desktop, Documents, Downloads) are never taken for a site that the file is only somewhere in.
	public static func site(of file: URL) -> URL {
		let manager = FileManager.default
		let own = file.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent()
		var ends: Set<String> = ["/", "/Volumes", "/Users", "/private", "/tmp", "/private/tmp"]
		ends.insert(manager.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path)
		for place in [FileManager.SearchPathDirectory.desktopDirectory, .documentDirectory, .downloadsDirectory] {
			for one in manager.urls(for: place, in: .userDomainMask) { ends.insert(one.resolvingSymlinksInPath().path) }
		}
		if let volume = try? own.resourceValues(forKeys: [.volumeURLKey]).volume { ends.insert(volume.path) }
		guard !ends.contains(own.path) else { return own }
		var site = own, folder = own
		while true {
			folder = folder.deletingLastPathComponent()
			guard !ends.contains(folder.path), folder.pathComponents.count > 1 else { return site }
			if ["index.html", "index.htm"].contains(where: { manager.fileExists(atPath: folder.appendingPathComponent($0).path) }) { site = folder }
		}
	}

	/// What stands at this file, or nil if the page may not have it: outside of the folder (by a link of the file system
	/// too), hidden, too large, not an ordinary file.
	public func read(_ file: URL) -> File? {
		guard let folder else { return nil }
		let real = file.resolvingSymlinksInPath().standardizedFileURL
		guard let path = Self.path(of: real, in: folder), !path.contains(where: { $0.hasPrefix(".") }),
			let facts = try? real.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), facts.isRegularFile == true,
			facts.fileSize ?? .max <= largest, let data = try? Data(contentsOf: real, options: .mappedIfSafe)
		else { return nil }
		return (data, Self.type(of: real))
	}

	/// The names on the way from the folder to the file; nil if it is not in there.
	static func path(of file: URL, in folder: URL) -> [String]? {
		let parts = file.pathComponents, start = folder.pathComponents
		return parts.count > start.count && parts.starts(with: start) ? Array(parts[start.count...]) : nil
	}

	static func type(of file: URL) -> String {
		let name = file.pathExtension.lowercased()
		// What browsers insist on, whatever programs on this computer have said about these names.
		let known = [
			"html": "text/html", "htm": "text/html", "xhtml": "application/xhtml+xml", "css": "text/css", "js": "text/javascript",
			"mjs": "text/javascript", "json": "application/json", "map": "application/json", "svg": "image/svg+xml",
			"wasm": "application/wasm", "woff": "font/woff", "woff2": "font/woff2", "ttf": "font/ttf", "otf": "font/otf",
			"webp": "image/webp", "avif": "image/avif", "txt": "text/plain", "xml": "application/xml",
		]
		return known[name] ?? UTType(filenameExtension: name)?.preferredMIMEType ?? "application/octet-stream"
	}
}
