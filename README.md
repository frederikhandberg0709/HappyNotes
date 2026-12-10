# HappyNotes

A beautiful, free & open-source notes app to write what's on your mind and brainstorm freely.

### Why HappyNotes?

* **Text + Infinite Canvas**: Write down thoughts in Markdown files or zoom out onto an infinite canvas for brainstorming ideas and making moodboards.
* **Just Files & Folders**: Everything is stored locally on your device as regular files and folders. No proprietary databases or cloud lock-in. You can back up your files and sync them using any cloud provider (iCloud, Google Drive, etc.)
* **100% free and open-source**: We encourage you to inspect the code and change it to fit your workflow.
* **Privacy**: Your files belong to you - the app has absolutely Zero Tracking! No telemetry, no ads, no spying.

**HappyNotes** is part of **[HAPPYDIAMOND](https://happydiamond.world/)** where I'm building a **HAPPY WORLD**.

---

A local-first Markdown and Infinite Canvas notes app for Linux, macOS, Windows, iOS, and Android. Markdown files are the source of truth. The app will use a native UI and is designed for zero-spend development and distribution. The candidate stack is Rust and Qt Quick. The editor milestone includes a decision on Qt after hands-on testing on iOS and Android, with Makepad as the fallback.

The editor prototype styles `#` headings, bulleted, numbered, and checklist/checkbox lists (including nested lists), bold, italic, `==highlight==`, `~~strikethrough~~`, links, and GitHub Flavored Markdown tables on the editable surface. It hides syntax until the caret enters the span or the selection overlaps it. In `[example](https://example.com)`, the label stays visible and the destination appears for editing when the link is active. The editor also recognizes reference links, angle-bracket autolinks, and GitHub Flavored Markdown autolinks such as `www.example.com`. To link another note, type `[[` (or use the **Link to Note** slash command), pick a Markdown file from the workspace, and the editor inserts a relative link such as `[Roadmap](../Projects/Roadmap.md)`. `Cmd`/`Ctrl`-click the link to open the note. Tables stay rendered as interactive left-aligned grids (Obsidian-style) with in-cell live Markdown editing, arrow-key navigation into and out of cells, hover `+` buttons along the right and bottom edges to append columns and rows, and drag handles above each column to reorder columns.

## Run locally

Use a current stable Rust toolchain. The desktop prototype also requires a C++ toolchain and Qt 6.5 or later with Qt Quick and Qt Quick Controls. Set `QMAKE` to the Qt 6 `qmake` executable if it is missing from `PATH` or points to another installation.

```sh
cargo test --locked                            # Rust parser tests, no Qt required
cargo test --workspace --locked               # Include the Qt adapter tests
cargo run --locked -p notes-qt-editor          # Launch the desktop prototype
```

Open **Settings → Appearance** with `Cmd+,` on macOS or `Ctrl+,` on Windows and Linux. Blur and Liquid Glass use AppKit on macOS and Desktop Acrylic on supported Windows 11 versions. On Linux, install the KDE Frameworks 6 WindowSystem development package and build with `--features notes-qt-editor/kde-backdrop` to enable blur on a compositor that advertises it. Liquid Glass uses Apple's native material on macOS 26 or later, and a frosted backdrop on other supported desktops.

Use **File → Open**, **Save**, and **Save As** to work with local UTF-8 Markdown files. Saving an unchanged note leaves the original file untouched. Save As makes a byte-for-byte copy of an unchanged note. Edited notes retain their UTF-8 BOM, if present, and use the first line ending found in the original file.

Use **File → Open Folder** to browse the folder's subfolders and files in the sidebar. Expand or collapse subfolders, select a text or Markdown file to open it in the editor, or select an image file to preview it in the media viewer. The sidebar watches the opened folder and expanded subfolders so external file and folder changes (such as moves, renames, additions, or deletions in Finder) update automatically. If the current note has unsaved changes, the editor prompts you to save them, discard them, or cancel the switch.

Use **File → New Canvas…** or the sidebar’s **New → Canvas file** menu to create a board. Open existing `.canvas.json` files through **File → Open** or the sidebar. Drag empty space to select cards. Hold Space while dragging or use the middle mouse button to pan. Scroll with a mouse to zoom around the pointer. Right-click empty space to add text, links, or references to Markdown, image, and video files. Drag a card to move it, drag its lower-right handle to resize it, and double-click to edit plain text or open a reference. Opening an image or video lets you switch between all media on the canvas with the arrow keys or a swipe. Select cards and press `Cmd+G` / `Ctrl+G` to group them into a folder, or drag cards onto an existing folder. Click a folder to fan out its cards, click a card to look at it and switch between everything in the folder, and drag it away from the fan to take it out. `Cmd+Shift+G` / `Ctrl+Shift+G` ungroups the folder and puts its cards back where they were. The Attachments panel (`Cmd+Shift+A` / `Ctrl+Shift+A`) lists the canvas’s files and jumps to their cards. Use **File → Save** to write changes. See the [infinite canvas milestones](docs/infinite-canvas-milestones.md) for AppKit compatibility and remaining work.

Use **File → Open Launch Window…** (`Cmd+Shift+N` / `Ctrl+Shift+N`) to open the launch window and open another folder in a separate window instance. Use **File → New Window** (`Cmd+N` / `Ctrl+N`) to open a new window for the active window's folder. Each window manages its own independent tab bar with a permanent **Home** tab (`Cmd+1` / `Ctrl+1`), `Cmd+T` / `Ctrl+T` to open a new empty tab, `Cmd+2`–`Cmd+9` or `Cmd+Option+Left/Right` to switch tabs, `Cmd+W` / `Ctrl+W` to close the active tab (or close the window from the Home tab, with a confirmation alert if tabs are still open), and `Cmd+Shift+W` / `Ctrl+Shift+W` to close the window directly.

Use **Format → Bold** (`Cmd+B` / `Ctrl+B`), **Format → Italic** (`Cmd+I` / `Ctrl+I`), **Format → Bulleted List** (`Cmd+Shift+8` / `Ctrl+Shift+8`), **Format → Numbered List** (`Cmd+Shift+7` / `Ctrl+Shift+7`), **Format → Checklist** (`Cmd+Shift+9` / `Ctrl+Shift+9`), and **Format → Toggle Checkbox** (`Cmd+L` / `Ctrl+L`) to format text and lists. Inside lists, click checkboxes directly to toggle them, press `Enter` to continue or exit the list, `Shift+Enter` for an aligned continuation line, `Tab` / `Shift+Tab` to indent or outdent (with automatic renumbering for ordered lists), and `Backspace` at the start of an item to outdent or remove its marker. Use **Table → Insert Table** (`Cmd+Option+T` / `Ctrl+Alt+T`) to insert a table, arrow keys or `Tab` / `Shift+Tab` to move across cells (and enter/exit tables), `Enter` to move down or add a row, `Shift+Enter` for a line break inside a cell, hover `+` buttons on the right/bottom edges to add columns/rows, drag handles above columns to reorder them, and the **Table** menu for additional row/column actions. Use `Cmd+Enter` / `Ctrl+Enter` to insert a new line below, `Cmd+Shift+Enter` / `Ctrl+Shift+Enter` to insert a new line above, `Option+Up` / `Option+Down` (`Alt+Up` / `Alt+Down`) to move the current paragraph(s) up or down, `Cmd+Option+Up` / `Cmd+Option+Down` (`Ctrl+Alt+Up` / `Ctrl+Alt+Down`) to duplicate the current paragraph(s) above or below, and `Cmd+X` / `Ctrl+X` with no selection to cut the current paragraph.

`crates/notes-core` exposes app-owned Markdown span types and activation rules. `prototypes/qt-editor` contains the QML entry point, CXX-Qt bridge, UTF-16 conversion, and local file handling in `src/local_note.rs`.

The prototype uses Qt's native text layout and undo history. Hidden syntax retains its source positions for editing and clipboard operations. Milestone 1 still needs touch and IME validation on physical phones.

The target architecture puts application rules and authoritative state in a toolkit-independent Rust backend, including document editing, undo/redo, Markdown presentation rules, and workspace persistence. The frontend handles rendering, input, and platform integration through the backend API so the UI toolkit can be replaced.

See the [architecture](docs/architecture.md), [component boundaries](docs/responsibilities.md), and [milestones](docs/milestones.md) for the implementation and release criteria.

## License

The HappyNotes source code is licensed under the [Apache License 2.0](LICENSE). You can fork, modify, build, and redistribute it under those terms. The software is provided as is, subject to the warranty disclaimer and limitation of liability in the license.

### Branding and affiliation

**HappyNotes** is a project of **[HAPPYDIAMOND](https://happydiamond.world/)**, a brand owned by **[ForwardFuture](https://forwardfuture.world/)**. You may describe your fork as an unofficial fork of HappyNotes. Please use a distinct name and icon for distributed forks. The code license does not grant permission to use the HappyNotes, HAPPYDIAMOND, or ForwardFuture names or logos to imply that a fork is official, affiliated with, or endorsed by HAPPYDIAMOND or ForwardFuture.
