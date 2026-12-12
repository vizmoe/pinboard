# Pinboard Architecture

Pinboard is a single-library SwiftPM macOS menu bar application (`PinboardApp` contains only `main.swift`; `PinboardKit` holds all domains so unit tests run with `@testable import PinboardKit`; `SafeImageDownload` is a small C/libcurl target). Internally, `PinboardKit` is organized as a strictly acyclic, six-layer domain DAG enforced mechanically in `swift test` and CI.

## 1. Layered Domain DAG

```
Layer 0:  SafeImageDownload (C)   |   Core (0 internal PinboardKit dependencies)
                                          ^
Layer 1:  Markdown -> [Core]   |   Clipboard -> [Core]   |   UI -> [Core]
                                          ^
Layer 2:  Windows -> [Core, UI]           |   Settings -> [Core, UI]
                                          ^
Layer 3:  Text -> [Core, Markdown, UI, Windows]   |   Image -> [Core, UI, Windows]
                                          ^
Layer 4:  History -> [Core, Markdown, Image (headless), UI, Windows]
                                          ^
Layer 5:  App (composition root; 0 incoming dependencies)
```

Every arrow points strictly downward. Cycles, reverse edges, and incoming edges to `App/` are forbidden.

## 2. Domain Ownership ("Owns / Does NOT Own")

| Domain | Layer | Allowed Deps | Owns | Does NOT Own |
| --- | --- | --- | --- | --- |
| `SafeImageDownload` | 0 | (libcurl/C) | SSRF-safe socket validation, redirect inspection, streaming byte cap | Caching, AppKit, UI |
| `Core` | 0 | `SafeImageDownload` | Pure domain models (`PinContent`, `PinSnapshot`, `TextContentMode`, `MarkdownTheme`, `Shortcut`), `Preferences`, `HistoryStore`, `TextDefaults`, `DeferredImages`, `RemoteImageLoader`, `PinPayloadCodec`, `ColorHex`, `ImageEncoding`, `PinMenuPreview` | Windows, views, toolbars, controllers, clipboard parsing, Markdown rendering |
| `Markdown` | 1 | `Core` | `MarkdownRenderer` (cmark-gfm AST to display-only `NSAttributedString`) | Window layout, async image fetching, editing state |
| `Clipboard` | 1 | `Core` | `ClipboardReader`, `HTMLImages`, `HTMLImportCleaner`, `RichTextNormalizer` | Pin windows, deferred image fetching, history persistence |
| `UI` | 1 | `Core` | Reusable AppKit controls (`AttachedToolbar` + `ToolbarHostingWindow`, `ColorPickerView`, `ColorSwatchButton`, `FontControlsView`, `FirstMouseControls`, `PinFileExporter`, `MenuActionHelpers`, `ScreenGeometry`, `Toast`, `UI/Panel/*`) | Domain-specific view controllers, window managers, hotkeys |
| `Windows` | 2 | `Core`, `UI` | Content-agnostic pin windowing (`PinPanel`, `PinRootView`, `PinChromeView`, `PinWindowController`, `PinWindowManager`, `PinContentDisplaying`, `PinContentFactory`, `PinGeometry`, `PinContextMenuBuilder`, `PinGestureRouter`, `PinGestureTapBackend`, `PinHistoryCoordinator`, `WindowInteraction`) | Concrete pin views (`TextPinView`, `ImagePinView`), annotation decoding, clipboard reading, Markdown themes |
| `Settings` | 2 | `Core`, `UI` | `SettingsView`, `ShortcutRecorderView`, `SettingsWindowController`, `SettingsActions` | Global hotkey manager (`HotKeyManager`) or window manager (`PinWindowManager`) singletons |
| `Text` | 3 | `Core`, `Markdown`, `UI`, `Windows` | `TextPinView`, `TextPinPresentation`, `PinTextView`, `TextDocumentState`, `MarkdownLinkSerializer`, `DeferredImageResolver`, `TextLayoutMetrics`, `TextFormatter`, `TextFormatToolbar` | Image annotations, history UI, app lifecycle |
| `Image` | 3 | `Core`, `UI`, `Windows` | `ImagePinView`, `CropWindowGeometry`, and `Image/Annotation/*` (`Annotation`, `AnnotationGeometry`, `AnnotationArrowPath`, `AnnotationStore`, `AnnotationRenderer`, `ImageEffects`, `ImageCompositor`, `CanvasTransform`, `AnnotationTextEditorController`, `AnnotationCanvasView`, `AnnotationCanvasInteractions`, `AnnotationToolbar`, `AnnotationToolbarState`, `SmartRedactionClassifier`, `SmartRedactionDetector`, `AutoRedactPopoverView`, `AutoRedactPopoverController`) | Text editing, Markdown, history storage, app lifecycle |
| `History` | 4 | `Core`, `Markdown`, `Image` (headless), `UI`, `Windows` | `HistoryViewModel` (uses headless `ImageCompositor` + `AnnotationStore`), `HistoryPanelViewController`, `HistoryRowView`, `HistoryDetailView`, `HistorySearchField`, `AmbientImageWellView` | Instantiating `ImagePinView`, app delegates, menu bar controllers |
| `App` | 5 | All lower layers | Composition root (`AppDelegate`, `AppMenu`, `URLCommandRouter`, `HotKeyManager`, `MenuBarController`, `MenuBarFloatingPanel`, `MenuBarIcon`, `PinsPanelViewController`, `PinRowView`, `PinContentFactory.live`, `SettingsWiring`) | Reusable domain logic that lower layers need to call |

## 3. Compatibility Surface Grades

- **Public & Persisted (strict backwards compatibility):**
  - `PinboardKit` public Swift API: `AppDelegate` only.
  - URL scheme (`pinboard://paste|show|hide|toggle`) and file open handling.
  - All 15 persisted `UserDefaults` keys and defaults in `Core/Preferences.swift`.
  - `HistoryStore` directory layout (`~/Library/Application Support/Pinboard/History/<uuid>/`), `record.json`, `content.rtf`/`rtfd`, `image.png`, `annotations.json` (including legacy `"blur"`/`"mosaic"` tool values, optional `fontName`, optional `textMode`).
  - Release bundle and DMG packaging (`scripts/build-app.sh`, `.github/workflows/release.yml`, `Tests/ReleasePackagingTests.sh`).
- **Cross-Boundary Seams (explicit injection contracts):**
  - `Windows/PinContentDisplaying.swift` — content-agnostic pin view contract.
  - `Windows/PinWindowManager.swift` (`PinContentFactory`) — wired at composition root in `App/PinContentFactory.swift`.
  - `UI/AttachedToolbar.swift` (`ToolbarHostingWindow`) — implemented by `Windows/PinPanel.swift`.
  - `Settings/SettingsActions.swift` — wired at composition root in `App/SettingsWiring.swift`.
  - `Image/Annotation/ImageCompositor.swift` — headless compositing seam consumed by `ImagePinView` and `HistoryViewModel`.
  - `Text/DeferredImageResolver.swift` (`DeferredImageHost`) — isolates async image resolution from windowing.
- **Module-Private:** Everything else inside each domain folder may evolve freely as long as layer seams and guards remain green.

## 4. State Authority & Writers

| State | Single Source of Truth | Sole Writer(s) |
| --- | --- | --- |
| Active pin windows & z-order | `PinWindowManager.pins` | `PinWindowManager` |
| Pin lifecycle / visibility / background policy | `PinWindowController` | `PinWindowController` |
| Debounced history sync & adoption | `PinHistoryCoordinator` | `PinHistoryCoordinator` -> `HistoryStore` |
| Persistent history records | `HistoryStore` | `HistoryStore` (atomic temp-dir staging) |
| Text pin mode, canonical source & backup | `TextDocumentState` | `TextPinView` |
| Deferred remote image generation & deduplication | `DeferredImageResolver` | `DeferredImageResolver` |
| Non-destructive image annotations & crop | `AnnotationStore` | `AnnotationStore.transaction` (`onChange` fires after `endUndoGrouping`) |
| Preferences & global hotkey persistence | `Preferences` | `Preferences` (`setHotkey(_:)` writes atomically) |

## 5. Mechanical Guards & Negative Controls

`scripts/check-architecture.py` mechanically verifies all four rule classes across `Sources/PinboardKit/`:

1. **`[DAG]`**: Exact allowed dependency matrix, zero cycles, zero unknown domain folders, zero incoming edges to `App/`.
2. **`[BOUNDARY]`**: `Windows/` never references concrete content views/stores/clipboards; `History/` never references `ImagePinView`, `AnnotationCanvasView`, or `AnnotationToolbar`.
3. **`[COMPLEXITY]`**: Max 500 LOC per Swift file; zero `try!`, `as!`, or `@unchecked Sendable`.
4. **`[PUBLIC_API]`**: Only `AppDelegate` may be declared `public`.

`Tests/PinboardKitTests/ArchitectureGuardTests.swift` runs automatically in `./scripts/local-ci.sh` (`.githooks/pre-push`), `swift test`, and GitHub Actions release builds (`v*` tags on `arm64` + `x86_64`), validating the live repository **and** executing negative-control tests against synthetic fixture trees that plant violations for every rule class to guarantee the guard remains falsifiable.

## 6. Parallel Multi-Agent Slicing Guide

Because domains form a strict DAG with narrow injection seams, multiple agents can safely develop in parallel worktrees on disjoint domains:

- **Independent vertical leaves:** `Markdown/`, `Clipboard/`, `Settings/`, `Text/`, and `Image/` have zero mutual dependencies — changes in `Text/` and `Image/` (or `Clipboard/` and `Markdown/`) never conflict.
- **Contract-first cross-layer work:** If a task needs a new capability across a boundary (e.g., a new `PinContentDisplaying` hook, `SettingsActions` callback, or headless `ImageCompositor` entry point), land the seam in the lower layer first, then fan out implementations concurrently.
- **Pre-PR gate:** Run `./scripts/local-ci.sh` (or enable `.githooks/pre-push` via `git config core.hooksPath .githooks`) before pushing or opening a PR.
