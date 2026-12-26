// What a game gets from a leaderboard ask. Compiled with app/ShellTest/BoardRanks.swift by the workflow.
import Foundation

var failed = 0

func expect(_ what: String, _ got: NSRange?, _ first: Int?, _ length: Int = 0) {
	if got?.location != first || first != nil && got?.length != length {
		print("\(what): got \(String(describing: got))")
		failed += 1
	}
}

func expect(_ what: String, _ got: Bool, _ wanted: Bool) {
	if got != wanted {
		print("\(what): got \(got)")
		failed += 1
	}
}

expect("the top ten start at rank 1", BoardRanks.ranks(around: "top", from: 1, count: 10, mine: nil), 1, 10)
expect("the top from rank 11", BoardRanks.ranks(around: "top", from: 11, count: 5, mine: nil), 11, 5)
expect("a hundred entries", BoardRanks.ranks(around: "top", from: 1, count: 100, mine: nil), 1, 100)
expect("friends ignore from and count", BoardRanks.ranks(around: "friends", from: 7, count: 3, mine: nil), 1, 100)
expect("around the player", BoardRanks.ranks(around: "me", from: -4, count: 9, mine: 50), 46, 9)
expect("around the leader", BoardRanks.ranks(around: "me", from: -4, count: 9, mine: 2), 1, 9)
expect("around a player with no score", BoardRanks.ranks(around: "me", from: -4, count: 9, mine: nil), nil)

expect("a first score is kept", BoardRanks.keeps(5, over: nil, ascending: false), true)
expect("a higher score is kept", BoardRanks.keeps(9, over: 5, ascending: false), true)
expect("a lower score is not kept", BoardRanks.keeps(3, over: 5, ascending: false), false)
expect("an equal score is not kept", BoardRanks.keeps(5, over: 5, ascending: false), false)
expect("a faster time is kept", BoardRanks.keeps(3, over: 5, ascending: true), true)
expect("a slower time is not kept", BoardRanks.keeps(9, over: 5, ascending: true), false)

let orders = ["best": "desc", "daily_*": "asc", "daily_points_*": "desc"]
expect("a board's own order", BoardRanks.ascending(orders, "best"), false)
expect("a family's order", BoardRanks.ascending(orders, "daily_3"), true)
expect("the longest family's order", BoardRanks.ascending(orders, "daily_points_3"), false)
expect("a board with no order", BoardRanks.ascending(orders, "other"), false)

if failed > 0 {
	print("\(failed) rank checks failed")
	exit(1)
}
print("rank checks passed")
