import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Templates as T
import QtMultimedia
import Notes.Editor

Item {
    id: root

    readonly property bool isNoteTab: true
    readonly property bool isEditableDocument: true
    readonly property string fileName: noteName
    readonly property string fileUrl: noteUrl
    readonly property alias attachmentVideoStore: mediaStore
    readonly property string diskWarning: diskMonitor.warning
    onDiskWarningChanged: if (!diskWarning.length) autoSave.documentEdited()
    property int tabId: 0
    property real topInset: 0
    // Space between the tab bar and the top edge of the page. The window sets
    // this so the page lines up with the floating sidebar cards.
    property real pageTopGap: 30
    property real leftInset: 0
    property real rightInset: 0
    property Item scrollBarOverlay: null
    property Item externalMediaViewer: null
    property bool isCurrentTab: false
    property bool embeddedInCanvas: false
    property bool snapshotMode: false
    property url snapshotWorkspace
    readonly property bool snapshotEmpty: editor.text.trim().length === 0
    readonly property int snapshotVideoCount: editor.renderedMedia.filter(item => item.isVideo && item.freshnessKey).length
    Accessible.ignored: snapshotMode
    property bool canvasTextObject: false
    property string canvasTextSource: ""
    property int canvasTextAlignment: TextEdit.AlignLeft
    property color canvasTextColor: palette.active.text
    property color canvasTextBaseColor: palette.active.base
    property string loadedCanvasText: ""
    readonly property alias canvasText: editor.text
    readonly property bool canvasTextModified: canvasTextObject && canvasText !== loadedCanvasText
    // Bitmask from SpanInspector.activeFormats for the canvas text toolbar; tracks the caret.
    readonly property int canvasActiveFormats: canvasTextObject && !canvasPreview && editor.activeTableIndex < 0
        ? (editor.text, inspector.activeFormats(editor.textDocument, editor.selectionStart, editor.selectionEnd))
        : 0
    readonly property bool canvasTextHasFocus: {
        if (!canvasTextObject)
            return false
        if (editorContextMenu.visible || codeLanguagePopup.visible || slashCommandPopup.visible
                || noteLinkPopup.visible || mediaViewer.opened)
            return true
        for (let item = root.Window.window?.activeFocusItem; item; item = item.parent) {
            if (item === root)
                return true
        }
        return false
    }
    onCanvasTextSourceChanged: if (canvasTextObject) restoreCanvasText()
    // Canvas text can keep Markdown markers hidden even at the caret, like a rich text box.
    readonly property bool hidesMarkdownSyntax: canvasTextObject && !AppearanceSettings.canvasMarkdownSyntax
    onHidesMarkdownSyntaxChanged: Qt.callLater(editor.refreshMarkdown)
    Component.onDestruction: {
        webMediaDropArea.cancelAll()
        dismissSourceMediaHover(true, false)
        if (embeddedInCanvas)
            finishingCanvasEdit = true
    }
    property bool canvasPreview: false
    property bool finishingCanvasEdit: false
    onCanvasPreviewChanged: {
        if (!canvasPreview)
            return
        editor.clearActiveTableCell()
        editor.deselect()
        editorScrollView.cancelFlick()
        // A Markdown card keeps showing the part of its note it was left at; text objects start at the top.
        if (canvasMarkdownCard)
            applyCanvasScroll()
        else
            editorScrollView.contentY = 0
        finishingCanvasEdit = false
        Qt.callLater(editor.refreshMarkdown)
    }
    readonly property bool canvasMarkdownCard: embeddedInCanvas && !canvasTextObject
    // Where a Markdown card's note is scrolled to: { position, offset } from the card, or null for the top.
    property var canvasScrollAnchor: null
    onCanvasScrollAnchorChanged: applyCanvasScroll()
    // A freshly loaded card note holds its anchor while its layout settles, also once editing starts,
    // until the reader scrolls or types.
    property bool canvasScrollPending: false
    property bool applyingCanvasScroll: false
    property string editorLayoutMode: "page"
    property bool paragraphFocusEnabled: false
    component ParagraphFade: NumberAnimation {
        duration: 150
        easing.type: Easing.OutCubic
    }
    readonly property bool showsPage: !embeddedInCanvas && editorLayoutMode !== "continuous"
    readonly property bool isPaginated: showsPage && editorLayoutMode === "page"
    property real baseFontSize: 13
    property bool customCanvasFontSize: false
    readonly property real editorFontPointSize: Math.max(1,
        baseFontSize * (canvasTextObject || customCanvasFontSize ? 1 : MarkdownEditorSettings.textScale))
    // Leave room on the left (and matching right) for the heading-collapse button plus edge clearance.
    readonly property real headingCollapseGutter: {
        const fontScale = Math.max(0.75, editorFontPointSize / 13.0)
        const chevronGap = Math.round(Math.max(4, Math.min(8, 5 * (1 + (fontScale - 1) * 0.45))))
        const chevronSize = Math.round(Math.max(16, Math.min(30, 20 * (1 + (fontScale - 1) * 0.45))))
        return chevronSize + chevronGap + 10
    }
    readonly property real effectiveCanvasCornerRadius: embeddedInCanvas
        ? AppearanceSettings.canvasCornerRadius / 100 * Math.min(width, height) : 0
    readonly property real canvasMarkdownHorizontalPadding: Math.min(width / 4,
        Math.max(Math.max(24, headingCollapseGutter, Math.min(64, Math.round(width * 0.065))),
            Math.round(effectiveCanvasCornerRadius * 0.45 + 10)))
    readonly property real canvasMarkdownVerticalPadding: Math.min(height / 4,
        Math.max(24, Math.round(effectiveCanvasCornerRadius * 0.35 + 10)))
    property string displayMode: "live"
    readonly property bool sourceMode: displayMode === "source"
    readonly property bool readingMode: displayMode === "reading" || (canvasTextObject && canvasPreview)
    property real modeSwitchScrollY: -1
    property int modeSwitchPosition: -1
    property real modeSwitchLineOffset: 0
    readonly property bool canSwitchDisplayMode: !mediaViewer.opened && !editor.inputMethodComposing
        && !editorTap.pressed && !editor.activeTableIsComposing()
    readonly property bool switchingDisplayMode: modeSwitchScrollY >= 0
    property bool windowActive: false
    property bool linkModifierHeld: false
    property bool modalBlocked: false
    property var tooltipHost: null
    property var hoveredSourceMedia: null
    readonly property bool sourceMediaHoverAllowed:
        !root.readingMode
        && !root.snapshotMode
        && editor.mediaInteractionAllowed
        && !editor.inputMethodComposing
        && !editorContextMenu.visible
        && !slashCommandPopup.visible
        && !noteLinkPopup.visible
        && !codeLanguagePopup.visible
        && !editorScrollView.moving
        && !editorTap.pressed
        && !editorLinkArea.pressed
    onSourceMediaHoverAllowedChanged: {
        if (!sourceMediaHoverAllowed)
            dismissSourceMediaHover(true, false)
    }
    onLinkModifierHeldChanged: {
        if (linkModifierHeld && sourceMediaHoverAllowed && editorHoverHandler.hovered) {
            if (hoveredSourceMedia && tooltipHost && typeof tooltipHost.promoteEditorMediaHoverImmediate === "function") {
                if (!tooltipHost.promoteEditorMediaHoverImmediate(hoveredSourceMedia.key)) {
                    tooltipHost.handleEditorMediaHoverEntered(
                        hoveredSourceMedia.key,
                        hoveredSourceMedia.fileUrl,
                        hoveredSourceMedia.kind,
                        hoveredSourceMedia.isMissing,
                        hoveredSourceMedia.isRemote,
                        root,
                        true)
                }
            } else {
                updateSourceMediaHover(true)
            }
        }
    }
    onSourceModeChanged: editor.mediaLayoutVersion += 1
    property real devicePixelRatio: 1.0
    onDevicePixelRatioChanged: Qt.callLater(root.refreshMarkdown)
    property string workspaceDirectory: ""
    property bool allowRemoteMedia: true
    property string noteName: ""
    property string noteUrl: ""
    property bool modified: false
    property int noteGeneration: 1
    property var documentAttachments: []
    property int missingAttachmentCount: 0
    property var documentOutline: []
    property string activeOutlineKey: ""
    property bool outlineJumpScrollActive: false

    readonly property bool inTable: editor.inTable
    // A video playing in place has the keyboard, so menu shortcuts leave the text alone.
    readonly property bool canFormat: !mediaViewer.opened && !inlineVideoId && !editor.readOnly && !editor.inputMethodComposing
    readonly property bool allowsFormattingToolbar: !embeddedInCanvas && !snapshotMode && !readingMode && !mediaViewer.opened
    property bool bottomControlsSuppressed: false
    readonly property bool formattingMenuOpen: formattingToolbar.menuOpen
    // Space taken by the formatting toolbar above the bottom edge. Toasts stay above it, and it
    // stays reserved while the toolbar is hidden so that they never move.
    readonly property real bottomControlsHeight: allowsFormattingToolbar
        ? formattingToolbar.height + formattingToolbar.bottomMargin : 0
    // Bottom space that lets the text scroll clear of the toolbar. Reading mode keeps it so that
    // switching modes does not change the document height.
    readonly property real formattingToolbarClearance: embeddedInCanvas || snapshotMode
        ? 0 : formattingToolbar.height + formattingToolbar.bottomMargin + 12
    readonly property bool editorHasFocus: {
        for (let item = root.Window.window?.activeFocusItem; item; item = item.parent) {
            if (item === editorScrollView)
                return true
        }
        return false
    }
    // Hides the formatting toolbar until typing pauses.
    property bool typing: false
    readonly property bool acceptsSidebarFileDrop: canFormat && !editor.activeTableIsComposing()
    readonly property bool acceptsWebMediaDrop: !snapshotMode && !canvasPreview && !canvasTextObject
        && !readingMode && !modalBlocked && canFormat && !editor.activeTableIsComposing()
    readonly property var sidebarDropKinds: ["image", "video"]
    property var pendingWebMediaJobs: []
    property int nextWebMediaJobSeq: 1
    readonly property bool canZoom: !embeddedInCanvas && isCurrentTab && windowActive && !modalBlocked && !mediaViewer.opened
    readonly property bool canSearch: !embeddedInCanvas && !snapshotMode && !mediaViewer.opened
    property bool searchOpened: false
    property bool searchReplaceExpanded: false
    property string searchQuery: ""
    property string searchReplacement: ""
    property bool searchCaseSensitive: false
    property bool searchWholeWord: false
    property bool searchUseRegex: false
    property int searchMatchCount: 0
    property int searchActiveIndex: -1
    property string searchRegexError: ""
    property real searchOverlayClearance: 0
    property bool searchDocked: false
    readonly property bool searchHasMatches: searchMatchCount > 0 && searchRegexError.length === 0
    readonly property bool editorReadOnly: editor.readOnly
    readonly property bool editorDarkMode: editor.isDarkMode
    readonly property color editorSurfaceColor: editor.documentBaseColor
    readonly property color editorInkColor: editor.color
    readonly property color editorAccentColor: editor.selectionColor
    readonly property Item mediaViewer: externalMediaViewer ?? viewer
    readonly property alias scrollViewport: editorScrollView
    // How far content has scrolled under the tab bar; the window fades the nav blur in from it.
    readonly property real topScrollOffset: Math.max(0, editorScrollView.contentY)

    property int searchAnchorPos: 0
    property int searchActiveStart: -1
    property int searchActiveEnd: -1
    property int searchActiveTableIndex: -1
    property int searchActiveTableRow: -1
    property int searchActiveTableCol: -1
    property bool searchHasNavigated: false
    property bool replacingInSearch: false
    readonly property color searchMatchBgColor: Qt.alpha(editor.selectionColor, editor.isDarkMode ? 0.30 : 0.24)
    readonly property color searchActiveBgColor: Qt.alpha(editor.selectionColor, 0.92)
    readonly property color searchActiveFgColor: editor.selectedTextColor
    onSearchMatchBgColorChanged: if (searchOpened) Qt.callLater(refreshSearchHighlightsOnly)
    onSearchActiveBgColorChanged: if (searchOpened) Qt.callLater(refreshSearchHighlightsOnly)
    onSearchActiveFgColorChanged: if (searchOpened) Qt.callLater(refreshSearchHighlightsOnly)

    signal metadataChanged(int tabId, string title, string fileUrl, bool modified)
    signal fileError(string heading, string message)
    signal toastRequested(string heading, string message, bool isError)
    signal actionToastRequested(string heading, string message, string actionLabel, var onConfirm, var onDismiss, string iconName)
    signal actionPromptConfirmRequested()
    signal actionPromptDismissRequested()
    signal fileSavedAs(string fileUrl)
    signal inlineNoteSaved(string fileUrl)
    signal snapshotRequested(string fileUrl)
    signal noteLinkRequested(string fileUrl)
    signal editingFinished(bool discard)
    signal searchFocusRequested(bool focusReplace)

    SpanInspector { id: inspector }
    LocalNote { id: note }
    WebMediaStore {
        id: webMediaStore
        mediaFolderMode: GeneralSettings.mediaFolderMode
        mediaFolderPath: GeneralSettings.mediaFolderPath
    }
    DocumentDiskMonitor {
        id: diskMonitor
        fileUrl: root.canvasPreview || root.snapshotMode ? "" : root.fileUrl
        fileName: root.fileName
        modified: root.modified
        reloadBlocked: root.modalBlocked || !root.canSwitchDisplayMode || root.switchingDisplayMode
        diskChanged: () => note.diskChanged()
        hasLocalEdits: () => root.isDocumentModified()
        reloadFromDisk: () => root.reloadFromDisk()
    }
    DocumentAutoSave {
        id: autoSave
        pending: root.modified && root.fileUrl.length > 0 && !root.canvasPreview && !root.snapshotMode
        paused: root.modalBlocked || root.diskWarning.length > 0
            || editor.inputMethodComposing || editor.activeTableIsComposing()
        writeDocument: showError => root.saveDocument(undefined, showError)
    }

    // The video preview playing in the note. One player serves it, and the preview draws its frames.
    property string inlineVideoId: ""
    property string inlineVideoUrl: ""
    AudioOutput {
        id: inlineVideoAudio
        muted: true
    }
    MediaPlayer {
        id: inlineVideoPlayer
        audioOutput: inlineVideoAudio
        onErrorOccurred: (error, errorString) => {
            if (!root.inlineVideoId)
                return
            root.stopInlineVideo()
            root.fileError(qsTr("Could not play video"), errorString || qsTr("Unable to play video."))
        }
    }

    // Plays a video preview in place, muted at first, or resumes it when it is already loaded.
    function playInlineVideo(occurrenceId, fileUrl) {
        if (snapshotMode || !occurrenceId || !fileUrl)
            return
        if (inlineVideoId !== occurrenceId || inlineVideoUrl !== fileUrl) {
            stopInlineVideo()
            inlineVideoAudio.muted = true
            inlineVideoAudio.volume = 1
            inlineVideoId = occurrenceId
            inlineVideoUrl = fileUrl
            inlineVideoPlayer.source = fileUrl
        } else if (inlineVideoPlayer.duration > 0
            && inlineVideoPlayer.position >= inlineVideoPlayer.duration - 50) {
            inlineVideoPlayer.position = 0
        }
        inlineVideoPlayer.play()
    }

    // Removes the inline player and releases its file. The preview shows its poster again.
    function stopInlineVideo() {
        if (!inlineVideoId)
            return
        inlineVideoPlayer.stop()
        inlineVideoId = ""
        inlineVideoUrl = ""
        inlineVideoPlayer.source = ""
    }

    // Stops inline playback once its preview leaves the note or points at another file.
    function syncInlineVideo() {
        if (!inlineVideoId)
            return
        const playing = editor.renderedMedia.find(item => item && item.occurrenceId === inlineVideoId)
        if (!playing || playing.fileUrl !== inlineVideoUrl)
            stopInlineVideo()
    }

    // The preview delegate that shows an occurrence, or null when it has none.
    function mediaPreviewItem(occurrenceId) {
        for (let i = 0; i < mediaRepeater.count; ++i) {
            const item = mediaRepeater.itemAt(i)
            if (item && item.occurrenceId === occurrenceId)
                return item
        }
        return null
    }

    // What the media viewer needs to draw a preview while it flies between the note and the viewer.
    function mediaViewerCard(occurrenceId) {
        const item = mediaPreviewItem(occurrenceId)
        if (!item || !item.visible || item.mediaWidth <= 0 || item.mediaHeight <= 0)
            return null
        const cacheKey = item.remote || item.videoPlaceholder ? "" : item.cacheKey
        const remoteUrl = item.remoteReady ? item.fileUrl : ""
        if (!cacheKey && !remoteUrl)
            return null
        return {
            id: occurrenceId,
            kind: item.isVideo ? "video" : "image",
            cacheKey: cacheKey,
            remoteUrl: remoteUrl,
            aspect: item.mediaWidth / item.mediaHeight,
            delegate: mediaFlightCard
        }
    }

    // Where a preview shows its media, in the viewer. Null when it is not on screen.
    function mediaPreviewHome(card) {
        const item = mediaPreviewItem(card.id)
        const viewerItem = root.mediaViewer
        if (!item || !item.visible || !item.isReady || !viewerItem)
            return null
        const topLeft = item.mapToItem(editorScrollView, 0, 0)
        const bottomRight = item.mapToItem(editorScrollView, item.mediaWidth, item.mediaHeight)
        if (bottomRight.y <= 0 || topLeft.y >= editorScrollView.height
                || bottomRight.x <= 0 || topLeft.x >= editorScrollView.width)
            return null
        const start = item.mapToItem(viewerItem, 0, 0)
        const end = item.mapToItem(viewerItem, item.mediaWidth, item.mediaHeight)
        return {
            x: (start.x + end.x) / 2,
            y: (start.y + end.y) / 2,
            width: end.x - start.x,
            height: end.y - start.y,
            rotation: 0,
            lift: 0,
            shadow: 0
        }
    }

    MediaImageStore {
        id: mediaStore
        onMediaUpdated: function(generation, freshnessKey) {
            if (generation !== root.noteGeneration)
                return
            editor.mediaCacheRevision += 1
            if (root.readingMode && !root.switchingDisplayMode && root.isCurrentTab)
                root.preserveScrollForLayout()
            else
                Qt.callLater(editor.refreshMarkdown)
        }
    }

    Timer {
        id: attachmentsRefreshTimer
        interval: 120
        repeat: false
        onTriggered: root.refreshAttachments()
    }

    Timer {
        id: outlineRefreshTimer
        interval: 90
        repeat: false
        onTriggered: root.refreshOutline()
    }

    Timer {
        id: outlineActiveSyncTimer
        interval: 45
        repeat: false
        onTriggered: root.updateActiveOutlineHeading(true)
    }

    NumberAnimation {
        id: attachmentScrollAnim
        target: editorScrollView
        property: "contentY"
        duration: 220
        easing.type: Easing.OutCubic
    }

    NumberAnimation {
        id: outlineScrollAnim
        target: editorScrollView
        property: "contentY"
        duration: 220
        easing.type: Easing.OutCubic
        onFinished: root.outlineJumpScrollActive = false
    }

    function refreshOutline() {
        if (root.snapshotMode || root.embeddedInCanvas)
            return
        outlineRefreshTimer.stop()
        documentOutline = inspector.documentOutline(editor.text) || []
        updateActiveOutlineHeading(false)
    }

    function scheduleOutlineRefresh() {
        if (root.snapshotMode || root.embeddedInCanvas)
            return
        outlineRefreshTimer.restart()
    }

    function findActiveOutlineKeyForPos(pos) {
        const list = documentOutline || []
        if (list.length === 0)
            return ""
        let active = ""
        for (let i = 0; i < list.length; ++i) {
            const item = list[i]
            if (!item)
                continue
            if (item.start <= pos)
                active = item.key
            else
                break
        }
        return active
    }

    function updateActiveOutlineHeading(fromScroll) {
        if (root.snapshotMode || root.embeddedInCanvas)
            return
        const list = documentOutline || []
        if (list.length === 0) {
            activeOutlineKey = ""
            return
        }
        if (outlineJumpScrollActive)
            return

        let pos = -1
        if (!fromScroll && !root.readingMode && editor.activeFocus) {
            pos = editor.activeTableIndex >= 0 ? editor.activeCellDocumentPos() : editor.cursorPosition
        } else {
            const probeY = Math.max(0, Math.min(editor.height - 1,
                editorScrollView.contentY - editor.y + root.topInset + 56))
            const probeX = Math.max(0, Math.min(editor.width - 1, editor.textLeft + 4))
            pos = editor.positionAt(probeX, probeY)
        }
        activeOutlineKey = findActiveOutlineKeyForPos(pos)
    }

    function scrollToOutlinePosition(pos) {
        if (pos < 0 || pos > editor.length) {
            outlineJumpScrollActive = false
            return
        }
        const rect = editor.positionToRectangle(pos)
        if (rect.height <= 0 && editor.contentHeight <= 0) {
            outlineJumpScrollActive = false
            return
        }
        const docY = editor.y + rect.y
        const topSafe = root.topInset + Math.max(20, root.searchOverlayClearance) + 12
        const maxY = Math.max(0, editorScrollView.contentHeight - editorScrollView.height)
        const desiredY = Math.max(0, Math.min(maxY, docY - topSafe))
        if (Math.abs(desiredY - editorScrollView.contentY) < 0.5) {
            outlineJumpScrollActive = false
            return
        }
        editorScrollView.cancelFlick()
        attachmentScrollAnim.stop()
        searchScrollAnim.stop()
        outlineScrollAnim.stop()
        outlineScrollAnim.to = desiredY
        outlineScrollAnim.start()
    }

    function jumpToOutlineHeading(heading) {
        if (!heading)
            return
        if (mediaViewer.opened)
            mediaViewer.close()
        editor.clearActiveTableCell()
        const headingStart = Math.max(0, Math.min(heading.start !== undefined ? heading.start : 0, editor.length))
        const headingEnd = Math.max(headingStart, Math.min(heading.end !== undefined ? heading.end : headingStart, editor.length))
        const targetPos = Math.max(0, Math.min(heading.contentStart !== undefined ? heading.contentStart : headingStart, editor.length))

        activeOutlineKey = heading.key || ""
        outlineJumpScrollActive = true
        const expanded = !root.sourceMode && inspector.expandHeadingsForRange(editor.text, headingStart, headingEnd)
        if (!editor.readOnly) {
            editor.suppressCaretReveal = true
            editor.deselect()
            editor.cursorPosition = targetPos
            editor.previousCursorPosition = targetPos
            editor.forceActiveFocus()
            editor.suppressCaretReveal = false
        }
        if (expanded || !root.sourceMode)
            editor.refreshMarkdown()
        if (expanded)
            refreshOutline()
        Qt.callLater(function() {
            root.scrollToOutlinePosition(headingStart)
        })
    }

    function toggleOutlineHeadingCollapse(headingIndex) {
        if (headingIndex < 0 || root.sourceMode)
            return
        editor.toggleHeadingCollapse(headingIndex)
    }

    function refreshAttachments() {
        if (root.snapshotMode || root.embeddedInCanvas)
            return
        attachmentsRefreshTimer.stop()
        const list = inspector.documentAttachments(editor.text, note.noteDirectory(), root.workspaceDirectory) || []
        let missing = 0
        for (let i = 0; i < list.length; ++i) {
            if (list[i] && list[i].isMissing)
                missing += 1
        }
        missingAttachmentCount = missing
        documentAttachments = list
    }

    function scheduleAttachmentsRefresh() {
        if (root.snapshotMode || root.embeddedInCanvas)
            return
        attachmentsRefreshTimer.restart()
    }

    function scrollToAttachmentPosition(pos) {
        if (pos < 0 || pos > editor.length)
            return
        const rect = editor.positionToRectangle(pos)
        if (rect.height <= 0 && editor.contentHeight <= 0)
            return
        const docY = editor.y + rect.y
        const docH = Math.max(rect.height, 24)
        const topSafe = root.topInset + Math.max(24, root.searchOverlayClearance)
        const bottomSafe = 28
        const maxY = Math.max(0, editorScrollView.contentHeight - editorScrollView.height)
        const usableHeight = Math.max(40, editorScrollView.height - topSafe - bottomSafe)
        const desiredY = Math.max(0, Math.min(maxY, docY - topSafe - (usableHeight - docH) * 0.32))
        if (Math.abs(desiredY - editorScrollView.contentY) < 0.5)
            return
        editorScrollView.cancelFlick()
        attachmentScrollAnim.stop()
        attachmentScrollAnim.to = desiredY
        attachmentScrollAnim.start()
    }

    function documentSourceText() {
        return editor.text
    }

    function selectedTextForGlobalSearch() {
        const editorFocused = editor.activeFocus || editor.activeTableIndex >= 0
        if (!editorFocused)
            return ""
        const text = selectedTextForSearch()
        if (!text || text.length > 200)
            return ""
        return text
    }

    function jumpToGlobalSearchMatch(start, end) {
        if (mediaViewer.opened)
            mediaViewer.close()
        editor.clearActiveTableCell()
        const clampedStart = Math.max(0, Math.min(start, editor.length))
        const clampedEnd = Math.max(clampedStart, Math.min(end, editor.length))
        const expanded = !root.sourceMode && inspector.expandHeadingsForRange(editor.text, clampedStart, clampedEnd)
        editor.suppressCaretReveal = true
        editor.select(clampedStart, clampedEnd)
        editor.previousCursorPosition = clampedEnd
        editor.forceActiveFocus()
        editor.suppressCaretReveal = false
        if (expanded || !root.sourceMode)
            editor.refreshMarkdown()
        Qt.callLater(function() {
            if (editor.contentHeight > 0) {
                root.scrollToAttachmentPosition(clampedStart)
            } else {
                Qt.callLater(function() {
                    root.scrollToAttachmentPosition(clampedStart)
                })
            }
        })
    }

    function jumpToAttachmentOccurrence(occurrence) {
        const { start, end } = occurrence
        if (mediaViewer.opened)
            mediaViewer.close()
        editor.clearActiveTableCell()
        const clampedStart = Math.max(0, Math.min(start, editor.length))
        const clampedEnd = Math.max(clampedStart, Math.min(end, editor.length))
        const expanded = !root.sourceMode && inspector.expandHeadingsForRange(editor.text, clampedStart, clampedEnd)
        if (!editor.readOnly) {
            editor.suppressCaretReveal = true
            editor.select(clampedStart, clampedEnd)
            editor.previousCursorPosition = clampedEnd
            editor.forceActiveFocus()
            editor.suppressCaretReveal = false
        }
        if (expanded || !root.sourceMode)
            editor.refreshMarkdown()
        Qt.callLater(function() {
            root.scrollToAttachmentPosition(clampedStart)
        })
    }

    function previewAttachment(attachment, sequenceItems) {
        if (!attachment || !attachment.canPreview || !attachment.fileUrl)
            return
        editorScrollView.cancelFlick()
        editor.savedViewerSelectionStart = editor.selectionStart
        editor.savedViewerSelectionEnd = editor.selectionEnd
        editor.savedViewerCursorPosition = editor.cursorPosition
        const items = sequenceItems || []
        let targetIndex = -1
        for (let i = 0; i < items.length; ++i) {
            if (items[i].id === attachment.id || items[i].fileUrl === attachment.fileUrl) {
                targetIndex = i
                break
            }
        }
        if (targetIndex >= 0)
            root.mediaViewer.openMediaSequence(items, targetIndex)
        else
            root.mediaViewer.openMedia(attachment.fileUrl, attachment.alt || "", attachment.fileName || "", !!attachment.isVideo)
    }

    function notifyMetadata() {
        if (tabId > 0)
            metadataChanged(tabId, noteName || qsTr("Untitled"), noteUrl, modified)
    }

    function updateModified() {
        const nextModified = isDocumentModified()
        if (modified !== nextModified) {
            modified = nextModified
            notifyMetadata()
        }
    }

    function isDocumentModified() {
        return canvasTextObject ? canvasTextModified : note.isModified(editor.textDocument)
    }

    function snapshotRevision() {
        return note.snapshotRevision(snapshotWorkspace)
    }

    function snapshotMatches(revision) {
        return note.snapshotMatches(snapshotWorkspace, revision)
    }

    function saveSnapshot(image, revision, style, width, height, pixelScale) {
        return note.saveSnapshot(snapshotWorkspace, image, revision, style, width, height,
            pageCornerRadius * pixelScale)
    }

    function requestSnapshot() {
        if (!snapshotMode && !embeddedInCanvas)
            snapshotRequested(noteUrl)
    }

    function snapshotReady() {
        return snapshotMediaReady() && editor.renderedMath.every((_, index) =>
            mathRepeater.itemAt(index)?.status === Image.Ready)
    }

    function snapshotMediaReady() {
        return editor.renderedMedia.every((item, index) =>
            (!item.freshnessKey || editor.mediaMetrics[item.occurrenceId]?.status !== "loading")
            && mediaRepeater.itemAt(index)?.playGlyphReady)
            && mediaLayoutConsistent() && canvasScrollSettled()
    }

    // True when every loaded preview has the height the text layout reserves for it. A preview
    // can draw at its new size one refresh before the text makes room for it, covering the text
    // and media below; a capture taken then keeps that overlap, so ask for the refresh and wait.
    function mediaLayoutConsistent() {
        const consistent = !editor.markdownDirty && editor.renderedMedia.every(item => {
            const metrics = item.freshnessKey ? editor.mediaMetrics[item.occurrenceId] : null
            if (!metrics || metrics.status !== "ready" || !(metrics.totalHeight > 0))
                return true
            const height = Math.ceil(metrics.totalHeight)
            // Active and inline previews also reserve the gap around them.
            return item.active ? item.reservedHeight >= height : item.reservedHeight === height
        })
        if (!consistent)
            Qt.callLater(editor.refreshMarkdown)
        return consistent
    }

    // Media that has not loaded yet, such as files still downloading from iCloud.
    function snapshotPendingMedia() {
        return editor.renderedMedia
            .filter(item => item.freshnessKey && editor.mediaMetrics[item.occurrenceId]?.status === "loading")
            .map(item => item.fileUrl)
    }

    // The scroll position as a text anchor, which survives resizes that move pixel offsets, or null at the top.
    function currentCanvasScrollAnchor() {
        const scrollY = Math.max(0, editorScrollView.contentY)
        if (scrollY < 0.5)
            return null
        const visibleY = scrollY + topInset - editor.y
        const position = editor.positionAt(editor.textLeft, visibleY)
        const line = editor.positionToRectangle(position)
        return { position, offset: Math.round(Math.max(0, visibleY - line.y) * 100) / 100 }
    }

    function canvasScrollTarget() {
        const anchor = canvasScrollAnchor
        if (!anchor)
            return 0
        const maxY = Math.max(0, editorScrollView.contentHeight - editorScrollView.height)
        const line = editor.positionToRectangle(Math.max(0, Math.min(anchor.position, editor.length)))
        const targetY = editor.y + line.y + Math.min(anchor.offset, Math.max(0, line.height - 1)) - topInset
        return Math.max(0, Math.min(targetY, maxY))
    }

    // A Markdown card stays at its anchor while its layout changes, for example as media loads and
    // takes its height: always while it is not being edited, and after loading until the reader takes over.
    function applyCanvasScroll() {
        if (!canvasMarkdownCard || !(canvasPreview || canvasScrollPending))
            return
        const targetY = canvasScrollTarget()
        if (Math.abs(editorScrollView.contentY - targetY) < 0.5)
            return
        applyingCanvasScroll = true
        editorScrollView.contentY = targetY
        applyingCanvasScroll = false
    }

    function canvasScrollSettled() {
        if (!canvasMarkdownCard || !(canvasPreview || canvasScrollPending)
            || Math.abs(editorScrollView.contentY - canvasScrollTarget()) < 0.5)
            return true
        applyCanvasScroll()
        return false
    }

    function restoreCanvasText() {
        const source = canvasTextSource.replace(/\r\n?/g, "\n")
        if (editor.text !== source)
            editor.text = source
        loadedCanvasText = editor.text
        inspector.resetDocumentUndo(editor.textDocument)
        editor.syncUndoState()
    }

    function sourceEdited() {
        if (finishingCanvasEdit)
            return
        updateModified()
        autoSave.documentEdited()
    }

    function flushAutoSave() {
        updateModified()
        autoSave.flush()
    }

    function initialDisplayMode() {
        if (snapshotMode)
            return "reading"
        return !embeddedInCanvas && MarkdownEditorSettings.defaultSourceMode ? "source" : "live"
    }

    function loadFile(url, silent, reuseLayout) {
        const result = note.openFile(url)
        if (result.error) {
            if (!silent)
                fileError(qsTr("Could not open file"), result.error)
            return false
        }

        // Reopening a canvas card checks the file on disk without rebuilding the same layout.
        if (reuseLayout && noteUrl === note.fileUrl() && editor.text === result.source.replace(/\r\n?/g, "\n")) {
            inspector.resetDocumentUndo(editor.textDocument)
            editor.syncUndoState()
            requestSnapshot()
            return true
        }

        noteGeneration += 1
        modeSwitchScrollY = -1
        editor.suppressCaretReveal = false
        displayMode = initialDisplayMode()
        mediaStore.setNoteGeneration(noteGeneration)
        inspector.resetMediaState()

        // Assigning identical text is a no-op and would keep the previous note's undo history.
        if (searchOpened)
            dismissSearch(false)
        editor.clearActiveTableCell()
        editor.tableHeights = ({})
        editor.renderedTables = []
        editor.renderedListMarkers = []
        editor.renderedHeadings = []
        editor.renderedCodeBlocks = []
        slashCommandPopup.dismiss()
        noteLinkPopup.dismiss()
        if (codeLanguagePopup.opened)
            codeLanguagePopup.close()
        editor.mediaHeights = ({})
        editor.mediaMetrics = ({})
        editor.renderedMedia = []
        editor.renderedMath = []
        if (editor.text === result.source)
            editor.text = result.source.length ? "" : "\n"
        editor.text = result.source
        editor.lastSyncedText = editor.text
        inspector.resetDocumentUndo(editor.textDocument)
        editor.syncUndoState()
        note.rememberSource(editor.textDocument)
        noteName = note.fileName()
        noteUrl = note.fileUrl()
        if (!snapshotMode)
            inspector.setNoteFileUrl(noteUrl)
        editor.cursorPosition = 0
        editor.previousCursorPosition = 0
        editor.deselect()
        modified = note.isModified(editor.textDocument)
        notifyMetadata()
        requestSnapshot()
        Qt.callLater(editor.refreshMarkdown)
        Qt.callLater(root.refreshAttachments)
        Qt.callLater(root.refreshOutline)
        canvasScrollPending = canvasMarkdownCard
        applyCanvasScroll()
        Qt.callLater(root.applyCanvasScroll)
        return true
    }

    function saveDocument(url, showError = true) {
        const hadChanges = isDocumentModified()
        const error = url === undefined ? note.saveFile(editor.textDocument)
                                        : note.saveFileAs(url, editor.textDocument)
        if (error) {
            if (url === undefined && isDocumentModified())
                diskMonitor.check()
            if (showError && (url !== undefined || !diskWarning.length))
                fileError(qsTr("Could not save note"), error)
            return false
        }
        noteName = note.fileName()
        noteUrl = note.fileUrl()
        modified = note.isModified(editor.textDocument)
        notifyMetadata()
        if (url !== undefined) {
            inspector.bindNoteFileUrl(noteUrl)
            fileSavedAs(noteUrl)
            Qt.callLater(editor.refreshMarkdown)
            Qt.callLater(root.refreshAttachments)
        }
        if (embeddedInCanvas && hadChanges)
            inlineNoteSaved(noteUrl)
        if (hadChanges || url !== undefined)
            requestSnapshot()
        return true
    }

    function checkDiskForChanges() {
        diskMonitor.check()
    }

    function reloadFromDisk() {
        const position = editor.cursorPosition
        const start = editor.selectionStart
        const end = editor.selectionEnd
        const mode = displayMode
        const scroll = editorScrollView.contentY
        if (!loadFile(fileUrl, true, true))
            return false
        displayMode = mode
        editorScrollView.cancelFlick()
        editor.cursorPosition = Math.min(position, editor.length)
        if (start !== end) {
            const anchor = position === start ? end : start
            editor.select(Math.min(anchor, editor.length), editor.cursorPosition)
        }
        Qt.callLater(() => {
            editorScrollView.contentY = Math.min(scroll,
                Math.max(0, editorScrollView.contentHeight - editorScrollView.height))
        })
        return true
    }

    function relocateFile(newUrl) {
        const oldUrl = note.fileUrl()
        if (!note.rebindFilePath(newUrl))
            return false
        noteName = note.fileName()
        noteUrl = note.fileUrl()
        inspector.relocateNoteFileUrl(oldUrl, noteUrl)
        notifyMetadata()
        requestSnapshot()
        Qt.callLater(editor.refreshMarkdown)
        Qt.callLater(root.refreshAttachments)
        Qt.callLater(root.refreshOutline)
        return true
    }

    function canOpenLink(url) {
        return /^(https?:|mailto:)/i.test(url)
            || (/^file:.*\.(md|markdown|txt)$/i.test(url) && url !== noteUrl)
    }

    function openLink(url) {
        if (!canOpenLink(url))
            return
        if (/^file:/i.test(url))
            noteLinkRequested(url)
        else
            Qt.openUrlExternally(url)
    }

    function isSourceMediaHoverActive(key) {
        return sourceMediaHoverAllowed
            && editorHoverHandler.hovered
            && hoveredSourceMedia !== null
            && hoveredSourceMedia.key === key
    }

    function sourceMediaAnchorRect(key, targetItem) {
        if (!targetItem || !hoveredSourceMedia || hoveredSourceMedia.key !== key)
            return null
        const docLen = editor.length
        const start = Math.max(0, Math.min(hoveredSourceMedia.start, docLen))
        const end = Math.max(start, Math.min(hoveredSourceMedia.end, docLen))
        const startRect = editor.positionToRectangle(start)
        const lastCharRect = editor.positionToRectangle(Math.max(start, end - 1))
        if (startRect.height <= 0 && lastCharRect.height <= 0)
            return null

        let localX = startRect.x
        let localY = startRect.y
        let localW = 24
        let localH = Math.max(16, startRect.height)

        if (Math.abs(startRect.y - lastCharRect.y) < 1) {
            const afterRect = end <= docLen ? editor.positionToRectangle(end) : lastCharRect
            const rightX = (Math.abs(afterRect.y - startRect.y) < 1 && afterRect.x > startRect.x)
                ? afterRect.x
                : Math.max(lastCharRect.x + 8, startRect.x + 24)
            localX = startRect.x
            localY = startRect.y
            localW = Math.max(24, rightX - startRect.x)
            localH = Math.max(16, startRect.height)
        } else {
            const hoverPos = editor.positionAt(hoveredSourceMedia.hoverX, hoveredSourceMedia.hoverY)
            const hoverRect = editor.positionToRectangle(hoverPos)
            localX = Math.max(editor.textLeft, hoveredSourceMedia.hoverX - 24)
            localY = hoverRect.y
            localW = 48
            localH = Math.max(16, hoverRect.height)
        }

        const inRootTop = editor.mapToItem(root, localX, localY)
        const inRootBottom = editor.mapToItem(root, localX + localW, localY + localH)
        if (inRootBottom.y <= root.topInset || inRootTop.y >= root.height)
            return null

        const mappedTL = editor.mapToItem(targetItem, localX, localY)
        const mappedBR = editor.mapToItem(targetItem, localX + localW, localY + localH)
        return {
            x: Math.min(mappedTL.x, mappedBR.x),
            y: Math.min(mappedTL.y, mappedBR.y),
            width: Math.max(1, Math.abs(mappedBR.x - mappedTL.x)),
            height: Math.max(1, Math.abs(mappedBR.y - mappedTL.y))
        }
    }

    function dismissSourceMediaHover(immediate, recordAcceleration) {
        const hadHovered = hoveredSourceMedia !== null
        hoveredSourceMedia = null
        if (hadHovered && tooltipHost && typeof tooltipHost.dismissEditorMediaPreview === "function")
            tooltipHost.dismissEditorMediaPreview(!!immediate, !!recordAcceleration)
    }

    function updateSourceMediaHover(forceImmediate) {
        if (!sourceMediaHoverAllowed || !editorHoverHandler.hovered
                || !tooltipHost || typeof tooltipHost.handleEditorMediaHoverEntered !== "function") {
            if (hoveredSourceMedia !== null) {
                const prevKey = hoveredSourceMedia.key
                hoveredSourceMedia = null
                if (tooltipHost && typeof tooltipHost.handleEditorMediaHoverExited === "function")
                    tooltipHost.handleEditorMediaHoverExited(prevKey)
            }
            return
        }

        const pt = editorHoverHandler.point.position
        const media = editor.mediaLinkAt(pt.x, pt.y)
        if (!media) {
            if (hoveredSourceMedia !== null) {
                const prevKey = hoveredSourceMedia.key
                hoveredSourceMedia = null
                tooltipHost.handleEditorMediaHoverExited(prevKey)
            }
            return
        }

        const key = "media:" + root.tabId + ":" + media.start + ":" + media.end + ":" + (media.fileUrl || media.fileName)
        if (hoveredSourceMedia && hoveredSourceMedia.key === key) {
            hoveredSourceMedia.hoverX = pt.x
            hoveredSourceMedia.hoverY = pt.y
            if (forceImmediate || root.linkModifierHeld)
                tooltipHost.promoteEditorMediaHoverImmediate(key)
            return
        }

        const next = {
            key: key,
            start: media.start,
            end: media.end,
            fileUrl: media.fileUrl || "",
            fileName: media.fileName || "",
            alt: media.alt || "",
            kind: media.kind || "image",
            isVideo: !!media.isVideo,
            isRemote: !!media.isRemote,
            isMissing: !!media.isMissing,
            canPreview: !!media.canPreview,
            hoverX: pt.x,
            hoverY: pt.y
        }
        hoveredSourceMedia = next
        tooltipHost.handleEditorMediaHoverEntered(
            next.key,
            next.fileUrl,
            next.kind,
            next.isMissing,
            next.isRemote,
            root,
            !!(forceImmediate || root.linkModifierHeld))
    }

    function focusEditor() {
        if (!isCurrentTab)
            return
        if (mediaViewer.opened)
            mediaViewer.focusViewer()
        else if (!focusInlineVideo())
            editor.forceActiveFocus()
    }

    // Gives the keyboard back to the video playing in place. False when none plays.
    function focusInlineVideo() {
        const item = inlineVideoId ? mediaPreviewItem(inlineVideoId) : null
        if (!item || !item.inlineVideo)
            return false
        item.forceActiveFocus()
        return true
    }

    function focusAt(point) {
        stopInlineVideo()
        editor.refreshMarkdown()
        const local = editor.mapFromItem(root, point)
        editor.cursorPosition = editor.positionAt(local.x, local.y)
        editor.previousCursorPosition = editor.cursorPosition
        focusEditor()
    }

    function focusCanvasText() {
        editor.cursorPosition = editor.length
        editor.previousCursorPosition = editor.cursorPosition
        focusEditor()
    }

    function selectAllCanvasText() {
        editor.selectAll()
    }

    function refreshMarkdown() {
        editor.refreshMarkdown()
    }

    function refreshMediaStatus() {
        if (root.snapshotMode || root.embeddedInCanvas)
            return
        inspector.invalidateFormattingCache()
        editor.refreshMarkdown()
    }

    function dropSidebarFiles(urls, point) {
        const embeds = urls.map(url => note.mediaEmbed(url)).filter(embed => embed.length > 0)
        if (!embeds.length)
            return

        const dropPoint = editor.mapFromItem(root, point.x, point.y)
        const hit = editor.positionAt(dropPoint.x, dropPoint.y)
        const source = editor.text
        const lineEnd = source.indexOf("\n", Math.max(0, hit))
        const position = lineEnd < 0 ? editor.length : lineEnd
        // Keep the embeds on standalone lines without splitting the hovered text line.
        const prefix = position === 0 ? "" : (source[position - 1] === "\n" ? "\n" : "\n\n")
        const hasBlankLineAfter = source.startsWith("\n\n", position)
        const insertion = prefix + embeds.join("\n") + (hasBlankLineAfter ? "" : "\n")
        editor.clearActiveTableCell()
        editor.deselect()
        editor.insert(position, insertion)
        editor.cursorPosition = position + insertion.length + (hasBlankLineAfter ? 1 : 0)
        editor.forceActiveFocus()
    }

    function resolveWebMediaRoot() {
        if (root.workspaceDirectory && root.workspaceDirectory.length > 0)
            return root.workspaceDirectory
        const noteDir = note.noteDirectory()
        if (noteDir && noteDir.length > 0)
            return noteDir
        return ""
    }

    function adjustPendingWebMediaPositions(oldText, newText) {
        if (!pendingWebMediaJobs.length)
            return
        let prefix = 0
        const minLen = Math.min(oldText.length, newText.length)
        while (prefix < minLen && oldText.charCodeAt(prefix) === newText.charCodeAt(prefix))
            prefix += 1
        let suffix = 0
        while (suffix < (minLen - prefix)
               && oldText.charCodeAt(oldText.length - 1 - suffix)
                  === newText.charCodeAt(newText.length - 1 - suffix)) {
            suffix += 1
        }
        const oldEnd = oldText.length - suffix
        const newEnd = newText.length - suffix
        const delta = newText.length - oldText.length
        const updated = []
        for (let i = 0; i < pendingWebMediaJobs.length; ++i) {
            const job = pendingWebMediaJobs[i]
            let pos = job.position
            if (pos >= oldEnd)
                pos += delta
            else if (pos > prefix)
                pos = newEnd
            pos = Math.max(0, Math.min(newText.length, pos))
            updated.push(Object.assign({}, job, { position: pos }))
        }
        pendingWebMediaJobs = updated
    }

    function findWebMediaJob(jobId) {
        for (let i = 0; i < pendingWebMediaJobs.length; ++i) {
            if (pendingWebMediaJobs[i].id === jobId)
                return pendingWebMediaJobs[i]
        }
        return null
    }

    function removeWebMediaJob(jobId, releasePayload = true) {
        const next = []
        let removed = null
        for (let i = 0; i < pendingWebMediaJobs.length; ++i) {
            if (pendingWebMediaJobs[i].id === jobId)
                removed = pendingWebMediaJobs[i]
            else
                next.push(pendingWebMediaJobs[i])
        }
        if (removed && releasePayload && removed.directPayloadId)
            webMediaDropArea.releaseDirectPayload(removed.directPayloadId)
        pendingWebMediaJobs = next
        return removed
    }

    function updateWebMediaJobProgress(jobId, received, total) {
        let changed = false
        const next = pendingWebMediaJobs.map(job => {
            if (job.id !== jobId)
                return job
            changed = true
            return Object.assign({}, job, { received: received, total: total })
        })
        if (changed)
            pendingWebMediaJobs = next
    }

    function insertWebMediaEmbedAt(pos, embed) {
        if (!embed || !embed.length)
            return
        const source = editor.text
        const clampedPos = Math.max(0, Math.min(source.length, pos))
        editor.clearActiveTableCell()
        editor.deselect()

        let insertion = embed
        let nextCursor = clampedPos + embed.length
        if (!root.sourceMode) {
            const before = clampedPos > 0 ? source.charAt(clampedPos - 1) : "\n"
            const after = clampedPos < source.length ? source.charAt(clampedPos) : "\n"
            const needLeading = before !== "\n"
            const needTrailing = after !== "\n"
            insertion = (needLeading ? "\n" : "") + embed + (needTrailing ? "\n" : "")
            nextCursor = clampedPos + insertion.length
            if (!needTrailing && clampedPos < source.length && source.charAt(clampedPos) === "\n")
                nextCursor = Math.min(source.length + insertion.length, clampedPos + insertion.length + 1)
        }
        editor.insert(clampedPos, insertion)
        editor.cursorPosition = Math.max(0, Math.min(editor.length, nextCursor))
        editor.previousCursorPosition = editor.cursorPosition
        editor.forceActiveFocus()
        Qt.callLater(editor.refreshMarkdown)
        root.scheduleAttachmentsRefresh()
    }

    function tryDirectFallbackForJob(job, fallbackError) {
        if (!job || !job.directPayloadId || job.isVideo)
            return false
        const tempPath = webMediaDropArea.writeDirectPayloadToTempFile(job.directPayloadId)
        webMediaDropArea.releaseDirectPayload(job.directPayloadId)
        if (!tempPath || !tempPath.length)
            return false
        const result = webMediaStore.finalizeDownloadedFile(
            tempPath, job.targetRoot, "", "", job.directMimeType || "image/png",
            job.alt || "", note.noteDirectory(), root.workspaceDirectory)
        if (result && result.ok) {
            insertWebMediaEmbedAt(job.position, result.markdownEmbed)
            return true
        }
        return false
    }

    function finishWebMediaResult(jobId, result, allowDirectFallback = false) {
        const job = removeWebMediaJob(jobId, !allowDirectFallback)
        if (!job)
            return
        if (result && result.ok) {
            if (allowDirectFallback && job.directPayloadId)
                webMediaDropArea.releaseDirectPayload(job.directPayloadId)
            insertWebMediaEmbedAt(job.position, result.markdownEmbed)
            return
        }
        if (allowDirectFallback && tryDirectFallbackForJob(job, result?.error))
            return
        if (allowDirectFallback && job.directPayloadId)
            webMediaDropArea.releaseDirectPayload(job.directPayloadId)
        toastRequested(
            qsTr("Could not import media"),
            (result && result.error) || qsTr("The dropped media could not be saved."),
            true)
    }

    function finishDirectWebMediaJob(jobId) {
        const job = findWebMediaJob(jobId)
        if (!job)
            return
        const tempPath = webMediaDropArea.writeDirectPayloadToTempFile(job.directPayloadId)
        if (!tempPath || !tempPath.length) {
            finishWebMediaResult(jobId, { ok: false, error: qsTr("Could not read dropped image data.") }, false)
            return
        }
        const result = webMediaStore.finalizeDownloadedFile(
            tempPath, job.targetRoot, "", "", job.directMimeType || "image/png",
            job.alt || "", note.noteDirectory(), root.workspaceDirectory)
        finishWebMediaResult(jobId, result, false)
    }

    function formatWebMediaSource(candidate) {
        if (!candidate)
            return ""
        const rawUrl = (candidate.url || "").trim()
        if (rawUrl.length > 0) {
            if (/^data:/i.test(rawUrl))
                return candidate.alt || qsTr("From clipboard")
            if (/^file:/i.test(rawUrl))
                return candidate.label || rawUrl.split("/").pop()
            const cleaned = rawUrl
                .replace(/^https?:\/\/(?:www\.)?/i, "")
                .replace(/[?#].*$/, "")
                .replace(/\/+$/, "")
            const xMatch = cleaned.match(/^((?:x|twitter)\.com\/[^/]+)\/status\/\d+/i)
            if (xMatch)
                return xMatch[1]
            return cleaned || rawUrl
        }
        if (candidate.kind === "direct")
            return candidate.alt || qsTr("From clipboard")
        return candidate.label || ""
    }

    function startWebMediaCandidates(insertPos, candidates, directPayloadId, directMimeType) {
        const targetRoot = resolveWebMediaRoot()
        if (!targetRoot.length) {
            if (directPayloadId)
                webMediaDropArea.releaseDirectPayload(directPayloadId)
            toastRequested(
                qsTr("Cannot save media"),
                qsTr("Save this note or open a Space before inserting media."),
                true)
            return
        }

        const clampedPos = Math.max(0, Math.min(editor.length, insertPos))
        const assignDirectToFirst = directPayloadId.length > 0 && candidates.length === 1
        if (directPayloadId.length > 0 && !assignDirectToFirst)
            webMediaDropArea.releaseDirectPayload(directPayloadId)

        const added = []
        for (let i = 0; i < candidates.length; ++i) {
            const cand = candidates[i]
            const jobId = "note-media-" + (nextWebMediaJobSeq++)
            added.push({
                id: jobId,
                position: clampedPos,
                label: cand.label || (cand.isVideo ? qsTr("video") : qsTr("image")),
                alt: cand.alt || "",
                isVideo: !!cand.isVideo,
                received: 0,
                total: -1,
                targetRoot: targetRoot,
                directPayloadId: (assignDirectToFirst && i === 0) ? directPayloadId : "",
                directMimeType: (assignDirectToFirst && i === 0) ? directMimeType : "",
                candidate: cand
            })
        }
        pendingWebMediaJobs = pendingWebMediaJobs.concat(added)

        for (let i = 0; i < added.length; ++i) {
            const job = added[i]
            const cand = job.candidate
            if (cand.kind === "remote") {
                webMediaDropArea.startDownload(job.id, cand.url, cand.referer || "", !!cand.isVideo)
            } else if (cand.kind === "data_uri") {
                Qt.callLater(() => {
                    const res = webMediaStore.saveDataUri(
                        cand.url, job.targetRoot, cand.alt || "", note.noteDirectory(), root.workspaceDirectory)
                    root.finishWebMediaResult(job.id, res, false)
                })
            } else if (cand.kind === "local_file") {
                Qt.callLater(() => {
                    const res = webMediaStore.importLocalFile(
                        cand.url, job.targetRoot, cand.alt || "", note.noteDirectory(), root.workspaceDirectory)
                    root.finishWebMediaResult(job.id, res, false)
                })
            } else if (cand.kind === "direct") {
                Qt.callLater(() => root.finishDirectWebMediaJob(job.id))
            }
        }
    }

    function handleWebMediaDropped(x, y, html, urls, text, directPayloadId, directMimeType) {
        let candidates = []
        try {
            candidates = JSON.parse(webMediaStore.extractCandidates(
                html, urls, text, directPayloadId.length > 0, directMimeType) || "[]")
        } catch (e) {
            candidates = []
        }
        if (!candidates.length) {
            if (directPayloadId)
                webMediaDropArea.releaseDirectPayload(directPayloadId)
            return
        }

        const dropPoint = editor.mapFromItem(webMediaDropArea, x, y)
        const dropPos = Math.max(0, Math.min(editor.length, editor.positionAt(dropPoint.x, dropPoint.y)))
        startWebMediaCandidates(dropPos, candidates, directPayloadId, directMimeType)
    }

    function clipboardHasWebMedia() {
        if (!root.acceptsWebMediaDrop)
            return false
        const clip = webMediaDropArea.readClipboard()
        const directPayloadId = clip.directPayloadId || ""
        const hasDirect = directPayloadId.length > 0
        if (directPayloadId)
            webMediaDropArea.releaseDirectPayload(directPayloadId)
        if (hasDirect)
            return true
        const urls = clip.urls || []
        return urls.some(u => /^file:/i.test((u || "").trim()))
    }

    // Returns whether the clipboard had media to offer in a markdown note.
    function promptPasteWebMedia() {
        if (!root.acceptsWebMediaDrop || editor.readOnly || editor.inputMethodComposing)
            return false
        const clip = webMediaDropArea.readClipboard()
        const html = clip.html || ""
        const urls = clip.urls || []
        const text = clip.text || ""
        const directPayloadId = clip.directPayloadId || ""
        const directMimeType = clip.directMimeType || ""

        // Do not hijack rich-text prose copied from a webpage just because its HTML has an <img>.
        const trimmedText = text.trim()
        const hasFileUrls = urls.some(u => /^file:/i.test((u || "").trim()))
        if (trimmedText.length > 0 && !directPayloadId.length && !hasFileUrls) {
            const lines = trimmedText.split(/\r?\n/)
                .map(line => line.trim())
                .filter(line => line.length > 0)
            const allUrls = lines.length > 0
                && lines.every(line => /^(?:https?:\/\/\S+|data:|file:)/i.test(line))
            if (!allUrls)
                return false
        }

        let candidates = []
        try {
            candidates = JSON.parse(webMediaStore.extractCandidates(
                html, urls, text, directPayloadId.length > 0, directMimeType) || "[]")
        } catch (e) {
            candidates = []
        }
        if (!candidates.length) {
            if (directPayloadId)
                webMediaDropArea.releaseDirectPayload(directPayloadId)
            return false
        }

        const first = candidates[0]
        const isDirect = first.kind === "direct" || first.kind === "local_file"
        const heading = candidates.length > 1
            ? qsTr("Download %1 media items?").arg(candidates.length)
            : first.isVideo
                ? (isDirect ? qsTr("Insert video?") : qsTr("Download video?"))
                : (isDirect ? qsTr("Save image?") : qsTr("Download image?"))
        const message = candidates.length > 1
            ? candidates.slice(0, 3).map(c => c.label).join(", ")
            : formatWebMediaSource(first)
        const actionLabel = (candidates.length === 1 && isDirect)
            ? qsTr("Insert")
            : qsTr("Download")
        const iconName = candidates.length > 1
            ? "download"
            : (first.isVideo ? "video" : "image")

        const selStart = Math.min(editor.selectionStart, editor.selectionEnd)
        const selEnd = Math.max(editor.selectionStart, editor.selectionEnd)
        const cursorAtPrompt = editor.cursorPosition
        actionToastRequested(
            heading,
            message,
            actionLabel,
            () => {
                let insertPos = Math.max(0, Math.min(editor.length, cursorAtPrompt))
                if (selStart !== selEnd
                        && Math.min(editor.selectionStart, editor.selectionEnd) === selStart
                        && Math.max(editor.selectionStart, editor.selectionEnd) === selEnd) {
                    editor.remove(selStart, selEnd)
                    insertPos = selStart
                }
                root.startWebMediaCandidates(insertPos, candidates, directPayloadId, directMimeType)
            },
            () => {
                if (directPayloadId)
                    webMediaDropArea.releaseDirectPayload(directPayloadId)
            },
            iconName)
        return true
    }

    function captureScrollAnchor() {
        modeSwitchScrollY = Math.max(0, editorScrollView.contentY)
        const visibleY = modeSwitchScrollY + topInset - editor.y
        modeSwitchPosition = -1
        if (modeSwitchScrollY > 0 && visibleY >= editor.positionToRectangle(0).y) {
            modeSwitchPosition = editor.positionAt(editor.textLeft, visibleY)
            const line = editor.positionToRectangle(modeSwitchPosition)
            modeSwitchLineOffset = Math.max(0, visibleY - line.y)
        }
    }

    function preserveScrollForLayout() {
        captureScrollAnchor()
        Qt.callLater(finishDisplayModeSwitch)
    }

    function setDisplayMode(mode) {
        if (!canSwitchDisplayMode || mode === displayMode)
            return

        editorScrollView.cancelFlick()
        if (!switchingDisplayMode)
            captureScrollAnchor()
        editor.suppressCaretReveal = true

        const table = editor.activeTableData()
        const tableView = table && tableRepeater.itemAt(editor.activeTableIndex)
        const cellSelection = tableView ? tableView.currentCellSelection() : null
        const backwards = editor.selectionStart !== editor.selectionEnd &&
            editor.cursorPosition === editor.selectionStart
        let start = backwards ? editor.selectionEnd : editor.selectionStart
        let end = editor.cursorPosition
        if (cellSelection) {
            const mapped = inspector.sourceTableSelection(
                editor.text, table.start, editor.activeTableRow, editor.activeTableCol,
                cellSelection.start, cellSelection.end)
            start = mapped && mapped.start !== undefined ? mapped.start : editor.activeCellDocumentPos()
            end = mapped && mapped.end !== undefined ? mapped.end : start
        }

        if (codeLanguagePopup.opened)
            codeLanguagePopup.close()
        slashCommandPopup.dismiss()
        noteLinkPopup.dismiss()
        editor.clearActiveTableCell()
        displayMode = mode
        const previewCell = mode === "live" ? inspector.prepareLivePreview(editor.text, start, end) : null

        editor.forceActiveFocus()
        if (start === end) {
            editor.cursorPosition = end
            editor.deselect()
        } else {
            editor.select(start, end)
        }
        editor.previousCursorPosition = end
        editor.refreshMarkdown()

        if (searchOpened)
            Qt.callLater(refreshSearchAfterModeSwitch)

        if (previewCell && previewCell.tableIndex !== undefined) {
            editor.enterTableCell(previewCell.tableIndex, previewCell.row, previewCell.col,
                                  "selection", 0, 0, previewCell)
        }
        // Table delegates can report new heights after being rebuilt.
        Qt.callLater(finishDisplayModeSwitch)
    }

    function finishDisplayModeSwitch() {
        if (!switchingDisplayMode)
            return

        editor.refreshMarkdown()
        const maxY = Math.max(0, editorScrollView.contentHeight - editorScrollView.height)
        let targetY = modeSwitchScrollY
        if (modeSwitchPosition >= 0) {
            const line = editor.positionToRectangle(modeSwitchPosition)
            targetY = editor.y + line.y + Math.min(modeSwitchLineOffset, Math.max(0, line.height - 1)) - topInset
        }
        editorScrollView.contentY = Math.max(0, Math.min(targetY, maxY))
        modeSwitchScrollY = -1
    }

    function noteTyping() {
        typing = true
        typingTimer.restart()
    }

    Timer {
        id: typingTimer
        interval: 1500
        onTriggered: root.typing = false
    }

    HoverHandler {
        property point lastPosition: Qt.point(-1, -1)
        onPointChanged: {
            // Content that moves under a resting pointer also sends hover events.
            const position = point.scenePosition
            if (position.x === lastPosition.x && position.y === lastPosition.y)
                return
            lastPosition = position
            root.typing = false
        }
    }

    function toggleBold() { editor.toggleBold() }
    function toggleItalic() { editor.toggleItalic() }
    function toggleBulletList() { editor.toggleBulletList() }
    function toggleNumberedList() { editor.toggleNumberedList() }
    function toggleChecklist() { editor.toggleChecklist() }
    function toggleTaskCompletion() { editor.toggleTaskCompletion() }
    function insertCodeBlock() { editor.insertCodeBlock() }
    function insertTable() { editor.insertTable() }
    function tableAddRowAbove() { editor.tableAddRowAbove() }
    function tableAddRowBelow() { editor.tableAddRowBelow() }
    function tableDeleteRow() { editor.tableDeleteRow() }
    function tableAddColumnLeft() { editor.tableAddColumnLeft() }
    function tableAddColumnRight() { editor.tableAddColumnRight() }
    function tableDeleteColumn() { editor.tableDeleteColumn() }
    function formatTable() { editor.formatTable() }
    function tableDeleteTable() { editor.tableDeleteTable() }

    function selectedTextForSearch() {
        let selected = ""
        if (editor.activeTableIndex >= 0) {
            const tableItem = tableRepeater.itemAt(editor.activeTableIndex)
            selected = tableItem ? tableItem.selectedCellText() : ""
        } else if (editor.selectionStart !== editor.selectionEnd) {
            selected = root.readingMode
                ? inspector.readingSelectedText(editor.text, editor.selectionStart, editor.selectionEnd)
                : editor.selectedText
        }
        if (!selected || selected.indexOf("\n") >= 0 || selected.indexOf("\r") >= 0)
            return ""
        return selected
    }

    function currentSearchAnchorPos() {
        if (editor.activeTableIndex >= 0)
            return editor.activeCellDocumentPos()
        if (root.readingMode && editor.selectionStart === editor.selectionEnd) {
            const visibleY = Math.max(0, editorScrollView.contentY + root.topInset - editor.y)
            return editor.positionAt(editor.textLeft, visibleY)
        }
        return Math.min(editor.selectionStart, editor.selectionEnd)
    }

    function performUndo() { editor.performUndo() }
    function performRedo() { editor.performRedo() }

    function setSearchParameters(queryText, caseSensitive, wholeWord, useRegex) {
        if (!searchOpened && queryText.length > 0 && canSearch) {
            searchOpened = true
            searchAnchorPos = currentSearchAnchorPos()
        }
        searchQuery = queryText
        searchCaseSensitive = !!caseSensitive
        searchWholeWord = !!wholeWord
        searchUseRegex = !!useRegex
        runDocumentSearch(false, true, true)
    }

    function openFind() {
        if (!canSearch)
            return
        const editorFocused = editor.activeFocus || editor.activeTableIndex >= 0
        const prefill = (!searchOpened || editorFocused) ? selectedTextForSearch() : ""
        if (!searchOpened || prefill.length > 0)
            searchAnchorPos = currentSearchAnchorPos()
        if (editor.activeTableIndex >= 0)
            editor.clearActiveTableCell()
        searchHasNavigated = false
        searchOpened = true
        if (prefill.length > 0)
            searchQuery = prefill
        searchFocusRequested(false)
        Qt.callLater(runInitialDocumentSearch)
    }

    function openFindReplace() {
        if (!canSearch)
            return
        const editorFocused = editor.activeFocus || editor.activeTableIndex >= 0
        const prefill = (!searchOpened || editorFocused) ? selectedTextForSearch() : ""
        if (!searchOpened || prefill.length > 0)
            searchAnchorPos = currentSearchAnchorPos()
        if (editor.activeTableIndex >= 0)
            editor.clearActiveTableCell()
        searchHasNavigated = false
        searchOpened = true
        if (!root.readingMode)
            searchReplaceExpanded = true
        if (prefill.length > 0)
            searchQuery = prefill
        searchFocusRequested(!root.readingMode && searchQuery.length > 0 && prefill.length === 0)
        Qt.callLater(runInitialDocumentSearch)
    }

    function runInitialDocumentSearch() {
        runDocumentSearch(false, true, true)
    }

    function refreshSearchHighlightsOnly() {
        runDocumentSearch(true, false, false)
    }

    function refreshSearchAfterModeSwitch() {
        runDocumentSearch(true, false, false)
    }

    function findNext() {
        navigateDocumentSearch(1)
    }

    function findPrevious() {
        navigateDocumentSearch(-1)
    }

    function applySearchResult(res, shouldScroll) {
        searchMatchCount = res && res.count !== undefined ? res.count : 0
        searchActiveIndex = res && res.activeIndex !== undefined ? res.activeIndex : -1
        searchRegexError = res && res.error ? res.error : ""
        searchActiveStart = res && res.activeStart !== undefined ? res.activeStart : -1
        searchActiveEnd = res && res.activeEnd !== undefined ? res.activeEnd : -1
        searchActiveTableIndex = res && res.tableIndex !== undefined ? res.tableIndex : -1
        searchActiveTableRow = res && res.tableRow !== undefined ? res.tableRow : -1
        searchActiveTableCol = res && res.tableCol !== undefined ? res.tableCol : -1

        const expandedHeading = !!(res && res.expandedHeading)
        const needsTableRefresh = !!(res && res.needsTableRefresh)
        if (expandedHeading)
            editor.refreshMarkdown()
        else if (needsTableRefresh)
            Qt.callLater(editor.refreshMarkdown)

        if (shouldScroll && searchActiveStart >= 0) {
            if (expandedHeading || needsTableRefresh)
                Qt.callLater(scrollToActiveSearchMatch)
            else
                scrollToActiveSearchMatch()
        }
    }

    function runDocumentSearch(preserveActive, shouldScroll, autoExpand) {
        if (!searchOpened)
            return
        const res = inspector.updateSearch(
            editor.textDocument,
            editor.text,
            searchQuery,
            searchCaseSensitive,
            searchWholeWord,
            searchUseRegex,
            root.readingMode,
            searchAnchorPos,
            !!preserveActive,
            !!autoExpand,
            searchMatchBgColor,
            searchActiveBgColor,
            searchActiveFgColor)
        applySearchResult(res, shouldScroll)
    }

    function navigateDocumentSearch(delta) {
        if (!searchOpened || !searchHasMatches)
            return
        searchHasNavigated = true
        const res = inspector.navigateSearch(
            editor.textDocument,
            editor.text,
            delta,
            searchMatchBgColor,
            searchActiveBgColor,
            searchActiveFgColor)
        if (res && res.activeStart !== undefined && res.activeStart >= 0)
            searchAnchorPos = res.activeStart
        applySearchResult(res, true)
    }

    function replaceActiveSearchMatch() {
        if (!searchOpened || editor.readOnly || editor.inputMethodComposing)
            return
        editor.clearActiveTableCell()
        replacingInSearch = true
        const res = inspector.replaceActiveMatch(
            editor.textDocument,
            searchReplacement,
            searchMatchBgColor,
            searchActiveBgColor,
            searchActiveFgColor)
        replacingInSearch = false
        if (!res || !res.replaced)
            return
        editor.lastSyncedText = editor.text
        editor.syncUndoState()
        editor.tableSyncToken += 1
        searchHasNavigated = true
        if (res.activeStart !== undefined && res.activeStart >= 0)
            searchAnchorPos = res.activeStart
        editor.refreshMarkdown()
        root.sourceEdited()
        applySearchResult(res, true)
    }

    function replaceAllSearchMatches() {
        if (!searchOpened || editor.readOnly || editor.inputMethodComposing)
            return
        editor.clearActiveTableCell()
        replacingInSearch = true
        const res = inspector.replaceAllMatches(
            editor.textDocument,
            searchReplacement,
            searchMatchBgColor,
            searchActiveBgColor,
            searchActiveFgColor)
        replacingInSearch = false
        if (!res || !res.replacedCount)
            return
        editor.lastSyncedText = editor.text
        editor.syncUndoState()
        editor.tableSyncToken += 1
        editor.refreshMarkdown()
        root.sourceEdited()
        applySearchResult(res, false)
    }

    function scrollToActiveSearchMatch() {
        if (!searchOpened || searchActiveStart < 0 || searchActiveStart > editor.length)
            return

        let matchY = 0
        let matchH = 20
        let foundInTable = false

        if (!root.sourceMode && searchActiveTableIndex >= 0) {
            const tableItem = tableRepeater.itemAt(searchActiveTableIndex)
            if (tableItem) {
                const cellRect = tableItem.cellRectInTable(searchActiveTableRow, searchActiveTableCol)
                if (cellRect) {
                    matchY = editor.y + tableItem.y + cellRect.y
                    matchH = Math.max(20, cellRect.height)
                } else {
                    matchY = editor.y + tableItem.y
                    matchH = Math.min(Math.max(20, tableItem.height), 48)
                }
                foundInTable = true
            }
        }

        if (!foundInTable) {
            const rect = editor.positionToRectangle(searchActiveStart)
            if (rect.height <= 0 && editor.contentHeight <= 0)
                return
            matchY = editor.y + rect.y
            matchH = Math.max(rect.height, 20)
        }

        const barClearance = Math.max(20, root.searchOverlayClearance)
        const topSafe = root.topInset + barClearance
        const bottomSafe = 28
        const currentY = searchScrollAnim.running ? searchScrollAnim.to : editorScrollView.contentY
        const visibleTop = currentY + topSafe
        const visibleBottom = currentY + editorScrollView.height - bottomSafe

        if (matchY >= visibleTop && (matchY + matchH) <= visibleBottom)
            return

        const maxY = Math.max(0, editorScrollView.contentHeight - editorScrollView.height)
        const usableHeight = Math.max(40, editorScrollView.height - topSafe - bottomSafe)
        const desiredY = Math.max(0, Math.min(maxY, matchY - topSafe - (usableHeight - matchH) * 0.35))
        if (Math.abs(desiredY - editorScrollView.contentY) < 0.5)
            return

        editorScrollView.cancelFlick()
        searchScrollAnim.stop()
        searchScrollAnim.to = desiredY
        searchScrollAnim.start()
    }

    function dismissSearch(restoreFocus = true) {
        if (!searchOpened)
            return
        const targetStart = searchActiveStart
        const targetEnd = searchActiveEnd
        const tblIdx = searchActiveTableIndex
        const tblRow = searchActiveTableRow
        const tblCol = searchActiveTableCol

        searchScrollAnim.stop()
        searchOpened = false
        searchMatchCount = 0
        searchActiveIndex = -1
        searchRegexError = ""
        searchActiveStart = -1
        searchActiveEnd = -1
        searchActiveTableIndex = -1
        searchActiveTableRow = -1
        searchActiveTableCol = -1
        searchHasNavigated = false

        const needsTableRefresh = inspector.clearSearch(editor.textDocument)
        if (needsTableRefresh)
            Qt.callLater(editor.refreshMarkdown)

        if (!restoreFocus)
            return

        if (!editor.readOnly && targetStart >= 0 && targetEnd > targetStart && targetEnd <= editor.length) {
            if (!root.sourceMode && tblIdx >= 0 && tblRow >= 0 && tblCol >= 0) {
                editor.enterTableCell(tblIdx, tblRow, tblCol, "end", 0, 0)
            } else {
                editor.suppressCaretReveal = true
                editor.select(targetStart, targetEnd)
                editor.previousCursorPosition = targetEnd
                editor.forceActiveFocus()
            }
        } else {
            editor.forceActiveFocus()
        }
    }

    onIsCurrentTabChanged: {
        if (isCurrentTab) {
            editor.tableHeights = ({})
            Qt.callLater(editor.refreshMarkdown)
            Qt.callLater(root.refreshAttachments)
            Qt.callLater(root.refreshOutline)
        } else {
            inlineVideoPlayer.pause()
            if (codeLanguagePopup.opened)
                codeLanguagePopup.close()
        }
    }

    onWorkspaceDirectoryChanged: {
        Qt.callLater(editor.refreshMarkdown)
        Qt.callLater(root.refreshAttachments)
    }

    onEditorLayoutModeChanged: {
        Qt.callLater(function() {
            editor.refreshMarkdown()
            const maxY = Math.max(0, editorScrollView.contentHeight - editorScrollView.height)
            if (editorScrollView.contentY > maxY)
                editorScrollView.contentY = maxY
            else if (editorScrollView.contentY < 0)
                editorScrollView.contentY = 0
        })
    }

    readonly property real pageHorizontalMargin: root.snapshotMode ? 0 : 15
    // Each editor layout keeps its own width; file snapshots always render at the default width.
    readonly property real pageMaxWidth: root.snapshotMode ? MarkdownEditorSettings.defaultPageEditorWidth
        : root.isPaginated ? MarkdownEditorSettings.paginatedEditorWidth
        : MarkdownEditorSettings.singlePageEditorWidth
    readonly property real contentAreaWidth:
        Math.max(1, editorScrollView.width - root.leftInset - root.rightInset)
    // Full Width caps the text column only below the slider's maximum, which means "no limit".
    readonly property real fullWidthEditorWidth:
        root.embeddedInCanvas || root.snapshotMode
            || MarkdownEditorSettings.fullWidthEditorWidth >= MarkdownEditorSettings.maximumEditorWidth
        ? contentAreaWidth
        : Math.min(contentAreaWidth, MarkdownEditorSettings.fullWidthEditorWidth + editor.leftPadding * 2)
    readonly property real pageTopMargin: root.snapshotMode ? 0 : root.topInset + root.pageTopGap
    readonly property real pageBottomMargin: root.snapshotMode ? 0 : Math.max(30, root.formattingToolbarClearance)
    // Snapshots are shown in floating previews with nothing behind them to blur,
    // so they always use a solid black or white page regardless of window style.
    readonly property color snapshotPageColor: editor.documentBaseColor.hslLightness < 0.5 ? "black" : "white"
    readonly property real pageHeight: 1100
    readonly property real pageGap: 16
    readonly property real pageCornerRadius: 20
    readonly property real pageWidth:
        Math.min(Math.max(1, contentAreaWidth - pageHorizontalMargin * 2), pageMaxWidth)
    readonly property real pageX:
        root.leftInset + Math.max(0, (contentAreaWidth - pageWidth) / 2)

    Component.onCompleted: {
        displayMode = initialDisplayMode()
        mediaStore.setNoteGeneration(noteGeneration)
        note.rememberSource(editor.textDocument)
        Qt.callLater(root.refreshAttachments)
        Qt.callLater(root.refreshOutline)
    }

    Shortcut {
        sequences: ["Ctrl++", "Ctrl+Shift++", "Ctrl+=", "Ctrl+Shift+="]
        enabled: root.canZoom
        onActivated: MarkdownEditorSettings.textScale += MarkdownEditorSettings.textScaleStep
    }

    Shortcut {
        sequence: "Ctrl+-"
        enabled: root.canZoom
        onActivated: MarkdownEditorSettings.textScale -= MarkdownEditorSettings.textScaleStep
    }

    Shortcut {
        sequence: "Ctrl+0"
        enabled: root.canZoom
        onActivated: MarkdownEditorSettings.textScale = MarkdownEditorSettings.defaultTextScale
    }

    Rectangle {
        anchors.fill: parent
        visible: !root.embeddedInCanvas && (!root.showsPage
            || (!root.snapshotMode && !AppearanceSettings.translucent))
        color: root.showsPage ? root.palette.window
            : root.snapshotMode ? root.snapshotPageColor
            : Qt.alpha(editor.documentBaseColor, AppearanceSettings.panelBackgroundOpacity)
    }

    Flickable {
        id: editorScrollView
        anchors.fill: parent
        enabled: !mediaViewer.opened
        clip: true
        flickableDirection: Flickable.VerticalFlick
        boundsBehavior: Flickable.StopAtBounds
        acceptedButtons: Qt.NoButton
        contentWidth: width
        contentHeight: root.showsPage
            ? Math.max(height, root.pageTopMargin + editor.height + root.pageBottomMargin)
            : Math.max(height, editor.implicitHeight)

        Component.onCompleted: inspector.installOverscrollFilter(editorScrollView)
        onContentHeightChanged: root.applyCanvasScroll()
        onHeightChanged: root.applyCanvasScroll()

        onContentYChanged: {
            if (!root.applyingCanvasScroll && !root.canvasPreview)
                root.canvasScrollPending = false
            editor.mediaScrollVersion += 1
            if (root.hoveredSourceMedia !== null)
                root.dismissSourceMediaHover(false, true)
            if (codeLanguagePopup.opened)
                codeLanguagePopup.close()
            if (!root.outlineJumpScrollActive)
                outlineActiveSyncTimer.restart()
        }
        onContentXChanged: editor.mediaScrollVersion += 1
        onMovementStarted: {
            searchScrollAnim.stop()
            attachmentScrollAnim.stop()
            outlineScrollAnim.stop()
            root.outlineJumpScrollActive = false
            root.dismissSourceMediaHover(false, true)
            slashCommandPopup.dismiss()
            noteLinkPopup.dismiss()
        }

        NumberAnimation {
            id: searchScrollAnim
            target: editorScrollView
            property: "contentY"
            duration: 180
            easing.type: Easing.OutCubic
        }

        ScrollBar.vertical: editorScrollBar

        Repeater {
            model: root.showsPage ? (root.isPaginated ? editor.pageCount : 1) : 0

            Rectangle {
                required property int index
                x: root.pageX
                y: root.pageTopMargin + index * root.pageHeight
                width: root.pageWidth
                height: root.isPaginated ? root.pageHeight - root.pageGap : editor.height
                radius: root.snapshotMode ? 0 : root.pageCornerRadius
                color: root.snapshotMode ? root.snapshotPageColor
                    : Qt.alpha(editor.documentBaseColor, AppearanceSettings.panelBackgroundOpacity)
                border.color: Qt.alpha(editor.color, 0.08)
            }
        }

        function ensureVisible(r) {
            if (root.readingMode || root.mediaViewer.opened || editor.suppressCaretReveal || !editor.activeFocus
                    || editor.text.length !== editor.length || r.height <= 0)
                return
            const docY = editor.y + r.y
            const maxContentY = Math.max(0, contentHeight - height)
            const topThreshold = docY <= root.topInset + (root.showsPage ? 64 : 32)
                ? 0
                : Math.max(0, docY - root.topInset - 12)
            const bottomPad = Math.max(root.showsPage ? 38 : 8, root.formattingToolbarClearance)
            if (contentY > topThreshold)
                contentY = topThreshold
            else if (contentY + height < docY + r.height + bottomPad)
                contentY = Math.min(maxContentY, docY + r.height + bottomPad - height)
        }

        T.TextArea {
            id: editor
            implicitWidth: contentWidth + leftPadding + rightPadding
            implicitHeight: (inputMethodComposing ? contentHeight : documentHeight) + topPadding + bottomPadding
            x: root.showsPage
                ? root.pageX
                : root.leftInset + Math.max(0, (root.contentAreaWidth - width) / 2)
            y: root.showsPage ? root.pageTopMargin : 0
            width: root.showsPage ? root.pageWidth : root.fullWidthEditorWidth
            height: root.isPaginated
                ? pageCount * root.pageHeight - root.pageGap
                : Math.max(minimumEditorHeight, implicitHeight)

            readonly property real textLeft: leftPadding + textMargin
            readonly property real textWidth: width - textLeft - rightPadding - textMargin
            readonly property real minimumEditorHeight: root.showsPage
                ? Math.max(120, editorScrollView.height - root.pageTopMargin - root.pageBottomMargin)
                : editorScrollView.height
            readonly property int pageCount: Math.max(1, Math.ceil(documentHeight / root.pageHeight))
            property real documentHeight: 0

            // Read each canvas color from the active group so bindings track palette changes.
            readonly property color documentBaseColor: root.canvasTextObject ? root.canvasTextBaseColor
                : root.embeddedInCanvas ? palette.active.base : palette.base
            color: root.canvasTextObject ? root.canvasTextColor : root.embeddedInCanvas ? palette.active.text : palette.text
            font.pointSize: root.editorFontPointSize
            selectionColor: root.embeddedInCanvas ? palette.active.highlight : palette.highlight
            selectedTextColor: root.embeddedInCanvas ? palette.active.highlightedText : palette.highlightedText
            placeholderTextColor: root.embeddedInCanvas ? palette.active.placeholderText : palette.placeholderText
            verticalAlignment: TextEdit.AlignTop
            Binding on horizontalAlignment {
                when: root.canvasTextObject
                value: root.canvasTextAlignment
            }
            leftPadding: root.canvasTextObject ? Math.min(8, width / 4)
                : root.embeddedInCanvas ? root.canvasMarkdownHorizontalPadding
                : root.showsPage ? 0 : Math.max(28, root.headingCollapseGutter)
            rightPadding: leftPadding
            topPadding: root.canvasTextObject ? 8 : root.embeddedInCanvas ? root.canvasMarkdownVerticalPadding
                : root.showsPage ? 0 : (root.topInset + 28)
            bottomPadding: root.showsPage || root.snapshotMode ? 0
                : root.embeddedInCanvas && !root.canvasTextObject ? root.canvasMarkdownVerticalPadding
                : Math.max(20, root.formattingToolbarClearance)
            textMargin: root.showsPage ? 40 : 0
            onCursorRectangleChanged: editorScrollView.ensureVisible(cursorRectangle)

            readonly property bool canUseSlashCommands: activeFocus && root.isCurrentTab && root.windowActive
                && !root.modalBlocked && !root.finishingCanvasEdit && !root.switchingDisplayMode
                && !readOnly && !inputMethodComposing && !root.mediaViewer.opened && !inTable
            readonly property bool atEmptyLine: (cursorPosition === 0 || text.charAt(cursorPosition - 1) === "\n")
                && (cursorPosition === length || text.charAt(cursorPosition) === "\n")

            Text {
                visible: editor.canUseSlashCommands && editor.atEmptyLine
                    && editor.selectionStart === editor.selectionEnd
                x: editor.cursorRectangle.x + 2
                y: editor.cursorRectangle.y
                width: Math.max(0, editor.textLeft + editor.textWidth - x)
                height: editor.cursorRectangle.height
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
                text: qsTr("Type / to insert content")
                font: editor.font
                color: Qt.alpha(editor.color, 0.42)
            }

                // TODO: Use the user's Markdown delimiter color when editor settings are available.
                // Fall back to the theme's muted text color when no preference is set.
                property color markdownMarkerColor: placeholderTextColor
                readonly property bool isDarkMode: documentBaseColor.hslLightness < 0.5
                // Markdown links keep their own colors when the app accent changes.
                readonly property color markdownLinkColor: isDarkMode ? "#8ac5ff" : "#0054a8"
                property int formattedSelectionStart: -1
                property int formattedSelectionEnd: -1
                property var focusedParagraph: null
                readonly property int focusSelectionStart: root.paragraphFocusEnabled && !readOnly
                    ? (inTable ? activeCellDocumentPos() : selectionStart) : -1
                readonly property int focusSelectionEnd: root.paragraphFocusEnabled && !readOnly
                    ? (inTable ? focusSelectionStart : selectionEnd) : -1
                onFocusSelectionStartChanged: Qt.callLater(refreshParagraphFocus)
                onFocusSelectionEndChanged: Qt.callLater(refreshParagraphFocus)
                property var renderedTables: []
                property var tableHeights: ({})
                property int tableLayoutVersion: 0
                property var renderedListMarkers: []
                property int listLayoutVersion: 0
                property var renderedHeadings: []
                property int headingLayoutVersion: 0
                property var renderedCodeBlocks: []
                property int codeBlockLayoutVersion: 0
                property var availableCodeLanguages: []
                property int previousCursorPosition: 0
                property bool suppressCaretReveal: false
                property bool restoringViewerSelection: false
                property bool repairingCollapsedCursor: false
                property var renderedMedia: []
                onRenderedMediaChanged: root.syncInlineVideo()
                property var renderedMath: []
                property var readingDecorations: []
                // Flat [start, end, ...] marker ranges hidden while root.hidesMarkdownSyntax, valid for hiddenSyntaxText.
                property var hiddenSyntax: []
                property string hiddenSyntaxText: ""
                property var mediaHeights: ({})
                property var mediaMetrics: ({})
                property int mediaCacheRevision: 0
                property int mediaLayoutVersion: 0
                property int mediaScrollVersion: 0
                property int savedViewerSelectionStart: 0
                property int savedViewerSelectionEnd: 0
                property int savedViewerCursorPosition: 0
                property string lastSyncedText: ""
                property bool customCanUndo: false
                property bool customCanRedo: false
                property int activeTableIndex: -1
                property int activeTableRow: -1
                property int activeTableCol: -1
                property int tableSyncToken: 0
                property bool syncingFromTableCell: false
                readonly property bool inTable: activeTableIndex >= 0
                readonly property bool mediaInteractionAllowed:
                    root.windowActive && root.isCurrentTab && !root.modalBlocked && !root.mediaViewer.opened

                Accessible.name: root.readingMode ? qsTr("Markdown document") : qsTr("Markdown source")
                readOnly: root.readingMode || root.canvasPreview
                cursorVisible: !readOnly && activeFocus
                selectByMouse: true
                persistentSelection: true
                textFormat: TextEdit.PlainText
                wrapMode: TextEdit.Wrap
                text: ""

                function refreshParagraphFocus() {
                    if (inputMethodComposing || (focusSelectionStart < 0 && !focusedParagraph))
                        return
                    focusedParagraph = inspector.updateParagraphFocus(textDocument, text,
                        focusSelectionStart, focusSelectionEnd, color) ?? null
                }

                function paragraphOpacity(position) {
                    const range = focusedParagraph
                    return !range || (position >= range.start && position <= range.end) ? 1 : 0.3
                }

                function copyReadingSelection() {
                    inspector.copyReadingSelection(textDocument, selectionStart, selectionEnd)
                }

                function syncUndoState() {
                    customCanUndo = inspector.canUndoDocument(textDocument)
                    customCanRedo = inspector.canRedoDocument(textDocument)
                }

                function performUndo() {
                    if (readOnly || inputMethodComposing)
                        return
                    const nextPos = inspector.undoDocument(textDocument)
                    if (nextPos < 0)
                        return
                    lastSyncedText = text
                    syncUndoState()
                    deselect()
                    cursorPosition = Math.max(0, Math.min(nextPos, length))
                    tableSyncToken += 1
                    Qt.callLater(refreshMarkdown)
                    Qt.callLater(root.updateModified)
                }

                function performRedo() {
                    if (readOnly || inputMethodComposing)
                        return
                    const nextPos = inspector.redoDocument(textDocument)
                    if (nextPos < 0)
                        return
                    lastSyncedText = text
                    syncUndoState()
                    deselect()
                    cursorPosition = Math.max(0, Math.min(nextPos, length))
                    tableSyncToken += 1
                    Qt.callLater(refreshMarkdown)
                    Qt.callLater(root.updateModified)
                }

                function openMediaViewer(item) {
                    if (!item)
                        return
                    // The viewer plays the video itself.
                    root.stopInlineVideo()
                    editorScrollView.cancelFlick()
                    savedViewerSelectionStart = selectionStart
                    savedViewerSelectionEnd = selectionEnd
                    savedViewerCursorPosition = cursorPosition
                    const sequence = inspector.documentMedia(text, item.start,
                                                             note.noteDirectory(), root.workspaceDirectory)
                    // Media with a preview in the note zooms out of it, and back into it on close.
                    const occurrences = new Map()
                    for (const media of renderedMedia) {
                        if (media && media.occurrenceId)
                            occurrences.set(media.start, media.occurrenceId)
                    }
                    const items = sequence.items.map(entry => {
                        const occurrenceId = occurrences.get(entry.start)
                        const card = occurrenceId ? root.mediaViewerCard(occurrenceId) : null
                        return card ? Object.assign({}, entry, { card }) : entry
                    })
                    if (sequence.index >= 0) {
                        root.mediaViewer.openMediaSequence(items, sequence.index, root.mediaPreviewHome)
                    } else {
                        const card = item.occurrenceId ? root.mediaViewerCard(item.occurrenceId) : null
                        root.mediaViewer.openMediaSequence([{ fileUrl: item.fileUrl, alt: item.alt,
                            fileName: item.fileName, isVideo: item.isVideo, card }], 0,
                            card ? root.mediaPreviewHome : null)
                    }
                }

                function restoreSelectionAfterViewer() {
                    restoringViewerSelection = true
                    suppressCaretReveal = true
                    const clampedStart = Math.max(0, Math.min(savedViewerSelectionStart, length))
                    const clampedEnd = Math.max(0, Math.min(savedViewerSelectionEnd, length))
                    const clampedCursor = Math.max(0, Math.min(savedViewerCursorPosition, length))
                    if (clampedStart !== clampedEnd) {
                        if (clampedCursor === clampedStart)
                            select(clampedEnd, clampedStart)
                        else
                            select(clampedStart, clampedEnd)
                    } else {
                        deselect()
                        cursorPosition = clampedCursor
                    }
                    previousCursorPosition = cursorPosition
                    if (root.isCurrentTab && !root.modalBlocked)
                        forceActiveFocus()
                    restoringViewerSelection = false
                    Qt.callLater(refreshMarkdown)
                }

                function activateCurrentMedia() {
                    for (let i = 0; i < renderedMedia.length; ++i) {
                        const item = renderedMedia[i]
                        if (item && item.active) {
                            const metrics = mediaMetrics[item.occurrenceId]
                            if (metrics && metrics.status === "ready") {
                                openMediaViewer(item)
                                return true
                            }
                        }
                    }
                    return false
                }

                function clearActiveTableCell() {
                    activeTableIndex = -1
                    activeTableRow = -1
                    activeTableCol = -1
                }

                function activeTableData() {
                    if (activeTableIndex < 0 || activeTableIndex >= renderedTables.length)
                        return null
                    return renderedTables[activeTableIndex]
                }

                function activeTableIsComposing() {
                    const table = tableRepeater.itemAt(activeTableIndex)
                    return table ? table.activeCellIsComposing() : false
                }

                function activeCellDocumentPos() {
                    const tbl = activeTableData()
                    if (!tbl || !tbl.cells)
                        return cursorPosition
                    const idx = activeTableRow * tbl.columns + activeTableCol
                    if (idx >= 0 && idx < tbl.cells.length)
                        return tbl.cells[idx].editPosition
                    return tbl.start
                }

                function enterTableCell(tableIdx, row, col, mode, clickX, clickY, selection) {
                    if (readOnly || root.sourceMode || tableIdx < 0 || tableIdx >= renderedTables.length)
                        return
                    if (selectionStart !== selectionEnd)
                        deselect()
                    const tbl = renderedTables[tableIdx]
                    const clampedRow = Math.max(0, Math.min(row, tbl.rowCount - 1))
                    const clampedCol = Math.max(0, Math.min(col, tbl.columns - 1))
                    activeTableIndex = tableIdx
                    activeTableRow = clampedRow
                    activeTableCol = clampedCol
                    Qt.callLater(function() {
                        const item = tableRepeater.itemAt(tableIdx)
                        if (!readOnly && !root.sourceMode && item && activeTableIndex === tableIdx
                                && activeTableRow === clampedRow && activeTableCol === clampedCol) {
                            item.focusCell(clampedRow, clampedCol, mode || "end",
                                           clickX || 0, clickY || 0, selection)
                        }
                    })
                }

                function exitTableToPosition(pos) {
                    clearActiveTableCell()
                    forceActiveFocus()
                    deselect()
                    cursorPosition = Math.max(0, Math.min(pos, length))
                    Qt.callLater(refreshMarkdown)
                }

                function exitTableAbove(tableIdx) {
                    if (tableIdx < 0 || tableIdx >= renderedTables.length)
                        return
                    const tbl = renderedTables[tableIdx]
                    const pos = inspector.positionBeforeTable(text, tbl.start)
                    if (pos >= 0)
                        exitTableToPosition(pos)
                }

                function exitTableBelow(tableIdx) {
                    if (tableIdx < 0 || tableIdx >= renderedTables.length)
                        return
                    const tbl = renderedTables[tableIdx]
                    const pos = inspector.positionAfterTable(text, tbl.end)
                    if (pos >= 0) {
                        exitTableToPosition(pos)
                        return
                    }
                    // Table is at the very end of the document: append a trailing line so the user can arrow past it.
                    const endPos = length
                    insert(endPos, "\n")
                    exitTableToPosition(endPos + 1)
                }

                // Painted behind TextArea text (z=0).
                Item {
                    id: codeBlockBackgroundLayer
                    anchors.fill: parent
                    z: -0.5

                    Repeater {
                        id: codeBlockBgRepeater
                        model: editor.renderedCodeBlocks.length

                        Item {
                            id: codeBgItem
                            readonly property var cb: editor.renderedCodeBlocks[index] || null
                            readonly property int lastPos: cb
                                ? ((!cb.hasClosingFence || cb.closingActive) ? cb.end : cb.closingStart)
                                : 0
                            readonly property rect firstRect:
                                (editor.codeBlockLayoutVersion >= 0 && editor.contentHeight >= 0
                                 && editor.width >= 0 && cb && cb.openingStart <= editor.length)
                                ? editor.positionToRectangle(cb.openingStart)
                                : Qt.rect(0, 0, 0, 0)
                            readonly property rect lastRect:
                                (editor.codeBlockLayoutVersion >= 0 && editor.contentHeight >= 0
                                 && editor.width >= 0 && cb && lastPos >= 0 && lastPos <= editor.length)
                                ? editor.positionToRectangle(lastPos)
                                : firstRect
                            readonly property real cardTop: firstRect.y - 34
                            readonly property real bottomPad:
                                (cb && (!cb.hasClosingFence || cb.closingActive)) ? 8 : 0
                            readonly property real cardHeight:
                                Math.max(44, (lastRect.y + lastRect.height + bottomPad) - cardTop)

                            visible: cb !== null && firstRect.height > 0
                            opacity: cb ? editor.paragraphOpacity(cb.openingStart) : 1
                            Behavior on opacity { ParagraphFade {} }
                            x: editor.textLeft
                            y: cardTop
                            width: Math.max(120, editor.textWidth)
                            height: cardHeight

                            Rectangle {
                                anchors.fill: parent
                                radius: 8
                                color: editor.isDarkMode
                                    ? Qt.tint(editor.documentBaseColor, Qt.alpha("#ffffff", 0.045))
                                    : Qt.tint(editor.documentBaseColor, Qt.alpha(editor.color, 0.035))
                                border.width: 1
                                border.color: Qt.alpha(editor.color, editor.isDarkMode ? 0.12 : 0.10)
                                antialiasing: true
                                clip: true

                                // Subtle header strip background behind language badge & copy button.
                                Rectangle {
                                    anchors.top: parent.top
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.margins: 1
                                    height: 29
                                    topLeftRadius: 7
                                    topRightRadius: 7
                                    color: Qt.alpha(editor.color, editor.isDarkMode ? 0.03 : 0.025)
                                }

                                // Hairline divider below header bar.
                                Rectangle {
                                    x: 1
                                    y: 30
                                    width: Math.max(0, parent.width - 2)
                                    height: 1
                                    color: Qt.alpha(editor.color, editor.isDarkMode ? 0.09 : 0.07)
                                }
                            }
                        }
                    }
                }

                // Interactive header controls (language dropdown button + copy button) above text.
                // Strictly bounded to each code block's 30px header bar so body text remains natively editable.
                Item {
                    id: codeBlockHeaderLayer
                    anchors.fill: parent
                    z: 3

                    Repeater {
                        id: codeBlockHeaderRepeater
                        model: editor.renderedCodeBlocks.length

                        Item {
                            id: codeHeaderItem
                            readonly property var cb: editor.renderedCodeBlocks[index] || null
                            readonly property rect firstRect:
                                (editor.codeBlockLayoutVersion >= 0 && editor.contentHeight >= 0
                                 && editor.width >= 0 && cb && cb.openingStart <= editor.length)
                                ? editor.positionToRectangle(cb.openingStart)
                                : Qt.rect(0, 0, 0, 0)
                            readonly property bool isDropdownOpenForThis:
                                codeLanguagePopup.opened && cb !== null && codeLanguagePopup.codeBlockStart === cb.start
                            property bool recentlyCopied: false

                            visible: cb !== null && firstRect.height > 0
                            opacity: cb ? editor.paragraphOpacity(cb.openingStart) : 1
                            Behavior on opacity { ParagraphFade {} }
                            x: editor.textLeft
                            y: firstRect.y - 34
                            width: Math.max(120, editor.textWidth)
                            height: 30

                            Timer {
                                id: copiedResetTimer
                                interval: 1400
                                repeat: false
                                onTriggered: codeHeaderItem.recentlyCopied = false
                            }

                            // Clickable programming language label with dropdown chevron.
                            Rectangle {
                                id: languageButton
                                anchors.left: parent.left
                                anchors.leftMargin: 8
                                anchors.verticalCenter: parent.verticalCenter
                                width: langRow.implicitWidth + 14
                                height: 22
                                radius: 5
                                antialiasing: true
                                Accessible.role: Accessible.Button
                                Accessible.name: qsTr("Change language")
                                color: codeHeaderItem.isDropdownOpenForThis
                                    ? Qt.alpha(editor.color, editor.isDarkMode ? 0.14 : 0.10)
                                    : (langMouse.pressed
                                       ? Qt.alpha(editor.color, editor.isDarkMode ? 0.12 : 0.09)
                                       : (langMouse.containsMouse
                                          ? Qt.alpha(editor.color, editor.isDarkMode ? 0.08 : 0.06)
                                          : "transparent"))

                                Row {
                                    id: langRow
                                    anchors.centerIn: parent
                                    spacing: 5

                                    Text {
                                        text: codeHeaderItem.cb ? (codeHeaderItem.cb.displayLanguage || qsTr("Plain Text")) : ""
                                        textFormat: Text.PlainText
                                        font.pixelSize: 12
                                        font.weight: Font.Medium
                                        color: (langMouse.containsMouse || codeHeaderItem.isDropdownOpenForThis)
                                            ? editor.color
                                            : Qt.alpha(editor.color, 0.68)
                                        anchors.verticalCenter: parent.verticalCenter
                                    }

                                    Canvas {
                                        id: langChevron
                                        visible: !editor.readOnly
                                        width: 8
                                        height: 6
                                        anchors.verticalCenter: parent.verticalCenter
                                        antialiasing: true
                                        rotation: codeHeaderItem.isDropdownOpenForThis ? 180 : 0
                                        Behavior on rotation {
                                            NumberAnimation {
                                                duration: 150
                                                easing.type: Easing.InOutQuad
                                            }
                                        }
                                        readonly property color strokeColor:
                                            (langMouse.containsMouse || codeHeaderItem.isDropdownOpenForThis)
                                            ? editor.color
                                            : Qt.alpha(editor.color, 0.55)
                                        onStrokeColorChanged: requestPaint()
                                        onAvailableChanged: if (available) requestPaint()
                                        onVisibleChanged: if (visible) requestPaint()
                                        Component.onCompleted: requestPaint()

                                        onPaint: {
                                            const ctx = getContext("2d")
                                            ctx.clearRect(0, 0, width, height)
                                            ctx.strokeStyle = strokeColor
                                            ctx.lineWidth = 1.4
                                            ctx.lineCap = "round"
                                            ctx.lineJoin = "round"
                                            ctx.beginPath()
                                            ctx.moveTo(1.2, 1.5)
                                            ctx.lineTo(4.0, 4.5)
                                            ctx.lineTo(6.8, 1.5)
                                            ctx.stroke()
                                        }
                                    }
                                }

                                MouseArea {
                                    id: langMouse
                                    property bool suppressNextClick: false
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    enabled: !editor.readOnly && !editor.inputMethodComposing && codeHeaderItem.cb !== null
                                    cursorShape: Qt.PointingHandCursor
                                    preventStealing: true
                                    onPressed: function(mouse) {
                                        mouse.accepted = true
                                        suppressNextClick = codeHeaderItem.cb !== null
                                            && codeLanguagePopup.wasOpenFor(codeHeaderItem.cb.start)
                                    }
                                    onClicked: function(mouse) {
                                        mouse.accepted = true
                                        if (suppressNextClick) {
                                            suppressNextClick = false
                                            return
                                        }
                                        if (!codeHeaderItem.cb)
                                            return
                                        if (codeHeaderItem.isDropdownOpenForThis) {
                                            codeLanguagePopup.close()
                                        } else {
                                            codeLanguagePopup.openFor(
                                                languageButton,
                                                codeHeaderItem.cb.start,
                                                codeHeaderItem.cb.canonicalLanguage
                                            )
                                        }
                                    }
                                }

                                ButtonTooltip {
                                    anchorItem: languageButton
                                    hoverHost: root.tooltipHost
                                    hoverSource: "tab"
                                    hoverKey: "button:code-block:" + root.tabId + ":language:" + index
                                    hovered: root.isCurrentTab && root.windowActive && !root.modalBlocked
                                             && !editorScrollView.moving && codeHeaderItem.visible
                                             && langMouse.enabled && langMouse.containsMouse
                                             && !langMouse.pressed && !codeLanguagePopup.visible
                                    text: languageButton.Accessible.name
                                }
                            }

                            // Subtle Copy button on the right edge of the code block header.
                            Rectangle {
                                id: copyButton
                                visible: !root.canvasPreview
                                anchors.right: parent.right
                                anchors.rightMargin: 8
                                anchors.verticalCenter: parent.verticalCenter
                                width: copyLabel.implicitWidth + 14
                                height: 22
                                radius: 5
                                antialiasing: true
                                Accessible.role: Accessible.Button
                                Accessible.name: qsTr("Copy code")
                                color: copyMouse.pressed
                                    ? Qt.alpha(editor.color, editor.isDarkMode ? 0.12 : 0.09)
                                    : (copyMouse.containsMouse
                                       ? Qt.alpha(editor.color, editor.isDarkMode ? 0.08 : 0.06)
                                       : "transparent")

                                Text {
                                    id: copyLabel
                                    anchors.centerIn: parent
                                    text: codeHeaderItem.recentlyCopied ? qsTr("Copied") : qsTr("Copy")
                                    textFormat: Text.PlainText
                                    font.pixelSize: 11
                                    font.weight: Font.Medium
                                    color: codeHeaderItem.recentlyCopied
                                        ? editor.selectionColor
                                        : (copyMouse.containsMouse
                                           ? editor.color
                                           : Qt.alpha(editor.color, 0.56))
                                }

                                MouseArea {
                                    id: copyMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    enabled: codeHeaderItem.cb !== null
                                    cursorShape: Qt.PointingHandCursor
                                    preventStealing: true
                                    onPressed: function(mouse) {
                                        mouse.accepted = true
                                    }
                                    onClicked: function(mouse) {
                                        mouse.accepted = true
                                        if (!codeHeaderItem.cb)
                                            return
                                        if (inspector.copyCodeBlockContent(editor.textDocument, codeHeaderItem.cb.start)) {
                                            codeHeaderItem.recentlyCopied = true
                                            copiedResetTimer.restart()
                                        }
                                    }
                                }

                                ButtonTooltip {
                                    anchorItem: copyButton
                                    hoverHost: root.tooltipHost
                                    hoverSource: "tab"
                                    hoverKey: "button:code-block:" + root.tabId + ":copy:" + index
                                    hovered: root.isCurrentTab && root.windowActive && !root.modalBlocked
                                             && !editorScrollView.moving && codeHeaderItem.visible
                                             && copyButton.visible && copyMouse.enabled
                                             && copyMouse.containsMouse && !copyMouse.pressed
                                             && !codeLanguagePopup.visible
                                    text: copyButton.Accessible.name
                                }
                            }
                        }
                    }
                }

                Item {
                    id: listMarkerOverlayLayer
                    anchors.fill: parent
                    z: 2

                    Repeater {
                        id: listMarkerRepeater
                        model: editor.renderedListMarkers.length

                        Item {
                            id: markerItem
                            readonly property var currentMarker: editor.renderedListMarkers[index] || null
                            readonly property rect contentRect:
                                (editor.listLayoutVersion >= 0 && editor.contentHeight >= 0
                                 && currentMarker && currentMarker.contentStart <= editor.length)
                                ? editor.positionToRectangle(currentMarker.contentStart)
                                : Qt.rect(0, 0, 0, 0)
                            readonly property int markerDepth: currentMarker ? currentMarker.depth : 0
                            readonly property int gutterWidth: currentMarker ? currentMarker.gutterWidth : 24
                            readonly property bool isOrdered: currentMarker ? !!currentMarker.isOrdered : false
                            readonly property bool isTask: currentMarker ? !!currentMarker.isTask : false
                            readonly property bool isChecked: currentMarker ? !!currentMarker.isChecked : false

                            visible: currentMarker !== null && contentRect.height > 0
                            opacity: currentMarker ? editor.paragraphOpacity(currentMarker.contentStart) : 1
                            Behavior on opacity { ParagraphFade {} }
                            x: Math.max(0, contentRect.x - gutterWidth)
                            y: contentRect.y
                            width: gutterWidth
                            height: contentRect.height

                            Rectangle {
                                visible: !markerItem.isOrdered && !markerItem.isTask
                                readonly property int shapeStyle: markerItem.markerDepth % 3
                                width: shapeStyle === 2 ? 5 : 6
                                height: width
                                radius: shapeStyle === 2 ? 1.2 : width / 2
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.right: parent.right
                                anchors.rightMargin: 9
                                color: shapeStyle === 1 ? "transparent" : Qt.alpha(editor.color, 0.72)
                                border.width: shapeStyle === 1 ? 1.25 : 0
                                border.color: Qt.alpha(editor.color, 0.72)
                                antialiasing: true
                            }

                            Item {
                                visible: markerItem.isTask
                                width: 20
                                height: Math.max(20, parent.height)
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.right: parent.right
                                anchors.rightMargin: 3

                                Rectangle {
                                    id: checkboxBox
                                    width: 14
                                    height: 14
                                    radius: 3.5
                                    anchors.centerIn: parent
                                    antialiasing: true
                                    color: markerItem.isChecked
                                        ? editor.selectionColor
                                        : (checkboxMouse.containsMouse ? Qt.alpha(editor.color, 0.08) : "transparent")
                                    border.width: markerItem.isChecked ? 0 : 1.4
                                    border.color: checkboxMouse.containsMouse
                                        ? Qt.alpha(editor.color, 0.72)
                                        : Qt.alpha(editor.color, 0.45)

                                    Rectangle {
                                        visible: markerItem.isChecked
                                        x: 2.3
                                        y: 7.75
                                        width: 4.2
                                        height: 1.7
                                        radius: 0.85
                                        rotation: 45
                                        color: editor.selectedTextColor
                                        antialiasing: true
                                    }

                                    Rectangle {
                                        visible: markerItem.isChecked
                                        x: 4.2
                                        y: 6.25
                                        width: 8.2
                                        height: 1.7
                                        radius: 0.85
                                        rotation: -45
                                        color: editor.selectedTextColor
                                        antialiasing: true
                                    }
                                }

                                MouseArea {
                                    id: checkboxMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    enabled: !editor.readOnly && !editor.inputMethodComposing
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: function(mouse) {
                                        mouse.accepted = true
                                        if (markerItem.currentMarker)
                                            editor.toggleCheckboxAt(markerItem.currentMarker.lineStart)
                                    }
                                }
                            }

                            Text {
                                visible: markerItem.isOrdered
                                anchors.fill: parent
                                anchors.rightMargin: 6
                                text: markerItem.currentMarker ? (markerItem.currentMarker.label || "") : ""
                                textFormat: Text.PlainText
                                font: editor.font
                                color: Qt.alpha(editor.color, 0.62)
                                horizontalAlignment: Text.AlignRight
                                verticalAlignment: Text.AlignVCenter
                                elide: Text.ElideNone
                            }
                        }
                    }
                }

                Item {
                    id: tableOverlayLayer
                    anchors.fill: parent
                    z: 2

                    Repeater {
                        id: tableRepeater
                        model: editor.renderedTables.length

                        RenderedTable {
                            required property int index
                            readonly property var currentTable: editor.renderedTables[index] || null
                            readonly property real availableWidth: Math.max(120, editor.textWidth)

                            visible: currentTable !== null
                            opacity: currentTable ? editor.paragraphOpacity(currentTable.start) : 1
                            Behavior on opacity { ParagraphFade {} }
                            tableData: currentTable
                            spanInspector: inspector
                            readingMode: root.readingMode
                            useActivePalette: root.embeddedInCanvas
                            baseFont: editor.font
                            markerColor: editor.markdownMarkerColor
                            linkColor: editor.markdownLinkColor
                            maxWidth: availableWidth
                            activeRow: editor.activeTableIndex === index ? editor.activeTableRow : -1
                            activeCol: editor.activeTableIndex === index ? editor.activeTableCol : -1
                            syncToken: editor.tableSyncToken
                            canUndo: editor.customCanUndo
                            canRedo: editor.customCanRedo
                            searchOpened: root.searchOpened && !root.searchDocked
                            onDismissSearchRequested: if (!root.searchDocked) root.dismissSearch(true)
                            x: editor.textLeft
                            y: (editor.tableLayoutVersion >= 0 && editor.contentHeight >= 0
                                && currentTable && currentTable.start <= editor.length)
                               ? editor.positionToRectangle(currentTable.start).y
                               : 0

                            linkModifierHeld: root.linkModifierHeld
                            linkInteractionEnabled: editor.mediaInteractionAllowed
                            tooltipHost: root.tooltipHost
                            tooltipKeyPrefix: "button:table-link:" + root.tabId + ":" + index
                            tooltipsEnabled: root.isCurrentTab && root.windowActive && !root.modalBlocked
                                             && !editorScrollView.moving
                            noteUrl: root.noteUrl
                            canOpenLink: root.canOpenLink
                            onLinkActivated: link => root.openLink(link)

                            onCellActivated: function(row, col, mode, clickX, clickY) {
                                editor.enterTableCell(index, row, col, mode, clickX, clickY)
                            }

                            onCellTextEdited: function(row, col, newText) {
                                if (editor.readOnly || !currentTable)
                                    return
                                editor.syncingFromTableCell = true
                                inspector.setTableCell(editor.textDocument, currentTable.start, row, col, newText)
                                editor.refreshMarkdown()
                                editor.syncingFromTableCell = false
                            }

                            onAppendColumnRequested: {
                                if (editor.readOnly || !currentTable)
                                    return
                                const res = inspector.tableAppendColumn(editor.textDocument, currentTable.start)
                                if (res && res.col !== undefined) {
                                    editor.refreshMarkdown()
                                    editor.enterTableCell(index, 0, res.col, "start", 0, 0)
                                }
                            }

                            onAppendRowRequested: {
                                if (editor.readOnly || !currentTable)
                                    return
                                const res = inspector.tableAppendRow(editor.textDocument, currentTable.start)
                                if (res && res.row !== undefined) {
                                    editor.refreshMarkdown()
                                    editor.enterTableCell(index, res.row, 0, "start", 0, 0)
                                }
                            }

                            onMoveColumnRequested: function(fromCol, toCol) {
                                if (editor.readOnly || !currentTable)
                                    return
                                const wasActive = (editor.activeTableIndex === index)
                                let nextCol = editor.activeTableCol
                                if (wasActive) {
                                    if (nextCol === fromCol)
                                        nextCol = toCol
                                    else if (fromCol < nextCol && nextCol <= toCol)
                                        nextCol -= 1
                                    else if (toCol <= nextCol && nextCol < fromCol)
                                        nextCol += 1
                                }
                                if (inspector.tableMoveColumn(editor.textDocument, currentTable.start, fromCol, toCol)) {
                                    editor.tableSyncToken += 1
                                    editor.refreshMarkdown()
                                    if (wasActive)
                                        editor.enterTableCell(index, editor.activeTableRow, nextCol, "end", 0, 0)
                                }
                            }

                            onNavigateCellRequested: function(row, col, mode) {
                                editor.enterTableCell(index, row, col, mode, 0, 0)
                            }

                            onExitAboveRequested: editor.exitTableAbove(index)
                            onExitBelowRequested: editor.exitTableBelow(index)

                            onUndoRequested: editor.performUndo()

                            onRedoRequested: editor.performRedo()

                            onTableActionRequested: function(action) {
                                if (action === "addRowAbove")
                                    editor.tableAddRowAbove()
                                else if (action === "addRowBelow")
                                    editor.tableAddRowBelow()
                                else if (action === "deleteRow")
                                    editor.tableDeleteRow()
                                else if (action === "addColumnLeft")
                                    editor.tableAddColumnLeft()
                                else if (action === "addColumnRight")
                                    editor.tableAddColumnRight()
                                else if (action === "deleteColumn")
                                    editor.tableDeleteColumn()
                                else if (action === "formatTable")
                                    editor.formatTable()
                                else if (action === "deleteTable")
                                    editor.tableDeleteTable()
                            }

                            onMeasuredHeightChanged: function(tableKey, measuredHeight) {
                                const previous = editor.tableHeights[tableKey]
                                if (previous === undefined || Math.abs(previous - measuredHeight) > 1) {
                                    editor.tableHeights[tableKey] = measuredHeight
                                    Qt.callLater(editor.refreshMarkdown)
                                }
                            }
                        }
                    }
                }

                Item {
                    id: mediaOverlayLayer
                    anchors.fill: parent
                    z: 2

                    Repeater {
                        id: mediaRepeater
                        model: editor.renderedMedia.length

                        RenderedMedia {
                            id: media
                            readonly property var currentMedia: editor.renderedMedia[index] || null
                            readonly property var currentMetrics:
                                currentMedia ? (editor.mediaMetrics[currentMedia.occurrenceId] || null) : null

                            occurrenceId: currentMedia ? currentMedia.occurrenceId : ""
                            opacity: currentMedia ? editor.paragraphOpacity(currentMedia.paragraphStart) : 1
                            Behavior on opacity { ParagraphFade {} }
                            imageStore: mediaStore
                            cacheKey: currentMetrics ? (currentMetrics.cacheKey || "") : ""
                            cacheRevision: editor.mediaCacheRevision
                            fileUrl: currentMedia && (root.allowRemoteMedia || currentMedia.freshnessKey)
                                ? currentMedia.fileUrl : ""
                            fileName: currentMedia ? currentMedia.fileName : ""
                            altText: currentMedia ? currentMedia.alt : ""
                            readonly property bool hasLocalPreview: currentMetrics !== null
                                && currentMetrics.status === "ready"
                            remote: root.readingMode && !isVideo && /^https?:/i.test(fileUrl)
                            videoPlaceholder: root.readingMode && isVideo && !!fileUrl && !hasLocalPreview
                            availableWidth: Math.max(50, editor.textWidth)
                            isReady: videoPlaceholder || (remote ? remoteReady : hasLocalPreview)
                            isVideo: currentMedia ? !!currentMedia.isVideo : false
                            mediaWidth: videoPlaceholder ? Math.min(availableWidth, 480)
                                : remote ? remoteWidth : currentMetrics ? (currentMetrics.mediaWidth || 0) : 0
                            mediaHeight: videoPlaceholder ? mediaWidth * 9 / 16
                                : remote ? remoteHeight : currentMetrics ? (currentMetrics.mediaHeight || 0) : 0
                            captionHeight: remote || videoPlaceholder ? (altText.length > 0 ? 24 : 0)
                                : currentMetrics ? (currentMetrics.captionHeight || 0) : 0
                            captionFontSize: currentMetrics ? (currentMetrics.captionFontSize || 13) : 13
                            totalHeight: remote || videoPlaceholder ? mediaHeight + captionHeight
                                : currentMetrics ? (currentMetrics.totalHeight || 0) : 0
                            onTotalHeightChanged: syncPreviewHeight()
                            onIsReadyChanged: syncPreviewHeight()
                            onOccurrenceIdChanged: syncPreviewHeight()

                            function syncPreviewHeight() {
                                if (!root.readingMode || (!remote && !videoPlaceholder) || !occurrenceId)
                                    return
                                const height = isReady ? Math.max(1, Math.ceil(totalHeight)) : 30
                                if (editor.mediaHeights[occurrenceId] === height)
                                    return
                                if (!root.switchingDisplayMode && root.isCurrentTab)
                                    root.preserveScrollForLayout()
                                editor.mediaHeights[occurrenceId] = height
                                Qt.callLater(editor.refreshMarkdown)
                            }
                            baseFont: editor.font
                            captionColor: editor.markdownMarkerColor
                            viewportItem: editorScrollView
                            interactionAllowed: editor.mediaInteractionAllowed
                            geometryVersion: editor.mediaLayoutVersion + editor.mediaScrollVersion
                            readonly property bool centerMedia: !root.canvasTextObject
                                && MarkdownEditorSettings.mediaAlignment === MarkdownEditorSettings.Center
                            x: centerMedia
                                ? Math.round(editor.textLeft + Math.max(0, (editor.textWidth - width) / 2))
                                : editor.textLeft
                            y: {
                                if (editor.mediaLayoutVersion < 0 || editor.contentHeight < 0
                                        || !currentMedia || currentMedia.paragraphStart > editor.length)
                                    return 0
                                const topY = editor.positionToRectangle(currentMedia.paragraphStart).y
                                if (!currentMedia.active)
                                    return topY
                                if (!root.readingMode)
                                    return topY + 8 + inspector.mediaSourceHeight(
                                        editor.textDocument, currentMedia.paragraphStart)
                                const lastLine = editor.positionToRectangle(currentMedia.paragraphEnd)
                                return lastLine.y + lastLine.height + 8 + currentMedia.stackOffset
                            }

                            Label {
                                visible: root.readingMode && media.currentMedia && !media.isReady
                                // RenderedMedia may not have a decoded image yet, but Reading
                                // keeps a stable placeholder in the space reserved for it.
                                parent: media.parent
                                x: editor.textLeft
                                y: media.y
                                height: 30
                                width: Math.max(50, editor.textWidth)
                                horizontalAlignment: media.centerMedia ? Text.AlignHCenter : Text.AlignLeft
                                elide: Text.ElideRight
                                verticalAlignment: Text.AlignVCenter
                                color: editor.placeholderTextColor
                                text: {
                                    const name = media.altText || media.fileName
                                    const missing = media.remoteFailed || !media.fileUrl ||
                                        (media.currentMetrics && media.currentMetrics.status === "failed")
                                    const status = missing ? qsTr("Media unavailable") : qsTr("Loading media…")
                                    return name ? qsTr("%1 · %2").arg(name).arg(status) : status
                                }
                            }

                            hiddenForViewer: !!occurrenceId && root.mediaViewer.homeCard?.id === occurrenceId
                            inlineVideo: !!occurrenceId && root.inlineVideoId === occurrenceId
                                && root.inlineVideoUrl === fileUrl
                            videoPlayer: root.snapshotMode ? null : inlineVideoPlayer
                            videoAudio: inlineVideoAudio

                            onActivateRequested: editor.openMediaViewer(media.currentMedia)
                            onPlayInlineRequested: (occurrenceId, fileUrl) => root.playInlineVideo(occurrenceId, fileUrl)
                            onInlineVideoDismissed: occurrenceId => {
                                if (occurrenceId === root.inlineVideoId)
                                    root.stopInlineVideo()
                            }
                            onFocusReturnRequested: root.focusEditor()
                        }
                    }

                    // Drop caret indicator while dragging web media over the editor.
                    Item {
                        id: webMediaDropCaret
                        visible: webMediaDropArea.dragActive && root.acceptsWebMediaDrop
                        z: 5
                        readonly property point editorPoint: visible
                            ? editor.mapFromItem(webMediaDropArea, webMediaDropArea.dragPosition.x, webMediaDropArea.dragPosition.y)
                            : Qt.point(0, 0)
                        readonly property int dropPos: visible
                            ? Math.max(0, Math.min(editor.length, editor.positionAt(editorPoint.x, editorPoint.y)))
                            : 0
                        readonly property rect caretRect: (visible && editor.mediaLayoutVersion >= 0)
                            ? editor.positionToRectangle(dropPos)
                            : Qt.rect(editor.textLeft, editor.topPadding, 2, 20)
                        x: caretRect.x - 1
                        y: caretRect.y - 2
                        width: 2
                        height: Math.max(18, caretRect.height + 4)

                        Rectangle {
                            anchors.fill: parent
                            radius: 1
                            color: editor.selectionColor
                        }

                        Rectangle {
                            width: 8
                            height: 8
                            radius: 4
                            x: -3
                            y: -4
                            color: editor.selectionColor
                        }
                    }

                    // Subtle translucent loading placeholders anchored at each drop position.
                    Repeater {
                        id: webMediaPendingRepeater
                        model: root.pendingWebMediaJobs.length

                        Rectangle {
                            id: pendingPill
                            required property int index
                            readonly property var job: root.pendingWebMediaJobs[index] || null
                            readonly property int clampedPos: job
                                ? Math.max(0, Math.min(editor.length, job.position)) : 0
                            readonly property rect anchorRect:
                                (job && editor.mediaLayoutVersion >= 0 && editor.width > 0)
                                ? editor.positionToRectangle(clampedPos)
                                : Qt.rect(editor.textLeft, editor.topPadding, 0, 20)
                            readonly property real progressFraction: (job && job.total > 0)
                                ? Math.max(0, Math.min(1, job.received / job.total)) : -1
                            readonly property int stackIndex: {
                                if (!job)
                                    return 0
                                let count = 0
                                for (let i = 0; i < index; ++i) {
                                    const other = root.pendingWebMediaJobs[i]
                                    if (other && Math.abs(other.position - job.position) <= 2)
                                        count += 1
                                }
                                return count
                            }

                            visible: job !== null
                            z: 4
                            width: Math.min(260, Math.max(170, editor.textWidth * 0.55))
                            height: 44
                            x: Math.max(editor.textLeft,
                                Math.min(anchorRect.x, editor.textLeft + Math.max(0, editor.textWidth - width)))
                            y: anchorRect.y + Math.max(20, anchorRect.height) + 6 + stackIndex * (height + 6)
                            radius: 10
                            antialiasing: true
                            color: editor.isDarkMode
                                ? Qt.rgba(0.16, 0.17, 0.19, 0.90)
                                : Qt.rgba(0.98, 0.985, 0.995, 0.94)
                            border.width: 1
                            border.color: Qt.alpha(editor.color, editor.isDarkMode ? 0.18 : 0.14)

                            ColumnLayout {
                                anchors.fill: parent
                                anchors.leftMargin: 10
                                anchors.rightMargin: 10
                                anchors.topMargin: 7
                                anchors.bottomMargin: 7
                                spacing: 5

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 7

                                    FileKindIcon {
                                        Layout.preferredWidth: 14
                                        Layout.preferredHeight: 14
                                        kind: (pendingPill.job && pendingPill.job.isVideo) ? "video" : "image"
                                        foreground: editor.color
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        text: pendingPill.job
                                            ? qsTr("Downloading %1…").arg(pendingPill.job.label)
                                            : qsTr("Downloading media…")
                                        color: editor.color
                                        font.pixelSize: 12
                                        elide: Text.ElideMiddle
                                        renderType: Text.NativeRendering
                                    }

                                    Text {
                                        visible: pendingPill.progressFraction >= 0
                                        text: Math.round(Math.max(0, pendingPill.progressFraction) * 100) + "%"
                                        color: Qt.alpha(editor.color, 0.62)
                                        font.pixelSize: 11
                                        renderType: Text.NativeRendering
                                    }
                                }

                                Rectangle {
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: 3
                                    radius: 1.5
                                    clip: true
                                    color: Qt.alpha(editor.color, editor.isDarkMode ? 0.14 : 0.10)

                                    Rectangle {
                                        id: progressBarFill
                                        height: parent.height
                                        radius: parent.radius
                                        color: editor.selectionColor
                                        width: pendingPill.progressFraction >= 0
                                            ? Math.max(6, parent.width * pendingPill.progressFraction)
                                            : parent.width * 0.36
                                        x: pendingPill.progressFraction >= 0 ? 0 : indeterminateOffset

                                        property real indeterminateOffset: 0
                                        SequentialAnimation on indeterminateOffset {
                                            running: pendingPill.visible && pendingPill.progressFraction < 0
                                            loops: Animation.Infinite
                                            NumberAnimation {
                                                from: -progressBarFill.width
                                                to: progressBarFill.parent ? progressBarFill.parent.width : 200
                                                duration: 1100
                                                easing.type: Easing.InOutQuad
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                Repeater {
                    model: editor.readingDecorations.length

                    Rectangle {
                        required property int index
                        readonly property var decoration: editor.readingDecorations[index]
                        readonly property bool rule: decoration.kind === "rule"
                        readonly property rect firstLine: editor.mediaLayoutVersion >= 0
                            ? editor.positionToRectangle(decoration.start) : Qt.rect(0, 0, 0, 0)
                        readonly property rect lastLine: editor.mediaLayoutVersion >= 0
                            ? editor.positionToRectangle(decoration.end) : Qt.rect(0, 0, 0, 0)
                        // Matches kQuoteIndent in editor_document.cpp.
                        x: editor.textLeft + (rule ? 0 : decoration.depth * 14)
                        y: firstLine.y + (rule ? 8 : 0)
                        width: rule ? editor.textWidth : 2
                        height: rule ? 1 : Math.max(firstLine.height, lastLine.y + lastLine.height - firstLine.y)
                        color: Qt.alpha(editor.color, 0.22)
                    }
                }

                Repeater {
                    id: mathRepeater
                    model: editor.renderedMath.length

                    Image {
                        required property int index
                        readonly property var formula: editor.renderedMath[index]
                        readonly property bool showingSource: formula.previewEnd !== undefined
                        readonly property rect anchorRect: editor.mediaLayoutVersion >= 0
                            ? editor.positionToRectangle(formula.start) : Qt.rect(0, 0, 0, 0)
                        readonly property real lineAscent: editor.mediaLayoutVersion >= 0 && !formula.display && !showingSource
                            ? inspector.mathLineAscent(editor.textDocument, formula.start) : 0
                        x: {
                            if (formula.display)
                                return editor.textLeft + (editor.textWidth - width) / 2
                            if (showingSource)
                                return Math.min(anchorRect.x, editor.textLeft + editor.textWidth - width)
                            return anchorRect.x
                        }
                        y: {
                            if (editor.mediaLayoutVersion >= 0 && showingSource) {
                                const endRect = editor.positionToRectangle(formula.previewEnd)
                                return endRect.y + endRect.height + formula.previewOffset
                            }
                            return anchorRect.y + (formula.display ? 0 : lineAscent - formula.ascent)
                        }
                        width: formula.width
                        height: formula.height
                        source: formula.url
                        opacity: editor.paragraphOpacity(formula.start)
                        Behavior on opacity { ParagraphFade {} }
                        Accessible.name: qsTr("Math formula")
                    }
                }

                HoverHandler {
                    id: editorHoverHandler
                    acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                    onHoveredChanged: root.updateSourceMediaHover(false)
                    onPointChanged: if (hovered) root.updateSourceMediaHover(false)
                }

                function linkAt(x, y) {
                    if (editor.mapToItem(root, x, y).y < root.topInset)
                        return ""
                    const position = positionAt(x, y)
                    const rect = positionToRectangle(position)
                    const url = inspector.linkAt(textDocument, text, root.noteUrl,
                        position, x, y, rect.x, rect.y, rect.height)
                    return root.canOpenLink(url) ? url : ""
                }

                function mediaSyntaxAt(x, y) {
                    if (root.readingMode || editor.mapToItem(root, x, y).y < root.topInset)
                        return null
                    const position = positionAt(x, y)
                    const rect = positionToRectangle(position)
                    const hit = inspector.mediaLinkAt(textDocument, text, note.noteDirectory(),
                        root.workspaceDirectory, root.allowRemoteMedia,
                        position, x, y, rect.x, rect.y, rect.height)
                    if (!hit || hit.start === undefined)
                        return null
                    return hit
                }

                // Media link syntax that shows a hover thumbnail: every link in source mode;
                // in live mode only missing media, since the preview is already rendered inline.
                function mediaLinkAt(x, y) {
                    const hit = mediaSyntaxAt(x, y)
                    if (!hit || (!root.sourceMode && !hit.isMissing))
                        return null
                    return hit
                }

                // Media link syntax that Cmd-click opens in the viewer. In live mode the syntax
                // is only visible (and hit-testable) while its media block is active; collapsed
                // blocks keep the source as an invisible spacer under the rendered preview.
                function openableMediaLinkAt(x, y) {
                    const hit = mediaSyntaxAt(x, y)
                    if (!hit || !hit.canPreview)
                        return null
                    if (root.sourceMode)
                        return hit
                    for (const media of renderedMedia) {
                        if (media && media.active && media.start < hit.end && hit.start < media.end)
                            return hit
                    }
                    return null
                }

                function interactiveLinkAt(x, y) {
                    const url = linkAt(x, y)
                    if (url)
                        return url
                    const media = openableMediaLinkAt(x, y)
                    if (media)
                        return "media:" + media.start + ":" + media.end + ":" + (media.isVideo ? "video" : "image")
                    return ""
                }

                LinkMouseArea {
                    id: editorLinkArea
                    anchors.fill: parent
                    enabled: !root.readingMode && editor.mediaInteractionAllowed && !editor.inputMethodComposing
                    modifierHeld: root.linkModifierHeld
                    layoutVersion: editor.mediaLayoutVersion + editor.mediaScrollVersion
                    tooltipHost: root.tooltipHost
                    tooltipKey: "button:editor-link:" + root.tabId
                    tooltipsEnabled: root.isCurrentTab && root.windowActive && !root.modalBlocked
                                     && !editorScrollView.moving
                    // Source mode shows a thumbnail preview for media links instead of a tooltip.
                    mediaTooltips: !root.sourceMode
                    tooltipText: !editorLinkArea.hoveredLink.startsWith("media:") ? qsTr("Open link")
                                 : editorLinkArea.hoveredLink.endsWith(":video") ? qsTr("Open video") : qsTr("Open image")
                    linkAt: (x, y) => editor.interactiveLinkAt(x, y)
                    onActivated: function(target) {
                        root.dismissSourceMediaHover(true, false)
                        if (target.startsWith("media:")) {
                            const media = editor.openableMediaLinkAt(editorLinkArea.mouseX, editorLinkArea.mouseY)
                            if (media)
                                editor.openMediaViewer(media)
                            return
                        }
                        root.openLink(target)
                    }
                }

                HeadingCollapseOverlay {
                    id: headingCollapseOverlay
                    anchors.fill: parent
                    z: 3
                    visible: !root.canvasTextObject
                    editor: editor
                    renderedHeadings: root.canvasTextObject ? [] : editor.renderedHeadings
                    layoutVersion: editor.headingLayoutVersion
                    tooltipHost: root.tooltipHost
                    tooltipKeyPrefix: "button:heading:" + root.tabId + ":"
                    tooltipsEnabled: root.isCurrentTab && root.windowActive && !root.modalBlocked
                                     && !editorScrollView.moving
                    interactionEnabled: !editor.inputMethodComposing
                    pointerHovered: editorHoverHandler.hovered
                    pointerX: editorHoverHandler.point.position.x
                    pointerY: editorHoverHandler.point.position.y
                    onToggleRequested: function(headingIndex) {
                        Qt.callLater(editor.toggleHeadingCollapse, headingIndex)
                    }
                }

                TapHandler {
                    id: editorTap
                    acceptedModifiers: Qt.NoModifier
                    onSingleTapped: function(eventPoint) {
                        if (root.readingMode) {
                            if (editor.selectionStart !== editor.selectionEnd)
                                return
                            root.openLink(editor.linkAt(eventPoint.position.x, eventPoint.position.y))
                            return
                        }
                        const point = eventPoint.position
                        for (let i = 0; i < mathRepeater.count; ++i) {
                            const image = mathRepeater.itemAt(i)
                            if (image && image.contains(image.mapFromItem(editor, point.x, point.y))) {
                                editor.cursorPosition = image.formula.editPosition
                                Qt.callLater(editor.refreshMarkdown)
                                return
                            }
                        }
                        Qt.callLater(editor.adjustHeadingTap, editor.formattedSelectionStart,
                                     editor.formattedSelectionEnd)
                    }
                    onPressedChanged: {
                        if (!pressed && !root.readingMode)
                            Qt.callLater(editor.refreshMarkdown)
                    }
                }

                ContextMenu.menu: null

                EditorContextMenu {
                    id: editorContextMenu
                    target: editor
                    canUndo: editor.customCanUndo
                    canRedo: editor.customCanRedo
                    allowListActions: true
                    copySelection: root.readingMode ? editor.copyReadingSelection : null
                    pasteAction: function() {
                        if (!root.promptPasteWebMedia())
                            editor.paste()
                    }
                    onUndoTriggered: editor.performUndo()
                    onRedoTriggered: editor.performRedo()
                    onBoldTriggered: editor.toggleBold()
                    onItalicTriggered: editor.toggleItalic()
                    onBulletListTriggered: editor.toggleBulletList()
                    onNumberedListTriggered: editor.toggleNumberedList()
                    onChecklistTriggered: editor.toggleChecklist()
                    onToggleCheckboxTriggered: editor.toggleTaskCompletion()
                    onCodeBlockTriggered: editor.insertCodeBlock()
                }

                CodeLanguagePopup {
                    id: codeLanguagePopup
                    languages: editor.availableCodeLanguages
                    darkMode: editor.isDarkMode
                    onLanguageSelected: function(blockStart, languageId) {
                        editor.setCodeBlockLanguage(blockStart, languageId)
                    }
                }

                SlashCommandPopup {
                    id: slashCommandPopup
                    textEditor: editor
                    viewport: editorScrollView
                    available: editor.canUseSlashCommands
                    palette: editor.palette
                    darkMode: editor.isDarkMode
                    onCommandSelected: function(command, start, end) {
                        const result = inspector.applySlashCommand(editor.textDocument, start, end, command)
                        if (command === "table")
                            editor.applyInsertedTable(result)
                        else if (editor.applyEditResult(result, false) && command === "note")
                            Qt.callLater(editor.startNoteLinkBeforeCursor)
                    }
                }

                NoteLinkPopup {
                    id: noteLinkPopup
                    textEditor: editor
                    viewport: editorScrollView
                    available: editor.canUseSlashCommands
                    noteUrl: root.noteUrl
                    palette: editor.palette
                    darkMode: editor.isDarkMode
                    onNoteSelected: function(url, label, start, end) {
                        editor.applyEditResult(inspector.insertNoteLink(
                            editor.textDocument, start, end, note.noteDirectory(), url, label), false)
                    }
                }

                // Open the note picker for a `[[` that ends at the cursor.
                function startNoteLinkBeforeCursor() {
                    if (cursorPosition < 2 || text.slice(cursorPosition - 2, cursorPosition) !== "[[")
                        return
                    noteLinkPopup.searchDirectory = root.workspaceDirectory.length > 0
                        ? root.workspaceDirectory
                        : note.noteDirectory()
                    noteLinkPopup.startAfterTyping(cursorPosition - 2)
                }

                function handleContextMenu(localX, localY, sceneX, sceneY, fromPointer) {
                    if (inputMethodComposing)
                        return
                    if (fromPointer) {
                        const caretPos = positionAt(localX, localY)
                        const caretRect = positionToRectangle(caretPos)
                        const sel = inspector.contextMenuSelection(
                            textDocument,
                            selectionStart, selectionEnd,
                            formattedSelectionStart, formattedSelectionEnd,
                            root.sourceMode,
                            caretPos,
                            localX, localY,
                            caretRect.x, caretRect.y, caretRect.height
                        )
                        if (sel && sel.start !== undefined && sel.end !== undefined) {
                            if (sel.start === sel.end) {
                                if (selectionStart !== selectionEnd || cursorPosition !== sel.start) {
                                    deselect()
                                    cursorPosition = sel.start
                                }
                            } else if (sel.start !== selectionStart || sel.end !== selectionEnd) {
                                select(sel.start, sel.end)
                            }
                        }
                        if (!activeFocus)
                            forceActiveFocus()
                        refreshMarkdown()
                        editorContextMenu.canPasteMedia = root.clipboardHasWebMedia()
                        const popupPos = mapFromItem(null, sceneX, sceneY)
                        editorContextMenu.popup(editor, popupPos.x, popupPos.y)
                    } else {
                        editorContextMenu.canPasteMedia = root.clipboardHasWebMedia()
                        const rect = positionToRectangle(cursorPosition)
                        editorContextMenu.popup(editor, rect.x, rect.y + rect.height)
                    }
                }

                function toggleHeadingCollapse(headingIndex) {
                    if (root.canvasTextObject || inputMethodComposing)
                        return
                    const selStart = activeTableIndex >= 0 ? activeCellDocumentPos() : selectionStart
                    const selEnd = activeTableIndex >= 0 ? selStart : selectionEnd
                    const res = inspector.toggleHeadingCollapse(text, headingIndex, selStart, selEnd)
                    if (!res || !res.toggled)
                        return

                    // Capture the viewport before repairing the caret or reflowing the section.
                    if (!root.switchingDisplayMode)
                        root.preserveScrollForLayout()
                    suppressCaretReveal = true

                    if (res.collapsed && activeTableIndex >= 0) {
                        const tbl = activeTableData()
                        if (tbl && tbl.start >= res.bodyStart && tbl.start < res.bodyEnd)
                            clearActiveTableCell()
                    }
                    if (res.moveCursorTo !== undefined && res.moveCursorTo >= 0) {
                        deselect()
                        cursorPosition = Math.max(0, Math.min(res.moveCursorTo, length))
                        previousCursorPosition = cursorPosition
                    }
                    Qt.callLater(root.refreshOutline)
                }

                function adjustHeadingTap(previousStart, previousEnd) {
                    if (!readOnly && !root.sourceMode && activeFocus && !inputMethodComposing && selectionStart === selectionEnd) {
                        const position = inspector.headingTapPosition(text, cursorPosition, previousStart, previousEnd)
                        if (position !== cursorPosition)
                            cursorPosition = position
                    }
                }

                function applyEditResult(result, cursorAtStart) {
                    if (!result || result.start === undefined || result.end === undefined)
                        return false

                    if (result.start === result.end) {
                        deselect()
                        cursorPosition = result.start
                    } else if (cursorAtStart) {
                        select(result.end, result.start)
                    } else {
                        select(result.start, result.end)
                    }
                    forceActiveFocus()
                    Qt.callLater(refreshMarkdown)
                    return true
                }

                function applyTextEdit(run) {
                    if (readOnly || inputMethodComposing)
                        return false

                    const cursorAtStart = selectionStart !== selectionEnd && cursorPosition === selectionStart
                    return applyEditResult(run(), cursorAtStart)
                }

                function toggleBold() {
                    if (activeTableIndex >= 0) {
                        const item = tableRepeater.itemAt(activeTableIndex)
                        if (item)
                            item.toggleBoldInActiveCell()
                        return
                    }
                    applyTextEdit(() => inspector.toggleBold(textDocument, selectionStart, selectionEnd))
                }

                function toggleItalic() {
                    if (activeTableIndex >= 0) {
                        const item = tableRepeater.itemAt(activeTableIndex)
                        if (item)
                            item.toggleItalicInActiveCell()
                        return
                    }
                    applyTextEdit(() => inspector.toggleItalic(textDocument, selectionStart, selectionEnd))
                }

                function applyFormat(action) {
                    switch (action) {
                    case "toggleBold":
                        toggleBold()
                        return
                    case "toggleItalic":
                        toggleItalic()
                        return
                    case "toggleBulletList":
                        toggleBulletList()
                        return
                    case "toggleChecklist":
                        toggleChecklist()
                        return
                    }
                    if (activeTableIndex >= 0 || readOnly || inputMethodComposing)
                        return
                    if (action === "table")
                        applyInsertedTable(inspector.applyFormat(textDocument, selectionStart, selectionEnd, action))
                    else if (applyTextEdit(() => inspector.applyFormat(textDocument, selectionStart, selectionEnd, action))
                             && action === "note")
                        Qt.callLater(startNoteLinkBeforeCursor)
                }

                function toggleBulletList() {
                    if (activeTableIndex >= 0)
                        return
                    applyTextEdit(() => inspector.toggleBulletList(textDocument, selectionStart, selectionEnd))
                }

                function toggleNumberedList() {
                    if (activeTableIndex >= 0)
                        return
                    applyTextEdit(() => inspector.toggleNumberedList(textDocument, selectionStart, selectionEnd))
                }

                function toggleChecklist() {
                    if (activeTableIndex >= 0)
                        return
                    applyTextEdit(() => inspector.toggleChecklist(textDocument, selectionStart, selectionEnd))
                }

                function toggleTaskCompletion() {
                    if (activeTableIndex >= 0)
                        return
                    applyTextEdit(() => inspector.toggleTaskCompletion(textDocument, selectionStart, selectionEnd))
                }

                function toggleCheckboxAt(lineStart) {
                    if (readOnly || inputMethodComposing)
                        return
                    const hadFocus = activeFocus
                    const prevStart = selectionStart
                    const prevEnd = selectionEnd
                    const prevCursor = cursorPosition
                    const result = inspector.toggleCheckboxAt(textDocument, lineStart, prevStart, prevEnd)
                    if (!result || result.start === undefined)
                        return
                    if (hadFocus) {
                        if (prevStart === prevEnd) {
                            deselect()
                            cursorPosition = Math.max(0, Math.min(prevCursor, length))
                        } else if (prevCursor === prevStart) {
                            select(Math.min(prevEnd, length), Math.min(prevStart, length))
                        } else {
                            select(Math.min(prevStart, length), Math.min(prevEnd, length))
                        }
                    }
                    Qt.callLater(refreshMarkdown)
                }

                function insertLineBelow() {
                    applyTextEdit(() => inspector.insertLineBelow(textDocument, selectionStart, selectionEnd))
                }

                function insertLineAbove() {
                    applyTextEdit(() => inspector.insertLineAbove(textDocument, selectionStart, selectionEnd))
                }

                function moveParagraphUp() {
                    applyTextEdit(() => inspector.moveParagraphUp(textDocument, selectionStart, selectionEnd))
                }

                function moveParagraphDown() {
                    applyTextEdit(() => inspector.moveParagraphDown(textDocument, selectionStart, selectionEnd))
                }

                function cutParagraph() {
                    applyTextEdit(() => inspector.cutParagraph(textDocument, cursorPosition))
                }

                function duplicateParagraphUp() {
                    applyTextEdit(() => inspector.duplicateParagraphUp(textDocument, selectionStart, selectionEnd))
                }

                function duplicateParagraphDown() {
                    applyTextEdit(() => inspector.duplicateParagraphDown(textDocument, selectionStart, selectionEnd))
                }

                function insertCodeBlock() {
                    if (activeTableIndex >= 0)
                        return
                    applyTextEdit(() => inspector.insertCodeBlock(textDocument, selectionStart, selectionEnd))
                }

                function setCodeBlockLanguage(blockStart, languageId) {
                    if (readOnly || inputMethodComposing)
                        return
                    const prevStart = selectionStart
                    const prevEnd = selectionEnd
                    const cursorAtStart = prevStart !== prevEnd && cursorPosition === prevStart
                    const result = inspector.setCodeBlockLanguage(
                        textDocument, blockStart, languageId, prevStart, prevEnd)
                    if (!result || result.start === undefined || result.end === undefined) {
                        forceActiveFocus()
                        return
                    }
                    applyEditResult(result, cursorAtStart)
                }

                function insertTable() {
                    if (readOnly || inputMethodComposing)
                        return
                    const pos = activeTableIndex >= 0 ? activeCellDocumentPos() : selectionStart
                    const endPos = activeTableIndex >= 0 ? pos : selectionEnd
                    applyInsertedTable(inspector.insertTable(textDocument, pos, endPos, 3, 2))
                }

                function applyInsertedTable(result) {
                    if (!result || result.start === undefined)
                        return
                    if (root.sourceMode) {
                        applyEditResult(result, false)
                        return
                    }
                    refreshMarkdown()
                    const cell = inspector.cellAtPosition(text, result.start)
                    if (cell && cell.tableIndex !== undefined)
                        enterTableCell(cell.tableIndex, cell.row, cell.col, "all", 0, 0)
                    else
                        applyEditResult(result, false)
                }

                function applyTableMenuEdit(run) {
                    if (readOnly || inputMethodComposing)
                        return
                    const pos = activeCellDocumentPos()
                    const result = run(pos)
                    if (!result || result.start === undefined)
                        return
                    tableSyncToken += 1
                    refreshMarkdown()
                    const cell = inspector.cellAtPosition(text, result.start)
                    if (cell && cell.tableIndex !== undefined) {
                        enterTableCell(cell.tableIndex, cell.row, cell.col, "end", 0, 0)
                    } else {
                        exitTableToPosition(result.start)
                    }
                }

                function tableAddRowAbove() {
                    applyTableMenuEdit(pos => inspector.tableAddRowAbove(textDocument, pos, pos))
                }

                function tableAddRowBelow() {
                    applyTableMenuEdit(pos => inspector.tableAddRowBelow(textDocument, pos, pos))
                }

                function tableDeleteRow() {
                    applyTableMenuEdit(pos => inspector.tableDeleteRow(textDocument, pos, pos))
                }

                function tableDeleteTable() {
                    applyTableMenuEdit(pos => inspector.tableDeleteTable(textDocument, pos, pos))
                }

                function tableAddColumnLeft() {
                    applyTableMenuEdit(pos => inspector.tableAddColumnLeft(textDocument, pos, pos))
                }

                function tableAddColumnRight() {
                    applyTableMenuEdit(pos => inspector.tableAddColumnRight(textDocument, pos, pos))
                }

                function tableDeleteColumn() {
                    applyTableMenuEdit(pos => inspector.tableDeleteColumn(textDocument, pos, pos))
                }

                function formatTable() {
                    applyTableMenuEdit(pos => inspector.formatTable(textDocument, pos, pos))
                }

                Keys.onPressed: function(event) {
                    if (inputMethodComposing)
                        return

                    if (root.hoveredSourceMedia !== null
                            && event.key !== Qt.Key_Control && event.key !== Qt.Key_Meta)
                        root.dismissSourceMediaHover(true, false)

                    // Qt maps the macOS Command key to ControlModifier.
                    const modifiers = event.modifiers & ~Qt.KeypadModifier

                    if (formattingToolbar.handleMenuKey(event, modifiers)) {
                        event.accepted = true
                        return
                    }

                    if (root.bottomControlsSuppressed) {
                        if (modifiers === Qt.NoModifier
                                && (event.key === Qt.Key_Return || event.key === Qt.Key_Enter)) {
                            event.accepted = true
                            root.actionPromptConfirmRequested()
                            return
                        }
                        if (modifiers === Qt.NoModifier && event.key === Qt.Key_Escape) {
                            event.accepted = true
                            root.actionPromptDismissRequested()
                            return
                        }
                        if ((modifiers === Qt.NoModifier || modifiers === Qt.ShiftModifier)
                                && event.text.length > 0 && event.key !== Qt.Key_Escape) {
                            root.actionPromptDismissRequested()
                        }
                    }

                    if (modifiers === Qt.NoModifier || modifiers === Qt.ShiftModifier) {
                        // Backspace, Return, and Tab also carry text; arrow keys do not.
                        if ((event.text.length > 0 && event.key !== Qt.Key_Escape) || event.key === Qt.Key_Delete)
                            root.noteTyping()
                    }

                    if (slashCommandPopup.handleKey(event, modifiers)) {
                        event.accepted = true
                        return
                    }

                    if (noteLinkPopup.handleKey(event, modifiers)) {
                        event.accepted = true
                        return
                    }

                    // A second `[` after a word boundary opens the note picker once it is typed.
                    if (canUseSlashCommands && noteLinkPopup.triggerPosition < 0 && !event.isAutoRepeat
                            && event.text === "[" && selectionStart === selectionEnd
                            && cursorPosition > 0 && text.charAt(cursorPosition - 1) === "["
                            && (cursorPosition === 1 || /[\s(]/.test(text.charAt(cursorPosition - 2)))) {
                        Qt.callLater(startNoteLinkBeforeCursor)
                    }

                    if (canUseSlashCommands && slashCommandPopup.triggerPosition < 0 && !event.isAutoRepeat
                            && event.text === "/" && selectionStart === selectionEnd
                            && (atEmptyLine || (cursorPosition > 0 && text.charAt(cursorPosition - 1) === " "))) {
                        // Let the text area insert the slash with its normal typing behavior.
                        Qt.callLater(slashCommandPopup.startAfterTyping, cursorPosition)
                    }

                    if (event.key === Qt.Key_Escape && modifiers === Qt.NoModifier) {
                        if (root.searchOpened && !root.searchDocked) {
                            event.accepted = true
                            root.dismissSearch(true)
                        } else if (root.embeddedInCanvas) {
                            event.accepted = true
                            root.editingFinished(root.canvasTextObject)
                        } else if (activeFocus) {
                            event.accepted = true
                            focus = false
                            deselect()
                        }
                        return
                    }

                    if (readOnly) {
                        if (event.matches(StandardKey.Copy)) {
                            event.accepted = true
                            copyReadingSelection()
                        }
                        return
                    }

                    if (root.canvasTextObject && modifiers === Qt.ControlModifier) {
                        switch (event.key) {
                        case Qt.Key_B:
                            event.accepted = true
                            toggleBold()
                            return
                        case Qt.Key_I:
                            event.accepted = true
                            toggleItalic()
                            return
                        case Qt.Key_Return:
                        case Qt.Key_Enter:
                            event.accepted = true
                            root.editingFinished(false)
                            return
                        }
                    }

                    if (event.matches(StandardKey.Cut) && selectionStart === selectionEnd) {
                        event.accepted = true
                        cutParagraph()
                        return
                    }

                    if (event.key === Qt.Key_V && modifiers === (Qt.ControlModifier | Qt.ShiftModifier)) {
                        event.accepted = true
                        paste()
                        return
                    }

                    if (event.matches(StandardKey.Paste) && !(modifiers & Qt.ShiftModifier)
                            && root.promptPasteWebMedia()) {
                        event.accepted = true
                        return
                    }

                    const hasSelection = selectionStart !== selectionEnd

                    if ((event.key === Qt.Key_Left || event.key === Qt.Key_Right || event.key === Qt.Key_Delete)
                            && skipHiddenSyntaxForKey(event, modifiers, hasSelection)) {
                        event.accepted = true
                        return
                    }

                    // Allow arrow keys to skip collapsed heading sections and enter tables seamlessly.
                    if (!root.sourceMode && modifiers === Qt.NoModifier && !hasSelection) {
                        let dir = ""
                        if (event.key === Qt.Key_Down && inspector.isOnLastVisualLine(textDocument, cursorPosition))
                            dir = "down"
                        else if (event.key === Qt.Key_Up && inspector.isOnFirstVisualLine(textDocument, cursorPosition))
                            dir = "up"
                        else if (event.key === Qt.Key_Right)
                            dir = "right"
                        else if (event.key === Qt.Key_Left)
                            dir = "left"

                        if (dir !== "") {
                            const collapseTarget = inspector.collapsedArrowTarget(text, cursorPosition, dir)
                            if (collapseTarget >= 0) {
                                event.accepted = true
                                if (collapseTarget !== cursorPosition) {
                                    previousCursorPosition = cursorPosition
                                    cursorPosition = Math.max(0, Math.min(collapseTarget, length))
                                }
                                return
                            }
                            const entry = inspector.tableArrowEntry(text, cursorPosition, dir)
                            if (entry && entry.tableIndex !== undefined) {
                                event.accepted = true
                                enterTableCell(entry.tableIndex, entry.row, entry.col,
                                               entry.atEnd ? "end" : "start", 0, 0)
                                return
                            }
                        }
                    }

                    if (modifiers === Qt.AltModifier
                            && (event.key === Qt.Key_Up || event.key === Qt.Key_Down)) {
                        event.accepted = true
                        if (event.key === Qt.Key_Up)
                            moveParagraphUp()
                        else
                            moveParagraphDown()
                        return
                    }

                    if (modifiers === (Qt.ControlModifier | Qt.AltModifier)
                            && (event.key === Qt.Key_Up || event.key === Qt.Key_Down)) {
                        event.accepted = true
                        if (event.key === Qt.Key_Up)
                            duplicateParagraphUp()
                        else
                            duplicateParagraphDown()
                        return
                    }

                    if (!root.sourceMode && event.key === Qt.Key_Space && modifiers === Qt.AltModifier) {
                        if (activateCurrentMedia()) {
                            event.accepted = true
                            return
                        }
                    }

                    if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                        if (modifiers === Qt.ControlModifier) {
                            event.accepted = true
                            insertLineBelow()
                            return
                        }
                        if (modifiers === (Qt.ControlModifier | Qt.ShiftModifier)) {
                            event.accepted = true
                            insertLineAbove()
                            return
                        }
                        if (!root.sourceMode && modifiers === Qt.NoModifier) {
                            if (applyTextEdit(() => inspector.listEnter(textDocument, selectionStart, selectionEnd))) {
                                event.accepted = true
                                return
                            }
                            if (applyTextEdit(() => inspector.codeBlockEnter(textDocument, selectionStart, selectionEnd))) {
                                event.accepted = true
                                return
                            }
                        }
                        if (!root.sourceMode && modifiers === Qt.ShiftModifier) {
                            if (applyTextEdit(() => inspector.listShiftEnter(textDocument, selectionStart, selectionEnd))) {
                                event.accepted = true
                                return
                            }
                        }
                    }

                    if (!root.sourceMode && event.key === Qt.Key_Tab && modifiers === Qt.NoModifier) {
                        const cursorAtStart = selectionStart !== selectionEnd && cursorPosition === selectionStart
                        const tabRes = inspector.listTab(textDocument, selectionStart, selectionEnd, false)
                        if (tabRes && tabRes.handled) {
                            event.accepted = true
                            if (tabRes.start !== undefined && tabRes.end !== undefined)
                                applyEditResult(tabRes, cursorAtStart)
                            return
                        }
                        if (applyTextEdit(() => inspector.codeBlockTab(textDocument, selectionStart, selectionEnd, false))) {
                            event.accepted = true
                            return
                        }
                    }

                    if (!root.sourceMode && ((event.key === Qt.Key_Backtab
                            && (modifiers === Qt.NoModifier || modifiers === Qt.ShiftModifier))
                            || (event.key === Qt.Key_Tab && modifiers === Qt.ShiftModifier))) {
                        const cursorAtStart = selectionStart !== selectionEnd && cursorPosition === selectionStart
                        const tabRes = inspector.listTab(textDocument, selectionStart, selectionEnd, true)
                        if (tabRes && tabRes.handled) {
                            event.accepted = true
                            if (tabRes.start !== undefined && tabRes.end !== undefined)
                                applyEditResult(tabRes, cursorAtStart)
                            return
                        }
                        if (applyTextEdit(() => inspector.codeBlockTab(textDocument, selectionStart, selectionEnd, true))) {
                            event.accepted = true
                            return
                        }
                    }

                    if (!root.sourceMode && event.key === Qt.Key_Backspace && modifiers === Qt.NoModifier && !hasSelection) {
                        if (applyTextEdit(() => inspector.listBackspace(textDocument, cursorPosition))) {
                            event.accepted = true
                            return
                        }
                    }

                    if (event.key === Qt.Key_Backspace && skipHiddenSyntaxForKey(event, modifiers, hasSelection)) {
                        event.accepted = true
                        return
                    }

                    if (Qt.platform.os !== "osx" || event.key !== Qt.Key_Backspace
                            || event.modifiers !== Qt.ControlModifier)
                        return

                    event.accepted = true
                    if (selectionStart !== selectionEnd) {
                        remove(selectionStart, selectionEnd)
                        return
                    }

                    const start = inspector.visualLineStart(textDocument, cursorPosition)
                    const listContentStart = root.sourceMode ? -1 : inspector.listLineContentStart(text, cursorPosition)
                    const deleteStart = (listContentStart >= 0 && listContentStart > start)
                        ? listContentStart
                        : start
                    if (deleteStart < cursorPosition)
                        remove(deleteStart, cursorPosition)
                }

                function serializedKeyedHeights(heightMap) {
                    const pairs = []
                    for (const key in heightMap) {
                        const value = heightMap[key]
                        if (value > 0)
                            pairs.push(key + "=" + Math.ceil(value))
                    }
                    return pairs.join(";")
                }

                function updateDocumentLayout() {
                    documentHeight = inspector.layoutDocument(textDocument, root.isPaginated ? root.pageHeight : -1)
                }

                function updateOverlayPositions() {
                    tableLayoutVersion += 1
                    mediaLayoutVersion += 1
                    listLayoutVersion += 1
                    headingLayoutVersion += 1
                    codeBlockLayoutVersion += 1
                    root.applyCanvasScroll()
                }

                function relayoutForWidth() {
                    if (editorTap.pressed || inputMethodComposing)
                        return

                    // Tables report their new height separately when it changes.
                    if (renderedMedia.length || renderedMath.length) {
                        refreshMarkdown()
                        return
                    }

                    updateDocumentLayout()
                    if (!root.sourceMode)
                        Qt.callLater(updateOverlayPositions)
                }

                // Moves position past invisible Markdown markers so the caret never stalls inside them.
                function hiddenSyntaxEdge(position, forward) {
                    if (!root.hidesMarkdownSyntax || hiddenSyntaxText !== text)
                        return position
                    let moved = true
                    while (moved) {
                        moved = false
                        for (let i = 0; i + 1 < hiddenSyntax.length; i += 2) {
                            const start = hiddenSyntax[i]
                            const end = hiddenSyntax[i + 1]
                            if (forward ? (start <= position && position < end) : (start < position && position <= end)) {
                                position = forward ? end : start
                                moved = true
                            }
                        }
                    }
                    return position
                }

                // True when the caret sits inside a hidden marker, or before a hidden line prefix
                // such as `# `, where typing would land outside the formatted text.
                function caretInHiddenSyntax(position) {
                    if (!root.hidesMarkdownSyntax || hiddenSyntaxText !== text)
                        return false
                    const lineStart = position === 0 || text.charAt(position - 1) === "\n"
                    for (let i = 0; i + 1 < hiddenSyntax.length; i += 2) {
                        const start = hiddenSyntax[i]
                        if ((start < position || (lineStart && start === position)) && position < hiddenSyntax[i + 1])
                            return true
                    }
                    return false
                }

                // Steps over hidden markers before the text area applies the key, so one press
                // moves or deletes one visible character. Returns true when it handled the key itself.
                function skipHiddenSyntaxForKey(event, modifiers, hasSelection) {
                    if (!root.hidesMarkdownSyntax || activeTableIndex >= 0)
                        return false
                    let forward
                    if (event.key === Qt.Key_Right || event.key === Qt.Key_Delete)
                        forward = true
                    else if (event.key === Qt.Key_Left || event.key === Qt.Key_Backspace)
                        forward = false
                    else
                        return false
                    const extending = modifiers === Qt.ShiftModifier
                        && (event.key === Qt.Key_Left || event.key === Qt.Key_Right)
                    if (!extending && (modifiers !== Qt.NoModifier || hasSelection))
                        return false
                    const edge = hiddenSyntaxEdge(cursorPosition, forward)
                    if (edge === cursorPosition)
                        return false
                    // Backspace after a hidden line prefix (`# `, `> `) removes the prefix,
                    // turning the line back into a paragraph instead of joining it to the previous one.
                    if (event.key === Qt.Key_Backspace && (edge === 0 || text.charAt(edge - 1) === "\n")) {
                        remove(edge, cursorPosition)
                        return true
                    }
                    if (extending)
                        moveCursorSelection(edge, TextEdit.SelectCharacters)
                    else
                        cursorPosition = edge
                    return false
                }

                // Style edits before the next frame. A queued refresh can run after it, which would
                // show the new text with the old overlays for a moment.
                property bool markdownDirty: false

                function flushMarkdown() {
                    if (!markdownDirty)
                        return
                    refreshMarkdown()
                    updateOverlayPositions()
                }

                Connections {
                    target: editor.Window.window
                    enabled: editor.markdownDirty
                    function onAfterAnimating() { editor.flushMarkdown() }
                }

                function refreshMarkdown() {
                    markdownDirty = false
                    // Keep the layout used for hit testing until the tap finishes.
                    if (root.finishingCanvasEdit || editorTap.pressed || inputMethodComposing)
                        return

                    const revealsSyntax = activeFocus && !readOnly && !root.hidesMarkdownSyntax
                    formattedSelectionStart = revealsSyntax ? selectionStart : -1
                    formattedSelectionEnd = revealsSyntax ? selectionEnd : -1
                    const pixelSize = font.pixelSize > 0 ? font.pixelSize : font.pointSize * 96 / 72
                    const overlayResult = inspector.updateMarkdown(
                        textDocument, text, formattedSelectionStart, formattedSelectionEnd,
                        root.sourceMode, root.readingMode, markdownMarkerColor, markdownLinkColor, isDarkMode,
                        serializedKeyedHeights(tableHeights),
                        serializedKeyedHeights(mediaHeights),
                        note.noteDirectory(),
                        root.workspaceDirectory, pixelSize, color, editor.textWidth, root.devicePixelRatio)
                    updateDocumentLayout()
                    readingDecorations = (overlayResult && overlayResult.readingDecorations) || []
                    hiddenSyntax = root.hidesMarkdownSyntax && overlayResult && overlayResult.hiddenSyntax
                        ? overlayResult.hiddenSyntax : []
                    hiddenSyntaxText = text
                    renderedMath = (overlayResult && overlayResult.math) || []
                    renderedTables = (overlayResult && overlayResult.tables) ? overlayResult.tables : []
                    renderedListMarkers = (overlayResult && overlayResult.listMarkers) ? overlayResult.listMarkers : []
                    renderedHeadings = (overlayResult && overlayResult.headings) ? overlayResult.headings : []
                    renderedCodeBlocks = (overlayResult && overlayResult.codeBlocks) ? overlayResult.codeBlocks : []
                    if (root.sourceMode) {
                        renderedMedia = []
                        mediaMetrics = ({})
                        mediaLayoutVersion += 1
                        return
                    }
                    const mediaList = (overlayResult && overlayResult.media) ? overlayResult.media : []

                    const availableMediaWidth = Math.max(50, editor.textWidth)
                    const dpr = root.devicePixelRatio > 0 ? root.devicePixelRatio : 1.0
                    const nextMetrics = ({})
                    const activeOccIds = ({})
                    let heightsChanged = false

                    for (let i = 0; i < mediaList.length; ++i) {
                        const item = mediaList[i]
                        activeOccIds[item.occurrenceId] = true
                        if (root.readingMode && !item.freshnessKey)
                            continue
                        const res = mediaStore.requestMedia(
                            item.fileUrl,
                            item.freshnessKey,
                            root.noteGeneration,
                            availableMediaWidth,
                            item.requestedWidth,
                            item.isWiki,
                            item.alt.length > 0,
                            dpr,
                            !!item.isVideo)
                        nextMetrics[item.occurrenceId] = res
                        let nextH = 0
                        if (res && res.status === "ready" && res.totalHeight > 0)
                            nextH = Math.ceil(res.totalHeight)
                        else if (root.readingMode)
                            nextH = item.isVideo ? Math.ceil(Math.min(availableMediaWidth, 480) * 9 / 16
                                + (item.alt.length ? 24 : 0)) : 30
                        const prevH = mediaHeights[item.occurrenceId] || 0
                        if (Math.abs(nextH - prevH) > 0) {
                            if (nextH > 0)
                                mediaHeights[item.occurrenceId] = nextH
                            else
                                delete mediaHeights[item.occurrenceId]
                            heightsChanged = true
                        }
                    }

                    for (const oldKey in mediaHeights) {
                        if (!activeOccIds[oldKey]) {
                            delete mediaHeights[oldKey]
                            heightsChanged = true
                        }
                    }

                    mediaMetrics = nextMetrics
                    renderedMedia = mediaList

                    if (activeTableIndex >= renderedTables.length) {
                        clearActiveTableCell()
                    } else if (activeTableIndex >= 0) {
                        const tbl = renderedTables[activeTableIndex]
                        if (activeTableRow >= tbl.rowCount)
                            activeTableRow = Math.max(0, tbl.rowCount - 1)
                        if (activeTableCol >= tbl.columns)
                            activeTableCol = Math.max(0, tbl.columns - 1)
                    }
                    Qt.callLater(updateOverlayPositions)
                    if (heightsChanged)
                        Qt.callLater(refreshMarkdown)
                }

                onActiveFocusChanged: {
                    // The text takes the keyboard back from a video playing in place.
                    if (activeFocus)
                        root.stopInlineVideo()
                    if (root.finishingCanvasEdit)
                        return
                    if (activeFocus) {
                        clearActiveTableCell()
                        // If the caret somehow landed inside a rendered table (e.g. PageUp/Down), enter that cell.
                        if (!restoringViewerSelection && !readOnly && !root.sourceMode
                                && !root.switchingDisplayMode && selectionStart === selectionEnd) {
                            const cell = inspector.cellAtPosition(text, cursorPosition)
                            if (cell && cell.tableIndex !== undefined)
                                enterTableCell(cell.tableIndex, cell.row, cell.col, "end", 0, 0)
                        }
                    }
                    Qt.callLater(refreshMarkdown)
                }

                Component.onCompleted: {
                    lastSyncedText = text
                    availableCodeLanguages = inspector.codeLanguages() || []
                    inspector.initDocumentUndo(textDocument)
                    syncUndoState()
                    inspector.installContextMenuFilter(editor)
                    Qt.callLater(refreshMarkdown)
                }
                onWidthChanged: Qt.callLater(relayoutForWidth)
                onTextChanged: {
                    // Ignore format-only QTextDocument notifications (e.g. block bottomMargin updates).
                    if (text === lastSyncedText)
                        return
                    root.adjustPendingWebMediaPositions(lastSyncedText, text)
                    lastSyncedText = text
                    // Typing takes over from the card's stored scroll; loadFile sets it again after loading.
                    root.canvasScrollPending = false
                    if (syncingFromTableCell)
                        root.noteTyping()
                    if (root.hoveredSourceMedia !== null)
                        root.dismissSourceMediaHover(true, false)
                    if (root.paragraphFocusEnabled)
                        Qt.callLater(refreshParagraphFocus)
                    suppressCaretReveal = false
                    syncUndoState()
                    const collapseChanged = !root.sourceMode && inspector.reconcileCollapsedState(text)
                    if (!syncingFromTableCell) {
                        tableSyncToken += 1
                        if (collapseChanged) {
                            refreshMarkdown()
                        } else {
                            markdownDirty = true
                            Qt.callLater(flushMarkdown)
                        }
                    }
                    if (root.searchOpened && !root.replacingInSearch)
                        Qt.callLater(root.refreshSearchHighlightsOnly)
                    root.scheduleAttachmentsRefresh()
                    root.scheduleOutlineRefresh()
                    Qt.callLater(root.sourceEdited)
                }
                onCursorPositionChanged: {
                    if (root.readingMode || restoringViewerSelection)
                        return
                    if (!root.switchingDisplayMode && suppressCaretReveal) {
                        suppressCaretReveal = false
                        Qt.callLater(editorScrollView.ensureVisible, cursorRectangle)
                    }
                    if (!readOnly && !root.sourceMode && !root.switchingDisplayMode && !repairingCollapsedCursor
                            && !syncingFromTableCell && activeFocus && selectionStart === selectionEnd
                            && text === lastSyncedText && text.length === length) {
                        const repaired = inspector.repairCollapsedCaret(
                            textDocument, cursorPosition, previousCursorPosition)
                        if (repaired >= 0 && repaired !== cursorPosition) {
                            repairingCollapsedCursor = true
                            cursorPosition = Math.max(0, Math.min(repaired, length))
                            previousCursorPosition = cursorPosition
                            repairingCollapsedCursor = false
                            Qt.callLater(refreshMarkdown)
                            return
                        }
                        const cell = inspector.cellAtPosition(text, cursorPosition)
                        if (cell && cell.tableIndex !== undefined) {
                            enterTableCell(cell.tableIndex, cell.row, cell.col, "end", 0, 0)
                            return
                        }
                    }
                    // A click or line move can leave the caret in a hidden marker; typing there would split it.
                    if (selectionStart === selectionEnd && caretInHiddenSyntax(cursorPosition)) {
                        let target = hiddenSyntaxEdge(cursorPosition, cursorPosition >= previousCursorPosition)
                        if (target === cursorPosition)
                            target = hiddenSyntaxEdge(cursorPosition, true)
                        if (target !== cursorPosition) {
                            cursorPosition = target
                            return
                        }
                    }
                    previousCursorPosition = cursorPosition
                    Qt.callLater(refreshMarkdown)
                    Qt.callLater(root.updateActiveOutlineHeading, false)
                }
                onSelectionStartChanged: if (!root.readingMode && !root.finishingCanvasEdit) Qt.callLater(refreshMarkdown)
                onSelectionEndChanged: if (!root.readingMode && !root.finishingCanvasEdit) Qt.callLater(refreshMarkdown)
                onMarkdownMarkerColorChanged: Qt.callLater(refreshMarkdown)
                onMarkdownLinkColorChanged: Qt.callLater(refreshMarkdown)
                onColorChanged: {
                    Qt.callLater(refreshMarkdown)
                    Qt.callLater(refreshParagraphFocus)
                }
                onIsDarkModeChanged: Qt.callLater(refreshMarkdown)
                onFontChanged: {
                    tableHeights = ({})
                    Qt.callLater(refreshMarkdown)
                }
                onInputMethodComposingChanged: {
                    root.noteTyping()
                    Qt.callLater(refreshMarkdown)
                    Qt.callLater(refreshParagraphFocus)
                }
        }
    }

    // Keep the pinch area fixed in the viewport while the document reflows.
    Item {
        anchors.fill: parent
        anchors.topMargin: root.topInset

        PinchHandler {
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
            target: null
            enabled: root.canZoom
            onScaleChanged: factor => {
                if (active && factor > 0)
                    MarkdownEditorSettings.textScale *= factor
            }
        }
    }

    Item {
        id: scrollBarHost
        parent: root.scrollBarOverlay ? root.scrollBarOverlay : root
        anchors.fill: parent
        visible: root.visible && !root.canvasPreview && !root.snapshotMode && !mediaViewer.opened

        OverlayScrollBar {
            id: editorScrollBar
            orientation: Qt.Vertical
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.right: parent.right
            anchors.rightMargin: root.rightInset
        }
    }

    FormattingToolbar {
        id: formattingToolbar
        z: 16
        x: Math.round(root.leftInset + (root.contentAreaWidth - width) / 2)
        availableWidth: root.contentAreaWidth - 32
        shown: root.allowsFormattingToolbar && !root.bottomControlsSuppressed && root.isCurrentTab && !root.modalBlocked
            && (menuOpen || (root.editorHasFocus && !slashCommandPopup.visible && !noteLinkPopup.visible
                && !editor.inputMethodComposing
                && (!root.typing || editor.selectionStart !== editor.selectionEnd)))
        inTable: editor.activeTableIndex >= 0
        activeFormats: shown && !inTable
            ? (editor.text, inspector.activeFormats(editor.textDocument, editor.selectionStart, editor.selectionEnd))
            : 0
        insertCommands: slashCommandPopup.commands
        blurSource: editorScrollView
        devicePixelRatio: root.devicePixelRatio
        darkMode: editor.isDarkMode
        tooltipHost: root.tooltipHost
        tooltipKey: "button:note-format:" + root.tabId
        onFormatRequested: action => {
            editor.applyFormat(action)
            // Table cells report every edit as typing.
            root.typing = false
        }
    }

    WebMediaDropArea {
        id: webMediaDropArea
        anchors.fill: parent
        anchors.topMargin: root.topInset
        z: 15
        active: root.acceptsWebMediaDrop && root.visible
        onMediaDropped: function(x, y, html, urls, text, directPayloadId, directMimeType) {
            root.handleWebMediaDropped(x, y, html, urls, text, directPayloadId, directMimeType)
        }
        onDownloadProgress: function(jobId, received, total) {
            root.updateWebMediaJobProgress(jobId, received, total)
        }
        onDownloadFinished: function(jobId, tempPath, finalUrl, contentDisposition, contentType) {
            const job = root.findWebMediaJob(jobId)
            if (!job)
                return
            const result = webMediaStore.finalizeDownloadedFile(
                tempPath, job.targetRoot, finalUrl, contentDisposition, contentType,
                job.alt || "", note.noteDirectory(), root.workspaceDirectory)
            root.finishWebMediaResult(jobId, result, true)
        }
        onDownloadFailed: function(jobId, errorMessage, httpStatus) {
            const allowFallback = (httpStatus === 401 || httpStatus === 403 || httpStatus === 404 || httpStatus === 0)
            root.finishWebMediaResult(jobId, { ok: false, error: errorMessage }, allowFallback)
        }
    }

    // Draws a note's media preview while it flies between the note and the viewer. Cards carry it,
    // so a viewer that belongs to a canvas also draws the note's own thumbnails.
    Component {
        id: mediaFlightCard

        Item {
            readonly property var card: parent?.shownCard ?? null
            // 1 shows the media like the viewer does, without round corners or play button.
            readonly property real stageBlend: parent?.stageBlend ?? 0
            readonly property bool showsMedia: !!card?.cacheKey || flightRemote.status === Image.Ready
            readonly property real mediaAspect: card?.aspect ?? 0

            RoundedMediaImage {
                anchors.fill: parent
                visible: !!parent.card?.cacheKey
                store: mediaStore
                cacheKey: parent.card?.cacheKey ?? ""
                revision: editor.mediaCacheRevision
                cornerRadius: 10 * (1 - parent.stageBlend)
                preserveAspectCrop: true
            }

            Image {
                id: flightRemote
                anchors.fill: parent
                visible: !parent.card?.cacheKey
                source: parent.card?.remoteUrl ?? ""
                fillMode: Image.PreserveAspectCrop
                asynchronous: false
            }

            VideoPlayGlyph {
                anchors.centerIn: parent
                width: Math.min(72, Math.min(parent.width, parent.height) * 0.30)
                height: width
                opacity: 1 - parent.stageBlend
                visible: parent.card?.kind === "video" && parent.showsMedia
            }
        }
    }

    Item {
        id: viewer
        z: 20
        anchors.fill: parent
        readonly property bool opened: viewerLoader.item?.opened ?? false
        readonly property real topBlurOpacity: viewerLoader.item?.topBlurOpacity ?? 1
        // The preview whose media is away from its place in the note.
        readonly property var homeCard: viewerLoader.item?.homeCard ?? null
        visible: opened && root.isCurrentTab

        function ensureLoaded() {
            if (!viewerLoader.active)
                viewerLoader.active = true
            return viewerLoader.item
        }
        function openMedia(url, alt, name, isVideo) {
            ensureLoaded()?.openMedia(url, alt, name, isVideo)
        }
        function openMediaSequence(items, index, home = null) {
            ensureLoaded()?.openMediaSequence(items, index, home)
        }
        function close() {
            viewerLoader.item?.close()
        }
        function focusViewer() {
            viewerLoader.item?.focusViewer()
        }

        Loader {
            id: viewerLoader
            anchors.fill: parent
            active: false
            sourceComponent: MediaViewer {
                anchors.fill: parent
                backdropHost: root
                topInset: root.topInset
                leftInset: root.leftInset
                rightInset: root.rightInset
                activeTab: root.isCurrentTab
                inputBlocked: root.modalBlocked
                cardDelegate: mediaFlightCard
                onViewerClosed: editor.restoreSelectionAfterViewer()
            }
        }
    }
}
