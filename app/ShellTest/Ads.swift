import UIKit

#if canImport(GoogleMobileAds) && canImport(UserMessagingPlatform)
import AppTrackingTransparency
import GoogleMobileAds
import UserMessagingPlatform

@MainActor
final class Ads: NSObject, FullScreenContentDelegate, BannerViewDelegate {
	private struct Showing {
		var earned = false
		let placement: String
		let serial: Int
	}

	private static let demos: [String: String] = [
		"interstitial": "ca-app-pub-3940256099942544/4411468910",
		"rewarded": "ca-app-pub-3940256099942544/1712485313",
		"banner": "ca-app-pub-3940256099942544/2435281174"
	]
	private static let bannerRetry: UInt64 = 60 * 1_000_000_000
	private static let expiry: UInt64 = 3_300 * 1_000_000_000
	private static let slowest = 600.0

	private var banner: BannerView?
	private var bannerAt = "bottom"
	private var bannerSerial = 0
	private var bannerWanted: String?
	private let children: Bool
	private let config: [String: Any]
	private var delays: [String: Double] = [:]
	private weak var host: ShellHost?
	private var kinds: [String: String] = [:]
	private var loaded: [String: NSObject] = [:]
	private var loading: Set<String> = []
	private var preloads: Set<String> = []
	private var ready = false
	private var showing: Showing?
	private var started = false

	init(host: ShellHost, config: [String: Any]) {
		self.children = config["children"] as? Bool ?? false
		self.config = config
		self.host = host
	}

	func banner(_ placement: String?, _ at: String) {
		bannerSerial += 1
		removeBanner()
		bannerWanted = placement
		bannerAt = at == "top" ? "top" : "bottom"
		if placement != nil && ready {
			loadBanner()
		}
	}

	func load(_ placement: String) {
		guard ready, kinds[placement] != nil, loaded[placement] == nil, !loading.contains(placement) else {
			return
		}
		guard let kind = kinds[placement], let unit = unit(placement, kind) else {
			return
		}
		loading.insert(placement)
		if kind == "rewarded" {
			RewardedAd.load(with: unit, request: Request()) { [weak self] ad, error in
				Task { @MainActor in
					self?.loadDone(placement, ad, error)
				}
			}
		} else {
			InterstitialAd.load(with: unit, request: Request()) { [weak self] ad, error in
				Task { @MainActor in
					self?.loadDone(placement, ad, error)
				}
			}
		}
	}

	func privacy() {
		guard let controller = host?.controller else {
			return
		}
		cover(true)
		ConsentForm.presentPrivacyOptionsForm(from: controller) { [weak self] _ in
			Task { @MainActor in
				self?.cover(false)
				self?.host?.restoreAudio()
				self?.send(["kind": "privacy", "privacy": Ads.requirement()])
			}
		}
	}

	func show(_ serial: Int, _ placement: String) {
		guard showing == nil else {
			result(serial, "failed", "another ad is showing")
			return
		}
		guard let ad = loaded[placement], let controller = host?.controller else {
			if let kind = kinds[placement], unit(placement, kind) == nil {
				result(serial, "failed", "no ad unit: set BuildConfig.mobile.ads.units.\(placement).ios")
			} else {
				result(serial, "no_fill", nil)
				load(placement)
			}
			return
		}
		loaded[placement] = nil
		send(["kind": "unloaded", "placement": placement])
		showing = Showing(placement: placement, serial: serial)
		if let rewarded = ad as? RewardedAd {
			rewarded.fullScreenContentDelegate = self
			rewarded.present(from: controller) { [weak self] in
				Task { @MainActor in
					self?.showing?.earned = true
				}
			}
		} else if let interstitial = ad as? InterstitialAd {
			interstitial.fullScreenContentDelegate = self
			interstitial.present(from: controller)
		}
	}

	func start(_ placements: [[String: Any]]) {
		guard !started else {
			return
		}
		started = true
		for placement in placements {
			if let id = placement["id"] as? String, let kind = placement["kind"] as? String,
				kind == "interstitial" || kind == "rewarded" {
				kinds[id] = kind
				if placement["preload"] as? Bool ?? true {
					preloads.insert(id)
				}
			}
		}
		Task {
			await begin()
		}
	}

	nonisolated func bannerViewDidReceiveAd(_ bannerView: BannerView) {
		Task { @MainActor in
			guard bannerView === banner else {
				return
			}
			send(["kind": "banner", "height": Int(bannerView.adSize.size.height.rounded(.up))])
		}
	}

	nonisolated func bannerView(_ bannerView: BannerView, didFailToReceiveAdWithError error: Error) {
		Task { @MainActor in
			guard bannerView === banner else {
				return
			}
			let serial = bannerSerial
			removeBanner()
			try? await Task.sleep(nanoseconds: Ads.bannerRetry)
			if serial == bannerSerial && bannerWanted != nil {
				loadBanner()
			}
		}
	}

	nonisolated func adWillPresentFullScreenContent(_ ad: FullScreenPresentingAd) {
		Task { @MainActor in
			if let serial = showing?.serial {
				send(["kind": "opened", "serial": serial])
			}
		}
	}

	nonisolated func ad(_ ad: FullScreenPresentingAd, didFailToPresentFullScreenContentWithError error: Error) {
		let reason = error.localizedDescription
		Task { @MainActor in
			finish("failed", reason)
		}
	}

	nonisolated func adDidDismissFullScreenContent(_ ad: FullScreenPresentingAd) {
		Task { @MainActor in
			finish(nil, nil)
		}
	}

	private static func requirement() -> String {
		switch ConsentInformation.shared.privacyOptionsRequirementStatus {
		case .required:
			return "required"
		case .notRequired:
			return "not_required"
		default:
			return "unknown"
		}
	}

	private func begin() async {
		guard let controller = host?.controller else {
			send(["kind": "none"])
			return
		}
		let parameters = RequestParameters()
		parameters.isTaggedForUnderAgeOfConsent = children
		#if DEBUG
		if let test = config["test"] as? [String: Any] {
			let debug = DebugSettings()
			debug.testDeviceIdentifiers = test["devices"] as? [String] ?? []
			switch test["geography"] as? String {
			case "eea":
				debug.geography = .EEA
			case "regulated_us_state":
				debug.geography = .regulatedUSState
			case "other":
				debug.geography = .other
			default:
				break
			}
			parameters.debugSettings = debug
		}
		#endif
		let info = ConsentInformation.shared
		await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
			info.requestConsentInfoUpdate(with: parameters) { _ in
				done.resume()
			}
		}
		cover(true)
		await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
			ConsentForm.loadAndPresentIfRequired(from: controller) { _ in
				done.resume()
			}
		}
		if !children,
			Bundle.main.object(forInfoDictionaryKey: "NSUserTrackingUsageDescription") != nil,
			ATTrackingManager.trackingAuthorizationStatus == .notDetermined {
			await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
				ATTrackingManager.requestTrackingAuthorization { _ in
					done.resume()
				}
			}
		}
		cover(false)
		host?.restoreAudio()
		send(["kind": "ready", "network": "admob", "privacy": Ads.requirement()])
		guard info.canRequestAds else {
			return
		}
		let settings = MobileAds.shared.requestConfiguration
		if children {
			settings.tagForChildDirectedTreatment = NSNumber(value: true)
			settings.tagForUnderAgeOfConsent = NSNumber(value: true)
		}
		switch config["max_rating"] as? String {
		case "G":
			settings.maxAdContentRating = .general
		case "PG":
			settings.maxAdContentRating = .parentalGuidance
		case "T":
			settings.maxAdContentRating = .teen
		case "MA":
			settings.maxAdContentRating = .matureAudience
		default:
			break
		}
		#if DEBUG
		if let test = config["test"] as? [String: Any], let devices = test["devices"] as? [String] {
			settings.testDeviceIdentifiers = devices
		}
		#endif
		await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
			MobileAds.shared.start { _ in
				done.resume()
			}
		}
		ready = true
		if bannerWanted != nil && banner == nil {
			loadBanner()
		}
		for id in preloads {
			load(id)
		}
	}

	private func loadBanner() {
		guard let placement = bannerWanted, let unit = unit(placement, "banner"), let controller = host?.controller else {
			return
		}
		let view = BannerView(adSize: currentOrientationAnchoredAdaptiveBanner(width: controller.view.bounds.width))
		view.adUnitID = unit
		view.rootViewController = controller
		view.delegate = self
		view.translatesAutoresizingMaskIntoConstraints = false
		controller.view.addSubview(view)
		let guide = controller.view.safeAreaLayoutGuide
		NSLayoutConstraint.activate([
			view.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
			bannerAt == "top" ? view.topAnchor.constraint(equalTo: guide.topAnchor) : view.bottomAnchor.constraint(equalTo: guide.bottomAnchor)
		])
		banner = view
		view.load(Request())
	}

	private func removeBanner() {
		guard let view = banner else {
			return
		}
		view.removeFromSuperview()
		banner = nil
		send(["kind": "banner", "height": 0])
	}

	private func cover(_ on: Bool) {
		host?.send("cover", ["on": on])
	}

	private func finish(_ state: String?, _ reason: String?) {
		guard let now = showing else {
			return
		}
		showing = nil
		host?.restoreAudio()
		let kind = kinds[now.placement]
		result(now.serial, state ?? (kind == "rewarded" && !now.earned ? "skipped" : "watched"), reason)
		if preloads.contains(now.placement) {
			load(now.placement)
		}
	}

	private func loadDone(_ placement: String, _ ad: NSObject?, _ error: Error?) {
		loading.remove(placement)
		if let ad = ad {
			loaded[placement] = ad
			delays[placement] = nil
			send(["kind": "loaded", "placement": placement])
			Task {
				try? await Task.sleep(nanoseconds: Ads.expiry)
				if loaded[placement] === ad {
					loaded[placement] = nil
					send(["kind": "unloaded", "placement": placement])
					load(placement)
				}
			}
			return
		}
		send(["kind": "unloaded", "placement": placement])
		let delay = min(Ads.slowest, (delays[placement] ?? 15) * 2)
		delays[placement] = delay
		Task {
			try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
			load(placement)
		}
	}

	private func result(_ serial: Int, _ state: String, _ reason: String?) {
		var sent: [String: Any] = ["kind": "result", "serial": serial, "state": state]
		if let reason = reason {
			sent["reason"] = reason
		}
		send(sent)
	}

	private func send(_ data: [String: Any]) {
		host?.send("ads", data)
	}

	private func unit(_ placement: String, _ kind: String) -> String? {
		#if DEBUG
		return Ads.demos[kind]
		#else
		return (config["units"] as? [String: String])?[placement]
		#endif
	}
}
#else
@MainActor
final class Ads {
	private weak var host: ShellHost?

	init(host: ShellHost, config: [String: Any]) {
		self.host = host
	}

	func banner(_ placement: String?, _ at: String) {}

	func load(_ placement: String) {}

	func privacy() {}

	func show(_ serial: Int, _ placement: String) {
		host?.send("ads", ["kind": "result", "serial": serial, "state": "no_fill"])
	}

	func start(_ placements: [[String: Any]]) {
		host?.send("ads", ["kind": "none"])
	}
}
#endif
