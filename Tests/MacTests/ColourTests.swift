import AppKit
import Foundation
import Testing
import RawEditEditor
import RawEditSession
@testable import RawEditMac

/// How many of the picture's pixels have a clear colour of their own (not black, white or grey).
@MainActor
private func tintedPixels(_ image: NSBitmapImageRep) -> Int {
    var count = 0
    for y in stride(from: 0, to: image.pixelsHigh, by: 2) {
        for x in stride(from: 0, to: image.pixelsWide, by: 2) {
            guard let colour = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
            let parts = [colour.redComponent, colour.greenComponent, colour.blueComponent]
            if parts.max()! - parts.min()! > 0.25 { count += 1 }
        }
    }
    return count
}

/// For looking at (`RAWEDIT_SNAPSHOT_DIR`): Markdown with its signs and letters.
@MainActor
@Test func markdownIsDrawnBoldAndItalic() throws {
	let controller = try makeWindow("""
		# Cím **félkövér** szóval

		**félkövér**, __ez is__, *dőlt*, _ez is_, ***mindkettő***, `kód **nem**`, ~~áthúzott~~
		**kívül félkövér, *belül dőlt is* és tovább
		a következő sorban**, <u>aláhúzás nincs</u>

		| *a* | **b** |
		|-----|-------|
		""")
	controller.window.appearance = NSAppearance(named: .aqua)
	controller.refresh()
	let plain = try #require(snapshot(controller.window.contentView!, "9-markdown-plain"))
	controller.session.editor.chooseLanguage(forPath: "a.md")
	controller.refresh()
	let styled = try #require(snapshot(controller.window.contentView!, "9-markdown"))
	#expect(tintedPixels(styled) > tintedPixels(plain))
}

@MainActor
@Test func syntaxColoursAreDrawnInLightAndDarkWindows() throws {
    let json = """
        {
          "name": "RawEdit", "size": 12345, "ratio": -0.5e3, "ok": true, "none": null,
          "list": [1, 2, 3], "text": "árvíztűrő \\"tükörfúrógép\\"" // comment
        }
        """
    let xml = """
        <?xml version="1.0"?>
        <svg:root width="10" name='x'><!-- comment -->
          <item id="1">text &amp; more</item><![CDATA[ a < b ]]>
          <style>a.b { color: red; margin: 0 4px }</style>
        </svg:root>
        """
    let controller = try makeWindow(json + "\n" + xml + "\n")
    controller.window.appearance = NSAppearance(named: .aqua)
    controller.refresh()
    let plain = try #require(snapshot(controller.window.contentView!, "8-plain"))

    controller.session.editor.chooseLanguage(forPath: "sample.json")
    controller.refresh()
    let light = try #require(snapshot(controller.window.contentView!, "8-json-light"))
    #expect(tintedPixels(light) > tintedPixels(plain) + 300)

    controller.session.editor.chooseLanguage(forPath: "sample.xml")
    controller.window.appearance = NSAppearance(named: .darkAqua)
    controller.refresh()
    let dark = try #require(snapshot(controller.window.contentView!, "8-xml-dark"))
    #expect(tintedPixels(dark) > tintedPixels(plain) + 300)

    // A selection is drawn in the selection's colours, whatever the text is.
    controller.window.appearance = NSAppearance(named: .aqua)
    controller.perform(.selectAll)
    controller.refresh()
    _ = snapshot(controller.window.contentView!, "8-xml-selected")
}
