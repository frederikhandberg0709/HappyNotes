# Milestones

Build the editor proof first. Each milestone ends in something runnable or testable, with dates left open until the editor prototype establishes the implementation effort.

| Milestone | Deliverable | Exit criteria |
| --- | --- | --- |
| 1. Editor feasibility | A minimal Qt Quick editor connected to a Rust parser. Style bold, italic, and one Markdown link using source ranges. | On desktop and physical iOS and Android devices, caret movement reveals only the active construct, preserves the logical caret, and creates no edit or undo entry. Tap selection and IME composition work through reveal transitions. Decide whether to continue with Qt or test the same slice in Makepad. |
| 2. Document core and workspace | Move authoritative document state, edit transactions, undo/redo, logical source-to-display mapping, and workspace behavior into the shared Rust backend. Connect the frontend through commands and state updates. | Headless tests can open, edit, undo, and save a note through the same Rust API the frontend uses. Unchanged files round-trip byte-for-byte. Tests cover Unicode, mixed line endings, undo grouping, and external edits during a save. |
| 3. Live Markdown feature parity | Add headings, lists, task toggles, wiki links and embeds, images, fenced code, tables, and math in small increments. The current Swift editor supplies reference behavior. | Representative notes render and remain editable. Wiki-link targets survive display edits. Rich paste, selection across blocks, keyboard navigation, and undo work across source and rendered content. |
| 4. Cross-platform app shell | Add note browsing, search, and editing layouts for desktop and mobile. Integrate file selection, clipboard, and accessibility. | The app runs on Linux, macOS, Windows, iOS, and Android. Test VoiceOver, TalkBack, and platform keyboard navigation on the shipping UI. |
| 5. Zero-spend release | Publish open-source build instructions and release packages through the channels below. | A clean checkout builds on each target, release packages pass a fresh-install check, and distribution requires no project spend. |

## Distribution within budget

| Platform | Initial release path |
| --- | --- |
| Linux | Publish downloadable packages through the public repository. Standard public-repository GitHub Actions runners can build release artifacts. [GitHub Actions billing](https://docs.github.com/en/actions/concepts/billing-and-usage) |
| Windows | Use direct downloads or Microsoft's free Store onboarding. [Microsoft Store registration](https://learn.microsoft.com/en-us/windows/apps/publish/partner-center/partner-center-developer-account) |
| macOS | Offer a direct download or a source build. Developer ID signing and notarization depend on paid Apple membership. [Apple Developer Program](https://developer.apple.com/programs/) |
| Android | Offer a downloadable APK. In regions enforcing developer verification, users can use the advanced installation flow for unverified apps. Google Play registration carries a separate fee. [Android open-source distribution](https://developer.android.com/developer-verification/guides/open-source-app-registration) · [Play Console registration](https://support.google.com/googleplay/android-developer/answer/6112435) |
| iOS | Provide source-build instructions for Xcode's free Personal Team, whose device provisioning expires after seven days. Keep App Store and TestFlight distribution conditional on an eligible fee-waiver publisher or external funding. [Free device testing](https://developer.apple.com/help/account/basics/about-your-developer-account) · [Apple fee waivers](https://developer.apple.com/help/account/membership/fee-waivers) |

Confirm the app's open-source license, Qt module terms, and packaging obligations before publishing binaries. Record the selected terms in the repository when the editor framework is chosen. [Qt licensing](https://doc.qt.io/qt-6/licensing.html) · [Makepad MIT license](https://github.com/makepad/makepad/blob/dev/LICENSE)
