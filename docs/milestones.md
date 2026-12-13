# Milestones

Each milestone ends in something runnable or testable across the shared Rust core and native frontends. See [backend-decoupling-plan.md](backend-decoupling-plan.md) for the detailed backend extraction phases and [ios-app-milestones.md](ios-app-milestones.md) for the iOS & iPadOS app breakdown of Milestone 4.

| Milestone | Deliverable | Exit criteria |
| --- | --- | --- |
| 1. Workspace restructure & FFI skeleton | Move desktop Qt app to `apps/desktop` (`notes-desktop`), add `crates/notes-ffi` (UniFFI 0.33), and add Apple/Android FFI build scripts. | `cargo test` runs `notes-core` + `notes-ffi` without Qt; `cargo build -p notes-desktop` succeeds; `./scripts/build-ffi-apple.sh --sim-only` generates `NotesFFI.swift` and `NotesFFI.xcframework`. |
| 2. Pure-Rust backend decoupling | Extract storage, workspace, note I/O, canvas store, media import, search, quick open, spaces, bookmarks, settings, session/tabs, link previews, and `EditorSession` (with UTF-16 presentation boundary and math) into `crates/notes-core` behind `NotesController`. | Headless `cargo test -p notes-core` covers file CRUD, conflict checks, unchanged byte-exact round-trips, canvas persistence/relocation, search, undo/redo, and presentation rules. `apps/desktop` stays green as a thin `cxx-qt` adapter. |
| 3. Complete `notes-ffi` mobile surface | Expose `NotesController`, `NoteSession`, `CanvasSession`, revision counters, callbacks, and strongly-typed DTOs via `crates/notes-ffi`. | Integration tests in `notes-ffi` pass end-to-end; both `./scripts/build-ffi-apple.sh` and `./scripts/build-ffi-android.sh` generate clean Swift and Kotlin bindings and native binaries. |
| 4. Native mobile shells (`apps/ios` & `apps/android`) | Build pure UIKit (`apps/ios`) and Jetpack Compose Material 3 (`apps/android`) frontends over `notes-ffi` with Space/file browsing, search, live Markdown editing, and infinite canvas. | On physical iOS and Android devices, caret movement reveals only active syntax, IME composition and touch selection work through reveal transitions, canvas pan/zoom/cards work smoothly, and VoiceOver/TalkBack navigation is verified. |
| 5. Zero-spend release | Publish open-source build instructions and release packages across desktop and mobile channels. | A clean checkout builds on each target, release packages pass a fresh-install check, and distribution requires no project spend. |

## Distribution within budget

| Platform | Initial release path |
| --- | --- |
| Linux | Publish downloadable packages through the public repository. Standard public-repository GitHub Actions runners can build release artifacts. [GitHub Actions billing](https://docs.github.com/en/actions/concepts/billing-and-usage) |
| Windows | Use direct downloads or Microsoft's free Store onboarding. [Microsoft Store registration](https://learn.microsoft.com/en-us/windows/apps/publish/partner-center/partner-center-developer-account) |
| macOS | Offer a direct download or a source build. Developer ID signing and notarization depend on paid Apple membership. [Apple Developer Program](https://developer.apple.com/programs/) |
| Android | Offer a downloadable APK. In regions enforcing developer verification, users can use the advanced installation flow for unverified apps. Google Play registration carries a separate fee. [Android open-source distribution](https://developer.android.com/developer-verification/guides/open-source-app-registration) · [Play Console registration](https://support.google.com/googleplay/android-developer/answer/6112435) |
| iOS | Provide source-build instructions for Xcode's free Personal Team, whose device provisioning expires after seven days. Keep App Store and TestFlight distribution conditional on an eligible fee-waiver publisher or external funding. [Free device testing](https://developer.apple.com/help/account/basics/about-your-developer-account) · [Apple fee waivers](https://developer.apple.com/help/account/membership/fee-waivers) |

Confirm the app's open-source license, Qt desktop module terms, and packaging obligations before publishing binaries. [Qt licensing](https://doc.qt.io/qt-6/licensing.html)
