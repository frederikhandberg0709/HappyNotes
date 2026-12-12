# Infinite canvas — Milestone 2 gap-fixing guide for agents

This document gives implementation context for closing the remaining gaps in **Milestone 2 (Card fidelity and asset lifecycle)** from [infinite-canvas-milestones.md](infinite-canvas-milestones.md).

> **Milestone 2 exit criteria ([infinite-canvas-milestones.md](infinite-canvas-milestones.md)):**
> Verify each native card type (`text`, `image`, `video`, `markdown`, `link`, `web`, `folder`) renders and round-trips cleanly. Verify that missing or moved assets are recoverable and that a failed import leaves the board usable. Gate network-backed previews behind explicit user actions.

Read [AGENT.md](AGENT.md) (UI design, tooltips, backward compatibility) and [responsibilities.md](responsibilities.md) (Rust vs. Qt boundary) before making changes.

---

## No backward compatibility required

Per [AGENT.md](AGENT.md), **support for previous canvas implementations (including the old AppKit notes app) is not required.** Do **not** spend effort maintaining or designing around:

- Legacy AppKit `.canvas.json` boards or unknown AppKit object payloads
- CoreGraphics `[x, y]` coordinate arrays
- Legacy AppKit `"text"` `content` styled-text runs (text cards use `markdown` + card appearance fields)
- Legacy AppKit `"note"` card types (file-backed notes use `"markdown"`)

Target only the current native card types: `text`, `image`, `video`, `markdown`, `link`, `web`, and `folder`. You may change the `.canvas.json` schema or clean up legacy AppKit compatibility paths if they get in the way.

## Architecture & invariants to preserve

Every fix below must preserve these existing contracts:

- **Ownership boundary:** `crates/notes-core/src/canvas.rs` owns the toolkit-independent `Board`, `Card`, geometry validation, and snapshot-based undo/redo (`HISTORY_LIMIT = 50`). `prototypes/qt-editor/src/canvas_file.rs` is the CXX-Qt bridge (`CanvasFile`) owning disk I/O, `DiskCanvas`, conflict checks, reference resolution, and clipboard serialization. `prototypes/qt-editor/qml/CanvasTabView.qml` owns viewport rendering, transient interaction state, and dialogs.
- **Byte-exact preservation & conflict detection:** `CanvasFileRust::save_to` ([canvas_file.rs:370-393](../prototypes/qt-editor/src/canvas_file.rs#L370-L393)) compares on-disk bytes against `DiskCanvas::bytes` (`file_contents_match`). An unchanged same-file save is a no-op; an unchanged Save As writes the original bytes verbatim; a modified save uses `write_file_atomically` ([local_note.rs:1443](../prototypes/qt-editor/src/local_note.rs#L1443)). Never bypass this conflict check.
- **Path jail / symlink safety:** `relativePath` values are POSIX-style vault-relative paths (`/` separator). `resolve_reference_with_canonical` ([canvas_file.rs:1427-1443](../prototypes/qt-editor/src/canvas_file.rs#L1427-L1443)) rejects `..`, absolute/prefix components, and symlinks whose canonical target escapes `canonical_root`. Cache directories (`.happynotes/snapshots`, `.happynotes/link-previews`, `.happynotes/web-previews`) also check `symlink_metadata` before writing.
- **Reference root rule:** `snapshot_root(path, workspace)` ([file_snapshot.rs:129-136](../prototypes/qt-editor/src/file_snapshot.rs#L129-L136)) uses the open workspace folder when the canvas's canonical parent is inside it, and falls back to the canvas's own parent directory otherwise.
- **Undo semantics:**
  - User-initiated document edits (inserting, moving, resizing, relinking a missing card) must go through `CanvasDocument::edit(...)` ([canvas.rs:984-997](../crates/notes-core/src/canvas.rs#L984-L997)) so they create one undo entry and update `is_modified()`.
  - Automatic filesystem relocations (`replace_reference`, `replace_reference_prefix` at [canvas.rs:619-682](../crates/notes-core/src/canvas.rs#L619-L682)) intentionally mutate `board.objects`, `undo`, and `redo` *in place* without pushing an undo entry, so undoing earlier edits cannot revive dead paths.
- **Verification commands:**
  - Rust unit tests: `cargo test -p notes-core -- canvas`
  - Qt app build: `cd prototypes/qt-editor && cargo build`
  - QML lint (macOS Homebrew Qt): `/opt/homebrew/bin/qmllint prototypes/qt-editor/qml/CanvasTabView.qml` (baseline has 33 pre-existing warnings; introduce zero new warnings).

---

## Gap 1: Workspace file moves/renames break closed `.canvas.json` files

### Problem
When a user renames or moves a file or folder in the workspace, only **currently open** canvas tabs update their `relativePath` fields. Any **closed** `.canvas.json` file in the workspace keeps stale paths and shows missing cards the next time it is opened.

### Current implementation
- **Disk move/rename:** `LocalNote::rename_item` ([local_note.rs:533-570](../prototypes/qt-editor/src/local_note.rs#L533-L570)) and `LocalNote::move_items` ([local_note.rs:572-631](../prototypes/qt-editor/src/local_note.rs#L572-L631)) only rename/move items on disk (`rename_local_item` at `:1704`, `move_local_items` at `:1788`). Neither scans `.canvas.json` files.
- **Open-tab update:** `EditorWindow.applyItemRelocation(oldUrl, newUrl, newName, isDir)` ([EditorWindow.qml:1972-2010](../prototypes/qt-editor/qml/EditorWindow.qml#L1972-L2010)) iterates only over `tabViews` in the current window (`:2005-2009`), calling `view.relocateReference(oldUrl, newUrl, !!isDir)`, and broadcasts to other open windows via `itemRenamedGlobally` / `itemsMovedGlobally` ([Main.qml:705-720](../prototypes/qt-editor/qml/Main.qml#L705-L720)).
- **In-canvas rename:** Renaming a file-backed card directly on a canvas runs `CanvasFile::rename_card` ([canvas_file.rs:981-1077](../prototypes/qt-editor/src/canvas_file.rs#L981-L1077)), updates its own `CanvasDocument`, and emits `itemRenamed` → `EditorWindow.handleCanvasItemRenamed` ([EditorWindow.qml:2020-2025](../prototypes/qt-editor/qml/EditorWindow.qml#L2020-L2025)), which again only updates open tabs.
- **Core rewriter already exists:** `CanvasDocument::replace_reference` and `replace_reference_prefix` ([canvas.rs:619-682](../crates/notes-core/src/canvas.rs#L619-L682)) already handle exact file and folder-prefix rewrites.

### What to implement
1. **Add a workspace-wide closed-canvas rewriter in Rust** (e.g., a helper in `prototypes/qt-editor/src/canvas_file.rs` exposed via `LocalNote` or `CanvasFile`, taking `workspace_url`, a list of `{ oldUrl, newUrl, isDir }` relocations, and `skip_canvas_urls` for currently open canvas tabs across all windows):
   - Canonicalize `workspace_root`. Compute `(old_rel, new_rel)` relative to `workspace_root` (POSIX `/` separators). If either path is outside `workspace_root`, skip that relocation.
   - Walk `workspace_root` recursively to find `.canvas.json` files (`classify_file_kind(path) == EntryKind::Canvas`):
     - Skip symlinks (`symlink_metadata` check) and hidden/internal directories (`.happynotes`, `.git`, etc.; match the directory-skip rules used in [global_search.rs](../prototypes/qt-editor/src/global_search.rs)).
     - Skip any canvas whose canonical path matches an entry in `skip_canvas_urls`.
   - For each closed `.canvas.json`:
     - Read bytes and parse via `CanvasDocument::read(&bytes)`. If reading or parsing fails (corrupt JSON, newer schema version), log/skip gracefully—never fail the user's file rename/move.
     - Apply `replace_reference_prefix(&old_rel, &new_rel)` (for `is_dir`) or `replace_reference(&old_rel, &new_rel)` (for files).
     - **Only write back if at least one reference actually changed**, using `document.encode()?` and `write_file_atomically(&path, &encoded)`. Unchanged boards must never be rewritten (preserves original bytes and mtimes).
2. **Coordinate cleanly with open tabs across all windows (critical):**
   - Collect the file URLs of all open canvas tabs across **all** windows (from `Main.qml` / `EditorWindow.qml`) and pass them as `skip_canvas_urls`.
   - Why: if a canvas is open and *dirty*, rewriting it on disk behind `CanvasFile`'s back will trip `DocumentDiskMonitor` into `Conflict` state (`diskChanged() == true`). Even if it is open and *clean*, updating it in-memory via `view.relocateReference(...)` keeps its undo history intact rather than triggering a full `reloadFromDisk()` that wipes undo/redo.
   - Wire the rewriter into all three relocation entry points:
     - Sidebar rename (`EditorWindow.qml` rename handler → `applyItemRenamed`),
     - Sidebar move (`EditorWindow.moveSidebarItems`, [EditorWindow.qml:2040-2068](../prototypes/qt-editor/qml/EditorWindow.qml#L2040-L2068)),
     - Canvas card file rename (`EditorWindow.handleCanvasItemRenamed`, [EditorWindow.qml:2020-2025](../prototypes/qt-editor/qml/EditorWindow.qml#L2020-L2025)).
3. **Edge case — moving a canvas itself alongside or inside a moved folder:**
   - Because canvases inside the open workspace resolve `relativePath` against the **workspace root** (not the canvas's own folder), moving a `.canvas.json` file to a different folder inside the same workspace does *not* change its `relativePath`s. Only moving/renaming the *referenced target* changes `relativePath`s.
   - If a folder containing *both* a closed `.canvas.json` and referenced assets is moved/renamed, walking `workspace_root` *after* the filesystem move finds the `.canvas.json` at its new path and updates its references using `old_dir -> new_dir`.
4. **Optional stretch (confirm scope): Markdown links inside `"text"` cards:**
   - `CanvasFileRust::collect_attachments` ([canvas_file.rs:396-444](../prototypes/qt-editor/src/canvas_file.rs#L396-L444)) scans Markdown embeds inside `"text"` cards via `attachments.add_markdown`. Currently neither regular `.md` notes nor canvas `"text"` cards rewrite inline Markdown links on workspace move/rename; if link rewriting is added for notes later, keep canvas `"text"` cards aligned.

### Tests to add
- Headless Rust test: create temp workspace with 2 closed `.canvas.json` files (one referencing `media/a.png` and `docs/note.md`, one unrelated, plus one corrupt `.canvas.json` and one symlink), rename `media/a.png` → `media/b.png` and move `docs/` → `archive/docs/`. Assert:
  - Referenced closed canvas has updated `relativePath`s.
  - Unrelated canvas bytes are byte-for-byte untouched.
  - Skipped open canvas is untouched on disk.
  - Corrupt file / escaping symlink does not abort the rewrite.

---

## Gap 2: Missing & moved asset recovery (Relink UI)

### Problem
When a referenced file is missing (deleted, moved externally, or moved while the canvas was closed), the card stays in `.canvas.json` and displays `"Missing file"`, and `AttachmentsPanel` lists it as missing—but the user has **no way to locate or relink the file** without editing raw JSON.

### Current implementation
- **Presentation:** `card_presentation` ([canvas_file.rs:553-600](../prototypes/qt-editor/src/canvas_file.rs#L553-L600)) sets `"reference": rel` and `"referenceUrl": ""` when `resolve_reference` returns `None`.
- **Card UI:**
  - Missing `image` / `video` cards show `"Missing file"` in `cardDetailsArea` ([CanvasTabView.qml:3465-3466](../prototypes/qt-editor/qml/CanvasTabView.qml#L3465-L3466)).
  - Missing `markdown` cards set `markdownCapture.missingKey = key` ([CanvasTabView.qml:4054-4058](../prototypes/qt-editor/qml/CanvasTabView.qml#L4054-L4058)) and show `"Missing file"` in the fallback `Text` ([CanvasTabView.qml:3295-3317](../prototypes/qt-editor/qml/CanvasTabView.qml#L3295-L3317)). Double-clicking a missing Markdown card shows a `fileError` dialog ([CanvasTabView.qml:2847-2850](../prototypes/qt-editor/qml/CanvasTabView.qml#L2847-L2850)).
- **Card context menu:** `cardMenu` ([CanvasTabView.qml:4992-5068](../prototypes/qt-editor/qml/CanvasTabView.qml#L4992-L5068)) has no relink/locate item.
- **Attachments panel:** `AttachmentsPanel.qml` ([AttachmentsPanel.qml:391-455](../prototypes/qt-editor/qml/AttachmentsPanel.qml#L391-L455)) lists missing canvas attachments with `cardId` (clicking jumps to the card), but `itemContextMenu` has no relink action.

### What to implement
1. **Rust core (`crates/notes-core/src/canvas.rs`):**
   - Add `pub fn relink_card(&mut self, id: Uuid, relative_path: &str) -> bool`:
     - Uses `self.edit(...)` so the relink is **undoable** as a single action.
     - Rejects empty `relative_path`, non-file card kinds (`!matches!(card.kind.as_str(), "image" | "video" | "markdown")`), or no-op changes.
     - Updates `card.fields.insert("relativePath", json!(relative_path))`.
2. **Qt bridge (`prototypes/qt-editor/src/canvas_file.rs`):**
   - Expose `#[qinvokable] fn relink_card(mut self: Pin<&mut Self>, id: &QString, file_url: &QUrl) -> QVariant`:
     - Validate `id` and card kind.
     - Resolve `file_url` via `local_path` + `fs::canonicalize`, ensure `is_file()`, and validate `classify_file_kind(&path)` matches the card's kind (`image`, `video`, or `markdown`).
     - Compute `relative_reference(&path, &canonical_root)`.
     - **If the file is outside `canonical_root`:** either return a clear typed indicator/error or coordinate with Gap 4A (import external image/video via `WebMediaStore::import_local_file` before calling `relink_card`, and handle external `.md` consistently with Gap 4A).
     - Return `{ changed: true, relativePath, referenceUrl }` or `{ error }`.
3. **QML UI (`CanvasTabView.qml` and `AttachmentsPanel.qml`):**
   - Add `relinkCardId` state and a `relinkDialog` (or reuse `referenceDialog` with a mode property) in [CanvasTabView.qml:5268-5272](../prototypes/qt-editor/qml/CanvasTabView.qml#L5268-L5272), pre-selecting `file.referenceFolder()` and appropriate `nameFilters` for the card's kind (`image`, `video`, `markdown`).
   - Add `"Locate File…"` to `cardMenuItems` ([CanvasTabView.qml:4992-5061](../prototypes/qt-editor/qml/CanvasTabView.qml#L4992-L5061)) whenever `card && !!card.reference && !card.referenceUrl` (also add it to `memberMenu` at `:5145-5185` for missing cards inside folders!).
   - Optional UX polish (keep minimalistic per [AGENT.md](AGENT.md)): activating (double-clicking) a missing file card can either open `"Locate File…"` directly or keep `"Locate File…"` in the context menu + a subtle action on the missing card/error prompt.
   - On successful relink: call `refreshCards()`, `refreshAttachments()`, and `snapshotRequested()` (if saved/autosaved). Verify that `markdownCapture` recovers immediately: because `cardItem.referenceUrl` is part of `markdownCapture.key` ([CanvasTabView.qml:3967-3971](../prototypes/qt-editor/qml/CanvasTabView.qml#L3967-L3971)), changing `referenceUrl` from `""` to the resolved URL automatically invalidates `missingKey`/`failedKey` and triggers a fresh capture.
   - Optionally expose `"Locate File…"` in `AttachmentsPanel.qml` (`itemContextMenu`, when `panel.canvasDocument && targetItem.isMissing`), emitting a signal handled by `EditorWindow.qml` → `activeTabView.promptRelinkCard(cardId)`.

### Tests to add
- Rust `notes-core` test: `relink_card` updates `relativePath`, is undoable/redoable, rejects non-file cards, and preserves other card fields (`rotation`, `fileId`, etc.).
- Rust `canvas_file` test: rejects mismatched file kind (e.g., linking `.md` onto an `image` card) and files escaping `canonical_root`.

---

## Gap 3: Gate all network-backed previews behind explicit user actions

### Problem
Milestone 2 requires: **"Gate network-backed previews behind explicit user actions."** Two paths currently issue automatic network requests when a canvas is opened:

1. **`CanvasWebCard` auto-loads every web card on board open:**
   - [CanvasTabView.qml:3907](../prototypes/qt-editor/qml/CanvasTabView.qml#L3907):
     ```qml
     active: cardItem.webCard && !root.snapshotMode && !!cardItem.modelData.webUrl
     ```
   - `CanvasWebCard.qml` ([CanvasWebCard.qml:257-262](../prototypes/qt-editor/qml/CanvasWebCard.qml#L257-L262)) immediately creates a `WebEngineView` with `url: root.storedUrl`, loading live remote webpages over the network with zero user action (and consuming Chromium renderer processes even for offscreen cards).
2. **`LinkThumbnailStore` auto-fetches when `needsUpdate` is true:**
   - `LinkThumbnailStore::thumbnail` ([link_thumbnail.cpp:397-398](../prototypes/qt-editor/src/link_thumbnail.cpp#L397-L398)) sets:
     ```cpp
     "needsUpdate": previewUrl(url) && !loading && !failed
         && (legacy || (!entry.image.isEmpty() && !entry.hasDetails()))
     ```
   - `CanvasTabView.qml` ([CanvasTabView.qml:2636-2640](../prototypes/qt-editor/qml/CanvasTabView.qml#L2636-L2640), `:2809-2812`) watches `needsLinkDetails` and automatically invokes `linkThumbnails.requestThumbnail(modelData.webUrl)` on tab activation.
   - In `LinkThumbnailStore::requestThumbnail` ([link_thumbnail.cpp:413-425](../prototypes/qt-editor/src/link_thumbnail.cpp#L413-L425)), if `adoptLegacyEntry` copies a partial legacy entry (or if an entry has an image without JSON details), `!entry.complete()` is true and it proceeds straight into `download()` over the network!

### What to implement

#### 3A. Click-to-load gate for `CanvasWebCard`
- Track explicitly loaded web cards per open canvas session, e.g., `property var loadedWebCardIds: new Set()` on `CanvasTabView` (cleared on `loadFile` / reload).
  - Automatically add a newly inserted web card's ID to `loadedWebCardIds` inside `insertCard("web", ...)` ([CanvasTabView.qml:1225-1244](../prototypes/qt-editor/qml/CanvasTabView.qml#L1225-L1244)) because the user just explicitly asked to add that website (or add a `"Load immediately"` toggle if preferred; explicit insertion via `websiteDialog` is already an explicit user action).
  - For existing `"web"` cards loaded from disk, start **unloaded** (`!loadedWebCardIds.has(modelData.id)`).
- **Change `inlineWeb.active`** ([CanvasTabView.qml:3907](../prototypes/qt-editor/qml/CanvasTabView.qml#L3907)):
  ```qml
  active: cardItem.webCard && !root.snapshotMode && !!cardItem.modelData.webUrl
      && root.loadedWebCardIds.has(cardItem.modelData.id)
  ```
- **Static unloaded presentation:**
  - Reuse the existing `webPreviewImage` ([CanvasTabView.qml:3321-3356](../prototypes/qt-editor/qml/CanvasTabView.qml#L3321-L3356))! Currently `webPreviewImage.source` is gated on `root.snapshotMode && cardItem.webCard`. Relax that condition so an **unloaded** web card in normal mode also displays its cached `.happynotes/web-previews/<uuid>.png` screenshot if one exists (keep it hidden once `inlineWeb.item?.pageLoaded` is true so there's no flash while loading!).
  - When no cached screenshot exists (or as a subtle overlay/fallback in `cardDetailsArea`), show the card's `title` / host / URL and a clean cue (`"Double-click to load"` or similar, following [AGENT.md](AGENT.md) minimalism—no cluttered toolbars).
- **Explicit activation & unloading:**
  - Double-clicking an unloaded web card calls `loadWebCard(card.id)` + `interactWeb()` (so the user seamlessly enters interactive mode as soon as `inlineWeb` finishes loading; handle the `Loader.onLoaded` / `Qt.callLater` timing carefully so `webInteractiveCard` binds cleanly once `inlineWeb.item` exists).
  - Add `"Load Website"` (when unloaded) / `"Unload Website"` (when loaded) to `cardMenu` ([CanvasTabView.qml:5036-5061](../prototypes/qt-editor/qml/CanvasTabView.qml#L5036-L5061)). Unloading should call `finishWebEditing()` first if interactive, capture a final preview if `pageLoaded`, and remove the ID from `loadedWebCardIds` to reclaim Chromium memory.
- **Check interaction with `snapshotMode`:**
  - `FileSnapshots.qml` sets `snapshotMode: true`. Verify `webPreviewImage` continues to work identically in `snapshotMode` and `snapshotReady()` ([CanvasTabView.qml:2814-2822](../prototypes/qt-editor/qml/CanvasTabView.qml#L2814-L2822)) still waits on `webPreviewImage.status === Image.Loading`.

#### 3B. Remove silent network fetches from `LinkThumbnailStore`
- Remove automatic network fetching on tab activation:
  - Delete `needsLinkDetails` / `onNeedsLinkDetailsChanged` / `loadMissingLinkDetails` ([CanvasTabView.qml:2636-2640](../prototypes/qt-editor/qml/CanvasTabView.qml#L2636-L2640), `:2809-2812`), and remove the `needsUpdate` / `adoptLegacyEntry` legacy-cache migration path in [link_thumbnail.cpp:339-398](../prototypes/qt-editor/src/link_thumbnail.cpp#L339-L398) (since old cache formats don't need migration).
  - Keep fetching strictly user-triggered from `cardMenu` (`"Load Link Preview"` / `"Load Link Details"` / `"Retry Link Preview"`, [CanvasTabView.qml:5017-5025](../prototypes/qt-editor/qml/CanvasTabView.qml#L5017-L5025)) and the `linkDialog` checkbox (defaulting to `false`, [CanvasTabView.qml:5237](../prototypes/qt-editor/qml/CanvasTabView.qml#L5237)).

### Tests / verification
- Open an existing `.canvas.json` containing both `"web"` and partial `"link"` cards while offline or under a network monitor: confirm **zero** outbound HTTP/HTTPS requests occur until the user explicitly activates a web card or clicks `"Load Link Preview"` / `"Load Link Details"`.
- Verify cached `.happynotes/web-previews/<uuid>.png` renders immediately for unloaded web cards and transitions cleanly to live `WebEngineView` on double-click.

---

## Gap 4: Local media import, cross-workspace copy/paste, & clipboard fidelity

### Problem
Three related asset-lifecycle issues weaken local import and cross-workspace copy behavior:

1. **4A — File-picker insert rejects external files:**
   - `CanvasTabView.chooseReference` → `referenceDialog` ([CanvasTabView.qml:1246-1251](../prototypes/qt-editor/qml/CanvasTabView.qml#L1246-L1251), `:5268-5272`) calls `file.insert("file", selectedFile.toString(), ...)`.
   - `CanvasFile::insert("file", ...)` ([canvas_file.rs:821-851](../prototypes/qt-editor/src/canvas_file.rs#L821-L851)) fails with `"Choose a file inside the canvas workspace or folder."` if the picked file is outside `canonical_root`—even though drag-and-drop already imports external images/videos into the configured media folder via `WebMediaStore::import_local_file` ([web_media.rs:336-380](../prototypes/qt-editor/src/web_media.rs#L336-L380)).
2. **4B — Cross-workspace copy/paste drops external file cards on partial paste:**
   - `CanvasFile::paste_cards` ([canvas_file.rs:1190-1209](../prototypes/qt-editor/src/canvas_file.rs#L1190-L1209)) calls `rebase_cards` ([canvas_file.rs:1446-1462](../prototypes/qt-editor/src/canvas_file.rs#L1446-L1462)), which drops any card whose resolved file lies outside the destination `canonical_root` and returns `{ skipped, ids }`.
   - In `CanvasTabView.paste(point)` ([CanvasTabView.qml:1477-1498](../prototypes/qt-editor/qml/CanvasTabView.qml#L1477-L1498)), `promptPasteWebMedia` only runs when `result.ids.length === 0`. If the user copies a text card + an image card from Workspace A and pastes into Workspace B, the text card pastes, the image card is silently dropped, and an error dialog appears—even though the image file is right there on disk and can be imported!
   - Cross-workspace Markdown (`"markdown"`) cards have no copy/import story yet (define and implement explicit behavior: either copy the `.md` file into the destination canvas's folder with collision-safe naming, or explicitly document and communicate why only media files are imported while `.md` cards are skipped—see [infinite-canvas-milestones.md](infinite-canvas-milestones.md): *"define cross-workspace copy behavior"*).
3. **4C — Mixed text + file clipboard fallback bug:**
   - `setCanvasClipboard` ([workspace_watcher.cpp:116-134](../prototypes/qt-editor/src/workspace_watcher.cpp#L116-L134)):
     ```cpp
     if (!text.isEmpty()) {
         mimeData->setText(text);
     } else if (!files.isEmpty()) {
         ...
         mimeData->setUrls(urls);
     }
     ```
   - Because of `else if`, copying a selection containing both a text/link/web card and an image/video/markdown card **omits `mimeData->setUrls(urls)`**, breaking both pasting into external apps and QML's fallback media import.

### What to implement

#### 4C. Fix `setCanvasClipboard` (quick win)
- In [workspace_watcher.cpp:124-131](../prototypes/qt-editor/src/workspace_watcher.cpp#L124-L131), change `else if (!files.isEmpty())` to `if (!files.isEmpty())` so both text and file URLs are populated on `QMimeData` alongside `application/x-happynotes-canvas-cards`.

#### 4A. Import external local media from the file picker (and sidebar/paste consistency)
- In `CanvasTabView.qml`, when `referenceDialog` accepts a file URL (`onAccepted`, `:5270`):
  - If inserting an **image or video** and `file.insert("file", ...)` would reject it because it is outside the workspace (or check first via `webMediaStore.importLocalFile(...)` which already references in-place without copying when the file is already inside `target_root`, [web_media.rs:361-367](../prototypes/qt-editor/src/web_media.rs#L361-L367)!):
    - Route image/video file-picker picks through `webMediaStore.importLocalFile(localUrl, targetRoot, "", noteDir, workspaceDir, mediaFolderMode, mediaFolderPath)` (matching `startCanvasWebMediaCandidates` in `CanvasTabView.qml`), then insert the resulting workspace file URL with `file.insert("file", result.fileUrl, ...)`.
    - Notify the workspace sidebar to refresh if a new file was copied into the workspace media folder (`workspaceRefreshRequested` or `refreshFolder`).
  - For **Markdown** files picked from outside the workspace: decide whether to copy into the canvas's directory (with collision-safe naming, preserving valid relative path) or keep the clear error message. Either way, ensure a failed import leaves the canvas completely unchanged and usable.

#### 4B. Define and implement clean cross-workspace paste
- Upgrade `paste_cards` ([canvas_file.rs:1190-1209](../prototypes/qt-editor/src/canvas_file.rs#L1190-L1209)) / `rebase_cards` ([canvas_file.rs:1446-1462](../prototypes/qt-editor/src/canvas_file.rs#L1446-L1462)):
  - **Recommended behavior:** When pasting `CopiedCards = (Some(source_root), cards)` into a canvas with a different `canonical_root`:
    - Cards with no `relativePath` (`text`, `link`, `web`, `folder`) paste directly.
    - Cards whose resolved source file is already inside `dest_root` rebase `relativePath` directly.
    - Cards whose resolved source file is an existing `image` or `video` outside `dest_root`: import the file into `dest_root`'s configured media folder (reusing `web_media::import_local_file_impl` or passing `MediaDestination` parameters to `paste_cards`) and rewrite `card.fields["relativePath"]` to the newly imported workspace-relative path!
    - **Key advantage over QML fallback:** Doing this inside `paste_cards` preserves **exact card sizes, relative positions, rotations, folder membership (`folderId`), z-order, and a single undo entry** for the entire cross-workspace paste (mixed text + folders + images + videos all land together in one atomic undoable paste!).
    - Cards whose source file is **missing on disk** or an unsupported external reference (e.g., external `.md` if not auto-copied, or `.md` copied with collision-safe name if you choose to import Markdown too): skip them, include them in `skipped`, and surface a clear, accurate message (and clean up any orphaned `folderId`s — `assign_new_ids` at [canvas.rs:1001-1015](../crates/notes-core/src/canvas.rs#L1001-L1015) already clears `folderId` if the parent folder wasn't kept).
    - **Failure safety:** If copying one external file fails (permissions, disk full, invalid media bytes), leave the destination board usable, skip only that card, clean up partial destination files (`save_stream_to_media_folder` at [web_media.rs:536-540](../prototypes/qt-editor/src/web_media.rs#L536-L540) already deletes partial writes on error), and report the error cleanly.
  - Refresh the sidebar folder listing if any files were imported during paste.

### Tests to add
- Rust test in `canvas_file.rs`:
  - Cross-workspace `rebase_cards` / `paste_cards` with mixed `[text, folder, image-in-folder, missing-image]` from Workspace A to Workspace B: verifies text + folder + imported image paste in one undo entry with preserved relative layout & `folderId`, imported image exists in Workspace B's media folder, and missing image is cleanly counted in `skipped`.
  - Simulated I/O/validation failure during import leaves destination board unchanged and usable.

---

## Recommended execution order

1. **Gap 4C (`setCanvasClipboard`)** — 1-line C++ fix, unblocks mixed clipboard testing immediately.
2. **Gap 3 (Network gating for `CanvasWebCard` + `LinkThumbnailStore`)** — Self-contained in `CanvasTabView.qml`, `CanvasWebCard.qml`, and `link_thumbnail.cpp`; also reduces idle memory usage on boards with web cards.
3. **Gap 4A & 4B (File-picker import + cross-workspace paste)** — Establishes the shared "import external file into workspace media folder" path needed by both insertion and relinking.
4. **Gap 2 (Missing-asset relink UI)** — Reuses the workspace/import validation from Gap 4 and adds `relink_card` across `notes-core`, `canvas_file.rs`, `CanvasTabView.qml`, and optionally `AttachmentsPanel.qml`.
5. **Gap 1 (Closed `.canvas.json` reference updates on workspace rename/move)** — Touches `local_note.rs`, `canvas_file.rs`, `EditorWindow.qml`, and `Main.qml`; keep open-tab exclusion airtight so `DocumentDiskMonitor` never fires false conflicts.
6. **Final verification & doc update** — Verify all native card types (`text`, `image`, `video`, `markdown`, `link`, `web`, `folder`) end-to-end and mark Milestone 2 complete in [infinite-canvas-milestones.md](infinite-canvas-milestones.md).

### Verification checklist before closing Milestone 2
- [ ] `cargo test -p notes-core -- canvas` passes (including new tests for `relink_card`, closed-canvas rewrites, and cross-workspace paste).
- [ ] `cd prototypes/qt-editor && cargo build` succeeds cleanly.
- [ ] `/opt/homebrew/bin/qmllint prototypes/qt-editor/qml/CanvasTabView.qml` introduces 0 new warnings.
- [ ] Manual check: rename and move an image, a Markdown note, and a folder containing both while one referencing canvas is **open** and another is **closed**; reopen the closed canvas and verify zero missing cards and zero disk-conflict banners on the open canvas.
- [ ] Manual check: delete/move a file externally so a card shows `"Missing file"`, then use `"Locate File…"` to recover it and verify undo/redo.
- [ ] Manual check: open a board with `"web"` and `"link"` cards offline / under network monitoring and confirm zero automatic network requests; double-click a web card to load it, verify cached preview shows before loading and updates after.
- [ ] Manual check: pick an external image via `Add → Image/Video…` and copy+paste a mixed selection (`text` + `folder` + `image` + `video`) across two workspaces; verify failed imports leave the board usable.
