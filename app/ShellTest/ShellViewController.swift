import AVFoundation
import StoreKit
import UIKit
import WebKit

private func readConfig() -> [String: Any] {
	guard
		let file = Bundle.main.url(forResource: "mobile", withExtension: "json"),
		let data = try? Data(contentsOf: file),
		let read = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
	else {
		fatalError("mobile.json cannot be read from the app's bundle")
	}
	return read
}

private func color(_ hex: String?) -> UIColor {
	guard let hex = hex, hex.count == 7, let value = UInt32(hex.dropFirst(), radix: 16) else {
		return .black
	}
	return UIColor(
		red: CGFloat(value >> 16 & 255) / 255,
		green: CGFloat(value >> 8 & 255) / 255,
		blue: CGFloat(value & 255) / 255,
		alpha: 1
	)
}

final class ShellViewController: UIViewController, ShellHost, WKNavigationDelegate, WKUIDelegate,
	SKStoreProductViewControllerDelegate {
	private static let inside: Set<String> = ["about", "app", "blob", "data"]
	private static let outside: Set<String> = ["http", "https", "mailto"]
	private static let page = "app://game/index.html"
	private let config = readConfig()
	private var dispatch: Dispatch?
	private var live: (Double, Double)?
	private var web: WKWebView?

	var insets: [String: Double] {
		return Dispatch.sides(view.safeAreaInsets)
	}

	var controller: UIViewController {
		return self
	}

	func restoreAudio() {
		setAudio()
	}

	var scene: UIScene? {
		return view.window?.windowScene
	}

	override var prefersHomeIndicatorAutoHidden: Bool {
		return true
	}

	override var prefersStatusBarHidden: Bool {
		return true
	}

	override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge {
		return .all
	}

	override func loadView() {
		let setup = WKWebViewConfiguration()
		setup.allowsInlineMediaPlayback = true
		setup.mediaTypesRequiringUserActionForPlayback = []
		setup.setURLSchemeHandler(SchemeHandler(), forURLScheme: "app")
		let dispatch = Dispatch(
			saves: Saves(folder: Saves.appFolder()),
			host: self,
			products: config["products"] as? [String: String] ?? [:],
			achievements: config["achievements"] as? [String: String] ?? [:],
			leaderboards: config["leaderboards"] as? [String: String] ?? [:],
			accessPoint: config["access_point"] as? Bool ?? false,
			ads: config["ads"] as? [String: Any] ?? [:]
		)
		self.dispatch = dispatch
		setup.userContentController.addScriptMessageHandler(
			dispatch,
			contentWorld: .page,
			name: "artxe"
		)
		let web = WKWebView(frame: .zero, configuration: setup)
		let background = color(config["background"] as? String)
		web.allowsBackForwardNavigationGestures = false
		web.allowsLinkPreview = false
		web.backgroundColor = background
		web.isOpaque = false
		web.navigationDelegate = self
		web.scrollView.backgroundColor = background
		web.scrollView.bounces = false
		web.scrollView.contentInsetAdjustmentBehavior = .never
		web.scrollView.isScrollEnabled = false
		web.uiDelegate = self
		#if DEBUG
		if #available(iOS 16.4, *) {
			web.isInspectable = true
		}
		#endif
		self.web = web
		view = web
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		setAudio()
		start()
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		dispatch?.fit()
	}

	override func viewSafeAreaInsetsDidChange() {
		super.viewSafeAreaInsetsDidChange()
		send("insets", insets)
	}

	func pause() {
		web?.setAllMediaPlaybackSuspended(true, completionHandler: nil)
	}

	func resume() {
		setAudio()
		web?.setAllMediaPlaybackSuspended(false, completionHandler: nil)
		dispatch?.resume()
	}

	func orient(to: String?) {
		let portrait: UIInterfaceOrientationMask = UIDevice.current.userInterfaceIdiom == .pad
			? [.portrait, .portraitUpsideDown]
			: .portrait
		AppDelegate.asked = to.map { $0 == "portrait" ? portrait : .landscape }
		if #available(iOS 16.0, *) {
			setNeedsUpdateOfSupportedInterfaceOrientations()
			view.window?.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: AppDelegate.orientations))
		} else {
			if let to = to {
				let side: UIInterfaceOrientation = to == "portrait" ? .portrait : .landscapeRight
				UIDevice.current.setValue(side.rawValue, forKey: "orientation")
			}
			UIViewController.attemptRotationToDeviceOrientation()
		}
	}

	func openStore(url: String?) {
		if let id = config["store_id"] as? String, let number = Int(id) {
			let store = SKStoreProductViewController()
			store.delegate = self
			store.loadProduct(
				withParameters: [SKStoreProductParameterITunesItemIdentifier: NSNumber(value: number)],
				completionBlock: nil
			)
			present(store, animated: true, completion: nil)
			return
		}
		if let url = url.flatMap({ URL(string: $0) }), url.scheme == "https" {
			UIApplication.shared.open(url, options: [:], completionHandler: nil)
		}
	}

	func requestReview() {
		guard let scene = view.window?.windowScene else {
			return
		}
		if #available(iOS 16.0, *) {
			AppStore.requestReview(in: scene)
		} else {
			SKStoreReviewController.requestReview(in: scene)
		}
	}

	func rumble(strength: Double, ms: Double) {
		guard strength > 0, ms > 0 else {
			return
		}
		UIImpactFeedbackGenerator(style: .heavy).impactOccurred(intensity: CGFloat(min(strength, 1)))
	}

	func productViewControllerDidFinish(_ viewController: SKStoreProductViewController) {
		viewController.dismiss(animated: true, completion: nil)
	}

	func webView(
		_ webView: WKWebView,
		decidePolicyFor navigationAction: WKNavigationAction,
		decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
	) {
		guard let url = navigationAction.request.url, let scheme = url.scheme else {
			decisionHandler(.cancel)
			return
		}
		if ShellViewController.inside.contains(scheme) || navigationAction.targetFrame?.isMainFrame != true {
			decisionHandler(.allow)
			return
		}
		decisionHandler(.cancel)
		if ShellViewController.outside.contains(scheme) {
			UIApplication.shared.open(url, options: [:], completionHandler: nil)
		}
	}

	func webView(
		_ webView: WKWebView,
		createWebViewWith configuration: WKWebViewConfiguration,
		for navigationAction: WKNavigationAction,
		windowFeatures: WKWindowFeatures
	) -> WKWebView? {
		if let url = navigationAction.request.url, let scheme = url.scheme, ShellViewController.outside.contains(scheme) {
			UIApplication.shared.open(url, options: [:], completionHandler: nil)
		}
		return nil
	}

	func webView(
		_ webView: WKWebView,
		requestMediaCapturePermissionFor origin: WKSecurityOrigin,
		initiatedByFrame frame: WKFrameInfo,
		type: WKMediaCaptureType,
		decisionHandler: @escaping (WKPermissionDecision) -> Void
	) {
		decisionHandler(origin.protocol == "app" ? .grant : .deny)
	}

	func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
		start()
	}

	func send(_ name: String, _ data: Any?) {
		guard let event = Dispatch.event(name, data) else {
			return
		}
		web?.evaluateJavaScript("globalThis.artxe_ios_event?.(\(event))", completionHandler: nil)
	}

	func audioSession(rate: Double, bufferMs: Double) throws -> [String: Any] {
		live = (rate, bufferMs)
		try setLive(rate, bufferMs)
		let session = AVAudioSession.sharedInstance()
		return [
			"buffer_ms": (session.ioBufferDuration * 100000).rounded() / 100,
			"latency_ms": ((session.inputLatency + session.outputLatency) * 100000).rounded() / 100,
			"rate": session.sampleRate
		]
	}

	private func setLive(_ rate: Double, _ bufferMs: Double) throws {
		let session = AVAudioSession.sharedInstance()
		try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
		try session.setPreferredSampleRate(rate)
		try session.setPreferredIOBufferDuration(bufferMs / 1000)
		try session.setActive(true)
	}

	private func setAudio() {
		if let (rate, bufferMs) = live {
			try? setLive(rate, bufferMs)
			return
		}
		let session = AVAudioSession.sharedInstance()
		try? session.setCategory(config["audio"] as? String == "playback" ? .playback : .ambient)
		try? session.setActive(true)
	}

	private func start() {
		if let page = URL(string: ShellViewController.page) {
			web?.load(URLRequest(url: page))
		}
	}
}
