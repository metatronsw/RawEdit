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

/// Whether the cells of the first row are all comment (a `#!` line in a shell script).
private func firstRowIsComment(_ session: Session, count: Int) throws -> Bool {
    let frame = try session.editor.render()
    let gutter = session.editor.gutterWidth
    return (gutter..<gutter + count).allSatisfy { frame[$0, 0].style.token == .comment }
}

@Test func aShebangLineChoosesTheLanguageAtOpenAndAfterSaving() throws {
    let dir = TempDir()

    // At open: a name that tells nothing, a name that tells something else, and other interpreters.
    let script = try Harness(path: dir.file("run", "#!/bin/sh\necho hi\n"))
    #expect(script.editor.language != nil)
    #expect(try firstRowIsComment(script.session, count: 9))
    #expect(try Harness(path: dir.file("tool.txt", "#!/usr/bin/env bash\n")).editor.language != nil)
    #expect(try Harness(path: dir.file("job", "#!/usr/bin/env python3\nprint(1)\n")).editor.language == nil)
    #expect(try Harness(path: dir.file("plain", "echo hi\n#!/bin/sh\n")).editor.language == nil)
    let json = try Harness(path: dir.file("data.json", "#!/usr/bin/node\n{}\n"))
    #expect(json.editor.language != nil)
    #expect(try !firstRowIsComment(json.session, count: 9))
    // Names without an extension, and --no-color over all of it.
    #expect(try Harness(path: dir.file("fstab", "# none\n")).editor.language != nil)
    #expect(try Harness(path: dir.file(".bashrc", "alias l=ls\n")).editor.language != nil)
    guard case .run(let plain) = LaunchOptions.parse(["--no-color"]) else {
        Issue.record("not parsed")
        return
    }
    #expect(try Harness(plain, path: dir.path("run")).editor.language == nil)

    // Typed into an open file: counts from the next save on (not while typing).
    let notes = try Harness(path: dir.file("notes", "echo hi # there\n"))
    #expect(notes.editor.language == nil)
    notes.type("#!/bin/bash\n")
    #expect(notes.editor.language == nil)
    notes.session.perform(.save)
    #expect(contents(dir.path("notes")) == "#!/bin/bash\necho hi # there\n")
    #expect(notes.editor.language != nil)
    #expect(try firstRowIsComment(notes.session, count: 11))
    // Taken out again and saved: no language any more.
    notes.session.perform(.move(.documentStart))
    notes.session.perform(.deleteForward)
    notes.session.perform(.save)
    #expect(notes.editor.language == nil)
    // Switched off, saving does not bring the colours back.
    notes.type("#")
    notes.session.perform(.toggleSyntaxColours)
    notes.session.perform(.save)
    #expect(notes.editor.language == nil)
    notes.session.perform(.toggleSyntaxColours)
    #expect(notes.editor.language != nil)

    // A new document: saved under a name that tells nothing, the line it begins with does.
    let fresh = try Harness(path: nil)
    fresh.type("#!/usr/bin/env zsh\nprint hi\n")
    #expect(fresh.editor.language == nil)
    fresh.session.confirmsOverwrite = false
    fresh.session.perform(.saveAs(path: dir.path("fresh")))
    #expect(fresh.editor.language != nil)
    #expect(try firstRowIsComment(fresh.session, count: 18))

    // Changed by another program and reloaded.
    let watched = try Harness(path: dir.file("watched", "just text\n"))
    #expect(watched.editor.language == nil)
    try "#!/bin/dash\nexit 0 # and longer than before\n".write(toFile: dir.path("watched"), atomically: false, encoding: .utf8)
    #expect(watched.session.tick())
    #expect(watched.session.message == "File changed on disk: reloaded")
    #expect(watched.editor.language != nil)
    try "no script any more, and longer than it was before that\n".write(toFile: dir.path("watched"), atomically: false, encoding: .utf8)
    #expect(watched.session.tick())
    #expect(watched.editor.language == nil)
}
