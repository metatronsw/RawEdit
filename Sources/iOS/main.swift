import UIKit

// The smallest app around RawEdit's views on iPad and iPhone: shows how they are put to use, and that they work.
final class AppDelegate: UIResponder, UIApplicationDelegate {
	var window: UIWindow?
	private let files = FilesController()

	func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
		let window = UIWindow(frame: UIScreen.main.bounds)
		window.rootViewController = UINavigationController(rootViewController: files)
		window.makeKeyAndVisible()
		self.window = window
		// `--open NAME`: a file of the app's own folder, from a script. Otherwise the example, unless another app sends a file.
		let arguments = CommandLine.arguments
		if let at = arguments.firstIndex(of: "--open"), at + 1 < arguments.count {
			files.open(FilesController.folder.appendingPathComponent(arguments[at + 1]), animated: false)
		} else if options?[.url] == nil, let example = FilesController.example() {
			files.open(example, animated: false)
		}
		return true
	}

	/// From the Files app, or shared by another one.
	func application(_ app: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey: Any]) -> Bool {
		files.open(url)
		return true
	}
}

UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(AppDelegate.self))
