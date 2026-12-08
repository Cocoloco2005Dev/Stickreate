# UI rebuild: common brief for all lanes

Repo: Stickreate (app sources in nested `Stickreate/Stickreate`), branch `rework`, iOS 26 SwiftUI.

## Rules
- No Mac or compiler available. Do NOT push and do NOT run CI. The orchestrator integrates and runs CI. Commit only your own files locally.
- Write simple, conservative SwiftUI. Re-read your code for API, syntax and actor-isolation correctness. Project is Swift 5 mode, Xcode 26.3, iOS 26.2 SDK. Keep `@MainActor` correct on anything touching `PackStore` or `SettingsStore`.
- Verify any iOS 26 API (glassEffect, GlassEffectContainer, ToolbarSpacer, safeAreaBar, .glass button style) against Apple docs before use.
- Do not edit files outside your write scope. If you need a change elsewhere, report it.

## Goal
A fully professional, clean, comfortable app that follows Apple's HIG exactly. The old UI had badly positioned buttons, wrong shapes and sizes, forced-dark editors, stacked sheets and no accessibility identifiers.

Source of truth: `docs/overhaul/05-redesign-spec.md`. Read it fully first.

- Every control: target >= 44pt, system button styles and shapes, toolbars with proper placements.
- Glass only on the control layer, never on content.
- Dynamic Type safe (ViewThatFits, dynamicTypeSize caps), light and dark, Reduce Transparency and Reduce Motion.
- Add `accessibilityIdentifier` values exactly as in spec section 10 on every interactive element, plus labels and hints.
- UI strings in English. Put new Spanish translations in `Stickreate/Resources/L10n-<lane>.json` (key -> es), not in `Localizable.xcstrings`. The orchestrator merges them. List the keys in your report.
- No AI-generated imagery.

## Backends already built and green on CI (use them, do not rewrite)
- `Models/PackStore` (+ `PackStorage`: metadata-only, async saves, rollback), `StickerPack.isReadyForWhatsApp`
- `Services/WhatsAppExporter` (validates), `Services/PackArchive` (`.stickreatepack`, `isPackFile(at:)`, `importPacks(from:)`)
- `Services/Subject/*`: `SubjectSegmenter.analyze`, `SubjectMaskModel`, `render(size:)`
- `Services/StickerFactory`, `FrameExtractor`, `StickerEncoder`: streaming, size-model ladder, `previewImage(from:maxPixelSize:)` cached, `framesAsync(fromGIF:)`, `makeAnimatedSticker(fromGIF:frames:...)`

## Cross-lane contract
Keep existing type names and init signatures of views that other lanes present: `LibraryView`, `SettingsView`, `PackEditorView`, `StickerEditorView`, `VideoTrimView`, `GIFTrimView`, `StickerPreviewSheet`, `ExportSheet`, `EmojiPickerSheet`, `FolderPickerSheet`, `BackgroundChoiceView`, `CameraPicker`. Rebuild internals freely.

New entry points:
- `CreateView()` and `IncomingMedia.shared.enqueue(urls:)`: lane C implements.
- `SoundEditorView(source: SoundEditSource, onDone: (SoundClip?) -> Void)`: lane E implements.

## Final report
Files created, deleted and changed; identifiers added; localization keys; integration notes; honest list of unverified assumptions.
