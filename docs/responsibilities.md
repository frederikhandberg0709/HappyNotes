# Component responsibilities

These boundaries describe the target architecture. Rust owns the committed document, its undo history, workspace state, and the rules that govern them. The frontend owns transient UI state, including focus, scroll position, and in-progress input composition. It submits user intents to Rust and presents the resulting state.

## Document and editor boundaries

| Area | Owner | Contract |
| --- | --- | --- |
| Source and document history | Rust document core | Takes a source range or a named document command and the revision it targets. Returns the committed revision and the resulting edit or selection transform. Groups related changes into one undoable action. |
| Parsing | Rust document core | Returns a tree or event stream with source ranges for supported constructs. Keep parser types inside the core so the editor and bridge can use a stable app-level representation. |
| Visibility and source mapping | Rust editor presentation | Takes parsed ranges and the current source selection. Returns visible spans, styles, block replacements, and their logical source mappings. The same mapping serves selection, copy, and editing. |
| Text input and accessibility | Frontend editor adapter | Translates widget indices and hit tests into logical display positions and uses the backend mapping to obtain source ranges. Handles platform composition, selection handles, and screen-reader semantics. Sends committed edits to Rust and displays the resulting revision. |
| Workspace persistence | Rust workspace | Owns note discovery, search, attachment resolution, saved and dirty revisions, file byte preservation, and save conflict policy. Uses platform storage access where required. |
| Views and commands | Frontend app shell and bridge | Renders UI state, presents dialogs and errors, and dispatches intents such as opening a note, toggling a task, and undoing an edit. The bridge translates UI types to and from Rust commands and results. [CXX-Qt](https://kdab.github.io/cxx-qt/book/) |
| Platform and release integration | Platform adapters and packaging | Handle system access, installable packages, and distribution-channel requirements. Keep platform dependencies at the edges so the core can run in headless tests. |

## Interaction examples

**Move the caret into bold text.** The editor adapter translates the caret position and submits the source selection. Rust updates the visible spans. The adapter applies the new presentation and places the caret at the same logical source offset. The source revision and undo stack stay the same.

**Toggle a rendered checkbox.** The presentation layer identifies the checkbox's source range. The core applies the marker change as one revision-checked transaction. The editor redraws, and the workspace can save that revision.

**Paste formatted content.** The platform layer reads the available clipboard formats. The editor submits the insertion as one transaction. The document layer owns the resulting Markdown and its undo entry.

**Save a note that changed on disk.** The frontend sends a save command. The Rust workspace checks for an external change and returns a conflict. The frontend presents that result and sends a follow-up command if the user chooses Save As.

## Verification ownership

- Headless Rust tests cover source edits, byte preservation, undo grouping, stale revisions, save conflicts, reveal rules, and logical source-to-display mapping.
- Frontend adapter tests cover toolkit index conversion, hit testing, caret movement across collapsed markers, and selection across blocks, including notes with emoji and combining marks.
- Tests on physical phones cover touch selection, clipboard behavior, soft keyboards, IME composition, VoiceOver, and TalkBack.
- Release checks cover fresh installs, required license notices, reproducible build instructions, and which distribution routes fit the project budget.
