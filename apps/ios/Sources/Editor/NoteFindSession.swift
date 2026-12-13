import UIKit

@MainActor
protocol NoteFindSessionHost: AnyObject {
    var findNoteSession: NoteSession? { get }
    var findReadingMode: Bool { get }
    var findAnchorPosition: Int32 { get }
    /// Applies a search response: highlights, reveal of the active match, and any
    /// source change from a replacement.
    func findSession(_ session: NoteFindSession, didUpdate response: EditorSearchResponseDto, sourceChanged: Bool)
    func findSessionDidClear(_ session: NoteFindSession)
}

/// `UIFindInteraction` session for Document Search. Matching, navigation, heading
/// auto-expansion, and replacement all run in Rust (`updateSearch`,
/// `navigateSearch`, `replaceActiveMatch`, `replaceAllMatches`) so results match
/// desktop's `DocumentSearchBar.qml`; this class only adapts the system find panel.
final class NoteFindSession: UIFindSession {
    weak var host: NoteFindSessionHost?

    private var response: EditorSearchResponseDto?
    private var lastQuery = ""
    private var lastOptions = SearchOptionsDto(caseSensitive: false, wholeWord: false, useRegex: false)

    /// CSS colors Rust embeds in table cell HTML for matches inside rendered tables.
    static let matchBackgroundCSS = "rgba(255, 204, 0, 0.40)"
    static let activeBackgroundCSS = "rgba(255, 149, 0, 1.0)"
    static let activeForegroundCSS = "#000000"

    init(host: NoteFindSessionHost) {
        self.host = host
        super.init()
    }

    override var resultCount: Int {
        Int(max(0, response?.count ?? 0))
    }

    override var highlightedResultIndex: Int {
        guard let response, response.count > 0, response.activeIndex >= 0 else { return NSNotFound }
        return Int(response.activeIndex)
    }

    override var supportsReplacement: Bool {
        !(host?.findReadingMode ?? true)
    }

    override var allowsReplacementForCurrentlyHighlightedResult: Bool {
        supportsReplacement && highlightedResultIndex != NSNotFound
    }

    static func options(from options: UITextSearchOptions?) -> SearchOptionsDto {
        SearchOptionsDto(
            caseSensitive: !(options?.stringCompareOptions.contains(.caseInsensitive) ?? true),
            wholeWord: options?.wordMatchMethod == .fullWord,
            useRegex: false
        )
    }

    override func performSearch(query: String, options: UITextSearchOptions?) {
        guard let host, let session = host.findNoteSession else { return }
        let searchOptions = Self.options(from: options)
        let preserve = query == lastQuery && searchOptions == lastOptions
        lastQuery = query
        lastOptions = searchOptions
        guard let result = try? session.updateSearch(
            query: query,
            options: searchOptions,
            readingMode: host.findReadingMode,
            anchorPos: host.findAnchorPosition,
            preserveActive: preserve,
            autoExpand: true,
            matchBgCss: Self.matchBackgroundCSS,
            activeBgCss: Self.activeBackgroundCSS,
            activeFgCss: Self.activeForegroundCSS
        ) else {
            return
        }
        response = result
        host.findSession(self, didUpdate: result, sourceChanged: false)
    }

    override func highlightNextResult(in direction: UITextStorageDirection) {
        guard let host, let session = host.findNoteSession, resultCount > 0 else { return }
        guard let result = try? session.navigateSearch(
            delta: direction == .forward ? 1 : -1,
            matchBgCss: Self.matchBackgroundCSS,
            activeBgCss: Self.activeBackgroundCSS,
            activeFgCss: Self.activeForegroundCSS
        ) else {
            return
        }
        response = result
        host.findSession(self, didUpdate: result, sourceChanged: false)
    }

    override func performSingleReplacement(query: String, replacementString: String, options: UITextSearchOptions?) {
        guard let host, let session = host.findNoteSession, supportsReplacement else { return }
        if query != lastQuery || Self.options(from: options) != lastOptions {
            performSearch(query: query, options: options)
        }
        guard let result = (try? session.replaceActiveMatch(
            replacement: replacementString,
            matchBgCss: Self.matchBackgroundCSS,
            activeBgCss: Self.activeBackgroundCSS,
            activeFgCss: Self.activeForegroundCSS
        )) ?? nil else {
            return
        }
        response = result
        host.findSession(self, didUpdate: result, sourceChanged: true)
    }

    override func replaceAll(searchQuery: String, replacementString: String, options: UITextSearchOptions?) {
        guard let host, let session = host.findNoteSession, supportsReplacement else { return }
        if searchQuery != lastQuery || Self.options(from: options) != lastOptions {
            performSearch(query: searchQuery, options: options)
        }
        guard let result = (try? session.replaceAllMatches(
            replacement: replacementString,
            matchBgCss: Self.matchBackgroundCSS,
            activeBgCss: Self.activeBackgroundCSS,
            activeFgCss: Self.activeForegroundCSS
        )) ?? nil else {
            return
        }
        response = result
        host.findSession(self, didUpdate: result, sourceChanged: true)
    }

    override func invalidateFoundResults() {
        response = nil
        lastQuery = ""
        _ = try? host?.findNoteSession?.clearSearch()
        if let host {
            host.findSessionDidClear(self)
        }
    }

    /// Re-runs the current query after the document changed elsewhere, keeping the active match.
    func refreshAfterEdit() {
        guard !lastQuery.isEmpty, let host, let session = host.findNoteSession,
              let result = try? session.updateSearch(
                  query: lastQuery,
                  options: lastOptions,
                  readingMode: host.findReadingMode,
                  anchorPos: host.findAnchorPosition,
                  preserveActive: true,
                  autoExpand: false,
                  matchBgCss: Self.matchBackgroundCSS,
                  activeBgCss: Self.activeBackgroundCSS,
                  activeFgCss: Self.activeForegroundCSS
              )
        else {
            return
        }
        response = result
    }

    var currentResponse: EditorSearchResponseDto? { response }
}
