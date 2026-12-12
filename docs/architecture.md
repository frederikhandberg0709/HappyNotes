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

See [responsibilities.md](responsibilities.md) for interface boundaries, [milestones.md](milestones.md) for exit criteria, and [backend-decoupling-plan.md](backend-decoupling-plan.md) for the decoupling roadmap.
