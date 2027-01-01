import CoreGraphics
import Foundation
import ImageIO
import RawEditPage
import RawEditViews

#if canImport(AppKit)
import AppKit
#endif

/// Everything about a page that is on screen but the view itself: its text, where it is scrolled to, what is
/// selected, its pictures. The views for macOS and iOS only pass events to it and let it draw.
@MainActor
final class PageController {
	/// A place between two characters of an item.
	struct Place: Comparable {
		var item: Int
		var offset: Int
		static func < (one: Place, other: Place) -> Bool { (one.item, one.offset) < (other.item, other.offset) }
	}
	enum Unit { case character, word, item }

	var source: MarkdownSource {
		didSet {
			if source.folder != oldValue.folder { pictures = [:]; rebuild() }
		}
	}
	var fonts: MarkdownFonts { didSet { painter = PagePainter(PageFontBook(fonts)); rebuild() } }
	var style = PageStyle() { didSet { if style != oldValue { rebuild() } } }
	var zoom: CGFloat = 1 { didSet { if zoom != oldValue { rebuild() } } }

	/// Something is to be drawn anew.
	var onChange: () -> Void = {}
	var onHeadingsChanged: (() -> Void)?
	/// Glides only while somebody sees it.
	var isSeen: () -> Bool = { false }

	private(set) var headings: [MarkdownHeading] = []
	private(set) var layout: PageLayout?
	private(set) var position = PagePosition()
	private(set) var size = CGSize.zero
	private var painter: PagePainter

	init(source: MarkdownSource, fonts: MarkdownFonts = .system) {
		self.source = source
		self.fonts = fonts
		painter = PagePainter(PageFontBook(fonts))
	}

	// MARK: Content

	private var latest = 0
	private var isMaking = false
	private var waiting: [UInt8]?
	private var shown: PageContent?

	/// Makes the page in the background. Of several texts only the newest matters.
	func show(_ text: [UInt8]) {
		guard !isMaking else { waiting = text; return }
		isMaking = true
		let old = shown
		Task { [weak self] in
			let made = await Task.detached(priority: .userInitiated) { PageController.make(text, old) }.value
			guard let self else { return }
			self.isMaking = false
			if let next = self.waiting {
				self.waiting = nil
				// What was made is shown all the same: with quick typing the page would never change.
				self.take(made)
				return self.show(next)
			}
			self.take(made)
		}
	}

	private struct Made: Sendable {
		let content: PageContent
		let headings: [MarkdownHeading]
		/// The first line that differs from the text before, and by how many lines what is after it has moved.
		let changed: (line: Int, by: Int)
	}

	private nonisolated static func make(_ text: [UInt8], _ old: PageContent?) -> Made {
		let content = PageContent(text)
		let headings = content.headings.map { one -> MarkdownHeading in
			var title = String.UnicodeScalarView()
			title.append(contentsOf: one.title)
			return MarkdownHeading(level: one.level, title: String(title).trimmingCharacters(in: .whitespaces), line: one.line)
		}
		var changed = (line: Int.max, by: 0)
		if let old {
			let before = old.document.bytes
			let same = before.withUnsafeBufferPointer { a in
				text.withUnsafeBufferPointer { b -> Int in
					let count = min(a.count, b.count)
					var at = 0
					while at + 4096 <= count, memcmp(a.baseAddress! + at, b.baseAddress! + at, 4096) == 0 { at += 4096 }
					while at < count, a[at] == b[at] { at += 1 }
					return at
				}
			}
			func lines(_ bytes: ArraySlice<UInt8>) -> Int { bytes.reduce(0) { $0 + ($1 == 10 ? 1 : 0) } }
			changed = (lines(text[..<same]) + 1, lines(text[same...]) - lines(before[same...]))
		}
		return Made(content: content, headings: headings, changed: changed)
	}

	private func take(_ made: Made) {
		// The same part of the text stays in view.
		var line = layout.map { $0.line(of: position) } ?? 1
		if Int(line) > made.changed.line { line = max(line + Double(made.changed.by), Double(made.changed.line)) }
		let wasAtStart = position == PagePosition()
		shown = made.content
		asides = [:]
		selection = nil
		matches = []
		current = nil
		rebuild(line: wasAtStart ? 1 : line)
		if let wanted = searched { find(wanted, isNew: false) }
		if headings != made.headings {
			headings = made.headings
			onHeadingsChanged?()
		}
	}

	private func rebuild(line: Double? = nil) {
		guard let shown, size.width > 0 else { return }
		let line = line ?? layout.map { $0.line(of: position) } ?? 1
		var style = style
		style.size *= Double(zoom)
		stopGliding()
		layout = PageLayout(shown, style: style, width: size.width, fonts: painter.book.widths) { [weak self] address in
			onMain { self?.pictureSize(address) }
		}
		position = line > 1 ? layout!.position(ofLine: line) : PagePosition()
		if place != nil { settle(isSmooth: false) }
		position = layout!.settled(position, view: size.height)
		onChange()
	}

	func resize(_ new: CGSize) {
		guard new != size, new.width > 0, new.height > 0 else { return }
		let old = size
		size = new
		if old.width != new.width || layout == nil { return rebuild() }
		if place != nil { settle(isSmooth: false) }
		if let layout { position = layout.settled(position, view: new.height) }
		onChange()
	}

	// MARK: Moving

	/// Where the editor beside it is; until somebody scrolls the page itself.
	private var place: (line: Double, atEnd: Bool)?
	private var target: PagePosition?
	private var glide: Timer?

	func follow(line: Double, atEnd: Bool) {
		place = (line, atEnd)
		settle(isSmooth: true)
	}

	private func settle(isSmooth: Bool) {
		guard let layout, let place else { return }
		let wanted = place.atEnd ? endPosition : layout.position(ofLine: place.line)
		go(to: layout.settled(wanted, view: size.height), isSmooth: isSmooth)
	}

	var endPosition: PagePosition { PagePosition(item: max((shown?.items.count ?? 1) - 1, 0), offset: 1e9) }

	func go(to wanted: PagePosition, isSmooth: Bool) {
		guard let layout else { return }
		guard isSmooth, isSeen(), abs(layout.y(of: wanted) - layout.y(of: position)) <= 2 * size.height else {
			stopGliding()
			if position != wanted { position = wanted; onChange() }
			return
		}
		target = wanted
		guard glide == nil else { return }
		let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in onMainThread { self?.step() } }
		RunLoop.main.add(timer, forMode: .common)
		glide = timer
	}

	private func step() {
		guard let layout, let target else { return stopGliding() }
		let rest = layout.y(of: target) - layout.y(of: position)
		if abs(rest) < 2 {
			position = target
			stopGliding()
		} else {
			let next = layout.moved(position, by: rest * 0.3 + (rest > 0 ? 1 : -1), view: size.height)
			if next == position { position = target; stopGliding() } else { position = next }
		}
		onChange()
	}

	private func stopGliding() {
		glide?.invalidate()
		glide = nil
		target = nil
	}

	/// By the user: the page does not go along with the editor until that moves again.
	func scroll(by points: Double) {
		guard let layout else { return }
		place = nil
		stopGliding()
		let next = layout.moved(position, by: points, view: size.height)
		if next != position { position = next; onChange() }
	}

	/// 0 is the start, 1 the end.
	func scroll(toPart part: Double) {
		guard let layout else { return }
		place = nil
		stopGliding()
		position = part >= 1
			? layout.settled(endPosition, view: size.height)
			: layout.settled(layout.position(at: part * max(layout.height - size.height, 0)), view: size.height)
		onChange()
	}

	/// How much of the page is in view, and how far it is scrolled; nil: all of it is.
	var scrollPart: (proportion: Double, part: Double)? {
		guard let layout, layout.height > size.height + 0.5 else { return nil }
		let isAtEnd = layout.settled(PagePosition(item: position.item, offset: position.offset + 1), view: size.height) == position
		return (size.height / layout.height, isAtEnd ? 1 : min(max(layout.y(of: position) / (layout.height - size.height), 0), 1))
	}

	func scroll(toItem item: Int, room: Double = 8) {
		guard let layout, layout.content.items.indices.contains(item) else { return }
		place = nil
		go(to: layout.settled(PagePosition(item: item, offset: max(layout.gap(item) - room, 0)), view: size.height), isSmooth: false)
	}

	func scroll(toHeading index: Int) {
		guard let shown, shown.headings.indices.contains(index) else { return }
		scroll(toItem: shown.headings[index].item)
	}

	/// The line of the text (from 1) at a height of the view.
	func line(atHeight y: Double) -> Int? {
		guard let layout, let place = self.place(at: CGPoint(x: 0, y: y)) else { return nil }
		guard let one = layout.visible(from: position, view: size.height).first(where: { $0.box.item == place.item }) else { return nil }
		return Int(layout.line(of: PagePosition(item: place.item, offset: layout.gap(place.item) + max(y - one.y, 0))))
	}

	// MARK: Sideways

	private(set) var asides: [Int32: Double] = [:]

	/// The part of the page under a point that moves sideways, if there is one.
	private func moving(at point: CGPoint) -> (block: Int32, most: Double)? {
		guard let layout, let one = box(at: point.y), one.box.movesSideways, let block = layout.block(movedWith: one.box.item) else { return nil }
		return (block, one.box.width - one.box.room)
	}

	/// False: nothing there moves sideways, or no further.
	func scrollAside(at point: CGPoint, by points: Double) -> Bool {
		guard let (block, most) = moving(at: point) else { return false }
		let old = asides[block] ?? 0, new = min(max(old + points, 0), most)
		guard new != old else { return false }
		asides[block] = new
		onChange()
		return true
	}
	func movesSideways(at point: CGPoint) -> Bool { moving(at: point) != nil }

	// MARK: Pictures

	private enum Picture { case asked, none, ready(CGImage, CGSize) }
	private var pictures: [[UInt8]: Picture] = [:]

	private func pictureSize(_ address: [UInt8]) -> (width: Double, height: Double)? {
		switch pictures[address] {
		case .ready(_, let size)?: return (Double(size.width), Double(size.height))
		case nil: load(address)
		default: break
		}
		return nil
	}

	private func load(_ address: [UInt8]) {
		pictures[address] = PageController.Picture.none
		let wanted: @Sendable () async -> MarkdownSource.Image?
		switch MarkdownAddress(address, folder: source.folder) {
		case .file(let file)?:
			let image = source.image
			wanted = { await image(file) }
		case .data(let data)?: wanted = { (data, "") }
		default: return
		}
		pictures[address] = .asked
		let folder = source.folder
		Task { [weak self] in
			let found = await Task.detached(priority: .utility) { () -> (CGImage, CGSize)? in
				guard let image = await wanted() else { return nil }
				return PageController.decode(image.data)
			}.value
			guard let self, self.source.folder == folder, case .asked? = self.pictures[address] else { return }
			self.pictures[address] = found.map { .ready($0.0, $0.1) } ?? Picture.none
			guard found != nil, let layout = self.layout else { return }
			self.forgetFarPictures()
			if layout.pictureChanged(address) {
				if self.place != nil { self.settle(isSmooth: false) }
				self.onChange()
			}
		}
	}

	/// In pixels, all pictures together. Ones that are far from the view are let go of, and loaded again when needed.
	private static let mostPixels = 64 << 20

	private func forgetFarPictures() {
		func pixels() -> Int {
			pictures.values.reduce(0) { if case .ready(let image, _) = $1 { return $0 + image.width * image.height } else { return $0 } }
		}
		guard pixels() > PageController.mostPixels, let layout else { return }
		var near = Set<[UInt8]>()
		for one in layout.kept where abs(one.item - position.item) < 100 { for text in one.texts { for image in text.images { near.insert(image.address) } } }
		for (address, picture) in pictures where !near.contains(address) {
			if case .ready = picture { pictures[address] = nil; _ = layout.pictureChanged(address) }
		}
	}

	/// The picture and its size in points: a pixel is a point, as on the web.
	nonisolated static func decode(_ data: Data) -> (CGImage, CGSize)? {
		if let from = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(from) > 0,
			let facts = CGImageSourceCopyPropertiesAtIndex(from, 0, nil) as? [CFString: Any],
			let width = facts[kCGImagePropertyPixelWidth] as? Double, let height = facts[kCGImagePropertyPixelHeight] as? Double, width > 0, height > 0
		{
			// No larger than a screen can show.
			let options: [CFString: Any] = [
				kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
				kCGImageSourceThumbnailMaxPixelSize: min(max(width, height), 3072),
			]
			guard let image = CGImageSourceCreateThumbnailAtIndex(from, 0, options as CFDictionary) else { return nil }
			let isTurned = (facts[kCGImagePropertyOrientation] as? Int).map { $0 > 4 } ?? false
			return (image, isTurned ? CGSize(width: height, height: width) : CGSize(width: width, height: height))
		}
		#if canImport(AppKit)
		// Drawings (SVG, PDF).
		if let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 {
			let size = image.size, scale = min(2, 3072 / max(size.width, size.height))
			var rect = CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale)
			if let drawn = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) { return (drawn, size) }
		}
		#endif
		return nil
	}

	// MARK: What is where

	func box(at y: Double) -> (box: PageBox, y: Double)? {
		guard let layout else { return nil }
		var found: (box: PageBox, y: Double)?
		for one in layout.visible(from: position, view: size.height) where found == nil || one.y <= y { found = one }
		return found
	}

	/// The nearest place to a point of the view.
	func place(at point: CGPoint) -> Place? {
		guard let (box, y) = box(at: point.y) else { return nil }
		return Place(item: box.item, offset: box.offset(x: point.x, y: point.y - y, aside: aside(box)).offset)
	}

	private func aside(_ box: PageBox) -> Double { layout?.block(movedWith: box.item).flatMap { asides[$0] } ?? 0 }

	/// The link at a point, and what it covers.
	func link(at point: CGPoint) -> (address: [UInt8], item: Int, range: Range<Int>)? {
		guard let (box, y) = box(at: point.y), point.y >= y, point.y < y + box.height,
			let on = box.offset(x: point.x, y: point.y - y, aside: aside(box)).isOn, let link = box.link(at: on)
		else { return nil }
		return (link.address, box.item, link.range)
	}
	func isText(at point: CGPoint) -> Bool {
		guard let (box, y) = box(at: point.y), point.y >= y, point.y < y + box.height else { return false }
		return box.offset(x: point.x, y: point.y - y, aside: aside(box)).isOn != nil
	}

	/// The links of an item with their words.
	func links(_ box: PageBox) -> [(title: String, address: [UInt8])] {
		var found: [(title: String, address: [UInt8])] = []
		var at = 0
		while at < box.length {
			guard let link = box.link(at: at) else { at += 1; continue }
			var title = String.UnicodeScalarView()
			title.append(contentsOf: box.characters(link.range))
			found.append((String(title), link.address))
			at = max(link.range.upperBound, at + 1)
		}
		return found
	}

	var hovered: (item: Int, range: Range<Int>)? {
		didSet { if hovered?.item != oldValue?.item || hovered?.range != oldValue?.range { onChange() } }
	}

	/// Goes where a link leads.
	func open(_ address: [UInt8]) {
		if let item = PageLayout.item(ofNote: address) { return scroll(toItem: item) }
		switch MarkdownAddress(address, folder: source.folder) {
		case .anchor(let name)?:
			let item = shown?.item(named: Array(name.unicodeScalars)) { one in
				let lower = one.properties.lowercaseMapping.unicodeScalars
				return lower.count == 1 ? lower.first! : one
			}
			if let item { scroll(toItem: item) }
		case .file(let file)?: source.openFile(file)
		case .outside(let url)?: outside(url)
		default: break
		}
	}
	/// What the system does with a web address.
	var openOutside: (URL) -> Void = { _ in }
	private func outside(_ url: URL) { if let open = source.openAddress { open(url) } else { openOutside(url) } }

	// MARK: Selection

	private(set) var selection: Range<Place>? { didSet { if selection != oldValue { onChange() } } }
	/// What the selection was begun with, which stays in it.
	private var start: Range<Place>?
	private var unit = Unit.character

	func unit(_ unit: Unit, at place: Place) -> Range<Place> {
		guard let layout else { return place..<place }
		switch unit {
		case .character: return place..<place
		case .word:
			let word = layout.box(place.item).word(at: place.offset)
			return Place(item: place.item, offset: word.lowerBound)..<Place(item: place.item, offset: word.upperBound)
		case .item: return Place(item: place.item, offset: 0)..<Place(item: place.item, offset: layout.box(place.item).length)
		}
	}

	func beginSelection(at place: Place, by unit: Unit) {
		self.unit = unit
		let first = self.unit(unit, at: place)
		start = first
		selection = first.isEmpty ? nil : first
	}

	func extendSelection(to place: Place) {
		guard let start else { return beginSelection(at: place, by: .character) }
		let other = unit(unit, at: place)
		let new = min(start.lowerBound, other.lowerBound)..<max(start.upperBound, other.upperBound)
		selection = new.isEmpty ? nil : new
	}

	func select(_ range: Range<Place>?) {
		start = range
		unit = .character
		selection = range.flatMap { $0.isEmpty ? nil : $0 }
	}

	func selectAll() {
		guard let layout, let last = layout.content.items.indices.last else { return }
		select(Place(item: 0, offset: 0)..<Place(item: last, offset: layout.box(last).length))
	}

	func text(_ range: Range<Place>) -> String {
		guard let layout else { return "" }
		var text = String.UnicodeScalarView()
		text.append(contentsOf: layout.characters(
			from: (range.lowerBound.item, range.lowerBound.offset), to: (range.upperBound.item, range.upperBound.offset)))
		return String(text)
	}

	/// The part of an item that a range covers.
	private func part(_ range: Range<Place>?, of item: Int) -> Range<Int>? {
		guard let range, range.lowerBound.item <= item, range.upperBound.item >= item else { return nil }
		let from = item == range.lowerBound.item ? range.lowerBound.offset : 0
		let to = item == range.upperBound.item ? range.upperBound.offset : Int.max
		return from < to ? from..<to : nil
	}

	/// Where a range is in the view.
	func rects(_ range: Range<Place>) -> [CGRect] {
		guard let layout else { return [] }
		return layout.visible(from: position, view: size.height).flatMap { box, y in
			part(range, of: box.item).map { box.rects($0, aside: aside(box)).map { CGRect($0).offsetBy(dx: 0, dy: y) } } ?? []
		}
	}

	// MARK: Searching

	private(set) var searched: String?
	private(set) var matches: [Range<Place>] = []
	/// The one that it is at.
	private(set) var current: Int?
	var onMatches: (() -> Void)?
	private var search: Task<Void, Never>?
	nonisolated static let mostMatches = 100_000

	/// Looks for a text, whatever its case; nil or nothing takes the marks away.
	func find(_ wanted: String?) { find(wanted, isNew: true) }

	private func find(_ wanted: String?, isNew: Bool) {
		search?.cancel()
		let wanted = wanted.flatMap { $0.isEmpty ? nil : $0 }
		searched = wanted
		guard let wanted, let shown, size.width > 0 else {
			matches = []
			current = nil
			onMatches?()
			return onChange()
		}
		let fonts = fonts, folded = wanted.unicodeScalars.map(PageController.folded)
		// Pictures that are there have no words.
		var sizes: Set<[UInt8]> = []
		for case (let address, .ready) in pictures { sizes.insert(address) }
		let known = sizes
		search = Task { [weak self] in
			let work = Task.detached(priority: .userInitiated) { () -> [Range<Place>] in
				let book = PageFontBook(fonts)
				let layout = PageLayout(shown, style: PageStyle(), width: 500, fonts: book.widths) { known.contains($0) ? (1, 1) : nil }
				var found: [Range<Place>] = []
				for item in shown.items.indices {
					if item % 64 == 0, Task.isCancelled { return [] }
					for (start, letters) in layout.letters(of: item) where letters.count >= folded.count {
						let text = letters.map(PageController.folded)
						var at = 0
						while at + folded.count <= text.count {
							if text[at] == folded[0], text[at..<at + folded.count].elementsEqual(folded) {
								found.append(Place(item: item, offset: start + at)..<Place(item: item, offset: start + at + folded.count))
								at += folded.count
							} else {
								at += 1
							}
						}
					}
					if found.count >= PageController.mostMatches { break }
				}
				return found
			}
			let found = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
			guard let self, !Task.isCancelled else { return }
			self.matches = found
			// From where the view is.
			let here = Place(item: self.position.item, offset: 0)
			self.current = found.isEmpty ? nil : found.firstIndex { $0.lowerBound >= here } ?? 0
			self.onMatches?()
			if isNew { self.showCurrent() }
			self.onChange()
		}
	}

	private nonisolated static func folded(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
		if scalar.value < 0x80 { return ("A"..."Z").contains(scalar) ? Unicode.Scalar(UInt8(scalar.value) | 0x20) : scalar }
		let lower = scalar.properties.lowercaseMapping.unicodeScalars
		return lower.count == 1 ? lower.first! : scalar
	}

	func findNext(backward: Bool) {
		guard let now = current, !matches.isEmpty else { return }
		current = (now + (backward ? matches.count - 1 : 1)) % matches.count
		showCurrent()
		onMatches?()
		onChange()
	}

	private func showCurrent() {
		guard let current, let layout else { return }
		reveal(matches[current].lowerBound, layout)
	}

	/// Scrolls so that a place is well in view.
	private func reveal(_ wanted: Place, _ layout: PageLayout) {
		let box = layout.box(wanted.item)
		guard let rect = box.rects(wanted.offset..<wanted.offset + 1).first else { return }
		if let one = layout.visible(from: position, view: size.height).first(where: { $0.box.item == wanted.item }),
			one.y + rect.y > 20, one.y + rect.y + rect.height < size.height - 20
		{ return }
		place = nil
		let offset = layout.gap(wanted.item) + rect.y - size.height / 3
		go(to: layout.moved(PagePosition(item: wanted.item, offset: 0), by: offset, view: size.height), isSmooth: false)
	}

	/// The matches of one item; they are in order.
	private func matches(in item: Int) -> [(range: Range<Int>, isCurrent: Bool)] {
		guard !matches.isEmpty else { return [] }
		var low = 0, high = matches.count
		while low < high {
			let middle = (low + high) / 2
			if matches[middle].lowerBound.item < item { low = middle + 1 } else { high = middle }
		}
		var found: [(range: Range<Int>, isCurrent: Bool)] = []
		while low < matches.count, matches[low].lowerBound.item == item {
			found.append((matches[low].lowerBound.offset..<matches[low].upperBound.offset, low == current))
			low += 1
		}
		return found
	}

	// MARK: Drawing

	func draw(in context: CGContext, scale: CGFloat, palette: PagePalette, isActive: Bool) {
		guard let layout else {
			context.setFillColor(palette.paper)
			return context.fill(CGRect(origin: .zero, size: size))
		}
		var state = self.state
		state.isActive = isActive
		state.hovered = hovered
		state.asides = asides
		let selection = selection
		state.selection = { [unowned self] item in onMain { self.part(selection, of: item) } }
		state.matches = { [unowned self] item in onMain { self.matches(in: item) } }
		painter.draw(layout, from: position, size: size, in: context, scale: scale, palette: palette, state: state)
	}

	private var state: PagePainter.State {
		var state = PagePainter.State()
		state.picture = { [unowned self] address in
			onMain { if case .ready(let image, _)? = self.pictures[address] { return image } else { return nil } }
		}
		return state
	}

	// MARK: Printing

	/// Where the sheets begin, for paper of this size; nothing is cut if it fits a sheet.
	func sheets(_ paper: CGSize) -> (layout: PageLayout, starts: [PagePosition])? {
		guard let shown else { return nil }
		var style = style
		style.side = 0
		style.top = 0
		style.bottom = 0
		let layout = PageLayout(shown, style: style, width: paper.width, fonts: painter.book.widths) { [weak self] address in
			onMain { self?.pictureSize(address) }
		}
		var starts = [PagePosition()]
		var used = 0.0
		for item in shown.items.indices {
			let box = layout.box(item), gap = layout.gap(item)
			var whole = gap + box.height
			// A heading does not stay behind alone.
			if box.kind == .heading, item + 1 < shown.items.count { whole += layout.gap(item + 1) + min(layout.box(item + 1).height, 60) }
			if used + whole <= paper.height { used += gap + box.height; continue }
			if whole <= paper.height {
				starts.append(PagePosition(item: item, offset: gap))
				used = box.height
				continue
			}
			// Longer than a sheet: broken between its lines.
			var top = -used
			for text in box.texts.prefix(1) {
				for line in text.lines {
					let bottom = gap + text.top + line.top + line.height
					if bottom - top > paper.height {
						top = gap + text.top + line.top
						starts.append(PagePosition(item: item, offset: top))
					}
				}
			}
			used = gap + box.height - top
			if used > paper.height { used = paper.height }
		}
		return (layout, starts)
	}

	func drawSheet(_ number: Int, of sheets: (layout: PageLayout, starts: [PagePosition]), size: CGSize, in context: CGContext) {
		guard sheets.starts.indices.contains(number) else { return }
		let end = number + 1 < sheets.starts.count ? sheets.starts[number + 1] : nil
		var height = size.height
		if let end { height = min(height, sheets.layout.y(of: end) - sheets.layout.y(of: sheets.starts[number])) }
		painter.draw(
			sheets.layout, from: sheets.starts[number], size: CGSize(width: size.width, height: height), in: context, scale: 4, palette: .light,
			state: state)
	}
}

/// The layout and the painter only call back on the main thread, where they are used.
func onMain<Result>(_ body: @MainActor () -> Result) -> Result {
	let result = Kept<Result>()
	onMainThread { result.value = body() }
	return result.value!
}
/// (Written and read by the same thread.)
private final class Kept<Value>: @unchecked Sendable { var value: Value? }
