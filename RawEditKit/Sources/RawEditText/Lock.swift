#if hasFeature(Embedded)
/// In the browser there is one thread: nothing to lock.
final class Lock: Sendable {
	@inline(__always) func lock() {}
	@inline(__always) func unlock() {}
	@inline(__always) func withLock<T>(_ body: () -> T) -> T { body() }
}
#else
// The only thing that this target takes from Foundation.
import class Foundation.NSLock

typealias Lock = NSLock
#endif
