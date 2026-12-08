# 05 Redesign Spec: full UI rebuild (iOS 26, Liquid Glass)

Status: proposal for implementation. Replaces the screen layouts in `docs/design.md` and
`docs/overhaul/02-design-spec.md`. It keeps their token names (`DS.Space`, `DS.Radius`,
`DS.Motion`, `DS.TextRole`, `DS.ColorRole`, `Haptic`) and the accent `#E0264F`.

Scope: layout, hierarchy, components, motion, haptics, type, color, accessibility, states and
test hooks for every screen. No Swift is written here. UI copy is English. No generated
imagery: every visual is a system symbol, a user sticker, a user photo or video frame, or a
drawn shape (checkerboard, waveform, filmstrip).

Grounding note. context7 is not exposed in this session, so every rule below was checked
against Apple's own pages (the DocC JSON behind developer.apple.com and the WWDC25 session
transcripts, fetched 2026-12-08). Each rule carries a source key in square brackets. The key
table is in section 14. API names were confirmed to exist on developer.apple.com; behavior on
device is unverified until a build runs.

---

## 1. Why the current UI reads as ugly (diagnosis)

Read from `LibraryView`, `RootView`, `SettingsView`, `docs/design.md`.

1. Two flat tabs (Packs, Settings) and a Settings form of nine sections, half of them
   diagnostics and language. Creation, the app's whole point, has no home.
2. The library opens with a welcome card, then a summary line, then folder headers, then
   cards. Four things compete before the first pack.
3. Toolbar carries a filter menu and an add menu as two unlabeled circle icons side by side.
4. Pack actions live only in a long-press menu, including the main one (Add to WhatsApp).
5. Editor tools are described as a seven-tool grid with a Keep/Remove mode and a forced dark
   scheme; the screen is dense in controls and thin in meaning (no instance count, no live
   hint).
6. No `accessibilityIdentifier` exists anywhere in `Stickreate/` (grep confirms 0 matches), so
   UI tests cannot address controls reliably.
7. Sound stickers do not exist in the model (`StickerItem` has kind, emojis, stickerData,
   previewData, source only).

---

## 2. Design principles (non-negotiable)

P1. Two layers. Content (stickers, photos, video frames, cards, canvas) is opaque. Controls and
navigation (tab bar, toolbars, sheets, menus, one floating tool strip) are Liquid Glass.
[HIG-MAT] [W219] [ADOPT]

P2. Use system components first. Bars, sheets, menus, alerts, pickers and buttons pick up glass
and its accessibility adaptations for free. Add `glassEffect` only on the two custom floating
controls in section 3.4. [ADOPT] [W323]

P3. No custom backgrounds on toolbars, tab bar or sheets. Remove `presentationBackground`,
`toolbarBackground`, material scrims and darkening gradients behind bar items; they break the
scroll edge effect. [ADOPT] [W323]

P4. Never glass on glass. Anything sitting on a glass surface uses fills, opacity or vibrancy,
not another glass layer. One variant only: `.regular`. `.clear` is not used (no media-rich
control backdrops justify it). [W219] [HIG-MAT]

P5. One prominent action per screen state. It is the only `.buttonStyle(.glassProminent)` and
the only accent-filled control. Other buttons are `.glass` (floating) or default bar buttons.
[HIG-BTN] [W219]

P6. Tint means something. Accent marks the primary action and current selection. Icons in
toolbars stay monochrome. [W323] [W219]

P7. System type and system colors. Text styles only, semantic colors only, SF Symbols for
icons. No fixed point sizes. [HIG-TYPE] [HIG-COLOR] [HIG-DARK]

P8. Honest progress. Determinate when the work is measurable, indeterminate with a stage name
when it is not, never 100% before the artifact is saved. [HIG-PROG]

P9. Control is explicit. The background is never removed automatically. Intelligent Cut is
named as on-device Apple Vision, never as AI. (Product rule from `DEEPSEEK_HANDOFF.md`.)

P10. Everything has a state. Loading, empty, error, success and cancelled are designed for
every screen (section 9). [HIG-LOAD] [HIG-PROG]

---

## 3. Foundations

### 3.1 Color roles (all semantic; one custom color)

| Role | Value | Where | Source |
|---|---|---|---|
| `accent` | Asset `AccentColor` = `#E0264F` (universal; white label 4.61:1) | primary action, selection ring, progress tint, record button | [HIG-COLOR] [HIG-DARK] |
| `canvasBackground` | `Color(.systemGroupedBackground)` | root of Library, Create, Settings, Pack detail | [HIG-DARK] |
| `cardSurface` | `Color(.secondarySystemGroupedBackground)` | pack cards, queue rows, sticker tiles | [HIG-DARK] |
| `labelPrimary/Secondary/Tertiary` | `.primary/.secondary/.tertiary` | text | [HIG-COLOR] |
| `mediaStage` | pure black `#000` | letterbox around video/photo in editors only | [HIG-FULL] |
| `checkerLight/Dark` | `#FFFFFF`/`#E6E6E8` and `#2A2A2C`/`#1F1F21` by scheme | transparency checkerboard | [HIG-DARK] |
| `scrim` | black 55% | badges drawn over thumbnails (content, not glass) | existing `DS.ColorRole.mediaScrim` |
| `destructive` | `.red` via `role: .destructive` | delete, discard | [HIG-ALERT] [HIG-BTN] |
| `success` | accent (no green) | transient confirmations | existing |

Rules:
- Editors no longer force a dark scheme. Chrome follows the system appearance; only the
  canvas/stage is black or checkerboard. This respects the user's appearance choice and lets
  glass adapt. [HIG-DARK] [W219]
- Accent is never body text on dark surfaces (3.70:1) and never a content fill. [HIG-COLOR]
- Never rely on color alone: selected tool = ring + filled symbol + `.isSelected` trait; error =
  symbol + text. Check `accessibilityDifferentiateWithoutColor`. [HIG-ACC]
- Verify Increase Contrast and Reduce Transparency in both appearances on every screen
  (`colorSchemeContrast`, `accessibilityReduceTransparency`). [HIG-ACC] [HIG-DARK]

### 3.2 Typography (Dynamic Type, text styles only)

| Role | Style | Used for |
|---|---|---|
| `navTitle` | system large/inline title | nav titles (inline in editors) |
| `packName` | `.title2.weight(.semibold)`, `.fontDesign(.rounded)` | Pack detail header only |
| `cardTitle` | `.headline` | pack card name, queue row title, section titles |
| `body` | `.body` | form rows, descriptions |
| `supporting` | `.subheadline` | row subtitles, status text |
| `footnote` | `.footnote` | counts, helper text |
| `caption` | `.caption` | tile numbers, badge text (never below `.caption2`) |
| `mono` | any style + `.monospacedDigit()` | timecodes, sizes, counters |

Rules:
- Weights Regular to Bold only; no Light or Thin. [HIG-TYPE]
- Support 200% enlargement. Every row must survive `.accessibility5`: HStack rows switch to
  VStack via `ViewThatFits` or `dynamicTypeSize` checks; tool strip labels hide at
  `>= .accessibility1` and the strip becomes a vertical menu list. [HIG-ACC] [HIG-LAYOUT]
- Prioritize: at large sizes, nav titles and primary labels scale, tile numbers and badges cap
  with `.dynamicTypeSize(...DynamicTypeSize.xxxLarge)` so grids do not collapse. [HIG-TYPE]
- Titles under 15 characters: "Packs", "Create", "Settings", "Trim", "Adjust", "Sound",
  "Background", "Crop". Never the app name. [HIG-TOOL]
- Rounded design is limited to the pack name in Pack detail; everything else is default SF.

### 3.3 Spacing, shape, grid

- 4 pt base, existing `DS.Space` (xs 4, sm 8, md 12, lg 16, xl 20, xxl 24).
- Screen horizontal margin = system margin (`.scenePadding` / list defaults), never hand-set
  16 on scroll content under bars; use `contentMargins`. [HIG-LAYOUT]
- Radii (all `.continuous`): thumb 12, tile 16, card 20, large 24. Bottom-anchored controls use
  `ConcentricRectangle` with `containerConcentric` so they nest with sheet and device corners.
  [W323]
- Min tap target 44 x 44 pt (visible glyph can be smaller). [HIG-ACC] [HIG-BTN]
- Sticker grid: `GridItem(.adaptive(minimum: 96), spacing: 12)`; 3 columns on a 393 pt phone,
  4 on Pro Max landscape. Tile aspect 1:1, tile content `scaledToFit` on a checkerboard so
  transparent stickers read as stickers.
- Pack grid: `GridItem(.adaptive(minimum: 156), spacing: 16)`; 2 columns on phone.

### 3.4 Where glass lives (complete list)

| Surface | Glass? | How |
|---|---|---|
| Tab bar | yes, system | `TabView` + `.tabBarMinimizeBehavior(.onScrollDown)` |
| Nav bar, toolbars | yes, system | `.toolbar`; group with `ToolbarSpacer` |
| Sheets (partial) | yes, system | detents, no `presentationBackground` |
| Menus, alerts, popovers | yes, system | native |
| Create tab bottom action | yes, system button style | `.glassProminent` inside `safeAreaBar` |
| Editor tool strip | custom glass, 1 per screen | `GlassEffectContainer` + `glassEffect(.regular.interactive(), in: Capsule)` |
| Record button (Sound) | custom, 1 | `.glassProminent` circular, accent |
| Sticker tiles, pack cards, queue rows, thumbnails, canvas, filmstrip, waveform | **no** | opaque |

Everything not in this table is not glass. [HIG-MAT] [W219] [LGCUSTOM]

Reduce Transparency and Increase Contrast need no code on system components; custom glass
(tool strip) is tested to stay legible when frosted. Fallback when
`accessibilityReduceTransparency` is on: the tool strip uses `.ultraThickMaterial`-free solid
`secondarySystemBackground`; no extra effort for system bars. [W219] [ADOPT]

### 3.5 Motion

| Name | Value | Use |
|---|---|---|
| `quick` | `.snappy(0.22)` | selection ring, tool change |
| `standard` | `.snappy(0.32)` | banners, sheets content |
| `gentle` | `.smooth(0.35)` | zoom/pan settle, card to detail |

Rules: purposeful, interruptible, never the only carrier of information. [HIG-MOTION]
- One signature moment: pack card to Pack detail uses `matchedTransitionSource` +
  `navigationTransition(.zoom)` (the cover sticker expands). The toolbar "+" menu and sheet
  presentations use the system morph. [W323]
- Glass morph (`glassEffectID` with a namespace) only for the tool strip's contextual row
  (Keep/Remove, brush size) appearing above the strip. [LGCUSTOM] [W323]
- Reduce Motion: replace slides and zooms with cross-fades or nothing; `animation(nil)`; no
  looping decorative motion; animated stickers show a still frame with a Play button.
  `accessibilityReduceMotion` is read once in `DS.Motion.resolved(_:)`. [HIG-MOTION] [HIG-ACC]
- Staggered reveals: none. Lists do not animate on load. (Restraint is the style.)

### 3.6 Haptics (`.sensoryFeedback`, system meanings only)

| Moment | Feedback |
|---|---|
| Tool chosen, instance toggled, Keep/Remove switch, tab/filter change | `.selection` |
| Apply, export done, pack imported, sticker created | `.success` |
| Limit reached (30 stickers, 10 s trim, 3 emojis) | `.warning` |
| Failure, permission denied | `.error` |
| Drag lift/drop in reorder; trim handle crossing a snap | `.impact(weight: .light)` |
| Record start / stop | `.start` / `.stop` |

Haptics accompany visual state; none is the only signal. Same cause, same haptic, everywhere.
[HIG-HAPTIC]

### 3.7 Accessibility baseline

- Every icon-only control has a label and, when not obvious, a hint. [HIG-ACC]
- Decorative glyphs `accessibilityHidden(true)`.
- Custom gesture surfaces (crop rect, trim window, waveform trim, canvas) are single
  accessibility elements with label, value and `accessibilityAdjustableAction` plus named
  actions. [HIG-ACC]
- Reorder is never drag-only: every tile exposes "Move Earlier", "Move Later", "Set as Cover"
  actions. [HIG-DND]
- Stage changes and completion post `AccessibilityNotification.Announcement`.
- Order focus with `accessibilitySortPriority` only where the visual order is not the reading
  order (editor: canvas, then tool strip, then Cancel/Apply).
- Voice Control: visible text labels on every toolbar button except system symbols
  (`Cancel`, `Done`); `accessibilityInputLabels` where the label is long. [HIG-ACC]

### 3.8 Accessibility identifiers (test contract)

Format: `<screen>.<element>[.<index or id>]`, lowercase screen, camelCase element. Applied with
`.accessibilityIdentifier(_:)`. Identifiers are stable, never localized, never contain user
text. Lists use the model id where it exists (`library.packCard.<uuid>`), else a zero-based
index (`pack.tile.0`).

---

## 4. Information architecture

```
TabView (3 tabs, system floating tab bar, minimizes on scroll down)
|- Packs      NavigationStack
|    Library (root)
|     |- Pack detail                      push, zoom transition
|     |    |- Sticker preview             sheet [medium, large]
|     |    |- Edit sticker                fullScreenCover (re-opens saved source)
|     |    |- Emojis                      sheet [medium]
|     |    |- Add to WhatsApp             sheet [large]
|     |    '- Pack options (rename, folder) alert / sheet [medium]
|     '- Search                           .searchable on the stack
|- Create     NavigationStack
|    Queue (root, persisted drafts)
|     |- Item editor                      fullScreenCover, own NavigationStack
|     |    photo: Background -> Adjust
|     |    video: Trim -> Crop -> Background -> Sound (optional) -> Create
|     |    gif:   Trim (optional) -> Sound (optional) -> Create
|     |    any animated item: Sound (entered directly from the row)
|     |- Choose destination pack          sheet [medium, large]
|     '- Camera                           fullScreenCover
'- Settings   NavigationStack (grouped List)
```

Rules and reasons:
- Three tabs, no overflow, never disabled or hidden. Create is a real destination because the
  queue is persisted work (drafts survive relaunch and share-in), not a one-shot action.
  A tab bar navigates; it does not run actions. [HIG-TAB]
- Empty tabs explain themselves with `ContentUnavailableView`. [HIG-TAB]
- Tab bar stays visible in the Packs and Create roots; editors are `fullScreenCover`, which
  covers it legitimately because the modal is temporary and self-contained. [HIG-TAB]
  [HIG-FULL] [HIG-SHEETS]
- Multi-step media editing is a full-screen modal; short utilities (emoji, folder, destination
  pack, preview) are resizable sheets with a grabber. One sheet at a time. [HIG-SHEETS]
- Incoming media (`onOpenURL`, drop, future Share extension) lands in the Create queue and
  selects the Create tab. It does not pop a sheet over whatever the user is doing. This also
  replaces the current per-item `ImportMediaSheet` loop.
- `.stickreatepack` files import straight to Packs with a success banner.
- Search: `.searchable` on the Packs stack. On iPhone iOS 26 the field sits at the bottom of the
  screen and may minimize into a toolbar button; leave it automatic, do not hand-place.
  Use `searchToolbarBehavior(.minimize)` because search is secondary here. [W323] [HIG-SEARCH]
- Deep links and incoming files must always resolve to a tab plus a destination, never to a
  detached sheet.

---

## 5. Screens

Conventions used below: "Toolbar" lists placements. `L` = leading, `T` = trailing, `B` =
bottom bar. Identifiers are the test contract (section 10).

### 5.1 Library (Packs tab root)

Purpose: see all packs, know which are ready for WhatsApp, start something.

Layout (top to bottom, one scroll view):
1. Large title "Packs". `navigationSubtitle("4 packs · 52 stickers")` (counts, `mono`).
2. If any pack is exportable and none has ever been exported: no banner. (No marketing cards.)
3. Folder sections, only when at least one pack has a folder; otherwise a flat grid with no
   header. Section header = folder name (`cardTitle`, secondary) + trailing count.
4. Pack grid.

Pack card (`PackCard`, opaque `cardSurface`, radius 20):
- Top: square preview. Shows the cover sticker (first sticker) at 1:1 on checkerboard.
  Animated cover plays only when the card is visible, paused when Reduce Motion is on or when
  more than 6 animated cards are on screen (show the preview frame instead).
- Name: `cardTitle`, 1 line, truncating tail.
- Meta row: kind chip (`Static`, `Animated`, `Mixed`) as `footnote` text with SF Symbol, then
  "12 stickers".
- Status row (the information that makes the library useful):
  - Ready: `checkmark.circle.fill` + "Ready for WhatsApp" (secondary; symbol accent)
  - Short: `exclamationmark.circle` + "Add 2 more to share"
  - Mixed: `square.split.2x1` + "Exports as 2 packs"
- The whole card is one accessibility element: "Beach, animated pack, 12 stickers, ready for
  WhatsApp". Hint: "Opens the pack".
- Context menu (secondary access, not the only path): Add to WhatsApp, Rename, Move to
  Folder, Export Pack File, Delete (destructive, last). Disabled items are hidden, not dimmed.
  [HIG-CTX]
- Card tap: `NavigationLink(value:)` with zoom transition.

Toolbar:
- T group A (`ToolbarItem`): Menu "Sort and Filter" (`line.3.horizontal.decrease`), contents:
  Picker Folder (All / No Folder / names), Picker Sort (Recent, Name, Size). Filter badge dot
  when a filter is active (`badge`).
- T group B, separated by `ToolbarSpacer(.fixed)`: Menu "New" (`plus`), items: New Pack,
  Import Pack File…, Import Photos or Video… (jumps to Create). No third icon.
- Max 3 groups, no text-and-icon mix on adjacent buttons. [HIG-TOOL]

Empty (no packs): `ContentUnavailableView` ("No Sticker Packs", symbol `square.stack`,
description "A pack holds 3 to 30 stickers you can add to WhatsApp."), actions: prominent
"New Pack"; plain "Import Pack File…". First-launch tip lives here (section 5.10).

Filtered empty: search uses `ContentUnavailableView.search`; folder filter shows "No Packs in
This Folder" with prominent "Show All Packs".

Loading: skeleton cards (rounded rectangles with `.redacted(reason: .placeholder)`) only while
the store loads; importing a pack file shows a determinate-or-indeterminate row at the top of
the grid ("Importing Beach…"), not a full-screen scrim, so the user can keep browsing.
[HIG-LOAD]

Error: persistence problem or import failure uses one `alert` with a specific title ("Couldn't
Import Pack") and message that says why and what to do ("The file is from a newer version of
Stickreate."). Buttons: "OK" for informational. [HIG-ALERT]

Success: transient `StatusBanner` ("Imported Beach") at top, 2 s, `.success` haptic,
announcement.

Delete: confirmation only when the pack has stickers: alert "Delete Beach?" message "This
removes the pack and its 12 stickers. You can't undo this." Buttons "Delete" (destructive) and
"Cancel". Empty packs delete without a prompt. [HIG-ALERT]

Components: `NavigationStack`, `ScrollView` + `LazyVGrid`, `.searchable`, `.toolbar`,
`ToolbarSpacer`, `Menu`, `ContentUnavailableView`, `.contextMenu`, `matchedTransitionSource`.

### 5.2 Pack detail (editor)

Purpose: arrange stickers, fix emojis, edit one sticker, and add the pack to WhatsApp.

Layout:
1. Inline-collapsing header (scrolls away): editable name via `TextField` in a
   `.title2` rounded style, below it a status row identical to the pack card plus a
   `ProgressView(value: count, total: 30)` capacity bar labeled "12 of 30". Capacity bar tint
   is secondary until 30, then `.orange` with text "Pack is full".
2. A single-line rule note under the grid header: "The first sticker is the pack icon." with
   `info.circle`. Shown as a `TipKit` tip the first time the user reorders, and as a persistent
   caption on the first tile ("Cover" capsule). [HIG-ONB]
3. Sticker grid, numbered tiles (section 5.2.1).
4. Bottom: `safeAreaBar(edge: .bottom)` containing the single prominent button
   "Add to WhatsApp" (`.glassProminent`, extra-large control size, full width inside margins).
   When the pack is mixed the bar shows two equal-width buttons: "Add Static Pack (8)" and
   "Add Animated Pack (4)"; only one is prominent (the first with 3 or more; if both
   qualify, static). A footnote under: "WhatsApp can't mix types, so this exports as two
   packs." Never hide the control; when not exportable it is replaced by an inline reason
   row ("Add 2 more stickers to share") plus prominent "Add Stickers". [HIG-BTN] [HIG-TAB]

Toolbar:
- L: system back.
- T group A: `Menu` "Pack options" (`ellipsis`): Rename, Move to Folder…, Export Pack File…,
  Select Stickers (enter selection mode), Delete Pack. [HIG-TOOL]
- T group B (fixed spacer): "Add" (`plus`) `Menu`: Photos or Videos (opens `PhotosPicker`
  routed to Create queue with this pack preselected), Take Photo, From Files. Plain, not
  prominent.
- Selection mode swaps the bar: L "Done", T `Menu` "Actions" (Set Emojis, Duplicate, Delete).

5.2.1 Sticker tile (`StickerCell`):
- Opaque tile on checkerboard, radius 16. Number (top leading, scrim capsule, `caption.monospacedDigit`),
  animated badge (`play.fill` symbol, top trailing, scrim), Sound badge (`speaker.wave.2.fill`)
  when a sound exists, emoji row (bottom, up to 3, on `systemBackground` capsule), "Cover"
  capsule (accent fill, white label) on the first tile only.
- Tap: preview sheet. Long-press: context menu (Edit, Emojis…, Set as Cover, Duplicate,
  Delete). Drag: reorder via `draggable` / `dropDestination` with an insertion indicator;
  reorder haptic on drop.
- Accessibility: one element, "Sticker 3 of 12, animated, emojis happy, party"; actions: Edit,
  Edit Emojis, Move Earlier, Move Later, Set as Cover, Duplicate, Delete. [HIG-DND]

Sticker preview sheet: `presentationDetents([.medium, .large])`, grabber on. Big preview
(1:1, checkerboard toggle), animated stickers loop; Sound stickers show a Play Sound button
(`speaker.wave.2`) that plays the audio with the animation. Detail rows: size in KB vs limit
("84 KB of 100 KB"), type, duration, emojis. Toolbar: Done (T); "Edit" as a text button (L of
content, not in a bar). No second prominent action.

Edit: opens the item editor `fullScreenCover` with the saved source; Apply replaces the same
sticker in place (position, cover, emojis kept). If the source is missing, an alert-style
`ContentUnavailableView` inside the cover says "Original Not Available" with prominent
"Choose Replacement" and plain "Cancel". [HIG-PHOTOED]

Empty pack: `ContentUnavailableView` "No Stickers Yet", description, prominent "Add Stickers"
(menu: Photos or Videos, Take Photo, From Files). The bottom bar is absent in this state (one
prominent action only).

Error states: over-limit sticker shows a red `exclamationmark.triangle` tile badge with the
reason in the preview ("Over 100 KB. Re-edit to shrink it."). Failed export surfaces in the
Export sheet, not here.

Components: `ScrollView` + `LazyVGrid`, `Menu`, `safeAreaBar`, `ProgressView(value:total:)`,
`draggable`/`dropDestination`, `sheet` + `presentationDetents`, `fullScreenCover`, TipKit.

### 5.3 Create (queue)

Purpose: turn picked media into stickers, one item at a time, without losing the rest.

Layout: `List` (inset grouped) so rows get swipe actions and Dynamic Type reflow for free.
Row (`QueueRow`, 72 pt min):
- Leading 64 x 64 thumbnail (opaque, radius 12, checkerboard behind, shows the edited result
  after processing). Type badge bottom-leading (`photo`, `video.fill`, `livephoto` n/a, `gift`
  for GIF) on scrim.
- Title: "Photo 1", "Video 2". Subtitle `supporting`: the state text.
- States (symbol + text, never color alone): `Original background` / `Intelligent Cut applied`
  / `Cropped` (edited), `Needs edit` (video before trim), `Creating, Optimizing WebP…`
  (progress), `Ready, 84 KB`, `Failed: Not enough memory` (error), `Sound: 3.2 s` (when
  attached).
- Trailing: `Menu` (`ellipsis`): Edit, Add Sound (animated only), Preview, Retry (failed only),
  Remove (destructive). The row itself taps to Edit.
- Swipe: trailing Remove (destructive), leading Retry (failed only).
- Progress row: when creating, the row shows a determinate `ProgressView` with the stage name
  in `supporting` ("Extracting frames 40%"); `Optimizing WebP…` is indeterminate. Never 100%
  before saved. Cancel button inline while running. [HIG-PROG]

Section header: "3 ready, 1 failed, 1 to edit" (`footnote`, `mono`).

Toolbar:
- L: none.
- T group A: `PhotosPicker` button "Add Media" (`plus`), `selectionBehavior(.continuousAndOrdered)`,
  `matching: .any(of: [.images, .videos])` for the target pack kind, `maxSelectionCount` =
  slots left, limited-library access is enough, no full Photos permission requested.
  [PHOTOSPICKER] [HIG-PRIV]
- T group B: Menu `ellipsis`: Take Photo, From Files, Clear Completed, Remove All
  (destructive, confirmation alert since it discards work). [HIG-ALERT]

Bottom: `safeAreaBar(edge: .bottom)`: one prominent glass button "Add 3 to Pack…" (count of
ready items). Disabled-looking states are avoided: if nothing is ready, the bar shows
"Edit the first item to continue" as text (not a button) and prominent is absent. Tap opens
the destination sheet (5.3.1). A multi-kind selection is trimmed to the first item's kind
with a one-time `StatusBanner` ("Only one kind per pack. Kept 4 photos."); in-app mixed packs
remain possible by choosing a mixed pack as destination (kinds are split at export).

Empty queue: `ContentUnavailableView` "Nothing to Make Yet", description "Pick photos, videos or
GIFs. Everything stays on this iPhone.", actions: prominent "Choose Photos and Videos"
(`PhotosPicker`), plain "Take Photo", plain "From Files". Also `dropDestination` target for
media dropped from other apps (iPad/split use) with the system drop highlight. [HIG-DND]

Loading (importing from Photos): placeholder rows with `redacted` thumbnails while
`PhotosPickerItem.loadTransferable` runs; each row resolves independently.

Error: row-level only. A failed item never removes siblings; Retry re-runs only that item.

Success: when "Add N to Pack" completes, a banner "Added 3 to Beach" with a View Pack
button; queue clears only the added items. `.success` haptic. [HIG-HAPTIC]

5.3.1 Destination pack sheet: `[.medium, .large]`, grabber. List of packs (cover thumbnail,
name, "12 of 30", kind chip); rows that cannot accept (full, wrong kind) are shown with a
reason line, not hidden, and are not selectable. Top row "New Pack…". Toolbar: Cancel (L),
"Add" (T, prominent via `.confirmationAction`, enabled only with a selection; the one
prominent). Selecting a row uses `.selection` haptic and a checkmark plus `.isSelected` trait.

Components: `List`, `PhotosPicker`, `safeAreaBar`, `ProgressView`, `swipeActions`,
`ContentUnavailableView`, `sheet`, `dropDestination`.

### 5.4 Photo background choice

Purpose: make the "keep the background or cut it" decision explicit, per photo, before the
editor. Shown only when Settings > "Ask About Background" is on (default on); when off, go
straight to Adjust with Original.

Presentation: first page of the item editor's `NavigationStack` (inside the full-screen
cover), inline title "Background". Toolbar: Cancel (L, `.cancellationAction`), no trailing
button in the bar.

Layout (portrait): the photo's preview is not repeated; the page is two large selectable cards
stacked, each radius 24, opaque, with a 2 pt selection ring in accent and a filled
`checkmark.circle.fill` when selected:
1. "Original": the photo with its background, titled "Keep the Whole Photo". Selected by default.
2. "Intelligent Cut": the same photo's cut-out on checkerboard (rendered lazily; until ready,
   a redacted placeholder with an indeterminate spinner and "Finding subjects…"). Subtitle
   "Separates the subject from the background using Apple Vision, on this iPhone."
   After analysis it shows the subject count: "2 subjects found". If none found: card shows
   `person.crop.circle.badge.questionmark` and "No subject found. Try Adjust to mark one."
   and stays selectable (falls back to Original pixels, with Adjust open for manual marking).
Landscape or large type: cards sit side by side or the page scrolls; never clip.

Bottom: `safeAreaBar` with prominent "Continue". Selection never auto-advances.

Behavior: choosing Intelligent Cut starts analysis immediately (determinate if available,
else indeterminate with stage name), cancellable by switching back to Original. Switching
cards uses `.selection` haptic, `quick` animation. VoiceOver: the two cards are a single
selection group (`accessibilityElement(children: .contain)`, each with `.isButton`, selected
trait, label "Original, selected", hint "Keeps the photo background").

Error: analysis failure shows inline in the card: `exclamationmark.triangle` "Couldn't find a
subject" plus plain button "Try Again"; Continue still works with Original.

### 5.5 Subject select and Adjust editor (photo)

Purpose: choose subjects, mark what stays and what goes, refine, crop, then Apply.

Presentation: `fullScreenCover`, own `NavigationStack`, inline title "Adjust", chrome follows
system appearance, stage is black/checkerboard.

Zones (portrait):
1. Top bar (system toolbar). L: Cancel (`.cancellationAction`, text). Center: title. T
   group A (icon buttons, labeled): Undo (`arrow.uturn.backward`), Redo (`arrow.uturn.forward`).
   T group B after `ToolbarSpacer(.fixed)`: Apply (`.confirmationAction`, the single
   prominent, text "Apply"). [HIG-TOOL] [HIG-SHEETS]
2. Canvas (fills): checkerboard fixed in view space (not in image space), image fit inside with
   `MagnifyGesture` pinch (1x to 6x) and drag pan, double-tap toggles fit/2x. Zoom indicator
   chip top-center appears while zooming ("250%", `mono`, scrim), then fades.
   Live mask preview: removed pixels show the checkerboard; kept pixels show the photo; an
   optional "Show Mask" toggle in the context row overlays a 40% accent tint on removed
   areas. The cut edge is never given a stroke or outline in the output (no white border).
3. Hint line under the canvas (one `supporting` line that changes with the tool; this is the
   "dense with useful information" part): e.g. Intelligent Cut: "Tap a subject to keep or
   remove it. 2 of 3 kept."
4. Context row (appears with glass morph via `glassEffectID` above the tool strip, only for
   tools that have options): Keep/Remove two-segment `Picker(.segmented)` (Rectangle, Lasso);
   brush size `Slider` with `step` ticks (Brush, Erase); aspect options (Crop). Equal-weight
   segments, noun labels "Keep" and "Remove". [HIG-SEG] [HIG-SLIDER] [W323]
5. Tool strip (the single custom glass control): `GlassEffectContainer` with one capsule
   containing a horizontal `ScrollView` of 7 tool buttons, icon above `caption` label, 56 pt
   tall, each 44 pt min wide:
   `Intelligent Cut` (`person.crop.rectangle`), `Rectangle` (`rectangle.dashed`), `Lasso`
   (`lasso`), `Brush` (`paintbrush`), `Erase` (`eraser`), `Crop` (`crop`), `Full`
   (`photo`). The selected tool: filled symbol variant + accent `foregroundStyle` + ring-less
   capsule highlight using fill (not a second glass layer) + `.isSelected` trait. Because
   the strip scrolls, it fades at the edges and starts scrolled so the selected tool is
   visible. At `>= .accessibility1`, the strip becomes a `Menu` button "Tools" listing all
   seven with checkmarks.

Tool semantics (per `DEEPSEEK_HANDOFF.md`, kept):
- Intelligent Cut: runs `VNGenerateForegroundInstanceMaskRequest` off the main actor (or the
  VisionKit `ImageAnalysisInteraction` subject APIs). Instances are tappable: tap toggles an
  instance between kept and removed. Selected instances get a 3 pt accent outline only on
  the editor overlay (never baked into the output); removed ones dim. Counter in the hint
  line. Touch-and-hold on a subject shows the system lift highlight (Photos behavior) as a
  secondary affordance, but the single mechanism for committing is tap-toggle, so the old
  "drag into Use This Subject box" screen is removed. [WWDC23-10176] [VK-INTERACTION]
- Rectangle and Lasso: drag to define a region; the Keep/Remove picker decides whether the
  region is preserved (everything else removed) or removed. Handles for Rectangle are 44 pt
  hit targets with 12 pt visible knobs. Lasso closes automatically on release.
- Brush: paints pixels back (restore). Erase: removes pixels. Both share the size slider.
- Crop: draggable rectangle with corner/edge handles and rule-of-thirds grid on touch; ratio
  chips in the context row (Free, 1:1, 4:3, 3:4, 16:9). Crop applies in place and keeps the
  editor open (it changes the working frame, not the session). Output always 512 x 512 on
  export with the crop letterboxed in transparent if the ratio is not 1:1 (or expand-to-fill
  per Settings).
- Full: resets the mask to keep the whole image (confirms only if edits exist: "Reset all
  mask edits?", Reset (destructive) / Cancel).

Coordinates: gestures are mapped to image pixels through one function that accounts for
letterbox, zoom, pan and EXIF orientation. Mapping has unit tests (see section 10). [Handoff
bug 3]

Gestures: two-finger pinch and pan always available; one-finger drag acts on the active tool;
when Brush is active a second finger starts pan. No conflicts with the system back swipe
(the editor has no leading swipe: back swipe disabled with
`interactiveDismissDisabled` while there are unsaved edits). [HIG-PHOTOED]

Cancel: with edits, `confirmationDialog` ("Discard changes?", actions "Discard Changes"
destructive and "Keep Editing"). No edits: dismisses at once. [HIG-PHOTOED] [HIG-ALERT]

Apply: persists the final image, mask, crop and source, then dismisses; `.success` haptic.

States:
- Loading: first frame shows the photo immediately (instant); Vision analysis shows an
  indeterminate `ProgressView` chip "Finding subjects…" over the canvas corner; tools stay
  usable (Rectangle, Lasso, Brush, Erase, Crop work before analysis ends).
- Empty: no subject detected shows the hint line "No subjects found. Use Rectangle or Lasso to mark
  what to keep." (symbol `viewfinder`).
- Error: an analysis failure shows a non-blocking `StatusBanner` with Try Again; manual tools unaffected.
- Success: Apply completes with banner on the Create queue ("Photo 1 updated").

Accessibility: canvas is one element "Image canvas, zoom 150%", adjustable action to zoom
in/out; crop rectangle is an element with value "Crop 80% x 60%" and adjustable resize;
each instance is an accessibility element in the rotor "Subjects" with "Kept"/"Removed" value
and an activate action that toggles; every tool reports selected state. [HIG-ACC]

### 5.6 Video: Trim (with filmstrip), Crop, Background

Presentation: `fullScreenCover`, `NavigationStack`, inline step title with subtitle
"Step 1 of 4" (`navigationSubtitle`). Chrome follows system appearance; stage black.

5.6.1 Trim (matches the user's reference captures)
- Toolbar: L back/Cancel, center title "Trim", T: "Next" (`.confirmationAction`, prominent,
  text label). [HIG-SHEETS] [HIG-TOOL]
- Stage: video letterboxed on `mediaStage`, `AVPlayer` (AVKit `VideoPlayer` or a minimal
  `AVPlayerLayer` host with custom controls to avoid system controls fighting the filmstrip).
  Tap toggles play/pause (centered `play.fill` appears briefly in a `.glass` circle; it is the
  only control on the stage). Loops inside the selection; playhead seeks use awaited seek.
- Info row under the stage: duration chip "3.2 s of 10 s max" (`mono`); turns warning color
  + symbol when the selection is at the limit (haptic `.warning` once on reaching it).
- Filmstrip: a continuous strip of real thumbnails (`AVAssetImageGenerator`, async, concurrency
  capped at 4, generated once and cached, never regenerated while dragging). Selected range:
  white rounded window with two thick vertical handles (visible 14 pt, hit area 44 pt wide);
  outside the range thumbnails are dimmed 55%. A thin vertical playhead follows playback.
  Placeholder cells (redacted) while thumbnails load; Trim is usable at once. [AVGEN] [HIG-LOAD]
- Secondary compact controls row: FPS `Picker(.menu)` ("12, 15, 20, 24 fps"), nothing else.
  No timecode wall.
- Snap: handles snap to 0.1 s with `.impact(.light)`; max 10 s clamp with `.warning`.
- Accessibility: filmstrip is one adjustable element; adjustable action moves the whole window
  by 0.5 s; named actions "Extend Start", "Shorten Start", "Extend End", "Shorten End";
  announces the new duration. [HIG-ACC]

5.6.2 Crop (step 2): same stage, spatial crop rectangle with the same handle spec as 5.5 and
ratio chips. "Next" advances. A "Skip" is not needed: Next with the full frame is the skip.

5.6.3 Background (step 3): same page as 5.4 (two cards), except Intelligent Cut preview is
one representative frame and a footnote reads "Applies one mask to every frame. Slower for
longer clips." Default Original; Vision runs only if Intelligent Cut is selected.

Next from step 3 goes to Sound (5.7, optional) then Create. Final button on the last step is
"Create" (prominent). Create hands off to the queue row, which owns progress; the editor
dismisses right away so work continues in the background and the user can queue another item.
If the user stays, a staged card replaces the stage: "Loading video", "Extracting frames",
"Intelligent Cut" (only if chosen), "Optimizing WebP…" (indeterminate), "Saving". Stage
transitions announce via VoiceOver. Cancel is always available. [HIG-PROG]

Errors: an unreadable asset shows `ContentUnavailableView` "Can't Open This Video" with plain
"Choose Another". A memory or encode failure sets the row to Failed with Retry (smaller fps preselected).

### 5.7 Sound editor (sound stickers)

Purpose: attach audio to an animated sticker and export an animated WebP plus an Opus audio
file as a pair.

Feasibility gate (read first): WhatsApp's public third-party sticker spec (FAQ
1056840314992666 and the `WhatsApp/stickers` repo) documents WebP stickers and tray icons
only; it defines no audio. The "WebP + Opus pair" is the product requirement from the user.
Until a device test proves WhatsApp consumes it, the UI must label the feature as
"Sound (beta)" in Settings and the export sheet must say the audio is saved as a companion
file, not that WhatsApp will play it. Do not claim WhatsApp playback. Opus encode is possible
with `AVAudioConverter` and `kAudioFormatOpus` into a CAF container on-device; Ogg muxing is
not provided by Apple frameworks and is an open implementation decision (section 12).
[ACODEC] [AVCONV]

Entry points:
- Video flow step 4 ("Sound"), prefilled with the video's own audio.
- Queue row menu "Add Sound" for any animated item (GIF, animated, video), or Pack detail >
  tile > Edit > Sound.
- Always presented as a page in the item editor stack, title "Sound", T: "Done"
  (`.confirmationAction`, prominent) and L: Cancel.

Layout (portrait, top to bottom):
1. Animation preview (opaque, checkerboard, 1:1, max ~40% of height) looping in sync with the
   audio. A small "Muted preview" toggle (`speaker.slash`) for quiet environments.
2. Source selector: equal-width `Picker(.segmented)` with 4 noun segments: "Record",
   "File", "Video", "None". "Video" appears only when the item has a video source. Four
   segments is within the iPhone limit. [HIG-SEG]
3. Waveform card (opaque `cardSurface`, radius 20), height 120 pt: drawn waveform from
   `AVAudioFile` samples (downsampled once, cached). A trim window (same visual language as
   the filmstrip: two handles with 44 pt hit areas, dimmed outside) sits over it. A playhead
   follows playback. Time labels under it: start, length, max ("2.4 s of 10 s", `mono`). The
   audio length is clamped to the animation length (and 10 s).
4. Transport row (plain buttons): Play/Pause (`play.fill`/`pause.fill`, 44 pt, `.glass`), "Restart"
   (`backward.end`), Volume `Slider` 0 to 100% (default 100%).
5. Source-specific area:
   - Record: a large round record button (88 pt, `.glass`, red `record.circle.fill`; when
     recording it becomes `stop.circle.fill` and a `mono` timer counts up; a ring shows
      progress toward the max length). Done is the single prominent control on the page
      (rule P5), so the record button stays `.glass` with a red symbol. Re-record replaces
      the take after a confirm if one exists. Live level meter (opaque bars) while recording;
     auto-stops at the max length with `.warning` haptic.
   - File: a plain `Button` "Choose Audio File…" that opens `fileImporter` with
     `[.audio]`, security-scoped access handled, shows file name, duration, and a Replace button.
   - Video: shows "Using audio from the video" with the video's audible range pre-aligned
     to the trim; toggle "Match Video Trim" (default on).
   - None: removes the sound ("Sticker will be silent").
6. Export summary (footnote card): "Animated WebP 312 KB of 500 KB" and "Audio Opus 18 KB"
   (sizes live, `mono`). If the budget is exceeded: warning row with fix suggestions.

Permission: the microphone prompt appears only when the user taps Record (just in time),
with `NSMicrophoneUsageDescription` = "Record a sound to play with your sticker. Audio stays
on this iPhone." Request via `AVAudioApplication.requestRecordPermission`. Denied state: the
Record area becomes `ContentUnavailableView` "Microphone Access Is Off" with plain
"Open Settings" and a note that File and Video sources still work. [HIG-PRIV] [AVAPP]

Audio session: `AVAudioSession` category `.playAndRecord` while recording, `.playback`
otherwise; interruptions (calls) stop recording, keep the take so far, and show a banner.

Haptics: record start `.start`, stop `.stop`, limit `.warning`, Done `.success`.

States:
- Loading: waveform shows a redacted bar pattern while samples decode; transport usable.
- Empty (source None or no take): waveform card shows `waveform.slash`, "No sound yet".
- Error: an unreadable file shows an inline `Label` "Can't read this audio file" and
  "Choose Another". A recording failure shows an alert "Couldn't Record" with the system reason.
- Success: attached sound shows a `speaker.wave.2.fill` badge on the queue row and the tile.

Accessibility: record button label "Record" / "Stop recording", value elapsed time, announces
start and stop. Waveform trim window is one adjustable element ("Sound trim, 0.0 to 2.4 s")
with named actions to nudge each edge by 0.1 s. Playback state posts announcements.
The segmented picker is the only source control (no hidden gestures).

Export pairing: two files with one base name in the pack store (`<id>.webp`, `<id>.opus`),
bundled together in `.stickreatepack`; the manifest records the pair. UI never shows file
names, only "Sound".

### 5.8 Export: Add to WhatsApp

Presentation: sheet `[.large]`, title "Add to WhatsApp" (inline), T: "Done"
(plain, `.confirmationAction` is not used here because the prominent action is the add
button inside; to keep one prominent, "Done" is a standard text button). [HIG-SHEETS]

Layout:
1. Summary header: pack name, kind chip, count, total size ("1.2 MB"), and validation
   checklist rows (`Label` with symbol + text, never color alone):
   `checkmark.circle.fill` "3 to 30 stickers", "All 512 x 512", "Within size limits",
   "Pack icon ready" or, if failing, `xmark.circle.fill` with a reason and fix button
   ("Re-edit Sticker 4").
2. Mixed packs: two segments of content, "Static Pack (8)" and "Animated Pack (4)", each with
   its own thumbnail row and its own button; fewer than 3 shows "Add 2 more to share this
   part" instead of a button.
3. Sticker grid (all stickers, tap opens preview), opaque tiles. Sound stickers show the
   speaker badge and the footnote "Sound is saved with the pack file. WhatsApp support for
   sticker sound isn't confirmed." (copy gated by the feasibility result).
4. Bottom `safeAreaBar`: the single prominent button "Add to WhatsApp". For mixed packs the
   bar has two buttons as in 5.2; the first is prominent, the second `.glass`.

Flow: tap writes the pasteboard payload, waits 0.7 s, then makes one `open` call to
`whatsapp://stickerPack`; the button shows an inline `ProgressView` and label "Opening
WhatsApp…" during the wait (prevents double taps, explains the pause). `canOpenURL` is not
used to disable the button (LiveContainer rule). Result handling: success state shows
`SuccessLabel` "Sent to WhatsApp. Confirm there." and `.success` haptic; failure shows an
inline error row with the error code in plain words and "Try Again" and "Export Pack File
Instead" (`ShareLink`).

Empty (0 stickers) is not reachable (entry hidden), but if reached: `ContentUnavailableView`
"No Stickers to Add".

Components: `sheet`, `List` or `ScrollView`, `Label`, `ProgressView`, `ShareLink`, `safeAreaBar`.

### 5.9 Settings

`List` with `.insetGrouped`, large title "Settings". Only controls that change behavior.
Sections in order:

1. Editing
   - Toggle "Keep Original Photos and Videos" (footer: lets you re-edit later; uses storage).
   - Toggle "Ask About Background" (footer: asks Original or Intelligent Cut for each photo).
   - Toggle "Fill the Sticker With Cut-Outs" (footer: scales the subject up; off keeps size).
   - Picker "Default Video Frame Rate" (12, 15, 20, 24).
2. Sound (beta) (only if feature enabled): Picker "Maximum Sound Length" (3, 5, 10 s,
   capped by the animation).
3. Storage: `LabeledContent` "Used by Stickreate" value; row "Clear Temporary Files" (button) that
   shows freed size inline after ("Freed 48 MB").
4. Privacy: footer-only text, no fake rows ("Stickers are made on this iPhone. Intelligent
   Cut uses Apple Vision on the device. Stickreate sends no data anywhere."). Remove the
   "On-device: Yes / Network: None" rows (they are claims, not controls).
5. Language: `Picker` "Language" (System, English, Español) with footer "Applies after
   reopening. You can also set it in iOS Settings."
6. Help: row "Show the Welcome Tour" (replays onboarding sheet). [HIG-ONB]
7. Support: `NavigationLink` "Diagnostics" to a sub-page holding log count, Copy, Share,
   Clear Log (destructive). Moves 5 rows out of the main page.
8. About: Version, Build, Licenses link.

No decorative toggles. Each toggle must map to a read in `SettingsStore` used by the code
(AGENTS.md rule: verify the key is read). Haptic `.success` after Clear Temporary Files.

### 5.10 Onboarding

Principles: fast, optional, never blocks, shows after launch completes. [HIG-ONB]

- First launch only: a single sheet `[.medium]` with grabber, title "Make Stickers for
  WhatsApp". Three rows with SF Symbols (`photo.on.rectangle`, `scissors`,
  `paperplane`): "Pick photos or videos", "Keep the background or cut it out. You choose",
  "Add the pack to WhatsApp". Footer: "Everything happens on this iPhone." Buttons: prominent
  "Get Started" (dismisses, selects Create tab), plain "Not Now". Both set the flag.
  No page dots, no permission prompts, no account.
- Never again automatically. Replay from Settings > Help.
- Context tips (TipKit, one at a time, popover tips anchored to the element):
  1. Pack detail first reorder: "The first sticker is your pack icon."
  2. Adjust first open: "Tap a subject to keep or remove it."
  3. Trim first open: "Drag the white handles to choose up to 10 seconds."
  Each tip dismisses permanently when invalidated by the action or the close button.
  [TIPKIT] [HIG-ONB]
- No fake data, no illustration art. The Library and Create empty states carry the teaching.

### 5.11 Emoji, folder, rename (small utilities)

- Emoji picker: sheet `[.medium]`, grid of emoji (content), selected chips on top (max 3,
  `.warning` haptic on the fourth), toolbar Cancel L, Save T (prominent via
  `.confirmationAction`). Clear All as plain text button.
- Folder picker: sheet `[.medium]`, list with "No Folder", existing folders (checkmark), "New
  Folder…" (alert with `TextField`). Save is the one prominent.
- Rename: alert with `TextField`, buttons "Cancel" and "Save"; Save disabled when empty.
  [HIG-ALERT]

---

## 6. Component map (SwiftUI)

| Need | Use | Notes |
|---|---|---|
| App structure | `TabView` with `Tab`, `.tabBarMinimizeBehavior(.onScrollDown)` | no bottom accessory |
| Navigation | `NavigationStack` + `navigationDestination(for:)` + `navigationTransition(.zoom)` | |
| Bars | `.toolbar`, `ToolbarItem(placement:)`, `ToolbarSpacer`, `.confirmationAction`, `.cancellationAction`, `.navigationSubtitle` | no `toolbarBackground` |
| Bottom primary action | `.safeAreaBar(edge: .bottom)` + `.buttonStyle(.glassProminent)` + `.controlSize(.extraLarge)` | iOS 26 |
| Floating custom controls | `GlassEffectContainer`, `.glassEffect(.regular.interactive(), in:)`, `glassEffectID` | tool strip only |
| Buttons | `.glass`, `.glassProminent`, default bar buttons | one prominent per screen state |
| Empty states | `ContentUnavailableView` (+ `.search`) | wrapped by `EmptyState` |
| Media pick | `PhotosPicker` (`selectionBehavior`, `matching`) | no full-library permission |
| Files | `fileImporter` (`.audio`, `.image`, `.movie`, `.gif`, `.stickreatepack`) | scoped URLs |
| Sheets | `sheet` + `presentationDetents` + `presentationDragIndicator(.visible)` | no custom background |
| Full-screen editors | `fullScreenCover` | |
| Feedback | `sensoryFeedback`, `AccessibilityNotification.Announcement` | |
| Lists and grids | `List`, `LazyVGrid`, `swipeActions`, `contextMenu`, `draggable`/`dropDestination` | |
| Tips | TipKit `Tip`, `popoverTip` | |
| Progress | `ProgressView(value:total:)`, `ProgressView()` | stage text always |
| Concentric controls | `ConcentricRectangle` with `containerConcentric` | bottom bars in sheets |
| Media | AVKit `VideoPlayer` or `AVPlayerLayer`, `AVAssetImageGenerator`, `AVAudioRecorder`/`AVAudioEngine`, `AVAudioConverter` | |
| Search | `.searchable`, `searchToolbarBehavior(.minimize)` | |

Not used: `NavigationSplitView` (iPhone-first; revisit for iPad), custom tab bars, custom
nav bars, `UIKit` wrappers except camera and system share.

---

## 7. Dark Mode, Reduce Transparency, Reduce Motion, Dynamic Type matrix

| Setting | Required behavior |
|---|---|
| Dark Mode | semantic colors only; checkerboard swaps tones; accent unchanged; no forced editor scheme |
| Increase Contrast | system colors adapt; custom `canvas` selection ring thickens to 3 pt; accent stays 4.5:1 for labels |
| Reduce Transparency | system glass frosts automatically; tool strip fallback to solid `secondarySystemBackground`; verify all text over thumbnails uses `scrim` badges, not glass |
| Reduce Motion | zoom transition becomes a cross-fade; glass morph is dropped; stickers show still frame; progress still indeterminate spinner allowed |
| Dynamic Type up to AX5 | rows stack; tool strip becomes a menu; grid min width scales with `@ScaledMetric`; no text truncation in primary actions |
| VoiceOver | section 3.7 and per-screen accessibility notes |
| Differentiate Without Color | every state has a symbol plus text |
| Bold Text, Button Shapes | no fixed-weight text; bar text buttons are not the only affordance for destructive actions |

---

## 8. Motion and haptic inventory (complete)

| Moment | Motion | Haptic |
|---|---|---|
| Pack card to Pack detail | zoom transition | none |
| Tool change | `quick`, symbol fill swap | `.selection` |
| Context row appears | glass morph (`glassEffectID`) | none |
| Instance toggle | outline fade `quick` | `.selection` |
| Apply / Create / Export success | sheet dismiss, banner `standard` | `.success` |
| Reorder drop | tiles settle `standard` | `.impact(.light)` |
| Trim limit reached | handle stops, chip color change | `.warning` |
| Record start/stop | ring progress | `.start` / `.stop` |
| Error | none beyond inline | `.error` |

No other animation is permitted without adding it to this table.

---

## 9. Empty, loading, error, success catalog

| Screen | Empty | Loading | Error | Success |
|---|---|---|---|---|
| Library | "No Sticker Packs" + New Pack | skeleton cards; inline import row | alert with cause + fix | banner + `.success` |
| Pack detail | "No Stickers Yet" + Add Stickers | redacted tiles | tile badge + reason | tile number updates |
| Create | "Nothing to Make Yet" + Choose Media | redacted rows per item | row Failed + Retry | banner "Added 3 to Beach" |
| Background choice | "No subject found" in card | spinner in Intelligent Cut card | inline Try Again | subject count |
| Adjust | hint line "No subjects found" | "Finding subjects…" chip | banner + Try Again | Apply dismiss + banner |
| Trim | n/a | redacted filmstrip | "Can't Open This Video" | duration chip |
| Sound | "No sound yet" | redacted waveform | inline reason + alert for record fail | speaker badge |
| Export | "No Stickers to Add" | "Opening WhatsApp…" | inline reason + Try Again + file fallback | "Sent to WhatsApp" |
| Settings | n/a | n/a | inline footers | "Freed 48 MB" |

Copy rules: titles are specific nouns or outcomes, messages say what happened and the fix,
button titles are verbs ("Try Again", "Choose Another"); "OK" only for informational alerts;
no "Oops", no exclamation marks. [HIG-ALERT]

---

## 10. Acceptance checklist (UI tests)

Notation: identifier `x.y`; expected state after the step. A test passes only when all rows
for the screen pass. Run each screen at default, `.accessibility5`, Dark, Reduce Motion, and
Reduce Transparency; assertions marked (all) must hold in every configuration.

### 10.0 Global (all)
- G1. Exactly one element per screen state is `.glassProminent` (assert via identifier
  suffix `.primaryAction`; only one exists and is hittable).
- G2. Every `Button` has a non-empty accessibility label; icon-only buttons have labels.
- G3. Every interactive element frame is >= 44 x 44 pt.
- G4. No view in `Features/` calls `.presentationBackground`, `.toolbarBackground`,
  `.ultraThinMaterial` etc. on bars or sheets (static grep in CI).
- G5. No `Text`/`font` with `.system(size:)` in `Features/` (grep).
- G6. Tab bar has exactly 3 items: `tab.packs`, `tab.create`, `tab.settings`, always enabled.
- G7. No emoji used as UI icons (grep for emoji literals outside emoji picker).
- G8. Every `.sheet` has detents and a visible grabber unless it is a full-screen cover.

### 10.1 Library
Identifiers: `library.list`, `library.packCard.<id>`, `library.newMenu`, `library.newPack`,
`library.importFile`, `library.filterMenu`, `library.searchField`, `library.emptyState`,
`library.emptyState.primaryAction`, `library.banner`.
- L1. Empty install shows `library.emptyState` and `library.emptyState.primaryAction` ("New
  Pack"); no tab disabled; no onboarding card in the scroll content.
- L2. After creating a pack, Library shows one `library.packCard.*` with name, count and the
  status row; the nav subtitle reads "1 pack · 0 stickers".
- L3. Card's accessibility label contains name, kind, count and status.
- L4. Long-press on a card shows Add to WhatsApp, Rename, Move to Folder, Export Pack File,
  Delete in that order, Delete last and destructive; unavailable items absent.
- L5. Search with no results shows the system search empty state; folder filter with no
  results shows "Show All Packs".
- L6. Deleting a non-empty pack shows an alert with "Delete" and "Cancel"; an empty pack
  deletes without alert.
- L7. Importing an invalid `.stickreatepack` shows one alert with a specific message.
- L8. Toolbar has at most 3 groups; filter and new menus each labeled.

### 10.2 Pack detail
Identifiers: `pack.nameField`, `pack.capacityBar`, `pack.statusRow`, `pack.grid`,
`pack.tile.<index>`, `pack.coverBadge`, `pack.optionsMenu`, `pack.addMenu`,
`pack.addToWhatsApp`, `pack.addToWhatsApp.static`, `pack.addToWhatsApp.animated`,
`pack.exportReason`, `pack.emptyState`.
- P1. Empty pack shows `pack.emptyState` and no `pack.addToWhatsApp`.
- P2. With 2 stickers: `pack.exportReason` says "Add 1 more to share"; no WhatsApp button.
- P3. With 3 or more same-kind stickers: `pack.addToWhatsApp` visible, prominent, full width.
- P4. Mixed pack with >= 3 of each: both `.static` and `.animated` buttons; counts in labels;
  footnote about two packs exists.
- P5. First tile has `pack.coverBadge`; after Set as Cover on tile 3 it moves there and
  order is preserved otherwise.
- P6. Tile accessibility actions include Move Earlier, Move Later, Set as Cover, Edit.
- P7. Capacity bar reads "N of 30"; at 30 the add menu shows "Pack is full" and Add is
  absent.
- P8. Editing a sticker and applying keeps its index, emojis and cover status.

### 10.3 Create queue
Identifiers: `create.list`, `create.row.<index>`, `create.row.<index>.menu`,
`create.addMedia`, `create.moreMenu`, `create.addToPack`, `create.emptyState`,
`create.emptyState.primaryAction`, `create.summary`.
- C1. Empty queue shows `create.emptyState` with Choose Photos and Videos prominent; no
  `create.addToPack`.
- C2. Picking 3 photos yields 3 rows with thumbnails, "Original background" state, and
  `create.addToPack` titled "Add 3 to Pack…".
- C3. Removing one row (swipe or menu) leaves the other two intact and edited state kept.
- C4. A failed row shows state text with a reason and a Retry action; retry changes only
  that row.
- C5. Row subtitle never reads "100%" before state is Ready; progress rows show a stage name.
- C6. Adding more media keeps edited rows and their order.
- C7. Destination sheet lists packs with counts; a full pack is shown, not selectable, with
  a reason; the sheet has one prominent "Add".
- C8. Picker requests no full-library authorization (assert no Photos permission alert).

### 10.4 Background choice
Identifiers: `background.originalCard`, `background.cutCard`, `background.cutStatus`,
`background.continue`.
- B1. Opens with `background.originalCard` selected (value "selected").
- B2. Selecting `background.cutCard` starts analysis; `background.cutStatus` shows
  "Finding subjects…" then a subject count; switching back cancels.
- B3. Importing a photo never reaches Adjust with a cut already applied (assert Original
  default).
- B4. Cards expose one selection group with selected trait.
- B5. Setting "Ask About Background" off skips this screen and opens Adjust with Original.

### 10.5 Adjust editor
Identifiers: `adjust.canvas`, `adjust.cancel`, `adjust.apply`, `adjust.undo`, `adjust.redo`,
`adjust.toolStrip`, `adjust.tool.cut`, `.rectangle`, `.lasso`, `.brush`, `.erase`, `.crop`,
`adjust.full`, `adjust.modePicker`, `adjust.brushSize`, `adjust.hint`, `adjust.subject.<n>`,
`adjust.zoomChip`, `adjust.status`.
- A1. `adjust.apply` is the only prominent control; `adjust.cancel` is text; Undo/Redo are
  icon buttons with labels.
- A2. Tapping `adjust.tool.rectangle` shows `adjust.modePicker` with exactly "Keep" and
  "Remove"; the tool reports selected; hint text updates.
- A3. With Intelligent Cut, tapping `adjust.subject.0` toggles its value Kept/Removed and
  updates the hint count; Undo reverts.
- A4. Pinch zoom then draw a Rectangle: unit-tested coordinate mapper returns the same
  pixel rect as at 1x (tolerance 1 px) for portrait, landscape and EXIF-rotated images.
- A5. Crop applied in place keeps the editor open; the output image dimensions equal the
  crop (unit-tested).
- A6. Cancel with edits shows "Discard Changes" (destructive) and "Keep Editing"; without
  edits dismisses immediately.
- A7. Apply persists image, mask, crop and source; reopening from Pack detail shows them;
  Cancel afterwards leaves the previous version unchanged.
- A8. No white border exists on the output edge (pixel test: alpha edge not forced to white).
- A9. At `.accessibility5` the tool strip becomes a "Tools" menu listing all seven tools.
- A10. Manual tools work before Vision analysis completes.

### 10.6 Video Trim, Crop, Background
Identifiers: `trim.stage`, `trim.filmstrip`, `trim.window`, `trim.handle.start`,
`trim.handle.end`, `trim.duration`, `trim.fps`, `trim.next`, `crop.rect`, `crop.next`,
`video.step`.
- V1. `trim.next` is the only prominent control and reads "Next".
- V2. Filmstrip shows thumbnails (non-redacted) within 3 s for a 10 s 1080p clip; dragging
  does not trigger regeneration (generator call count test).
- V3. Duration chip reads selection length; reaching 10 s fires warning state and cannot
  extend further.
- V4. Filmstrip adjustable action moves the window by 0.5 s; named actions for each edge
  exist; the new duration is announced.
- V5. Outside-range thumbnails are dimmed (snapshot test) and the window is white rounded.
- V6. With Intelligent Cut off, no Vision request runs (counter = 0); on, progress is
  reported with stage names and UI stays responsive.
- V7. Creating shows stages in order and never shows 100% before saved data exists.

### 10.7 Sound editor
Identifiers: `sound.preview`, `sound.source` (segmented), `sound.source.record`, `.file`,
`.video`, `.none`, `sound.waveform`, `sound.trimWindow`, `sound.play`, `sound.restart`,
`sound.volume`, `sound.record`, `sound.chooseFile`, `sound.summary`, `sound.done`,
`sound.cancel`, `sound.permissionDenied`.
- S1. `sound.source.video` exists only for items with a video source.
- S2. Tapping `sound.record` first time triggers the microphone prompt (not at launch or at
  screen open); denial shows `sound.permissionDenied` with Open Settings and leaves File
  and Video usable.
- S3. Recording shows a running timer and level meter; auto-stops at the clamp and the
  take length <= animation length.
- S4. Choosing a file via `sound.chooseFile` shows file name, duration and waveform; an
  unreadable file shows the inline error.
- S5. `sound.trimWindow` is adjustable; adjusting updates `sound.summary` sizes; sound length
  never exceeds animation length or 10 s.
- S6. `sound.done` is the only prominent control; `sound.record` is not accent-filled.
- S7. Export produces a pair with the same base name: `.webp` <= 500 KB and an `.opus` file
  (unit test on the encoder: codec id, duration within 50 ms of trim).
- S8. Sticker with sound shows the speaker badge in Create row, tile and Export sheet.
- S9. Feasibility copy is present and does not claim WhatsApp plays the audio.

### 10.8 Export
Identifiers: `export.sheet`, `export.checklist`, `export.check.<n>`, `export.grid`,
`export.add`, `export.add.static`, `export.add.animated`, `export.progress`, `export.error`,
`export.retry`, `export.fileFallback`, `export.done`.
- E1. `export.add` is visible even if `canOpenURL` returns false (stub), and one tap issues
  exactly one open call after >= 0.7 s (test hook around the pasteboard + open sequence).
- E2. Checklist rows show symbol + text for every limit; a failing row has a fix action.
- E3. A mixed pack shows two sections with counts; a part under 3 shows the reason, not a
  button.
- E4. During the wait, `export.progress` shows "Opening WhatsApp…" and `export.add` is not
  tappable twice.
- E5. Failure shows `export.error` with "Try Again" and `export.fileFallback`.
- E6. Tapping a grid tile opens the large preview sheet (and the first sheet is not stacked
  under it).

### 10.9 Settings
Identifiers: `settings.list`, `settings.keepOriginals`, `settings.askBackground`,
`settings.fillCutouts`, `settings.defaultFPS`, `settings.storageUsed`,
`settings.clearTemp`, `settings.language`, `settings.tour`, `settings.diagnostics`,
`settings.version`, `settings.build`.
- T1. Each toggle persists across relaunch and changes behavior (paired unit test per key:
  reads in the code path).
- T2. Clear Temporary Files shows "Freed N MB" and `.success` haptic.
- T3. Version and build match the bundle.
- T4. Diagnostics is a sub-page; main page has <= 8 rows of visible sections.
- T5. Language change shows the reopen note.

### 10.10 Onboarding and tips
Identifiers: `onboarding.sheet`, `onboarding.start`, `onboarding.notNow`, `tip.reorder`,
`tip.adjust`, `tip.trim`.
- O1. Fresh install shows `onboarding.sheet` after launch; no permission prompt appears
  before the user acts.
- O2. Start or Not Now both set the flag; relaunch does not show it; Settings > Welcome Tour
  replays.
- O3. Each tip appears at most once and dismisses permanently after use.

---

## 11. Anti-patterns (reject in review)

1. Glass on content: sticker tiles, pack cards, queue rows, canvas, filmstrip, waveform.
   [HIG-MAT] [W219]
2. Glass on glass: a glass button inside the tool strip, a glass chip on a glass toolbar,
   `GlassEffectContainer` nested in another container. [W219]
3. Mixing `.regular` and `.clear`, or using `.clear` without a dimming layer and media-rich
   backdrop. [W219]
4. Custom backgrounds on bars and sheets (`presentationBackground`, `toolbarBackground`,
   `.ultraThinMaterial` scrims, dark gradients behind items). [ADOPT] [W323]
5. Tinting every control, accent labels on dark surfaces, tinted toolbar icons for decoration.
   [W219] [W323] [HIG-COLOR]
6. More than one prominent button, or two equally weighted CTAs with different size instead
   of style. [HIG-BTN]
7. Actions in the tab bar, a "Create" tab that is only a button, hiding or disabling tabs.
   [HIG-TAB]
8. Toolbar with more than 3 groups, adjacent text and symbol buttons, an app-name title.
   [HIG-TOOL]
9. Fixed point sizes, light font weights, hard-coded colors, custom text sizes that ignore
   Dynamic Type. [HIG-TYPE] [HIG-DARK]
10. A forced dark scheme on editors; ignoring Reduce Transparency, Increase Contrast or
    Reduce Motion. [HIG-DARK] [HIG-ACC] [HIG-MOTION]
11. Motion as the only signal; looping decorative animation; staggered list reveals; spring
    bounce on every control. [HIG-MOTION]
12. Fake or capped progress: 100% before saved, spinners with no stage name ("Loading…").
    [HIG-PROG]
13. Full-screen scrims or blocking spinners over content that could stay usable. [HIG-LOAD]
14. Stacked sheets, sheets that cover the whole window for multi-step editors, Back used to
    dismiss a sheet. [HIG-SHEETS]
15. Alerts for undoable actions; "OK" on confirmations; alert buttons that explain
    themselves. [HIG-ALERT]
16. Permission prompts at launch or inside onboarding; asking for the full Photos library;
    microphone requested before Record is tapped. [HIG-PRIV]
17. Onboarding as a forced multi-page flow, cards that cannot be dismissed, onboarding
    content that teaches iOS rather than the app. [HIG-ONB]
18. Drag-only interactions (reorder, trim) without accessibility actions. [HIG-DND] [HIG-ACC]
19. Color-only state, targets under 44 pt, unlabeled icon buttons. [HIG-ACC] [HIG-BTN]
20. Calling Vision "AI", removing a background without asking, or adding a white sticker
    border. (Product rules.)
21. Decorative filler: fake stats, sparkles, gradient hero banners, generated imagery,
    emoji as UI icons.
22. Settings toggles that do nothing, or claims presented as rows ("Network requests: None").
23. Claiming WhatsApp plays sticker sound before a device test proves it.
24. Disabling Add to WhatsApp based on `canOpenURL` alone (LiveContainer).

---

## 12. Open decisions and risks

1. Sound stickers and WhatsApp: no public spec for audio. Ship behind a "beta" label;
   decide container (CAF Opus is native via `AVAudioConverter`; Ogg Opus needs a muxer or
   a vetted library with license check). Test on device before any marketing copy. Owner:
   implementer, gate before enabling Sound in Release.
2. Third tab "Create": if usage data later shows the queue is a transient step, collapse it
   into a sheet and keep two tabs. The queue's persistence is the justification today.
3. `ImageAnalysisInteraction` vs a custom Vision mask for instance selection: both are
   on-device; VisionKit gives the Photos-like highlight and subject objects, the Vision
   request gives raw masks needed for Brush/Erase compositing. The spec requires tap-toggle
   instances and an editable raw mask; implementation may use VisionKit for hit-testing
   and Vision for the mask, but must expose one interaction.
4. Share extension: not part of this redesign; incoming media route to the Create tab
   regardless of how it arrives.
5. iPad: not designed here. The IA (tab bar adapting to sidebar via `TabView` with
   `sidebarAdaptable`) is compatible; layouts need a separate pass.
6. All glass visual claims (legibility over live content, prominent label contrast) require
   a device or simulator run; math on flat colors only covers the accent.

---

## 13. File impact (for the implementer, no code here)

Replace: `LibraryView`, `PackCard`, `PackEditorView`, `StickerCell`, `ImportMediaSheet`
(superseded by Create queue + destination sheet), `AddStickerSheet` (becomes Create queue),
`BackgroundChoiceView`, `StickerEditorView`, `SubjectLiftView` (merged into Adjust),
`VideoTrimView`, `GIFTrimView` (merged into Trim), `ExportSheet`, `SettingsView`, `RootView`.
Keep and adjust: `DesignSystem/*` (add `glassContainer`, `ToolStrip`, `QueueRow`,
`CheckerboardView`, `WaveformView`, `FilmstripView`, `StageProgress`), `StickerPreviewSheet`,
`EmojiPickerSheet`, `FolderPickerSheet`, `ActivityView`, `CameraPicker`.
Add: `Features/Sound/SoundEditorView.swift`, `Features/Onboarding/WelcomeSheet.swift`,
`Features/Create/CreateView.swift`, accessibility identifier constants file
(`DesignSystem/AccessibilityID.swift`), UI test target `StickreateUITests` and the unit tests
named in section 10.

---

## 14. Sources (keys used above)

Human Interface Guidelines (all under https://developer.apple.com/design/human-interface-guidelines/):
- [HIG-MAT] materials
- [HIG-SHEETS] sheets
- [HIG-TAB] tab-bars
- [HIG-TOOL] toolbars
- [HIG-ACC] accessibility
- [HIG-MOTION] motion
- [HIG-TYPE] typography
- [HIG-COLOR] color
- [HIG-DARK] dark-mode
- [HIG-HAPTIC] playing-haptics
- [HIG-PROG] progress-indicators
- [HIG-LOAD] loading
- [HIG-ONB] onboarding
- [HIG-ALERT] alerts
- [HIG-SEG] segmented-controls
- [HIG-SLIDER] sliders
- [HIG-DND] drag-and-drop
- [HIG-PRIV] privacy
- [HIG-FULL] going-full-screen
- [HIG-PHOTOED] photo-editing
- [HIG-CTX] context-menus
- [HIG-BTN] buttons
- [HIG-LAYOUT] layout
- [HIG-SEARCH] searching

Technology and WWDC:
- [ADOPT] https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass
- [LGCUSTOM] https://developer.apple.com/documentation/swiftui/applying-liquid-glass-to-custom-views
- [W219] https://developer.apple.com/videos/play/wwdc2025/219/ (Meet Liquid Glass)
- [W323] https://developer.apple.com/videos/play/wwdc2025/323/ (Build a SwiftUI app with the new design)
- [WWDC23-10176] https://developer.apple.com/videos/play/wwdc2023/10176/

API pages (existence confirmed 2026-12-08), base https://developer.apple.com/documentation/:
- [PHOTOSPICKER] photosui/photospicker
- [VK-INTERACTION] visionkit/imageanalysisinteraction
- [AVGEN] avfoundation/avassetimagegenerator
- [AVCONV] avfaudio/avaudioconverter
- [ACODEC] coreaudiotypes/kaudioformatopus
- [AVAPP] avfaudio/avaudioapplication
- [TIPKIT] tipkit
- swiftui/view/glasseffect(_:in:), swiftui/glasseffectcontainer,
  swiftui/view/glasseffectid(_:in:), swiftui/primitivebuttonstyle/glass,
  swiftui/primitivebuttonstyle/glassprominent, swiftui/toolbarspacer,
  swiftui/view/tabbarminimizebehavior(_:), swiftui/view/safeareabar(edge:alignment:spacing:content:),
  swiftui/view/navigationsubtitle(_:), swiftui/view/navigationtransition(_:),
  swiftui/view/matchedtransitionsource(id:in:configuration:), swiftui/concentricrectangle,
  swiftui/contentunavailableview, swiftui/view/presentationdetents(_:),
  swiftui/view/searchtoolbarbehavior(_:), swiftui/view/sensoryfeedback(_:trigger:),
  swiftui/view/accessibilityidentifier(_:), swiftui/view/accessibilityadjustableaction(_:),
  swiftui/view/accessibilityaction(named:_:), swiftui/magnifygesture,
  swiftui/view/draggable(_:), swiftui/view/dropdestination(for:action:istargeted:),
  swiftui/view/fileimporter(ispresented:allowedcontenttypes:allowsmultipleselection:oncompletion:),
  bundleresources/information-property-list/nsmicrophoneusagedescription

External (WhatsApp, not Apple): https://faq.whatsapp.com/1056840314992666 and
https://github.com/WhatsApp/stickers/tree/main/iOS (limits and the no-audio finding in 5.7).
