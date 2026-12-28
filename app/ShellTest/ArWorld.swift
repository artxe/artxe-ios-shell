import ARKit
import AVFoundation
import CoreImage
import UIKit

@MainActor
final class ArWorld: NSObject, ARSessionDelegate {
	private static let kept = 6

	private var anchors: [UUID: String] = [:]
	private var camera: AVCaptureSession?
	private nonisolated(unsafe) let context = CIContext()
	private nonisolated(unsafe) var counter = 0
	private nonisolated(unsafe) var interface = UIInterfaceOrientation.portrait
	private nonisolated(unsafe) var meshHeld: [UUID: ARMeshAnchor] = [:]
	private nonisolated(unsafe) var meshSent: [UUID: TimeInterval] = [:]
	private nonisolated(unsafe) var meshSeconds: Double = 1
	private nonisolated(unsafe) var shone: Float = -1
	private nonisolated(unsafe) var warmth: Float = -1
	private weak var host: ShellHost?
	private var images: [(frame: Int, image: CGImage)] = []
	private let layer = CALayer()
	private var preview: AVCaptureVideoPreviewLayer?
	private var running = false
	private var starts = 0
	private nonisolated(unsafe) var viewport = CGSize(width: 1, height: 1)
	private let session = ARSession()
	private var synced = false

	init(host: ShellHost) {
		self.host = host
		super.init()
		session.delegate = self
		session.delegateQueue = DispatchQueue(label: "artxe.ar.frames")
		layer.contentsGravity = .resizeAspectFill
		layer.masksToBounds = true
		// A flip from one landscape to the other keeps the view's size, so it may lay nothing out again.
		UIDevice.current.beginGeneratingDeviceOrientationNotifications()
		NotificationCenter.default.addObserver(self, selector: #selector(turned), name: UIDevice.orientationDidChangeNotification, object: nil)
	}

	@objc private func turned() {
		// One turn of the main queue later, so that the interface has its new orientation.
		Task { @MainActor in
			self.fit()
		}
	}

	nonisolated static func state(_ name: String, _ reason: String? = nil) -> [String: Any] {
		var sent: [String: Any] = ["kind": "state", "state": name]
		if let reason = reason {
			sent["reason"] = reason
		}
		return sent
	}

	static func support() -> [String: Any] {
		let back = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) != nil
		return [
			"faces": ARFaceTrackingConfiguration.isSupported,
			"lidar": ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh),
			"tracked": ARWorldTrackingConfiguration.isSupported,
			"turned": back
		]
	}

	nonisolated static func numbers(_ transform: simd_float4x4) -> [String: [Float]] {
		let turn = simd_quatf(transform)
		let place = transform.columns.3
		return [
			"place": [place.x, place.y, place.z],
			"turn": [turn.imag.x, turn.imag.y, turn.imag.z, turn.real]
		]
	}

	static func pictures(_ asked: [[String: Any]]) -> Set<ARReferenceImage> {
		let root = Bundle.main.bundleURL.appendingPathComponent("game", isDirectory: true)
		var found = Set<ARReferenceImage>()
		for picture in asked {
			guard let name = picture["name"] as? String, let path = picture["path"] as? String, let width = (picture["width"] as? NSNumber)?.doubleValue, width > 0 else {
				continue
			}
			let places = [
				root.appendingPathComponent(path),
				root.appendingPathComponent("assets", isDirectory: true).appendingPathComponent(path)
			]
			for place in places {
				if let seen = UIImage(contentsOfFile: place.path)?.cgImage {
					let made = ARReferenceImage(seen, orientation: .up, physicalWidth: CGFloat(width))
					made.name = name
					found.insert(made)
					break
				}
			}
		}
		return found
	}

	nonisolated static func mesh(_ anchor: ARMeshAnchor, _ change: String) -> [String: Any] {
		var positions: [Float] = []
		var indices: [UInt32] = []
		if change != "removed" {
			let vertices = anchor.geometry.vertices
			let faces = anchor.geometry.faces
			positions.reserveCapacity(vertices.count * 3)
			for index in 0..<vertices.count {
				let at = vertices.buffer.contents().advanced(by: vertices.offset + vertices.stride * index).assumingMemoryBound(to: Float.self)
				let moved = anchor.transform * SIMD4<Float>(at[0], at[1], at[2], 1)
				positions.append(contentsOf: [moved.x, moved.y, moved.z])
			}
			let total = faces.count * faces.indexCountPerPrimitive
			indices.reserveCapacity(total)
			for index in 0..<total {
				let at = faces.buffer.contents().advanced(by: index * faces.bytesPerIndex).assumingMemoryBound(to: UInt32.self)
				indices.append(at.pointee)
			}
		}
		return [
			"change": change,
			"id": anchor.identifier.uuidString,
			"indices": indices,
			"kind": "mesh",
			"positions": positions
		]
	}

	static func orientation() -> UIInterfaceOrientation {
		return UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.interfaceOrientation }.first ?? .portrait
	}

	nonisolated static func upright(_ orientation: UIInterfaceOrientation) -> CGImagePropertyOrientation {
		switch orientation {
		case .portraitUpsideDown:
			return .left
		case .landscapeLeft:
			return .down
		case .landscapeRight:
			return .up
		default:
			return .right
		}
	}

	func start(_ how: [String: Any]) {
		stop()
		let tracked = (how["mode"] as? String ?? "tracked") == "tracked"
		if (how["camera"] as? String ?? "back") == "front" && !ARFaceTrackingConfiguration.isSupported {
			host?.send("ar", ArWorld.state("denied", "this iPhone cannot follow faces"))
			return
		}
		if tracked && !ARWorldTrackingConfiguration.isSupported {
			host?.send("ar", ArWorld.state("denied", "this iPhone cannot track the world"))
			return
		}
		switch AVCaptureDevice.authorizationStatus(for: .video) {
		case .denied, .restricted:
			host?.send("ar", ArWorld.state("denied"))
		case .notDetermined:
			let turn = starts
			AVCaptureDevice.requestAccess(for: .video) { granted in
				Task { @MainActor in
					if turn != self.starts {
						return
					}
					if granted {
						self.begin(how, tracked)
					} else {
						self.host?.send("ar", ArWorld.state("denied"))
					}
				}
			}
		default:
			begin(how, tracked)
		}
	}

	func stop() {
		starts += 1
		running = false
		session.pause()
		camera?.stopRunning()
		camera = nil
		preview?.removeFromSuperlayer()
		preview = nil
		layer.removeFromSuperlayer()
		layer.contents = nil
		images = []
		synced = false
		anchors = [:]
	}

	// The layers, the orientation and the sizes follow the view: at the start and whenever it is laid out again.
	func fit() {
		guard running, let view = host?.controller.view else {
			return
		}
		layer.frame = view.bounds
		preview?.frame = view.bounds
		interface = ArWorld.orientation()
		if !view.bounds.isEmpty {
			viewport = view.bounds.size
		}
		if let connection = preview?.connection {
			ArWorld.turn(connection, interface)
		}
	}

	nonisolated static func turn(_ connection: AVCaptureConnection, _ orientation: UIInterfaceOrientation) {
		if #available(iOS 17.0, *) {
			let angle: CGFloat
			switch orientation {
			case .portraitUpsideDown:
				angle = 270
			case .landscapeLeft:
				angle = 180
			case .landscapeRight:
				angle = 0
			default:
				angle = 90
			}
			if connection.isVideoRotationAngleSupported(angle) {
				connection.videoRotationAngle = angle
			}
		} else if connection.isVideoOrientationSupported {
			connection.videoOrientation = AVCaptureVideoOrientation(rawValue: orientation.rawValue) ?? .portrait
		}
	}

	func drawn(_ frame: Int) {
		interface = ArWorld.orientation()
		synced = true
		if let kept = images.first(where: { $0.frame == frame }) {
			layer.contents = kept.image
		}
	}

	func hit(serial: Int, x: Double, y: Double) {
		guard running, let frame = session.currentFrame, let view = host?.controller.view else {
			host?.send("ar", ["hits": [], "kind": "hits", "serial": serial])
			return
		}
		let size = view.bounds.size
		let orientation = ArWorld.orientation()
		let seen = CGPoint(x: x, y: y).applying(frame.displayTransform(for: orientation, viewportSize: size).inverted())
		let query = frame.raycastQuery(from: seen, allowing: .estimatedPlane, alignment: .any)
		let eye = frame.camera.transform.columns.3
		var hits: [[String: Any]] = []
		for found in session.raycast(query) {
			let at = found.worldTransform.columns.3
			let moved = ArWorld.numbers(found.worldTransform)
			var plane: Any = NSNull()
			if let anchor = found.anchor as? ARPlaneAnchor {
				plane = anchor.identifier.uuidString
			}
			hits.append([
				"distance": Double(simd_distance(SIMD3<Float>(at.x, at.y, at.z), SIMD3<Float>(eye.x, eye.y, eye.z))),
				"place": moved["place"] ?? [],
				"plane": plane,
				"turn": moved["turn"] ?? []
			])
		}
		host?.send("ar", ["hits": hits, "kind": "hits", "serial": serial])
	}

	func anchor(id: String, place: [Double], turn: [Double]) {
		guard running, place.count == 3, turn.count == 4 else {
			return
		}
		let rotation = simd_quatf(ix: Float(turn[0]), iy: Float(turn[1]), iz: Float(turn[2]), r: Float(turn[3]))
		var transform = simd_float4x4(rotation)
		transform.columns.3 = SIMD4<Float>(Float(place[0]), Float(place[1]), Float(place[2]), 1)
		let made = ARAnchor(name: id, transform: transform)
		anchors[made.identifier] = id
		session.add(anchor: made)
		host?.send("ar", [
			"change": "added",
			"id": id,
			"kind": "anchor",
			"place": place,
			"tracked": true,
			"turn": turn
		])
	}

	private func begin(_ how: [String: Any], _ tracked: Bool) {
		running = true
		meshSeconds = how["mesh_seconds"] as? Double ?? 1
		meshHeld = [:]
		meshSent = [:]
		guard let view = host?.controller.view else {
			return
		}
		if (how["camera"] as? String ?? "back") == "front" {
			view.layer.insertSublayer(layer, at: 0)
			let configuration = ARFaceTrackingConfiguration()
			configuration.isLightEstimationEnabled = how["light"] as? Bool ?? true
			configuration.maximumNumberOfTrackedFaces = ARFaceTrackingConfiguration.supportedNumberOfTrackedFaces
			session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
		} else if tracked {
			view.layer.insertSublayer(layer, at: 0)
			let configuration = ARWorldTrackingConfiguration()
			let planes = how["planes"]
			if let which = planes as? String {
				configuration.planeDetection = which == "vertical" ? [.vertical] : [.horizontal]
			} else if (planes as? Bool) ?? true {
				configuration.planeDetection = [.horizontal, .vertical]
			}
			configuration.isLightEstimationEnabled = how["light"] as? Bool ?? true
			if how["north"] as? Bool ?? false {
				configuration.worldAlignment = .gravityAndHeading
			}
			if how["meshes"] as? Bool ?? false, ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
				configuration.sceneReconstruction = .mesh
			}
			let pictures = ArWorld.pictures(how["images"] as? [[String: Any]] ?? [])
			if !pictures.isEmpty {
				configuration.detectionImages = pictures
				configuration.maximumNumberOfTrackedImages = pictures.count
			}
			session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
		} else {
			guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back), let input = try? AVCaptureDeviceInput(device: device) else {
				host?.send("ar", ArWorld.state("denied", "this iPhone has no back camera"))
				return
			}
			let made = AVCaptureSession()
			made.sessionPreset = .high
			if made.canAddInput(input) {
				made.addInput(input)
			}
			let shown = AVCaptureVideoPreviewLayer(session: made)
			shown.videoGravity = .resizeAspectFill
			view.layer.insertSublayer(shown, at: 0)
			preview = shown
			camera = made
			DispatchQueue.global(qos: .userInitiated).async {
				made.startRunning()
			}
		}
		fit()
		host?.send("ar", ArWorld.state("on"))
	}

	private func frames(_ frame: Int, _ image: CGImage, _ sent: [[String: Any]]) {
		guard running else {
			return
		}
		images.append((frame: frame, image: image))
		if images.count > ArWorld.kept {
			images.removeFirst()
		}
		if !synced {
			layer.contents = image
		}
		for event in sent {
			host?.send("ar", event)
		}
	}

	private func told(_ events: [[String: Any]]) {
		if running {
			for event in events {
				host?.send("ar", event)
			}
		}
	}

	nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
		counter += 1
		let number = counter
		let orientation = interface
		let view = frame.camera.viewMatrix(for: orientation).inverse
		let moved = ArWorld.numbers(view)
		let projection = frame.camera.projectionMatrix(for: orientation, viewportSize: viewport, zNear: 0.01, zFar: 100)
		var sent: [[String: Any]] = [[
			"frame": number,
			"kind": "pose",
			"pose": [
				"at": frame.timestamp,
				"fov": Double(2 * atan(1 / projection.columns.1.y)),
				"place": moved["place"] ?? [],
				"turn": moved["turn"] ?? []
			]
		]]
		if let estimate = frame.lightEstimate, abs(Float(estimate.ambientIntensity) - shone) > 10 || abs(Float(estimate.ambientColorTemperature) - warmth) > 50 {
			shone = Float(estimate.ambientIntensity)
			warmth = Float(estimate.ambientColorTemperature)
			sent.append([
				"ambient": estimate.ambientIntensity / 1000,
				"color": NSNull(),
				"direction": NSNull(),
				"harmonics": NSNull(),
				"kind": "light",
				"sun": NSNull(),
				"temperature": estimate.ambientColorTemperature
			])
		}
		sent.append(contentsOf: meshesDue())
		let picture = CIImage(cvPixelBuffer: frame.capturedImage).oriented(ArWorld.upright(orientation))
		guard let image = context.createCGImage(picture, from: picture.extent) else {
			Task { @MainActor in
				self.told(sent)
			}
			return
		}
		Task { @MainActor in
			self.frames(number, image, sent)
		}
	}

	nonisolated func session(_ session: ARSession, didAdd anchors: [ARAnchor]) {
		changed(anchors, "added")
	}

	nonisolated func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) {
		changed(anchors, "changed")
	}

	nonisolated func session(_ session: ARSession, didRemove anchors: [ARAnchor]) {
		changed(anchors, "removed")
	}

	nonisolated func session(_ session: ARSession, cameraDidChangeTrackingState camera: ARCamera) {
		var name = "on"
		switch camera.trackingState {
		case .normal:
			name = "on"
		case .limited:
			name = "limited"
		case .notAvailable:
			name = "lost"
		}
		Task { @MainActor in
			self.told([ArWorld.state(name)])
		}
	}

	nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
		let reason = error.localizedDescription
		Task { @MainActor in
			self.told([ArWorld.state("lost", reason)])
		}
	}

	nonisolated private func meshed(_ anchor: ARMeshAnchor, _ change: String) -> [[String: Any]] {
		let id = anchor.identifier
		let now = ProcessInfo.processInfo.systemUptime
		if change == "removed" {
			meshSent[id] = nil
			meshHeld[id] = nil
			return [ArWorld.mesh(anchor, change)]
		}
		if change == "changed", let last = meshSent[id], now - last < meshSeconds {
			meshHeld[id] = anchor
			return []
		}
		meshSent[id] = now
		meshHeld[id] = nil
		return [ArWorld.mesh(anchor, change)]
	}

	nonisolated private func meshesDue() -> [[String: Any]] {
		if meshHeld.isEmpty {
			return []
		}
		let now = ProcessInfo.processInfo.systemUptime
		var due: [[String: Any]] = []
		for (id, anchor) in meshHeld where now - (meshSent[id] ?? 0) >= meshSeconds {
			meshSent[id] = now
			meshHeld[id] = nil
			due.append(ArWorld.mesh(anchor, "changed"))
		}
		return due
	}

	nonisolated private func changed(_ anchors: [ARAnchor], _ change: String) {
		var sent: [[String: Any]] = []
		for anchor in anchors {
			if let seen = anchor as? ARImageAnchor {
				let moved = ArWorld.numbers(seen.transform)
				sent.append([
					"change": change,
					"id": seen.identifier.uuidString,
					"kind": "image",
					"name": seen.referenceImage.name ?? "",
					"place": moved["place"] ?? [],
					"tracked": seen.isTracked && change != "removed",
					"turn": moved["turn"] ?? []
				])
				continue
			}
			if let mesh = anchor as? ARMeshAnchor {
				sent.append(contentsOf: meshed(mesh, change))
				continue
			}
			if let face = anchor as? ARFaceAnchor {
				sent.append([
					"change": change,
					"face": FaceTracking.reading(face, Date().timeIntervalSince1970),
					"id": face.identifier.uuidString,
					"kind": "face",
					"tracked": face.isTracked && change != "removed"
				])
				continue
			}
			guard let plane = anchor as? ARPlaneAnchor else {
				if change != "added", anchor.name != nil {
					let moved = ArWorld.numbers(anchor.transform)
					sent.append([
						"change": change,
						"id": anchor.name ?? "",
						"kind": "anchor",
						"place": moved["place"] ?? [],
						"tracked": change != "removed",
						"turn": moved["turn"] ?? []
					])
				}
				continue
			}
			let center = plane.transform * SIMD4<Float>(plane.center.x, plane.center.y, plane.center.z, 1)
			let moved = ArWorld.numbers(plane.transform)
			var facing = "up"
			if plane.alignment == .vertical {
				facing = "wall"
			} else if case .ceiling = plane.classification {
				facing = "down"
			}
			let outline = plane.geometry.boundaryVertices.map { [Double($0.x), Double($0.z)] }
			sent.append([
				"change": change,
				"facing": facing,
				"id": plane.identifier.uuidString,
				"kind": "plane",
				"outline": outline,
				"place": [center.x, center.y, center.z],
				"size": [Double(plane.extent.x), Double(plane.extent.z)],
				"turn": moved["turn"] ?? []
			])
		}
		if !sent.isEmpty {
			let events = sent
			Task { @MainActor in
				self.told(events)
			}
		}
	}
}
