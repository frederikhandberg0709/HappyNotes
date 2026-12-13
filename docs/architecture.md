# Cross-platform notes app architecture

Build an open-source, local-first notes and infinite canvas app for Linux, macOS, Windows, iOS, and Android. The UI is native on every platform—no Electron or cross-platform WebView shell—backed by one pure-Rust core. Development and release channels follow a zero-spend budget. Public iOS distribution depends on a publishing arrangement that covers Apple's membership fee or qualifies for a waiver.

## 2-crate + 3-app architecture

HappyNotes uses a two-crate Rust workspace paired with three native app shells:

```text
crates/
  notes-core/     Pure-Rust backend (zero UI toolkit or platform-shell dependencies)
  notes-ffi/      Thin UniFFI 0.33 facade generating Swift and Kotlin bindings
apps/
  desktop/        Linux, macOS, and Windows app (Qt Quick / QML + cxx-qt -> notes-core)
  ios/            Native UIKit app (Swift -> NotesFFI.xcframework)
  android/        Native Jetpack Compose Material 3 app (Kotlin -> libnotes_ffi.so)
```

- **Desktop (`apps/desktop`)** links directly to `crates/notes-core` via thin `cxx-qt` bridges—no UniFFI overhead is needed on desktop.
- **iOS (`apps/ios`)** and **Android (`apps/android`)** call into `crates/notes-core` through `crates/notes-ffi`, built with `scripts/build-ffi-apple.sh` and `scripts/build-ffi-android.sh`.
- **Workspace default members** are `crates/notes-core` and `crates/notes-ffi`, so `cargo test` and mobile FFI builds run without Qt installed. Build and test desktop explicitly with `-p notes-desktop` (or `--workspace`).

See [backend-decoupling-plan.md](backend-decoupling-plan.md) for the full extraction inventory, FFI surface design, and phased migration plan.

## Component responsibilities

The Rust backend is an in-process library that owns application rules and authoritative state. It exposes toolkit-independent commands, revision counters, and state snapshots for documents, workspaces, canvases, search, bookmarks, spaces, and settings. All storage roots are injected via `StoragePaths` so `notes-core` runs identically in desktop folders, iOS security-scoped containers, Android app storage, and headless tests.

| Component | Responsibilities |
| --- | --- |
| `crates/notes-core` | Owns Markdown source, document revisions, edit transactions, undo/redo, parsing, reveal/collapse presentation rules, UTF-8↔UTF-16 range conversion, math typesetting, canvas model/guides/persistence, workspace file I/O, atomic writes, conflict detection, search, quick open, spaces, bookmarks, settings, session/tabs, link previews, and web media import. |
| `crates/notes-ffi` | Thin UniFFI 0.33 wrapper exposing strongly-typed DTOs, enums, errors, `Arc<Mutex<...>>` handles, and callback interfaces for Swift and Kotlin. Contains zero business logic. |
| `apps/desktop` | Thin `cxx-qt` bridges forwarding to `notes-core`, `QTextDocument` syntax/layout adapter, Qt Quick Scene Graph GPU rendering/shaders, `QtWebEngineQuick` web cards, desktop window chrome/backdrops/menus/trackpad/watchers, and QML views. |
| `apps/ios` | Native UIKit views, `UITextView`/`NSTextStorage` presentation adapter, CoreAnimation/Metal infinite canvas, `WKWebView` web cards, `AVFoundation` media playback, security-scoped folder bookmarks, and revision-cached `NotesStore`. |
| `apps/android` | Native Jetpack Compose Material 3 UI, `BasicTextField`/`AnnotatedString` presentation adapter, Compose `Canvas` renderer, Android `WebView` web cards, Media3/ExoPlayer playback, SAF/storage bridge, and revision-cached `NotesViewModel`. |

## Live Markdown editing

The original Markdown is the persisted document. A rendering pass styles or collapses markers and displays rich blocks. A user edit maps to a transaction on the original source, and the resulting document revision feeds the renderer and autosave. Caret movement updates presentation independently of document editing.

In a line containing both bold and italic spans, entering the bold span reveals its delimiters while the italic span stays formatted; leaving the bold span hides its delimiters again. Nested spans, links, lists, tables, media, code blocks, and math each have explicit activation rules in `notes-core`.

- `pulldown-cmark` supplies Markdown events and UTF-8 source byte ranges, augmented in `notes-core` for wiki links, embeds, highlights, tables, lists, and math.
- `notes-core` remains strictly UTF-8 internally for parsing, byte ranges, and disk I/O, and provides a single UTF-8 ↔ UTF-16 presentation boundary because Qt (`QTextDocument`), UIKit (`UITextView`/`NSRange`), and Android (`CharSequence`/`AnnotatedString`) all index text in UTF-16 code units.
- Composition text stays in the platform editor until the input method commits it, preserving the logical source caret across reveal transitions.
- One document history covers committed typing and structural edits. Reveal or collapse creates no edit, undo entry, or save. Opening and saving an unchanged note preserves its bytes verbatim.

## iOS storage access and file coordination

On iOS and iPadOS, `notes-core` continues to perform synchronous plain-path filesystem I/O with zero Apple-specific callbacks or FFI hooks. All platform storage mediation lives at the Swift boundary in `apps/ios/Sources/Storage`:

- **Security-scoped bookmarks (`BookmarkManager`)** persist bookmark blobs keyed by the canonical Space root path Rust stores, resolve stale bookmarks automatically, and wrap every FFI call touching a Space in balanced `startAccessingSecurityScopedResource()` / `stopAccessingSecurityScopedResource()` scopes.
- **File coordination in Swift (`FileCoordinatorHelper`)** wraps Space FFI reads, writes, renames, moves, and deletions in `NSFileCoordinator(filePresenter:)` on `NotesStore`'s serial background FFI queue. Coordinating in Swift around FFI calls (rather than adding an FFI callback hook into `notes-core` or restricting supported locations) avoids lock inversion between `NotesController`'s Rust `Mutex` and `NSFileCoordinator`/`NSFilePresenter`, keeps `notes-core` platform-independent, and supports iCloud Drive, On My iPhone/iPad, and third-party File Providers (including automatic placeholder download/materialization).
- **External change detection (`WorkspaceMonitor`)** registers an `NSFilePresenter` on the active Space root (passed to `NSFileCoordinator(filePresenter:)` to suppress self-echoes and paused on scene backgrounding) paired with a `DispatchSourceFileSystemObject` watcher on the active directory for immediate updates on local writes.

## iOS live Markdown hidden syntax (TextKit 1)

`NoteEditorViewController` explicitly uses **TextKit 1** (`MarkdownTextStorage` → `NSLayoutManager` with `MarkdownLayoutManagerDelegate` → `NSTextContainer` → `UITextView(frame:textContainer:)`) rather than TextKit 2:

- **Zero-width hidden glyphs with 1:1 UTF-16 indices:** `MarkdownTextStorage` always holds the exact unmodified Markdown source from `NoteSession`. Ranges in `MarkdownFormattingDto.hidden` (and `collapsed_ranges`) receive `.happyNotesHiddenSyntax`; `MarkdownLayoutManagerDelegate` replaces their glyphs with invalid glyphs marked `.controlCharacter` and answers `.zeroAdvancement` for them, so even long hidden link destinations occupy `0.0pt` while every UTF-16 offset remains identical between UIKit and Rust. TextKit 2 lacks a glyph-substitution hook (`NSTextContentStorageDelegate` operates only at paragraph granularity, and tiny-font workarounds leave nonzero horizontal advance that breaks caret rects and hit-testing).
- **Targeted glyph invalidation:** `MarkdownPresentationApplier` tracks the active hidden ranges and calls `invalidateGlyphs(forCharacterRange:)` + `invalidateLayout(forCharacterRange:)` on the symmetric difference whenever the caret enters or leaves a formatted span.
- **Line breaks stay real:** hidden ranges never null out `\n`/`\r`, and the delegate keeps their paragraph/line-break actions, so every hidden source line remains its own line fragment. (Plain `.null` glyphs are not used for hiding: the typesetter hangs `.null` glyphs that begin a line onto the previous line, merging hidden block lines upward.)
- **IME composition safety:** presentation updates are deferred whenever `textView.markedTextRange != nil`, never mutating attributes or characters inside active composition; committed text syncs back to `NoteSession` as soon as `markedTextRange` clears.

## iOS rich blocks (tables, code, math, media)

Rendered blocks sit over their own hidden Markdown source, so the text storage still holds the exact source and every UTF-16 offset stays shared with Rust:

- **Space is reserved with line fragment heights.** `MarkdownPresentationApplier` tags block source lines with `.happyNotesLineHeight` (exact height: table rows split `TableBlockFormatDto.renderedHeight`, inactive media/display math use `MediaBlockFormatDto` margins + `reservedHeight`, collapsed sections use 0) or `.happyNotesLineTopInset` / `.happyNotesLineBottomInset` (code block header, revealed media and math previews). `MarkdownLayoutManagerDelegate.layoutManager(_:shouldSetLineFragmentRect:…)` applies them. Inline math keeps its first source character as a transparent glyph kerned to the formula's width and grows the line by the formula's ascent/descent.
- **Overlays are positioned from TextKit 1 line fragments.** `NoteBlockOverlayLayer` places `RenderedTableView` grids, `InlineMediaView` previews, typeset math, code block headers, and heading collapse chevrons in the text view's content coordinates, and reports measured table and media heights back to Rust through `PresentationRequestDto.tableHeights` / `mediaHeights`. Media is sized with `compute_media_layout` (`notes-core`), the same rules desktop uses.
- **Chrome behind text is drawn by `MarkdownLayoutManager.drawBackground`** (code cards, Reading blockquote bars and rules), so it never covers the caret or selection.
- **Math** is drawn from Rust's SVG by `MathSVGRenderer`, which handles the fixed vocabulary `leaf-math` emits (`path`, `rect`, `line`, fallback `text`) with Core Graphics, keeping formulas vector-sharp without a WebView. **Table cells** render Rust's closed inline-HTML subset with `TableCellHTMLRenderer` rather than WebKit's HTML importer.
- **Edits always go through Rust.** Table cells edit in place and send `setTableCell` per change; a whole cell-editing session is one undo step. Find & Replace runs in `NoteSession` (`UIFindInteraction` with a custom `NoteFindSession`), and Swift re-syncs the text storage from `source()` with one undo step after a replacement.

See [responsibilities.md](responsibilities.md) for interface boundaries, [milestones.md](milestones.md) for exit criteria, and [backend-decoupling-plan.md](backend-decoupling-plan.md) for the decoupling roadmap.
