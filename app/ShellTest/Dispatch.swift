import UIKit
import WebKit

struct ShellError: LocalizedError {
	let message: String

	init(_ message: String) {
		self.message = message
	}

	var errorDescription: String? {
		return message
	}
}

@MainActor
protocol ShellHost: AnyObject {
	func audioSession(rate: Double, bufferMs: Double) throws -> [String: Any]

	var controller: UIViewController { get }

	var insets: [String: Double] { get }

	var scene: UIScene? { get }

	func openStore(url: String?)

	func orient(to: String?)

	func present(_ controller: UIViewController, animated: Bool, completion: (() -> Void)?)

	func requestReview()

	func restoreAudio()

	func rumble(strength: Double, ms: Double)

	func send(_ name: String, _ data: Any?)
}

@MainActor
final class Dispatch: NSObject, WKScriptMessageHandlerWithReply {
	private let ads: Ads
	private let face: FaceTracking
	private let gameCenter: GameCenter
	private let location: Location
	private let saves: Saves
	private weak var host: ShellHost?
	private let store: Store
	private let world: ArWorld

	init(
		saves: Saves,
		host: ShellHost,
		products: [String: String],
		achievements: [String: String],
		leaderboards: [String: String],
		accessPoint: Bool,
		ads: [String: Any]
	) {
		self.ads = Ads(host: host, config: ads)
		self.face = FaceTracking(host: host)
		self.gameCenter = GameCenter(
			host: host,
			achievements: achievements,
			leaderboards: leaderboards,
			accessPoint: accessPoint
		)
		self.location = Location(host: host)
		self.saves = saves
		self.host = host
		self.store = Store(host: host, products: products)
		self.world = ArWorld(host: host)
		gameCenter.start()
	}

	func fit() {
		world.fit()
	}

	func resume() {
		store.resume()
	}

	static func event(_ name: String, _ data: Any?) -> String? {
		var sent: [String: Any] = ["event": name]
		if let data = data {
			sent["data"] = data
		}
		guard let json = try? JSONSerialization.data(withJSONObject: sent) else {
			return nil
		}
		return String(data: json, encoding: .utf8)
	}

	static func sides(_ insets: UIEdgeInsets) -> [String: Double] {
		return [
			"bottom": Double(insets.bottom),
			"left": Double(insets.left),
			"right": Double(insets.right),
			"top": Double(insets.top)
		]
	}

	func userContentController(
		_ userContentController: WKUserContentController,
		didReceive message: WKScriptMessage,
		replyHandler: @escaping (Any?, String?) -> Void
	) {
		guard message.frameInfo.isMainFrame, message.frameInfo.request.url?.scheme == "app" else {
			replyHandler(nil, "the iOS shell answers only the game's own page")
			return
		}
		let sent = message.body as? [String: Any] ?? [:]
		let op = sent["op"] as? String ?? ""
		let args = sent["args"] as? [String: Any] ?? [:]
		do {
			let result = try answer(op, args)
			replyHandler(result, nil)
		} catch {
			replyHandler(nil, error.localizedDescription)
		}
	}

	func answer(_ op: String, _ args: [String: Any]) throws -> Any {
		switch op {
		case "achieve":
			gameCenter.achieve(try string(args, "id"))
			return NSNull()
		case "ads_banner":
			ads.banner(args["placement"] as? String, args["at"] as? String ?? "bottom")
			return NSNull()
		case "ads_load":
			ads.load(try string(args, "placement"))
			return NSNull()
		case "ads_privacy":
			ads.privacy()
			return NSNull()
		case "ads_show":
			ads.show(Int(try number(args, "serial")), try string(args, "placement"))
			return NSNull()
		case "ads_start":
			ads.start(args["placements"] as? [[String: Any]] ?? [])
			return NSNull()
		case "ar_anchor":
			world.anchor(
				id: try string(args, "id"),
				place: args["place"] as? [Double] ?? [],
				turn: args["turn"] as? [Double] ?? []
			)
			return NSNull()
		case "ar_drawn":
			world.drawn(Int(try number(args, "frame")))
			return NSNull()
		case "ar_hit":
			world.hit(serial: Int(try number(args, "serial")), x: try number(args, "x"), y: try number(args, "y"))
			return NSNull()
		case "ar_start":
			world.start(args)
			return NSNull()
		case "ar_stop":
			world.stop()
			return NSNull()
		case "ar_support":
			return ArWorld.support()
		case "audio_session":
			guard let host = host else {
				throw ShellError("the shell is gone")
			}
			return try host.audioSession(rate: try number(args, "rate"), bufferMs: try number(args, "buffer_ms"))
		case "face_start":
			face.start(vmc: args["vmc"] as? [String: Any])
			return NSNull()
		case "face_stop":
			face.stop()
			return NSNull()
		case "leaderboards_ask":
			gameCenter.leaderboardsAsk(args["ask"] as? [String: Any] ?? [:])
			return NSNull()
		case "leaderboards_start":
			gameCenter.leaderboardsStart(args["boards"] as? [String: Any] ?? [:])
			return NSNull()
		case "location_geofences":
			return NSNull()
		case "location_start":
			location.start(fine: (args["accuracy"] as? String ?? "fine") == "fine", heading: args["heading"] as? Bool ?? true)
			return NSNull()
		case "location_stop":
			location.stop()
			return NSNull()
		case "motion_start":
			location.motionStart()
			return NSNull()
		case "motion_stop":
			location.motionStop()
			return NSNull()
		case "native":
			guard let host = host else {
				throw ShellError("the shell is gone")
			}
			guard let op = nativeOps[try string(args, "name")] else {
				return ["none": true]
			}
			return ["value": try op(host, args["input"])]
		case "packs":
			return [String]()
		case "packs_fetch":
			for id in args["ids"] as? [String] ?? [] {
				host?.send("packs", ["failed": id, "reason": "unsupported"])
			}
			return NSNull()
		case "review":
			host?.requestReview()
			return NSNull()
		case "hello":
			return ["insets": host?.insets ?? Dispatch.sides(.zero)]
		case "open_store":
			host?.openStore(url: args["url"] as? String)
			return NSNull()
		case "orientation":
			host?.orient(to: args["to"] as? String)
			return NSNull()
		case "rumble":
			let strength = try number(args, "strength")
			let ms = try number(args, "ms")
			host?.rumble(strength: strength, ms: ms)
			return NSNull()
		case "storage_list":
			return try saves.list()
		case "storage_read":
			if let text = try saves.read(string(args, "name")) {
				return text
			}
			return NSNull()
		case "storage_remove":
			try saves.remove(string(args, "name"))
			return NSNull()
		case "storage_write":
			try saves.write(string(args, "name"), string(args, "text"))
			return NSNull()
		case "store_buy":
			store.buy(try string(args, "id"), Int(try number(args, "serial")))
			return NSNull()
		case "store_finish":
			store.finish(try string(args, "token"))
			return NSNull()
		case "store_manage":
			store.manage()
			return NSNull()
		case "store_restore":
			store.restore()
			return NSNull()
		case "store_start":
			store.start(args["ids"] as? [String] ?? [])
			return NSNull()
		default:
			throw ShellError("the iOS shell has no op \(op)")
		}
	}

	private func number(_ args: [String: Any], _ key: String) throws -> Double {
		guard let value = args[key] as? NSNumber else {
			throw ShellError("the op needs the number \(key)")
		}
		return value.doubleValue
	}

	private func string(_ args: [String: Any], _ key: String) throws -> String {
		guard let value = args[key] as? String else {
			throw ShellError("the op needs the string \(key)")
		}
		return value
	}
}
