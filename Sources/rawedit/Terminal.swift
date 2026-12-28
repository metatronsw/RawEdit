#if !os(Windows)
import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Write end of the pipe that wakes the main loop (from signals and worker threads).
nonisolated(unsafe) var wakeWriteFD: Int32 = -1

/// Wake codes written to the pipe.
let wakeResize: UInt8 = 1
let wakeQuit: UInt8 = 2
let wakeMail: UInt8 = 3

func wakeMainLoop(_ code: UInt8) {
    var byte = code
    _ = write(wakeWriteFD, &byte, 1)
}

private func onSignal(_ signal: Int32) {
    wakeMainLoop(signal == SIGWINCH ? wakeResize : wakeQuit)
}

/// Leaves the alternate screen and switches off what `Terminal` switched on.
private let leaveSequence: StaticString =
    "\u{1B}[0m\u{1B}[0 q\u{1B}[?2004l\u{1B}[?1006l\u{1B}[?1002l\u{1B}[?25h\u{1B}[?1049l"
/// The terminal settings to go back to; written once, before the crash handlers are installed.
nonisolated(unsafe) private let settingsBeforeRawMode = UnsafeMutablePointer<termios>.allocate(capacity: 1)

/// A crash must not leave the terminal in raw mode on the alternate screen with
/// mouse reporting on. Only does what is allowed inside a signal handler, then lets
/// the signal end the program the usual way.
private func onCrash(_ number: Int32) {
    leaveSequence.withUTF8Buffer { _ = write(STDOUT_FILENO, $0.baseAddress, $0.count) }
    tcsetattr(STDIN_FILENO, TCSANOW, settingsBeforeRawMode)
    signal(number, SIG_DFL)
    raise(number)
}

private func writeAll(_ bytes: [UInt8], to fd: Int32) {
    var done = 0
    bytes.withUnsafeBytes { buffer in
        while done < buffer.count {
            let n = write(fd, buffer.baseAddress! + done, buffer.count - done)
            if n < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                return
            }
            done += n
        }
    }
}

enum TerminalError: Error, CustomStringConvertible {
    case notATerminal
    var description: String { "rawedit needs an interactive terminal" }
}

/// Raw-mode terminal: alternate screen, mouse reporting, bracketed paste.
final class Terminal {
    private var saved = termios()

    /// The terminal's Backspace key sends Ctrl-H (as the "erase" setting says), so that
    /// byte cannot be told apart from Ctrl-H.
    var backspaceIsControlH: Bool {
        withUnsafeBytes(of: saved.c_cc) { $0[Int(VERASE)] } == 0x08
    }
    private var active = false
    let wakeRead: Int32

    init() throws {
        guard isatty(STDIN_FILENO) == 1, isatty(STDOUT_FILENO) == 1 else { throw TerminalError.notATerminal }
        var fds: [Int32] = [0, 0]
        _ = pipe(&fds)
        wakeRead = fds[0]
        wakeWriteFD = fds[1]
        for fd in fds { _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) }

        tcgetattr(STDIN_FILENO, &saved)
        settingsBeforeRawMode.initialize(to: saved)
        var raw = saved
        cfmakeraw(&raw)
        tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw)
        signal(SIGWINCH, onSignal)
        signal(SIGTERM, onSignal)
        signal(SIGHUP, onSignal)
        for number in [SIGILL, SIGTRAP, SIGABRT, SIGSEGV, SIGBUS, SIGFPE] { signal(number, onCrash) }
        // Alternate screen, mouse buttons + drag (SGR coordinates), bracketed paste.
        write("\u{1B}[?1049h\u{1B}[?1002h\u{1B}[?1006h\u{1B}[?2004h")
        active = true
    }

    func restore() {
        guard active else { return }
        active = false
        write("\(leaveSequence)")
        tcsetattr(STDIN_FILENO, TCSAFLUSH, &saved)
    }

    var size: (columns: Int, rows: Int) {
        var window = winsize()
        #if canImport(Darwin)
        let request: UInt = 0x4008_7468  // TIOCGWINSZ (the macro is not visible to Swift on Darwin)
        #else
        let request = UInt(TIOCGWINSZ)
        #endif
        if ioctl(STDOUT_FILENO, request, &window) == 0, window.ws_col > 0, window.ws_row > 0 {
            return (Int(window.ws_col), Int(window.ws_row))
        }
        return (80, 24)
    }

    func write(_ text: String) {
        writeAll(Array(text.utf8), to: STDOUT_FILENO)
    }

    func write(_ bytes: [UInt8]) {
        writeAll(bytes, to: STDOUT_FILENO)
    }

    /// Waits for input or a wake-up. Returns what is ready.
    func wait(timeoutMilliseconds: Int32) -> (input: Bool, wake: [UInt8]) {
        var fds = [
            pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0),
            pollfd(fd: wakeRead, events: Int16(POLLIN), revents: 0),
        ]
        let ready = poll(&fds, 2, timeoutMilliseconds)
        guard ready > 0 else { return (false, []) }
        var codes: [UInt8] = []
        if fds[1].revents & Int16(POLLIN) != 0 {
            var buffer = [UInt8](repeating: 0, count: 256)
            while true {
                let n = read(wakeRead, &buffer, buffer.count)
                if n <= 0 { break }
                codes.append(contentsOf: buffer[0..<n])
            }
        }
        return (fds[0].revents & Int16(POLLIN | POLLHUP) != 0, codes)
    }

    /// Reads whatever input is available; nil when stdin was closed.
    func readInput() -> [UInt8]? {
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        let n = read(STDIN_FILENO, &buffer, buffer.count)
        if n == 0 { return nil }
        if n < 0 { return errno == EINTR || errno == EAGAIN ? [] : nil }
        return Array(buffer[0..<n])
    }
}

/// Results posted by worker threads for the main loop.
final class Mailbox<Item: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Item] = []

    func post(_ item: Item) {
        lock.withLock { items.append(item) }
        wakeMainLoop(wakeMail)
    }

    func drain() -> [Item] {
        lock.withLock {
            let result = items
            items.removeAll()
            return result
        }
    }
}

final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
#endif
