import AppKit

/// The title bar as high as that of Xcode (38 points): the name and its folder at the left, the button for the page at the right.
extension DocumentWindowController: NSToolbarDelegate, NSToolbarItemValidation {
	static let pageItem = NSToolbarItem.Identifier("page")

	func addToolbar() {
		let toolbar = NSToolbar(identifier: "document")
		toolbar.delegate = self
		toolbar.displayMode = .iconOnly
		toolbar.allowsUserCustomization = false
		window.toolbar = toolbar
		window.toolbarStyle = .unifiedCompact
	}

	func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace, Self.pageItem] }
	func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }

	func toolbar(
		_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar isInserted: Bool
	) -> NSToolbarItem? {
		guard identifier == Self.pageItem else { return nil }
		let item = NSToolbarItem(itemIdentifier: identifier)
		item.label = "Preview"
		item.image = NSImage(systemSymbolName: "sidebar.trailing", accessibilityDescription: "Preview")
		item.isBordered = true
		item.target = self
		item.action = #selector(togglePage(_:))
		return item
	}

	func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
		guard item.itemIdentifier == Self.pageItem else { return true }
		let tip = pageKind == nil ? "Only Markdown and HTML files have a preview" : split.mode == .source ? "Show the preview" : "Hide the preview"
		if item.toolTip != tip { item.toolTip = tip }
		return pageKind != nil
	}
}
