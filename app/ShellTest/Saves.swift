import Foundation

final class Saves {
	private static let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-.")
	private let folder: URL

	init(folder: URL) {
		self.folder = folder
	}

	static func appFolder() -> URL {
		let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
		return support.appendingPathComponent("saves", isDirectory: true)
	}

	static func named(_ name: String) -> Bool {
		guard let first = name.first, first != "." else {
			return false
		}
		return name.allSatisfy { allowed.contains($0) }
	}

	func list() throws -> [String] {
		let files = FileManager.default
		guard files.fileExists(atPath: folder.path) else {
			return []
		}
		return try files.contentsOfDirectory(atPath: folder.path).filter { name in
			var directory: ObjCBool = false
			let found = files.fileExists(
				atPath: folder.appendingPathComponent(name).path,
				isDirectory: &directory
			)
			return Saves.named(name) && found && !directory.boolValue
		}.sorted()
	}

	func read(_ name: String) throws -> String? {
		let file = try self.file(name)
		guard FileManager.default.fileExists(atPath: file.path) else {
			return nil
		}
		guard let data = try? Data(contentsOf: file), let text = String(data: data, encoding: .utf8) else {
			throw ShellError("the file cannot be read")
		}
		return text
	}

	func remove(_ name: String) throws {
		let file = try self.file(name)
		if FileManager.default.fileExists(atPath: file.path) {
			try FileManager.default.removeItem(at: file)
		}
	}

	func write(_ name: String, _ text: String) throws {
		let file = try self.file(name)
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		try Data(text.utf8).write(to: file, options: .atomic)
	}

	private func file(_ name: String) throws -> URL {
		guard Saves.named(name) else {
			throw ShellError("no save may be named \(name)")
		}
		return folder.appendingPathComponent(name, isDirectory: false)
	}
}
