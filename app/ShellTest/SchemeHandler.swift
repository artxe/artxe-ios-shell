import Foundation
import WebKit

final class SchemeHandler: NSObject, WKURLSchemeHandler {
	private static let types: [String: String] = [
		"avif": "image/avif",
		"css": "text/css",
		"gif": "image/gif",
		"html": "text/html",
		"jpeg": "image/jpeg",
		"jpg": "image/jpeg",
		"js": "text/javascript",
		"json": "application/json",
		"m4a": "audio/mp4",
		"mp3": "audio/mpeg",
		"mp4": "video/mp4",
		"ogg": "audio/ogg",
		"opus": "audio/ogg",
		"otf": "font/otf",
		"png": "image/png",
		"svg": "image/svg+xml",
		"ttf": "font/ttf",
		"txt": "text/plain",
		"wasm": "application/wasm",
		"wav": "audio/wav",
		"webm": "video/webm",
		"webp": "image/webp",
		"woff": "font/woff",
		"woff2": "font/woff2"
	]
	private let root = Bundle.main.bundleURL.appendingPathComponent("game", isDirectory: true).standardizedFileURL

	static func part(_ range: String, _ count: Int) -> Range<Int>? {
		guard range.hasPrefix("bytes="), count > 0 else {
			return nil
		}
		let ends = range.dropFirst(6).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
		guard ends.count == 2 else {
			return nil
		}
		if ends[0].isEmpty {
			guard let last = Int(ends[1]), last > 0 else {
				return nil
			}
			return max(0, count - last)..<count
		}
		guard let first = Int(ends[0]), first < count else {
			return nil
		}
		let asked: Int? = ends[1].isEmpty ? count - 1 : Int(ends[1]).map { min($0, count - 1) }
		guard let end = asked, end >= first else {
			return nil
		}
		return first..<(end + 1)
	}

	func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
		guard let url = urlSchemeTask.request.url else {
			urlSchemeTask.didFailWithError(URLError(.badURL))
			return
		}
		guard
			url.host == "game",
			let file = served(url.path),
			let data = try? Data(contentsOf: file, options: .mappedIfSafe)
		else {
			respond(urlSchemeTask, url, 404, ["Content-Type": "text/plain"], Data())
			return
		}
		var headers = [
			"Accept-Ranges": "bytes",
			"Content-Type": SchemeHandler.types[file.pathExtension.lowercased()] ?? "application/octet-stream"
		]
		if
			let range = urlSchemeTask.request.value(forHTTPHeaderField: "Range"),
			let part = SchemeHandler.part(range, data.count)
		{
			headers["Content-Range"] = "bytes \(part.lowerBound)-\(part.upperBound - 1)/\(data.count)"
			respond(urlSchemeTask, url, 206, headers, data.subdata(in: part))
			return
		}
		respond(urlSchemeTask, url, 200, headers, data)
	}

	func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}

	private func respond(_ task: WKURLSchemeTask, _ url: URL, _ status: Int, _ headers: [String: String], _ data: Data) {
		var sent = headers
		sent["Cache-Control"] = "no-cache"
		sent["Cross-Origin-Embedder-Policy"] = "require-corp"
		sent["Cross-Origin-Opener-Policy"] = "same-origin"
		sent["Content-Length"] = String(data.count)
		if let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: sent) {
			task.didReceive(response)
		}
		task.didReceive(data)
		task.didFinish()
	}

	private func served(_ path: String) -> URL? {
		let files = FileManager.default
		var file = root.appendingPathComponent(String(path.drop(while: { $0 == "/" }))).standardizedFileURL
		var directory: ObjCBool = false
		if files.fileExists(atPath: file.path, isDirectory: &directory), directory.boolValue {
			file = file.appendingPathComponent("index.html")
		}
		guard file.path.hasPrefix(root.path + "/"), files.fileExists(atPath: file.path) else {
			return nil
		}
		return file
	}
}
