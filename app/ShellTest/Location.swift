import CoreLocation
import CoreMotion
import Foundation

@MainActor
final class Location: NSObject, CLLocationManagerDelegate {
	private var heading = false
	private let manager = CLLocationManager()
	private weak var host: ShellHost?
	private let motion = CMMotionManager()
	private var reading = false
	private var wanted = false

	init(host: ShellHost) {
		self.host = host
		super.init()
		manager.delegate = self
	}

	nonisolated static func fix(
		lat: Double,
		lon: Double,
		accuracy: Double,
		altitude: Double?,
		at: Double,
		speed: Double?
	) -> [String: Any] {
		return [
			"fix": [
				"accuracy": accuracy,
				"altitude": (altitude as Any?) ?? NSNull(),
				"at": at,
				"lat": lat,
				"lon": lon,
				"speed": (speed as Any?) ?? NSNull()
			],
			"kind": "fix"
		]
	}

	static func state(_ name: String) -> [String: Any] {
		return ["kind": "state", "state": name]
	}

	static func trueNorthQuaternion(_ x: Double, _ y: Double, _ z: Double, _ w: Double) -> [Double] {
		let half = Double.pi / 4
		let sin = Foundation.sin(half)
		let cos = Foundation.cos(half)
		return [cos * x - sin * y, cos * y + sin * x, cos * z + sin * w, cos * w - sin * z]
	}

	func start(fine: Bool, heading: Bool) {
		stop()
		self.heading = heading
		manager.desiredAccuracy = fine ? kCLLocationAccuracyBest : kCLLocationAccuracyHundredMeters
		host?.send("location", Location.state("off"))
		wanted = true
		begin()
	}

	func stop() {
		wanted = false
		reading = false
		manager.stopUpdatingLocation()
		manager.stopUpdatingHeading()
	}

	func motionStart() {
		guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else {
			return
		}
		motion.deviceMotionUpdateInterval = 1.0 / 60.0
		// True north needs Location Services: without the permission the heading is relative.
		let status = manager.authorizationStatus
		let located = status == .authorizedWhenInUse || status == .authorizedAlways
		let reference: CMAttitudeReferenceFrame = located ? .xTrueNorthZVertical : .xArbitraryCorrectedZVertical
		motion.startDeviceMotionUpdates(using: reference, to: .main) { [weak self] data, _ in
			guard let data = data else {
				return
			}
			let q = data.attitude.quaternion
			let sent = Location.trueNorthQuaternion(q.x, q.y, q.z, q.w)
			Task { @MainActor in
				self?.host?.send("motion", ["at": Date().timeIntervalSince1970, "quaternion": sent])
			}
		}
	}

	func motionStop() {
		motion.stopDeviceMotionUpdates()
	}

	private func begin() {
		switch manager.authorizationStatus {
		case .notDetermined:
			manager.requestWhenInUseAuthorization()
		case .denied, .restricted:
			host?.send("location", Location.state("denied"))
		default:
			reading = true
			manager.startUpdatingLocation()
			if heading && CLLocationManager.headingAvailable() {
				manager.startUpdatingHeading()
			}
			host?.send("location", Location.state("on"))
		}
	}

	nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
		Task { @MainActor in
			if self.wanted, manager.authorizationStatus != .notDetermined, !self.reading {
				self.begin()
			}
		}
	}

	nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
		guard let place = locations.last else {
			return
		}
		let sent = Location.fix(
			lat: place.coordinate.latitude,
			lon: place.coordinate.longitude,
			accuracy: place.horizontalAccuracy,
			altitude: place.verticalAccuracy >= 0 ? place.altitude : nil,
			at: place.timestamp.timeIntervalSince1970,
			speed: place.speed >= 0 ? place.speed : nil
		)
		Task { @MainActor in
			self.host?.send("location", sent)
		}
	}

	nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
		guard newHeading.trueHeading >= 0 else {
			return
		}
		let sent: [String: Any] = [
			"accuracy": newHeading.headingAccuracy >= 0 ? newHeading.headingAccuracy : NSNull(),
			"at": newHeading.timestamp.timeIntervalSince1970,
			"heading": newHeading.trueHeading,
			"kind": "heading"
		]
		Task { @MainActor in
			self.host?.send("location", sent)
		}
	}

	nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
		let denied = (error as? CLError)?.code == .denied
		Task { @MainActor in
			self.host?.send("location", Location.state(denied ? "denied" : "unavailable"))
		}
	}
}
