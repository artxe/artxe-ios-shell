import StoreKit
import UIKit

@MainActor
final class Store {
	private var asked: String?
	private var asking: Int?
	private var expiry: Task<Void, Never>?
	private var games: [String: String] = [:]
	private weak var host: ShellHost?
	private var known: [String: String] = [:]
	private var pendings: [String: String] = [:]
	private let products: [String: String]
	private var started = false
	private var subscriptionProducts: [Product] = []
	private var transactions: [String: Transaction] = [:]
	private var updates: Task<Void, Never>?

	init(host: ShellHost, products: [String: String]) {
		self.host = host
		self.products = products
	}

	func buy(_ id: String, _ serial: Int) {
		let store = storeId(id)
		games[store] = id
		asked = store
		asking = serial
		Task {
			do {
				guard let product = try await Product.products(for: [store]).first else {
					failed("unavailable", nil)
					return
				}
				let result: Product.PurchaseResult
				if #available(iOS 17.0, *), let scene = host?.scene {
					result = try await product.purchase(confirmIn: scene)
				} else {
					result = try await product.purchase()
				}
				switch result {
				case .success(let verification):
					switch verification {
					case .verified(let transaction):
						await handle(transaction, verification.jwsRepresentation)
					case .unverified(_, let error):
						failed("failed", error.localizedDescription)
					}
				case .pending:
					let token = "pending:\(store)"
					pendings[store] = token
					purchase(id, token, token, "pending", asking)
					asking = nil
				case .userCancelled:
					failed("cancelled", nil)
				@unknown default:
					failed("failed", "the App Store answered something this shell does not know")
				}
			} catch {
				failed("failed", error.localizedDescription)
			}
		}
	}

	func finish(_ token: String) {
		guard let transaction = transactions[token] else {
			return
		}
		Task {
			await transaction.finish()
			transactions[token] = nil
			send(["kind": "finished", "token": token])
			if transaction.productType == .autoRenewable {
				await sendSubscriptions()
			}
		}
	}

	func manage() {
		guard let scene = host?.scene as? UIWindowScene else {
			return
		}
		Task {
			try? await AppStore.showManageSubscriptions(in: scene)
			await sendSubscriptions()
		}
	}

	func restore() {
		guard started else {
			return
		}
		Task {
			try? await AppStore.sync()
			await deliver()
		}
	}

	func resume() {
		guard started else {
			return
		}
		Task {
			await sendSubscriptions()
		}
	}

	func start(_ ids: [String]) {
		for id in ids {
			games[storeId(id)] = id
		}
		started = true
		updates?.cancel()
		updates = Task {
			for await result in Transaction.updates {
				if case .verified(let transaction) = result {
					await handle(transaction, result.jwsRepresentation)
				}
			}
		}
		Task {
			let found = (try? await Product.products(for: Array(games.keys))) ?? []
			let priced = found.compactMap { product -> [String: String]? in
				guard let id = games[product.id] else {
					return nil
				}
				var entry = ["id": id, "price": product.displayPrice]
				if let period = product.subscription?.subscriptionPeriod {
					entry["period"] = Store.iso(period)
				}
				return entry
			}
			subscriptionProducts = found.filter { $0.subscription != nil }
			send(["kind": "ready", "products": priced, "store": "app_store"])
			await deliver()
		}
	}

	private func deliver() async {
		var now: [String: String] = [:]
		for await result in Transaction.currentEntitlements {
			if case .verified(let transaction) = result, transaction.revocationDate == nil,
				transaction.productType != .autoRenewable, let id = games[transaction.productID] {
				now[String(transaction.id)] = id
			}
		}
		send(["ids": Array(Set(now.values)), "kind": "owned"])
		for (token, id) in known where now[token] == nil {
			send(["id": id, "kind": "revoked", "token": token])
		}
		known = now
		await sendSubscriptions()
		for await result in Transaction.unfinished {
			if case .verified(let transaction) = result {
				await handle(transaction, result.jwsRepresentation)
			}
		}
	}

	private func sendSubscriptions() async {
		guard !subscriptionProducts.isEmpty else {
			return
		}
		var list: [[String: Any]] = []
		var soonest: Date?
		for product in subscriptionProducts {
			guard let id = games[product.id],
				let statuses = try? await product.subscription?.status,
				let status = statuses.first(where: { Store.state($0.state) != nil }),
				case .verified(let transaction) = status.transaction,
				let state = Store.state(status.state)
			else {
				continue
			}
			var renewing = false
			if case .verified(let info) = status.renewalInfo {
				renewing = info.willAutoRenew
			}
			var expires: Any = NSNull()
			if let date = transaction.expirationDate {
				expires = Int((date.timeIntervalSince1970 * 1000).rounded())
				if date > Date(), soonest.map({ date < $0 }) ?? true {
					soonest = date
				}
			}
			list.append([
				"expires": expires,
				"id": id,
				"renewing": renewing,
				"state": state,
				"store": "app_store",
				"token": String(transaction.originalID)
			])
		}
		send(["kind": "subscriptions", "list": list])
		expiry?.cancel()
		expiry = nil
		if let date = soonest {
			expiry = Task {
				try? await Task.sleep(nanoseconds: UInt64(max(1, date.timeIntervalSinceNow + 60) * 1_000_000_000))
				if !Task.isCancelled {
					await sendSubscriptions()
				}
			}
		}
	}

	private static func iso(_ period: Product.SubscriptionPeriod) -> String {
		switch period.unit {
		case .day:
			return "P\(period.value)D"
		case .week:
			return "P\(period.value)W"
		case .month:
			return "P\(period.value)M"
		case .year:
			return "P\(period.value)Y"
		@unknown default:
			return "P\(period.value)M"
		}
	}

	private static func state(_ state: Product.SubscriptionInfo.RenewalState) -> String? {
		switch state {
		case .subscribed:
			return "active"
		case .inGracePeriod:
			return "grace"
		case .inBillingRetryPeriod:
			return "suspended"
		default:
			return nil
		}
	}

	private func failed(_ state: String, _ reason: String?) {
		guard let serial = asking else {
			return
		}
		asking = nil
		var result: [String: Any] = ["kind": "result", "serial": serial, "state": state]
		if let reason = reason {
			result["reason"] = reason
		}
		send(result)
	}

	private func handle(_ transaction: Transaction, _ jws: String) async {
		guard let id = games[transaction.productID] else {
			return
		}
		let token = String(transaction.id)
		if transaction.productType == .autoRenewable,
			transaction.revocationDate != nil || transaction.originalID != transaction.id
				&& !(asking != nil && asked == transaction.productID) {
			await transaction.finish()
			await sendSubscriptions()
			return
		}
		if transaction.revocationDate != nil {
			known[token] = nil
			send(["id": id, "kind": "revoked", "token": token])
			await transaction.finish()
			return
		}
		if let placeholder = pendings.removeValue(forKey: transaction.productID) {
			send(["kind": "finished", "token": placeholder])
		}
		transactions[token] = transaction
		var serial: Int?
		if asked == transaction.productID {
			serial = asking
			asking = nil
		}
		purchase(id, token, jws, "bought", serial)
	}

	private func purchase(_ id: String, _ token: String, _ receipt: String, _ state: String, _ serial: Int?) {
		send([
			"kind": "purchase",
			"purchase": [
				"id": id,
				"kind": "unlock",
				"receipt": receipt,
				"serial": serial.map { $0 as Any } ?? NSNull(),
				"state": state,
				"store": "app_store",
				"token": token
			] as [String: Any]
		])
	}

	private func send(_ data: [String: Any]) {
		host?.send("store", data)
	}

	private func storeId(_ id: String) -> String {
		return products[id] ?? id
	}
}
