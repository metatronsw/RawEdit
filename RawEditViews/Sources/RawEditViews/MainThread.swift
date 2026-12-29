import Foundation

/// Runs `body` at once, for callbacks that the system makes on the main thread
/// without saying so in their type (timers, the end of a sheet). Stops the program
/// if it is called on any other thread.
public func onMainThread(_ body: @MainActor () -> Void) {
    #if compiler(>=6.0)
    MainActor.assumeIsolated(body)
    #else
    // Before Swift 6 `assumeIsolated` needs macOS 14. This is what it does.
    dispatchPrecondition(condition: .onQueue(.main))
    withoutActuallyEscaping(body) { unsafeBitCast($0, to: (() -> Void).self)() }
    #endif
}
