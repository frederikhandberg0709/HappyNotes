# Cross-platform notes app

A local-first Markdown notes app for Linux, macOS, Windows, iOS, and Android. Markdown files are the source of truth. The app will use a native UI and is designed for zero-spend development and distribution. The candidate stack is Rust and Qt Quick. The editor milestone includes a decision on Qt after hands-on testing on iOS and Android, with Makepad as the fallback.

The editor prototype styles `#` headings, bold, italic, `==highlight==`, `~~strikethrough~~`, and links on the editable surface. It hides syntax until the caret enters the span or the selection overlaps it. In `[example](https://example.com)`, the label stays visible and the destination appears for editing when the link is active. The editor also recognizes reference links, angle-bracket autolinks, and GitHub Flavored Markdown autolinks such as `www.example.com`.

## Run locally

Use a current stable Rust toolchain. The desktop prototype also requires a C++ toolchain and Qt 6.5 or later with Qt Quick and Qt Quick Controls. Set `QMAKE` to the Qt 6 `qmake` executable if it is missing from `PATH` or points to another installation.

```sh
cargo test --locked                            # Rust parser tests, no Qt required
cargo test --workspace --locked               # Include the Qt adapter tests
cargo run --locked -p notes-qt-editor          # Launch the desktop prototype
```

Use **File → Open**, **Save**, and **Save As** to work with local UTF-8 Markdown files. Saving an unchanged note leaves the original file untouched. Save As makes a byte-for-byte copy of an unchanged note. Edited notes retain their UTF-8 BOM, if present, and use the first line ending found in the original file.

Use **File → Open Folder** to list the folder's top-level `.md` and `.markdown` files in the sidebar. Select a note to open it in the editor. If the current note has unsaved changes, the editor prompts you to save them, discard them, or cancel the switch.

`crates/notes-core` exposes app-owned inline span types and activation rules. `prototypes/qt-editor` keeps the QML entry point, CXX-Qt bridge, and UTF-16 conversion at the app boundary.

The prototype uses Qt's native text layout and undo history. Hidden syntax retains its source positions for editing and clipboard operations. Milestone 1 still needs touch and IME validation on physical phones.

See the [architecture](docs/architecture.md), [component boundaries](docs/responsibilities.md), and [milestones](docs/milestones.md) for the implementation and release criteria.
