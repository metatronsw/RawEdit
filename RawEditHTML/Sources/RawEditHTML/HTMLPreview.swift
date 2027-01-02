#if canImport(AppKit)
import AppKit
import Network
import WebKit

/// The web page of an HTML text, made again after each edit. Nothing has to be saved for it: the page itself comes from the
/// text, and what it names (styles, pictures, scripts) from the folder of the site.
///
/// At first no script of the page runs and nothing comes from the network; `runsScripts` and `usesNetwork` allow
/// that. The page never leaves for another one: links go to the program around it.
public final class HTMLPreview: NSView {
	/// What the program around it provides.
	public struct Source {
		/// What the page may load from the disk.
		public var files: HTMLFiles
		/// Gives the files instead, for a site that is not on the disk. `file` is always inside `files.folder`.
		public var load: (@Sendable (_ file: URL) async -> HTMLFiles.File?)?
		/// The user clicked a link to another file.
		public var openFile: (_ file: URL) -> Void
		/// The user clicked a link to the web or a mail address; nil hands it to the system.
		public var openAddress: ((_ address: URL) -> Void)?

		public init(files: HTMLFiles, openFile: @escaping (_ file: URL) -> Void = { _ in }, openAddress: ((_ address: URL) -> Void)? = nil) {
			self.files = files
			self.openFile = openFile
			self.openAddress = openAddress
		}
	}

	/// In bytes. WebKit takes some 0.6 s for each MB, in its own process, and again after each edit.
	public nonisolated static let limit = 4 << 20

	public var source: Source { didSet { serve(); load() } }

	/// The page's own scripts run. They begin anew with each edit.
	public var runsScripts = false { didSet { if runsScripts != oldValue { uncover(); renew() } } }
	/// The page may load from the network.
	public var usesNetwork = false { didSet { if usesNetwork != oldValue { uncover(); renew() } } }

	/// What the page is told about light and dark (`prefers-color-scheme`). A page that has only one look keeps it, as in any
	/// browser.
	public enum Look: String, CaseIterable, Sendable { case auto, light, dark }
	/// `.auto` is as the view around it.
	public var look = Look.auto { didSet { if look != oldValue { uncover(); dress() } } }

	/// 1 is the size the page gives itself.
	public var zoom: CGFloat = 1 { didSet { web.pageZoom = zoom } }

	/// The page could not be made: WebKit stopped twice in a row over this text. Nothing is shown until another one comes.
	public private(set) var hasFailed = false { didSet { if hasFailed != oldValue { onFailureChanged?() } } }
	public var onFailureChanged: (() -> Void)?

	/// The text has scripts, whether they may run or not. (The page does not tell: WebKit leaves them out of it when they may not.)
	public private(set) var hasScripts = false { didSet { if hasScripts != oldValue { onScriptsChanged?() } } }
	public var onScriptsChanged: (() -> Void)?

	private(set) var web = PageWebView(frame: .zero, configuration: WKWebViewConfiguration())
	private let server = PageServer()
	private var text: Data?
	private var marks = HTMLMarks([])
	/// Counts the texts, so that a late result of an earlier one is not shown.
	private var latest = 0
	/// Counts the loads; `arrived` is the last one that the page's process took up.
	private var loads = 0
	private var arrived = 0
	/// Seconds that the process has for it.
	private var patience = 3.0
	/// The page can be asked to move.
	private var isReady = false
	/// A picture of the page before, in front of the new one until its scripts have done their first work: without it each
	/// edit would show for a moment what the page is without them.
	private(set) var cover: NSView?
	/// The load that waits for that picture.
	private var waiting: Int?
	/// How far the page is scrolled, as it told last; nil before there was one.
	private(set) var top: Double?
	private var place: (line: Double, atEnd: Bool)?
	/// The text moved while the page was not there to follow.
	private var hasToFollow = false
	private var lastStop: Date?

	static let scheme = "rawedit-page"

	public init(source: Source) {
		self.source = source
		super.init(frame: .zero)
		server.onMessage = { [weak self] in self?.pageTold($0) }
		serve()
		makeWeb()
	}

	@available(*, unavailable)
	public required init?(coder: NSCoder) { fatalError("not used") }

	public override var acceptsFirstResponder: Bool { true }
	public override func becomeFirstResponder() -> Bool { window?.makeFirstResponder(web) ?? false }

	// MARK: Content

	/// Shows this text (UTF-8). Where the page is scrolled to stays.
	public func show(utf8 bytes: [UInt8]) {
		latest += 1
		let mine = latest
		Task { [weak self] in
			let (data, marks) = await Task.detached(priority: .userInitiated) { (Data(bytes), HTMLMarks(bytes)) }.value
			guard let self, mine == self.latest, data != self.text else { return }
			self.text = data
			self.marks = marks
			self.hasScripts = marks.hasScripts
			self.lastStop = nil
			self.hasFailed = false
			self.serve()
			self.load()
		}
	}

	/// Loads everything again, for when another file of the site has changed.
	public func reload() {
		lastStop = nil
		hasFailed = false
		load()
	}

	/// The address of the page: the folder of the site stands for the whole server.
	private var address: URL {
		let files = source.files
		let path = files.file.flatMap { file in files.folder.flatMap { HTMLFiles.path(of: file, in: $0) } } ?? ["untitled.html"]
		let names = path.map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "" }
		return URL(string: "\(HTMLPreview.scheme)://local/" + names.joined(separator: "/"))!
	}

	private func serve() {
		let files = source.files
		server.folder = files.folder
		server.load = source.load ?? { files.read($0) }
		server.page = text.map { (address.path(percentEncoded: false), $0, files.file.map(HTMLFiles.type(of:)) ?? "text/html") }
	}

	private func makeWeb() {
		let settings = WKWebViewConfiguration()
		settings.websiteDataStore = .nonPersistent()
		if #available(macOS 14.0, *), !usesNetwork {
			// Nobody answers there: also a script that only makes connections gets nowhere.
			settings.websiteDataStore.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: 9))]
		}
		settings.setURLSchemeHandler(server, forURLScheme: HTMLPreview.scheme)
		settings.userContentController.add(server, contentWorld: .defaultClient, name: "rawedit")
		web = PageWebView(frame: bounds, configuration: settings)
		web.pageZoom = zoom
		dress()
		web.navigationDelegate = self
		web.uiDelegate = self
		// A file dropped here is not for the page.
		web.unregisterDraggedTypes()
		web.autoresizingMask = [.width, .height]
		web.onScroll = { [weak self] in self?.uncover() }
		addSubview(web, positioned: .below, relativeTo: cover)
	}

	private func dress() { web.appearance = look == .auto ? nil : NSAppearance(named: look == .dark ? .darkAqua : .aqua) }

	/// Another web view in its place: also when the old one's process hangs in a script.
	private func renew() {
		let hadKeyboard = (window?.firstResponder as? NSView)?.isDescendant(of: web) ?? false
		web.navigationDelegate = nil
		web.uiDelegate = nil
		web.configuration.userContentController.removeAllScriptMessageHandlers()
		web.stopLoading()
		web.removeFromSuperview()
		makeWeb()
		if hadKeyboard { window?.makeFirstResponder(web) }
		load()
	}

	private func load() {
		guard text != nil, !hasFailed else { return }
		loads += 1
		let mine = loads
		let isSeen = isReady
		isReady = false
		guard usesNetwork || HTMLPreview.noNetwork != nil else {
			// Without the rules that keep it from the network the page is not loaded at all.
			Task { [weak self] in
				await HTMLPreview.makeRules()
				guard let self, mine == self.loads else { return }
				if HTMLPreview.noNetwork == nil { self.hasFailed = true } else { self.load() }
			}
			return
		}
		waiting = mine
		guard runsScripts, isSeen, cover == nil else { return start(mine) }
		web.takeSnapshot(with: nil) { [weak self] image, _ in
			onMain {
				guard let self, self.waiting == mine else { return }
				if let image { self.cover(with: image) }
				self.start(mine)
			}
		}
		// A page that hangs gives no picture.
		after(0.25) { $0.start(mine) }
	}

	private func after(_ seconds: Double, _ body: @escaping @MainActor (HTMLPreview) -> Void) {
		Task { [weak self] in
			try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
			if let self { body(self) }
		}
	}

	private func cover(with image: NSImage) {
		let view = CoverView(frame: bounds)
		view.image = image
		view.imageScaling = .scaleNone
		view.imageAlignment = .alignTopLeft
		view.autoresizingMask = [.width, .height]
		addSubview(view)
		cover = view
	}

	private func uncover() {
		cover?.removeFromSuperview()
		cover = nil
	}

	private func start(_ mine: Int) {
		guard waiting == mine else { return }
		waiting = nil
		server.usesNetwork = usesNetwork
		let content = web.configuration.userContentController
		content.removeAllUserScripts()
		content.removeAllContentRuleLists()
		if !usesNetwork {
			if let rules = HTMLPreview.noNetwork { content.add(rules) }
			// The rules are about loading; this is the one way around that.
			content.addUserScript(WKUserScript(
				source: "for (const name of ['RTCPeerConnection', 'webkitRTCPeerConnection']) delete globalThis[name];",
				injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
		}
		content.addUserScript(WKUserScript(
			source: HTMLPreview.script(marks, runsScripts: runsScripts, top: hasToFollow ? nil : top, place: place), injectionTime: .atDocumentEnd, forMainFrameOnly: true,
			in: .defaultClient))
		hasToFollow = false
		web.load(URLRequest(url: address, cachePolicy: .reloadIgnoringLocalCacheData))

		// Not for longer, also if a picture of the page is slow to come.
		after(1.5) { if $0.loads == mine { $0.uncover() } }
		let patience = patience
		after(patience) {
			guard mine == $0.loads, $0.arrived < mine, !$0.hasFailed else { return }
			// The process does not answer: most likely a script of the page before goes round for ever.
			$0.patience = min(patience * 2, 60)
			$0.renew()
		}
	}

	/// What keeps a page from the network; nil until it was made.
	private static var noNetwork: WKContentRuleList?

	private static func makeRules() async {
		guard noNetwork == nil else { return }
		let rules = ["^https?:", "^wss?:", "^ftp:"].map { "{\"trigger\":{\"url-filter\":\"\($0)\"},\"action\":{\"type\":\"block\"}}" }
		await withCheckedContinuation { done in
			WKContentRuleListStore.default().compileContentRuleList(
				forIdentifier: "rawedit-no-network", encodedContentRuleList: "[\(rules.joined(separator: ","))]"
			) { made, _ in
				onMain { noNetwork = made }
				done.resume()
			}
		}
	}

	// MARK: Moving

	/// Goes along with the text: `line` (from 1, with a fraction) is at the top of the editor.
	public func follow(line: Double, atEnd: Bool) {
		place = (line, atEnd)
		hasToFollow = !isReady
		guard isReady else { return }
		uncover()
		web.callAsyncJavaScript("rawedit.follow(line, atEnd)", arguments: ["line": line, "atEnd": atEnd], in: nil, in: .defaultClient)
	}

	private func pageTold(_ message: Any) {
		guard let message = message as? [String: Any] else { return }
		if let y = message["top"] as? Double { top = y }
		if message["settled"] != nil, arrived == loads { uncover() }
		if message["ready"] != nil {
			isReady = true
			if let place, hasToFollow { follow(line: place.line, atEnd: place.atEnd) }
		}
	}

	// MARK: What the page asks for

	public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
		arrived = loads
		patience = 3
	}

	/// The system may stop the page's process at any time, and then it is made again. If that
	/// happens again soon with the same text, the text is the likely cause.
	public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
		isReady = false
		let isRepeated = lastStop.map { Date().timeIntervalSince($0) < 60 } ?? false
		lastStop = Date()
		uncover()
		if isRepeated { hasFailed = true } else { load() }
	}

	// The asynchronous form: that of the other one's handler differs between SDKs.
	public func webView(
		_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences
	) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
		preferences.allowsContentJavaScript = runsScripts
		return (mayGo(action) ? .allow : .cancel, preferences)
	}

	private func mayGo(_ action: WKNavigationAction) -> Bool {
		guard let url = action.request.url else { return false }
		let scheme = url.scheme?.lowercased() ?? ""
		if let frame = action.targetFrame, !frame.isMainFrame {
			return [HTMLPreview.scheme, "about", "data", "blob"].contains(scheme) || usesNetwork && ["http", "https"].contains(scheme)
		}
		if action.targetFrame != nil, scheme == HTMLPreview.scheme, url.path == address.path { return true }
		if action.navigationType != .formSubmitted { open(url) }
		return false
	}

	/// `window.open`, and links to another window.
	public func webView(
		_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
		windowFeatures: WKWindowFeatures
	) -> WKWebView? { nil }

	/// Only for the user: a script could otherwise send anything out through the browser.
	func open(_ url: URL) {
		guard web.hasJustBeenUsed else { return }
		web.lastUse = nil
		switch url.scheme?.lowercased() {
		case HTMLPreview.scheme: if let file = server.file(at: url) { source.openFile(file) }
		case "http", "https", "mailto": if let open = source.openAddress { open(url) } else { NSWorkspace.shared.open(url) }
		default: break
		}
	}
}

/// Lets everything through to the page behind it.
private final class CoverView: NSImageView {
	override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Knows whether the user has just done something in it.
final class PageWebView: WKWebView {
	var onScroll: () -> Void = {}
	var lastUse: Date?
	var hasJustBeenUsed: Bool { lastUse.map { Date().timeIntervalSince($0) < 1 } ?? false }

	override func mouseDown(with event: NSEvent) { lastUse = Date(); super.mouseDown(with: event) }
	override func mouseUp(with event: NSEvent) { lastUse = Date(); super.mouseUp(with: event) }
	override func otherMouseUp(with event: NSEvent) { lastUse = Date(); super.otherMouseUp(with: event) }
	override func scrollWheel(with event: NSEvent) { onScroll(); super.scrollWheel(with: event) }
	override func keyDown(with event: NSEvent) { lastUse = Date(); super.keyDown(with: event) }
	override func didCloseMenu(_ menu: NSMenu, with event: NSEvent?) { lastUse = Date(); super.didCloseMenu(menu, with: event) }
}

/// Answers the page's requests: the text that is edited for the page itself, files of the site for the rest.
@MainActor
final class PageServer: NSObject {
	var page: (path: String, data: Data, type: String)?
	var folder: URL?
	var usesNetwork = false
	var load: @Sendable (URL) async -> HTMLFiles.File? = { _ in nil }
	var onMessage: (Any) -> Void = { _ in }
	/// Requests that still want an answer: WebKit takes none for one it has stopped.
	private var open: Set<ObjectIdentifier> = []

	/// The file that an address on the page stands for; nil if it would be outside of the folder.
	func file(at url: URL) -> URL? {
		guard let folder else { return nil }
		let names = url.path(percentEncoded: false).split(separator: "/").map(String.init)
		guard !names.contains(".."), !names.contains(where: { $0.contains("\0") }) else { return nil }
		return names.reduce(folder) { $0.appendingPathComponent($1) }
	}

	func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
		guard let url = task.request.url else { return task.didFailWithError(URLError(.badURL)) }
		if let page, page.path == url.path(percentEncoded: false) { return answer(task, url, (page.data, page.type + ";charset=utf-8")) }
		guard let file = file(at: url) else { return answer(task, url, nil) }
		let id = ObjectIdentifier(task)
		open.insert(id)
		let load = load
		Task {
			let found = await Task.detached(priority: .userInitiated) { await load(file) }.value
			// `task` is kept by this closure, so nothing else can have its id meanwhile.
			guard open.remove(id) != nil else { return }
			answer(task, url, found)
		}
	}

	private func answer(_ task: WKURLSchemeTask, _ url: URL, _ file: HTMLFiles.File?) {
		var data = file?.data ?? Data("Not found".utf8)
		let type = file?.type ?? "text/plain"
		if !usesNetwork, type.contains("html") { data = HTMLMarks.withoutConnections(data) }
		let fields = [
			"Content-Type": type, "Content-Length": "\(data.count)", "Cache-Control": "no-store",
			"X-DNS-Prefetch-Control": usesNetwork ? "on" : "off",
		]
		task.didReceive(HTTPURLResponse(url: url, statusCode: file == nil ? 404 : 200, httpVersion: "HTTP/1.1", headerFields: fields)!)
		task.didReceive(data)
		task.didFinish()
	}

	func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) { open.remove(ObjectIdentifier(task)) }

	func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) { onMessage(message.body) }
}

extension HTMLPreview {
	/// Ours, in a world that the page cannot reach. It runs before the page is first seen, so a page that was made again
	/// shows at once where the one before stood.
	static func script(_ marks: HTMLMarks, runsScripts: Bool, top: Double?, place: (line: Double, atEnd: Bool)?) -> String {
		let known: [String: Any] = [
			"start": marks.start, "end": marks.end, "runsScripts": runsScripts, "names": marks.names.map { [$0.name, $0.line] as [Any] },
			"top": top ?? NSNull(), "place": place.map { ["line": $0.line, "atEnd": $0.atEnd] as [String: Any] } ?? NSNull(),
		]
		let data = (try? JSONSerialization.data(withJSONObject: known)) ?? Data("{}".utf8)
		return "(known => {\n\(body)\n})(\(String(decoding: data, as: UTF8.self)));"
	}

	/// `marks`: places known in both, as [line of the text, height in the page], both only growing. They are measured
	/// again when the page has another size, such as after a picture has arrived.
	private static let body = """
		const page = () => document.scrollingElement || document.documentElement;
		const tell = what => webkit.messageHandlers.rawedit.postMessage(what);
		let marks = [], measured = '', place = known.place, target = null, isMoving = false, isLeft = false;

		const measure = () => {
			const size = page().scrollHeight + 'x' + innerWidth;
			if (size === measured) return;
			measured = size;
			marks = [[known.start, 0]];
			for (const [name, line] of known.names) {
				const one = document.getElementById(name), last = marks[marks.length - 1];
				if (!one || line <= last[0] || line >= known.end || !one.getClientRects().length) continue;
				const y = one.getBoundingClientRect().top + page().scrollTop;
				if (y >= last[1] && y <= page().scrollHeight) marks.push([line, y]);
			}
			marks.push([known.end, page().scrollHeight]);
		};
		const height = line => {
			if (line <= marks[0][0]) return 0;
			let low = 0, high = marks.length - 1;
			if (line >= marks[high][0]) return marks[high][1];
			while (high - low > 1) {
				const middle = (low + high) >> 1;
				if (marks[middle][0] <= line) low = middle; else high = middle;
			}
			const [a, b] = [marks[low], marks[high]];
			return a[1] + (b[1] - a[1]) * (line - a[0]) / (b[0] - a[0]);
		};
		const set = y => page().scrollTo({ top: y, behavior: 'instant' });
		const step = () => {
			isMoving = false;
			if (target === null) return;
			const before = page().scrollTop, rest = target - before;
			if (Math.abs(rest) >= 2) set(before + rest * 0.3 + Math.sign(rest));
			if (Math.abs(rest) < 2 || page().scrollTop === before) { set(target); target = null; return; }
			isMoving = true;
			requestAnimationFrame(step);
		};
		const go = (y, isSmooth) => {
			y = Math.max(0, Math.min(y, page().scrollHeight - innerHeight));
			if (!isSmooth || document.hidden || Math.abs(y - page().scrollTop) > 2 * innerHeight) {
				target = null;
				set(y);
				return;
			}
			target = y;
			if (!isMoving) { isMoving = true; requestAnimationFrame(step); }
		};
		const settle = isSmooth => {
			if (!place) return;
			measure();
			go(place.atEnd ? page().scrollHeight : height(place.line), isSmooth);
		};
		// Where the page before this one stood; without one, where the text is.
		const begin = () => { if (isLeft) return; if (known.top !== null) go(known.top, false); else settle(false); };

		// Whoever scrolls the page itself is not pulled back until the text moves again.
		for (const name of ['wheel', 'mousedown', 'keydown']) {
			addEventListener(name, () => { isLeft = true; place = null; target = null; }, { passive: true, capture: true });
		}
		let isTold = true;
		addEventListener('scroll', () => {
			if (!isTold) return;
			isTold = false;
			setTimeout(() => { isTold = true; tell({ top: page().scrollTop }); }, 50);
		}, { passive: true });
		addEventListener('load', () => { if (isLeft) settle(false); else begin(); setTimeout(() => tell({ settled: true }), 250); });

		globalThis.rawedit = {
			follow(line, atEnd) { isLeft = true; place = { line, atEnd }; settle(true); },
			state() { measure(); return { top: page().scrollTop, height: page().scrollHeight, view: innerHeight, marks }; },
		};
		// WebKit reads the page as if its scripts ran, so what it has for when they do not is still only text.
		if (!known.runsScripts) for (const one of document.querySelectorAll('noscript')) one.outerHTML = one.textContent;
		begin();
		tell({ ready: true, top: page().scrollTop });
		"""
}
#endif

// The SDKs before Swift 6.1 do not say that these are only called on the main thread.
// Not inside the condition above: where that is false, Swift 5.9 would read this syntax
// of Swift 6 and stop.
#if canImport(AppKit) && compiler(>=6.0) && !compiler(>=6.1)
extension HTMLPreview: @preconcurrency WKNavigationDelegate, @preconcurrency WKUIDelegate {}
extension PageServer: @preconcurrency WKURLSchemeHandler, @preconcurrency WKScriptMessageHandler {}
#elseif canImport(AppKit)
extension HTMLPreview: WKNavigationDelegate, WKUIDelegate {}
extension PageServer: WKURLSchemeHandler, WKScriptMessageHandler {}
#endif
