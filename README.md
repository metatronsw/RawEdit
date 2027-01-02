# RawEdit

A plain text and hex editor for files of any size. Opening a 100 GB file takes
as long as opening a 1 KB one, because RawEdit only ever reads the part of the
file it is showing.

- **Size does not matter.** The file is read on demand in bounded pieces; memory
  use stays in the tens of megabytes.
- **Saves write only what changed.** Overwrite one letter in the middle of a
  giant file and exactly one byte goes to disk.
- **Inserting and deleting works on huge files too.** The data after the edit is
  moved inside the file; nothing is copied elsewhere unless you ask for it.
- **Text and hex views** of the same document, switchable at any time.
- **Byte-exact.** RawEdit never converts line endings or appends a final
  newline behind your back.

## Platforms

RawEdit runs on **macOS, Linux, FreeBSD and Windows**, and every platform has a
console (terminal) version.

## Scripting

RawEdit is scriptable in **Lua** and **Swift**.

## Features

- Open, scroll, and jump anywhere instantly: by line, byte offset, or percentage
- Insert, overwrite and delete, with unlimited undo and redo
- Search and replace across the whole file, in the background and cancellable
- Hex view with separate hex and ASCII panes; search for byte sequences
- In the hex view's text column a UTF-8 character of several bytes is shown
  whole at its first byte (`é·`, `漢·`), the byte under the cursor is
  underlined in the other column, and control characters have signs of their own
- Word wrap at word or character boundaries, at the window width or a fixed
  column, or switched off. With wrapping off a line stays one line however long
  it is, even a single line of many gigabytes
- Encodings: UTF-8, ASCII, Latin-1, Latin-2, Windows-1250, Windows-1252
- Line numbers for files with hundreds of millions of lines, indexed in the
  background while you work
- Detects when the file changes on disk; follows files that grow (logs)
- Optional file lock, so nobody else writes the file while it is open
- Before a save, tells you how much will be written, and asks first when a save
  has to move a lot of data
- Mouse, selection, clipboard, and bracketed paste in the terminal

## Performance

Measured on a 20 GB file with 442 million lines (Linux, release build):

| Operation | Time |
|---|---|
| Open to first screen | 0.5 s |
| Jump to 50%, to the end, or to line 123,456,789 | 0.4–0.7 s |
| Overwrite one character mid-file and save | 0.2 s, 1 byte written |
| Insert near the end and save | 0.15 s, 3.9 KB written |
| Insert one byte in the middle and save | 13 s, 9.8 GB moved in place |
| Full line index (background) | 33 s |
| Search through the whole file | 24 s |
| Memory use | 28 MB |

## Building

RawEdit is written in Swift and needs a Swift 6 toolchain.

```sh
swift build -c release
.build/release/rawedit FILE
```

On macOS, `make app` builds the graphical version as `RawEdit.app` in this
folder (`make run-app FILE=...` builds and opens it). A small app for iPad and iPhone is
the scheme `iOS` of `RawEdit.xcodeproj` (`make ios` builds it for the simulator).

## Usage

```
rawedit [options] FILE [+LINE]

  --hex               start in hex view
  --lock              lock the file while it is open
  --safe-save         save by writing a new file instead of in place
  --memory            read the whole file into memory, whatever its size
  --no-memory         never read the whole file into memory
  --memory-limit SIZE read files up to SIZE into memory (default 10M; bytes, or
                      with K, M, G: 64M; 0 is --no-memory)
  --encoding NAME     utf8, latin1, latin2, cp1250, cp1252
  --wrap MODE         word, char, none
  --wrap-column N     wrap at a fixed column instead of the window width
  --hide-invisibles   hex view: control characters as dots instead of signs
  --no-line-numbers   text view without the column of line numbers
  --no-tildes         no ~ in front of the empty rows past the end
  --buffer N          screens of text kept ready before and after the view (default 3)
  --ignore-case       find text in upper or lower case alike
  --regex             find by regular expressions (see Finding and replacing)
  --no-color          no syntax colours (see below)
  --no-journal        no edit journal (see Saving)
  +LINE               open at the given line
```

### Keys

| Key | Action |
|---|---|
| Ctrl-S | Save |
| Ctrl-Q | Quit |
| Ctrl-Z / Ctrl-Y | Undo / redo |
| Ctrl-F | Find |
| Ctrl-N or F3 / Ctrl-P or Shift-F3 | Next / previous match |
| Ctrl-R | Replace |
| Alt-R | Find by regular expressions / as typed; also while typing what to find |
| Ctrl-G | Go to: line, `0x` offset, `@` offset, `50%`, `$` for the end |
| Ctrl-B | Go to an exact byte, typed in decimal (`123`) or hex (`0x7B`, `7Bh`) |
| Ctrl-H or F4 | Switch between text and hex view |
| Ctrl-K | Hex view: show control characters as signs (↵ line feed, ← carriage return, → tab, ␛ and the like for the rest) or as dots |
| Tab (hex view) | Switch between the hex and ASCII pane |
| Shift-Tab | Text view: take one level of indentation from the selected lines; hex view: as Tab |
| Insert or Ctrl-O | Toggle overwrite mode |
| Ctrl-T | Line numbers on / off |
| Ctrl-W | Cycle wrap mode |
| Ctrl-E | Cycle encoding |
| Ctrl-Up / Ctrl-Down | Jump 1% of the file, to the start of a line |
| Ctrl-PageUp / Ctrl-PageDown | Jump 10% (also Alt-PageUp / Alt-PageDown) |
| Alt-Up / Alt-Down | Scroll without moving the cursor |
| Shift with any movement, or Ctrl-Space | Select |
| Ctrl-A, Ctrl-C, Ctrl-X, Ctrl-V | Select all, copy, cut, paste |
| F1 | Help |

A `*` at the left edge of the status line means changes that are not saved. In the Mac app it is
a star there, and a `*` before the name in the title bar; pointing at either tells when the file
was last saved and modified.

At the left of the Mac app's status bar, icons show how the file is edited, and a click changes it: text or
hex, insert or overwrite, encoding, wrapping, memory (opens the settings), file lock, edit journal.
Pointing at one says what it means. The terminal has the same as words (`TEXT`, `INS`, `MEM` …).
Its middle shows the newest problem in red, or in yellow that a web page has scripts which are not allowed to run. The button
at the top right of the window opens and closes the preview of a Markdown or HTML file.

In the status line, click **Ln**, **Col**, the byte offset or the **%** indicator
to type where to go, and **F1 help** to open the help. Some terminals keep Shift-PageUp/PageDown
for their own scrollback; Alt-Shift-PageUp/PageDown selects by page there.

**Col** shows where the cursor is in its line and how long the line is, counted
in characters: `Col 23/50`. An accented letter, a tab or a double-width
character is one character each, whatever it takes in bytes or on screen. In a
line too long to count at once the numbers are filled in by a background pass:
until then the total reads `?` and a position that is only estimated is marked
`~`. Edits keep what has been counted.

### Finding and replacing

With `--regex`, Alt-R in the terminal or **Regular Expression** in the Mac app's
panels, what is searched for is a regular expression:

| | |
|---|---|
| `.` `[a-z]` `[^,]` | any character but a line end, one of these, none of these |
| `\d` `\w` `\s`, `\D` `\W` `\S` | digit, letter (of any script, also digits and `_`), space, and their opposites |
| `*` `+` `?` `{2,5}` | how often; with a `?` after it as few as possible |
| `a\|b`, `( )`, `(?: )`, `(?<name> )` | alternatives and groups |
| `^` `$`, `\A` `\z`, `\b` `\B` | start and end of a line, of the file, word edge or not |
| `\n` `\r` `\t` `\R` `\xFF` `\u00E9` | characters; `\R` is a line end of any kind |
| `(?i)` `(?s)` | from here on: any case, `.` matches line ends too |

When replacing, `$1` stands for what the first group matched, `${name}` for a named
one, `$0` for the whole match, `$$` for a dollar sign; `\n` and `\t` work too.

The time a search takes grows with the size of the file only, whatever the
expression is; for that reason there are no back references (`\1` in the expression)
and no lookahead or lookbehind. In the hex column every byte is a character:
`\x00[\x80-\xFF]+`.

### Syntax colours

The text view colours JSON, XML (also SVG, plist, XSD, XSLT, RSS, Atom, XHTML),
HTML, CSS, shell scripts and configuration files (INI, systemd units, YAML,
TOML, `key = value` files, fstab, ssh_config and the like), chosen by the
file's extension, its name (`.bashrc`, `fstab`) or its `#!` line; `--no-color`
switches this off.
Only what is on screen is scanned, so the size of the file does not matter. In
the middle of a big file the scan starts a little before the view, which can
miss a comment or a string that began very far back. In Markdown it does not:
what is open where (a code block, a list) is found out in the background.
JavaScript and Swift are coloured in files up to 256 KB.

## Settings

What is remembered is in one JSON file for every version, `~/.config/rawedit/config.json` (`$XDG_CONFIG_HOME` is
honoured, and `$RAWEDIT_CONFIG` names another file). The macOS app writes it from its Settings window; the terminal
version only reads it. It can be edited by hand, everything in it can be left out, and command-line options count more.

```json
{
  "editor": { "tabWidth": 4, "indentWithSpaces": false, "lineNumbers": true, "tildes": true,
              "syntaxColours": true, "wrap": "word", "folding": "ribbon", "enclosingLines": 5,
              "cursorLine": true, "sameWords": true, "sameWordsDelay": 500, "closingBrackets": true,
              "keepIndentation": true, "droppedFiles": "cursor" },
  "files": { "memory": "automatic", "memoryLimit": "10M", "autosave": "pause", "autosaveSeconds": 30,
             "safeSave": false, "journal": true },
  "theme": { "dark": { "keyword": "#FF7EB6" }, "fonts": { "comment": { "style": "Italic" } },
             "kinds": { "html": { "font": "Menlo", "dark": { "paper": "#002B36", "ink": "#93A1A1" } } } },
  "shortcuts": { "duplicateLine": ["cmd+d", "ctrl+d"], "deleteLine": ["ctrl+shift+k"] }
}
```

`memory` is `automatic`, `always` or `never`; `autosave` is `off`, `pause` (after so many seconds without an edit) or
`interval`; `folding` is `off`, `triangle` or `ribbon`, `droppedFiles` is `cursor` or `mouse`, and `sameWordsDelay` is in milliseconds. Under `kinds` are the themes of single kinds of files: `text`, `swift`, `javaScript`, `html`, `css`, `xml`,
`json`, `markdown`, `shell`, `conf`. What one has there (`light`, `dark`, `fonts`, `font`) counts for it in place of the common one. A shortcut has the keys of one function, any number of them; `ctrl`, `alt`, `shift` and `cmd` (which a
terminal never gets) go in front. The terminal version has no folding, none of the other things in the last line under
`editor`, and no keys of its own for working on lines: those can be given here (`deleteLine`, `duplicateLine`,
`moveLineUp`, `comment`, `sortLines`, `autoIndent`, …).

## The macOS app

`RawEdit.app` shows the same document, text and hex views as the terminal
version, in a window per file, with the usual Mac menus and keys: ⌘O, ⌘S, ⌘Z,
⌘F and ⌘G to find, ⌘R to replace, ⌘] and ⌘[ to indent and outdent lines,
⌘L to go to a line, offset or percentage,
⇧⌘H (or F4) for the hex view, ⇧⌘L for line numbers (for every window, and
remembered). Everything a command-line option sets is in a menu: how the document looks in **View**
(hex view, control characters, line numbers, tildes past the end, syntax colours, wrap mode
and column; also the text size), the rest in **Options** (encoding, file lock, safe save,
the screens kept ready, which files are read into memory, how text is found, the edit
journal; the memory choices are remembered, are in **RawEdit > Settings** (⌘,) too, and count
from the next file that is opened or reloaded), and **Help > RawEdit Keys** lists everything. The keys of the terminal
version (Ctrl-S, Ctrl-F, Ctrl-G, Ctrl-H and the rest of the table above) work in
the window as well. Files can be opened from
the Finder, dropped on the app's icon, chosen in **File > Open Recent**, or given on the command line with the options
above:

```sh
RawEdit.app/Contents/MacOS/RawEdit --hex FILE +120
```

**A file dropped on a window** is not opened: its content is inserted at the cursor as if it was pasted, or with ⌥ held
down where the mouse is; a mark shows the place. **Settings > Editor** swaps the two. Over 64 MB it asks first.

**The App Store version** runs in the sandbox of macOS and can use only the files that you open yourself. **Settings >
Folders** gives it whole folders, for the next runs too: files behind links open, and Markdown and HTML pages get their
pictures and styles. When a page misses such a file, a line above it offers **Allow Folder…**.

**Save As** has the encoding beside the name and the folder: with another one than the file has, the text is converted
(in the background, whatever its size), and what that encoding does not have is asked about first.

**Edit > Lines** works on the line of the cursor or the lines of the selection: delete, copy, cut, paste as a line,
overwrite with the clipboard, duplicate, move up and down, insert one above or below, join, split at a given text (or at
spaces), remove empty lines (in the selection or the whole document), comment and uncomment with the sign of the language.
**Edit > Text** changes the selection to UPPERCASE, lowercase, Capitalized, camelCase, PascalCase or snake_case, and
sorts lines. **Go** has the next and the previous empty line. Each is a single undo step.

**Edit > Auto Indent** (⌃I) indents the lines of the selection, or the one of the cursor, as their brackets want it:
Swift, JavaScript, C and its relatives, CSS, JSON, HTML and XML. It goes on in the style of the text before them, and
leaves the inside of comments and of strings over several lines as it is.

**Edit > Select Inside { }** (⇧⌘B) selects what is between the brackets around the cursor; once more, what is between the
next ones around them. Brackets in strings and comments do not count. **Select Function or Class** (⌥⌘B) selects the whole
of what the cursor is in, in whole lines and with the comment that documents it: a function first, then its class, and so
on outwards (Swift, JavaScript, TypeScript, C and its relatives, Go, Kotlin); in HTML an element, in CSS a rule, in
Markdown the section of a heading.

**Return** indents the new line like the one it comes from; **Edit > Keep Indentation on Return** or **Settings > Editor**
switches that off. Whatever is set, ⌥↩ (**Plain New Line**) does without and ⌃↩ (**Indented New Line**) does it.

**Several cursors** type, delete, paste and move together, as one undo step; Esc or a click goes back to one. **Ctrl and
drag** over lines puts one into every line that has text, at the column of the mouse or at the end of a shorter line.
Ctrl-Shift-click adds one or takes it away, ⌃⇧↑ and ⌃⇧↓ add one above or below, dragging with Option selects columns, and
**Edit > Split Selection By Lines** makes a selection of each line. As many copied lines as there are cursors are pasted
one to each, anything else whole to all. Most of what works on lines, and the case of letters, works at each of them too.

Code can be **folded** at the ribbon beside the text, where every block is a bar that lies on the one around it (the one under the mouse gets a thin frame, and arrows that show where it ends), or
with triangles (**Settings > Editor**), by its `{ }` blocks (HTML and XML by elements, JSON by lists too), however it is indented;
languages without them, like Python and YAML, by their indentation, and Markdown by its headings. While scrolling, the lines that the code is part of stay at the top of the window, and a click goes to them.

The **line of the cursor** has a background of its own, the **same words** as the one at the cursor light up when it
rests, and an opening bracket **brings its closing one** along (typing that one steps over it, Backspace takes both,
Return puts them on lines of their own). Each can be switched off, in the menus and in **Settings > Editor**.

**RawEdit > Settings** (⌘,) has pages for files (memory, saving by itself, safe save, the journal), the editor (tab
width, tabs or spaces, typing, what is shown), the font and the colours for light and dark windows, and the shortcuts: a table of
every function, where keys can be changed, exported and imported as JSON. A table in which one key has two functions
cannot be saved.

**Settings > Theme** sets the font of the text, for every window and remembered: any installed one of fixed width, since
the text is drawn in a grid. Comments, keywords and other kinds of words can have a font and a style of their own, in
the same size. **Theme of** at the top chooses what all this is for: all files, or one kind of them (Swift, HTML, Markdown,
plain text …), which then has colours and fonts of its own until **Same as All Files** gives them up. A new window has the place and size of the one used last, also in the next run.

Finding and replacing have a small window that stays open while **Next** and
**Prev** go from hit to hit. It counts the matches in the background: by itself in
files up to the size that is read into memory (10 MB, see `--memory-limit`), with
the **Count** button in bigger ones. **OK** finds and closes the window, **Replace**
changes the selected hit and closes it, **Replace All** changes every one in a
single undo step.

**Markdown** files can have their formatted page beside the text, or in place of it
(**View > Preview**, ⌥⌘1, ⌥⌘2 and ⌥⌘3; the choice is remembered). The page is made by
GitHub's rules, follows the text as it is scrolled and changes as it is edited;
**Go > Go to Heading** moves both, ⌘F searches the page when it is alone, and
**File > Print Markdown Preview** (⌘P) prints it. Pictures come from the disk or the text itself, nothing is
loaded from the network, and raw HTML is left out. RawEdit draws the page itself, for files up to 64 MB;
**View > Preview > Markdown: Show in WebKit** shows it in WebKit instead, up to 2 MB.

**HTML** files have their web page there in the same way, up to 4 MB. It is made from the text as it is, saved or
not, while it is edited. Styles, pictures and scripts come from the folder of the site: the outermost one above the
file that has an `index.html`, or else the file's own. At first no script of the page runs and nothing is loaded
from the network; **View > Preview** allows either, for that window only. ⌥⌘R loads the page again after another file
of the site has changed. **View > Preview > HTML: Appearance** shows the page as in light or dark mode (if it has a
look for both), whatever the system and the editor have; the choice is remembered.

Drawing goes through a small protocol (`FrameRenderer`), so the Core Text
renderer can be exchanged for another one without touching the rest of the app.

## Saving

RawEdit picks the cheapest way to save:

- **Only overwrites:** the changed bytes are written in place. Undo history is
  kept.
- **Inserts or deletes:** the data after the first change is moved inside the
  file, then the new bytes are written. Undo history is cleared.
- **Safe mode (`--safe-save`):** the whole document is written to a new file
  that then replaces the original.

**Edit journal.** Every edit is written at once to a small file beside the one
being edited (`NAME.rawedit-journal`; in RawEdit's own folder if that place
cannot be written to). It is created by the first edit and removed by saving and
by closing, so it is only ever found after a crash or a power loss. Opening the
file again then offers to bring the unsaved edits back, with their undo history.

The journal also protects saving in place: a save that was interrupted (power
loss, killed process) is finished from the journal when the file is opened
again, instead of leaving the file damaged. If the journal cannot be written,
the status line shows `NO-JOURNAL`, and a save in place asks first.
`--no-journal` switches all of this off: in-place saving is then as fast as it
can be, but an interrupted save leaves the file damaged; `--safe-save` is the
other way to avoid that.

**Small files** (up to 10 MB, or up to what `--memory-limit` says; any file with
`--memory`, none with `--no-memory`; of these three the last one given counts)
are read into memory when they are opened, and the status line shows `MEM`. Such
a document no longer depends on its file: if another program deletes, replaces
or cuts the file, what is open stays whole and can be saved again. Undo history
survives every kind of save, and line numbers are known at once. Saving still
writes only the changed bytes. If another program changes the file while nothing is
unsaved, what differs is taken over within a second: the cursor and the view stay with
their text, and undo brings the old text back. (A bigger file is shown anew, and its
undo history ends.) With unsaved edits there is a warning, and saving asks.

## Architecture

RawEdit is a core with front ends attached:

| Module | Role |
|---|---|
| `RawEditCore` | The document: on-demand reading, edits, undo, saving, line index, search, locking. No UI. |
| `RawEditHighlight` | Syntax colouring: scanners that turn bytes into coloured ranges. No UI. |
| `RawEditEditor` | Editor state shared by all front ends: cursor, selection, views, wrapping, encodings. Its output is a grid of character cells. |
| `RawEditSession` | What happens to one open document, shared by all front ends: commands, questions to the user, background work, the steps of saving, changes made by other programs. |
| `rawedit` | The terminal front end: draws the grid and turns keys and mouse events into commands. |
| `RawEditPage` | The layout of a formatted Markdown page: lines, places, heights. No UI. |
| `RawEditViews` | The editor as a view for any Mac, iPad or iPhone program: grid, scrolling, keyboard, mouse, touch and pasteboard. |
| `RawEditMarkdown` | The formatted page of a Markdown text, for any such program; on a Mac also beside that view, or in WebKit. |
| `RawEditHTML` | The web page of an HTML text while it is edited, in WebKit; for any Mac program, also beside that view. |
| `RawEditMarkdownEngine` | Markdown to HTML: the sources of GitHub's cmark-gfm (see its `COPYING`) and a Swift function. |
| `RawEditMac` | The macOS front end (AppKit): windows, menus, dialogs, a status bar. |
| `Sources/iOS` | A small app for iPad and iPhone around the same views (scheme `iOS` of the Xcode project). |

A new front end only has to draw a cell grid, turn input into commands and show
the session's questions; the libraries can be used from other Swift packages.

## Tests

```sh
make test
```
