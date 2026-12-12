# Backend decoupling & multi-platform architecture plan

This document is the implementation guide for decoupling HappyNotes' backend from the Qt/QML frontend so that **Desktop (Qt/QML)**, **iOS (UIKit)**, and **Android (Jetpack Compose)** share one pure-Rust core and a thin UniFFI facade—following the proven layout used in the sibling `MusicPlayer` repository.

Read [AGENT.md](AGENT.md) and [responsibilities.md](responsibilities.md) alongside this plan. Per [AGENT.md](AGENT.md), backward compatibility with pre-release/legacy AppKit implementations is **not** required.

---

## 1. Target repository structure

```text
HappyNotes/
├── Cargo.toml                         # Workspace: crates/* + apps/desktop
├── crates/
│   ├── notes-core/                    # Pure-Rust backend (zero UI toolkit deps)
│   │   └── src/
│   │       ├── lib.rs                 # Public facade & module exports
│   │       ├── storage.rs             # StoragePaths (injected data_dir), pure-Rust atomic write
│   │       ├── platform.rs            # Small traits for OS-only hooks (Trash, HttpClient)
│   │       ├── settings.rs            # General, Appearance, Markdown editor settings + JSON store
│   │       ├── spaces.rs              # Multi-space registry & .happynotes metadata/icons
│   │       ├── workspace.rs           # File tree, classification, CRUD, rename/move + ref relocation
│   │       ├── note_file.rs           # Note disk I/O, byte-exact unchanged saves, conflict checks
│   │       ├── bookmarks.rs           # Per-workspace bookmark store + path relocation
│   │       ├── heading_collapse.rs    # Collapsed heading persistence per note
│   │       ├── session.rs             # Window/tab session serialization & restoration
│   │       ├── tabs.rs                # Tab stack, history, file identity relocation
│   │       ├── web_media.rs           # Media folder rules, byte sniffing, collision-safe import
│   │       ├── link_preview.rs        # URL validation, OG/Twitter HTML parser, vault cache
│   │       ├── search_service.rs      # Workspace-wide search + disk cache + open-tab overlay
│   │       ├── quick_open_service.rs  # Workspace file discovery + fuzzy ranking
│   │       ├── canvas_store.rs        # DiskCanvas I/O, conflict check, path jail, paste/import, guides
│   │       ├── editor_session.rs      # Stateful editor: OccurrenceTracker, collapse, search, UTF-16 spans
│   │       ├── math.rs                # LaTeX math typesetting via leaf-math
│   │       ├── controller.rs          # Top-level NotesController + revision counters & DTOs
│   │       └── ...                    # Existing pure parsers/engines (canvas, canvas_guides, syntax, etc.)
│   └── notes-ffi/                     # Thin UniFFI 0.33 facade for Swift & Kotlin (zero business logic)
│       ├── Cargo.toml                 # crate-type = ["lib", "staticlib", "cdylib"] + uniffi-bindgen bin
│       ├── uniffi.toml                # Swift (NotesFFI) & Kotlin (org.happynotes.ffi) config
│       └── src/
│           ├── lib.rs                 # #[derive(uniffi::Record/Enum/Object)] wrappers
│           └── bin/uniffi-bindgen.rs  # CLI entry point (feature = "bindgen-cli")
├── apps/
│   ├── desktop/                       # Renamed from prototypes/qt-editor (Qt/QML + cxx-qt)
│   │   ├── Cargo.toml                 # Depends directly on notes-core (not notes-ffi)
│   │   ├── build.rs                   # Qt6 Quick/Multimedia/Network/WebEngine + shader qsb
│   │   ├── platform/                  # macOS/Windows/Linux window backdrop, menus, trackpad, video thumbs
│   │   ├── qml/                       # Desktop QML UI
│   │   ├── shaders/                   # GLSL 440 shaders
│   │   └── src/                       # Thin cxx-qt bridges + Qt-only C++ (QTextDocument, RoundedMediaImage)
│   ├── ios/                           # Native UIKit app (Xcode project)
│   │   ├── HappyNotes.xcodeproj
│   │   ├── Sources/
│   │   │   ├── Generated/             # Auto-generated NotesFFI.swift
│   │   │   ├── Core/                  # NotesStore (revision-cached), BookmarkManager (security-scoped URLs)
│   │   │   └── UI/                    # UIKit view controllers, UITextView adapter, Canvas view, WKWebView
│   │   └── Frameworks/                # Gitignored NotesFFI.xcframework
│   └── android/                       # Native Jetpack Compose Material 3 app (Gradle project)
│       ├── app/src/main/java/org/happynotes/
│       │   ├── ffi/                   # Auto-generated notes_ffi.kt
│       │   ├── data/                  # NotesViewModel (StateFlow, revision-cached), SAF/storage bridge
│       │   └── ui/                    # Compose screens, BasicTextField adapter, Canvas, WebView
│       └── app/src/main/jniLibs/      # Gitignored libnotes_ffi.so per ABI
├── scripts/
│   ├── build-ffi-apple.sh             # Builds NotesFFI.xcframework + Swift bindings
│   └── build-ffi-android.sh           # Builds Android .so libs via cargo-ndk + Kotlin bindings
└── docs/
```

### Root `Cargo.toml` contract
```toml
[workspace]
members = ["crates/notes-core", "crates/notes-ffi", "apps/desktop"]
default-members = ["crates/notes-core", "crates/notes-ffi"]
resolver = "2"

[profile.dev.package."*"]
opt-level = 2
```
Keeping `apps/desktop` out of `default-members` ensures `cargo test` and mobile FFI builds work on machines/CI without Qt installed, while `cargo build -p notes-qt-editor` (or `notes-desktop`) builds the desktop app.

---

## 2. Ownership boundaries & coupling rules

| Layer | Must own | Must NEVER contain |
| --- | --- | --- |
| `crates/notes-core` | All domain logic, file I/O, atomic writes, conflict detection, symlink-jailed path resolution, undo/redo, Markdown parsing & presentation rules, UTF-8↔UTF-16 range conversion, math typesetting, canvas model/guides/persistence/paste-import, workspace search/quick-open, spaces, bookmarks, settings, session/tabs, link-preview parsing/caching, web-media saving. | Any Qt, CXX-Qt, AppKit, UIKit, Android JNI, `QString`/`QUrl`/`QVariant`, or hardcoded desktop config paths. |
| `crates/notes-ffi` | Strongly-typed UniFFI records, enums, errors, `Arc<Mutex<...>>` objects, and callback interfaces wrapping `notes-core`. | Business logic, direct file manipulation, or platform-specific UI rules. |
| `apps/desktop` | Thin `cxx-qt` bridges forwarding to `notes-core`, `QTextDocument` syntax/layout adapter (`editor_document.cpp`), GPU rendering (`media_image.cpp`, shaders), `QtWebEngineQuick`, desktop window chrome/backdrops/menus/trackpad/watchers, QML views. | Domain algorithms, JSON persistence schemas, conflict rules, path-jail logic, or workspace search/relocation loops. |
| `apps/ios` | Pure UIKit views, `UITextView`/`NSTextStorage` presentation adapter, CoreAnimation/Metal canvas renderer, `WKWebView`, `AVFoundation` media playback, `UIDocumentPickerViewController` security-scoped bookmarks, `NotesStore` state cache. | Markdown parsing, undo history, file-format serialization, snapping math, or reference relocation logic. |
| `apps/android` | Jetpack Compose Material 3 screens, `BasicTextField`/`AnnotatedString` adapter, Compose `Canvas` renderer, Android `WebView`, Media3/ExoPlayer playback, storage/SAF access, `NotesViewModel` `StateFlow` cache. | Same exclusions as iOS. |

---

## 3. Exact extraction inventory (`prototypes/qt-editor` → `crates/notes-core`)

Every file currently in `prototypes/qt-editor/src/` falls into one of three buckets: **Extract to `notes-core`**, **Split (core logic → `notes-core`, Qt adapter stays in `apps/desktop`)**, or **Keep in `apps/desktop`**.

### 3.1 Rust files to extract/split

| Current file | Lines | Extract into `crates/notes-core` | What stays in `apps/desktop/src/` |
| --- | ---: | --- | --- |
| [session.rs](../prototypes/qt-editor/src/session.rs) | 1,671 | `session.rs`: `SavedSession`, `SavedWindow`, `SavedWindowTabs`, `SavedWindowPanels`, serialization/parsing, path validation (`resolve_restorable_session`). Replace `default_session_file_path()` (`:311-354`) with injected `StoragePaths`. | Thin desktop helper resolving OS default `data_dir` (macOS `Application Support`, Windows `APPDATA`, Linux `XDG_DATA_HOME`). |
| [heading_collapse_store.rs](../prototypes/qt-editor/src/heading_collapse_store.rs) | 249 | `heading_collapse.rs`: Entire file (pure Rust, only uses `default_session_file_path`). | Nothing (re-exported through `notes-core`). |
| [bookmarks.rs](../prototypes/qt-editor/src/bookmarks.rs) | 570 | `bookmarks.rs`: `Bookmark`, `BookmarkStore` (load/save/dedupe/relocate/remove_trashed). | Thin `cxx-qt` `BookmarkStore` QObject mapping `QUrl` ↔ `PathBuf` and returning `QVariant`. |
| [spaces.rs](../prototypes/qt-editor/src/spaces.rs) | 1,097 | `spaces.rs`: `SpaceRegistry`, `SpaceEntry`, `SpaceIcon`, `.happynotes` icon/metadata storage, validation, pruning. | Thin `cxx-qt` `SpaceRegistry` QObject. |
| [tab_manager.rs](../prototypes/qt-editor/src/tab_manager.rs) | 2,390 | `tabs.rs`: `WindowTabs`, `TabRecord`, `TabKind`, `NavigationHistory`, open/close/reorder/relocate/trash logic. | Thin `cxx-qt` `TabManager` QObject + macOS haptic call (`tabDragHaptic`). |
| [window_manager.rs](../prototypes/qt-editor/src/window_manager.rs) | 1,684 | Optional/partial: `WindowRegistry` multi-window state (desktop-centric, though iPadOS multi-scene can reuse it). Low priority for mobile. | `cxx-qt` `WindowManager`, native macOS window menu registration. |
| [web_media.rs](../prototypes/qt-editor/src/web_media.rs) | 939 | `web_media.rs` (merge with existing `crates/notes-core/src/web_media.rs`): `MediaFolderMode`, `MediaDestination`, `import_local_file`, `finalize_downloaded_file`, `save_data_uri`, collision-safe `O_EXCL` writer, relative Markdown path builder. | Thin `cxx-qt` `WebMediaStore` QObject. |
| [local_note.rs](../prototypes/qt-editor/src/local_note.rs) | 2,752 | `workspace.rs` & `note_file.rs`: Directory tree scanning, `EntryKind` classification, `parse_file_display_name`, note/canvas/folder creation, `rename_local_item`, `move_local_items`, `duplicate_local_item`, byte-exact note save + `file_contents_match` conflict checks, pure-Rust atomic write (replacing C++ `writeNoteFile` at `:44, 1444`), and workspace-wide closed-canvas reference relocation. | Thin `cxx-qt` `LocalNote` QObject; C++ hooks only for OS-specific `trashLocalPath`, `revealLocalPath`, `copyFileUrlToClipboard`, `noteText` (`QTextDocument`), and snapshot image encoding. |
| [canvas_file.rs](../prototypes/qt-editor/src/canvas_file.rs) | 1,671 | `canvas_store.rs`: `DiskCanvas`, load/save/save_as/conflict check, `snapshot_root` / vault-relative symlink-jailed resolution (`resolve_reference_with_canonical`), `collect_attachments`, `CopiedCards` + cross-workspace `rebase_cards`/import, `GuideSession` state, `snapshot_revision`, `http_url`/`normalize_web_url`. | Thin `cxx-qt` `CanvasFile` QObject, Qt clipboard MIME bridge (`set_canvas_clipboard`), WebEngine init/profile registration, `QImage` snapshot saving. |
| [global_search.rs](../prototypes/qt-editor/src/global_search.rs) | 831 | `search_service.rs`: Workspace walker, `CachedDiskFile` cache, open-tab overlay merging, canvas + note search orchestration. | Thin `cxx-qt` `GlobalSearchController` QObject converting results to `QVariant`. |
| [quick_open.rs](../prototypes/qt-editor/src/quick_open.rs) | 773 | `quick_open_service.rs`: Workspace file discovery & scoring orchestration over `notes_core::quick_open`. | Thin `cxx-qt` `QuickOpenController` QObject. |
| [editor.rs](../prototypes/qt-editor/src/editor.rs) | 7,904 | `editor_session.rs` + `math.rs`: `OccurrenceTracker`, `HeadingCollapseTracker`, `SearchState`, `resolve_media_link` / `resolve_note_link`, `leaf-math` typesetting (`:3587`), UTF-8↔UTF-16 range conversion (`collect_utf16_ranges` `:3420`), edit command dispatch & presentation snapshot generation. | Thin `cxx-qt` `SpanInspector` applying presentation snapshots to `QTextDocument` via `editor_document.cpp` and converting Qt `QColor`/`QVariant`. |
| [file_snapshot.rs](../prototypes/qt-editor/src/file_snapshot.rs) | 177 | Keep snapshot path/hash/symlink-check helpers in `notes-core` (`storage.rs` or `snapshots.rs`). | `QImage` PNG encoding/tEXt metadata I/O stays in `apps/desktop`. |
| [preview_overlay.rs](../prototypes/qt-editor/src/preview_overlay.rs) | 1,104 | Keep in `apps/desktop` (desktop hover-preview timing/geometry state machine). | Stays in `apps/desktop`. |

### 3.2 C++ / ObjC++ files: what to move vs. keep

- **Move logic into `crates/notes-core`:**
  - [general_settings.cpp](../prototypes/qt-editor/src/general_settings.cpp), [appearance_settings.cpp](../prototypes/qt-editor/src/appearance_settings.cpp), [markdown_editor_settings.cpp](../prototypes/qt-editor/src/markdown_editor_settings.cpp) (1,174 lines total): Move the canonical settings structs, defaults, validation, and JSON persistence into `crates/notes-core/src/settings.rs`. Keep thin Qt `QObject` singletons in `apps/desktop` that read/write through Rust so QML bindings stay unchanged.
  - [link_thumbnail.cpp](../prototypes/qt-editor/src/link_thumbnail.cpp) (460 lines): Move URL validation, HTML `<head>` OpenGraph/Twitter metadata extraction, and `.happynotes/link-previews/` symlink-safe cache management into `crates/notes-core/src/link_preview.rs`. Network fetching can use a tiny `HttpFetcher` platform trait (Qt `QNetworkAccessManager` on desktop, `URLSession` on iOS, `HttpURLConnection`/`OkHttp` on Android) to avoid duplicating TLS stacks across mobile binaries.
  - [web_media_drop.cpp](../prototypes/qt-editor/src/web_media_drop.cpp) (878 lines): Move X/Twitter syndication token/JSON parsing and URL/size policy into `crates/notes-core/src/web_media.rs`; keep Qt drag/drop `QQuickItem` + `QNetworkAccessManager` streaming in `apps/desktop`.
  - Atomic writes in [editor_document.cpp](../prototypes/qt-editor/src/editor_document.cpp) (`writeNoteFile`): Replace with pure-Rust atomic write (`write` to sibling temp file in same directory + `sync_all` + `rename`, handling Windows replace semantics) inside `crates/notes-core/src/storage.rs`.
- **Keep strictly in `apps/desktop` (platform/toolkit adapters):**
  - `editor_document.cpp` (`QTextDocument` highlighter, block margins, IME, overscroll filter)
  - `media_image.cpp` + `shaders/` (`RoundedMediaImage` `QSGNode`, `MediaImageStore`, GLSL shaders)
  - `web_engine.cpp` (`QtWebEngineQuick` desktop profile)
  - `workspace_watcher.cpp` (`QFileSystemWatcher`, Qt clipboard, OS trash/reveal)
  - `app_lifecycle.cpp`, `native_blur_region.cpp`, `window_title_bar.cpp`, `window_backdrop.*`, `macos_window_menu.*`, `macos_video_thumbnail.mm`, `media_viewer_scroll.*`, `trackpad_*`

---

## 4. Platform & FFI design specifics for HappyNotes

HappyNotes differs from `MusicPlayer` in four key ways that shape `crates/notes-core` and `crates/notes-ffi`:

### 4.1 Injected `StoragePaths` & sandboxed mobile storage
Never read `HOME` / `APPDATA` / `XDG_DATA_HOME` inside `notes-core`. Follow `MusicPlayer`'s `StoragePaths` pattern:
- Desktop passes OS app-data directory (`~/Library/Application Support/Notes`, etc.).
- iOS passes `FileManager.default.urls(for: .applicationSupportDirectory, ...)` and restores user-chosen Space folders via security-scoped bookmarks (`BookmarkManager`, identical to `MusicPlayer/apps/ios/Sources/Core/BookmarkManager.swift`).
- Android passes `application.filesDir` (and bridges Space folders via app-scoped storage or SAF sync/document provider).

### 4.2 Command-driven updates + revision counters (no 10 Hz timer)
Unlike audio playback, notes and canvases do not tick continuously.
- Every state domain on `NotesController` exposes a monotonic `u64` revision (`spaces_revision`, `workspace_revision`, `bookmarks_revision`, `settings_revision`, and per-session `document_revision` / `canvas_revision`).
- Synchronous mutations return an updated lightweight summary/delta directly.
- Long-running or external events (workspace global search, file watcher notifications, async link preview fetch) use UniFFI `callback_interface` (or `async` UniFFI functions) so UIKit (`NotesStore`) and Compose (`NotesViewModel`) refresh only the slices whose revision changed.

### 4.3 UTF-16 presentation boundary for live Markdown editing
Qt (`QTextDocument`), UIKit (`UITextView` / `NSTextStorage` / `NSRange`), and Android (`CharSequence` / Compose `AnnotatedString`) **all index text in UTF-16 code units**.
- Keep `notes-core` strictly UTF-8 internally for parsing, byte ranges, and file I/O.
- Provide a single, battle-tested UTF-8 ↔ UTF-16 conversion layer in `notes-core::editor_session` so all three frontends receive ready-to-apply `Utf16Range { start: u32, end: u32 }` spans, revealed/collapsed markers, media/table/math replacement anchors, and logical caret mappings—zero duplicated surrogate-pair math in C++, Swift, or Kotlin.
- Verify `leaf-math` cross-compiles cleanly to `aarch64-apple-ios`, `aarch64-apple-ios-sim`, and `aarch64-linux-android` before committing to it in `notes-core`; if it outputs raw glyphs/paths or RGBA bitmaps, expose a platform-neutral `MathRenderDto` (PNG bytes or vector paths + baseline metrics) through `notes-ffi`.

### 4.4 Canvas architecture across 3 native renderers
- **`notes-core` + `notes-ffi` own:** `CanvasSession` (load/save/conflict, undo/redo, card CRUD, folder grouping, snapping/alignment/spacing guide sessions, marquee hit-testing math, reading-order attachment list, cross-workspace paste/import, workspace-wide reference relocation).
- **Each native frontend owns rendering & gestures:**
  - **Desktop (`apps/desktop`):** Existing Qt Quick Scene Graph (`CanvasTabView.qml`, `RoundedMediaImage`, Markdown capture LOD, `QtWebEngineQuick`).
  - **iOS (`apps/ios`):** UIKit `UIScrollView` / CoreAnimation / Metal canvas + `UIPinchGestureRecognizer` / `UIPanGestureRecognizer` + `WKWebView` for web cards.
  - **Android (`apps/android`):** Jetpack Compose `Canvas` / `graphicsLayer` + `detectTransformGestures` + Android `WebView` for web cards.
- **Note:** Keeping `QtWebEngineQuick` isolated inside `apps/desktop` eliminates the desktop-only blocker for iOS and Android.

### 4.5 UniFFI configuration (`crates/notes-ffi`)
Match `MusicPlayer/crates/music-ffi`:
- `uniffi = "0.33"` with proc-macro scaffolding (`uniffi::setup_scaffolding!()`), no `.udl` files needed.
- `crates/notes-ffi/uniffi.toml`:
  ```toml
  [bindings.swift]
  module_name = "NotesFFI"
  ffi_module_name = "NotesFFIInternal"
  ffi_module_filename = "notes_ffiFFI"

  [bindings.kotlin]
  package_name = "org.happynotes.ffi"
  cdylib_name = "notes_ffi"
  ```
- Scripts `scripts/build-ffi-apple.sh` and `scripts/build-ffi-android.sh` mirror `MusicPlayer/scripts/build-ffi-*.sh`, targeting `apps/ios/Sources/Generated/NotesFFI.swift`, `apps/ios/Frameworks/NotesFFI.xcframework`, `apps/android/app/src/main/java/org/happynotes/ffi/`, and `apps/android/app/src/main/jniLibs/`.

---

## 5. Sequenced implementation phases

Keep the desktop Qt app compiling and passing tests after **every** phase (incremental strangler migration—never break desktop while decoupling).

### Phase 1 — Workspace restructure & FFI skeleton
1. Move `prototypes/qt-editor/` → `apps/desktop/` (update `Cargo.toml`, `docs/`, `README.md`, and any relative paths in `build.rs` / `.qmlls.ini`).
2. Add `crates/notes-ffi/` (minimal smoke-test `NotesController::version()` + `uniffi-bindgen`) and `scripts/build-ffi-apple.sh` + `scripts/build-ffi-android.sh`.
3. Update [docs/architecture.md](architecture.md) and [docs/milestones.md](milestones.md) to reflect the new 2-crate + 3-app architecture.
4. **Exit check:** `cargo test` runs core + FFI without Qt; `cargo build -p notes-qt-editor` (or renamed `notes-desktop`) builds cleanly; `./scripts/build-ffi-apple.sh --sim-only` generates `NotesFFI.swift` and `NotesFFI.xcframework`.

### Phase 2A — Core storage, workspace, media, and canvas backend extraction *(do before Canvas M2/M3 gaps)*
1. Add `crates/notes-core/src/storage.rs` (`StoragePaths`, pure-Rust `write_file_atomically`, `file_contents_match`) and remove C++ `writeNoteFile` calls from `local_note.rs`.
2. Extract into `crates/notes-core`:
   - `workspace.rs` & `note_file.rs` (from `local_note.rs`)
   - `web_media.rs` (merge `apps/desktop/src/web_media.rs` into `crates/notes-core/src/web_media.rs`)
   - `canvas_store.rs` (from `canvas_file.rs`)
   - `search_service.rs` & `quick_open_service.rs` (from `global_search.rs`, `quick_open.rs`)
3. Refactor `apps/desktop/src/{local_note,canvas_file,web_media,global_search,quick_open}.rs` into thin `cxx-qt` wrappers.
4. **Exit check:** All workspace, canvas disk I/O, conflict, media import, and search tests run headlessly via `cargo test -p notes-core`. Desktop app builds and behaves identically.
5. *(Recommended pause point)* Implement remaining **Canvas Milestone 2 gaps** ([canvas-milestone-2-gaps.md](canvas-milestone-2-gaps.md)) directly in `notes-core` (`workspace.rs`, `canvas_store.rs`, `link_preview.rs`) so they are immediately available to Desktop, iOS, and Android with zero throwaway code.

### Phase 2B — Remaining app services extraction
1. Extract `session.rs`, `heading_collapse.rs`, `bookmarks.rs`, `spaces.rs`, `tabs.rs` into `crates/notes-core`, all parameterized by `StoragePaths`.
2. Extract `settings.rs` (from `general_settings.cpp`, `appearance_settings.cpp`, `markdown_editor_settings.cpp`) and `link_preview.rs` (from `link_thumbnail.cpp`, with `HttpFetcher` trait).
3. Introduce `NotesController` in `crates/notes-core/src/controller.rs` tying together `StoragePaths`, `Spaces`, `Workspace`, `Bookmarks`, `Settings`, `SearchService`, `QuickOpenService`, and active `NoteSession` / `CanvasSession` handles.

### Phase 3 — Editor presentation & math decoupling (`editor.rs`)
1. Move `leaf-math` into `crates/notes-core/Cargo.toml` and verify cross-compilation for `aarch64-apple-ios` and `aarch64-linux-android`.
2. Extract `EditorSession` from the 7,904-line `apps/desktop/src/editor.rs` into `crates/notes-core/src/editor_session.rs` (`OccurrenceTracker`, `HeadingCollapseTracker`, `SearchState`, media/link resolution, edit transactions, UTF-16 presentation snapshot DTOs).
3. Slim `apps/desktop/src/editor.rs` down to applying `EditorPresentation` onto `QTextDocument` via `editor_document.cpp`.

### Phase 4 — Complete `crates/notes-ffi` UniFFI surface
1. Expose `NotesController`, `NoteSession`, `CanvasSession`, and strongly-typed DTOs (`SpaceDto`, `FileEntryDto`, `BookmarkDto`, `SearchResponseDto`, `EditorPresentationDto`, `CanvasStateDto`, `CanvasGuideResultDto`, `SettingsDto`) via `crates/notes-ffi`.
2. Add Rust integration tests in `crates/notes-ffi` verifying round-trip workflows (open space → create/edit/save note → search → create/edit/relink canvas → rename file updates closed canvas).
3. Verify both `./scripts/build-ffi-apple.sh` and `./scripts/build-ffi-android.sh` succeed end-to-end.

### Phase 5 — Native mobile shells (`apps/ios` & `apps/android`)
1. **iOS (`apps/ios`):** Scaffold pure UIKit Xcode project, `BookmarkManager`, revision-cached `NotesStore`, Space/file browser, search, `UITextView` live Markdown editor, then UIKit infinite canvas + `WKWebView`.
2. **Android (`apps/android`):** Scaffold Jetpack Compose Material 3 Gradle project, storage/SAF bridge, `NotesViewModel` (`StateFlow`), Space/file browser, search, Compose `BasicTextField` live Markdown editor, then Compose infinite canvas + Android `WebView`.

---

## 6. Verification checklist for agents working on any phase

- [ ] `cargo test` (default members: `notes-core` + `notes-ffi`) passes without Qt installed.
- [ ] `cargo build -p notes-qt-editor` (or `notes-desktop` after rename) succeeds.
- [ ] Zero `cxx_qt`, `cxx_qt_lib`, or `Q*` imports exist anywhere under `crates/`.
- [ ] Zero hardcoded desktop paths (`HOME`, `APPDATA`, `XDG_*`) exist inside `crates/notes-core` (all storage roots injected via `StoragePaths`).
- [ ] `/opt/homebrew/bin/qmllint` introduces zero new warnings on any touched QML files.
- [ ] When `crates/notes-ffi` changes, regenerate bindings with `./scripts/build-ffi-apple.sh` / `./scripts/build-ffi-android.sh` and verify Swift/Kotlin compilation.
