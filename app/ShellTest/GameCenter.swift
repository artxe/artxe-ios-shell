import GameKit
import UIKit

@MainActor
final class GameCenter {
	private static let kept = "achievements"
	private let accessPoint: Bool
	private let achievements: [String: String]
	private weak var host: ShellHost?
	private let saves: Saves
	private var signed = false

	private let leaderboards: [String: String]
	private var orders: [String: String] = [:]

	init(host: ShellHost, achievements: [String: String], leaderboards: [String: String], accessPoint: Bool) {
		self.accessPoint = accessPoint
		self.achievements = achievements
		self.leaderboards = leaderboards
		self.host = host
		self.saves = Saves(
			folder: Saves.appFolder().deletingLastPathComponent().appendingPathComponent("shell", isDirectory: true)
		)
	}

	func achieve(_ id: String) {
		guard !achievements.isEmpty, let store = achievements[id] else {
			return
		}
		if signed {
			report(store)
		} else {
			keep(store)
		}
	}

	func start() {
		guard !achievements.isEmpty || !leaderboards.isEmpty || accessPoint else {
			return
		}
		GKLocalPlayer.local.authenticateHandler = { [weak self] controller, error in
			Task { @MainActor in
				self?.authenticated(controller)
			}
		}
	}

	private func authenticated(_ controller: UIViewController?) {
		if let controller = controller {
			host?.present(controller, animated: true, completion: nil)
			return
		}
		signed = GKLocalPlayer.local.isAuthenticated
		GKAccessPoint.shared.isActive = signed && accessPoint
		guard signed else {
			return
		}
		let held = kept()
		if !held.isEmpty {
			try? saves.remove(GameCenter.kept)
		}
		for id in held {
			report(id)
		}
	}

	private func keep(_ id: String) {
		var held = kept()
		guard !held.contains(id) else {
			return
		}
		held.append(id)
		if let data = try? JSONSerialization.data(withJSONObject: held), let text = String(data: data, encoding: .utf8) {
			try? saves.write(GameCenter.kept, text)
		}
	}

	private func kept() -> [String] {
		guard
			let text = try? saves.read(GameCenter.kept),
			let data = text.data(using: .utf8),
			let held = try? JSONSerialization.jsonObject(with: data) as? [String]
		else {
			return []
		}
		return held
	}

	func leaderboardsStart(_ boards: [String: Any]) {
		orders = boards.compactMapValues { ($0 as? [String: Any])?["order"] as? String }
		guard !leaderboards.isEmpty else {
			host?.send("leaderboards", ["kind": "none"])
			return
		}
		host?.send("leaderboards", ["kind": "ready", "service": "game_center"])
	}

	func leaderboardsAsk(_ sent: [String: Any]) {
		let serial = sent["serial"] as? Int ?? 0
		let name = sent["board"] as? String ?? ""
		guard signed, sent["kind"] as? String != "file" else {
			answer(serial, ["state": "unavailable"])
			return
		}
		guard let store = leaderboards[name] else {
			answer(serial, ["reason": "no board \(name) for game_center", "state": "failed"])
			return
		}
		Task { @MainActor in
			do {
				let found = try await GKLeaderboard.loadLeaderboards(IDs: [store])
				guard let board = found.first else {
					answer(serial, ["reason": "no board \(name) for game_center", "state": "failed"])
					return
				}
				if sent["kind"] as? String == "post" {
					let score = sent["score"] as? Int ?? 0
					let (old, _) = try await board.loadEntries(for: [GKLocalPlayer.local], timeScope: .allTime)
					try await board.submitScore(score, context: 0, player: GKLocalPlayer.local)
					if let old = old, !BoardRanks.keeps(score, over: old.score, ascending: BoardRanks.ascending(orders, name)) {
						answer(serial, ["entry": entry(old, true), "state": "not_kept"])
						return
					}
					let (mine, _) = try await board.loadEntries(for: [GKLocalPlayer.local], timeScope: .allTime)
					guard let me = mine else {
						answer(serial, ["reason": "the leaderboard cannot be read", "state": "failed"])
						return
					}
					answer(serial, ["entry": entry(me, true), "state": "kept"])
					return
				}
				let around = sent["around"] as? String ?? "top"
				let from = sent["from"] as? Int ?? (around == "me" ? -4 : 1)
				let count = sent["count"] as? Int ?? 10
				var rank: Int?
				if around == "me" {
					let (mine, _) = try await board.loadEntries(for: [GKLocalPlayer.local], timeScope: .allTime)
					rank = mine?.rank
				}
				let range = BoardRanks.ranks(around: around, from: from, count: count, mine: rank)
				// With no rank of the player's own, one rank is still read for the total.
				let (_, entries, total) = try await board.loadEntries(
					for: around == "friends" ? .friendsOnly : .global,
					timeScope: .allTime,
					range: range ?? NSRange(location: 1, length: 1)
				)
				let shown = range == nil ? [] : entries.map { entry($0, $0.player == GKLocalPlayer.local) }
				answer(serial, ["entries": shown, "state": "read", "total": total])
			} catch {
				answer(serial, ["reason": error.localizedDescription, "state": "failed"])
			}
		}
	}

	private func answer(_ serial: Int, _ result: [String: Any]) {
		host?.send("leaderboards", ["kind": "answer", "result": result, "serial": serial])
	}

	private func entry(_ found: GKLeaderboard.Entry, _ me: Bool) -> [String: Any] {
		return [
			"file": NSNull(),
			"me": me,
			"name": found.player.displayName,
			"player": found.player.gamePlayerID,
			"rank": found.rank,
			"score": found.score
		]
	}

	private func report(_ id: String) {
		let achievement = GKAchievement(identifier: id)
		achievement.percentComplete = 100
		achievement.showsCompletionBanner = true
		GKAchievement.report([achievement]) { error in
			if error != nil {
				Task { @MainActor in
					self.keep(id)
				}
			}
		}
	}
}
