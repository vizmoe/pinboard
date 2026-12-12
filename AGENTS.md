# Pinboard

macOS menu bar app that turns clipboard content (RTF / plain text / images) into
borderless always-on-top pin windows, built with Swift + AppKit (SwiftUI only for
settings).

For the layered domain DAG, per-domain ownership boundaries, compatibility
surfaces, state authority map, and parallel-agent slicing rules, see
`docs/ARCHITECTURE.md`.

## Build & run

```bash
./scripts/build-app.sh            # release bundle at .build/Pinboard.app
./scripts/build-app.sh debug      # debug bundle
open .build/Pinboard.app
./scripts/local-ci.sh             # local CI gate: architecture guard + bash -n + swift test
git config core.hooksPath .githooks  # enable local pre-push CI hook
swift build                       # compile only (no bundle)
swift test                        # headless unit tests (AppKit + architecture guards)
python3 scripts/check-architecture.py  # verify domain DAG, boundaries, LOC & suppressions
```

`xcode-select` on this machine points at CommandLineTools, whose toolchain cannot
link the SwiftPM manifest. Export `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`
before running `swift build` directly; `scripts/build-app.sh` and
`scripts/local-ci.sh` do this automatically.

## URL scheme

```bash
open "pinboard://paste"   # pin current clipboard content
open "pinboard://show"    # show all pins
open "pinboard://hide"    # hide all pins (windows stay alive)
open "pinboard://toggle"  # any visible -> hide all, otherwise show all
```

A second app (`~/workspace/pinboard/build/DerivedData/Build/Products/Debug/Pin.app`)
also registers the `pinboard` scheme on this machine, so bare `open "pinboard://…"`
may launch that one instead. Target this build explicitly while testing:

```bash
open -a .build/Pinboard.app "pinboard://paste"
```

## Layout

`Sources/PinboardApp` is only `main.swift`; everything else is the `PinboardKit`
library so it can be unit tested (`@testable import PinboardKit`). Domains form a
strict acyclic DAG enforced by `scripts/check-architecture.py` and
`ArchitectureGuardTests` (see `docs/ARCHITECTURE.md` for allowed edges):

- `SafeImageDownload` — C/libcurl transport; checks the resolved socket address
  on every connection/redirect and caps response bytes while streaming.
- `Core` — pure leaf models and services with zero internal `PinboardKit` deps:
  `PinContent`, `PinSnapshot`, `Preferences`, `HistoryStore`, `TextContentMode`,
  `TextDefaults` (PingFang SC 14), `DeferredImages`, `MarkdownTheme`,
  `RemoteImageLoader`, `Shortcut`, `ColorHex`, `ImageEncoding`, `PinPayloadCodec`,
  `PinMenuPreview`.
- `Markdown` — `MarkdownRenderer` (cmark-gfm tree → display-only AppKit attributed
  string; tables use `NSTextTable`, images use `DeferredImages`). GFM support and
  deliberate presentation differences are in `docs/GFM.md`.
- `Clipboard` — `ClipboardReader` (RTFD > RTF > image > HTML > plain),
  `HTMLImages`, `HTMLImportCleaner`, `RichTextNormalizer`.
- `UI` — shared controls (`AttachedToolbar`, `ColorPickerView`,
  `ColorSwatchButton`, `FontControlsView`, `FirstMouseControls`,
  `PinFileExporter`, `MenuActionHelpers`, `ScreenGeometry`, `Toast`, and
  `UI/Panel/*` primitives).
- `Windows` — content-agnostic pin windowing (`PinPanel`, `PinRootView`,
  `PinChromeView`, `PinWindowController`, `PinWindowManager`,
  `PinContentDisplaying`, `PinGeometry`, `PinContextMenuBuilder`,
  `PinGestureRouter`, `PinGestureTapBackend`, `PinHistoryCoordinator`,
  `WindowInteraction`).
- `Settings` — SwiftUI preferences window (`SettingsView`, `ShortcutRecorderView`,
  `SettingsWindowController`, `SettingsActions`).
- `Text` — `TextPinView`, `TextPinPresentation`, `PinTextView`,
  `TextDocumentState`, `MarkdownLinkSerializer`, `DeferredImageResolver`,
  `TextLayoutMetrics`, `TextFormatter`, `TextFormatToolbar`.
- `Image` — `ImagePinView`, `CropWindowGeometry`, and `Image/Annotation/*`
  (model, geometry, arrow path, store with undo, renderer, pure-Swift SHA256
  mosaic & O(W*H) sliding-window secure blur `ImageEffects`, headless
  `ImageCompositor`, `CanvasTransform`, text editor controller, canvas &
  interactions, toolbar & state projection).
- `History` — `HistoryPanelViewController`, `HistoryRowView`,
  `HistoryDetailView`, `HistoryViewModel` (renders annotated images headlessly
  via `ImageCompositor`, never `ImagePinView`), `HistorySearchField`,
  `AmbientImageWellView`.
- `App` — top-level composition root with zero incoming deps (`AppDelegate`,
  `AppMenu`, `URLCommandRouter`, `HotKeyManager`, `MenuBarController`,
  `MenuBarFloatingPanel`, `MenuBarIcon`, `PinsPanelViewController`, `PinRowView`,
  `PinContentFactory.live`, `SettingsWiring`).

## Conventions that matter

- Pin panels disable AppKit cursor rects; `PinRootView.cursor(at:)` is the only
  place that decides pointer feedback, and it must stay in sync with
  `resizeEdge(at:)` so feedback matches the gesture.
- Idle pins drag on a single click and copy-and-close on double-click. Editing
  starts from the pencil/context menu; active editors retain native double-click
  behavior. `copyAndClose` commits edits and closes only after clipboard success.
  Placement captures the pointer once at `createPin`, with screen-edge clamping.
- Annotations are stored in **image pixel coordinates**; the canvas only applies
  a `CanvasTransform` scale transform, so the same `AnnotationRenderer` code paints
  the screen and headless `ImageCompositor` exports. Never bake annotations into
  `baseImage`.
- `AnnotationStore.undoManager` has `groupsByEvent = false`; mutations must go
  through `transaction { … }` so one gesture is one undo step and `onChange`
  fires only after `endUndoGrouping()` completes. Slider tracking opens an outer
  undo group only when an annotation is selected. Control-point drags preview
  locally and commit once; handles are hit-tested in view points. Decode
  annotation payloads at the history boundary before creating a pin; corrupt data
  reports an error rather than becoming an unannotated image.
- Text attribute changes go through `TextFormatter`, which brackets every edit
  with `shouldChangeText(in:replacementString:)` / `didChangeText()` (how AppKit
  records attribute-only undo) and transforms fonts run by run so untouched RTF
  runs keep their family, size and colour. Italic toggles fall back to synthetic
  obliqueness (`TextDefaults.italicObliqueness`) when the resolved font (such as
  PingFang SC) lacks an italic face.
- Text pins build an explicit **TextKit 1** stack (`NSTextStorage` +
  `NSLayoutManager` + `NSTextContainer`). TextKit 2 lays out through the display
  cycle, which is skipped while the run loop is in `NSEventTrackingRunLoopMode`,
  so text would not re-wrap during a live edge resize. `TextPinView.syncWrapWidth()`
  additionally forces `ensureLayout(for:)` + `sizeToFit()` on every geometry change.
- Colour controls use `ColorSwatchButton` + a custom `ColorPickerView` popover,
  never `NSColorWell` or the shared `NSColorPanel`: a well in a non-activating
  panel never activates, and an orphaned colour panel with a nil target forwards
  `changeColor:` up the responder chain — letting a background pick silently
  overwrite the foreground colour.
- Opacity is per-pin (`PinWindowController.opacity`, context-menu slider),
  not a global preference — new pins are always 100%. Text pins paint an
  opaque paper (`BackgroundPolicy.automatic`); opacity only changes the
  window's alpha.
- Annotation style is per-annotation (`Annotation.style`), editable via the
  toolbar when a shape is selected (`canvas.updateSelectedStyle` — never the
  global `Preferences` seed). `canvas.style` only seeds newly drawn shapes so
  tool switches never clobber a selected annotation. `AnnotationStyle.fontName`
  is optional so old payloads still decode.
- Text pins have three modes (`TextContentMode`), governed by `TextDocumentState`.
  A Markdown pin's canonical content is the **raw source** (kept as the `.text`
  attributed string), the idle display is `MarkdownRenderer.render(source)`, and
  editing shows the source with no format toolbar; a Plain Text pin shows the
  same characters in `TextDefaults` typography (PingFang SC 14) with formatting
  dropped; a rich pin is unchanged. All default typography lives in `TextDefaults`.
  `Preferences.textMode` is the default for new pins and for pins whose
  `hasExplicitTextMode` is false; the context menu's *Text Mode* submenu sets it
  explicitly. `TextDocumentState.switchMode` keeps a one-step `modeBackup` so
  switching back before the next edit restores the exact previous representation.
- Markdown themes (`MarkdownTheme`, picked in Settings → Text, persisted as
  `Preferences.markdownTheme`) are display-only: they colour the render, the
  raw-source editor (text, caret, selection, `linkTextAttributes` — AppKit paints
  `.link` runs with those, not the run colour) and the pin paper
  (`PinRootView.themedBackground`). `.standard` keeps the system colours on the
  standard text paper; `everforestDarkHard` paints its bg0 paper. A programmatic
  `setBackgroundVisible` sets `BackgroundPolicy.explicit`, which
  `applyThemeBackground` always honours.
- History: one directory per record under
  `~/Library/Application Support/Pinboard/History/<uuid>/` (`record.json` +
  payload files) so a corrupt record can only lose itself. Pins link to their
  record via `PinWindowController.historyRecordID`; edits call
  `contentDidChange()` and are debounced via `PinHistoryCoordinator`
  (`PinWindowManager.historyWriteDelay`) into `HistoryStore.upsert`. Image
  records store base pixels + `annotations.json`, never a flattened bitmap. Text
  records store the source RTF plus `textMode` (absent = legacy = rich text;
  `upsert` without a mode keeps the stored one); re-pinning restores the record's
  mode explicitly. Retention prunes by `updatedAt`, always sparing records whose
  pins are still open.
- Both floating strips (`TextFormatToolbar`, `AnnotationToolbar`) subclass
  `AttachedToolbar`: a child panel below the pin. Controls must be first-mouse
  (`FirstMouseButton`, `FirstMouseComboBox`, `FirstMouseStepper`,
  `FirstMouseSegmentedControl`) because pin panels are non-activating. A pin
  stays in edit mode while its own toolbar holds key focus (see `handleResignKey`).
- Deferred images (`DeferredImages.sourceAttribute` / `altAttribute`) from
  Markdown `![alt](url)` and pasted HTML `<img>` tags are resolved by
  `DeferredImageResolver` with a monotonic generation token so stale callbacks
  from prior modes/documents never mutate restored attachments, and mutations
  arriving during rich-text editing are deferred until editing ends.

## Verification notes

- A running Pinboard keeps its old binary: after changing app code, rebuild
  (`./scripts/build-app.sh`) and relaunch the instance (`pkill -x Pinboard`
  then `open .build/Pinboard.app`) so the visible app matches the source.
- The agent sandbox has no Screen Recording permission, so `screencapture` fails.
  Window geometry can still be inspected with `CGWindowListCopyWindowInfo`
  (owner PID + bounds + layer), which is how pin creation/hide/show was verified.
- Status items do not appear in `CGWindowListCopyWindowInfo`; check the
  `com.apple.appkit.status-items` scene in `log show --predicate 'process == "Pinboard"'`.
