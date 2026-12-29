import AppKit
import RawEditViews

// RawEdit for macOS. The same options as the terminal version can follow the
// program's name: RawEdit.app/Contents/MacOS/RawEdit --hex file +120
onMainThread {
    let delegate = AppDelegate()
    let application = NSApplication.shared
    application.delegate = delegate
    application.setActivationPolicy(.regular)
    // The application does not keep its delegate itself.
    withExtendedLifetime(delegate) { application.run() }
}
