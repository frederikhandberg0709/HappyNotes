# Infinite canvas milestones

HappyNotes boards are local `.canvas.json` files displayed as `.canvas` in the workspace. A board opens in its own tab beside Markdown and media. Cards live in world coordinates with no fixed page size. Qt owns the viewport, gestures, and temporary selection. Rust owns the document, committed edits, undo/redo, and save state.

## Feature reference (no backward compatibility)

The earlier AppKit prototype (`VisualCanvas.swift`, `CanvasViewModel.swift`, `CanvasView.swift`) is only feature inspiration for interactions such as cursor-centered zoom, fit and center commands, marquee selection, group moves, resizing, snapping, drag-edge panning, clipboard operations, undo, link previews, inline editing, media/note focus, debounced autosave, minimap, canvas search, and snapshot previews.

Per [AGENT.md](AGENT.md), **backward compatibility with previous canvas implementations (including the AppKit notes app) is not required** until HappyNotes is released. Agents do not need to support legacy AppKit boards, CoreGraphics coordinate arrays, AppKit `content` styled-text runs, or legacy `note` cards.

## Implementation milestones

| Milestone | Deliverable | Exit criteria |
| --- | --- | --- |
| 1. Files and desktop editing | Create, open, save, and reopen native boards through normal workspace and tab commands. Render cards on a pannable, zoomable surface. Add text, web links, and workspace file references. Move, resize, duplicate, delete, reorder, undo, and redo. Use the existing Save, Save As, and unsaved changes workflow. | Reopen a board with the same card geometry and stacking order. An unchanged save preserves the original bytes. A file changed externally cannot be overwritten by an ordinary save. An invalid or newer-schema board produces an open error. |
| 2. Card fidelity and asset lifecycle | Reuse the Markdown editor and media surfaces for inline Markdown and focused playback. Add styled text editing, local media import, clipboard and drag/drop insertion, link metadata, and web card focus. Track references through workspace file moves and define cross-workspace copy behavior. | Verify each native card type (`text`, `image`, `video`, `markdown`, `link`, `web`, `folder`) renders and round-trips cleanly. Verify that missing or moved assets are recoverable and that a failed import leaves the board usable. Gate network-backed previews behind explicit user actions. |
| 3. Large-board workflows | Add marquee and additive selection, group operations, alignment and spacing guides, drag-edge panning, minimap, canvas search, and hover snapshots. Evaluate autosave on top of conflict handling. | Each gesture contributes one undo entry. Search and minimap navigation land on the expected card. Measure interaction latency on large boards and add viewport culling or indexing where measurements justify it. |
| 4. Platform validation | Validate desktop pointer, trackpad, and keyboard input, then implement touch pan, pinch, selection, and accessible card navigation for mobile. | Verify file recovery, gesture cancellation, and platform shortcuts on macOS, Windows, and Linux. Exercise touch interaction and accessibility on physical iOS and Android devices. |

## Current desktop slice

Milestones 1 and 2 are complete in the Qt desktop app, along with parts of Milestone 3 (Markdown-styled text cards, inline Markdown and video playback, click-to-load web cards, user-gated link previews, local media import, atomic cross-workspace paste, missing-asset relinking, closed-canvas reference rewriting on workspace moves/renames, folders, alignment/spacing guides, hover snapshots, and autosave over conflict detection). Milestone 2 gap details are archived in [canvas-milestone-2-gaps.md](canvas-milestone-2-gaps.md).

## File format conventions

- Write schema version 1 `.canvas.json` with named `{ x, y }` / `{ width, height }` coordinates and ISO 8601 UTC timestamps.
- Store workspace file references as vault-relative POSIX paths. Resolve references against the open workspace that contains the board; boards opened outside an open workspace resolve references against their own directory. Missing references appear on the board and remain in the file until relinked or removed.
- Open video and Markdown references in the existing viewers, display local images directly, present stored web links as cards that open in the system browser, and gate live web/link network fetches behind explicit user actions.
