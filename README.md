# artxe-ios-shell

The Swift shell that runs a game engine's web build as an iOS app, packaged with a one-page test app so that GitHub Actions can build it and launch it in the iOS Simulator. A PC without macOS can check the Swift code this way.

The workflow (`.github/workflows/ios.yml`) builds without code signing, launches the app, waits until the page reports that it loaded, and uploads a screenshot and the build log. It uses no secrets. The ads SDK is Google's, downloaded by Swift Package Manager, with Google's published sample app id and test ad units.

## `app/` is generated

Do not edit `app/` by hand. The engine is the only source of the Swift files and of the project template. To regenerate it from an engine checkout:

```sh
node sync.js <engine folder>
npm test
```

The web content is the handwritten `page/` folder. `sync.js` writes nothing into `app/` that is not on its allowlist, so a new file in the generator's output has to be added there first.

## Licence

No licence is granted.
