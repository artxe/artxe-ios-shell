import assert from "node:assert/strict"
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { dirname, join, relative } from "node:path"
import { after, test } from "node:test"
import { fileURLToPath } from "node:url"
import { ALLOWED, sync } from "../sync.js"

const ROOT = fileURLToPath(new URL("../", import.meta.url))
const made = []
after(() => made.forEach(folder => rmSync(folder, { force: true, recursive: true })))

function folder() {
	const path = mkdtempSync(join(tmpdir(), "shell-sync-"))
	made.push(path)
	return path
}

function listed(root) {
	return readdirSync(root, { recursive: true, withFileTypes: true })
		.filter(entry => entry.isFile())
		.map(entry => relative(root, join(entry.parentPath, entry.name)).replaceAll("\\", "/"))
}

// A stand-in engine: the same module paths and names, writing the game folder and whatever `extra` names.
function engine(extra = []) {
	const root = folder()
	const modules = {
		"tools/assets/raster.js": "export const paint = () => ({})",
		"tools/mobile/ios_ads.js": "export const ios_ads = () => ({ values: {} })",
		"tools/mobile/ios_app.js": `
			import { cpSync, mkdirSync, writeFileSync } from "node:fs"
			import { dirname, join } from "node:path"
			export const checked_ios = () => ({})
			export function write_ios(out, game) {
				cpSync(game, join(out, "ShellTest", "game"), { recursive: true })
				for (const path of ${JSON.stringify(extra)}) {
					mkdirSync(dirname(join(out, path)), { recursive: true })
					writeFileSync(join(out, path), "x")
				}
			}`,
		"tools/mobile/mobile_native_ops.js": "export const native_project_lines = () => ({})\nexport const native_sources = () => ({})",
		"tools/mobile/permissions.js": "export const ios_permission_lines = () => ''\nexport const mobile_permissions = () => ({})",
		"package.json": "{ \"type\": \"module\" }"
	}
	for (const [ path, text ] of Object.entries(modules)) {
		mkdirSync(dirname(join(root, path)), { recursive: true })
		writeFileSync(join(root, path), text)
	}
	return root
}

test("the app's web content is the handwritten page", async () => {
	const app = join(folder(), "app")
	await sync(engine(), app)
	assert.deepEqual(listed(join(app, "ShellTest/game")).sort(), [ "index.html", "licenses.txt" ])
	assert.equal(
		readFileSync(join(app, "ShellTest/game/index.html"), "utf8"),
		readFileSync(join(ROOT, "page/index.html"), "utf8")
	)
})

test("a generator that writes a file outside the allowlist leaves app/ as it was", async () => {
	const app = join(folder(), "app")
	mkdirSync(app)
	writeFileSync(join(app, "kept.txt"), "before")
	await assert.rejects(sync(engine([ "ShellTest/game/engine.wasm" ]), app), /engine\.wasm/)
	assert.deepEqual(listed(app), [ "kept.txt" ])
})

test("the committed app/ holds only allowlisted files and the handwritten page", () => {
	const app = join(ROOT, "app")
	assert.ok(existsSync(app))
	assert.deepEqual(listed(app).filter(path => !ALLOWED.has(path)), [])
	assert.equal(
		readFileSync(join(app, "ShellTest/game/index.html"), "utf8"),
		readFileSync(join(ROOT, "page/index.html"), "utf8")
	)
})
