import ARKit
import AVFoundation
import Foundation
import Network

@MainActor
final class FaceTracking: NSObject, ARSessionDelegate {
	private var link: NWConnection?
	private weak var host: ShellHost?
	private var running = false
	private var starts = 0
	private let session = ARSession()

	init(host: ShellHost) {
		self.host = host
		super.init()
		session.delegate = self
	}

	static func state(_ name: String) -> [String: Any] {
		return ["kind": "state", "state": name]
	}

	nonisolated static func shapes(_ face: ARFaceAnchor) -> [String: Float] {
		var shapes: [String: Float] = [:]
		for (location, value) in face.blendShapes {
			shapes[location.rawValue] = value.floatValue
		}
		return shapes
	}

	nonisolated static func reading(_ face: ARFaceAnchor, _ at: Double) -> [String: Any] {
		let head = simd_quatf(face.transform)
		let left = simd_quatf(face.leftEyeTransform)
		let right = simd_quatf(face.rightEyeTransform)
		let place = face.transform.columns.3
		return [
			"at": at,
			"blend_shapes": shapes(face),
			"eyes": [
				[left.imag.x, left.imag.y, left.imag.z, left.real],
				[right.imag.x, right.imag.y, right.imag.z, right.real]
			],
			"head": [
				"at": [place.x, place.y, place.z],
				"turn": [head.imag.x, head.imag.y, head.imag.z, head.real]
			]
		]
	}

	nonisolated static func padded(_ text: String) -> [UInt8] {
		var bytes = Array(text.utf8) + [0]
		while bytes.count % 4 != 0 {
			bytes.append(0)
		}
		return bytes
	}

	nonisolated static func float(_ value: Float) -> [UInt8] {
		let bits = value.bitPattern
		return [UInt8(bits >> 24 & 255), UInt8(bits >> 16 & 255), UInt8(bits >> 8 & 255), UInt8(bits & 255)]
	}

	nonisolated static func message(_ address: String, _ tags: String, _ args: [UInt8]) -> [UInt8] {
		let body = padded(address) + padded("," + tags) + args
		let size = UInt32(body.count)
		return [UInt8(size >> 24 & 255), UInt8(size >> 16 & 255), UInt8(size >> 8 & 255), UInt8(size & 255)] + body
	}

	nonisolated static func vmc(at: Double, shapes: [String: Float], turn: [Float]) -> Data {
		var bytes = padded("#bundle") + [0, 0, 0, 0, 0, 0, 0, 1]
		bytes += message("/VMC/Ext/T", "f", float(Float(at)))
		bytes += message(
			"/VMC/Ext/Bone/Pos",
			"sfffffff",
			padded("Head") + float(0) + float(0) + float(0) + float(turn[0]) + float(-turn[1]) + float(-turn[2]) + float(turn[3])
		)
		for (name, value) in shapes.sorted(by: { $0.key < $1.key }) {
			bytes += message("/VMC/Ext/Blend/Val", "sf", padded(name) + float(value))
		}
		bytes += message("/VMC/Ext/Blend/Apply", "", [])
		return Data(bytes)
	}

	func start(vmc: [String: Any]?) {
		stop()
		guard ARFaceTrackingConfiguration.isSupported else {
			host?.send("face", FaceTracking.state("unavailable"))
			return
		}
		switch AVCaptureDevice.authorizationStatus(for: .video) {
		case .denied, .restricted:
			host?.send("face", FaceTracking.state("denied"))
		case .notDetermined:
			let turn = starts
			AVCaptureDevice.requestAccess(for: .video) { granted in
				Task { @MainActor in
					if turn != self.starts {
						return
					}
					if granted {
						self.begin(vmc: vmc)
					} else {
						self.host?.send("face", FaceTracking.state("denied"))
					}
				}
			}
		default:
			begin(vmc: vmc)
		}
	}

	func stop() {
		starts += 1
		running = false
		session.pause()
		link?.cancel()
		link = nil
	}

	private func begin(vmc: [String: Any]?) {
		running = true
		if let vmc = vmc, let address = vmc["host"] as? String, let number = vmc["port"] as? NSNumber, let port = NWEndpoint.Port(rawValue: number.uint16Value) {
			let made = NWConnection(host: NWEndpoint.Host(address), port: port, using: .udp)
			made.start(queue: .main)
			link = made
		}
		session.run(ARFaceTrackingConfiguration(), options: [.resetTracking, .removeExistingAnchors])
		host?.send("face", FaceTracking.state("on"))
	}

	nonisolated func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) {
		guard let face = anchors.compactMap({ $0 as? ARFaceAnchor }).first, face.isTracked else {
			return
		}
		let at = Date().timeIntervalSince1970
		let sent: [String: Any] = [
			"face": FaceTracking.reading(face, at),
			"kind": "face"
		]
		let head = simd_quatf(face.transform)
		let packet = FaceTracking.vmc(at: at, shapes: FaceTracking.shapes(face), turn: [head.imag.x, head.imag.y, head.imag.z, head.real])
		Task { @MainActor in
			if self.running {
				self.host?.send("face", sent)
				self.link?.send(content: packet, completion: .idempotent)
			}
		}
	}

	nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
		Task { @MainActor in
			self.running = false
			self.host?.send("face", FaceTracking.state("unavailable"))
		}
	}
}
