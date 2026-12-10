# Cross-platform notes app architecture

Build an open-source, local-first notes app for Linux, macOS, Windows, iOS, and Android. The UI runs without a WebView. Development and release channels follow a zero-spend budget. Public iOS distribution depends on a publishing arrangement that covers Apple's membership fee or qualifies for a waiver.

The first implementation candidate is a shared Rust core with Qt Quick and QML. Validate the live editor on physical phones before committing to Qt for the app shell. Makepad is the Rust-first fallback if Qt's text APIs or distribution terms cannot meet the requirements. [Qt platform support](https://doc.qt.io/qt-6/solutions-for-application-development.html) · [Makepad platform support](https://makepad.rs/guide/start/introduction)

## Target architecture

The Rust backend is an in-process library that owns application rules and authoritative state. It exposes toolkit-independent commands and state for the document, workspace, and editor. Qt and the CXX-Qt bridge depend on this API. The backend uses Rust types and runs in headless tests without a UI toolkit. A replacement frontend can reuse the same commands, state, and behavior by implementing its own UI and platform integrations.

| Component | Responsibilities |
| --- | --- |
| Rust document core | Owns Markdown source, document revisions, edit transactions, and undo/redo. Provides parsing, source ranges, and document commands. |
| Rust workspace | Owns file I/O, search, note paths, attachment references, and save conflict handling. Saves edited revisions without overwriting external changes silently. |
| Rust editor presentation | Owns Markdown reveal and rendering rules and the logical mapping between source and display ranges. Publishes semantic spans and block replacements for the current revision and selection. |
| Qt editor adapter | Applies presentation updates to native text layout. Owns caret geometry, hit testing, pointer and touch interaction, input method composition, and accessibility integration. Translates widget input and positions into backend commands and source ranges. |
| QML app shell | Owns navigation, note list, search views, editor controls, and desktop and mobile layouts. Connects to the core through a thin CXX-Qt bridge. |
| Platform integration | Provides file pickers, access to platform-specific storage, clipboard formats, app lifecycle hooks, and platform packaging. The Rust workspace decides how notes are read, saved, and checked for conflicts using that access. |

## Live Markdown editing

The original Markdown is the persisted document. A rendering pass can style or collapse markers and display rich blocks. A user edit maps to a transaction on the original source. The resulting document revision then feeds the renderer and autosave. Caret movement updates the presentation independently of document editing.

Use SwiftMarkdownEngine and the current macOS editor as behavioral references. In a line containing both bold and italic spans, entering the bold span reveals its delimiters while the italic span stays formatted. Leaving the bold span hides its delimiters again. Nested spans, links, and block constructs each need explicit activation rules. [SwiftMarkdownEngine](https://github.com/nodes-app/swift-markdown-engine)

- Start evaluation with `pulldown-cmark` for Markdown events and source byte ranges. Check whether those ranges are sufficient to identify exact delimiter boundaries. Add targeted handling for the app's wiki links and embeds where needed. [Parser source ranges](https://docs.rs/pulldown-cmark/latest/pulldown_cmark/struct.Parser.html#method.into_offset_iter)
- Keep a bidirectional mapping between source byte offsets and logical display positions in Rust. Define how collapsed markers and replacements such as rendered links map to source ranges there. The frontend adapter handles toolkit-specific indices, such as Qt's UTF-16 positions, and screen coordinates.
- Keep composition text in the editor until the platform input method commits it. Preserve the logical source caret when formatting changes the visible layout.
- Use one document history for committed typing and structural edits. A reveal or collapse creates no edit, undo entry, or save. Verify that opening and closing an unchanged note preserves its bytes.
- Use Qt's Markdown rendering for a reader prototype. The custom editor prototype must demonstrate caret-driven reveal on the same editable surface. [Qt Quick TextEdit](https://doc.qt.io/qt-6/qml-qtquick-textedit.html)

See [responsibilities.md](responsibilities.md) for interface boundaries and [milestones.md](milestones.md) for exit criteria.
