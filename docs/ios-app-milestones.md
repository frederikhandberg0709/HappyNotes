# iOS & iPadOS app milestones

HappyNotes for iPhone and iPad is a universal, pure-UIKit app in `apps/ios`. It calls the shared Rust core through the UniFFI facade in `crates/notes-ffi` (Swift module `NotesFFI`, built by `scripts/build-ffi-apple.sh`). It is the iOS half of [Milestone 4](milestones.md) and follows [Phase 5](backend-decoupling-plan.md#phase-5--native-mobile-shells-appsios--appsandroid) of the backend decoupling plan.

Read [AGENT.md](AGENT.md) (UI design, backward compatibility), [responsibilities.md](responsibilities.md) (Rust vs. frontend boundary), and [architecture.md](architecture.md) before starting work.

## Ground rules

- **No business logic in Swift.** Markdown parsing, reveal rules, list/table/code-block editing, canvas edits, undo for canvases, search, quick open, conflict checks, and byte-preserving saves all live in `notes-core`. Swift translates UIKit input into FFI calls and applies the returned state. If a feature needs logic that the desktop also has, move it into `notes-core` and expose it through `notes-ffi` rather than reimplementing it in Swift.
- **UIKit only.** No SwiftUI, no WebView shell. `WKWebView` is used only for web cards on the canvas.
- **Universal from day one.** Every screen works on iPhone (compact) and iPad (regular, Split View, Slide Over, Stage Manager). iPad-specific productivity features are layered on top and never fork the code path.
- **Zero spend.** Builds use Xcode's free Personal Team. No paid services, SDKs, or signing requirements in the default build. App Store/TestFlight stays out of scope until a fee-waiver or funding exists ([milestones.md](milestones.md#distribution-within-budget)).
- **Minimum OS:** iOS/iPadOS 17.0, matching `IPHONEOS_DEPLOYMENT_TARGET` in `scripts/build-ffi-apple.sh`.
- **No backward compatibility** with earlier prototypes ([AGENT.md](AGENT.md)).

## What the FFI already provides

Phase 4 is complete. The Swift surface (see `crates/notes-ffi/src`) covers:

| Object | Covers |
| --- | --- |
| `NotesController` | Construction with `dataDir` plus optional `PlatformHttpFetcher` / `PlatformTrashProvider` callbacks; `revisions()` counters (`spaces`, `workspace`, `bookmarks`, `settings`, `tabs`); spaces (create, open, pin, remove, emoji/image icons); directory listing, folder stats, create Markdown/canvas/folder, rename, move, duplicate, trash, closed-canvas reference rewriting; bookmarks; settings; workspace search; quick open; link previews; opening and closing note and canvas sessions. |
| `NoteSession` | Source get/set, `applyUtf16Edit`, document revision, modified/disk-changed state, save/save-as, `sourceFormatting` and `livePresentation` (UTF-16 ranges for reveal/hidden syntax, headings, lists, tables, code blocks, math, media), outline, attachments, media sequence, link hit-testing, heading collapse, in-note search/replace, inline and block formatting, list/table/code-block key handling, paragraph move/duplicate/cut, slash commands, note-link insertion. |
| `CanvasSession` | Full board state, insert/move/resize/remove/duplicate/reorder cards, text/web/Markdown card updates, rename/relink, folders (group, add, take out, ungroup), undo/redo, copy/paste payloads, attachments, note excerpts, reference resolution, alignment/spacing guide sessions and snapping. |

All offsets in editor DTOs are **UTF-16 code units**, which map directly onto `NSRange` and `NSString` indices.

## Status at a glance

Last updated 2026-12-13. Legend: ✅ implemented · 🟡 partly implemented · ⬜ not started. "Manual checks still open" lists what has not been tried by hand, including the physical iPhone/iPad passes the [verification rules](#verification-per-change) require for Milestones 3, 6, and 8.

| # | Milestone | Status | Where | Automated checks | Manual checks still open |
| --- | --- | --- | --- | --- | --- |
| 1 | Project scaffold & FFI pipeline | ✅ | `1cb68d6` | `NotesStoreTests`, `URLSessionHttpFetcherTests`, `FileManagerTrashProviderTests`; CI `.github/workflows/ios.yml` | — |
| 2 | Spaces, files & storage access | ✅ | `ecd4491`, `0da7a28` | `BookmarkManagerTests`, `WorkspaceOperationsTests` | — |
| 3 | Live Markdown editor | ✅ | `ecd4491` | `LiveMarkdownEditorTests` | Physical-device IME/dictation pass is not recorded here. |
| 4 | Rich blocks | ✅ | This change (see [Milestone 4 status](#milestone-4-status)) | `RichBlocksEditorTests`, `round_trip.rs::rich_block_editing_round_trips_through_the_ffi` | Rotation/resize alignment, cell editing, pickers and Find on hardware; see the checklist below. |
| 5 | Search, quick open, bookmarks & settings | 🟡 | `bc6472a`, `0efd235`, bookmarks, settings, document tabs & Open Quickly in this milestone | `GlobalSearchTests`, `BookmarksTests`, `SettingsTests`, `TabsTests`, `bookmarks.rs::refresh_picks_up_outside_changes_and_keeps_list_when_unreadable`, `tabs.rs::each_tab_has_its_own_back_and_forward_history`, `controller.rs::tabs_are_saved_per_space_and_follow_renames_and_trash`, `round_trip.rs::settings_helpers_and_persistence_round_trip_through_ffi`, `round_trip.rs::tabs_open_select_close_move_and_feed_quick_open_through_ffi` | Workspace search, bookmarks, settings, document tabs and Open Quickly are done. The lock-contention measurement is open. Bookmark sync from desktop over iCloud Drive has not been tried on a device. |
| 6 | Infinite canvas | ⬜ | — | — | — |
| 7 | iPadOS productivity | ⬜ | — | — | The editor already has hardware shortcuts (formatting, paragraph moves, ⌘S, ⌘F), but no Milestone 7 deliverable is complete. |
| 8 | Device validation & accessibility | ⬜ | — | — | — |

## Milestones

| Milestone | Deliverable | Exit criteria |
| --- | --- | --- |
| 1. Project scaffold & FFI pipeline | Xcode project, Rust build integration for simulator and device, app/scene lifecycle, `NotesController` owned by an app-level `NotesStore`. | A clean checkout builds and runs on the simulator and a physical device with a Personal Team using documented steps. The app shows the core version. Changing a Rust source file and rebuilding in Xcode picks up the change. |
| 2. Spaces, files & storage access | Folder picker, security-scoped bookmarks, spaces list, file browser with CRUD, adaptive split view, external change detection. | Spaces survive relaunch and device reboot. Create, rename, move, duplicate, and trash work inside iCloud Drive, On My iPhone/iPad, and a third-party File Provider. Edits made in the Files app appear without manual refresh. |
| 3. Live Markdown editor | `UITextView` adapter that applies `livePresentation`, revision-checked edits, inline formatting, lists, headings, links, save/conflict flow, undo. | Caret movement reveals only the active syntax. IME composition (Japanese, Chinese, Korean), dictation, autocorrect, and touch selection work through reveal transitions. Unchanged saves leave bytes untouched. External changes are detected before overwrite. |
| 4. Rich blocks | Tables, code blocks with highlighting, math, inline images/video, note links (`[[`), slash commands, outline, heading collapse, in-note search/replace, attachments list. | Every block type renders and round-trips through edit/save with the same source as the desktop app. Media and math overlays stay aligned while typing, rotating, and resizing the window. |
| 5. Search, quick open, bookmarks & settings | Workspace search, quick open, bookmarks, settings screens backed by `SettingsDto`. | Search and quick open stay responsive on a 5,000-note workspace without stalling typing in an open note. Settings changes apply live and persist. |
| 6. Infinite canvas | Touch-first canvas renderer for all card types, gestures, folders, guides, clipboard, web cards, media import, autosave. | Pan and pinch stay at display refresh rate on a 500-card board on a mid-range device. Each gesture is one undo entry. Boards round-trip byte-for-byte when unchanged and interoperate with boards created on desktop. |
| 7. iPadOS productivity | Multiple windows, hardware keyboard shortcuts, pointer hover, drag and drop across apps, Stage Manager sizing. | Two windows can edit different notes in the same space without stale state. Desktop keyboard shortcuts work with a hardware keyboard. Pointer hover effects match the desktop design guidance. |
| 8. Device validation & accessibility | VoiceOver, Dynamic Type, Reduce Motion/Transparency, performance and memory passes, build-from-source docs. | All [Milestone 4](milestones.md) iOS exit criteria pass on physical iPhone and iPad hardware. VoiceOver reads notes as rendered text, not raw Markdown. |

---

## 1. Project scaffold & FFI pipeline

**Status:** ✅ Implemented in `1cb68d6`.

**Deliverables**

- `apps/ios/HappyNotes.xcodeproj` (checked in) with one universal app target, bundle ID placeholder that contributors override locally, and a shared scheme.
- A build phase that runs `scripts/build-ffi-apple.sh` for the active SDK (`--sim-only` for simulator, `--device-only` for device, `--release` for Release), with declared input/output files so Xcode skips it when Rust is unchanged. Generated `NotesFFI.swift` stays where the script writes it today; the xcframework stays untracked.
- `AppDelegate` + `SceneDelegate` (scene-based lifecycle, multiple-scene support declared from the start even if Milestone 7 enables it).
- `NotesStore`: the single owner of `NotesController`, created with `dataDir` under `Application Support/HappyNotes`. It caches `ControllerRevisionsDto` and posts change notifications only when a counter moves, so views refresh on revision changes instead of polling.
- A Swift `PlatformHttpFetcher` (synchronous wrapper over `URLSession`, respecting `maxBytes`) and `PlatformTrashProvider` (`FileManager.trashItem`, falling back to an error the UI can present) passed to `NotesController.withPlatformHooks`.
- An FFI dispatch policy: one serial `DispatchQueue` for slow calls (search, quick-open refresh, link previews, large directory listings), main thread for interactive editor and canvas calls. Document this in code so later milestones follow it.
- README section: build and install on a device with a free Personal Team, including the seven-day provisioning limit.

**Notes**

- `NotesController` serializes every call behind one `Mutex` in `crates/notes-ffi/src/lib.rs`. A slow call on the background queue blocks the next main-thread editor call. Milestone 5 measures this; see [FFI follow-ups](#ffi-follow-ups).
- `PlatformHttpFetcher.get` is called synchronously from Rust. It must never be reached from the main thread, or the app can deadlock waiting on a `URLSession` callback.
- CI: add an `xcodebuild build` job for the simulator on GitHub Actions' macOS runners (free for public repositories). No signing in CI.

## 2. Spaces, files & storage access

**Status:** ✅ Implemented in `ecd4491`; the Files screen was reworked in `0da7a28`. File coordination decision recorded in [architecture.md](architecture.md#ios-storage-access-and-file-coordination).

**Deliverables**

- **Storage access:** `BookmarkManager` stores security-scoped bookmark data per space root (keyed by the path Rust knows), resolves stale bookmarks, and wraps every FFI call that touches a space in `startAccessingSecurityScopedResource`/`stop…`. Rust only sees plain paths.
- **Space picker:** `UIDocumentPickerViewController` in folder mode, then `createSpace` / `openWorkspace`. Space icons (emoji and image) from `SpaceDto`.
- **Layout:** `UISplitViewController` with three columns on iPad (spaces → folder contents → document) that collapses into a navigation stack on iPhone. Sidebar uses `UICollectionView` list layout with the system sidebar appearance.
- **File browser:** `listDirectory`, `folderStats`, `ancestorFolders` for breadcrumbs. Create note/canvas/folder, rename, move (including drag within the list), duplicate, trash, with `UIContextMenuInteraction` menus. Faded file extensions on every displayed file name, matching desktop.
- **Moves keep canvases intact:** after `moveItems`/`renameItem`, call `rewriteClosedCanvases` with the relocations, the same way desktop does.
- **External changes:** an `NSFilePresenter` (or `DispatchSource` on the expanded folders when presenters are unavailable) triggers `reloadSpaces`/re-listing. Changes from the Files app, iCloud sync, and other apps update the browser.
- **Empty and error states:** no spaces yet, space folder missing or permission revoked (offer to re-pick).

**Open decision: file coordination.** Rust performs its own reads and writes. iCloud Drive and File Provider extensions expect `NSFileCoordinator` and may expose files that are not yet downloaded. Decide in this milestone whether to (a) coordinate in Swift around FFI calls, (b) add a coordination hook to `notes-ffi`, or (c) restrict supported locations. Record the decision in [architecture.md](architecture.md).

## 3. Live Markdown editor

**Status:** ✅ Implemented in `ecd4491` (same commit as Milestone 2). TextKit 1 decision recorded in [architecture.md](architecture.md#ios-live-markdown-hidden-syntax-textkit-1). Undo uses `UndoManager` (Rust-side note undo stays an optional follow-up).

**Deliverables**

- `NoteEditorViewController` hosting a `UITextView` backed by an `NSTextStorage` adapter. Rust owns the source; Swift owns the caret, selection, scroll position, and composition state ([responsibilities.md](responsibilities.md)).
- **Edit loop:** user edits arrive through `UITextViewDelegate`/`NSTextStorage` → `applyUtf16Edit` with the edit's UTF-16 range. Keystroke handlers that need Rust rules (`listEnter`, `listBackspace`, `listTab`, `insertLine`, paragraph move/duplicate/cut) return a `Utf16TextEditDto`, which Swift applies and selects.
- **Presentation:** on selection or source change, call `livePresentation` with the current selection, text width, display scale, link color, and math size. Apply `MarkdownFormattingDto` ranges as attributes: heading levels, bold/italic/highlight/strikethrough, links and broken links, checked tasks, list markers, and `hidden` vs `revealed` syntax.
- **Hidden syntax:** spike TextKit 1 (`NSLayoutManagerDelegate` null/control glyphs) vs. TextKit 2 at the start of the milestone. The winner must keep UTF-16 indices stable, place the caret correctly across hidden markers, and not reset composition. Record the choice and why in [architecture.md](architecture.md).
- **Composition safety:** never replace attributes or text inside the marked-text range. Defer presentation updates until `markedTextRange` is nil.
- **Formatting UI:** an input accessory bar (bold, italic, list, checklist, heading, link, undo/redo, keyboard dismiss) using `activeFormats`, `toggleInlineFormat`, `toggleList`, `applyFormatAction`. Checkbox taps go through `toggleCheckboxAt`.
- **Links:** tap a link (from `linkAtPosition`) to open URLs in Safari or relative note links in the editor.
- **Save & conflicts:** debounced save plus save on background/scene disconnect. `diskChanged` before save; on conflict, present Keep Mine (Save As) / Reload / Cancel. Same byte-preservation guarantees as desktop.
- **Undo:** note history is frontend-owned today (desktop uses `QTextDocument`'s stack; `NoteSession` has no undo API). Register every applied edit, including Rust-returned edits, with the text view's `UndoManager` as one group per user action. See [FFI follow-ups](#ffi-follow-ups) for moving this into Rust.

## 4. Rich blocks

**Status:** ✅ Implemented. See [Milestone 4 status](#milestone-4-status) for what was built, where, and what still needs a hands-on check.

**Deliverables**

- **Tables:** rendered grids from `RenderedTableDto` as overlay views reserving height via `tableHeights`. In-cell editing, `tableTab`/`tableEnter`/arrow entry, add/delete row and column, column reorder by drag, `formatTable`.
- **Code blocks:** syntax highlight spans, language picker (`supportedCodeLanguages`, `setCodeBlockLanguage`), `codeBlockEnter`/`codeBlockTab`, copy button.
- **Math:** `RenderedMathOverlayDto` overlays with `mathSize`/`mathInkColor` from the current trait collection; tap to reveal source.
- **Media:** `RenderedMediaDto` images and videos (`AVPlayerLayer`) with `mediaHeights` reservations, a full-screen viewer that pages through `documentMedia`, and `mediaLinkAtPosition` hit-testing.
- **Note links & slash commands:** `[[` picker over quick open, `insertNoteLink`, slash-command menu backed by `applySlashCommand`.
- **Outline & collapse:** outline panel from `documentOutline`, heading collapse via `toggleHeadingCollapse` and related caret repair calls.
- **In-note search & replace:** `UIFindInteraction` driving `updateSearch`, `navigateSearch`, `replaceActiveMatch`, `replaceAllMatches`.
- **Attachments panel** from `documentAttachments`.
- **Reading mode** toggle (`readingMode` in `PresentationRequestDto`, `readingSelectedText` for copy).

### Milestone 4 status

Each deliverable, the code that implements it, and how it was checked. "Sim" means looked at on the iPhone 16 Pro and iPad Air simulators in light and dark appearance; "Test" means covered by an automated test.

| Deliverable | Implementation | Checked |
| --- | --- | --- |
| Tables: rendered grid reserving `tableHeights` | `RenderedTableView`, `NoteBlockOverlayLayer`, line heights in `MarkdownPresentationApplier` | Sim, Test |
| Tables: in-cell editing, Tab / Return / arrows, add/delete row & column, Format Table, Delete Table | `RenderedTableView` cell editor + accessory and context menu; `RenderedTableViewDelegate` in `NoteEditorViewController` (`setTableCell`, `tableAppendRow/Column`, `tableAddRow/Column`, `tableDelete*`, `formatTable`) | Test (edit, undo, append, add column) |
| Tables: column reorder by drag | Grip in the header of the active table → `tableMoveColumn` | Not yet by hand |
| Tables: caret entering hidden table source | `prepareLivePreview` / `cellAtPosition` on selection change; leaving via `positionBefore/AfterTable` | Not yet by hand |
| Code blocks: highlighting, language picker, `codeBlockEnter` / `codeBlockTab`, copy | Syntax palette in `MarkdownPresentationApplier`, card in `MarkdownLayoutManager`, `CodeBlockHeaderView`, `CodeLanguagePickerViewController` | Sim, Test, FFI test |
| Math: inline and display overlays, tap to reveal source | `MathSVGRenderer` (Core Graphics), inline kerning + line growth, `NoteBlockOverlayLayer` | Sim, Test |
| Media: inline images/videos with `mediaHeights`, inline video playback | `InlineMediaView`, `MediaFileLoader.loadPreview`, sizing via new `computeMediaLayout` FFI | Sim, FFI test |
| Media: full-screen viewer paging `documentMedia`; `mediaLinkAtPosition` taps | `DocumentMediaPagerViewController` (reuses `MediaViewerViewController`), tap handling in the editor | Not yet by hand |
| Note links (`[[`) over quick open, `insertNoteLink` | `EditorSuggestionPopup` + `EditorSuggestionRules`, `NotesStore.searchNotes` | Test (trigger rules), FFI test |
| Slash commands via `applySlashCommand`; Insert menu in the keyboard bar | `SlashCommand` list (desktop names), accessory **Insert** menu → `applyFormatAction` | Test |
| Outline panel; heading collapse via `toggleHeadingCollapse` and caret repair | `NoteOutlineViewController`, chevrons in `NoteBlockOverlayLayer`, `repairCollapsedCaret` on selection change | Test (collapse takes no space) |
| In-note search & replace with `UIFindInteraction` | `NoteFindSession` (`updateSearch`, `navigateSearch`, `replaceActiveMatch`, `replaceAllMatches`), **Find…** in the note menu and ⌘F | Test (replace all + undo) |
| Attachments panel | `NoteAttachmentsViewController` (`documentAttachments`, jump to reference, Quick Preview) | Not yet by hand |
| Reading mode toggle; copy via `readingSelectedText` | **Live Preview / Reading** in the note menu, Reading decorations (quote bars, rules) | Not yet by hand |

**Exit criteria**

- [x] Every block type renders with the same source as desktop: tables, code, inline and display math, images, outline, collapse (simulator, light and dark, iPhone and iPad).
- [x] Block edits round-trip through Rust and save without changing untouched bytes (`RichBlocksEditorTests`, `rich_block_editing_round_trips_through_the_ffi`).
- [ ] Media and math overlays stay aligned while typing, **rotating, and resizing** (Split View / Stage Manager). Layout re-runs on width change, but rotation and window resizing have not been checked by hand.

**Decisions and deviations**

- **Media import was not needed** for these deliverables. The `/Image / Video` command inserts a template, as on desktop. The FFI follow-up remains for Milestones 6 and 7.
- **Media sizing moved into Rust.** `notes_core::compute_media_layout` (exported as `computeMediaLayout`) ports desktop's `computeMediaLayout` from `media_image.cpp` so both platforms size previews the same. Desktop still uses its C++ copy; switching it over is a small follow-up.
- **Find options:** the system find panel offers case sensitivity and whole words. It has no regex option, so `useRegex` is always off on iOS.
- **Undo:** editing cells of one table, from entering the table until leaving it, undoes as one step.
- **Hidden-glyph fix:** hidden block lines now use zero-advance control glyphs and keep their line breaks (see [architecture.md](architecture.md#ios-rich-blocks-tables-code-math-media)). This also stops collapsed sections from leaving gaps.

## 5. Search, quick open, bookmarks & settings

**Status:** 🟡 Workspace search (Search tab, global across Spaces) is implemented in `bc6472a` / `0efd235`. Document Search is the editor's Find (Milestone 4), so the Search tab has no Document scope. Bookmarks, Settings, document tabs and Open Quickly are implemented (see below). The lock-contention check is open. The quick-open index already backs the `[[` note picker from Milestone 4 (`NotesStore.refreshQuickOpenIndex` / `searchNotes`).

**Deliverables**

- Workspace search screen (`searchWorkspace` with `SearchOptionsDto`) grouped by file, jumping to the match in the editor. Results open inside the Search tab (`TabDocumentNavigator`, shared with Bookmarks), so Back returns to the results; re-tapping the Search tab also returns to them. Folder results and Show in Files still switch to the Files tab.
- ✅ Document tabs in the Files tab, like Safari's tabs. Rust owns them: `WindowTabs` in `notes-core` (exposed as `tabsState`, `openFileTab` with `TabPlacementDto`, `openEmptyTab`, `selectTab`, `closeTabs`, `moveTab`, `selectAdjacentTab`, `tabGoBack` / `tabGoForward`).
  - **Opening:** tapping a file in Files (or a link in a note) opens it in the selected tab, as a link does in a Safari tab. **Open in New Tab** (Files, Search and Bookmarks menus) adds a tab. A file is open in at most one tab; opening it again selects that tab. Files that can't be tabs (PDFs and other plain files) open in file details without changing the tabs. Canvases get a tab that shows file details until Milestone 6.
  - **History per tab:** each tab has its own back/forward list (`TabNavigation`; desktop keeps its window-wide history). The document column's navigation stack is the selected tab's history, so **Back** returns to the previous file in that tab, and ⌘[ / ⌘] go back and forward. Only the top screen is loaded, so a long history keeps one note open. The history lasts until the app quits (desktop's saved-tab format has no history).
  - **Tab overview** (`TabOverviewViewController`): the tabs button (a rounded square with the tab count) opens a grid of cards with previews. Tap to switch, close with the card's button, a sideways swipe or the context menu (Show in Files, Close Tab, Close Other Tabs, Close All Tabs), drag to reorder. The bottom bar has New Tab, Open Quickly and Done. Touching and holding the tabs button offers the same actions.
  - **Previews** (`TabThumbnailStore`): a snapshot of the document when you leave its tab, open the overview, or leave the app; kept per appearance (light and dark) in memory and Caches, and dropped once the file changes. Tabs without one show a Quick Look thumbnail.
  - **iPad tab strip** (`DocumentTabStripView`): in regular width, a row of tabs under the document's navigation bar, like the desktop tab bar, with New Tab (+), close buttons, drag to reorder and the same context menu.
  - **Per Space:** opening a Space restores its tabs (`SpaceRegistry::store_tabs`, without moving the Spaces revision). Renames, moves and trash inside the app update tabs and their histories in Rust.
  - **Keyboard (desktop's shortcuts):** ⌘T New Tab, ⌘K Open Quickly (in the editor ⌘K still inserts a link), ⌘W Close Tab, ⌥⌘← / ⌥⌘→ previous / next tab, ⌘[ / ⌘] back / forward, ⇧⌘\ show all tabs.
- ✅ Open Quickly (`refreshQuickOpenFromTabs`, `searchQuickOpen`) as a sheet on iPhone and a centered form sheet on iPad, with desktop's labels ("Open quickly in <Space>…", "Recent & Open", "Active" / "Open" / "Recent", "No files matching “…”"). Recent files and open tabs come from Rust's `WindowTabs`, not from iOS state restoration. The chosen file opens in a new tab (or fills an empty one). New Tab opens an empty tab and then Open Quickly.
- ✅ Bookmarks (`bookmarks`, `addBookmark`, `removeBookmark`, `isBookmarked`, `refreshBookmarks`). On iOS this is the Bookmarks tab (`BookmarksViewController`) rather than a sidebar section, since the Files split view already owns the sidebar:
  - **Adding:** "Bookmark" / "Remove Bookmark" (desktop's labels) in a file's context menu in Files, in Search result menus, and in the open note's ⋯ menu (`BookmarkMenuAction`). Files only, as on desktop. Search lists every Space, so a file in any Space can be bookmarked: `setBookmarkedInSpace` / `isBookmarkedInSpace` (added to the FFI) write that Space's own `.happynotes/bookmarks.json`, which the Bookmarks tab shows once that Space is open.
  - **List:** the active Space's bookmarks, most recently added first, with the Space name as the section header. Rows show the name with its faded extension, the folder, and desktop's short date (time today, "Dec 5" this year, "Dec 5, 2025" otherwise). A filter field matches the Space-relative path, like desktop's "Filter bookmarks…".
  - **Actions:** tap opens the file inside the Bookmarks tab (editor, media viewer, or file details), so Back returns to Bookmarks. Links followed from that note open in the same stack. Context menu: Open, Show in Files (switches to Files on the file's folder), Copy Path, Remove Bookmark. Swipe to remove.
  - **One editor per note:** a note is open in at most one tab (Files, Bookmarks, or Search). Opening it in one tab closes the editor for it in the others (after saving), so two `NoteSession`s never edit one file.
  - **Missing files** stay listed, dimmed and marked "Missing". Tapping one offers to remove it.
  - **Staying current:** renames, moves and trash inside the app relocate or drop bookmarks in Rust. `refreshBookmarks` (added to the FFI for iOS) re-reads `bookmarks.json` when the screen appears, when the app returns to the foreground, and on external changes in the Space, so bookmarks made on desktop show up. It only bumps the revision when the list changed, and keeps the list if the file is unreadable (for example an iCloud placeholder).
  - **Empty states:** "No Space Open", "No Bookmarks" (with how to add one), and "No Matching Bookmarks" with Clear Filter.
- ✅ Settings screens (`SettingsViewController`, `MediaLocationPickerViewController`, `MediaFolderEditorViewController`, `AboutViewController`) backed by `SettingsDto` on the Settings tab, with live search filtering. Desktop-only options (window style, backdrop, sidebar blur, desktop layout widths, Auto Save) are hidden, not stubbed:
  - **Appearance:** Theme (`System`, `Light`, `Dark` applied live to `UIWindow.overrideUserInterfaceStyle`) and Accent Color (canonical presets from `notes-core::settings::PRIMARY_COLOR_PRESETS` applied live as contrast-checked `UIWindow.tintColor` and editor link/checkbox tint via `AppAppearance`).
  - **Markdown Editor:** Font Size (`textScale` slider with `Default` reset and live preview scaled on top of Dynamic Type), Default Editing Mode (`Live Preview` / `Source Mode`, adding Source Mode via `NoteSession.sourceFormatting` to `NoteEditorViewController`), and Media Alignment (`Left` / `Center`). Changes apply live to open notes via `NotesStore.settingsDidChangeNotification`.
  - **Media:** Save Media To (all 4 `MediaFolderModeDto` modes) and Media Folder (shown only for subfolder modes; validated live via Rust `validate_media_folder_path`, resettable to default, with a Space folder picker resolved via `resolve_chosen_media_folder`).
  - **About:** HappyNotes version, `notes-core` engine version, and description matching desktop.
- **iPad layout (found while building tabs, not fixed):** on the iPadOS 26 simulator the root tab bar controller gives the Files split view a compact width whenever the tab bar is visible, so the split view is collapsed (iPhone layout) even on a 13-inch iPad, and the tab strip doesn't show. Before, the editor hid the tab bar whenever the split view was collapsed, which made it regular and expanded it, which showed the tab bar again: a loop. `updateRootTabBarVisibility` now decides from the tab bar controller's own size class, which ends the loop. `BookmarksTests`, `GlobalSearchTests` and `WorkspaceOperationsTests` fail on iPad simulators for this reason, with or without the tabs work. Removing `tabBarMinimizeBehavior` doesn't change it.
- **Lock contention check:** measure main-thread latency of `livePresentation` and `applyUtf16Edit` while a workspace search runs. If it exceeds one frame, do the related [FFI follow-up](#ffi-follow-ups) before closing the milestone.

## 6. Infinite canvas

**Status:** ⬜ Not started.

**Deliverables**

- `CanvasViewController` rendering `CanvasStateDto` cards as CoreAnimation-backed views in world coordinates with a view transform. Viewport culling from the start. Metal only if profiling shows CoreAnimation cannot hit the frame budget.
- **Gestures:** two-finger pan, pinch zoom around the centroid, one-finger drag on a card to move, corner handle to resize, tap to select, long-press for context menu, long-press-drag on empty space for marquee, plus trackpad and mouse scroll/zoom on iPad. Each gesture commits through `moveCards`/`setGeometry` once at the end (one undo entry).
- **Guides:** `beginGuideSession`, `setGuideViewport`, `snapMove`, `snapFreeResize`, `snapUniformResize`, `measureDistances` during drags, with light haptics on snap.
- **Card types:** `text` (inline Markdown editing reuses the Milestone 3 editor), `image`, `video`, `markdown` (excerpt via `noteExcerpt`, opens the editor), `link` (`fetchLinkPreview`, user-initiated only), `web` (click-to-load `WKWebView`), `folder` (group, fan out, add, take out, ungroup).
- **Clipboard:** `buildCopyPayload`/`pasteCards` via `UIPasteboard` with a private type, plus plain text and URLs from other apps.
- **Media import:** Photos picker, Files, camera, and drag and drop into the board. Requires the media-import [FFI follow-up](#ffi-follow-ups).
- **Missing assets:** missing-reference cards with relink (`relinkCard`) through the document picker.
- **Autosave** on top of `diskChanged` conflict checks, the same policy as desktop. Undo/redo via `undo`/`redo` mapped to the scene's `UndoManager` and keyboard shortcuts.
- **Attachments panel** (`collectAttachments`) that scrolls to the card.

## 7. iPadOS productivity

**Status:** ⬜ Not started.

**Deliverables**

- **Multiple windows:** each `UIScene` owns its navigation and open sessions. The shared `NotesStore` and revision notifications keep the browser and bookmarks in sync across windows. Opening a note that is already open in another window focuses or shares that session rather than creating a conflicting one.
- **State restoration** through `stateRestorationActivity` (space, folder, open document, scroll position, canvas viewport).
- **Hardware keyboard:** `UIKeyCommand`s mirroring the desktop shortcuts in the README (formatting, lists, tables, paragraph move/duplicate, quick open, search, new note, close). Shortcuts appear in the iPadOS menu bar.
- **Pointer:** `UIPointerInteraction` and hover effects on buttons, list rows, cards, and floating chrome, following the hover guidance in [AGENT.md](AGENT.md).
- **Drag and drop:** files from other apps into the browser and editor (media import), notes out to other apps as files, cards and notes between windows.
- **Stage Manager and Split View:** layouts adapt at every size class transition without losing editor selection or canvas viewport.
- **Apple Pencil:** verify Scribble works in the editor. Canvas ink is out of scope.

## 8. Device validation & accessibility

**Status:** ⬜ Not started.

**Deliverables**

- **VoiceOver:** the editor exposes rendered text (hidden syntax excluded) with headings, links, list items, and checkboxes as accessibility elements. Canvas cards are reachable in reading order with actions for move, open, and delete.
- **Dynamic Type** in all chrome and as the editor's base size. **Reduce Motion** and **Reduce Transparency** respected for translucent chrome.
- **Performance:** cold launch, opening a 10,000-line note, typing latency, canvas frame rate, and memory on the oldest supported iPhone and iPad models.
- **Robustness:** low storage, permission revoked mid-session, iCloud file evicted while open, app killed during save.
- **Docs:** README build-from-source instructions for iOS, updated [architecture.md](architecture.md), and this file marked complete.

---

## FFI follow-ups

Gaps between `notes-core` and the current `notes-ffi` surface, found while planning. Add each one to `notes-ffi` (with a `round_trip.rs` test) in the milestone that first needs it, not ahead of time.

| Gap | Needed by | Status | Notes |
| --- | --- | --- | --- |
| Media import | 6, 7 | ⬜ Open (Milestone 4 did not need it) | `notes-core::web_media` has `import_local_file`, `save_data_uri`, `finalize_downloaded_file`, and `MediaDestination` from settings, but none are exported. Expose an import call that takes a file path or bytes plus the target note/canvas and returns the relative reference to insert. |
| Web card snapshots | 6 | ⬜ Open | `CanvasStore::save_web_preview_bytes` is not exported, so iOS cannot persist `WKWebView` snapshots for web cards. |
| Controller lock granularity | 5 | 🟡 Search scans now run under their own `search_service` lock. `fetchLinkPreview` and `refreshQuickOpen` (used by the `[[` picker) still hold the controller lock | Every call takes the single controller `Mutex`. `fetchLinkPreview` holds it across a network request, and `searchWorkspace` holds it for the whole scan. Snapshot the inputs and release the lock before slow work so editor calls on the main thread never wait. |
| Note undo history in Rust | 3 (optional) | ⬜ Deferred; `UndoManager` used | [responsibilities.md](responsibilities.md) puts document history in Rust, but notes currently rely on the frontend's undo stack. Moving it into `NoteSession` would give iOS, Android, and desktop identical undo grouping. Decide during Milestone 3; `UndoManager` is the fallback. |
| Change callbacks | 2 (optional) | ⬜ Not needed so far | Revisions are pull-only. If polling `revisions()` after every call proves noisy, add a `callback_interface` that Rust invokes when a counter changes. |
| Media layout | 4 | ✅ Added `compute_media_layout` | Ported from desktop's `computeMediaLayout` so previews size identically. Desktop should call the Rust version too. |

## Verification per change

- `cargo test` passes (core + FFI, no Qt).
- `./scripts/build-ffi-apple.sh` regenerates bindings without diffs you did not intend, and the app compiles against them.
- `xcodebuild -project apps/ios/HappyNotes.xcodeproj -scheme HappyNotes -destination 'generic/platform=iOS Simulator' build` succeeds.
- UI changes are checked on an iPhone simulator and an iPad simulator, in light and dark appearance, before being marked done. Milestones 3, 6, and 8 also require physical-device checks.
