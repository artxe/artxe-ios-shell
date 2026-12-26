// node sync.js <engine folder>: regenerates app/ with the engine's own iOS generator.
import { cpSync, mkdtempSync, readdirSync, rmSync } from "node:fs"
import { tmpdir } from "node:os"
import { join, relative, resolve } from "node:path"
import { fileURLToPath, pathToFileURL } from "node:url"

const PAGE = fileURLToPath(new URL("page/", import.meta.url))
const APP = fileURLToPath(new URL("app/", import.meta.url))
const COLOR = [ 0x1e / 255, 0x3a / 255, 0x5f / 255, 1 ]
const ID = "com.example.shelltest"
const NAME = "Shell Test"

const SWIFT = [
	"Ads", "AppDelegate", "ArWorld", "BoardRanks", "Dispatch", "FaceTracking", "GameCenter",
	"Location", "NativeRegistry", "Saves", "SchemeHandler", "ShellViewController", "Store"
]
const ICONS = [ 20, 29, 40, 58, 60, 76, 80, 87, 120, 152, 167, 180, 1024 ]

// Every file app/ may hold.
export const ALLOWED = new Set([
	"ShellTest.xcodeproj/project.pbxproj",
	...SWIFT.map(name => `ShellTest/${name}.swift`),
	"ShellTest/Info.plist",
	"ShellTest/ShellTest.entitlements",
	"ShellTest/mobile.json",
	"ShellTest/game/index.html",
	"ShellTest/game/licenses.txt",
	"ShellTest/Assets.xcassets/Contents.json",
	"ShellTest/Assets.xcassets/AppIcon.appiconset/Contents.json",
	...ICONS.map(pixels => `ShellTest/Assets.xcassets/AppIcon.appiconset/icon-${pixels}.png`),
	"ShellTest/Assets.xcassets/Splash.colorset/Contents.json",
	"ShellTest/Assets.xcassets/SplashImage.imageset/Contents.json",
	"ShellTest/Assets.xcassets/SplashImage.imageset/splash.png"
])

export async function sync(engine, app = APP) {
	const load = path => import(pathToFileURL(join(resolve(engine), path)).href)
	const { paint } = await load("tools/assets/raster.js")
	const { ios_ads } = await load("tools/mobile/ios_ads.js")
	const { checked_ios, write_ios } = await load("tools/mobile/ios_app.js")
	const { native_project_lines, native_sources } = await load("tools/mobile/mobile_native_ops.js")
	const { ios_permission_lines, mobile_permissions } = await load("tools/mobile/permissions.js")

	// Ads are on so that Ads.swift compiles against the SDK. No app id is given, so the engine
	// writes Google's published sample app id; the shell's Debug build uses Google's test units.
	const ads = ios_ads({ tracking: false, units: {} })
	const native = native_sources(PAGE, "ios")
	const plan = {
		build: 1,
		color: "#1e3a5f",
		icon: paint(1024, 1024, () => COLOR),
		ios: checked_ios({ id: ID }, "ios", "1.0.0"),
		orientation: "portrait",
		splash: null
	}
	const config = {
		access_point: false,
		achievements: {},
		audio: "ambient",
		background: plan.color,
		id: ID,
		leaderboards: {},
		name: NAME,
		orientation: plan.orientation,
		products: {},
		store_id: null
	}
	const staging = mkdtempSync(join(tmpdir(), "shell-app-"))
	try {
		write_ios(staging, PAGE, ID, config, plan, {
			...ads,
			native,
			values: {
				...ads.values,
				...native_project_lines(native.files ?? []),
				PLIST_PERMISSIONS: ios_permission_lines(mobile_permissions(undefined, new Set([ "location" ])))
			}
		})
		const extra = readdirSync(staging, { recursive: true, withFileTypes: true })
			.filter(entry => !entry.isDirectory())
			.map(entry => relative(staging, join(entry.parentPath, entry.name)).replaceAll("\\", "/"))
			.filter(path => !ALLOWED.has(path))
		if (extra.length) {
			throw Error(`the generator wrote files the allowlist of sync.js lacks: ${extra.join(", ")}`)
		}
		rmSync(app, { force: true, recursive: true })
		cpSync(staging, app, { recursive: true })
	} finally {
		rmSync(staging, { force: true, recursive: true })
	}
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
	const [ engine ] = process.argv.slice(2)
	if (!engine) {
		console.error("usage: node sync.js <engine folder>")
		process.exit(1)
	}
	await sync(engine)
}
