#if canImport(AppKit)
import AppKit
import RawEditMarkdown
import RawEditViews
import WebKit

/// The formatted page of a Markdown text in WebKit, from HTML that the program makes. (RawEdit's own page is
/// `MarkdownView`, without WebKit and for texts of any length.) No script of the page runs, and nothing is
/// loaded from the network: pictures come from the program around it or stand in the text
/// itself (`data:`), and web addresses open in the browser.
public final class MarkdownPreview: NSView, MarkdownPage {
	/// What the program around it provides.
	public struct Source {
		public typealias Image = (data: Data, type: String)

		/// Makes the body of the page from the text, on a background thread. Blocks tell
		/// the lines they come from in `data-sourcepos="line:column-line:column"`.
		public var html: @Sendable (String) -> String
		/// The file that a picture's address leads to, and its media type; nil leaves the
		/// picture out. Whether the file may be shown is for this function to decide.
		public var image: @Sendable (_ file: URL) async -> Image?
		/// Where addresses in the text start from: the folder of the document.
		public var folder: URL?
		public var styleSheet = MarkdownPreview.styleSheet
		/// A link to another file. Web and mail addresses open by themselves.
		public var openFile: (_ file: URL) -> Void = { _ in }

		public init(
			html: @escaping @Sendable (String) -> String,
			image: @escaping @Sendable (_ file: URL) async -> Image? = { _ in nil }, folder: URL? = nil
		) {
			self.html = html
			self.image = image
			self.folder = folder
		}
	}

	public typealias Heading = MarkdownHeading

	/// WebKit takes seconds for a longer text.
	public nonisolated static let limit = 2 << 20

	public var source: Source {
		didSet {
			images.load = source.image
			if source.folder != oldValue.folder || source.styleSheet != oldValue.styleSheet { loadFrame() }
		}
	}

	/// The headings of the text that is shown, in order.
	public private(set) var headings: [Heading] = []
	public var onHeadingsChanged: (() -> Void)?

	/// WebKit stopped twice in a row over this text: nothing is shown until another one comes.
	public private(set) var hasFailed = false { didSet { if hasFailed != oldValue { onFailureChanged?() } } }
	public var onFailureChanged: (() -> Void)?
	private var lastStop: Date?

	/// 1 is the size the style sheet gives.
	public var zoom: CGFloat {
		get { web.pageZoom }
		set { web.pageZoom = newValue }
	}

	let web: WKWebView
	private let images = ImageLoader()
	/// The frame of the page is there, so that content can be put into it.
	private var isLoaded = false
	/// The page is taking in a text; a newer one waits, and only the newest is taken.
	private var isFilling = false
	private var html: String?
	private var place: (line: Double, atEnd: Bool)?
	/// Counts the texts, so that a late result of an earlier one is not shown.
	private var latest = 0

	static let scheme = "rawedit-file"

	public init(source: Source) {
		self.source = source
		let settings = WKWebViewConfiguration()
		settings.defaultWebpagePreferences.allowsContentJavaScript = false
		settings.websiteDataStore = .nonPersistent()
		settings.setURLSchemeHandler(images, forURLScheme: MarkdownPreview.scheme)
		web = WKWebView(frame: .zero, configuration: settings)
		super.init(frame: .zero)
		images.load = source.image
		web.navigationDelegate = self
		// A file dropped here is not for the page.
		web.unregisterDraggedTypes()
		web.autoresizingMask = [.width, .height]
		addSubview(web)
		loadFrame()
	}

	@available(*, unavailable)
	public required init?(coder: NSCoder) { fatalError("not used") }

	public override var acceptsFirstResponder: Bool { true }
	public override func becomeFirstResponder() -> Bool { window?.makeFirstResponder(web) ?? false }

	// MARK: Content

	public func show(utf8 text: [UInt8]) { show(String(decoding: text, as: UTF8.self)) }

	/// Shows this text. The page is made in the background; where it is scrolled to stays.
	public func show(_ text: String) {
		latest += 1
		let mine = latest
		let make = source.html
		Task { [weak self] in
			let html = await Task.detached(priority: .userInitiated) { make(text) }.value
			guard let self, mine == self.latest, html != self.html else { return }
			self.html = html
			self.lastStop = nil
			if self.hasFailed {
				self.hasFailed = false
				self.loadFrame()
			} else {
				self.fill()
			}
		}
	}

	private func loadFrame() {
		isLoaded = false
		isFilling = false
		web.loadHTMLString(MarkdownPreview.frame(folder: source.folder, styleSheet: source.styleSheet), baseURL: nil)
	}

	private func fill() {
		guard isLoaded, !isFilling, let html else { return }
		isFilling = true
		run("return rawedit.fill(html)", ["html": html]) { [weak self] result in
			guard let self else { return }
			self.isFilling = false
			if html != self.html { return self.fill() }
			guard let found = result as? [[String: Any]] else { return }
			let headings = found.map {
				Heading(
					level: $0["level"] as? Int ?? 1, title: $0["title"] as? String ?? "", line: $0["line"] as? Int)
			}
			guard headings != self.headings else { return }
			self.headings = headings
			self.onHeadingsChanged?()
		}
	}

	/// Our own script, in a world that the page cannot reach.
	private func run(_ script: String, _ values: [String: Any] = [:], then: (@MainActor (Any?) -> Void)? = nil) {
		web.callAsyncJavaScript(script, arguments: values, in: nil, in: .defaultClient) { result in
			onMainThread { then?(try? result.get()) }
		}
	}

	// MARK: Moving

	/// Goes along with the text: `line` (from 1, with a fraction) is at the top of the editor.
	public func follow(line: Double, atEnd: Bool) {
		place = (line, atEnd)
		guard isLoaded else { return }
		run("rawedit.follow(line, atEnd)", ["line": line, "atEnd": atEnd])
	}

	/// Puts one of `headings` at the top.
	public func scroll(toHeading index: Int) {
		place = nil
		run("rawedit.heading(index)", ["index": index])
	}

	// MARK: What the page asks for

	public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
		let place = place
		run(MarkdownPreview.script) { [weak self] _ in
			guard let self else { return }
			self.isLoaded = true
			self.fill()
			if let place { self.follow(line: place.line, atEnd: place.atEnd) }
		}
	}

	/// The system may stop the page's process at any time, and then it is made again. If that
	/// happens again soon with the same text, the text is the likely cause.
	public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
		isLoaded = false
		isFilling = false
		let isRepeated = lastStop.map { Date().timeIntervalSince($0) < 60 } ?? false
		lastStop = Date()
		if isRepeated { hasFailed = true } else { loadFrame() }
	}

	// Named for the system explicitly: the type of the handler differs between SDKs.
	@objc(webView:decidePolicyForNavigationAction:decisionHandler:)
	public func webView(
		_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
		decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
	) {
		let url = action.request.url
		// Only our own frame is ever loaded.
		if action.navigationType == .other, url?.scheme == "about" { return decisionHandler(.allow) }
		decisionHandler(.cancel)
		if action.navigationType == .linkActivated, let url { open(url) }
	}

	func open(_ url: URL) {
		if url.scheme == MarkdownPreview.scheme {
			let file = MarkdownPreview.file(at: url)
			if let name = url.fragment(percentEncoded: false), file.path == MarkdownPreview.folderPath(source.folder) {
				run("rawedit.anchor(name)", ["name": name])
			} else {
				source.openFile(file)
			}
		} else if ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
			NSWorkspace.shared.open(url)
		}
	}

	/// The file that an address inside the page stands for.
	static func file(at url: URL) -> URL { URL(fileURLWithPath: url.path(percentEncoded: false)) }

	private static func folderPath(_ folder: URL?) -> String { folder?.path ?? "/" }

	// MARK: The page

	static func frame(folder: URL?, styleSheet: String) -> String {
		let path = folderPath(folder).split(separator: "/")
			.map { ($0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "") + "/" }.joined()
		return """
			<!DOCTYPE html><html><head><meta charset="utf-8">
			<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src \(scheme): data:">
			<base href="\(scheme)://local/\(path)"><style>\(styleSheet)</style></head>
			<body><article id="doc"></article></body></html>
			"""
	}

	/// `marks`: places known in both, as [line of the text, height in the page], both only
	/// growing; what lies between two of them is taken as even. They are measured again
	/// when the page has another size, such as after a picture has arrived.
	static let script = """
		const doc = document.getElementById('doc'), page = document.scrollingElement;
		const titles = () => [...doc.querySelectorAll('h1, h2, h3, h4, h5, h6')].filter(one => !one.closest('.footnotes'));
		const lines = one => (one.dataset.sourcepos || '').split('-').map(part => parseInt(part));
		const slug = text => text.trim().toLowerCase().replace(/[^\\p{L}\\p{M}\\p{N}\\p{Pc}\\- ]/gu, '').replace(/ /g, '-');
		let marks = [], measured = '', place = null, target = null, isMoving = false;

		const measure = () => {
			const size = doc.offsetHeight + 'x' + doc.offsetWidth;
			if (size === measured) return;
			measured = size;
			marks = [[1, 0]];
			const add = (line, y) => {
				const last = marks[marks.length - 1];
				if (line > last[0] && y >= last[1]) marks.push([line, y]);
			};
			const scrolled = page.scrollTop;
			let end = 0;
			for (const one of doc.querySelectorAll('[data-sourcepos]')) {
				const [from, to] = lines(one);
				if (!from || one.closest('.footnotes')) continue;
				const box = one.getBoundingClientRect();
				add(from, box.top + scrolled);
				if (!one.querySelector('[data-sourcepos]')) add(to + 1, box.bottom + scrolled);
				end = Math.max(end, to + 1);
			}
			add(end + 1, page.scrollHeight);
		};
		const height = line => {
			let low = 0, high = marks.length - 1;
			if (line >= marks[high][0]) return marks[high][1];
			while (high - low > 1) {
				const middle = (low + high) >> 1;
				if (marks[middle][0] <= line) low = middle; else high = middle;
			}
			const [a, b] = [marks[low], marks[high]];
			return a[1] + (b[1] - a[1]) * (line - a[0]) / (b[0] - a[0]);
		};
		const step = () => {
			isMoving = false;
			if (target === null) return;
			const rest = target - page.scrollTop;
			const before = page.scrollTop;
			if (Math.abs(rest) >= 2) page.scrollTop = before + rest * 0.3 + Math.sign(rest);
			if (Math.abs(rest) < 2 || page.scrollTop === before) { page.scrollTop = target; target = null; return; }
			isMoving = true;
			requestAnimationFrame(step);
		};
		const go = (y, isSmooth) => {
			y = Math.max(0, Math.min(y, page.scrollHeight - innerHeight));
			if (!isSmooth || document.hidden || Math.abs(y - page.scrollTop) > 2 * innerHeight) {
				target = null;
				page.scrollTop = y;
				return;
			}
			target = y;
			if (!isMoving) { isMoving = true; requestAnimationFrame(step); }
		};
		const settle = isSmooth => {
			if (!place) return;
			measure();
			go(place.atEnd ? page.scrollHeight : height(place.line), isSmooth);
		};
		const show = one => {
			place = null;
			if (one) go(one.getBoundingClientRect().top + page.scrollTop - 8, false);
		};
		// Whoever scrolls the page itself is not pulled back until the text moves again.
		for (const name of ['wheel', 'mousedown', 'keydown']) {
			addEventListener(name, () => { place = null; target = null; }, { passive: true });
		}
		doc.addEventListener('load', () => settle(false), true);
		addEventListener('resize', () => settle(false));

		globalThis.rawedit = {
			fill(html) {
				doc.innerHTML = html;
				measured = '';
				settle(false);
				return titles().map(one => {
					const line = lines(one)[0];
					return { level: Number(one.tagName[1]), title: one.textContent.trim(), ...(line ? { line } : {}) };
				});
			},
			follow(line, atEnd) { place = { line, atEnd }; settle(true); },
			heading(index) { show(titles()[index]); },
			anchor(name) {
				if (!name) return go(0, false);
				show(document.getElementById(name) || titles().find(one => slug(one.textContent) === name.toLowerCase()));
			},
			state() { measure(); return { top: page.scrollTop, height: page.scrollHeight, view: innerHeight, marks }; },
		};
		"""

	/// GitHub's look, in light and dark, and RawEdit's syntax colours.
	public nonisolated static let styleSheet = """
		:root { color-scheme: light dark; --line: color-mix(in srgb, currentColor 18%, transparent); --soft: color-mix(in srgb, currentColor 7%, transparent); --ink: #1c1c1e; }
		@media (prefers-color-scheme: dark) { :root { --ink: #ebebeb; } }
		body { margin: 0; padding: 18px 24px 48px; background: Canvas; color: var(--ink); font: 14px/1.5 -apple-system, BlinkMacSystemFont, sans-serif; overflow-wrap: break-word; }
		#doc > :first-child { margin-top: 0; }
		p, blockquote, ul, ol, dl, table, pre { margin: 0 0 16px; }
		h1, h2, h3, h4, h5, h6 { margin: 24px 0 16px; font-weight: 600; line-height: 1.25; }
		h1, h2 { padding-bottom: .3em; border-bottom: 1px solid var(--line); }
		h1 { font-size: 2em; } h2 { font-size: 1.5em; } h3 { font-size: 1.25em; } h4 { font-size: 1em; } h5 { font-size: .875em; } h6 { font-size: .85em; opacity: .65; }
		ul, ol { padding-left: 2em; } li > ul, li > ol { margin: 0; } li + li { margin-top: .25em; }
		li:has(> input[type="checkbox"]) { list-style: none; } li > input[type="checkbox"] { margin: 0 .3em .2em -1.4em; vertical-align: middle; }
		blockquote { padding: 0 1em; border-left: .25em solid var(--line); color: color-mix(in srgb, currentColor 65%, transparent); }
		code { padding: .2em .4em; font: 85% ui-monospace, Menlo, monospace; background: var(--soft); border-radius: 6px; }
		pre { padding: 16px; overflow: auto; font: 85%/1.45 ui-monospace, Menlo, monospace; background: var(--soft); border-radius: 6px; } pre code { padding: 0; font-size: 100%; background: none; }
		table { display: block; width: max-content; max-width: 100%; overflow: auto; border-collapse: collapse; } th, td { padding: 6px 13px; border: 1px solid var(--line); }
		th { font-weight: 600; } tr:nth-child(2n) { background: var(--soft); } hr { height: .25em; margin: 24px 0; background: var(--line); border: 0; }
		a { color: color-mix(in oklab, currentColor 35%, #0969da); text-decoration: none; } a:hover { text-decoration: underline; } del { opacity: .65; } img { max-width: 100%; }
		sup, sub { line-height: 0; } .footnotes { font-size: 12px; opacity: .7; border-top: 1px solid var(--line); }
		.hl-c { opacity: .55; font-style: italic; } .hl-o { opacity: .65; }
		.hl-s { color: color-mix(in oklab, currentColor 35%, #2f9e44); } .hl-n { color: color-mix(in oklab, currentColor 35%, #e8750a); } .hl-k { color: color-mix(in oklab, currentColor 35%, #d6336c); }
		.hl-p { color: color-mix(in oklab, currentColor 35%, #1c7ed6); } .hl-t { color: color-mix(in oklab, currentColor 35%, #0c9aa6); } .hl-f { color: color-mix(in oklab, currentColor 35%, #7950f2); }
		"""
}

extension MarkdownSplitPanel {
	/// With a page in WebKit.
	public convenience init(editor: EditorPanel, web source: MarkdownPreview.Source) {
		self.init(editor: editor) { MarkdownPreview(source: source) }
	}
	/// The page, if it is there and is WebKit's.
	public var preview: MarkdownPreview? { page as? MarkdownPreview }
}

/// Answers the page's requests for pictures with what the program finds for them.
@MainActor
private final class ImageLoader: NSObject {
	var load: @Sendable (URL) async -> MarkdownPreview.Source.Image? = { _ in nil }
	/// Requests that still want an answer: WebKit takes none for one it has stopped.
	private var open: Set<ObjectIdentifier> = []

	func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
		guard let url = task.request.url else { return task.didFailWithError(URLError(.badURL)) }
		let id = ObjectIdentifier(task)
		open.insert(id)
		let load = load
		Task {
			let image = await load(MarkdownPreview.file(at: url))
			// `task` is kept by this closure, so nothing else can have its id meanwhile.
			guard open.remove(id) != nil else { return }
			guard let image else { return task.didFailWithError(URLError(.fileDoesNotExist)) }
			task.didReceive(
				URLResponse(url: url, mimeType: image.type, expectedContentLength: image.data.count, textEncodingName: nil))
			task.didReceive(image.data)
			task.didFinish()
		}
	}

	func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) { open.remove(ObjectIdentifier(task)) }
}
#endif

// Older SDKs do not say that these are only called on the main thread.
// Not inside the condition above: where that is false, Swift 5.9 would read this syntax
// of Swift 6 and stop.
#if canImport(AppKit) && compiler(>=6.0)
extension MarkdownPreview: @preconcurrency WKNavigationDelegate {}
extension ImageLoader: @preconcurrency WKURLSchemeHandler {}
#elseif canImport(AppKit)
extension MarkdownPreview: WKNavigationDelegate {}
extension ImageLoader: WKURLSchemeHandler {}
#endif
