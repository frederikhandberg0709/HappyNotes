# Cross-platform notes app

A local-first Markdown notes app for Linux, macOS, Windows, iOS, and Android. Markdown files are the source of truth. The app will use a native UI and is designed for zero-spend development and distribution. The candidate stack is Rust and Qt Quick. The editor milestone includes a decision on Qt after hands-on testing on iOS and Android, with Makepad as the fallback.

The editor prototype styles bold, italic, `==highlight==`, and `~~strikethrough~~` on the editable surface. It hides emphasis markers until the caret enters the span or the selection overlaps it. In `***collapse* headings**`, moving into `headings` reveals the bold markers. Moving into `collapse` also reveals the italic markers, and the text keeps both styles. The diagnostic also reports active inline-link ranges.

## Run locally

Use a current stable Rust toolchain. The desktop prototype also requires a C++ toolchain and Qt 6.5 or later with Qt Quick and Qt Quick Controls. Set `QMAKE` to the Qt 6 `qmake` executable if it is missing from `PATH` or points to another installation.

```sh
cargo test --locked                            # Rust parser tests, no Qt required
cargo test --workspace --locked               # Include the Qt adapter tests
cargo run --locked -p notes-qt-editor          # Launch the desktop prototype
```

`crates/notes-core` exposes app-owned inline span types and activation rules. `prototypes/qt-editor` keeps the QML entry point, CXX-Qt bridge, and UTF-16 conversion at the app boundary.

The prototype uses Qt's native text layout and undo history. Hidden emphasis markers retain their source positions for editing and clipboard operations. Milestone 1 still needs live display for links, plus touch and IME validation on physical phones.

See the [architecture](docs/architecture.md), [component boundaries](docs/responsibilities.md), and [milestones](docs/milestones.md) for the implementation and release criteria.
