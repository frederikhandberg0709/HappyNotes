# Infinite canvas milestones

HappyNotes boards are local `.canvas.json` files displayed as `.canvas` in the workspace. A board opens in its own tab beside Markdown and media. Cards live in world coordinates with no fixed page size. Qt owns the viewport, gestures, and temporary selection. Rust owns the document, committed edits, undo/redo, and save state.

## AppKit reference

The old app's `VisualCanvas.swift` defines schema version 1. Its objects have UUIDs, top-left positions, sizes, and stacking order. The seven object types are styled text, image, video, link, note, Markdown, and web. `CanvasService.swift` reads and writes JSON with ISO 8601 timestamps. File objects reference paths relative to the vault root.

`CanvasViewModel.swift` and `CanvasView.swift` add cursor-centered zoom, fit and center commands, marquee selection, group moves, resizing, snapping, drag-edge panning, clipboard operations, and undo. They also support link previews, inline editing, media and note focus, and debounced autosave. The minimap, canvas search, and snapshot previews provide ways to navigate or inspect larger boards.

## Implementation milestones

| Milestone | Deliverable | Exit criteria |
| --- | --- | --- |
| 1. Files and desktop editing | Create, open, save, and reopen native boards through normal workspace and tab commands. Render cards on a pannable, zoomable surface. Add text, web links, and workspace file references. Move, resize, duplicate, delete, reorder, undo, and redo. Use the existing Save, Save As, and unsaved changes workflow. | Reopen a board with the same card geometry and stacking order. An unchanged save preserves the original bytes. A file changed externally cannot be overwritten by an ordinary save. Existing AppKit object payloads survive geometry edits. An invalid or newer-schema board produces an open error. |
| 2. Card fidelity and asset lifecycle | Reuse the Markdown editor and media surfaces for inline Markdown and focused playback. Add styled text editing, local media import, clipboard and drag/drop insertion, link metadata, and web card focus. Track references through workspace file moves and define cross-workspace copy behavior. | Open a mixed AppKit board and compare each card with the old app. Verify that missing or moved assets are recoverable and that a failed import leaves the board usable. Gate network-backed previews behind explicit user actions. |
| 3. Large-board workflows | Add marquee and additive selection, group operations, alignment and spacing guides, drag-edge panning, minimap, canvas search, and hover snapshots. Evaluate autosave on top of conflict handling. | Each gesture contributes one undo entry. Search and minimap navigation land on the expected card. Measure interaction latency on large boards and add viewport culling or indexing where measurements justify it. |
| 4. Platform validation | Validate desktop pointer, trackpad, and keyboard input, then implement touch pan, pinch, selection, and accessible card navigation for mobile. | Verify file recovery, gesture cancellation, and platform shortcuts on macOS, Windows, and Linux. Exercise touch interaction and accessibility on physical iOS and Android devices. |

## Current desktop slice

Milestone 1 is implemented in the Qt prototype. The canvas uses explicit saves and the shared unsaved-changes prompt. Plain text cards are editable. AppKit styled text is displayed as plain text with the original runs retained in the file. The remaining platform and parity work is tracked in milestones 2–4.

## File compatibility

- Write schema version 1 with the AppKit field names. Keep object payloads and extra top-level fields when editing geometry or order. Show unfamiliar object types as labeled cards when their common geometry can be read.
- Keep the AppKit vault-relative reference convention. Resolve references against the open workspace that contains the board. Boards opened elsewhere resolve references against their own directory. Moving or saving a board into a different reference root retains its relative paths, so the destination needs the referenced files at those paths. Missing references appear on the board and remain in the file.
- Open video and Markdown references in the existing viewers. Legacy note cards retain their original file references. Present stored web URLs as cards that open in the system browser. Image cards display local images directly.
- Read both the earlier CoreGraphics coordinate arrays and the later named coordinates. Edited files are written with named coordinates. This milestone covers the native `.canvas.json` format.
