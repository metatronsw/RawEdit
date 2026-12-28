import Foundation
import Testing
import RawEditCore
import RawEditEditor
import RawEditSession

@Test func syntaxColoursFollowTheFileNameAndTheSwitch() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("rawedit-colour-option-\(getpid())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    func write(_ name: String, _ text: String) throws -> String {
        let path = folder.appendingPathComponent(name).path
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
        return path
    }
    /// Whether any cell of the first row is coloured.
    func isColoured(_ session: Session) throws -> Bool {
        let frame = try session.editor.render()
        return (0..<frame.columns).contains { frame[$0, 0].style.token != .none }
    }
    let json = try write("data.json", "{\"a\": [1, true]}\n")
    let text = try write("data.txt", "{\"a\": [1, true]}\n")

    #expect(try isColoured(LaunchOptions().makeSession(path: json)))
    #expect(try !isColoured(LaunchOptions().makeSession(path: text)))
    #expect(try !isColoured(LaunchOptions().makeSession(path: nil)))
    // A file that does not exist yet is coloured by the name it will have.
    #expect(try LaunchOptions().makeSession(path: folder.appendingPathComponent("new.xml").path).editor.language != nil)

    guard case .run(let options) = LaunchOptions.parse(["--no-color", json]) else {
        Issue.record("not parsed")
        return
    }
    #expect(!options.syntaxColors && options.paths == [json])
    #expect(try !isColoured(options.makeSession(path: json)))
    #expect(LaunchOptions.usage.contains("--no-color"))

    // Saved under another name, the document is coloured by the new name.
    let session = try LaunchOptions().makeSession(path: text)
    session.confirmsOverwrite = false
    session.perform(.saveAs(path: folder.appendingPathComponent("copy.json").path))
    #expect(try isColoured(session))
    let plain = try options.makeSession(path: text)
    plain.confirmsOverwrite = false
    plain.perform(.saveAs(path: folder.appendingPathComponent("copy2.json").path))
    #expect(try !isColoured(plain))
}
