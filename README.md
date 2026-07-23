<p align="center">
  <img width="192" src="Maccy/Assets.xcassets/AppIcon.appiconset/AppIcon%20(Big%20Sur)-256w.png?raw=true" alt="Clipped app icon">
</p>

<h1 align="center">Clipped</h1>

Clipped is a private, local-first clipboard manager for macOS. It keeps clipboard history easy to search and reuse while moving large payloads out of the app's live memory footprint.

Clipped is a personal fork of [Maccy](https://github.com/p0deje/Maccy), with a new identity and substantial changes to storage, image handling, analytics, and search.

## Highlights

- Fast keyboard-first clipboard history
- Disk-backed image and rich-content payloads with lightweight previews
- Bounded, purgeable in-memory caches
- Automatic cleanup of detached payload records
- A compact menu-bar insights dashboard with persistent lifetime statistics
- Local semantic search using Apple's on-device language embeddings
- Context-aware ranking using the source application and reuse behavior
- No cloud service, telemetry, or automatic updater

## Privacy

Clipboard contents, analytics, thumbnails, and semantic data stay inside Clipped's local macOS sandbox. Nothing is uploaded by the app.

## Requirements

- macOS Sonoma 14 or newer
- Xcode with the macOS SDK and Swift Package Manager

## Build

Clone the repository and open `Maccy.xcodeproj` in Xcode. The upstream project and scheme names remain `Maccy` internally, while the built product is `Clipped.app` with bundle identifier `org.ericwu.Clipped`.

You can also create a Release build from Terminal:

```sh
xcodebuild \
  -project Maccy.xcodeproj \
  -scheme Maccy \
  -configuration Release \
  -derivedDataPath build \
  ENABLE_CODE_COVERAGE=NO \
  CLANG_COVERAGE_MAPPING=NO \
  clean build
```

The app will be written to `build/Build/Products/Release/Clipped.app`.

## Usage

1. Open Clipped from the menu bar or with its configured keyboard shortcut.
2. Type to search clipboard history.
3. Press Return to copy an item, or Option-Return to paste it.
4. Open Insights from the menu panel to view activity and lifetime statistics.

Clipped may need Accessibility permission for automatic pasting into other applications.

## Attribution

Clipped is based on [Maccy](https://github.com/p0deje/Maccy), created by Alex Rodionov and its contributors. The original MIT copyright notice is retained in [`LICENSE`](LICENSE).

## License

[MIT](LICENSE)
