import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
	static var asked: UIInterfaceOrientationMask?

	static var orientations: UIInterfaceOrientationMask {
		return asked ?? declared
	}

	private static var declared: UIInterfaceOrientationMask {
		let masks: [String: UIInterfaceOrientationMask] = [
			"UIInterfaceOrientationPortrait": .portrait,
			"UIInterfaceOrientationPortraitUpsideDown": .portraitUpsideDown,
			"UIInterfaceOrientationLandscapeLeft": .landscapeLeft,
			"UIInterfaceOrientationLandscapeRight": .landscapeRight
		]
		let names = Bundle.main.object(forInfoDictionaryKey: "UISupportedInterfaceOrientations") as? [String] ?? []
		return names.reduce(into: UIInterfaceOrientationMask()) { found, name in
			found.formUnion(masks[name] ?? [])
		}
	}

	func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
		return AppDelegate.orientations
	}

	func application(
		_ application: UIApplication,
		didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
	) -> Bool {
		return true
	}

	func application(
		_ application: UIApplication,
		configurationForConnecting connectingSceneSession: UISceneSession,
		options: UIScene.ConnectionOptions
	) -> UISceneConfiguration {
		return UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
	}
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
	var window: UIWindow?

	private var shell: ShellViewController? {
		return window?.rootViewController as? ShellViewController
	}

	func scene(
		_ scene: UIScene,
		willConnectTo session: UISceneSession,
		options connectionOptions: UIScene.ConnectionOptions
	) {
		guard let scene = scene as? UIWindowScene else {
			return
		}
		let window = UIWindow(windowScene: scene)
		window.rootViewController = ShellViewController()
		window.makeKeyAndVisible()
		self.window = window
	}

	func sceneDidBecomeActive(_ scene: UIScene) {
		shell?.resume()
	}

	func sceneWillResignActive(_ scene: UIScene) {
		shell?.pause()
	}
}
