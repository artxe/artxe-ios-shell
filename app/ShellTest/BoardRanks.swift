import Foundation

// The arithmetic of a leaderboard ask, apart from GameKit so that it runs on its own.
enum BoardRanks {
	// Apple allows at most 100 ranks in one read.
	static let most = 100

	// The order of a board by its name, or else by the longest family (a name ending in *) that holds it.
	static func ascending(_ orders: [String: String], _ name: String) -> Bool {
		if let order = orders[name] {
			return order == "asc"
		}
		let family = orders.keys
			.filter { $0.hasSuffix("*") && name.hasPrefix(String($0.dropLast())) }
			.max { $0.count < $1.count }
		return family.flatMap { orders[$0] } == "asc"
	}

	static func keeps(_ score: Int, over old: Int?, ascending: Bool) -> Bool {
		guard let old = old else {
			return true
		}
		return ascending ? score < old : score > old
	}

	// The ranks to read, 1-based: top from rank `from`, me from `from` ranks away from the player's own, friends all.
	// Nil when the player asks around a rank of their own and has none.
	static func ranks(around: String, from: Int, count: Int, mine: Int?) -> NSRange? {
		let length = max(1, min(count, most))
		if around == "friends" {
			return NSRange(location: 1, length: most)
		}
		if around == "me" {
			return mine.map { NSRange(location: max(1, $0 + from), length: length) }
		}
		return NSRange(location: max(1, from), length: length)
	}
}
