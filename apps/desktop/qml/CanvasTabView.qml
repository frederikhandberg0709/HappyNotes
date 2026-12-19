import QtQuick
import QtQuick.Controls
import QtQuick.Controls.impl as ControlsImpl
import QtQuick.Dialogs as NativeDialogs
import QtQuick.Effects
import QtQuick.Layouts
import QtQuick.Templates as T
import QtMultimedia
import Notes.Editor

FocusScope {
    id: root
    clip: true

    readonly property bool isCanvasTab: true
    readonly property bool isEditableDocument: true
    property bool snapshotMode: false
    property string snapshotSourceRevision: ""
    property var snapshotReferenceVersions: ({})
    property rect snapshotBounds: Qt.rect(0, 0, 1, 1)
    property real snapshotPixelScale: 1
    property MediaImageStore externalMediaStore: null
    property bool snapshotDirty: false
    property var pendingSnapshotCards: []
    property int snapshotLoadedCount: 0
    readonly property int snapshotBatchSize: 16
    property int tabId: 0
    property real topInset: 0
    property real leftInset: 0
    property real rightInset: 0
    property bool isCurrentTab: false
    property bool modalBlocked: false
    property var tooltipHost: null
    property url workspaceFolder
    property string workspaceDirectory: ""
    property real textBaseFontSize: 13
    property bool linkModifierHeld: false
    property string fileName: ""
    property string fileUrl: ""
    // Supplies page snapshots for Markdown cards too small to render their note live.
    readonly property string diskWarning: diskMonitor.warning
    onDiskWarningChanged: if (!diskWarning.length) autoSave.documentEdited()
    property bool canvasModified: false
    property bool modified: false

    signal metadataChanged(int tabId, string title, string fileUrl, bool modified)
    signal fileError(string heading, string message)
    // An object's file is gone. The dialog names the file.
    signal missingFileError(string heading, string message, string fileName, string fileExtension)
    function reportMissingFile(heading, card) {
        // The extension is shown faded only when the name was split from it.
        const baseName = card?.referenceBaseName || ""
        const name = baseName || (card?.reference || "").split("/").pop() || ""
        missingFileError(heading, qsTr("This file could not be found in this workspace."),
            name, baseName ? (card.referenceExtension || "") : "")
    }
    // Space taken by the zoom controls above the bottom edge; toasts stay above it.
    readonly property real bottomControlsHeight: zoomControls.height + zoomControls.bottomMargin
    property bool bottomControlsSuppressed: false

    signal toastRequested(string heading, string message, bool isError)
    signal actionToastRequested(string heading, string message, string actionLabel, var onConfirm, var onDismiss, string iconName)
    signal actionPromptConfirmRequested()
    signal actionPromptDismissRequested()
    signal fileSavedAs(string fileUrl)
    signal fileRequested(string fileUrl)
    signal revealRequested(string fileUrl)
    signal markdownSaved(string fileUrl)
    signal snapshotRequested(string fileUrl)
    signal itemRenamed(string oldUrl, string newUrl, string newName, bool isDir)
    signal workspaceRefreshRequested()

    // Cards that lie directly on the canvas. Folders list the cards inside them as `members`.
    property var cards: []
    property var folderMembers: ({})
    property string openFolderId: ""
    readonly property var openFolder: openFolderId ? cards.find(card => card.id === openFolderId) ?? null : null
    property string renamingCardId: ""
    property string dropFolderId: ""
    property bool folderArrivals: false
    // Cards flying between the canvas and a folder. See CanvasFolderCard.flights.
    property var cardFlights: ({})
    property var flightItems: []
    // How far the cards were dragged before they were dropped into a folder.
    property point flightOffset: Qt.point(0, 0)
    // This card is already in its new place.
    property string draggedOutId: ""
    property var documentAttachments: []
    readonly property int missingAttachmentCount: documentAttachments.filter(item => item.isMissing).length
    property var selectedIds: new Set()
    // Shift-click or Command-click (Ctrl-click off macOS) adds an object to the selection or takes it out.
    function isSelectionToggle(modifiers) {
        return !!(modifiers & (Qt.ShiftModifier | Qt.ControlModifier))
    }
    function addToSelection(id) {
        if (selectedIds.has(id))
            return
        const next = new Set(selectedIds)
        next.add(id)
        selectedIds = next
    }
    function removeFromSelection(id) {
        if (!selectedIds.has(id))
            return
        const next = new Set(selectedIds)
        next.delete(id)
        selectedIds = next
    }
    // A folder stays open while it is selected.
    onSelectedIdsChanged: {
        if (openFolderId && !selectedIds.has(openFolderId))
            openFolderId = ""
        // A video plays inline only while its card is selected.
        if (inlineVideoId && !selectedIds.has(inlineVideoId))
            stopInlineVideo()
        updateHoverMeasurements()
    }
    // The video card playing in the canvas. One player serves it, and the card draws its frames.
    property string inlineVideoId: ""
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

    // Plays a video card in place, muted at first, or resumes it when it is already loaded.
    function playInlineVideo(card) {
        if (snapshotMode || !card.referenceUrl)
            return
        if (inlineVideoId !== card.modelData.id) {
            stopInlineVideo()
            inlineVideoAudio.muted = true
            inlineVideoAudio.volume = 1
            inlineVideoId = card.modelData.id
            inlineVideoPlayer.source = card.referenceUrl
        } else if (inlineVideoPlayer.duration > 0
            && inlineVideoPlayer.position >= inlineVideoPlayer.duration - 50) {
            inlineVideoPlayer.position = 0
        }
        inlineVideoPlayer.play()
    }

    // Removes the inline player and releases its file. The card shows its poster again.
    function stopInlineVideo() {
        if (!inlineVideoId)
            return
        inlineVideoPlayer.stop()
        inlineVideoId = ""
        inlineVideoPlayer.source = ""
    }
    readonly property var selectedCard: selectedIds.size === 1
        ? cards.find(card => selectedIds.has(card.id)) || null : null
    property point cardDragDelta: Qt.point(0, 0)
    onCardDragDeltaChanged: scheduleCoveredLabelsUpdate()
    readonly property bool cardMoveActive: viewport.cardMoveArea !== null
    onCardMoveActiveChanged: scheduleCoveredLabelsUpdate()
    property bool folderDragActive: false
    readonly property bool cardTransformActive: cardMoveActive || resizeTarget !== null || folderDragActive
    property var coveredLabelIds: ({})
    property bool coveredLabelsDirty: false
    property var camera: ({
        offsetX: snapshotMode ? (viewport.width - snapshotBounds.width) / 2 - snapshotBounds.x : 0,
        offsetY: snapshotMode ? (viewport.height - snapshotBounds.height) / 2 - snapshotBounds.y : 0,
        zoom: 1
    })
    readonly property real offsetX: camera.offsetX
    readonly property real offsetY: camera.offsetY
    readonly property real zoom: camera.zoom
    // New cards have the same size at ordinary zoom levels. Beyond those they look as large as
    // they would at the nearest one, so they are neither tiny nor huge.
    readonly property real insertionScale: Math.max(0.5, Math.min(2, zoom)) / zoom
    property real animatedZoom: 1
    readonly property real minimumZoom: 0.02
    readonly property real maximumZoom: 8
    property bool initialFitPending: false
    property string pendingFocusCardId: ""
    property bool canUndo: false
    property bool canRedo: false
    property bool spaceHeld: false
    property bool altHeld: false
    property bool snapBypassHeld: false
    property bool editingPointer: false
    onEditingPointerChanged: {
        if (editingPointer)
            activeGuideTargetRect = null
        else
            updateHoverMeasurements()
    }
    readonly property real guideSnapThresholdPx: 6
    readonly property bool guidelinesEnabled: AppearanceSettings.canvasObjectGuidelines && !snapshotMode
    onGuidelinesEnabledChanged: {
        if (!guidelinesEnabled)
            endGuideSession()
        else
            updateHoverMeasurements()
    }
    property bool guideSessionActive: false
    property var guideMoveStartBounds: null
    property var activeAlignmentGuides: []
    property var activeSpacingGuides: []
    property var activeGuideTargetRect: null
    property Item resizeTarget: null
    onResizeTargetChanged: scheduleCoveredLabelsUpdate()
    property Item textEditingCard: null
    readonly property Item textEditor: textEditingCard?.textEditor ?? null
    property var textAppearanceDraft: ({})
    readonly property bool textModified: !!textEditor
        && (textEditor.canvasTextModified || Object.keys(textAppearanceDraft).length > 0)
    onTextModifiedChanged: updateModified()
    property string markdownEditingId: ""
    property Item markdownEditor: null
    property Item webInteractiveCard: null
    property var loadedWebCardIds: new Set()
    property var webPreviewVersions: ({})
    readonly property Item webCardItem: webInteractiveCard?.webCardItem ?? null
    readonly property bool webModified: !!webCardItem && webCardItem.hasPendingChanges
    onWebModifiedChanged: updateModified()
    property string relinkCardId: ""
    readonly property bool hasOpenDialog: referenceDialog.visible || relinkDialog.visible
        || linkDialog.visible || websiteDialog.visible
        || inlineSaveDialog.visible || textToolbar.colorDialogOpen
    readonly property alias mediaViewer: viewer
    readonly property bool inputEnabled: isCurrentTab && !modalBlocked && !hasOpenDialog && !viewer.opened
    // Folders follow the pointer while a card flies back, so it lands in the right hover state.
    readonly property bool folderInputEnabled: inputEnabled
        || (viewer.flyingHome && isCurrentTab && !modalBlocked && !hasOpenDialog)
    readonly property bool zoomEnabled: inputEnabled && !editingPointer && (textEditor ?? markdownEditor)?.mediaViewer.opened !== true
    readonly property bool commandEnabled: zoomEnabled && !markdownEditingId && !textEditingCard && !webInteractiveCard
        && !renamingCardId
    onCommandEnabledChanged: {
        if (!commandEnabled) {
            altHeld = false
            snapBypassHeld = false
            if (!editingPointer)
                clearGuidelines()
        }
    }
    readonly property bool acceptsSidebarFileDrop: commandEnabled && fileUrl.length > 0
    readonly property bool acceptsWebMediaDrop: !snapshotMode && commandEnabled && fileUrl.length > 0
    readonly property var sidebarDropKinds: ["markdown", "image", "video"]
    property var pendingWebMediaJobs: []
    property int nextWebMediaJobSeq: 1
    Component.onDestruction: canvasWebMediaDropArea.cancelAll()
    SystemPalette { id: colors }
    // Matches the Attachments panel, so a missing file reads the same in both places.
    readonly property color warningColor: colors.base.hslLightness < 0.5 ? "#fbbf24" : "#d97706"
    CanvasFile { id: file }
    Connections {
        target: GeneralSettings
        function onCanvasNameLabelsChanged() { root.scheduleCoveredLabelsUpdate() }
    }
    WebMediaStore {
        id: webMediaStore
        mediaFolderMode: GeneralSettings.mediaFolderMode
        mediaFolderPath: GeneralSettings.mediaFolderPath
    }
    DocumentDiskMonitor {
        id: diskMonitor
        fileUrl: root.fileUrl
        fileName: root.fileName
        modified: root.canvasModified || root.textModified || root.webModified
        reloadBlocked: root.modalBlocked || root.hasOpenDialog || root.editingPointer || panArea.pressed
            || root.markdownEditingId.length > 0 || !!root.textEditingCard || !!root.webInteractiveCard
            || root.renamingCardId.length > 0
        diskChanged: () => file.diskChanged()
        hasLocalEdits: () => file.isModified() || root.textModified || root.webModified
        reloadFromDisk: () => root.reloadFromDisk()
    }
    DocumentAutoSave {
        id: autoSave
        pending: root.canvasModified && root.fileUrl.length > 0
        paused: root.modalBlocked || root.hasOpenDialog || root.diskWarning.length > 0
            || root.editingPointer || panArea.pressed
            || !!root.textEditingCard || !!root.webInteractiveCard
        writeDocument: showError => root.saveCanvasFile(undefined, showError, true)
    }
    Timer {
        id: snapshotBatchTimer
        interval: 16
        repeat: true
        onTriggered: root.appendSnapshotCardBatch()
    }
    // Markdown cards show captures of their note, redrawn at sharper steps as the zoom settles.
    // Notes load only to take a capture or to be edited, so zooming never waits on note layout.
    property bool zoomSettled: true
    property int markdownCaptureCount: 0
    readonly property int maxMarkdownCaptures: 3
    // Double-clicking a Markdown card smaller than this content zoom flies in before editing it.
    readonly property real markdownEditZoom: 0.75
    // A camera move in progress: { anchor, fromPoint, toPoint, fromZoom, toZoom, done }.
    property var cameraFlight: null
    property real cameraFlightProgress: 0
    onZoomChanged: {
        zoomSettled = false
        zoomSettleTimer.restart()
    }
    Timer {
        id: zoomSettleTimer
        interval: 180
        onTriggered: root.zoomSettled = true
    }
    NumberAnimation {
        id: cameraFlightAnimation
        target: root
        property: "cameraFlightProgress"
        from: 0
        to: 1
        duration: 380
        easing.type: Easing.InOutCubic
        onFinished: {
            const flight = root.cameraFlight
            root.cameraFlight = null
            flight?.done()
        }
    }
    onCameraFlightProgressChanged: {
        const flight = cameraFlight
        if (!flight)
            return
        const t = cameraFlightProgress
        // Zoom eases in log space, so the scene scales at an even rate.
        const nextZoom = Math.exp(Math.log(flight.fromZoom) + (Math.log(flight.toZoom) - Math.log(flight.fromZoom)) * t)
        const screenX = flight.fromPoint.x + (flight.toPoint.x - flight.fromPoint.x) * t
        const screenY = flight.fromPoint.y + (flight.toPoint.y - flight.fromPoint.y) * t
        setCamera(screenX - flight.anchor.x * nextZoom, screenY - flight.anchor.y * nextZoom, nextZoom)
    }
    Timer {
        id: attachmentsRefreshTimer
        interval: 120
        onTriggered: root.refreshAttachments()
    }
    ListModel { id: cardModel }
    MediaImageStore { id: ownedMediaStore }
    readonly property MediaImageStore mediaStore: externalMediaStore || ownedMediaStore
    LinkThumbnailStore { id: linkThumbnails }
    readonly property LinkThumbnailStore linkThumbnailStore: linkThumbnails

    function notifyMetadata() {
        if (tabId > 0)
            metadataChanged(tabId, fileName, fileUrl, modified)
    }

    function updateModified() {
        canvasModified = file.isModified()
        const dirty = canvasModified || textModified || webModified || markdownEditor?.isDocumentModified() === true
        if (dirty !== modified) {
            modified = dirty
            notifyMetadata()
        }
    }

    // The model converts its values on every access, so it leaves out the folder contents.
    function cardModelEntry(card) {
        const data = Object.assign({}, card)
        delete data.members
        return { cardId: card.id, cardData: data, departing: false }
    }

    function updateFolderMembers(nextCards, departures) {
        const next = {}
        // A folder that is being emptied keeps its cards until they have left.
        for (const id in folderMembers) {
            if (departures.has(id) || cardItemById(id)?.departing)
                next[id] = folderMembers[id]
        }
        for (const card of nextCards) {
            if (card.kind !== "folder")
                continue
            const previous = folderMembers[card.id]
            next[card.id] = previous && JSON.stringify(previous) === JSON.stringify(card.members)
                ? previous : card.members
        }
        folderMembers = next
    }

    function appendSnapshotCardBatch() {
        const end = Math.min(pendingSnapshotCards.length, snapshotLoadedCount + snapshotBatchSize)
        for (let i = snapshotLoadedCount; i < end; ++i)
            cardModel.append(cardModelEntry(pendingSnapshotCards[i]))
        snapshotLoadedCount = end
        if (snapshotLoadedCount >= pendingSnapshotCards.length)
            snapshotBatchTimer.stop()
    }

    function refreshCards(reset = false) {
        // Every load, save and move refreshes the cards, so keep previews in this vault.
        linkThumbnails.folder = file.referenceFolder()
        const nextCards = JSON.parse(file.cards())
        const departures = new Set()
        const flights = reset || snapshotMode ? [] : planFlights(nextCards, departures)
        if (reset || flights.length)
            finishFlights()
        updateFolderMembers(nextCards, departures)
        folderArrivals = flights.some(flight => flight.entering)
        if (snapshotMode && reset) {
            snapshotBounds = contentBounds(nextCards)
            snapshotBatchTimer.stop()
            cardModel.clear()
            cards = nextCards
            pendingSnapshotCards = nextCards
            snapshotLoadedCount = 0
            appendSnapshotCardBatch()
            if (snapshotLoadedCount < pendingSnapshotCards.length)
                snapshotBatchTimer.start()
            return
        }
        if (snapshotMode)
            snapshotBounds = contentBounds(nextCards)
        const nextIds = new Set(nextCards.map(card => card.id))
        if (inlineVideoId && !nextIds.has(inlineVideoId))
            stopInlineVideo()
        const previous = new Map()
        if (reset) {
            cardModel.clear()
        } else {
            for (const card of cards)
                previous.set(card.id, card)
            for (let i = cardModel.count - 1; i >= 0; --i) {
                const entry = cardModel.get(i)
                if (nextIds.has(entry.cardId) || entry.departing)
                    continue
                if (departures.has(entry.cardId)) {
                    // Stay behind the current cards until the animation is done.
                    cardModel.setProperty(i, "departing", true)
                    cardModel.move(i, cardModel.count - 1, 1)
                } else {
                    cardModel.remove(i)
                }
            }
        }

        for (let i = 0; i < nextCards.length; ++i) {
            const card = nextCards[i]
            const oldCard = previous.get(card.id)
            if (!oldCard) {
                cardModel.insert(i, cardModelEntry(card))
                continue
            }
            if (cardModel.get(i).cardId !== card.id) {
                // Move a run of cards together when it already has the desired order.
                let from = i + 1
                while (cardModel.get(from).cardId !== card.id)
                    ++from
                let count = 1
                while (from + count < cardModel.count
                       && cardModel.get(from + count).cardId === nextCards[i + count]?.id)
                    ++count
                cardModel.move(from, i, count)
            }
            if (JSON.stringify(oldCard) !== JSON.stringify(card))
                cardModel.setProperty(i, "cardData", cardModelEntry(card).cardData)
        }

        cards = nextCards
        folderArrivals = false
        startFlights(flights)
        const remainingSelection = new Set(Array.from(selectedIds).filter(id => nextIds.has(id)))
        if (remainingSelection.size !== selectedIds.size)
            selectedIds = remainingSelection
        if (renamingCardId && !nextIds.has(renamingCardId))
            renamingCardId = ""
        canUndo = file.canUndo()
        canRedo = file.canRedo()
        updateModified()
        autoSave.documentEdited()
        if (!snapshotMode && altHeld)
            updateHoverMeasurements()
        updateCoveredLabels()
        if (reset)
            Qt.callLater(refreshAttachments)
        else if (!snapshotMode)
            attachmentsRefreshTimer.restart()
    }

    // Finds the cards that moved between the canvas and a folder since the last refresh.
    // Adds the items that have to outlive the change to `departures`.
    function planFlights(nextCards, departures) {
        if (!isCurrentTab || !visible)
            return []
        const flights = []
        const onCanvas = new Map(cards.map(card => [card.id, card]))
        const inFolder = new Map()
        for (const folder of cards)
            (folder.members ?? []).forEach((member, index) => inFolder.set(member.id, { folder: folder, index: index }))
        const nextIds = new Set(nextCards.map(card => card.id))
        for (const next of nextCards) {
            (next.members ?? []).forEach((member, index) => {
                const card = onCanvas.get(member.id)
                if (!card)
                    return
                flights.push({ card: card, entering: true, folderId: next.id, index: index })
                // Media looks the same in a folder. Other cards blend into their folder look.
                if (card.kind !== "image" && card.kind !== "video")
                    departures.add(card.id)
            })
            const source = inFolder.get(next.id)
            const item = source ? folderItem(source.folder.id) : null
            if (!item || draggedOutId === next.id)
                continue
            const folderLeaves = !nextIds.has(source.folder.id)
            if (folderLeaves)
                departures.add(source.folder.id)
            flights.push({ card: next, entering: false, waits: folderLeaves && !item.open,
                door: folderDoor(source.folder, source.index) })
        }
        return flights
    }

    // The place where a card enters or leaves the folder, in canvas coordinates.
    function folderDoor(folder, index) {
        const door = folderItem(folder.id).doorGeometry(index)
        return {
            x: folder.position.x + door.x / zoom,
            y: folder.position.y + door.y / zoom,
            width: door.width / zoom,
            height: door.height / zoom,
            rotation: door.rotation
        }
    }

    function startFlights(flights) {
        if (!flights.length)
            return
        const phases = {}
        const items = []
        for (const flight of flights) {
            const card = flight.card
            const media = card.kind === "image" || card.kind === "video"
            const folder = flight.entering ? cards.find(item => item.id === flight.folderId) : null
            const offset = flight.entering ? flightOffset : Qt.point(0, 0)
            phases[card.id] = flight.entering ? "entering" : flight.waits ? "waiting" : "leaving"
            items.push(flightComponent.createObject(folderFlightLayer, {
                card: card,
                entering: flight.entering,
                door: folder ? folderDoor(folder, flight.index) : flight.door,
                home: Qt.point(card.position.x + card.size.width / 2 + offset.x,
                    card.position.y + card.size.height / 2 + offset.y),
                cardItem: media ? null : cardItemById(card.id),
                waits: !!flight.waits,
                delay: Math.min(items.length, 10) * 24 + (flight.waits ? 180 : 0)
            }))
        }
        cardFlights = phases
        flightItems = items
    }

    function setFlightPhase(id, phase) {
        const phases = Object.assign({}, cardFlights)
        if (phase)
            phases[id] = phase
        else
            delete phases[id]
        cardFlights = phases
    }

    function finishFlight(flight) {
        setFlightPhase(flight.card.id, "")
        flightItems = flightItems.filter(item => item !== flight)
        flight.destroy()
        if (!flightItems.length)
            finishFlights()
    }

    // Puts every card where it belongs.
    function finishFlights() {
        for (const flight of flightItems)
            flight.destroy()
        flightItems = []
        cardFlights = ({})
        for (let i = cardModel.count - 1; i >= 0 && cardModel.get(i).departing; --i)
            cardModel.remove(i)
    }

    function cardItemById(id) {
        for (let i = 0; i < cardItems.count; ++i) {
            const item = cardItems.itemAt(i)
            if (item?.modelData.id === id)
                return item
        }
        return null
    }

    function refreshAttachments() {
        attachmentsRefreshTimer.stop()
        const next = file.attachments(workspaceDirectory) || []
        // Most card edits leave the attachments alone. Keep the panel's scroll position then.
        if (JSON.stringify(next) !== JSON.stringify(documentAttachments))
            documentAttachments = next
    }

    // True when the card is selected, directly or through the folder holding it, or is about to be.
    function isCardSelected(cardId) {
        if (!cardId)
            return false
        if (pendingFocusCardId === cardId || selectedIds.has(cardId))
            return true
        return cards.some(card => selectedIds.has(card.id)
            && (card.members?.some(member => member.id === cardId) ?? false))
    }

    function jumpToAttachmentOccurrence(occurrence) {
        finishTextEditing()
        finishWebEditing()
        if (!finishMarkdownEditing())
            return
        if (viewer.opened)
            viewer.close()
        focusCardById(occurrence.cardId)
    }

    function previewAttachment(attachment, sequence) {
        finishTextEditing()
        viewer.openMediaSequence(sequence, sequence.findIndex(item => item.id === attachment.id))
    }

    function loadFile(url, silent) {
        const error = file.load(url, workspaceFolder)
        if (error) {
            if (!silent)
                fileError(qsTr("Could not open canvas"), error)
            return false
        }
        if (snapshotMode) {
            snapshotSourceRevision = file.snapshotRevision()
            try {
                snapshotReferenceVersions = snapshotSourceRevision
                    ? (JSON.parse(snapshotSourceRevision).references || ({}))
                    : ({})
            } catch (e) {
                snapshotReferenceVersions = ({})
            }
        } else {
            fileName = file.fileName()
            fileUrl = file.fileUrl()
            snapshotDirty = false
            loadedWebCardIds = new Set()
            webPreviewVersions = ({})
        }
        initialFitPending = !snapshotMode
        refreshCards(true)
        if (!snapshotMode && isCurrentTab && viewport.width >= 1 && viewport.height >= 1)
            fitContent()
        if (!snapshotMode)
            snapshotRequested(fileUrl)
        return true
    }

    function snapshotRevision() {
        return file.snapshotRevision()
    }

    function saveSnapshot(image, revision, style, width, height) {
        return file.saveSnapshot(image, revision, style, width, height)
    }

    function snapshotReady() {
        if (snapshotMode && cardModel.count < cards.length)
            return false
        for (let i = 0; i < cards.length; ++i) {
            if (!cardItems.itemAt(i)?.snapshotReady())
                return false
        }
        return true
    }

    // The stored screenshot of a website card, versioned so a new one is never served from cache.
    function webPreviewSource(card) {
        const url = card.webPreview ? file.referenceUrl(card.webPreview) : ""
        if (!url)
            return ""
        const version = snapshotMode
            ? snapshotReferenceVersions[card.webPreview]
            : webPreviewVersions[card.id]
        return version ? url + "?" + encodeURIComponent(version) : url
    }

    function saveWebPreview(id, image, pixelWidth, pixelHeight) {
        if (!snapshotMode && fileUrl && file.saveWebPreview(id, image, pixelWidth, pixelHeight)) {
            const next = Object.assign({}, webPreviewVersions)
            next[id] = (next[id] || 0) + 1
            webPreviewVersions = next
            snapshotRequested(fileUrl)
        }
    }

    function loadWebCard(id) {
        if (!id || loadedWebCardIds.has(id))
            return
        const next = new Set(loadedWebCardIds)
        next.add(id)
        loadedWebCardIds = next
    }

    function unloadWebCard(id) {
        if (!id || !loadedWebCardIds.has(id))
            return
        const item = cardItemById(id)
        if (webInteractiveCard === item)
            finishWebEditing()
        const removeLoaded = () => {
            if (!loadedWebCardIds.has(id))
                return
            const next = new Set(loadedWebCardIds)
            next.delete(id)
            loadedWebCardIds = next
        }
        const webItem = item?.webCardItem
        if (webItem && webItem.pageLoaded && !webItem.loading)
            webItem.capturePreviewNow(removeLoaded)
        else
            removeLoaded()
    }

    function mediaFreshnessKey(card) {
        const version = snapshotMode ? snapshotReferenceVersions[card.reference] : ""
        return version ? card.referenceUrl + "#" + version : card.referenceUrl
    }

    // Align layered cards (markdown, text, link, web) to the physical pixel grid so their
    // rounded-corner MultiEffect layers sample 1:1 instead of bilinearly blurring on subpixel offsets.
    readonly property real displayPixelRatio: Math.max(1, Screen.devicePixelRatio)

    function snapToPixel(value) {
        return snapshotMode ? value : Math.round(value * displayPixelRatio) / displayPixelRatio
    }

    function snapshotTextureSize(width, height) {
        return snapshotMode
            ? Qt.size(Math.max(1, Math.ceil(width * snapshotPixelScale)),
                Math.max(1, Math.ceil(height * snapshotPixelScale)))
            : Qt.size(0, 0)
    }

    function saveDestination(url) {
        return file.saveDestination(url)
    }

    function reloadFromDisk() {
        if (file.load(fileUrl, workspaceFolder))
            return false
        snapshotDirty = false
        loadedWebCardIds = new Set()
        webPreviewVersions = ({})
        refreshCards()
        snapshotRequested(fileUrl)
        return true
    }

    function saveDocument(url) {
        finishCardRename()
        if (textEditingCard) {
            finishTextEditing()
            focusEditor()
        }
        if (webInteractiveCard) {
            finishWebEditing()
            focusEditor()
        }
        return finishMarkdownEditing(true) && saveCanvasFile(url)
    }

    function flushAutoSave() {
        finishCardRename()
        finishTextEditing()
        finishWebEditing()
        markdownEditor?.flushAutoSave()
        updateModified()
        autoSave.flush()
    }

    function saveCanvasFile(url, showError = true, isAutoSave = false) {
        const error = url === undefined ? file.save() : file.saveAs(url, workspaceFolder)
        if (error) {
            if (url === undefined && file.isModified())
                diskMonitor.check()
            if (showError && (url !== undefined || !diskWarning.length))
                fileError(qsTr("Could not save canvas"), error)
            return false
        }
        fileName = file.fileName()
        fileUrl = file.fileUrl()
        updateModified()
        if (url !== undefined) {
            refreshCards(true)
            notifyMetadata()
            fileSavedAs(fileUrl)
        }
        if (!isAutoSave || !isCurrentTab) {
            snapshotDirty = false
            snapshotRequested(fileUrl)
        } else {
            snapshotDirty = true
        }
        return true
    }

    function relocateFile(url) {
        if (!file.relocate(url, workspaceFolder))
            return false
        finishCardRename()
        finishTextEditing()
        finishWebEditing()
        fileUrl = file.fileUrl()
        fileName = file.fileName()
        refreshCards(true)
        notifyMetadata()
        return true
    }

    function relocateReference(oldUrl, newUrl, isDir = false) {
        if (file.relocateReference(oldUrl, newUrl, !!isDir))
            refreshCards()
    }

    function focusEditor() {
        if (!isCurrentTab)
            return
        if (viewer.opened)
            viewer.focusViewer()
        else if (textEditor)
            textEditor.focusEditor()
        else if (markdownEditor)
            markdownEditor.focusEditor()
        else if (webCardItem)
            webCardItem.focusWebView()
        else
            viewport.forceActiveFocus()
    }

    function finishWebEditing() {
        if (!webInteractiveCard)
            return
        const card = webInteractiveCard
        const changes = card.webCardItem?.pendingChanges() ?? null
        webInteractiveCard = null
        if (changes && file.updateWebCard(card.modelData.id, JSON.stringify(changes)))
            refreshCards()
        else
            updateModified()
    }

    function finishTextEditing(discard = false) {
        if (!textEditingCard)
            return
        const editor = textEditor
        const changes = Object.assign({}, textAppearanceDraft)
        if (!discard && editor.canvasTextModified)
            changes.markdown = editor.canvasText
        if (!discard && textModified && file.updateTextCard(textEditingCard.modelData.id, JSON.stringify(changes)))
            refreshCards()
        editor.restoreCanvasText()
        textAppearanceDraft = ({})
        textEditingCard = null
    }

    function finishUnfocusedTextEditing() {
        if (textEditor && !textEditor.canvasTextHasFocus && !textToolbar.activeFocus
            && !textToolbar.busy && !modalBlocked && root.Window.window?.active)
            finishTextEditing()
    }

    function changeTextAppearance(card, key, value) {
        if (card.markdownCard) {
            if (file.updateMarkdownCard(card.modelData.id, JSON.stringify({ [key]: value })))
                refreshCards()
        } else if (textEditingCard === card) {
            const draft = Object.assign({}, textAppearanceDraft)
            if (card.storedAppearance[key] === value)
                delete draft[key]
            else
                draft[key] = value
            textAppearanceDraft = draft
        } else if (file.updateTextCard(card.modelData.id, JSON.stringify({ [key]: value }))) {
            refreshCards()
        }
    }

    function formatTextCard(card, action) {
        if (card?.editingText)
            card.textEditor[action]()
    }

    function finishMarkdownEditing(saveRequested = false) {
        if (!markdownEditor)
            return true
        if (markdownEditor.isDocumentModified()) {
            if (!saveRequested && (!GeneralSettings.autoSave || markdownEditor.diskWarning.length > 0)) {
                inlineSaveDialog.open()
                return false
            }
            if (!markdownEditor.saveDocument())
                return false
        }
        closeMarkdownEditor(markdownEditor)
        return true
    }

    function closeMarkdownEditor(editor) {
        saveMarkdownScroll(markdownEditingId, editor)
        editor.finishingCanvasEdit = true
        markdownEditor = null
        // Switch back to the passive preview after the current input handler returns.
        const closedId = markdownEditingId
        Qt.callLater(() => {
            if (!markdownEditor && markdownEditingId === closedId)
                markdownEditingId = ""
        })
        updateModified()
    }

    // A Markdown card keeps the part of its note it was left scrolled to, in its capture and when edited again.
    function saveMarkdownScroll(id, editor) {
        const card = cardItemById(id)
        if (!card?.markdownCard || !editor)
            return
        const anchor = editor.currentCanvasScrollAnchor()
        const stored = card.modelData.scrollAnchor ?? null
        if (!anchor === !stored && (!anchor
            || (anchor.position === stored.position && Math.abs(anchor.offset - stored.offset) < 0.5)))
            return
        if (file.updateMarkdownCard(id, JSON.stringify({ scrollAnchor: anchor })))
            refreshCards()
    }

    function boundedZoom(scale) {
        return Math.max(minimumZoom, Math.min(maximumZoom, scale))
    }

    function setCamera(nextOffsetX, nextOffsetY, nextZoom) {
        camera = { offsetX: nextOffsetX, offsetY: nextOffsetY, zoom: nextZoom }
    }

    function panBy(dx, dy) {
        if (dx === 0 && dy === 0)
            return
        cancelCameraFlight()
        setCamera(camera.offsetX + dx, camera.offsetY + dy, camera.zoom)
    }

    function applyZoomAt(next, x, y, dx = 0, dy = 0) {
        if (next === camera.zoom && dx === 0 && dy === 0)
            return
        cancelCameraFlight()
        const ratio = next / camera.zoom
        setCamera(
            x - (x - camera.offsetX) * ratio + dx,
            y - (y - camera.offsetY) * ratio + dy,
            next
        )
    }

    // Flies the camera so a card's content shows at its natural size: the whole card centered if it
    // fits, otherwise the point at the given card fraction stays where it is on screen.
    function flyToCard(card, fraction, done) {
        zoomAnimation.stop()
        cancelCameraFlight()
        const position = card.modelData.position
        const size = card.modelData.size
        const toZoom = boundedZoom(1 / Math.max(0.01, card.contentScale))
        const visibleLeft = leftInset
        const visibleWidth = Math.max(1, viewport.width - leftInset - rightInset)
        const visibleTop = topInset
        const visibleHeight = Math.max(1, viewport.height - topInset)
        const fits = size.width * toZoom <= visibleWidth - 80 && size.height * toZoom <= visibleHeight - 80
        const anchor = fits || !fraction
            ? Qt.point(position.x + size.width / 2, position.y + size.height / 2)
            : Qt.point(position.x + size.width * fraction.x, position.y + size.height * fraction.y)
        const fromPoint = Qt.point(camera.offsetX + anchor.x * zoom, camera.offsetY + anchor.y * zoom)
        const toPoint = fits || !fraction
            ? Qt.point(visibleLeft + visibleWidth / 2, visibleTop + visibleHeight / 2)
            : fromPoint
        cameraFlight = { anchor, fromPoint, toPoint, fromZoom: zoom, toZoom, done }
        cameraFlightProgress = 0
        cameraFlightAnimation.restart()
    }

    function cancelCameraFlight() {
        if (!cameraFlight)
            return
        cameraFlight = null
        cameraFlightAnimation.stop()
    }

    function zoomAt(factor, x, y) {
        zoomAnimation.stop()
        applyZoomAt(boundedZoom(zoom * factor), x, y)
    }

    function zoomWithWheel(event, anchor) {
        const delta = event.pixelDelta.x || event.pixelDelta.y ? event.pixelDelta.y : event.angleDelta.y
        if (delta)
            zoomAt(Math.pow(1.0018, delta), anchor.x, anchor.y)
    }

    function centerZoom(factor) {
        zoomAt(factor, viewport.width / 2, viewport.height / 2)
    }

    // The middle of the part of the canvas clear of floating sidebars, in viewport coordinates.
    function visibleCenter() {
        return Qt.point(leftInset + Math.max(1, viewport.width - leftInset - rightInset) / 2, viewport.height / 2)
    }

    // Moves the view, keeping its zoom, so a canvas point is in the middle of it.
    function centerViewOn(point, animated) {
        zoomAnimation.stop()
        cancelCameraFlight()
        const center = visibleCenter()
        if (!animated) {
            setCamera(center.x - point.x * zoom, center.y - point.y * zoom, zoom)
            return
        }
        cameraFlight = {
            anchor: point,
            fromPoint: Qt.point(offsetX + point.x * zoom, offsetY + point.y * zoom),
            toPoint: center,
            fromZoom: zoom,
            toZoom: zoom,
            done: () => {}
        }
        cameraFlightProgress = 0
        cameraFlightAnimation.restart()
    }

    // Scrolling over the minimap pans or zooms the canvas the way it does over the canvas itself.
    function minimapWheel(event) {
        if (!zoomEnabled || panArea.pressed)
            return
        const zoomGesture = event.modifiers & (Qt.ControlModifier | Qt.MetaModifier)
        const hasPixelDelta = event.pixelDelta.x !== 0 || event.pixelDelta.y !== 0
        const trackpadScroll = hasPixelDelta && (event.phase !== Qt.NoScrollPhase
            || event.device.type === PointerDevice.TouchPad)
        if (trackpadScroll && !zoomGesture) {
            zoomAnimation.stop()
            panBy(event.pixelDelta.x, event.pixelDelta.y)
        } else {
            const center = visibleCenter()
            zoomWithWheel(event, center)
        }
    }

    function animateCenterZoom(factor) {
        // Repeated shortcuts step from the pending destination while animating from the visible zoom.
        const destination = zoomAnimation.running ? zoomAnimation.to : zoom
        const next = boundedZoom(destination * factor)
        if (next === destination)
            return
        zoomAnimation.stop()
        zoomAnimation.from = zoom
        zoomAnimation.to = next
        zoomAnimation.start()
    }

    function updateSnapshotBounds() {
        const next = contentBounds(cards, true)
        if (Math.abs(next.x - snapshotBounds.x) > 0.5
            || Math.abs(next.y - snapshotBounds.y) > 0.5
            || Math.abs(next.width - snapshotBounds.width) > 0.5
            || Math.abs(next.height - snapshotBounds.height) > 0.5) {
            snapshotBounds = next
        }
    }

    function contentBounds(content, useRenderedSize = false) {
        if (!content.length)
            return Qt.rect(0, 0, 1, 1)
        let left = Infinity
        let top = Infinity
        let right = -Infinity
        let bottom = -Infinity
        for (let i = 0; i < content.length; ++i) {
            const card = content[i]
            const angle = card.rotation * Math.PI / 180
            const cosine = Math.abs(Math.cos(angle))
            const sine = Math.abs(Math.sin(angle))
            const width = snapshotMode ? Math.max(1, card.size.width) : card.size.width
            const height = snapshotMode ? Math.max(1, card.size.height) : card.size.height
            const centerX = card.position.x + width / 2
            const centerY = card.position.y + height / 2
            const size = useRenderedSize ? cardItems.itemAt(i)?.visibleSize : null
            const renderedWidth = size?.width ?? width
            const renderedHeight = size?.height ?? height
            const halfWidth = (renderedWidth * cosine + renderedHeight * sine) / 2
            const halfHeight = (renderedWidth * sine + renderedHeight * cosine) / 2
            left = Math.min(left, centerX - halfWidth)
            top = Math.min(top, centerY - halfHeight)
            right = Math.max(right, centerX + halfWidth)
            bottom = Math.max(bottom, centerY + halfHeight)
        }
        return Qt.rect(left, top, right - left, bottom - top)
    }

    function focusCardById(cardId) {
        if (!cardId || cardId.length === 0)
            return
        if (viewport.width < 1 || viewport.height < 1) {
            pendingFocusCardId = cardId
            initialFitPending = false
            return
        }
        let target = null
        let memberIndex = -1
        for (let i = 0; i < cards.length; ++i) {
            memberIndex = cards[i]?.members?.findIndex(member => member.id === cardId) ?? -1
            if (cards[i]?.id === cardId || memberIndex >= 0) {
                target = cards[i]
                break
            }
        }
        pendingFocusCardId = ""
        if (!target)
            return
        zoomAnimation.stop()
        selectedIds = new Set([target.id])
        let bounds = contentBounds([target])
        if (memberIndex >= 0) {
            openFolderId = target.id
            const folder = folderItem(target.id)
            folder?.showMember(memberIndex)
            if (folder)
                folder.keyIndex = memberIndex
            const unit = bounds.width / 196
            bounds = Qt.rect(bounds.x - 120 * unit, bounds.y - 180 * unit, 436 * unit, bounds.height + 180 * unit)
        }
        // Keep the card clear of floating sidebars.
        const visibleWidth = viewport.width - leftInset - rightInset
        const availableWidth = Math.max(1, visibleWidth - 140)
        const availableHeight = Math.max(1, viewport.height - 160)
        const nextZoom = Math.max(minimumZoom, Math.min(1, availableWidth / Math.max(1, bounds.width),
            availableHeight / Math.max(1, bounds.height)))
        setCamera(
            leftInset + visibleWidth / 2 - (bounds.x + bounds.width / 2) * nextZoom,
            viewport.height / 2 - (bounds.y + bounds.height / 2) * nextZoom,
            nextZoom
        )
        initialFitPending = false
        focusEditor()
    }

    function fitContent() {
        if (viewport.width < 1 || viewport.height < 1)
            return
        zoomAnimation.stop()
        if (!cards.length) {
            setCamera(viewport.width / 2, viewport.height / 2, 1)
            initialFitPending = false
            return
        }
        const bounds = contentBounds(cards)
        const availableWidth = Math.max(1, viewport.width - 112)
        const availableHeight = Math.max(1, viewport.height - 148)
        const nextZoom = Math.max(minimumZoom, Math.min(1, availableWidth / Math.max(1, bounds.width),
            availableHeight / Math.max(1, bounds.height)))
        setCamera(
            viewport.width / 2 - (bounds.x + bounds.width / 2) * nextZoom,
            viewport.height / 2 - (bounds.y + bounds.height / 2) * nextZoom,
            nextZoom
        )
        initialFitPending = false
    }

    function folderItem(id) {
        return cardItemById(id)?.folderItem ?? null
    }

    function toggleFolder(id) {
        if (openFolderId === id) {
            openFolderId = ""
            return
        }
        selectedIds = new Set([id])
        openFolderId = id
        revealOpenFolder()
    }

    // Pans just enough to show the cards that fan out above the folder.
    function revealOpenFolder() {
        const item = folderItem(openFolderId)
        if (!item?.members.length)
            return
        const unit = item.unit
        const corner = item.mapToItem(viewport, 0, 0)
        const shift = (start, end, low, high) => end - start > high - low ? 0
            : Math.max(low - start, 0) + Math.min(high - end, 0)
        folderReveal.stop()
        folderReveal.dx = shift(corner.x - 85 * unit, corner.x + 281 * unit, leftInset + 12, viewport.width - rightInset - 12)
        folderReveal.dy = shift(corner.y - 185 * unit, corner.y + item.height, 12, viewport.height - 12)
        folderReveal.progress = 0
        if (folderReveal.dx || folderReveal.dy)
            folderReveal.start()
    }

    function groupSelected() {
        const id = file.group(Array.from(selectedIds), 100 / zoom)
        if (!id)
            return
        refreshCards()
        selectedIds = new Set([id])
        renameFolder(id)
    }

    function ungroupSelected() {
        const folders = cards.filter(card => card.kind === "folder" && selectedIds.has(card.id))
        if (!folders.length)
            return
        const remaining = Array.from(selectedIds).filter(id => !folders.some(card => card.id === id))
        const released = file.ungroup(folders.map(card => card.id))
        refreshCards()
        selectedIds = new Set(remaining.concat(Array.from(released)))
        focusEditor()
    }

    function addToFolder(folderId, ids, draggedX = 0, draggedY = 0) {
        flightOffset = Qt.point(draggedX, draggedY)
        if (file.addToFolder(folderId, ids))
            refreshCards()
        flightOffset = Qt.point(0, 0)
    }

    function takeOutOfFolder(id, x, y) {
        if (file.takeOutOfFolder(id, x, y))
            refreshCards()
        focusEditor()
    }

    // Places the card in the first free spot beside its folder.
    function takeOutBesideFolder(folder, id) {
        let x = folder.position.x + folder.size.width + 24
        let y = folder.position.y
        while (cards.some(card => Math.abs(card.position.x - x) < 1 && Math.abs(card.position.y - y) < 1)) {
            x += 24
            y += 24
        }
        takeOutOfFolder(id, x, y)
    }

    function renameCard(id) {
        const item = cardItemById(id)
        if (!item)
            return
        if (!item.canRename) {
            if (item.reference)
                reportMissingFile(qsTr("Could not rename file"), item.modelData)
            return
        }
        finishTextEditing()
        finishWebEditing()
        if (!finishMarkdownEditing())
            return
        if (renamingCardId && renamingCardId !== id)
            finishCardRename()
        openFolderId = ""
        spaceHeld = false
        selectedIds = new Set([id])
        renamingCardId = id
    }

    function renameFolder(id) {
        renameCard(id)
    }

    function finishCardRename() {
        if (!renamingCardId)
            return
        const item = cardItemById(renamingCardId)
        if (!item) {
            renamingCardId = ""
            return
        }
        if (item.folderCard)
            item.folderItem?.finishRename()
        else
            item.finishLabelRename()
    }

    function commitCardName(id, name) {
        if (renamingCardId === id)
            renamingCardId = ""
        const trimmed = (name || "").trim()
        if (!trimmed.length)
            return
        const result = file.renameCard(id, trimmed)
        if (!result)
            return
        if (result.error) {
            fileError(qsTr("Could not rename"), result.error)
            return
        }
        if (result.changed) {
            refreshCards()
            if (result.fileRenamed && result.oldUrl && result.newUrl)
                itemRenamed(result.oldUrl, result.newUrl, result.newName || "", false)
        }
    }

    // The front folder under a point in the viewport that can take the selected cards.
    function dropFolderAt(point) {
        if (cards.some(card => card.kind === "folder" && selectedIds.has(card.id)))
            return ""
        return folderAt(point)
    }

    function folderAt(point) {
        for (let i = cardItems.count - 1; i >= 0; --i) {
            const item = cardItems.itemAt(i)
            if (item?.folderCard && !item.departing && item.selectionArea.contains(item.selectionArea.mapFromItem(viewport, point)))
                return item.modelData.id
        }
        return ""
    }

    // Shows a card of a folder in the media viewer, with the rest of the folder to switch between.
    function showFolderMember(folder, index) {
        const items = folder.members.map(member => {
            const isMedia = (member.kind === "image" || member.kind === "video") && !!member.referenceUrl
            const name = member.reference ? member.referenceBaseName
                : member.kind === "text" ? (member.title || "")
                : ((member.title && member.title !== member.url) ? member.title : "")
                    || (member.kind === "link" && member.webUrl ? linkThumbnailStore.thumbnail(member.webUrl)?.title : "")
                    || member.url || ""
            return {
                card: member,
                isCard: !isMedia,
                isVideo: isMedia && member.kind === "video",
                fileUrl: isMedia ? member.referenceUrl : "",
                fileName: member.reference?.split("/").pop() || name,
                baseName: name,
                visibleExtension: member.reference ? member.referenceExtension : ""
            }
        })
        viewer.ensureLoaded()?.openMediaSequence(items, index, card => {
            const item = folderItem(folder.id)
            const position = item ? item.members.findIndex(member => member.id === card.id) : -1
            if (position < 0)
                return null
            const geometry = item.memberGeometry(position)
            const center = item.mapToItem(viewer, geometry.x, geometry.y)
            return Object.assign(geometry, { x: center.x, y: center.y })
        })
    }

    function openFolderMember(folder, member) {
        if ((member.kind === "image" || member.kind === "video") && member.referenceUrl)
            showFolderMember(folder, folder.members.findIndex(card => card.id === member.id))
        else if (member.reference)
            openReference(member)
        else if (member.webUrl)
            Qt.openUrlExternally(member.webUrl)
    }

    function insertCard(kind, value, loadThumbnail = false) {
        const point = canvasMenu.insertionPoint
        const result = file.insert(kind, value, point.x, point.y, insertionScale)
        if (result.error) {
            fileError(qsTr("Could not add card"), result.error)
            return
        }
        if (kind === "web" && result.id)
            loadWebCard(result.id)
        refreshCards()
        selectedIds = new Set([result.id])
        if (kind === "text") {
            activateCard(selectedCard)
            textEditor?.selectAllCanvasText()
        } else if (kind === "folder") {
            renameFolder(result.id)
        } else {
            if (loadThumbnail && selectedCard?.webUrl)
                linkThumbnails.requestThumbnail(selectedCard.webUrl)
            focusEditor()
        }
    }

    function findCardById(cardId) {
        if (!cardId)
            return null
        for (const card of cards) {
            if (card.id === cardId)
                return card
            if (card.members) {
                const member = card.members.find(item => item.id === cardId)
                if (member)
                    return member
            }
        }
        return null
    }

    function promptRelinkCard(cardId) {
        const card = findCardById(cardId)
        if (!card)
            return
        let title = ""
        let filter = ""
        if (card.kind === "image") {
            title = qsTr("Locate Image")
            filter = qsTr("Images (*.png *.jpg *.jpeg *.gif *.webp *.svg *.bmp *.ico *.tif *.tiff *.avif *.heic *.heif)")
        } else if (card.kind === "video") {
            title = qsTr("Locate Video")
            filter = qsTr("Videos (*.mp4 *.mov *.avi *.mkv *.m4v *.webm)")
        } else if (card.kind === "markdown") {
            title = qsTr("Locate Markdown File")
            filter = qsTr("Markdown files (*.md *.markdown)")
        } else {
            return
        }
        relinkCardId = card.id
        relinkDialog.title = title
        relinkDialog.nameFilters = [filter]
        relinkDialog.currentFolder = file.referenceFolder()
        relinkDialog.open()
    }

    function commitRelinkCard(selectedUrl) {
        const cardId = relinkCardId
        relinkCardId = ""
        if (!cardId || !selectedUrl || !selectedUrl.toString().length) {
            focusEditor()
            return
        }
        const result = file.relinkCard(cardId, selectedUrl,
            GeneralSettings.mediaFolderMode, GeneralSettings.mediaFolderPath)
        if (result.error) {
            fileError(qsTr("Could not locate file"), result.error)
            focusEditor()
            return
        }
        if (result.copied)
            workspaceRefreshRequested()
        if (result.changed) {
            refreshCards()
            refreshAttachments()
            if (fileUrl && !file.isModified())
                snapshotRequested(fileUrl)
        }
        focusEditor()
    }

    function chooseReference(title, nameFilter, referenceKind = "media") {
        referenceDialog.title = title
        referenceDialog.nameFilters = [nameFilter]
        referenceDialog.currentFolder = file.referenceFolder()
        referenceDialog.referenceKind = referenceKind
        referenceDialog.open()
    }

    function insertPickedReference(selectedUrl) {
        const urlString = selectedUrl.toString()
        if (!urlString)
            return
        if (referenceDialog.referenceKind === "media" && !file.isInReferenceRoot(selectedUrl)) {
            const targetRoot = file.referenceFolder()
            if (!targetRoot) {
                fileError(qsTr("Could not import media"),
                    qsTr("Open or save this canvas before importing media."))
                return
            }
            const imported = webMediaStore.importLocalFile(
                urlString, targetRoot, "", file.fileDirectory(), root.workspaceDirectory)
            if (!imported || !imported.ok || !imported.fileUrl) {
                fileError(qsTr("Could not import media"),
                    (imported && imported.error) || qsTr("The selected media file could not be imported."))
                return
            }
            if (imported.copied)
                workspaceRefreshRequested()
            insertCard("file", imported.fileUrl)
            return
        }
        insertCard("file", urlString)
    }

    function dropSidebarFiles(urls, point) {
        const dropPoint = viewport.mapFromItem(root, point.x, point.y)
        const inserted = new Set()
        let error = ""
        for (const url of urls) {
            const offset = inserted.size * 20
            const x = (dropPoint.x + offset - offsetX) / zoom
            const y = (dropPoint.y + offset - offsetY) / zoom
            const result = file.insert("file", url, x, y, insertionScale)
            if (result.id)
                inserted.add(result.id)
            else if (!error)
                error = result.error
        }
        if (inserted.size) {
            refreshCards()
            const folderId = folderAt(dropPoint)
            if (folderId)
                addToFolder(folderId, Array.from(inserted))
            else
                selectedIds = inserted
            focusEditor()
        }
        if (error)
            fileError(qsTr("Could not add card"), error)
    }

    function findCanvasWebMediaJob(jobId) {
        for (let i = 0; i < pendingWebMediaJobs.length; ++i) {
            if (pendingWebMediaJobs[i].id === jobId)
                return pendingWebMediaJobs[i]
        }
        return null
    }

    function removeCanvasWebMediaJob(jobId, releasePayload = true) {
        const next = []
        let removed = null
        for (let i = 0; i < pendingWebMediaJobs.length; ++i) {
            if (pendingWebMediaJobs[i].id === jobId)
                removed = pendingWebMediaJobs[i]
            else
                next.push(pendingWebMediaJobs[i])
        }
        if (removed && releasePayload && removed.directPayloadId)
            canvasWebMediaDropArea.releaseDirectPayload(removed.directPayloadId)
        pendingWebMediaJobs = next
        return removed
    }

    function updateCanvasWebMediaProgress(jobId, received, total) {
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

    function commitCanvasWebMediaCard(job, fileUrl) {
        const insertResult = file.insert("file", fileUrl, job.canvasX, job.canvasY, job.canvasScale)
        if (insertResult && insertResult.id) {
            refreshCards()
            selectedIds = new Set([insertResult.id])
            focusEditor()
            return true
        }
        toastRequested(
            qsTr("Could not add media card"),
            (insertResult && insertResult.error) || qsTr("The downloaded media could not be added to the canvas."),
            true)
        return false
    }

    function tryCanvasDirectFallback(job) {
        if (!job || !job.directPayloadId || job.isVideo)
            return false
        const tempPath = canvasWebMediaDropArea.writeDirectPayloadToTempFile(job.directPayloadId)
        canvasWebMediaDropArea.releaseDirectPayload(job.directPayloadId)
        if (!tempPath || !tempPath.length)
            return false
        const result = webMediaStore.finalizeDownloadedFile(
            tempPath, job.targetRoot, "", "", job.directMimeType || "image/png",
            job.alt || "", file.fileDirectory(), root.workspaceDirectory)
        if (result && result.ok) {
            if (result.copied !== false)
                workspaceRefreshRequested()
            return commitCanvasWebMediaCard(job, result.fileUrl)
        }
        return false
    }

    function finishCanvasWebMediaResult(jobId, result, allowDirectFallback = false) {
        const job = removeCanvasWebMediaJob(jobId, !allowDirectFallback)
        if (!job)
            return
        if (result && result.ok) {
            if (allowDirectFallback && job.directPayloadId)
                canvasWebMediaDropArea.releaseDirectPayload(job.directPayloadId)
            if (result.copied !== false)
                workspaceRefreshRequested()
            commitCanvasWebMediaCard(job, result.fileUrl)
            return
        }
        if (allowDirectFallback && tryCanvasDirectFallback(job))
            return
        if (allowDirectFallback && job.directPayloadId)
            canvasWebMediaDropArea.releaseDirectPayload(job.directPayloadId)
        toastRequested(
            qsTr("Could not import media"),
            (result && result.error) || qsTr("The dropped media could not be saved."),
            true)
    }

    function finishCanvasDirectJob(jobId) {
        const job = findCanvasWebMediaJob(jobId)
        if (!job)
            return
        const tempPath = canvasWebMediaDropArea.writeDirectPayloadToTempFile(job.directPayloadId)
        if (!tempPath || !tempPath.length) {
            finishCanvasWebMediaResult(jobId, { ok: false, error: qsTr("Could not read dropped image data.") }, false)
            return
        }
        const result = webMediaStore.finalizeDownloadedFile(
            tempPath, job.targetRoot, "", "", job.directMimeType || "image/png",
            job.alt || "", file.fileDirectory(), root.workspaceDirectory)
        finishCanvasWebMediaResult(jobId, result, false)
    }

    function handleCanvasWebMediaDropped(x, y, html, urls, text, directPayloadId, directMimeType) {
        let candidates = []
        try {
            candidates = JSON.parse(webMediaStore.extractCandidates(
                html, urls, text, directPayloadId.length > 0, directMimeType) || "[]")
        } catch (e) {
            candidates = []
        }
        if (!candidates.length) {
            if (directPayloadId)
                canvasWebMediaDropArea.releaseDirectPayload(directPayloadId)
            return
        }
        startCanvasWebMediaCandidates(x, y, candidates, directPayloadId, directMimeType)
    }

    function startCanvasWebMediaCandidates(x, y, candidates, directPayloadId, directMimeType) {
        const targetRoot = file.referenceFolder()
        if (!targetRoot || !targetRoot.length) {
            if (directPayloadId)
                canvasWebMediaDropArea.releaseDirectPayload(directPayloadId)
            toastRequested(
                qsTr("Cannot save web media"),
                qsTr("Open or save this canvas before dropping web media."),
                true)
            return
        }

        const assignDirectToFirst = directPayloadId.length > 0 && candidates.length === 1
        if (directPayloadId.length > 0 && !assignDirectToFirst)
            canvasWebMediaDropArea.releaseDirectPayload(directPayloadId)

        const added = []
        for (let i = 0; i < candidates.length; ++i) {
            const cand = candidates[i]
            const offset = i * 20
            const canvasX = (x + offset - offsetX) / zoom
            const canvasY = (y + offset - offsetY) / zoom
            const jobId = "canvas-media-" + (nextWebMediaJobSeq++)
            added.push({
                id: jobId,
                canvasX: canvasX,
                canvasY: canvasY,
                canvasScale: insertionScale,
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
                canvasWebMediaDropArea.startDownload(job.id, cand.url, cand.referer || "", !!cand.isVideo)
            } else if (cand.kind === "data_uri") {
                Qt.callLater(() => {
                    const res = webMediaStore.saveDataUri(
                        cand.url, job.targetRoot, cand.alt || "", file.fileDirectory(), root.workspaceDirectory)
                    root.finishCanvasWebMediaResult(job.id, res, false)
                })
            } else if (cand.kind === "local_file") {
                Qt.callLater(() => {
                    const res = webMediaStore.importLocalFile(
                        cand.url, job.targetRoot, cand.alt || "", file.fileDirectory(), root.workspaceDirectory)
                    root.finishCanvasWebMediaResult(job.id, res, false)
                })
            } else if (cand.kind === "direct") {
                Qt.callLater(() => root.finishCanvasDirectJob(job.id))
            }
        }
    }

    function copySelected() {
        return file.copyCards(Array.from(selectedIds))
    }

    function cutSelected() {
        if (copySelected())
            deleteSelected()
    }

    function pasteAtPointer() {
        paste(viewportPointerHover.hovered
            ? viewportPointerHover.point.position
            : Qt.point(Math.max(24, (viewport.width - 280 * insertionScale * zoom) / 2),
                Math.max(24, (viewport.height - 170 * insertionScale * zoom) / 2)))
    }

    // Pastes with the top-left corner at a point in the viewport.
    function paste(point) {
        const x = (point.x - offsetX) / zoom
        const y = (point.y - offsetY) / zoom
        const response = file.pasteCards(x, y, GeneralSettings.mediaFolderMode, GeneralSettings.mediaFolderPath)
        if (!response) {
            pasteExternal(point)
            return
        }
        const result = JSON.parse(response)
        if (result.importedFiles > 0)
            workspaceRefreshRequested()
        if (result.ids.length) {
            refreshCards()
            const pasted = new Set(result.ids)
            selectedIds = new Set(cards.map(card => card.id).filter(id => pasted.has(id)))
            focusEditor()
        } else if (promptPasteWebMedia(point, canvasWebMediaDropArea.readClipboard())) {
            // Media from another workspace can still be imported as files.
            return
        }
        if (result.skipped)
            fileError(qsTr("Could not paste every card"),
                qsTr("Some cards use files that are missing or cannot be imported into this workspace."))
    }

    function pasteExternal(point) {
        const clip = canvasWebMediaDropArea.readClipboard()
        if (promptPasteWebMedia(point, clip))
            return
        const localFiles = (clip.urls || []).filter(url => url.startsWith("file:"))
        if (localFiles.length) {
            dropSidebarFiles(localFiles, viewport.mapToItem(root, point.x, point.y))
            return
        }
        const text = (clip.text || "").trim()
        if (!text)
            return
        const x = (point.x - offsetX) / zoom
        const y = (point.y - offsetY) / zoom
        let result = /^https?:\/\/\S+$/i.test(text) ? file.insert("link", text, x, y, insertionScale) : null
        if (!result?.id)
            result = file.insert("text", text, x, y, insertionScale)
        if (result.error) {
            fileError(qsTr("Could not add card"), result.error)
            return
        }
        refreshCards()
        selectedIds = new Set([result.id])
        focusEditor()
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

    // Returns whether the clipboard had media to offer.
    function promptPasteWebMedia(point, clip) {
        const html = clip.html || ""
        const urls = clip.urls || []
        const text = clip.text || ""
        const directPayloadId = clip.directPayloadId || ""
        const directMimeType = clip.directMimeType || ""

        let candidates = []
        try {
            candidates = JSON.parse(webMediaStore.extractCandidates(
                html, urls, text, directPayloadId.length > 0, directMimeType) || "[]")
        } catch (e) {
            candidates = []
        }
        if (!candidates.length) {
            if (directPayloadId)
                canvasWebMediaDropArea.releaseDirectPayload(directPayloadId)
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

        const insertX = point.x
        const insertY = point.y
        actionToastRequested(
            heading,
            message,
            actionLabel,
            () => root.startCanvasWebMediaCandidates(insertX, insertY, candidates, directPayloadId, directMimeType),
            () => {
                if (directPayloadId)
                    canvasWebMediaDropArea.releaseDirectPayload(directPayloadId)
            },
            iconName)
        return true
    }

    function activateCard(card, point, doubleClicked = false) {
        if (card.kind === "folder") {
            toggleFolder(card.id)
        } else if (card.kind === "markdown" || card.kind === "text" || (card.kind === "web" && doubleClicked)) {
            for (let i = 0; i < cardItems.count; i++) {
                const item = cardItems.itemAt(i)
                if (item?.modelData.id === card.id) {
                    if (card.kind === "text")
                        item.editText(point)
                    else if (card.kind === "markdown")
                        item.editMarkdown(point)
                    else
                        item.interactWeb()
                    break
                }
            }
        } else if (card.kind === "web") {
            return
        } else if (card.webUrl) {
            Qt.openUrlExternally(card.webUrl)
        } else if (card.reference) {
            if (card.kind === "image" || card.kind === "video")
                openMediaViewer(card)
            else
                openReference(card)
        }
    }

    function openMediaViewer(card) {
        // The viewer plays the video itself.
        stopInlineVideo()
        const url = file.referenceUrl(card.reference)
        if (!url) {
            reportMissingFile(qsTr("Could not open card"), card)
        } else if (!openCanvasMedia(item => item.occurrences.some(occurrence => occurrence.cardId === card.id), card.id)) {
            const viewerCard = mediaViewerCard(card.id)
            viewer.ensureLoaded()?.openMediaSequence([{ fileUrl: url, alt: "", fileName: card.reference.split("/").pop(),
                isVideo: card.kind === "video", card: viewerCard }], 0, viewerCard ? mediaCardHome : null)
        }
    }

    // Opens the matching attachment with the rest of the canvas media to switch between.
    // With `homeCardId`, media zooms out of its card on the canvas and back into it on close.
    function openCanvasMedia(matches, homeCardId = "") {
        stopInlineVideo()
        refreshAttachments()
        let items = documentAttachments.filter(item => item.canPreview)
        if (homeCardId) {
            items = items.map(item => {
                const occurrences = item.occurrences ?? []
                // The opened card, or else the first card of the same file that is on screen.
                const occurrence = occurrences.find(entry => entry.cardId === homeCardId)
                    ?? occurrences.find(entry => cardItemById(entry.cardId)?.inViewport)
                const card = occurrence ? mediaViewerCard(occurrence.cardId) : null
                return card ? Object.assign({}, item, { card }) : item
            })
        }
        const index = items.findIndex(matches)
        if (index >= 0)
            viewer.ensureLoaded()?.openMediaSequence(items, index, homeCardId ? mediaCardHome : null)
        return index >= 0
    }

    // What the media viewer needs to draw a media card while it flies between the canvas and the viewer.
    function mediaViewerCard(id) {
        const item = cardItemById(id)
        if (!item?.mediaCard || !item.referenceUrl)
            return null
        return Object.assign({}, item.modelData, {
            referenceUrl: item.referenceUrl,
            previewCacheKey: item.mediaPreview?.cacheKey || "",
            previewAspect: item.mediaAspect
        })
    }

    // Where a media card shows its media, in the viewer. Null when it is not on screen.
    function mediaCardHome(card) {
        const item = cardItemById(card.id)
        if (!item || item.departing || !item.inViewport)
            return null
        const area = item.selectionArea
        const center = area.mapToItem(viewer, area.width / 2, area.height / 2)
        return {
            x: center.x,
            y: center.y,
            width: area.width * item.presentationScale,
            height: area.height * item.presentationScale,
            rotation: item.rotation,
            lift: 0,
            shadow: 0
        }
    }

    function openReference(card) {
        const url = file.referenceUrl(card.reference)
        if (url)
            fileRequested(url)
        else
            reportMissingFile(qsTr("Could not open card"), card)
    }

    readonly property string revealMenuLabel: Qt.platform.os === "osx"
        ? qsTr("Reveal in Finder")
        : (Qt.platform.os === "windows" ? qsTr("Show in File Explorer") : qsTr("Show in File Manager"))

    function revealReference(card) {
        const url = card?.reference ? file.referenceUrl(card.reference) : ""
        if (url)
            revealRequested(url)
        else
            reportMissingFile(qsTr("Could not reveal item"), card)
    }

    function setGeometry(id, x, y, width, height) {
        if (file.setGeometry(id, x, y, width, height))
            refreshCards()
    }

    function moveSelected(x, y) {
        if (file.moveCards(Array.from(selectedIds), x, y))
            refreshCards()
    }

    function cardVisibleWorldRect(cardItem, geomOverride) {
        if (!cardItem)
            return null
        const geom = geomOverride ?? cardItem.selectionArea.geometryPreview
        const w = geom.width
        const h = geom.height
        const aspect = cardItem.mediaAspect
        const visW = aspect > 0 ? Math.min(w, h * aspect) : w
        const visH = aspect > 0 ? Math.min(h, w / aspect) : h
        const cx = geom.x + w / 2
        const cy = geom.y + h / 2
        const rot = cardItem.rotation
        if (!rot)
            return { x: cx - visW / 2, y: cy - visH / 2, width: visW, height: visH }
        const rad = rot * Math.PI / 180
        const c = Math.abs(Math.cos(rad))
        const s = Math.abs(Math.sin(rad))
        const aabbW = visW * c + visH * s
        const aabbH = visW * s + visH * c
        return { x: cx - aabbW / 2, y: cy - aabbH / 2, width: aabbW, height: aabbH }
    }

    function cardBodyWorldObb(cardItem) {
        if (!cardItem || cardItem.departing || cardItem.mediaFlight)
            return null
        const geom = cardItem.selectionArea.geometryPreview
        const dragWorldX = cardItem.selected && cardMoveActive && zoom > 0 ? cardDragDelta.x / zoom : 0
        const dragWorldY = cardItem.selected && cardMoveActive && zoom > 0 ? cardDragDelta.y / zoom : 0
        const gx = geom.x + dragWorldX
        const gy = geom.y + dragWorldY
        const rot = cardItem.rotation
        const rad = rot * Math.PI / 180
        const cosA = Math.cos(rad)
        const sinA = Math.sin(rad)

        let cx
        let cy
        let halfW
        let halfH
        if (cardItem.folderCard) {
            const unit = geom.width / 196
            // The folder icon body excludes the name label below `154 * unit`.
            const localCx = (3.25 + 189.5 / 2) * unit - geom.width / 2
            const localCy = (4 + 141.5 / 2) * unit - geom.height / 2
            cx = gx + geom.width / 2 + localCx * cosA - localCy * sinA
            cy = gy + geom.height / 2 + localCx * sinA + localCy * cosA
            halfW = 189.5 * unit / 2
            halfH = 141.5 * unit / 2
        } else {
            const aspect = cardItem.mediaAspect
            const visW = aspect > 0 ? Math.min(geom.width, geom.height * aspect) : geom.width
            const visH = aspect > 0 ? Math.min(geom.height, geom.width / aspect) : geom.height
            cx = gx + geom.width / 2
            cy = gy + geom.height / 2
            halfW = visW / 2
            halfH = visH / 2
        }

        const absCos = Math.abs(cosA)
        const absSin = Math.abs(sinA)
        const aabbHalfW = halfW * absCos + halfH * absSin
        const aabbHalfH = halfW * absSin + halfH * absCos
        return {
            cx: cx,
            cy: cy,
            halfW: halfW,
            halfH: halfH,
            rot: rot,
            cosA: cosA,
            sinA: sinA,
            absCos: absCos,
            absSin: absSin,
            left: cx - aabbHalfW,
            top: cy - aabbHalfH,
            right: cx + aabbHalfW,
            bottom: cy + aabbHalfH
        }
    }

    // A newly inserted object of each kind, so name labels start at the same size for all of them.
    function defaultObjectSize(kind) {
        return kind === "markdown" ? Qt.size(280, 280 * 297 / 210)
            : kind === "web" ? Qt.size(800, 600)
            : Qt.size(280, 170)
    }

    // The host of a link, without "www.", or the link itself when it has none.
    function urlHost(url) {
        const match = /^[a-z][a-z0-9+.-]*:\/\/(?:[^@\/?#]*@)?([^\/:?#]+)/i.exec(url || "")
        return match ? match[1].replace(/^www\./i, "") : (url || "")
    }

    function cardLabelWorldRect(cardItem) {
        if (!cardItem || cardItem.departing || cardItem.mediaFlight)
            return null
        const hasNameLabel = cardItem.showsNameLabel
        const hasFolderLabel = cardItem.folderCard
        if (!hasNameLabel && !hasFolderLabel)
            return null

        const geom = cardItem.selectionArea.geometryPreview
        const dragWorldX = cardItem.selected && cardMoveActive && zoom > 0 ? cardDragDelta.x / zoom : 0
        const dragWorldY = cardItem.selected && cardMoveActive && zoom > 0 ? cardDragDelta.y / zoom : 0
        const gx = geom.x + dragWorldX
        const gy = geom.y + dragWorldY
        const pad = 2

        if (hasFolderLabel) {
            const unit = geom.width / 196
            const folder = cardItem.folderItem
            const contentW = folder ? folder.labelVisualWidth : 196
            const contentTop = folder ? folder.labelVisualTop : 4
            const contentBottom = folder ? folder.labelVisualBottom : 40
            const centerX = gx + geom.width / 2
            const originY = gy + 154 * unit
            return {
                left: centerX - (contentW / 2 + pad) * unit,
                right: centerX + (contentW / 2 + pad) * unit,
                top: originY + (contentTop - pad) * unit,
                bottom: originY + (contentBottom + pad) * unit
            }
        }

        const aspect = cardItem.mediaAspect
        const visW = aspect > 0 ? Math.min(geom.width, geom.height * aspect) : geom.width
        const visH = aspect > 0 ? Math.min(geom.height, geom.width / aspect) : geom.height
        const baseSize = cardItem.nameLabelBaseSize
        const worldLabelScale = Math.max(visW / baseSize.width, visH / baseSize.height)
        if (worldLabelScale <= 0)
            return null
        const labelBoxW = Math.max(160, visW / worldLabelScale)
        const label = cardItem.nameLabelItem
        const contentW = label ? label.visualWidth : labelBoxW
        const contentTop = label ? label.visualTop : 4
        const contentBottom = label ? label.visualBottom : (cardItem.nameLabelDetails ? 40 : 24)
        const rad = cardItem.rotation * Math.PI / 180
        const centerX = gx + geom.width / 2
        const centerY = gy + geom.height / 2
        const originY = centerY + (Math.abs(Math.sin(rad)) * visW + Math.abs(Math.cos(rad)) * visH) / 2
            + 8 * worldLabelScale
        return {
            left: centerX - (contentW / 2 + pad) * worldLabelScale,
            right: centerX + (contentW / 2 + pad) * worldLabelScale,
            top: originY + (contentTop - pad) * worldLabelScale,
            bottom: originY + (contentBottom + pad) * worldLabelScale
        }
    }

    function obbOverlapsRect(obb, rect) {
        if (rect.right <= obb.left || rect.left >= obb.right
                || rect.bottom <= obb.top || rect.top >= obb.bottom)
            return false
        if (obb.rot === 0)
            return true
        const rx = (rect.left + rect.right) / 2 - obb.cx
        const ry = (rect.top + rect.bottom) / 2 - obb.cy
        const lhw = (rect.right - rect.left) / 2
        const lhh = (rect.bottom - rect.top) / 2
        if (Math.abs(rx * obb.cosA + ry * obb.sinA) >= obb.halfW + lhw * obb.absCos + lhh * obb.absSin)
            return false
        if (Math.abs(-rx * obb.sinA + ry * obb.cosA) >= obb.halfH + lhw * obb.absSin + lhh * obb.absCos)
            return false
        return true
    }

    function updateCoveredLabels() {
        coveredLabelsDirty = false
        const count = cardItems.count
        if (count < 2) {
            if (Object.keys(coveredLabelIds).length > 0)
                coveredLabelIds = ({})
            return
        }
        const entries = []
        for (let i = 0; i < count; ++i) {
            const item = cardItems.itemAt(i)
            if (!item)
                continue
            const body = cardBodyWorldObb(item)
            if (!body)
                continue
            entries.push({
                id: item.modelData.id,
                body: body,
                label: cardLabelWorldRect(item)
            })
        }
        const nextCovered = {}
        let nextCount = 0
        for (let i = 0; i < entries.length; ++i) {
            const label = entries[i].label
            if (!label)
                continue
            for (let j = 0; j < entries.length; ++j) {
                if (i === j)
                    continue
                if (obbOverlapsRect(entries[j].body, label)) {
                    nextCovered[entries[i].id] = true
                    nextCount += 1
                    break
                }
            }
        }
        const prevKeys = Object.keys(coveredLabelIds)
        if (prevKeys.length !== nextCount) {
            coveredLabelIds = nextCovered
            return
        }
        for (let i = 0; i < prevKeys.length; ++i) {
            if (!nextCovered[prevKeys[i]]) {
                coveredLabelIds = nextCovered
                return
            }
        }
    }

    function scheduleCoveredLabelsUpdate() {
        if (coveredLabelsDirty)
            return
        coveredLabelsDirty = true
        Qt.callLater(updateCoveredLabels)
    }

    function selectionVisibleBounds() {
        let left = Infinity
        let top = Infinity
        let right = -Infinity
        let bottom = -Infinity
        for (let i = 0; i < cardItems.count; ++i) {
            const item = cardItems.itemAt(i)
            if (!item || item.departing || !selectedIds.has(item.modelData.id))
                continue
            const rect = cardVisibleWorldRect(item)
            if (!rect)
                continue
            left = Math.min(left, rect.x)
            top = Math.min(top, rect.y)
            right = Math.max(right, rect.x + rect.width)
            bottom = Math.max(bottom, rect.y + rect.height)
        }
        if (!isFinite(left) || right <= left || bottom <= top)
            return null
        return { x: left, y: top, width: right - left, height: bottom - top }
    }

    function syncGuideViewport() {
        if (viewport.width < 1 || viewport.height < 1 || zoom <= 0)
            return
        file.setGuideViewport(
            -offsetX / zoom,
            -offsetY / zoom,
            viewport.width / zoom,
            viewport.height / zoom)
    }

    function clearGuidelines() {
        if (activeAlignmentGuides.length)
            activeAlignmentGuides = []
        if (activeSpacingGuides.length)
            activeSpacingGuides = []
        if (activeGuideTargetRect !== null)
            activeGuideTargetRect = null
    }

    function beginGuideSession(excludedIds) {
        if (!guidelinesEnabled) {
            endGuideSession()
            return
        }
        const refs = []
        for (let i = 0; i < cardItems.count; ++i) {
            const item = cardItems.itemAt(i)
            if (!item || item.departing || excludedIds.has(item.modelData.id))
                continue
            const rect = cardVisibleWorldRect(item)
            if (rect)
                refs.push(rect)
        }
        file.beginGuideSession(JSON.stringify(refs))
        syncGuideViewport()
        guideSessionActive = true
        activeGuideTargetRect = null
    }

    function endGuideSession() {
        if (guideSessionActive) {
            file.endGuideSession()
            guideSessionActive = false
        }
        guideMoveStartBounds = null
        clearGuidelines()
    }

    function snapActiveMove(rawDx, rawDy) {
        if (!guidelinesEnabled || snapBypassHeld || dropFolderId.length > 0
                || !guideSessionActive || !guideMoveStartBounds) {
            clearGuidelines()
            return { dx: rawDx, dy: rawDy }
        }
        syncGuideViewport()
        const response = file.snapMove(
            guideMoveStartBounds.x + rawDx,
            guideMoveStartBounds.y + rawDy,
            guideMoveStartBounds.width,
            guideMoveStartBounds.height,
            guideSnapThresholdPx / zoom)
        if (!response) {
            clearGuidelines()
            return { dx: rawDx, dy: rawDy }
        }
        const result = JSON.parse(response)
        activeAlignmentGuides = result.alignmentGuides || []
        activeSpacingGuides = result.spacingGuides || []
        activeGuideTargetRect = null
        return {
            dx: result.x - guideMoveStartBounds.x,
            dy: result.y - guideMoveStartBounds.y
        }
    }

    function updateHoverMeasurements() {
        if (viewport.cardMoveArea || resizeTarget)
            return
        if (!guidelinesEnabled || !commandEnabled || editingPointer || !altHeld || selectedIds.size === 0) {
            clearGuidelines()
            return
        }
        const target = viewport.rawHoveredCard
        if (!target || target.departing || target.selected) {
            clearGuidelines()
            return
        }
        const sourceRect = selectionVisibleBounds()
        const targetRect = cardVisibleWorldRect(target)
        if (!sourceRect || !targetRect) {
            clearGuidelines()
            return
        }
        const response = file.measureDistances(
            sourceRect.x, sourceRect.y, sourceRect.width, sourceRect.height,
            targetRect.x, targetRect.y, targetRect.width, targetRect.height)
        if (!response) {
            clearGuidelines()
            return
        }
        const result = JSON.parse(response)
        activeAlignmentGuides = []
        activeSpacingGuides = result.spacingGuides || []
        activeGuideTargetRect = targetRect
    }

    // Keep the hover badge hidden until the new geometry is committed.
    function finishCardMove() {
        const x = cardDragDelta.x / zoom
        const y = cardDragDelta.y / zoom
        const folderId = dropFolderId
        cardDragDelta = Qt.point(0, 0)
        dropFolderId = ""
        endGuideSession()
        if (folderId)
            addToFolder(folderId, Array.from(selectedIds), x, y)
        else
            moveSelected(x, y)
        viewport.cardMoveArea = null
        editingPointer = false
    }

    function finishCardResize(card, geometry) {
        const { x, y, width, height } = geometry
        endGuideSession()
        if (width !== card.size.width || height !== card.size.height)
            setGeometry(card.id, x, y, width, height)
        resizeTarget = null
        editingPointer = false
    }

    function deleteSelected() {
        if (file.removeCards(Array.from(selectedIds)))
            refreshCards()
        focusEditor()
    }

    function duplicateSelected() {
        const id = file.duplicate(selectedCard.id)
        if (id) {
            refreshCards()
            selectedIds = new Set([id])
        }
        focusEditor()
    }

    function reorderSelected(forward, oneStep = false) {
        if (file.reorder(selectedCard.id, forward, oneStep))
            refreshCards()
        focusEditor()
    }

    function undo() {
        if (file.undo())
            refreshCards()
        focusEditor()
    }

    function redo() {
        if (file.redo())
            refreshCards()
        focusEditor()
    }

    onIsCurrentTabChanged: {
        if (isCurrentTab) {
            if (initialFitPending)
                Qt.callLater(fitContent)
            Qt.callLater(focusEditor)
            attachmentsRefreshTimer.restart()
        } else {
            inlineVideoPlayer.pause()
            finishCardRename()
            finishTextEditing()
            finishWebEditing()
            finishFlights()
            spaceHeld = false
            altHeld = false
            snapBypassHeld = false
            endGuideSession()
            if (snapshotDirty && fileUrl.length > 0 && !canvasModified) {
                snapshotDirty = false
                snapshotRequested(fileUrl)
            }
        }
    }
    onZoomEnabledChanged: if (!zoomEnabled) zoomAnimation.stop()
    onAnimatedZoomChanged: applyZoomAt(animatedZoom, viewport.width / 2, viewport.height / 2)

    NumberAnimation {
        id: zoomAnimation
        target: root
        property: "animatedZoom"
        duration: 180
        easing.type: Easing.OutCubic
    }

    NumberAnimation {
        id: folderReveal
        property real dx: 0
        property real dy: 0
        property real progress: 0
        property real applied: 0
        target: folderReveal
        property: "progress"
        from: 0
        to: 1
        duration: 420
        easing.type: Easing.OutCubic
        onStarted: applied = 0
        onProgressChanged: {
            if (!running)
                return
            root.panBy(dx * (progress - applied), dy * (progress - applied))
            applied = progress
        }
    }

    Shortcut {
        id: zoomInShortcut
        sequences: ["Ctrl++", "Ctrl+Shift++", "Ctrl+=", "Ctrl+Shift+="]
        enabled: root.zoomEnabled && !panArea.pressed
        onActivated: {
            if (root.webCardItem) {
                root.webCardItem.zoomIn()
            } else {
                zoomInButton.flashPress()
                root.animateCenterZoom(1.25)
            }
        }
    }

    Shortcut {
        id: zoomOutShortcut
        sequence: "Ctrl+-"
        enabled: root.zoomEnabled && !panArea.pressed
        onActivated: {
            if (root.webCardItem) {
                root.webCardItem.zoomOut()
            } else {
                zoomOutButton.flashPress()
                root.animateCenterZoom(1 / 1.25)
            }
        }
    }

    Shortcut {
        sequence: "Ctrl+0"
        enabled: root.inputEnabled && !!root.webCardItem && !panArea.pressed
        onActivated: root.webCardItem.resetZoom()
    }

    Shortcut {
        sequence: "Escape"
        enabled: root.inputEnabled && !!root.webInteractiveCard && !webToolbar.urlFieldFocused
        onActivated: {
            root.finishWebEditing()
            root.focusEditor()
        }
    }

    Shortcut {
        sequences: [StandardKey.Undo]
        enabled: root.commandEnabled && !panArea.selecting && root.activeFocus && root.canUndo
        onActivated: root.undo()
    }

    Shortcut {
        sequences: [StandardKey.Redo]
        enabled: root.commandEnabled && !panArea.selecting && root.activeFocus && root.canRedo
        onActivated: root.redo()
    }

    Shortcut {
        sequence: "Ctrl+G"
        enabled: root.commandEnabled && !panArea.selecting && root.activeFocus && root.selectedIds.size > 0
        onActivated: root.groupSelected()
    }

    Shortcut {
        sequence: "Ctrl+Shift+G"
        enabled: root.commandEnabled && !panArea.selecting && root.activeFocus && root.selectedIds.size > 0
        onActivated: root.ungroupSelected()
    }

    // Selects every object on the canvas. While text is being edited, the editor has focus and selects its text instead.
    Shortcut {
        sequences: [StandardKey.SelectAll]
        enabled: root.commandEnabled && !panArea.selecting && root.activeFocus && root.cards.length > 0
        onActivated: root.selectedIds = new Set(root.cards.map(card => card.id))
    }

    Shortcut {
        sequences: [StandardKey.Cut]
        enabled: root.commandEnabled && !panArea.selecting && root.activeFocus && root.selectedIds.size > 0
        onActivated: root.cutSelected()
    }

    Shortcut {
        sequences: [StandardKey.Copy]
        enabled: root.commandEnabled && !panArea.selecting && root.activeFocus && root.selectedIds.size > 0
        onActivated: root.copySelected()
    }

    Shortcut {
        sequences: [StandardKey.Paste]
        enabled: root.acceptsWebMediaDrop && !panArea.selecting && root.activeFocus
        onActivated: root.pasteAtPointer()
    }

    Item {
        id: viewport
        anchors.fill: parent
        // Keep the camera inset while allowing cards to extend under the tab bar.
        anchors.topMargin: root.topInset
        property MouseArea cardMoveArea: null
        property Item hoveredCard: null
        property Item rawHoveredCard: null
        onWidthChanged: {
            if (!root.isCurrentTab)
                return
            if (root.pendingFocusCardId.length > 0)
                Qt.callLater(() => root.focusCardById(root.pendingFocusCardId))
            else if (root.initialFitPending)
                Qt.callLater(root.fitContent)
        }
        onHeightChanged: {
            if (!root.isCurrentTab)
                return
            if (root.pendingFocusCardId.length > 0)
                Qt.callLater(() => root.focusCardById(root.pendingFocusCardId))
            else if (root.initialFitPending)
                Qt.callLater(root.fitContent)
        }
        onActiveFocusChanged: {
            if (!activeFocus) {
                root.spaceHeld = false
                root.altHeld = false
                root.snapBypassHeld = false
                if (!root.editingPointer)
                    root.clearGuidelines()
            }
        }

        Keys.onPressed: event => {
            if (event.key === Qt.Key_Control && !event.isAutoRepeat) {
                root.snapBypassHeld = true
                if (viewport.cardMoveArea)
                    viewport.cardMoveArea.updateDrag(viewport.cardMoveArea.dragPoint)
                else if (root.resizeTarget)
                    root.resizeTarget.updateResize()
            }
            if (event.key === Qt.Key_Alt) {
                root.altHeld = true
                if (root.resizeTarget) {
                    root.resizeTarget.resizeFromCenter = true
                    root.resizeTarget.updateResize()
                    event.accepted = true
                    return
                }
                if (root.commandEnabled && !panArea.selecting)
                    root.updateHoverMeasurements()
            }
            if (!root.commandEnabled || panArea.selecting)
                return
            if (root.bottomControlsSuppressed && (event.modifiers & ~Qt.KeypadModifier) === Qt.NoModifier) {
                if (event.key === Qt.Key_Escape) {
                    root.actionPromptDismissRequested()
                    event.accepted = true
                    return
                }
                if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                    root.actionPromptConfirmRequested()
                    event.accepted = true
                    return
                }
            }
            if (event.key === Qt.Key_Space) {
                root.spaceHeld = true
                event.accepted = true
            } else if (event.key === Qt.Key_Escape) {
                root.selectedIds = new Set()
                event.accepted = true
            } else if (root.selectedIds.size && (event.key === Qt.Key_Delete || event.key === Qt.Key_Backspace)) {
                root.deleteSelected()
                event.accepted = true
            } else if (root.openFolder?.members.length && (event.key === Qt.Key_Left || event.key === Qt.Key_Right)) {
                root.folderItem(root.openFolderId)?.moveKeyIndex(event.key === Qt.Key_Left ? -1 : 1)
                event.accepted = true
            } else if (root.openFolder && root.folderItem(root.openFolderId)?.keyIndex >= 0
                       && (event.key === Qt.Key_Return || event.key === Qt.Key_Enter)) {
                root.showFolderMember(root.openFolder, root.folderItem(root.openFolderId).keyIndex)
                event.accepted = true
            } else if (root.selectedCard && (event.key === Qt.Key_Return || event.key === Qt.Key_Enter)) {
                root.activateCard(root.selectedCard)
                event.accepted = true
            } else if (root.selectedIds.size && [Qt.Key_Left, Qt.Key_Right, Qt.Key_Up, Qt.Key_Down].includes(event.key)) {
                if (event.modifiers & Qt.AltModifier)
                    root.altHeld = true
                const step = event.modifiers & Qt.ShiftModifier ? 10 : 1
                const x = event.key === Qt.Key_Right ? step : event.key === Qt.Key_Left ? -step : 0
                const y = event.key === Qt.Key_Down ? step : event.key === Qt.Key_Up ? -step : 0
                root.moveSelected(x, y)
                event.accepted = true
            }
        }
        Keys.onReleased: event => {
            if (event.key === Qt.Key_Control && !event.isAutoRepeat) {
                root.snapBypassHeld = false
                if (viewport.cardMoveArea)
                    viewport.cardMoveArea.updateDrag(viewport.cardMoveArea.dragPoint)
                else if (root.resizeTarget)
                    root.resizeTarget.updateResize()
            }
            if (event.key === Qt.Key_Alt) {
                root.altHeld = false
                if (root.resizeTarget) {
                    root.resizeTarget.resizeFromCenter = false
                    root.resizeTarget.updateResize()
                    event.accepted = true
                } else {
                    root.updateHoverMeasurements()
                }
            }
            if (event.key === Qt.Key_Space && !event.isAutoRepeat) {
                root.spaceHeld = false
                event.accepted = true
            }
        }

        Rectangle {
            anchors.fill: parent
            anchors.topMargin: -root.topInset
            // Match the window background: the app shade when solid, and see-through in
            // translucent styles so the window's blurred backdrop shows behind the canvas.
            color: root.palette.active.window
            visible: !root.snapshotMode && !AppearanceSettings.translucent
        }

        ShaderEffect {
            id: gridDots
            anchors.fill: parent
            anchors.topMargin: -root.topInset
            visible: AppearanceSettings.canvasGridDots && !root.snapshotMode
            // Dots sit 28 canvas units apart, doubled or halved as needed to stay 20–40 px
            // apart on screen. Halving fades the in-between dots in, so zooming never pops.
            readonly property real fineSpacing: {
                let step = 28 * root.zoom
                while (step < 20)
                    step *= 2
                while (step >= 40)
                    step /= 2
                return step
            }
            readonly property real coarseSpacing: fineSpacing * 2
            function wrap(value) {
                return ((value % coarseSpacing) + coarseSpacing) % coarseSpacing
            }

            property size itemSize: Qt.size(width, height)
            // The canvas origin on screen, reduced to one coarse cell to keep the shader's
            // numbers small however far the canvas is panned.
            property point origin: Qt.point(wrap(root.offsetX), wrap(root.offsetY + root.topInset))
            property real spacing: fineSpacing
            property real fineOpacity: {
                const t = Math.max(0, Math.min(1, (fineSpacing - 20) / 8))
                return t * t * (3 - 2 * t)
            }
            property real dotRadius: Math.max(0.75, Math.min(1.5, 1.1 * Math.sqrt(root.zoom)))
            property real dotOpacity: AppearanceSettings.darkTheme ? 0.16 : 0.14
            property color dotColor: colors.windowText
            fragmentShader: "qrc:/qt/qml/Notes/Editor/shaders/canvas_grid_dots.frag.qsb"
        }

        WheelHandler {
            target: null
            orientation: Qt.Horizontal | Qt.Vertical
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
            enabled: root.zoomEnabled && !panArea.pressed
            onWheel: event => {
                if ((textToolbar.visible && textToolbar.contains(textToolbar.mapFromItem(viewport, point.position)))
                    || (webToolbar.visible && webToolbar.contains(webToolbar.mapFromItem(viewport, point.position)))) {
                    event.accepted = true
                    return
                }
                const zoomGesture = event.modifiers & (Qt.ControlModifier | Qt.MetaModifier)
                if (root.webInteractiveCard?.contains(root.webInteractiveCard.mapFromItem(viewport, point.position))) {
                    event.accepted = true
                    return
                }
                const editor = root.textEditor?.scrollViewport ?? root.markdownEditor
                if (!zoomGesture && editor?.contains(editor.mapFromItem(viewport, point.position))) {
                    event.accepted = false
                    return
                }
                const hasPixelDelta = event.pixelDelta.x !== 0 || event.pixelDelta.y !== 0
                const trackpadScroll = hasPixelDelta && (event.phase !== Qt.NoScrollPhase
                    || event.device.type === PointerDevice.TouchPad)
                if (trackpadScroll && !zoomGesture) {
                    zoomAnimation.stop()
                    root.panBy(event.pixelDelta.x, event.pixelDelta.y)
                } else {
                    root.zoomWithWheel(event, point.position)
                }
                event.accepted = true
            }
        }

        PinchHandler {
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
            target: null
            enabled: root.zoomEnabled && !panArea.selecting
            // Native zoom gestures report cursor movement as translation. Trackpad pan comes from wheel events.
            onScaleChanged: factor => {
                if (active && factor > 0) {
                    if (root.webInteractiveCard?.contains(root.webInteractiveCard.mapFromItem(viewport, centroid.position)))
                        return
                    root.zoomAt(factor, centroid.position.x, centroid.position.y)
                }
            }
        }

        PinchHandler {
            acceptedDevices: PointerDevice.TouchScreen
            target: null
            enabled: root.zoomEnabled
            property real previousScale: 1
            property point previousCenter

            onActiveChanged: {
                if (active) {
                    previousScale = 1
                    previousCenter = centroid.position
                }
            }
            onUpdated: {
                if (!active || activeScale <= 0)
                    return
                if (root.webInteractiveCard?.contains(root.webInteractiveCard.mapFromItem(viewport, centroid.position)))
                    return
                const center = centroid.position
                zoomAnimation.stop()
                root.applyZoomAt(root.boundedZoom(root.zoom * (activeScale / previousScale)),
                    previousCenter.x, previousCenter.y,
                    center.x - previousCenter.x, center.y - previousCenter.y)
                previousScale = activeScale
                previousCenter = center
            }
        }

        Timer {
            readonly property point pointerPosition: viewport.cardMoveArea?.dragPoint ?? panArea.previousPoint
            readonly property real stepX: edgePanStep(pointerPosition.x, viewport.width)
            readonly property real stepY: edgePanStep(pointerPosition.y, viewport.height)
            interval: 16
            repeat: true
            running: (viewport.cardMoveArea ? viewport.cardMoveArea.enabled : panArea.enabled && panArea.marqueeActive)
                && (stepX !== 0 || stepY !== 0)

            function edgePanStep(position, extent) {
                const margin = Math.min(32, extent / 2)
                if (margin <= 0)
                    return 0
                const distance = Math.max(0, margin - position)
                    - Math.max(0, position - (extent - margin))
                return 16 * Math.max(-1, Math.min(1, distance / margin))
            }

            onTriggered: {
                root.panBy(stepX, stepY)
                if (viewport.cardMoveArea)
                    viewport.cardMoveArea.updateDrag(pointerPosition)
                else
                    panArea.updateMarquee(pointerPosition.x, pointerPosition.y)
            }
        }

        MouseArea {
            id: panArea
            anchors.fill: parent
            enabled: root.inputEnabled
            acceptedButtons: Qt.LeftButton | Qt.MiddleButton | Qt.RightButton
            property int gestureButton: Qt.NoButton
            property bool panning: false
            readonly property bool selecting: gestureButton === Qt.LeftButton && !panning
            property bool marqueeActive: false
            property point pressPoint
            property point marqueeAnchor
            property point previousPoint
            property var selectionBeforeDrag: new Set()
            // Shift or Command held at the press: the marquee adds to the selection instead of replacing it.
            property bool additiveSelection: false
            cursorShape: panning ? Qt.ClosedHandCursor : Qt.ArrowCursor

            onMarqueeActiveChanged: {
                if (marqueeActive) {
                    marqueeFade.stop()
                    marquee.opacity = 1
                } else {
                    marqueeFade.start()
                }
            }

            function rectsOverlap(a, b) {
                return a.x < b.x + b.width && a.x + a.width > b.x
                    && a.y < b.y + b.height && a.y + a.height > b.y
            }

            function updateMarquee(x, y) {
                const startX = root.offsetX + marqueeAnchor.x * root.zoom
                const startY = root.offsetY + marqueeAnchor.y * root.zoom
                marquee.x = Math.min(startX, x)
                marquee.y = Math.min(startY, y)
                marquee.width = Math.abs(x - startX)
                marquee.height = Math.abs(y - startY)
                const selection = Qt.rect(marquee.x, marquee.y, marquee.width, marquee.height)
                const hits = new Set()
                for (let i = 0; i < cardItems.count; i++) {
                    const card = cardItems.itemAt(i)
                    if (!card || card.departing)
                        continue
                    const area = card.selectionArea
                    const bounds = Qt.rect(0, 0, area.width, area.height)
                    // Test both coordinate spaces to exclude the empty corners around rotated cards.
                    if (rectsOverlap(selection, area.mapToItem(viewport, bounds))
                            && rectsOverlap(bounds, area.mapFromItem(viewport, selection)))
                        hits.add(card.modelData.id)
                }
                if (additiveSelection)
                    selectionBeforeDrag.forEach(id => hits.add(id))
                root.selectedIds = hits
            }

            function endGesture() {
                gestureButton = Qt.NoButton
                panning = false
                marqueeActive = false
                additiveSelection = false
                selectionBeforeDrag = new Set()
            }

            onPressed: mouse => {
                root.finishTextEditing()
                root.finishWebEditing()
                if (!root.finishMarkdownEditing())
                    return
                zoomAnimation.stop()
                root.focusEditor()
                if (gestureButton !== Qt.NoButton || mouse.button === Qt.RightButton)
                    return
                panning = mouse.button === Qt.MiddleButton || root.spaceHeld
                gestureButton = mouse.button
                pressPoint = Qt.point(mouse.x, mouse.y)
                marqueeAnchor = Qt.point((mouse.x - root.offsetX) / root.zoom,
                    (mouse.y - root.offsetY) / root.zoom)
                previousPoint = pressPoint
                selectionBeforeDrag = root.selectedIds
                additiveSelection = mouse.button === Qt.LeftButton && root.isSelectionToggle(mouse.modifiers)
            }
            onPositionChanged: mouse => {
                if (panning) {
                    root.panBy(mouse.x - previousPoint.x, mouse.y - previousPoint.y)
                    previousPoint = Qt.point(mouse.x, mouse.y)
                } else if (selecting && (marqueeActive
                        || Math.hypot(mouse.x - pressPoint.x, mouse.y - pressPoint.y) >= Qt.styleHints.startDragDistance)) {
                    previousPoint = Qt.point(mouse.x, mouse.y)
                    updateMarquee(mouse.x, mouse.y)
                    marqueeActive = true
                }
            }
            onReleased: mouse => {
                if (mouse.button !== gestureButton)
                    return
                if (marqueeActive)
                    updateMarquee(mouse.x, mouse.y)
                else if (selecting && !additiveSelection)
                    root.selectedIds = new Set()
                endGesture()
            }
            onCanceled: {
                if (marqueeActive)
                    root.selectedIds = selectionBeforeDrag
                endGesture()
            }
            onClicked: mouse => {
                if (mouse.button === Qt.RightButton && !root.markdownEditor) {
                    canvasMenu.insertionPoint = Qt.point((mouse.x - root.offsetX) / root.zoom,
                        (mouse.y - root.offsetY) / root.zoom)
                    canvasMenu.pastePoint = Qt.point(mouse.x, mouse.y)
                    canvasMenu.canPaste = file.canPaste()
                    canvasMenu.popup(panArea, mouse.x, mouse.y)
                }
            }
        }

        Repeater {
            id: cardItems
            model: cardModel
            onCountChanged: root.scheduleCoveredLabelsUpdate()
            delegate: Item {
                id: cardItem
                required property var cardData
                // Removed from the canvas, but still part of a folder animation.
                required property bool departing
                onDepartingChanged: root.scheduleCoveredLabelsUpdate()
                // Media is drawn by its flight in the meantime.
                readonly property bool mediaFlight: mediaCard && !!root.cardFlights[modelData.id]
                // Shown in the media viewer, which draws it on its way there and back.
                readonly property bool inMediaViewer: mediaCard && viewer.homeCard?.id === modelData.id
                onMediaFlightChanged: root.scheduleCoveredLabelsUpdate()
                readonly property var modelData: cardData
                readonly property alias selectionArea: moveArea
                readonly property bool selected: root.selectedIds.has(modelData.id)
                readonly property bool textCard: modelData.kind === "text"
                readonly property bool editingText: root.textEditingCard === cardItem
                readonly property Item textEditor: textCard ? inlineMarkdown.item : null
                readonly property var storedAppearance: ({
                    alignment: modelData.alignment || "left",
                    fontSizePoints: modelData.fontSizePoints ?? null,
                    backgroundColor: modelData.backgroundColor ?? null,
                    borderColor: modelData.borderColor ?? null
                })
                readonly property var appearance: editingText
                    ? Object.assign({}, storedAppearance, root.textAppearanceDraft) : storedAppearance
                readonly property real defaultMarkdownFontSize: Math.max(1, 9.75 * MarkdownEditorSettings.textScale)
                readonly property real fontSizePoints: appearance.fontSizePoints
                    ?? (markdownCard ? defaultMarkdownFontSize : root.textBaseFontSize)
                readonly property real contentScale: modelData.contentScale
                readonly property real contentZoom: root.zoom * contentScale
                readonly property real textInset: Math.min(12, 8 * contentZoom)
                readonly property int textAlignment: appearance.alignment === "center" ? Text.AlignHCenter
                    : appearance.alignment === "right" ? Text.AlignRight : Text.AlignLeft
                readonly property color textBaseColor: Qt.tint(colors.window, cardBackground.fillColor)
                readonly property color textColor: {
                    if (appearance.backgroundColor === null)
                        return colors.text
                    const fill = textBaseColor
                    const linear = channel => channel <= 0.04045 ? channel / 12.92
                        : Math.pow((channel + 0.055) / 1.055, 2.4)
                    const luminance = 0.2126 * linear(fill.r) + 0.7152 * linear(fill.g) + 0.0722 * linear(fill.b)
                    return luminance > 0.179 ? "black" : "white"
                }
                readonly property bool markdownCard: modelData.kind === "markdown"
                readonly property bool editingMarkdown: root.markdownEditingId === modelData.id
                readonly property bool videoCard: modelData.kind === "video"
                readonly property bool inlineVideo: videoCard && root.inlineVideoId === modelData.id
                readonly property bool inlineVideoPlaying: inlineVideo
                    && inlineVideoPlayer.playbackState === MediaPlayer.PlayingState
                readonly property bool mediaCard: modelData.kind === "image" || videoCard
                // The card's file is downloading from the cloud before it can show.
                readonly property bool cloudDownloading: (mediaCard || markdownCard) && !!referenceUrl
                    && CloudFiles.pendingCount >= 0 && CloudFiles.isDownloading(referenceUrl)
                readonly property bool linkCard: modelData.kind === "link"
                readonly property bool folderCard: modelData.kind === "folder"
                readonly property bool folderOpen: folderCard && root.openFolderId === modelData.id
                readonly property Item folderItem: folder.item
                readonly property bool webCard: modelData.kind === "web"
                readonly property bool interactiveWeb: root.webInteractiveCard === cardItem
                readonly property Item webCardItem: webCard ? inlineWeb.item : null
                property bool pendingWebInteract: false
                property int linkThumbnailRevision: 0
                readonly property var linkThumbnail: {
                    if (!linkCard || !modelData.webUrl)
                        return null
                    linkThumbnailRevision
                    linkThumbnails.folder
                    return linkThumbnails.thumbnail(modelData.webUrl)
                }
                // The inline video controls take the hover from the move area while the pointer is over them.
                readonly property bool hovered: (moveArea.containsMouse || inlineVideoControls.item?.hovered === true)
                    && moveArea.enabled && !panArea.pressed && !editingMarkdown && !editingText && !interactiveWeb
                onHoveredChanged: {
                    if (hovered)
                        viewport.rawHoveredCard = cardItem
                    else if (viewport.rawHoveredCard === cardItem)
                        viewport.rawHoveredCard = null
                    root.updateHoverMeasurements()
                }
                readonly property bool renamingLabel: !folderCard && root.renamingCardId === modelData.id
                readonly property bool labelDragging: viewport.cardMoveArea !== null
                    && viewport.cardMoveArea === nameLabel.item?.labelMouseArea
                readonly property bool canRename: folderCard || textCard || linkCard || webCard
                    || (!!reference && !!referenceUrl)
                // What the label below the object shows. Files show their name and folder,
                // links and websites their title and host. Text already shows its words, so only a title it was given.
                readonly property string nameLabelName: {
                    if (reference)
                        return modelData.referenceBaseName || referenceName
                    if (textCard)
                        return modelData.title || ""
                    return heading
                }
                readonly property string nameLabelExtension: reference ? (modelData.referenceExtension || "") : ""
                readonly property string nameLabelDetails: {
                    if (reference)
                        return modelData.referenceFolder || ""
                    if (!linkCard && !webCard)
                        return ""
                    const host = root.urlHost(modelData.url)
                    return host !== nameLabelName && modelData.url !== nameLabelName ? host : ""
                }
                readonly property size nameLabelBaseSize: root.defaultObjectSize(modelData.kind)
                // Experimental: objects show their name below them instead of on hover. Folders draw their own.
                readonly property bool showsNameLabel: (GeneralSettings.canvasNameLabels || renamingLabel) && !folderCard
                    && (nameLabelName.length > 0 || renamingLabel) && !root.snapshotMode
                onShowsNameLabelChanged: root.scheduleCoveredLabelsUpdate()
                readonly property bool labelCovered: !!root.coveredLabelIds[modelData.id]
                readonly property Item nameLabelItem: nameLabel.item?.labelItem ?? null
                // Missing files show their name inside the card instead.
                readonly property bool hasRenderedNameLabel: showsNameLabel && !mediaFlight
                    && (renamingLabel || (!fileMissing && (!mediaCard || mediaImage.cacheKey.length > 0)))
                readonly property bool hasRenderedFolderLabel: folderCard && !folderOpen && !folder.item?.renaming
                readonly property bool inlineLabelHiddenByCover: labelCovered
                    && (hasRenderedNameLabel || hasRenderedFolderLabel)
                readonly property bool inlineLabelHiddenByZoom:
                    (hasRenderedNameLabel && nameLabel.labelOpacity < 0.5)
                    || (hasRenderedFolderLabel && (folder.item?.labelOpacity ?? 1) < 0.5)
                readonly property string hoverLabelBaseName: folderCard ? heading : nameLabelName
                readonly property string hoverLabelExtension: folderCard ? "" : nameLabelExtension
                readonly property string hoverLabelDetails: folderCard
                    ? (folder.item?.labelDetails ?? "")
                    : nameLabelDetails
                readonly property bool showsHoverLabel: hovered && !root.cardTransformActive
                    && !root.altHeld && !cardMenu.visible && !root.snapshotMode && !renamingLabel
                    && (inlineLabelHiddenByCover
                        || (AppearanceSettings.canvasHoverLabels
                            && (inlineLabelHiddenByZoom
                                || (!showsNameLabel && !folderCard && referenceName.length > 0))))
                // The floating label replaces the inline one while it shows, so the name never appears twice.
                readonly property bool fadesInlineLabel: labelCovered || showsHoverLabel
                onShowsHoverLabelChanged: {
                    if (showsHoverLabel)
                        viewport.hoveredCard = cardItem
                    else if (viewport.hoveredCard === cardItem)
                        viewport.hoveredCard = null
                }
                readonly property real hoverRotationAngle: moveArea.rotationAngle
                readonly property size hoverAreaSize: Qt.size(moveArea.width, moveArea.height)
                property bool forceLoadEditor: false
                onEditingTextChanged: if (!editingText) forceLoadEditor = false
                onEditingMarkdownChanged: if (!editingMarkdown) forceLoadEditor = false
                readonly property bool inViewport: {
                    if (root.snapshotMode)
                        return true
                    if (!root.visible || root.initialFitPending || viewport.width < 1 || viewport.height < 1)
                        return false
                    const cam = root.camera
                    const geom = moveArea.geometryPreview
                    const dragX = selected ? root.cardDragDelta.x : 0
                    const dragY = selected ? root.cardDragDelta.y : 0
                    const cardX = cam.offsetX + geom.x * cam.zoom + dragX
                    const cardY = cam.offsetY + geom.y * cam.zoom + dragY
                    const cardW = Math.max(1, geom.width * cam.zoom)
                    const cardH = Math.max(1, geom.height * cam.zoom)
                    const margin = 200
                    if (rotation === 0) {
                        return cardX + cardW >= -margin && cardX <= viewport.width + margin
                            && cardY + cardH >= -margin && cardY <= viewport.height + margin
                    }
                    const cx = cardX + cardW / 2
                    const cy = cardY + cardH / 2
                    const rad = rotation * Math.PI / 180
                    const c = Math.abs(Math.cos(rad))
                    const s = Math.abs(Math.sin(rad))
                    const hw = (cardW * c + cardH * s) / 2
                    const hh = (cardW * s + cardH * c) / 2
                    return cx + hw >= -margin && cx - hw <= viewport.width + margin
                        && cy + hh >= -margin && cy - hh <= viewport.height + margin
                }
                property bool hasEnteredViewport: false
                onInViewportChanged: if (inViewport) hasEnteredViewport = true
                Component.onCompleted: if (inViewport) hasEnteredViewport = true
                readonly property string reference: modelData.reference || ""
                readonly property string referenceUrl: modelData.referenceUrl !== undefined
                    ? (modelData.referenceUrl || "")
                    : (reference ? file.referenceUrl(reference) : "")
                readonly property string referenceName: reference.split("/").pop() || ""
                // The card points at a file that is no longer there.
                readonly property bool fileMissing: !!reference && !referenceUrl && !folderCard
                readonly property string heading: linkCard
                    ? (((modelData.title && modelData.title !== modelData.url) ? modelData.title : "")
                        || linkThumbnail?.title || qsTr("Link"))
                    : webCard
                        ? (modelData.title || webCardItem?.pageTitle || modelData.url || qsTr("Website"))
                        : modelData.title || referenceName || modelData.url || (textCard ? qsTr("Text") : modelData.kind)
                readonly property string mediaFreshnessKey: {
                    if (!referenceUrl)
                        return ""
                    if (!root.snapshotMode)
                        return referenceUrl
                    const version = root.snapshotReferenceVersions[reference]
                    return version ? (referenceUrl + "#" + version) : referenceUrl
                }
                property int mediaRevision: 0
                readonly property var mediaPreview: {
                    if (!mediaCard || !referenceUrl || !inViewport)
                        return null
                    // Retry queued preview only when this card's asset finishes decoding.
                    mediaRevision
                    const imageWidth = root.snapshotMode ? width * root.snapshotPixelScale : width
                    const dpr = root.snapshotMode ? 1.0 : Screen.devicePixelRatio
                    let previewWidth = 1200
                    if (!videoCard) {
                        if (root.snapshotMode) {
                            previewWidth = Math.max(64, Math.ceil(imageWidth / 64) * 64)
                        } else {
                            const maxLogicalWidth = Math.ceil(4096 / Math.max(1, dpr))
                            const clamped = Math.min(maxLogicalWidth, Math.max(128, imageWidth))
                            previewWidth = Math.min(maxLogicalWidth, Math.pow(2, Math.ceil(Math.log2(clamped))))
                        }
                    }
                    return root.mediaStore.requestMedia(referenceUrl, mediaFreshnessKey, 0,
                        previewWidth, previewWidth, true, false, dpr, videoCard, false)
                }
                // The file is there but cannot be decoded, e.g. an unsupported or damaged image.
                readonly property bool mediaFailed: mediaPreview?.status === "failed"
                readonly property real mediaAspect: mediaPreview?.naturalHeight > 0
                    ? mediaPreview.naturalWidth / mediaPreview.naturalHeight
                    : videoCard && referenceUrl ? 16 / 9 : 0
                onMediaAspectChanged: root.scheduleCoveredLabelsUpdate()
                readonly property size visibleSize: mediaAspect > 0
                    ? Qt.size(Math.min(width, height * mediaAspect), Math.min(height, width / mediaAspect))
                    : Qt.size(width, height)

                Connections {
                    target: cardItem.mediaCard && cardItem.inViewport ? root.mediaStore : null
                    function onMediaUpdated(noteGen, freshnessKey) {
                        if (freshnessKey === cardItem.mediaFreshnessKey)
                            cardItem.mediaRevision += 1
                    }
                }

                Connections {
                    target: cardItem.linkCard ? linkThumbnails : null
                    function onThumbnailChanged(pageUrl) {
                        if (pageUrl === cardItem.modelData.webUrl)
                            cardItem.linkThumbnailRevision += 1
                    }
                }

                function snapshotReady() {
                    if (mediaPreview?.status === "loading" || linkImage.status === Image.Loading
                            || webPreviewImage.status === Image.Loading)
                        return false
                    if (playGlyph.active && !playGlyph.item?.ready)
                        return false
                    if (folder.item && !folder.item.contentReady())
                        return false
                    if (inlineMarkdown.noteDownloading)
                        return false
                    return !inlineMarkdown.active || inlineMarkdown.item?.snapshotMediaReady() === true
                }

                function editText(point) {
                    if (editingText || !root.finishMarkdownEditing())
                        return
                    root.finishTextEditing()
                    root.finishWebEditing()
                    root.editingPointer = false
                    root.spaceHeld = false
                    root.selectedIds = new Set([modelData.id])
                    forceLoadEditor = true
                    root.textEditingCard = cardItem
                    if (!textEditor) {
                        forceLoadEditor = false
                        return
                    }
                    if (point)
                        textEditor.focusAt(textEditor.mapFromItem(moveArea, point))
                    else
                        textEditor.focusCanvasText()
                }

                function editMarkdown(point) {
                    if (editingMarkdown || !root.finishMarkdownEditing())
                        return
                    if (!referenceUrl) {
                        root.reportMissingFile(qsTr("Could not open Markdown file"), modelData)
                        return
                    }
                    if (root.snapshotMode || contentZoom >= root.markdownEditZoom) {
                        beginMarkdownEditing(point)
                        return
                    }
                    // Too small to edit comfortably: fly in first, keeping the caret where it was clicked.
                    const fraction = point ? Qt.point(point.x / Math.max(1, moveArea.width),
                        point.y / Math.max(1, moveArea.height)) : null
                    const id = modelData.id
                    root.selectedIds = new Set([id])
                    root.flyToCard(cardItem, fraction, () => {
                        const card = root.cardItemById(id)
                        if (!card || card.editingMarkdown || !root.finishMarkdownEditing())
                            return
                        card.beginMarkdownEditing(fraction
                            ? Qt.point(fraction.x * card.moveAreaSize.width, fraction.y * card.moveAreaSize.height) : null)
                    })
                }

                readonly property size moveAreaSize: Qt.size(moveArea.width, moveArea.height)

                function beginMarkdownEditing(point) {
                    forceLoadEditor = true
                    if (!inlineMarkdown.item || !inlineMarkdown.loadNote(false, true)) {
                        forceLoadEditor = false
                        return
                    }
                    root.finishTextEditing()
                    root.finishWebEditing()
                    const editor = inlineMarkdown.item
                    const editorPoint = point ? editor.mapFromItem(moveArea, point) : Qt.point(0, 0)
                    root.editingPointer = false
                    root.selectedIds = new Set([modelData.id])
                    root.markdownEditingId = modelData.id
                    root.markdownEditor = editor
                    editor.focusAt(editorPoint)
                }

                function interactWeb() {
                    if (interactiveWeb || !webCard || !modelData.webUrl || !root.finishMarkdownEditing())
                        return
                    if (!root.loadedWebCardIds.has(modelData.id)) {
                        root.loadWebCard(modelData.id)
                        if (!inlineWeb.item) {
                            cardItem.pendingWebInteract = true
                            return
                        }
                    }
                    if (!inlineWeb.item)
                        return
                    cardItem.pendingWebInteract = false
                    root.finishTextEditing()
                    root.finishWebEditing()
                    root.editingPointer = false
                    root.spaceHeld = false
                    root.selectedIds = new Set([modelData.id])
                    root.webInteractiveCard = cardItem
                    inlineWeb.item.focusWebView()
                }

                function finishLabelRename() {
                    nameLabel.item?.finishRename()
                }

                // The open fan and active label rename stay above surrounding cards.
                z: folder.item?.expanded || folder.item?.renaming || renamingLabel ? 1 : 0
                visible: inViewport || editingText || editingMarkdown || interactiveWeb || selected
                x: root.snapToPixel(root.camera.offsetX + moveArea.geometryPreview.x * root.camera.zoom
                    + (selected ? root.cardDragDelta.x : 0))
                y: root.snapToPixel(root.camera.offsetY + moveArea.geometryPreview.y * root.camera.zoom
                    + (selected ? root.cardDragDelta.y : 0))
                width: Math.max(1, root.snapToPixel(moveArea.geometryPreview.width * root.camera.zoom))
                height: Math.max(1, root.snapToPixel(moveArea.geometryPreview.height * root.camera.zoom))
                rotation: modelData.rotation
                // Show the folder behind cards that are about to drop into it.
                // A folder that is ungrouped fades once its cards are out.
                opacity: departing && !folder.item?.launching ? 0
                    : selected && root.dropFolderId ? 0.6 : 1
                Behavior on opacity {
                    enabled: !root.snapshotMode
                    NumberAnimation { duration: cardItem.departing ? 260 : 120 }
                }
                // A share of the shorter visible side, so corners keep their roundness at any size and zoom.
                // Dividing by the hover scale keeps the drawn radius unchanged on hover.
                readonly property real cornerRadius: AppearanceSettings.canvasCornerRadius / 100
                    * Math.min(visibleSize.width, visibleSize.height) / presentationScale
                // 0 to 1 as the selection style fades in.
                property real selectionAmount: selected ? 1 : 0
                Behavior on selectionAmount {
                    enabled: !root.snapshotMode
                    NumberAnimation { duration: 140; easing.type: Easing.OutCubic }
                }
                // Interactive web cards keep the selection border.
                property real highlightAmount: selected || interactiveWeb ? 1 : 0
                Behavior on highlightAmount {
                    enabled: !root.snapshotMode
                    NumberAnimation { duration: 140; easing.type: Easing.OutCubic }
                }
                // Content stops just inside the card's edge, so it never shows past the border's
                // anti-aliased outer pixels. Constant, so selecting a card does not resize its content.
                readonly property real contentInset: 0.5
                property real hoverExpansion: moveArea.resizing ? moveArea.resizeHoverExpansion
                    : hovered && !folderOpen && AppearanceSettings.canvasHoverScale ? 0.035 : 0
                Behavior on hoverExpansion {
                    NumberAnimation { duration: 160; easing.type: Easing.OutCubic }
                }
                readonly property real presentationScale: 1 + hoverExpansion
                transform: Scale {
                    // Scale around the saved center, so the opposite edge stays anchored during resize.
                    origin.x: (cardItem.modelData.position.x + cardItem.modelData.size.width / 2
                        - moveArea.geometryPreview.x) * root.zoom
                    origin.y: (cardItem.modelData.position.y + cardItem.modelData.size.height / 2
                        - moveArea.geometryPreview.y) * root.zoom
                    xScale: cardItem.presentationScale
                    yScale: cardItem.presentationScale
                }
                Component.onDestruction: {
                    if (viewport.hoveredCard === cardItem)
                        viewport.hoveredCard = null
                    if (viewport.rawHoveredCard === cardItem) {
                        viewport.rawHoveredCard = null
                        root.updateHoverMeasurements()
                    }
                    if (root.webInteractiveCard === cardItem)
                        root.webInteractiveCard = null
                    if (root.renamingCardId === modelData.id)
                        root.renamingCardId = ""
                    if (moveArea.pressed || moveArea.dragging || moveArea.resizing)
                        moveArea.cancelGesture()
                    const labelArea = nameLabel.item?.labelMouseArea
                    if (labelArea && (labelArea.pressed || labelArea.dragging))
                        labelArea.cancelGesture()
                }
                Accessible.role: Accessible.Button
                Accessible.ignored: root.snapshotMode
                Accessible.name: videoCard ? qsTr("Play video: %1").arg(heading)
                    : textCard ? (modelData.text || heading) : heading
                Accessible.onPressAction: {
                    root.selectedIds = new Set([modelData.id])
                    root.activateCard(modelData)
                }

                Rectangle {
                    id: cardBackground
                    z: -2
                    anchors.fill: parent
                    visible: !cardItem.mediaCard && !cardItem.folderCard
                    radius: cardItem.cornerRadius
                    // The card's outline. The fill is inset below, so it stays inside the border.
                    readonly property color fillColor: cardItem.textCard && cardItem.appearance.backgroundColor !== null
                        ? cardItem.appearance.backgroundColor : colors.base
                    color: "transparent"

                    Rectangle {
                        anchors.fill: parent
                        anchors.margins: cardItem.contentInset
                        radius: Math.max(0, parent.radius - cardItem.contentInset)
                        color: parent.fillColor
                    }
                }

                RoundedMediaImage {
                    id: mediaImage
                    readonly property real inset: cardItem.contentInset
                    anchors.fill: moveArea
                    // Keep the edge under the selection border, so none of the media shows outside it.
                    anchors.margins: inset
                    visible: cacheKey.length > 0 && !cardItem.mediaFlight && !cardItem.inMediaViewer
                    store: root.mediaStore
                    cacheKey: cardItem.mediaPreview?.cacheKey || ""
                    revision: cardItem.mediaRevision
                    cornerRadius: Math.max(0, cardItem.cornerRadius - inset)
                }

                // Frames of the video playing inline. The poster below shows until the first one.
                Loader {
                    anchors.fill: mediaImage
                    active: cardItem.inlineVideo
                    visible: !cardItem.mediaFlight && !cardItem.inMediaViewer

                    sourceComponent: Item {
                        VideoOutput {
                            id: inlineVideoOutput
                            anchors.fill: parent
                            fillMode: VideoOutput.PreserveAspectCrop
                            layer.enabled: GraphicsInfo.api !== GraphicsInfo.Software
                            layer.effect: MultiEffect {
                                autoPaddingEnabled: false
                                maskEnabled: true
                                maskSource: inlineVideoMask
                                maskThresholdMin: 0.5
                                maskSpreadAtMin: 1
                            }
                            Accessible.role: Accessible.Graphic
                            Accessible.name: cardItem.heading
                        }

                        Item {
                            id: inlineVideoMask
                            anchors.fill: parent
                            visible: false
                            layer.enabled: inlineVideoOutput.layer.enabled

                            Rectangle {
                                anchors.fill: parent
                                radius: mediaImage.cornerRadius
                                antialiasing: true
                            }
                        }

                        Component.onCompleted: inlineVideoPlayer.videoOutput = inlineVideoOutput
                        Component.onDestruction: {
                            if (inlineVideoPlayer.videoOutput === inlineVideoOutput)
                                inlineVideoPlayer.videoOutput = null
                        }
                    }
                }

                Rectangle {
                    anchors.fill: moveArea
                    opacity: cardItem.selectionAmount
                    visible: cardItem.mediaCard && opacity > 0 && !cardItem.mediaFlight && !cardItem.inMediaViewer
                    radius: cardItem.cornerRadius
                    color: "transparent"
                    border.width: 2
                    border.color: colors.highlight
                }

                Loader {
                    id: nameLabel
                    // How much larger the object is than a newly inserted one, so labels match those of folders.
                    readonly property real baseLabelScale: Math.max(cardItem.visibleSize.width / cardItem.nameLabelBaseSize.width,
                        cardItem.visibleSize.height / cardItem.nameLabelBaseSize.height)
                    // Keep the name readable while it is being typed, matching folders.
                    readonly property real labelScale: cardItem.renamingLabel ? Math.max(0.9, baseLabelScale) : baseLabelScale
                    anchors.centerIn: parent
                    // Keep active label rename above surrounding siblings on the card.
                    z: cardItem.renamingLabel ? 3 : 0
                    // Stay level below rotated media.
                    rotation: -cardItem.rotation
                    // Fades out as zooming out shrinks the label, instead of popping away.
                    readonly property real labelOpacity: Math.max(0, Math.min(1, (baseLabelScale - 0.3) / 0.15))
                    property real coverOpacity: cardItem.fadesInlineLabel && !cardItem.renamingLabel ? 0 : 1
                    Behavior on coverOpacity {
                        enabled: !root.snapshotMode
                        NumberAnimation { duration: 140; easing.type: Easing.OutCubic }
                    }
                    active: cardItem.renamingLabel || cardItem.labelDragging
                        || (cardItem.showsNameLabel && cardItem.inViewport && labelOpacity > 0)
                    opacity: cardItem.renamingLabel ? 1 : labelOpacity * coverOpacity
                    visible: cardItem.renamingLabel || cardItem.labelDragging
                        || (cardItem.hasRenderedNameLabel && opacity > 0.005)
                    onLoaded: root.scheduleCoveredLabelsUpdate()
                    sourceComponent: Item {
                        readonly property alias labelItem: label
                        readonly property alias labelMouseArea: labelArea

                        function finishRename() {
                            nameInput.finish(nameInput.text)
                        }

                        CanvasNameLabel {
                            id: label
                            readonly property real angle: moveArea.rotationAngle
                            y: (Math.abs(Math.sin(angle)) * cardItem.visibleSize.width
                                + Math.abs(Math.cos(angle)) * cardItem.visibleSize.height) / 2
                                + 8 * nameLabel.baseLabelScale
                            x: -width * scale / 2
                            width: Math.max(160, cardItem.visibleSize.width / scale)
                            scale: nameLabel.labelScale
                            transformOrigin: Item.TopLeft
                            name: cardItem.nameLabelName
                            extension: cardItem.nameLabelExtension
                            details: cardItem.nameLabelDetails
                            highlighted: cardItem.selected
                            editorWidth: cardItem.renamingLabel ? nameInput.contentWidth + 2 : -1
                            onVisualWidthChanged: root.scheduleCoveredLabelsUpdate()
                            onVisualBottomChanged: root.scheduleCoveredLabelsUpdate()

                            MouseArea {
                                id: labelArea
                                x: (label.width - label.visualWidth) / 2
                                y: label.visualTop
                                width: label.visualWidth
                                height: Math.max(1, label.visualBottom - label.visualTop)
                                z: 1
                                enabled: root.inputEnabled && !root.spaceHeld && !cardItem.departing
                                    && !cardItem.renamingLabel
                                    && (dragging || (cardItem.hasRenderedNameLabel && !cardItem.fadesInlineLabel
                                        && nameLabel.labelOpacity >= 0.5))
                                acceptedButtons: Qt.LeftButton | Qt.RightButton
                                preventStealing: true
                                cursorShape: dragging ? Qt.ClosedHandCursor : Qt.ArrowCursor

                                property point pressPoint
                                property point pressOffset
                                property point dragPoint
                                readonly property bool dragging: viewport.cardMoveArea === labelArea
                                property bool pressedTwice: false
                                // A Shift- or Command-press toggles the object's selection rather than replacing it.
                                property bool togglePress: false
                                property bool selectedAtPress: false

                                function updateDrag(point) {
                                    dragPoint = point
                                    // Compensate for camera motion so the grabbed point stays under the cursor.
                                    const rawDx = point.x - pressPoint.x + (pressOffset.x - root.offsetX)
                                    const rawDy = point.y - pressPoint.y + (pressOffset.y - root.offsetY)
                                    root.dropFolderId = root.dropFolderAt(point)
                                    const snapped = root.snapActiveMove(rawDx / root.zoom, rawDy / root.zoom)
                                    root.cardDragDelta = Qt.point(snapped.dx * root.zoom, snapped.dy * root.zoom)
                                }

                                function cancelGesture() {
                                    if (dragging)
                                        viewport.cardMoveArea = null
                                    root.cardDragDelta = Qt.point(0, 0)
                                    root.dropFolderId = ""
                                    root.endGuideSession()
                                    root.editingPointer = false
                                }

                                onPressed: mouse => {
                                    root.finishTextEditing()
                                    root.finishWebEditing()
                                    if (!root.finishMarkdownEditing())
                                        return
                                    if (dragging || moveArea.resizing || moveArea.dragging)
                                        return
                                    pressedTwice = false
                                    const wasSelected = cardItem.selected
                                    root.focusEditor()
                                    if (mouse.button === Qt.LeftButton) {
                                        zoomAnimation.stop()
                                        root.editingPointer = true
                                    }
                                    togglePress = mouse.button === Qt.LeftButton && root.isSelectionToggle(mouse.modifiers)
                                    selectedAtPress = wasSelected
                                    if (togglePress)
                                        root.addToSelection(cardItem.modelData.id)
                                    else if (!wasSelected)
                                        root.selectedIds = new Set([cardItem.modelData.id])
                                    pressPoint = mapToItem(viewport, mouse.x, mouse.y)
                                    pressOffset = Qt.point(root.offsetX, root.offsetY)
                                }
                                onPositionChanged: mouse => {
                                    if (root.markdownEditor || !root.editingPointer || !(pressedButtons & Qt.LeftButton))
                                        return
                                    const point = mapToItem(viewport, mouse.x, mouse.y)
                                    root.snapBypassHeld = !!(mouse.modifiers & Qt.ControlModifier)
                                    const dx = point.x - pressPoint.x
                                    const dy = point.y - pressPoint.y
                                    if (!dragging) {
                                        if (Math.hypot(dx, dy) < Qt.styleHints.startDragDistance)
                                            return
                                        root.guideMoveStartBounds = root.selectionVisibleBounds()
                                        root.beginGuideSession(root.selectedIds)
                                        viewport.cardMoveArea = labelArea
                                    }
                                    updateDrag(point)
                                }
                                onReleased: mouse => {
                                    if (root.markdownEditor)
                                        return
                                    if (mouse.button === Qt.RightButton) {
                                        cardMenu.openForSelection(mapToItem(viewport, mouse.x, mouse.y))
                                        return
                                    }
                                    if (!root.editingPointer)
                                        return
                                    if (dragging) {
                                        root.snapBypassHeld = !!(mouse.modifiers & Qt.ControlModifier)
                                        updateDrag(mapToItem(viewport, mouse.x, mouse.y))
                                        root.finishCardMove()
                                        return
                                    }
                                    root.editingPointer = false
                                    if (togglePress) {
                                        // A click on an object that was already selected takes it out.
                                        if (selectedAtPress)
                                            root.removeFromSelection(cardItem.modelData.id)
                                    } else if (!pressedTwice) {
                                        root.selectedIds = new Set([cardItem.modelData.id])
                                    }
                                }
                                onEnabledChanged: if (!enabled && dragging) cancelGesture()
                                onCanceled: cancelGesture()
                                onDoubleClicked: mouse => {
                                    if (mouse.button !== Qt.LeftButton) {
                                        mouse.accepted = false
                                        return
                                    }
                                    // Toggling twice quickly is two toggles, never a rename.
                                    if (root.isSelectionToggle(mouse.modifiers))
                                        return
                                    pressedTwice = true
                                    root.editingPointer = false
                                    root.renameCard(cardItem.modelData.id)
                                }
                            }

                            TextInput {
                                id: nameInput
                                property bool finished: false
                                property bool renameStarted: false
                                x: 4
                                y: 5
                                z: 2
                                width: Math.max(0, label.width - 8)
                                height: 18
                                visible: cardItem.renamingLabel
                                enabled: visible
                                clip: true
                                horizontalAlignment: TextInput.AlignHCenter
                                verticalAlignment: TextInput.AlignVCenter
                                selectByMouse: true
                                color: colors.text
                                selectionColor: colors.highlight
                                selectedTextColor: colors.highlightedText
                                font: label.nameFont
                                Accessible.name: qsTr("Object name")

                                function beginRename() {
                                    if (renameStarted)
                                        return
                                    renameStarted = true
                                    finished = false
                                    text = cardItem.nameLabelName
                                    selectAll()
                                    forceActiveFocus()
                                }

                                function finish(name) {
                                    if (finished)
                                        return
                                    finished = true
                                    root.commitCardName(cardItem.modelData.id, name)
                                }

                                function leaveRename(name) {
                                    finish(name)
                                    root.focusEditor()
                                }

                                Component.onCompleted: if (visible) beginRename()
                                onVisibleChanged: {
                                    if (visible)
                                        beginRename()
                                    else
                                        renameStarted = false
                                }
                                onActiveFocusChanged: if (!activeFocus && visible) finish(text)
                                // TextInput lets Return go on to the canvas after accepting, which would open the card.
                                Keys.onReturnPressed: leaveRename(text)
                                Keys.onEnterPressed: leaveRename(text)
                                Keys.onEscapePressed: leaveRename("")
                            }
                        }
                    }
                }

                Loader {
                    id: playGlyph
                    anchors.centerIn: parent
                    active: cardItem.videoCard && !!cardItem.referenceUrl && !cardItem.mediaFailed
                    // Shown again when inline playback pauses or ends, to resume it.
                    visible: active && !cardItem.mediaFlight && !cardItem.inMediaViewer && !cardItem.inlineVideoPlaying
                        && !cloudSpinner.active
                    sourceComponent: VideoPlayGlyph {}
                    width: Math.min(72, Math.min(cardItem.visibleSize.width, cardItem.visibleSize.height) * 0.30)
                    height: width
                }

                // Stands in for a card whose file is still downloading: a translucent panel at the card's saved
                // size, with a highlight sweeping across it, under the spinner.
                Loader {
                    anchors.fill: moveArea
                    anchors.margins: cardItem.contentInset
                    active: cloudSpinner.active

                    sourceComponent: Item {
                        id: cloudPlaceholder
                        readonly property real radius: Math.max(0, cardItem.cornerRadius - cardItem.contentInset)
                        readonly property bool masked: radius > 0 && GraphicsInfo.api !== GraphicsInfo.Software
                        readonly property color highlight: colors.text

                        Rectangle {
                            anchors.fill: parent
                            radius: cloudPlaceholder.radius
                            color: Qt.alpha(colors.base, AppearanceSettings.translucent ? 0.3 : 0.55)
                            border.width: 1
                            border.color: Qt.alpha(cloudPlaceholder.highlight, 0.08)
                        }

                        Item {
                            id: cloudShimmer
                            anchors.fill: parent
                            clip: !cloudPlaceholder.masked
                            layer.enabled: cloudPlaceholder.masked
                            layer.effect: MultiEffect {
                                autoPaddingEnabled: false
                                maskEnabled: true
                                maskSource: cloudShimmerMask
                                maskThresholdMin: 0.5
                                maskSpreadAtMin: 1
                            }

                            // A slanted band that travels from beyond the left edge to beyond the right one.
                            Rectangle {
                                property real progress: 0
                                width: Math.max(40, Math.min(cloudShimmer.width * 0.55, 360))
                                height: Math.hypot(cloudShimmer.width, cloudShimmer.height) + width
                                anchors.verticalCenter: parent.verticalCenter
                                x: -1.5 * width + progress * (cloudShimmer.width + 2 * width)
                                rotation: 18
                                antialiasing: true
                                gradient: Gradient {
                                    orientation: Gradient.Horizontal
                                    GradientStop { position: 0; color: Qt.alpha(cloudPlaceholder.highlight, 0) }
                                    GradientStop { position: 0.5; color: Qt.alpha(cloudPlaceholder.highlight, 0.12) }
                                    GradientStop { position: 1; color: Qt.alpha(cloudPlaceholder.highlight, 0) }
                                }
                                SequentialAnimation on progress {
                                    running: cardItem.inViewport
                                    loops: Animation.Infinite
                                    NumberAnimation { from: 0; to: 1; duration: 1500; easing.type: Easing.InOutSine }
                                    PauseAnimation { duration: 350 }
                                }
                            }
                        }

                        Item {
                            id: cloudShimmerMask
                            anchors.fill: cloudShimmer
                            visible: false
                            layer.enabled: cloudPlaceholder.masked

                            Rectangle {
                                anchors.fill: parent
                                radius: cloudPlaceholder.radius
                                antialiasing: true
                            }
                        }
                    }
                }

                // Stands in for a card whose file is gone or cannot be shown: an amber-tinted panel with
                // a warning sign, the file's name and why it is unavailable, so it stands out on the canvas.
                Loader {
                    id: missingFilePlaceholder
                    z: -1
                    anchors.fill: moveArea
                    active: cardItem.fileMissing || cardItem.mediaFailed
                    visible: !cardItem.mediaFlight && !cardItem.inMediaViewer

                    sourceComponent: Item {
                        id: missingFile
                        // The sign and labels are sized from the object's on-screen size, so they keep
                        // the same proportions whether the object is small or large, or zoomed in or out.
                        readonly property real unit: Math.min(width, height) / 100
                        readonly property real nameSize: 7 * unit
                        // Too small to read: only the sign shows.
                        readonly property bool showsText: nameSize >= 7

                        Rectangle {
                            anchors.fill: parent
                            anchors.margins: cardItem.contentInset
                            radius: Math.max(0, cardItem.cornerRadius - cardItem.contentInset)
                            color: Qt.tint(colors.base, Qt.alpha(root.warningColor,
                                colors.base.hslLightness < 0.5 ? 0.09 : 0.07))
                            border.width: 1.5
                            border.color: Qt.alpha(root.warningColor, 0.6)
                        }

                        ColumnLayout {
                            id: missingContent
                            anchors.centerIn: parent
                            width: Math.max(0, parent.width * 0.84)
                            spacing: 1.6 * missingFile.unit

                            Canvas {
                                id: warningSign
                                Layout.alignment: Qt.AlignHCenter
                                Layout.bottomMargin: missingFile.showsText ? 2.4 * missingFile.unit : 0
                                readonly property real size: Math.max(8, Math.round(
                                    (missingFile.showsText ? 18 : 40) * missingFile.unit))
                                Layout.preferredWidth: size
                                Layout.preferredHeight: size
                                antialiasing: true
                                readonly property color tint: root.warningColor
                                onTintChanged: requestPaint()
                                onSizeChanged: requestPaint()
                                onAvailableChanged: if (available) requestPaint()
                                onPaint: {
                                    const ctx = getContext("2d")
                                    const k = size / 18
                                    ctx.reset()
                                    ctx.scale(k, k)
                                    ctx.lineJoin = "round"
                                    ctx.lineCap = "round"
                                    // Soft filled triangle under the outline.
                                    ctx.beginPath()
                                    ctx.moveTo(9, 2.2)
                                    ctx.lineTo(16.2, 14.8)
                                    ctx.lineTo(1.8, 14.8)
                                    ctx.closePath()
                                    ctx.fillStyle = Qt.alpha(tint, 0.18)
                                    ctx.fill()
                                    ctx.strokeStyle = tint
                                    ctx.lineWidth = 1.5
                                    ctx.stroke()
                                    ctx.fillStyle = tint
                                    ctx.beginPath()
                                    ctx.moveTo(9, 6.8)
                                    ctx.lineTo(9, 10.6)
                                    ctx.stroke()
                                    ctx.beginPath()
                                    ctx.arc(9, 12.7, 0.9, 0, Math.PI * 2)
                                    ctx.fill()
                                }
                            }

                            FileDisplayNameLabel {
                                Layout.fillWidth: true
                                visible: missingFile.showsText && fullText.length > 0
                                baseName: cardItem.nameLabelName
                                visibleExtension: cardItem.nameLabelExtension
                                horizontalAlignment: Text.AlignHCenter
                                font.bold: true
                                font.pixelSize: Math.max(1, missingFile.nameSize)
                            }

                            Label {
                                Layout.fillWidth: true
                                visible: missingFile.showsText
                                text: cardItem.fileMissing ? qsTr("Missing file") : qsTr("Media unavailable")
                                textFormat: Text.PlainText
                                horizontalAlignment: Text.AlignHCenter
                                elide: Text.ElideRight
                                color: root.warningColor
                                font.pixelSize: Math.max(1, 5.8 * missingFile.unit)
                                font.weight: Font.Medium
                            }
                        }
                    }
                }

                Loader {
                    id: cloudSpinner
                    anchors.centerIn: parent
                    active: !root.snapshotMode && cardItem.cloudDownloading && !mediaImage.visible
                    width: Math.max(12, Math.min(32, Math.min(cardItem.width, cardItem.height) * 0.25))
                    height: width
                    sourceComponent: BusyIndicator {
                        running: true
                        Accessible.name: qsTr("Downloading")
                    }
                }

                Text {
                    readonly property real effectiveRadius: AppearanceSettings.canvasCornerRadius / 100
                        * Math.min(inlineMarkdown.width, inlineMarkdown.height)
                    readonly property real insetX: Math.min(inlineMarkdown.width / 4,
                        Math.max(Math.max(24, Math.min(64, Math.round(inlineMarkdown.width * 0.065))),
                            Math.round(effectiveRadius * 0.45 + 10)))
                    readonly property real insetY: Math.min(inlineMarkdown.height / 4,
                        Math.max(24, Math.round(effectiveRadius * 0.35 + 10)))
                    x: insetX * scale
                    y: insetY * scale
                    width: inlineMarkdown.width - 2 * insetX
                    height: Math.max(0, inlineMarkdown.height - insetY)
                    clip: true
                    scale: cardItem.contentZoom
                    transformOrigin: Item.TopLeft
                    visible: cardItem.markdownCard && !cardItem.fileMissing && (markdownCapture.usedByCard
                        ? markdownCapture.missingKey === markdownCapture.key
                        : inlineMarkdown.visible && !inlineMarkdown.noteLoaded && !inlineMarkdown.noteDownloading)
                    text: qsTr("Unable to load Markdown")
                    color: colors.text
                    font.pointSize: cardItem.fontSizePoints
                    elide: Text.ElideRight
                }

                // Snapshots and unloaded web cards show the cached screenshot taken while the page was live.
                Image {
                    id: webPreviewImage
                    anchors.fill: cardBackground
                    readonly property bool neededForCard: cardItem.webCard
                        && (root.snapshotMode || !inlineWeb.item?.pageLoaded)
                    source: neededForCard ? root.webPreviewSource(cardItem.modelData) : ""
                    sourceSize: root.snapshotTextureSize(width, height)
                    visible: neededForCard && status === Image.Ready
                    asynchronous: true
                    fillMode: Image.PreserveAspectCrop
                    horizontalAlignment: Image.AlignLeft
                    verticalAlignment: Image.AlignTop
                    clip: true
                    layer.enabled: visible && cardBackground.radius > 0 && GraphicsInfo.api !== GraphicsInfo.Software
                    layer.textureSize: root.snapshotTextureSize(width, height)
                    layer.effect: MultiEffect {
                        autoPaddingEnabled: false
                        maskEnabled: true
                        maskSource: webPreviewMask
                        maskThresholdMin: 0.5
                        maskSpreadAtMin: 1
                    }
                }

                Item {
                    id: webPreviewMask
                    anchors.fill: webPreviewImage
                    visible: false
                    layer.enabled: webPreviewImage.layer.enabled
                    layer.textureSize: root.snapshotTextureSize(width, height)

                    Rectangle {
                        anchors.fill: parent
                        anchors.margins: cardItem.contentInset
                        radius: Math.max(0, cardBackground.radius - cardItem.contentInset)
                        antialiasing: true
                    }
                }

                Image {
                    id: linkImage
                    anchors.top: parent.top
                    anchors.left: parent.left
                    anchors.right: parent.right
                    readonly property real layoutHeight: Math.max(0, cardDetailsArea.layoutHeight
                        - cardDetailsArea.inset - cardDetails.spacing
                        - cardDetails.implicitHeight)
                    height: root.snapToPixel(layoutHeight * cardDetailsArea.scale)
                    source: cardItem.linkThumbnail?.source ?? ""
                    visible: status === Image.Ready && cardDetailsArea.layoutWidth >= 42
                        && cardDetailsArea.layoutHeight >= 96
                    asynchronous: true
                    fillMode: Image.PreserveAspectCrop
                    clip: true
                    layer.enabled: visible && GraphicsInfo.api !== GraphicsInfo.Software
                    layer.textureSize: root.snapshotTextureSize(width, height)
                    layer.effect: MultiEffect {
                        autoPaddingEnabled: false
                        maskEnabled: true
                        maskSource: linkImageMask
                        maskThresholdMin: 0.5
                        maskSpreadAtMin: 1
                    }
                }

                Item {
                    id: linkImageMask
                    anchors.fill: linkImage
                    clip: true
                    visible: false
                    layer.enabled: linkImage.layer.enabled
                    layer.textureSize: root.snapshotTextureSize(width, height)

                    Rectangle {
                        // Match the whole card so its top corners line up; the mask clips the rest.
                        x: cardItem.contentInset
                        y: cardItem.contentInset
                        width: cardBackground.width - 2 * cardItem.contentInset
                        height: cardBackground.height - 2 * cardItem.contentInset
                        radius: Math.max(0, cardBackground.radius - cardItem.contentInset)
                        antialiasing: true
                    }
                }

                Item {
                    id: cardDetailsArea
                    // Lay out link text in canvas units and scale it with the card.
                    readonly property real layoutWidth: cardItem.linkCard
                        ? moveArea.geometryPreview.width / cardItem.contentScale : cardItem.width
                    readonly property real layoutHeight: cardItem.linkCard
                        ? moveArea.geometryPreview.height / cardItem.contentScale : cardItem.height
                    readonly property real inset: cardItem.linkCard ? 8 : cardItem.textInset
                    readonly property real fontZoom: cardItem.linkCard ? 1 : cardItem.contentZoom
                    readonly property real textTop: linkImage.visible ? linkImage.layoutHeight + cardDetails.spacing : inset
                    x: inset * scale
                    y: textTop * scale
                    width: Math.max(0, layoutWidth - 2 * inset)
                    height: Math.max(0, layoutHeight - textTop - inset)
                    scale: cardItem.linkCard ? cardItem.contentZoom : 1
                    transformOrigin: Item.TopLeft
                    visible: !cardItem.textCard && !cardItem.markdownCard && !cardItem.folderCard
                        && !cardItem.fileMissing && !cardItem.mediaFailed
                        && (!cardItem.webCard || (!inlineWeb.active && !webPreviewImage.visible))
                    clip: true

                    ColumnLayout {
                        id: cardDetails
                        anchors.fill: parent
                        visible: cardDetailsArea.layoutWidth >= 42 && cardDetailsArea.layoutHeight >= 22
                            && (!cardItem.mediaCard || !cardItem.referenceUrl)
                        spacing: (cardItem.linkCard ? 3 : 5) * cardDetailsArea.fontZoom

                        Label {
                            Layout.fillWidth: true
                            text: cardItem.heading
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                            font.bold: true
                            font.pixelSize: Math.max(1, 15 * cardDetailsArea.fontZoom)
                        }

                        Label {
                            Layout.fillWidth: true
                            visible: (cardItem.linkCard || cardItem.webCard) && text.length > 0
                                && text !== cardItem.heading
                            text: cardItem.linkCard ? (cardItem.linkThumbnail?.website ?? "")
                                : cardItem.webCard ? root.urlHost(cardItem.modelData.url) : ""
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                            font.pixelSize: Math.max(1, 12 * cardDetailsArea.fontZoom)
                        }

                        Label {
                            Layout.fillWidth: true
                            visible: cardItem.linkCard && text.length > 0
                            text: cardItem.linkCard ? cardItem.modelData.url : ""
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                            font.pixelSize: Math.max(1, 9 * cardDetailsArea.fontZoom)
                            opacity: 0.58
                        }

                        Label {
                            Layout.fillWidth: true
                            Layout.fillHeight: !linkImage.visible
                            visible: !linkImage.visible
                            text: cardItem.linkCard
                                ? (cardItem.linkThumbnail?.loading ? qsTr("Loading link preview…")
                                    : cardItem.linkThumbnail?.failed ? qsTr("Thumbnail unavailable") : "")
                                : cardItem.webCard
                                    ? (root.snapshotMode
                                        ? (cardItem.modelData.title ? cardItem.modelData.url : "")
                                        : qsTr("Double-click to load"))
                                : cardItem.mediaCard ? qsTr("Media unavailable")
                                    : cardItem.modelData.title ? cardItem.modelData.url : ""
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            elide: Text.ElideRight
                            horizontalAlignment: cardItem.textAlignment
                            font.pixelSize: Math.max(1, 13 * cardDetailsArea.fontZoom)
                            opacity: 0.72
                        }
                    }
                }

                Rectangle {
                    anchors.fill: cardBackground
                    z: cardItem.interactiveWeb || cardItem.editingMarkdown ? 2 : 0
                    visible: cardBackground.visible
                    radius: cardBackground.radius
                    color: "transparent"
                    border.width: 1
                    border.color: cardItem.fileMissing ? Qt.alpha(root.warningColor, 0.6)
                        : cardItem.textCard && cardItem.appearance.borderColor !== null
                        ? cardItem.appearance.borderColor
                        : Qt.tint(cardBackground.fillColor, Qt.alpha(colors.windowText, 0.2))

                    // The selection border fades in over the resting one.
                    Rectangle {
                        anchors.fill: parent
                        opacity: cardItem.textCard ? 0 : cardItem.highlightAmount
                        visible: opacity > 0
                        radius: parent.radius
                        color: "transparent"
                        border.width: 2
                        border.color: colors.highlight
                    }
                }

                Rectangle {
                    anchors.fill: cardBackground
                    anchors.margins: -2
                    opacity: cardItem.selectionAmount
                    visible: cardItem.textCard && opacity > 0
                    radius: cardBackground.radius + 2
                    color: "transparent"
                    border.width: 2
                    border.color: colors.highlight
                }

                Loader {
                    id: folder
                    anchors.fill: parent
                    // Renaming needs input above the move area.
                    z: item?.renaming ? 1 : -1
                    active: cardItem.folderCard
                    sourceComponent: CanvasFolderCard {
                        title: cardItem.heading
                        members: root.folderMembers[cardItem.modelData.id] ?? []
                        mediaStore: root.mediaStore
                        linkThumbnails: root.linkThumbnailStore
                        mediaFreshnessKey: card => root.mediaFreshnessKey(card)
                        noteExcerpt: reference => file.noteExcerpt(reference)
                        open: cardItem.folderOpen
                        selected: cardItem.selected
                        dropTarget: root.dropFolderId === cardItem.modelData.id
                        inputEnabled: root.folderInputEnabled && !root.spaceHeld
                        renaming: root.renamingCardId === cardItem.modelData.id
                        snapshotMode: root.snapshotMode
                        snapshotPixelScale: root.snapshotMode ? root.snapshotPixelScale : 1
                        canvasZoom: root.zoom
                        inputLayer: folderInputLayer
                        canvasX: cardItem.x
                        canvasY: cardItem.y
                        arriving: root.folderArrivals
                        flights: root.cardFlights
                        hovered: cardItem.hovered && !root.editingPointer
                        labelCovered: cardItem.fadesInlineLabel
                        onLabelVisualWidthChanged: root.scheduleCoveredLabelsUpdate()
                        onLabelVisualBottomChanged: root.scheduleCoveredLabelsUpdate()
                        hiddenMemberId: viewer.homeCard?.id ?? ""
                        onDraggingChanged: {
                            root.folderDragActive = dragging
                            root.editingPointer = dragging
                        }
                        Component.onDestruction: {
                            if (dragging)
                                root.folderDragActive = false
                        }
                        onRenameFinished: title => {
                            root.commitCardName(cardItem.modelData.id, title)
                        }
                        onFocusReleased: root.focusEditor()
                        onMemberActivated: index => root.showFolderMember(root.openFolder, index)
                        onMemberMenuRequested: index => memberMenu.openFor(root.openFolder, members[index])
                        onMemberTakenOut: (id, center) => {
                            const member = members.find(card => card.id === id)
                            const point = mapToItem(viewport, center)
                            root.draggedOutId = id
                            root.takeOutOfFolder(id,
                                (point.x - root.offsetX) / root.zoom - member.size.width / 2,
                                (point.y - root.offsetY) / root.zoom - member.size.height / 2)
                            root.draggedOutId = ""
                        }
                    }
                }

                MouseArea {
                    id: moveArea
                    anchors.centerIn: parent
                    anchors.alignWhenCentered: false
                    width: cardItem.visibleSize.width
                    height: cardItem.visibleSize.height
                    enabled: root.inputEnabled && !root.spaceHeld && !cardItem.interactiveWeb && !cardItem.departing
                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                    preventStealing: true
                    hoverEnabled: true
                    cursorShape: dragging ? Qt.ClosedHandCursor
                        : cursorForEdge(resizing ? resizeEdge
                            : (pressedButtons & Qt.LeftButton) ? Qt.point(0, 0) : edgeAt(mouseX, mouseY))
                    property point pressPoint
                    property point pressOffset
                    property point dragPoint
                    readonly property bool dragging: viewport.cardMoveArea === moveArea
                    property bool pressedPlay: false
                    // When the play button last started playback, so its double click opens nothing.
                    property real playClickedAt: 0
                    property bool pressedTwice: false
                    // A Shift- or Command-press toggles the card's selection rather than replacing it.
                    // An unselected card joins on the press, so dragging it moves it with the rest.
                    property bool togglePress: false
                    property bool selectedAtPress: false
                    readonly property bool resizing: root.resizeTarget === moveArea
                    property point resizeEdge
                    property size resizeStartSize
                    property point resizePoint
                    property real resizeHoverExpansion: 0
                    property bool resizeFromCenter: false
                    property rect resizeGeometry: Qt.rect(0, 0, 1, 1)
                    onResizeGeometryChanged: if (resizing) root.scheduleCoveredLabelsUpdate()
                    readonly property real rotationAngle: cardItem.rotation * Math.PI / 180
                    readonly property rect geometryPreview: resizing
                        ? resizeGeometry
                        : Qt.rect(cardItem.modelData.position.x, cardItem.modelData.position.y,
                            cardItem.modelData.size.width, cardItem.modelData.size.height)

                    function updateResize() {
                        const card = cardItem.modelData
                        // Include the hover scale so the dragged edge stays under the pointer.
                        const pointerScale = root.zoom * (1 + resizeHoverExpansion)
                        const dx = (resizePoint.x - pressPoint.x) / pointerScale
                        const dy = (resizePoint.y - pressPoint.y) / pointerScale
                        const minimumSize = card.minimumSize ?? Qt.size(48, 36)
                        // Let existing undersized cards grow without a jump to the minimum.
                        const minWidth = Math.min(card.size.width, minimumSize.width)
                        const minHeight = Math.min(card.size.height, minimumSize.height)
                        const canSnap = root.guidelinesEnabled && !root.snapBypassHeld
                            && cardItem.rotation === 0 && root.guideSessionActive

                        if ((cardItem.textCard || cardItem.markdownCard || cardItem.webCard) && !resizeFromCenter) {
                            let width = Math.max(minWidth, card.size.width + resizeEdge.x * dx)
                            let height = Math.max(minHeight, card.size.height + resizeEdge.y * dy)
                            let x = resizeEdge.x < 0 ? card.position.x + (card.size.width - width) : card.position.x
                            let y = resizeEdge.y < 0 ? card.position.y + (card.size.height - height) : card.position.y
                            if (canSnap) {
                                root.syncGuideViewport()
                                const response = file.snapResize(JSON.stringify({
                                    uniform: false,
                                    x: x,
                                    y: y,
                                    width: width,
                                    height: height,
                                    edgeX: resizeEdge.x,
                                    edgeY: resizeEdge.y,
                                    minWidth: minWidth,
                                    minHeight: minHeight,
                                    threshold: root.guideSnapThresholdPx / root.zoom
                                }))
                                if (response) {
                                    const result = JSON.parse(response)
                                    x = result.x
                                    y = result.y
                                    width = result.width
                                    height = result.height
                                    root.activeAlignmentGuides = result.alignmentGuides || []
                                    root.activeSpacingGuides = result.spacingGuides || []
                                    root.activeGuideTargetRect = null
                                } else {
                                    root.clearGuidelines()
                                }
                            } else {
                                root.clearGuidelines()
                            }
                            resizeGeometry = Qt.rect(x, y, width, height)
                            return
                        }

                        const cosine = Math.cos(rotationAngle)
                        const sine = Math.sin(rotationAngle)
                        const axisX = resizeEdge.x * resizeStartSize.width
                        const axisY = resizeEdge.y * resizeStartSize.height
                        const outward = ((dx * cosine + dy * sine) * axisX
                            + (-dx * sine + dy * cosine) * axisY) / (axisX * axisX + axisY * axisY)
                        const minimumScale = Math.min(1, Math.max(
                            minimumSize.width / card.size.width, minimumSize.height / card.size.height))
                        let scale = Math.max(minimumScale, 1 + outward * (resizeFromCenter ? 2 : 1))
                        if (canSnap) {
                            const startVis = root.cardVisibleWorldRect(cardItem,
                                Qt.rect(card.position.x, card.position.y, card.size.width, card.size.height))
                            if (startVis) {
                                root.syncGuideViewport()
                                const response = file.snapResize(JSON.stringify({
                                    uniform: true,
                                    x: startVis.x,
                                    y: startVis.y,
                                    width: startVis.width,
                                    height: startVis.height,
                                    rawScale: scale,
                                    minScale: minimumScale,
                                    edgeX: resizeEdge.x,
                                    edgeY: resizeEdge.y,
                                    fromCenter: resizeFromCenter,
                                    threshold: root.guideSnapThresholdPx / root.zoom
                                }))
                                if (response) {
                                    const result = JSON.parse(response)
                                    scale = result.scale
                                    root.activeAlignmentGuides = result.alignmentGuides || []
                                    root.activeSpacingGuides = result.spacingGuides || []
                                    root.activeGuideTargetRect = null
                                } else {
                                    root.clearGuidelines()
                                }
                            } else {
                                root.clearGuidelines()
                            }
                        } else {
                            root.clearGuidelines()
                        }
                        const width = Math.max(minWidth, card.size.width * scale)
                        const height = Math.max(minHeight, card.size.height * scale)
                        // Anchor the opposite edge or corner of the visible content.
                        const shiftX = resizeFromCenter ? 0 : axisX * (scale - 1) / 2
                        const shiftY = resizeFromCenter ? 0 : axisY * (scale - 1) / 2
                        resizeGeometry = Qt.rect(
                            card.position.x + shiftX * cosine - shiftY * sine + (card.size.width - width) / 2,
                            card.position.y + shiftX * sine + shiftY * cosine + (card.size.height - height) / 2,
                            width, height)
                    }

                    function isPlayButtonAt(x, y) {
                        return playGlyph.visible && playGlyph.contains(playGlyph.mapFromItem(moveArea, x, y))
                    }

                    function edgeAt(x, y) {
                        if (!cardItem.selected || !contains(Qt.point(x, y)))
                            return Qt.point(0, 0)
                        const halfWidth = width / 2
                        const halfHeight = height / 2
                        const dx = x - halfWidth
                        const dy = y - halfHeight
                        const marginX = Math.min(7, halfWidth / 2)
                        const marginY = Math.min(7, halfHeight / 2)

                        return Qt.point(
                            Math.abs(dx) >= halfWidth - marginX ? Math.sign(dx) : 0,
                            Math.abs(dy) >= halfHeight - marginY ? Math.sign(dy) : 0)
                    }

                    function cursorForEdge(edge) {
                        if (!edge.x && !edge.y)
                            return isPlayButtonAt(mouseX, mouseY) ? Qt.PointingHandCursor : Qt.ArrowCursor
                        const angle = Math.atan2(edge.y, edge.x) + rotationAngle
                        const direction = Math.round(angle / (Math.PI / 4))
                        return [Qt.SizeHorCursor, Qt.SizeFDiagCursor, Qt.SizeVerCursor, Qt.SizeBDiagCursor]
                            [(direction % 4 + 4) % 4]
                    }

                    function updateDrag(point) {
                        dragPoint = point
                        // Compensate for camera motion so the grabbed point stays under the cursor.
                        const rawDx = point.x - pressPoint.x + (pressOffset.x - root.offsetX)
                        const rawDy = point.y - pressPoint.y + (pressOffset.y - root.offsetY)
                        root.dropFolderId = root.dropFolderAt(point)
                        const snapped = root.snapActiveMove(rawDx / root.zoom, rawDy / root.zoom)
                        root.cardDragDelta = Qt.point(snapped.dx * root.zoom, snapped.dy * root.zoom)
                    }

                    function cancelGesture() {
                        if (resizing)
                            root.resizeTarget = null
                        if (dragging)
                            viewport.cardMoveArea = null
                        root.cardDragDelta = Qt.point(0, 0)
                        root.dropFolderId = ""
                        root.endGuideSession()
                        root.editingPointer = false
                    }

                    onPressed: mouse => {
                        root.finishTextEditing()
                        root.finishWebEditing()
                        if (!root.finishMarkdownEditing())
                            return
                        if (resizing || dragging)
                            return
                        pressedTwice = false
                        const wasSelected = cardItem.selected
                        root.focusEditor()
                        if (mouse.button === Qt.LeftButton) {
                            zoomAnimation.stop()
                            root.editingPointer = true
                        }
                        togglePress = mouse.button === Qt.LeftButton && root.isSelectionToggle(mouse.modifiers)
                        selectedAtPress = wasSelected
                        if (togglePress)
                            root.addToSelection(cardItem.modelData.id)
                        else if (!wasSelected)
                            root.selectedIds = new Set([cardItem.modelData.id])
                        pressPoint = mapToItem(viewport, mouse.x, mouse.y)
                        pressOffset = Qt.point(root.offsetX, root.offsetY)
                        pressedPlay = mouse.button === Qt.LeftButton && !togglePress && isPlayButtonAt(mouse.x, mouse.y)
                        // A toggling press never resizes: it only selects, or drags the selection.
                        if (mouse.button !== Qt.LeftButton || pressedPlay || !wasSelected || togglePress)
                            return

                        resizeEdge = edgeAt(mouse.x, mouse.y)
                        if (resizeEdge.x || resizeEdge.y) {
                            const card = cardItem.modelData
                            resizeHoverExpansion = cardItem.hoverExpansion
                            resizeStartSize = Qt.size(width / root.zoom, height / root.zoom)
                            resizePoint = pressPoint
                            resizeFromCenter = !!(mouse.modifiers & Qt.AltModifier)
                            resizeGeometry = Qt.rect(card.position.x, card.position.y, card.size.width, card.size.height)
                            root.snapBypassHeld = !!(mouse.modifiers & Qt.ControlModifier)
                            root.selectedIds = new Set([card.id])
                            root.beginGuideSession(new Set([card.id]))
                            root.resizeTarget = moveArea
                        }
                    }
                    onPositionChanged: mouse => {
                        if (root.markdownEditor || !root.editingPointer || !(pressedButtons & Qt.LeftButton))
                            return
                        const point = mapToItem(viewport, mouse.x, mouse.y)
                        root.snapBypassHeld = !!(mouse.modifiers & Qt.ControlModifier)
                        if (resizing) {
                            resizePoint = point
                            resizeFromCenter = !!(mouse.modifiers & Qt.AltModifier)
                            updateResize()
                            return
                        }
                        const dx = point.x - pressPoint.x
                        const dy = point.y - pressPoint.y
                        if (!dragging) {
                            if (Math.hypot(dx, dy) < Qt.styleHints.startDragDistance)
                                return
                            root.guideMoveStartBounds = root.selectionVisibleBounds()
                            root.beginGuideSession(root.selectedIds)
                            viewport.cardMoveArea = moveArea
                        }
                        updateDrag(point)
                    }
                    onReleased: mouse => {
                        if (root.markdownEditor)
                            return
                        if (mouse.button === Qt.RightButton) {
                            if (!resizing)
                                cardMenu.openForSelection(mapToItem(viewport, mouse.x, mouse.y))
                            return
                        }
                        if (!root.editingPointer)
                            return
                        if (resizing) {
                            resizePoint = mapToItem(viewport, mouse.x, mouse.y)
                            resizeFromCenter = !!(mouse.modifiers & Qt.AltModifier)
                            root.snapBypassHeld = !!(mouse.modifiers & Qt.ControlModifier)
                            updateResize()
                            root.finishCardResize(cardItem.modelData, geometryPreview)
                            return
                        }
                        if (dragging) {
                            root.snapBypassHeld = !!(mouse.modifiers & Qt.ControlModifier)
                            updateDrag(mapToItem(viewport, mouse.x, mouse.y))
                            root.finishCardMove()
                            return
                        }
                        root.editingPointer = false
                        if (togglePress) {
                            // A click on a card that was already selected takes it out.
                            if (selectedAtPress)
                                root.removeFromSelection(cardItem.modelData.id)
                        } else if (pressedPlay && isPlayButtonAt(mouse.x, mouse.y)) {
                            playClickedAt = Date.now()
                            root.playInlineVideo(cardItem)
                        } else if (cardItem.folderCard && mouse.y < folder.item.labelTop) {
                            // A double click opens the folder once.
                            if (pressedTwice || !contains(Qt.point(mouse.x, mouse.y)))
                                return
                            if (cardItem.folderOpen)
                                root.selectedIds = new Set()
                            else
                                root.toggleFolder(cardItem.modelData.id)
                        } else {
                            root.selectedIds = new Set([cardItem.modelData.id])
                        }
                    }
                    onEnabledChanged: if (!enabled && dragging) cancelGesture()
                    onCanceled: cancelGesture()
                    onDoubleClicked: mouse => {
                        const edge = edgeAt(mouse.x, mouse.y)
                        // Toggling twice quickly is two toggles, never an open.
                        if (root.isSelectionToggle(mouse.modifiers))
                            return
                        if (mouse.button !== Qt.LeftButton || edge.x || edge.y) {
                            mouse.accepted = false
                        } else if (cardItem.folderCard) {
                            pressedTwice = true
                            if (mouse.y >= folder.item.labelTop) {
                                root.editingPointer = false
                                root.renameFolder(cardItem.modelData.id)
                            }
                        } else if (cardItem.videoCard && (isPlayButtonAt(mouse.x, mouse.y)
                            || Date.now() - playClickedAt < Qt.styleHints.mouseDoubleClickInterval)) {
                            // The play button only plays in place; the rest of the card opens the viewer.
                            pressedTwice = true
                        } else {
                            root.activateCard(cardItem.modelData, Qt.point(mouse.x, mouse.y), true)
                        }
                    }
                }

                // Controls for the video playing inline, at screen size whatever the zoom.
                // Cards too small on screen play without them.
                Loader {
                    id: inlineVideoControls
                    anchors.horizontalCenter: moveArea.horizontalCenter
                    anchors.bottom: moveArea.bottom
                    anchors.bottomMargin: 10
                    width: Math.max(0, Math.min(560, moveArea.width - 20))
                    active: cardItem.inlineVideo && moveArea.width >= 200 && moveArea.height >= 100
                    visible: !cardItem.mediaFlight && !cardItem.inMediaViewer
                    enabled: root.inputEnabled && !cardItem.departing

                    sourceComponent: VideoControls {
                        player: inlineVideoPlayer
                        audio: inlineVideoAudio
                        expandable: true
                        shown: !playing || scrubbing || draggingVolume || hovered || hasFocus
                            || moveArea.containsMouse
                        onExpandRequested: root.openMediaViewer(cardItem.modelData)
                    }
                }

                Loader {
                    id: inlineWeb
                    z: enabled ? 1 : -1
                    width: moveArea.geometryPreview.width / cardItem.contentScale
                    height: moveArea.geometryPreview.height / cardItem.contentScale
                    scale: cardItem.contentZoom
                    transformOrigin: Item.TopLeft
                    clip: true
                    active: cardItem.webCard && !root.snapshotMode && !!cardItem.modelData.webUrl
                        && root.loadedWebCardIds.has(cardItem.modelData.id)
                    enabled: cardItem.interactiveWeb && root.inputEnabled
                    visible: active
                    onLoaded: {
                        if (cardItem.pendingWebInteract) {
                            cardItem.pendingWebInteract = false
                            Qt.callLater(() => cardItem.interactWeb())
                        }
                    }
                    onActiveChanged: if (!active) cardItem.pendingWebInteract = false

                    sourceComponent: CanvasWebCard {
                        storedUrl: cardItem.modelData.webUrl || ""
                        storedTitle: cardItem.modelData.title || ""
                        storedMagnification: cardItem.modelData.magnification ?? 1.0
                        storedScrollX: cardItem.modelData.scrollOffset?.x ?? 0
                        storedScrollY: cardItem.modelData.scrollOffset?.y ?? 0
                        interactive: cardItem.interactiveWeb
                        inputEnabled: root.inputEnabled
                        canvasZoom: cardItem.contentZoom
                        cornerRadius: cardBackground.radius
                        contentInset: cardItem.contentInset
                        cardBackgroundColor: colors.base
                        accentColor: colors.highlight
                        previewEnabled: root.isCurrentTab && root.visible && cardItem.inViewport
                        onPreviewCaptured: (image, pixelWidth, pixelHeight) =>
                            root.saveWebPreview(cardItem.modelData.id, image, pixelWidth, pixelHeight)
                    }
                }

                // A Markdown card shows a capture of its note, drawn by the same editor at the power-of-two
                // scale that keeps it sharp on screen. The editor loads to take a capture, while editing,
                // and for cards too large to capture; captures cover it until its text and media have drawn.
                Item {
                    id: markdownCapture
                    anchors.fill: parent
                    // Above the live note, which rises to 1 while edited, so it can cover the note while it
                    // loads; below the card border, which rises to 2. It takes no input, so clicks reach the editor.
                    z: cardItem.editingMarkdown ? 1.5 : 0
                    readonly property bool usedByCard: cardItem.markdownCard && !root.snapshotMode
                    readonly property bool editing: cardItem.editingMarkdown || cardItem.forceLoadEditor
                    readonly property real logicalWidth: inlineMarkdown.width
                    readonly property real logicalHeight: inlineMarkdown.height
                    readonly property real maxScale: 2048 / Math.max(1, logicalWidth, logicalHeight)
                    // Captures are never shown below their own resolution after a cold-start load.
                    readonly property real neededScale: cardItem.contentZoom * Screen.devicePixelRatio
                    readonly property real rasterScale: Math.min(maxScale,
                        Math.pow(2, Math.ceil(Math.log2(Math.max(1 / 16, neededScale)))))
                    // Past the largest capture the card shows its note live, until it shrinks well below it.
                    readonly property bool oversize: neededScale > maxScale * (live && !editing ? 0.8 : 1)
                    readonly property bool liveWanted: usedByCard && (editing || (cardItem.inViewport && oversize))
                    property bool live: false
                    property bool pendingExit: false
                    property bool capturing: false
                    property double captureDeadline: 0
                    property var capture: null
                    property var previousCapture: null
                    property string failedKey: ""
                    // Set when the note itself could not be opened, so the card says so instead of staying blank.
                    property string missingKey: ""
                    property int noteRevision: 0
                    // Bumped to retake a capture that was taken before its media had loaded.
                    property int mediaRevision: 0
                    property int provisionalRetries: 0
                    // The loaded note has drawn its text and media, so it can replace the capture.
                    property bool liveSettled: false
                    property double settleDeadline: 0
                    property int settleChecks: 0
                    readonly property bool loaderReady: inlineMarkdown.status === Loader.Ready && inlineMarkdown.noteLoaded
                    readonly property bool awaitingSettle: usedByCard && loaderReady && !liveSettled
                    readonly property string key: usedByCard ? JSON.stringify([
                        cardItem.referenceUrl, noteRevision, mediaRevision,
                        Math.round(logicalWidth), Math.round(logicalHeight),
                        cardItem.appearance.fontSizePoints, MarkdownEditorSettings.textScale,
                        colors.text.toString(), colors.base.toString(), cardItem.modelData.scrollAnchor ?? null
                    ]) : ""
                    readonly property bool hasCapture: !!capture?.result && capture.url === cardItem.referenceUrl
                    // Taken when its media had not loaded in time: shown, but retaken once the media is ready.
                    readonly property bool provisional: hasCapture && !!capture.provisional
                    readonly property bool adequate: failedKey === key
                        || (!!capture && capture.key === key && capture.scale >= rasterScale * 0.999)
                    readonly property bool wantsCapture: usedByCard && !adequate && !live && !capturing
                        && !inlineMarkdown.noteDownloading
                        && !!cardItem.referenceUrl && cardItem.inViewport && root.zoomSettled
                        && cardItem.width >= 12 && cardItem.height >= 12
                        && root.markdownCaptureCount < root.maxMarkdownCaptures
                    readonly property bool shown: hasCapture && !(live && liveSettled)
                    // The live note stays loaded until a capture has fully faded in over it.
                    readonly property bool fadingIn: shown && opacity < 1
                    // The live note shows while live or fading out, and while loading for a first capture.
                    // Captures are transparent, so a note still laying out stays hidden under one rather than
                    // showing through it at a different layout.
                    readonly property bool liveVisible: hasCapture
                        ? liveSettled && (live || fadingIn)
                        : live || capturing
                    opacity: shown ? 1 : 0
                    visible: opacity > 0
                    Behavior on opacity {
                        NumberAnimation { duration: 140; easing.type: Easing.InOutQuad }
                    }
                    layer.enabled: visible && cardBackground.radius > 0 && GraphicsInfo.api !== GraphicsInfo.Software
                    layer.effect: MultiEffect {
                        autoPaddingEnabled: false
                        maskEnabled: true
                        maskSource: markdownCaptureMask
                        maskThresholdMin: 0.5
                        maskSpreadAtMin: 1
                    }

                    function updateLive() {
                        if (liveWanted) {
                            pendingExit = false
                            if (!live && (editing || root.zoomSettled))
                                live = true
                        } else if (live && !pendingExit) {
                            // Capture the note as it is before unloading it, so nothing changes on screen.
                            if (loaderReady && (!adequate || provisional)) {
                                pendingExit = true
                                startCapture(true)
                            } else {
                                live = false
                            }
                        }
                    }

                    function startCapture(force) {
                        if (capturing || (!force && root.markdownCaptureCount >= root.maxMarkdownCaptures))
                            return
                        capturing = true
                        root.markdownCaptureCount++
                        captureDeadline = Date.now() + 4000
                        captureTimer.restart()
                    }

                    function finishCapture(next, failed) {
                        captureTimer.stop()
                        if (failed) {
                            failedKey = failed
                        } else if (next) {
                            if (!next.provisional)
                                provisionalRetries = 0
                            setCapture(next)
                        }
                        capturing = false
                        root.markdownCaptureCount--
                        if (pendingExit) {
                            pendingExit = false
                            live = liveWanted
                        }
                    }

                    // A sharper capture of the same note fades in over the one it replaces.
                    function setCapture(next) {
                        const crossfade = shown && hasCapture && capture.url === next.url
                        previousCapture = crossfade ? capture : null
                        capture = next
                        failedKey = ""
                        if (crossfade) {
                            frontImage.opacity = 0
                            frontFade.restart()
                        } else {
                            frontFade.stop()
                            frontImage.opacity = 1
                        }
                    }

                    function grab() {
                        // A note still downloading from the cloud is captured once it has.
                        if (inlineMarkdown.noteDownloading) {
                            finishCapture(null, "")
                            return
                        }
                        // A note that fails to load is not retried until it or the card changes.
                        if (inlineMarkdown.status === Loader.Error
                            || (inlineMarkdown.status === Loader.Ready && !inlineMarkdown.noteLoaded)) {
                            missingKey = key
                            finishCapture(null, key)
                            return
                        }
                        const timedOut = Date.now() > captureDeadline
                        if (!loaderReady) {
                            if (timedOut)
                                finishCapture(null, key)
                            return
                        }
                        const editor = inlineMarkdown.item
                        const ready = editor.snapshotReady()
                        if (!ready && !timedOut)
                            return
                        captureTimer.stop()
                        // Media still loading when time runs out, for example a video downloading from
                        // iCloud, is retaken once it is local instead of keeping the half-drawn note.
                        const waitingFiles = ready ? [] : editor.snapshotPendingMedia()
                            .filter(file => CloudFiles.isPlaceholder(file) || CloudFiles.isDownloading(file))
                        const next = { key, url: cardItem.referenceUrl, width: logicalWidth, height: logicalHeight,
                            scale: rasterScale, provisional: !ready, waitingFiles,
                            diskRevision: noteWatcher.fileUrl ? noteWatcher.currentRevision() : "" }
                        const started = inlineMarkdown.grabToImage(result => {
                            if (markdownCapture.capturing)
                                markdownCapture.finishCapture(Object.assign(next, { result }))
                        }, Qt.size(Math.max(1, Math.ceil(next.width * next.scale)),
                            Math.max(1, Math.ceil(next.height * next.scale))))
                        if (!started)
                            finishCapture(null, key)
                    }

                    // Offscreen cards keep a small copy of a sharp capture, made from the capture itself.
                    readonly property real restingScale: Math.min(1, maxScale)
                    function downsample() {
                        const current = capture
                        const scale = restingScale
                        frontImage.grabToImage(result => {
                            if (markdownCapture.capture === current)
                                markdownCapture.capture = Object.assign({}, current, { result, scale })
                        }, Qt.size(Math.max(1, Math.ceil(current.width * scale)),
                            Math.max(1, Math.ceil(current.height * scale))))
                    }

                    onLiveWantedChanged: updateLive()
                    onLoaderReadyChanged: if (!loaderReady) liveSettled = false
                    onAwaitingSettleChanged: {
                        if (awaitingSettle) {
                            settleDeadline = Date.now() + 3000
                            settleChecks = 0
                        }
                    }
                    onWantsCaptureChanged: if (wantsCapture) startCapture(false)
                    Component.onCompleted: {
                        updateLive()
                        if (wantsCapture)
                            startCapture(false)
                    }
                    Component.onDestruction: if (capturing) root.markdownCaptureCount--
                    Connections {
                        target: root
                        enabled: markdownCapture.usedByCard
                        function onZoomSettledChanged() {
                            markdownCapture.updateLive()
                        }
                        function onMarkdownSaved(url) {
                            if (url === cardItem.referenceUrl)
                                markdownCapture.noteRevision++
                        }
                    }
                    // Edits made elsewhere, in a note tab, another app or on another device, retake the capture.
                    DocumentWatcher {
                        id: noteWatcher
                        fileUrl: markdownCapture.usedByCard && cardItem.inViewport ? cardItem.referenceUrl : ""
                        onRevisionChanged: markdownCapture.checkDiskRevision()
                    }
                    function checkDiskRevision() {
                        const current = noteWatcher.revision
                        if (!hasCapture || !noteWatcher.fileUrl || !current)
                            return
                        if (!capture.diskRevision) {
                            capture.diskRevision = current
                        } else if (capture.diskRevision !== current
                            && !CloudFiles.isPlaceholder(cardItem.referenceUrl)) {
                            noteRevision++
                        }
                    }
                    Connections {
                        target: markdownCapture.provisional && markdownCapture.capture.waitingFiles.length > 0
                            ? CloudFiles : null
                        function onFileDownloaded(file, ok) {
                            if (ok && markdownCapture.capture.waitingFiles.some(waiting => !CloudFiles.isPlaceholder(waiting)))
                                markdownCapture.mediaRevision++
                        }
                    }
                    // Media that was slow without downloading, such as a long video poster, gets a few more tries.
                    Timer {
                        interval: 2000 * (markdownCapture.provisionalRetries + 1)
                        running: markdownCapture.provisional && markdownCapture.capture.waitingFiles.length === 0
                            && markdownCapture.provisionalRetries < 3 && !markdownCapture.capturing
                        onTriggered: {
                            markdownCapture.provisionalRetries++
                            markdownCapture.mediaRevision++
                        }
                    }
                    Timer {
                        interval: 50
                        repeat: true
                        running: markdownCapture.awaitingSettle
                        // Two ready checks in a row give decoded media a frame to reach the screen.
                        onTriggered: {
                            const capture = markdownCapture
                            capture.settleChecks = inlineMarkdown.item?.snapshotReady() ? capture.settleChecks + 1 : 0
                            if (capture.settleChecks >= 2 || Date.now() > capture.settleDeadline)
                                capture.liveSettled = true
                        }
                    }
                    Timer {
                        id: captureTimer
                        interval: 50
                        repeat: true
                        onTriggered: markdownCapture.grab()
                    }
                    Timer {
                        interval: 3000
                        running: markdownCapture.usedByCard && !cardItem.inViewport && markdownCapture.hasCapture
                            && !markdownCapture.live && !markdownCapture.capturing && markdownCapture.visible
                            && markdownCapture.capture.scale > markdownCapture.restingScale
                        onTriggered: markdownCapture.downsample()
                    }

                    Image {
                        width: (markdownCapture.previousCapture?.width ?? 0) * cardItem.contentZoom
                        height: (markdownCapture.previousCapture?.height ?? 0) * cardItem.contentZoom
                        visible: !!markdownCapture.previousCapture
                        source: markdownCapture.previousCapture?.result?.url ?? ""
                        cache: false
                        mipmap: true
                        smooth: true
                    }

                    Image {
                        id: frontImage
                        width: (markdownCapture.capture?.width ?? 0) * cardItem.contentZoom
                        height: (markdownCapture.capture?.height ?? 0) * cardItem.contentZoom
                        // Stays loaded while hidden, so the capture reappears without a blank frame.
                        source: markdownCapture.capture?.result?.url ?? ""
                        cache: false
                        mipmap: true
                        smooth: true

                        NumberAnimation on opacity {
                            id: frontFade
                            running: false
                            from: 0
                            to: 1
                            duration: 140
                            easing.type: Easing.InOutQuad
                            onFinished: markdownCapture.previousCapture = null
                        }
                    }
                }

                Item {
                    id: markdownCaptureMask
                    anchors.fill: markdownCapture
                    visible: false
                    layer.enabled: markdownCapture.layer.enabled

                    Rectangle {
                        anchors.fill: parent
                        anchors.margins: cardItem.contentInset
                        radius: Math.max(0, cardBackground.radius - cardItem.contentInset)
                        antialiasing: true
                    }
                }

                Item {
                    id: inlineMarkdownClip
                    anchors.fill: parent
                    z: inlineMarkdown.enabled ? 1 : -1
                    visible: inlineMarkdown.active && (cardItem.textCard || inlineMarkdown.enabled
                        || inlineMarkdown.readableSize || markdownCapture.usedByCard)
                    // Loading only to be captured, the note stays hidden under the card's current capture.
                    opacity: !markdownCapture.usedByCard || markdownCapture.liveVisible ? 1 : 0
                    clip: true
                    layer.enabled: visible && cardBackground.radius > 0 && GraphicsInfo.api !== GraphicsInfo.Software
                    layer.textureSize: root.snapshotTextureSize(width, height)
                    layer.effect: MultiEffect {
                        autoPaddingEnabled: false
                        maskEnabled: true
                        maskSource: inlineMarkdownMask
                        maskThresholdMin: 0.5
                        maskSpreadAtMin: 1
                    }

                    Loader {
                        id: inlineMarkdown
                        property bool noteLoaded: false
                        // The note is downloading from the cloud and loads once it is local.
                        property bool noteDownloading: false
                        readonly property real snapshotScale: root.snapshotMode ? root.snapshotPixelScale : 1
                        readonly property bool readableSize: cardItem.width * snapshotScale >= 42
                            && cardItem.height * snapshotScale >= 22
                        width: moveArea.geometryPreview.width / cardItem.contentScale
                        height: moveArea.geometryPreview.height / cardItem.contentScale
                        scale: cardItem.contentZoom
                        transformOrigin: Item.TopLeft
                        clip: true
                        active: cardItem.textCard
                            ? (cardItem.forceLoadEditor || cardItem.editingText
                                || (root.snapshotMode ? readableSize : (cardItem.inViewport || cardItem.hasEnteredViewport)))
                            : (cardItem.markdownCard
                                && (cardItem.forceLoadEditor || cardItem.editingMarkdown
                                    || (root.snapshotMode ? readableSize
                                        : (markdownCapture.live || markdownCapture.capturing
                                            || markdownCapture.fadingIn))))
                        asynchronous: root.snapshotMode
                            || (!cardItem.forceLoadEditor && !cardItem.editingMarkdown && !cardItem.editingText)
                        enabled: cardItem.editingMarkdown || (cardItem.editingText && root.inputEnabled)

                        function loadNote(silent, reuseLayout) {
                            // Reading a note that is still in the cloud would freeze the app until it downloads.
                            noteDownloading = !!cardItem.referenceUrl && !CloudFiles.ensureLocal(cardItem.referenceUrl)
                            noteLoaded = !noteDownloading && !!cardItem.referenceUrl
                                && item.loadFile(cardItem.referenceUrl, silent, reuseLayout)
                            return noteLoaded
                        }

                        Connections {
                            target: inlineMarkdown.noteDownloading ? CloudFiles : null
                            function onFileDownloaded(file, ok) {
                                if (file !== cardItem.referenceUrl)
                                    return
                                inlineMarkdown.noteDownloading = false
                                if (!ok) {
                                    markdownCapture.missingKey = markdownCapture.key
                                    markdownCapture.failedKey = markdownCapture.key
                                    return
                                }
                                if (inlineMarkdown.item)
                                    inlineMarkdown.loadNote(true)
                                markdownCapture.noteRevision++
                            }
                        }

                        onLoaded: {
                            if (cardItem.textCard) {
                                item.restoreCanvasText()
                                item.refreshMarkdown()
                            } else {
                                loadNote(true)
                            }
                        }
                        Connections {
                            target: cardItem
                            function onReferenceUrlChanged() {
                                if (cardItem.markdownCard && inlineMarkdown.item && !cardItem.editingMarkdown)
                                    inlineMarkdown.loadNote(true)
                            }
                        }
                        Connections {
                            target: root
                            enabled: cardItem.markdownCard && inlineMarkdown.item !== null && !cardItem.editingMarkdown
                            function onMarkdownSaved(url) {
                                if (url === cardItem.referenceUrl)
                                    inlineMarkdown.loadNote(true)
                            }
                        }

                        sourceComponent: NoteTabView {
                            id: inlineEditor
                            embeddedInCanvas: true
                            canvasTextObject: cardItem.textCard
                            canvasTextSource: cardItem.textCard ? cardItem.modelData.text || "" : ""
                            canvasTextAlignment: cardItem.textAlignment
                            canvasTextColor: cardItem.textColor
                            canvasTextBaseColor: cardItem.textBaseColor
                            baseFontSize: !cardItem.textCard ? (cardItem.appearance.fontSizePoints ?? 9.75) : cardItem.fontSizePoints
                            customCanvasFontSize: cardItem.markdownCard && cardItem.appearance.fontSizePoints !== null
                            canvasPreview: !cardItem.editingMarkdown && !cardItem.editingText
                            canvasScrollAnchor: cardItem.markdownCard ? (cardItem.modelData.scrollAnchor ?? null) : null
                            allowRemoteMedia: !root.snapshotMode
                            visible: cardItem.textCard || inlineMarkdown.noteLoaded
                            devicePixelRatio: root.snapshotMode
                                ? Math.min(Screen.devicePixelRatio, Math.max(0.25, root.snapshotPixelScale * cardItem.contentScale))
                                : Screen.devicePixelRatio
                            workspaceDirectory: root.workspaceDirectory
                            isCurrentTab: root.isCurrentTab && !canvasPreview
                            windowActive: root.Window.window?.active === true
                            modalBlocked: root.modalBlocked
                            bottomControlsSuppressed: root.bottomControlsSuppressed
                            linkModifierHeld: root.linkModifierHeld
                            tooltipHost: root.tooltipHost
                            externalMediaViewer: viewer
                            onFileError: (heading, message) => root.fileError(heading, message)
                            onToastRequested: (heading, message, isError) => root.toastRequested(heading, message, isError)
                            onActionToastRequested: (heading, message, actionLabel, onConfirm, onDismiss, iconName) =>
                                root.actionToastRequested(heading, message, actionLabel, onConfirm, onDismiss, iconName)
                            onActionPromptConfirmRequested: root.actionPromptConfirmRequested()
                            onActionPromptDismissRequested: root.actionPromptDismissRequested()
                            onInlineNoteSaved: url => root.markdownSaved(url)
                            onNoteLinkRequested: url => {
                                if (cardItem.editingText)
                                    root.finishTextEditing()
                                if (root.finishMarkdownEditing())
                                    root.fileRequested(url)
                            }
                            onModifiedChanged: root.updateModified()
                            onCanvasTextHasFocusChanged: {
                                if (cardItem.editingText && !canvasTextHasFocus)
                                    Qt.callLater(root.finishUnfocusedTextEditing)
                            }
                            onEditingFinished: discard => {
                                if (cardItem.editingText)
                                    root.finishTextEditing(discard)
                                if (root.finishMarkdownEditing())
                                    root.focusEditor()
                            }

                            CanvasZoomWheel {
                                parent: inlineEditor.scrollViewport
                                acceptedModifiers: Qt.ControlModifier
                            }

                            CanvasZoomWheel {
                                parent: inlineEditor.scrollViewport
                                acceptedModifiers: Qt.MetaModifier
                            }
                        }
                    }
                }

                Item {
                    id: inlineMarkdownMask
                    anchors.fill: inlineMarkdownClip
                    visible: false
                    layer.enabled: inlineMarkdownClip.layer.enabled
                    layer.textureSize: root.snapshotTextureSize(width, height)

                    Rectangle {
                        anchors.fill: parent
                        anchors.margins: cardItem.contentInset
                        radius: Math.max(0, cardBackground.radius - cardItem.contentInset)
                        antialiasing: true
                    }
                }

                Text {
                    anchors.fill: parent
                    anchors.margins: cardItem.textInset
                    visible: cardItem.textCard && (!inlineMarkdown.active || inlineMarkdown.status !== Loader.Ready)
                    text: visible ? (cardItem.modelData.plainText ?? cardItem.modelData.text ?? "") : ""
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    clip: true
                    color: cardItem.textColor
                    horizontalAlignment: cardItem.textAlignment
                    font.pointSize: Math.max(1, cardItem.fontSizePoints * cardItem.contentZoom)
                }
            }
        }

        Item {
            id: folderFlightLayer
            anchors.fill: parent
            z: 1
        }

        Component {
            id: flightComponent

            CanvasFolderFlight {
                id: flight
                offset: Qt.point(root.offsetX, root.offsetY)
                zoom: root.zoom
                mediaStore: root.mediaStore
                linkThumbnails: root.linkThumbnailStore
                mediaFreshnessKey: card => root.mediaFreshnessKey(card)
                noteExcerpt: reference => file.noteExcerpt(reference)
                onLaunch: if (!entering) root.setFlightPhase(card.id, "leaving")
                onFinished: root.finishFlight(flight)
            }
        }

        Item {
            id: folderInputLayer
            anchors.fill: parent
            z: 1
        }

        CanvasGuidelinesOverlay {
            id: guidelinesOverlay
            anchors.fill: parent
            z: 2
            offsetX: root.camera.offsetX
            offsetY: root.camera.offsetY
            zoom: root.camera.zoom
            alignmentGuides: root.activeAlignmentGuides
            spacingGuides: root.activeSpacingGuides
            targetRect: root.activeGuideTargetRect
        }

        CanvasHoverLabel {
            id: hoverFileDetails
            z: 3
            card: viewport.hoveredCard
            active: !root.snapshotMode && card !== null && card.showsHoverLabel
            viewportWidth: viewport.width
            viewportHeight: viewport.height
        }

        // Subtle drop preview card while dragging web media over the canvas.
        Rectangle {
            id: canvasDropPreview
            visible: canvasWebMediaDropArea.dragActive && root.acceptsWebMediaDrop
            z: 3
            x: canvasWebMediaDropArea.dragPosition.x
            y: canvasWebMediaDropArea.dragPosition.y
            width: Math.max(48, 280 * root.insertionScale * root.zoom)
            height: Math.max(36, 170 * root.insertionScale * root.zoom)
            radius: AppearanceSettings.canvasCornerRadius / 100 * Math.min(width, height)
            antialiasing: true
            color: Qt.alpha(colors.highlight, 0.12)
            border.width: 2
            border.color: Qt.alpha(colors.highlight, 0.72)

            ColumnLayout {
                anchors.centerIn: parent
                width: Math.max(0, parent.width - 20)
                visible: parent.width >= 96 && parent.height >= 56
                spacing: 6

                FileKindIcon {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.preferredWidth: 20
                    Layout.preferredHeight: 20
                    kind: "image"
                    foreground: colors.windowText
                }

                Label {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: qsTr("Drop to add media")
                    textFormat: Text.PlainText
                    font.pixelSize: 12
                    color: Qt.alpha(colors.windowText, 0.8)
                    elide: Text.ElideRight
                }
            }
        }

        // Loading placeholder cards pinned at exact drop coordinates on the canvas.
        Repeater {
            id: canvasPendingMediaRepeater
            model: root.pendingWebMediaJobs.length

            Rectangle {
                id: pendingCard
                required property int index
                readonly property var job: root.pendingWebMediaJobs[index] || null
                readonly property bool isDark: colors.base.hslLightness < 0.5
                readonly property real progressFraction: (job && job.total > 0)
                    ? Math.max(0, Math.min(1, job.received / job.total)) : -1

                visible: job !== null
                z: 4
                x: job ? root.camera.offsetX + job.canvasX * root.camera.zoom : 0
                y: job ? root.camera.offsetY + job.canvasY * root.camera.zoom : 0
                width: Math.max(24, 280 * (job?.canvasScale ?? 1) * root.camera.zoom)
                height: Math.max(18, 170 * (job?.canvasScale ?? 1) * root.camera.zoom)
                radius: AppearanceSettings.canvasCornerRadius / 100 * Math.min(width, height)
                antialiasing: true
                color: isDark
                    ? Qt.rgba(0.15, 0.16, 0.18, 0.90)
                    : Qt.rgba(0.975, 0.98, 0.99, 0.94)
                border.width: 1
                border.color: Qt.alpha(colors.windowText, isDark ? 0.20 : 0.14)
                clip: true

                ColumnLayout {
                    anchors.centerIn: parent
                    width: Math.max(0, parent.width - 28)
                    visible: parent.width >= 90 && parent.height >= 56
                    spacing: 8

                    FileKindIcon {
                        Layout.alignment: Qt.AlignHCenter
                        Layout.preferredWidth: 20
                        Layout.preferredHeight: 20
                        kind: (pendingCard.job && pendingCard.job.isVideo) ? "video" : "image"
                        foreground: colors.windowText
                    }

                    Label {
                        Layout.fillWidth: true
                        horizontalAlignment: Text.AlignHCenter
                        text: pendingCard.job
                            ? qsTr("Downloading %1…").arg(pendingCard.job.label)
                            : qsTr("Downloading media…")
                        textFormat: Text.PlainText
                        font.pixelSize: 12
                        color: colors.windowText
                        elide: Text.ElideMiddle
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.maximumWidth: 180
                        Layout.alignment: Qt.AlignHCenter
                        Layout.preferredHeight: 4
                        radius: 2
                        clip: true
                        color: Qt.alpha(colors.windowText, pendingCard.isDark ? 0.16 : 0.10)

                        Rectangle {
                            id: canvasProgressFill
                            height: parent.height
                            radius: parent.radius
                            color: colors.highlight
                            width: pendingCard.progressFraction >= 0
                                ? Math.max(6, parent.width * pendingCard.progressFraction)
                                : parent.width * 0.36
                            x: pendingCard.progressFraction >= 0 ? 0 : indeterminatePos

                            property real indeterminatePos: 0
                            SequentialAnimation on indeterminatePos {
                                running: pendingCard.visible && pendingCard.progressFraction < 0
                                loops: Animation.Infinite
                                NumberAnimation {
                                    from: -canvasProgressFill.width
                                    to: canvasProgressFill.parent ? canvasProgressFill.parent.width : 180
                                    duration: 1100
                                    easing.type: Easing.InOutQuad
                                }
                            }
                        }
                    }

                    Label {
                        Layout.fillWidth: true
                        visible: pendingCard.progressFraction >= 0
                        horizontalAlignment: Text.AlignHCenter
                        text: Math.round(Math.max(0, pendingCard.progressFraction) * 100) + "%"
                        textFormat: Text.PlainText
                        font.pixelSize: 11
                        color: Qt.alpha(colors.windowText, 0.62)
                    }
                }
            }
        }

        // Shows the grab cursor over everything (cards included) while space-to-pan is armed or a
        // pan is in progress. It accepts no buttons, so presses still reach panArea underneath.
        MouseArea {
            anchors.fill: parent
            z: 6
            visible: root.spaceHeld || panArea.panning
            acceptedButtons: Qt.NoButton
            cursorShape: panArea.panning ? Qt.ClosedHandCursor : Qt.OpenHandCursor
        }

        HoverHandler {
            id: viewportPointerHover
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        }

        WebMediaDropArea {
            id: canvasWebMediaDropArea
            anchors.fill: parent
            z: 5
            active: root.acceptsWebMediaDrop && root.visible
            onMediaDropped: function(x, y, html, urls, text, directPayloadId, directMimeType) {
                root.handleCanvasWebMediaDropped(x, y, html, urls, text, directPayloadId, directMimeType)
            }
            onDownloadProgress: function(jobId, received, total) {
                root.updateCanvasWebMediaProgress(jobId, received, total)
            }
            onDownloadFinished: function(jobId, tempPath, finalUrl, contentDisposition, contentType) {
                const job = root.findCanvasWebMediaJob(jobId)
                if (!job)
                    return
                const result = webMediaStore.finalizeDownloadedFile(
                    tempPath, job.targetRoot, finalUrl, contentDisposition, contentType,
                    job.alt || "", file.fileDirectory(), root.workspaceDirectory)
                root.finishCanvasWebMediaResult(jobId, result, true)
            }
            onDownloadFailed: function(jobId, errorMessage, httpStatus) {
                const allowFallback = (httpStatus === 401 || httpStatus === 403 || httpStatus === 404 || httpStatus === 0)
                root.finishCanvasWebMediaResult(jobId, { ok: false, error: errorMessage }, allowFallback)
            }
        }

        CanvasTextToolbar {
            id: textToolbar
            z: 2
            card: (root.selectedCard?.kind === "text" || root.selectedCard?.kind === "markdown")
                ? cardItems.itemAt(root.cards.indexOf(root.selectedCard)) : null
            readonly property real cardTop: card ? card.y - card.height * (card.presentationScale - 1) / 2 : 0
            readonly property real cardBottom: card ? card.y + card.height * (1 + card.presentationScale) / 2 : 0

            // A missing Markdown file has no text to size, so hide the toolbar.
            visible: !!card && !card.fileMissing && (root.inputEnabled || colorDialogOpen)
                && (!root.markdownEditingId || card.editingMarkdown)
                && !root.editingPointer && !panArea.selecting && !panArea.panning
                && cardBottom > (card.markdownCard ? height + 16 : 0) && cardTop < viewport.height
                && card.x + card.width > 0 && card.x < viewport.width
            availableWidth: Math.max(0, viewport.width - 16)
            x: card ? Math.max(8, Math.min(card.x + (card.width - width) / 2, viewport.width - width - 8)) : 8
            y: card?.markdownCard
                ? Math.max(8, Math.min(cardTop - height - 8, viewport.height - height - 8))
                : (cardTop >= height + 16 ? cardTop - height - 8
                    : Math.max(8, Math.min(cardBottom + 8, viewport.height - height - 8)))
            tooltipHost: root.tooltipHost
            tooltipKey: "button:canvas-text:" + root.tabId
            onFormatRequested: action => root.formatTextCard(card, action)
            onAppearanceRequested: (key, value) => root.changeTextAppearance(card, key, value)
            onReturnFocusRequested: root.focusEditor()
            onActiveFocusChanged: if (!activeFocus) Qt.callLater(root.finishUnfocusedTextEditing)
        }

        CanvasWebToolbar {
            id: webToolbar
            z: 2
            card: root.webInteractiveCard
            readonly property real cardTop: card ? card.y - card.height * (card.presentationScale - 1) / 2 : 0
            readonly property real cardBottom: card ? card.y + card.height * (1 + card.presentationScale) / 2 : 0

            visible: !!card && root.inputEnabled && !root.editingPointer && !panArea.selecting && !panArea.panning
                && cardBottom > 0 && cardTop < viewport.height
                && card.x + card.width > 0 && card.x < viewport.width
            availableWidth: Math.max(0, viewport.width - 16)
            x: card ? Math.max(8, Math.min(card.x + (card.width - width) / 2, viewport.width - width - 8)) : 8
            y: cardTop >= height + 16 ? cardTop - height - 8
                : Math.max(8, Math.min(cardBottom + 8, viewport.height - height - 8))
            tooltipHost: root.tooltipHost
            tooltipKey: "button:canvas-web:" + root.tabId
            normalizeUrl: value => file.normalizeWebUrl(value)
            onDoneRequested: {
                root.finishWebEditing()
                root.focusEditor()
            }
            onOpenExternalRequested: url => Qt.openUrlExternally(url)
            onUrlInvalid: message => root.fileError(qsTr("Invalid URL"), message)
        }

        Rectangle {
            id: marquee
            visible: opacity > 0
            opacity: 0
            radius: 5
            color: Qt.alpha(border.color, 0.13)
            border.width: 1
            border.color: "#3b82f6"

            NumberAnimation {
                id: marqueeFade
                target: marquee
                property: "opacity"
                to: 0
                duration: 320
                easing.type: Easing.OutCubic
            }
        }
    }

    // The toolbar handles input above this area, including over cards behind it.
    MouseArea {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        height: root.topInset
        visible: height > 0
        hoverEnabled: true
        acceptedButtons: Qt.AllButtons
        onWheel: event => event.accepted = true
    }

    component CanvasZoomWheel: WheelHandler {
        target: null
        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        enabled: root.zoomEnabled && !panArea.pressed
        onWheel: event => root.zoomWithWheel(event, viewport.mapFromItem(parent, point.position))
    }

    component ZoomButton: ToolButton {
        id: button

        required property string shortcutSequence
        property bool showsPlus: false
        property bool canZoom: true
        readonly property bool visuallyPressed: down || shortcutPressTimer.running

        enabled: canZoom

        function flashPress() {
            if (enabled)
                shortcutPressTimer.restart()
        }

        Timer {
            id: shortcutPressTimer
            interval: 110
        }

        implicitWidth: 34
        implicitHeight: 34
        padding: 0
        focusPolicy: Qt.TabFocus
        hoverEnabled: true
        ButtonTooltip {
            anchorItem: button
            hoverHost: root.tooltipHost
            hoverSource: "tab"
            hoverKey: "button:canvas:" + root.tabId + (button.showsPlus ? ":zoom-in" : ":zoom-out")
            hovered: !!root.tooltipHost?.active && button.visible && button.enabled && button.hovered && !button.down
            text: button.Accessible.name
            shortcut: button.shortcutSequence
            aboveAnchor: true
        }

        background: null
        contentItem: Item {
            id: surface

            readonly property real cornerRadius: 10

            scale: button.visuallyPressed ? 0.92 : button.hovered && button.enabled ? 1.10 : 1
            Behavior on scale {
                NumberAnimation { duration: 150; easing.type: Easing.OutCubic }
            }

            CanvasGlassSurface {
                anchors.fill: parent
                backdropSource: button.visible ? viewport : null
                backdropRect: {
                    const w = (surface.width + 2 * blurPadding) * surface.scale
                    const h = (surface.height + 2 * blurPadding) * surface.scale
                    const x = zoomControls.x + button.x + button.width / 2 - viewport.x
                    const y = zoomControls.y + button.y + button.height / 2 - viewport.y
                    return Qt.rect(x - w / 2, y - h / 2, w, h)
                }
                cornerRadius: surface.cornerRadius
                nativeBlurActive: AppearanceSettings.translucent && zoomControls.shown && zoomControls.opacity > 0.15
                tint: Qt.rgba(0.10, 0.10, 0.12, !blurAvailable ? 0.85
                    : button.visuallyPressed ? 0.63 : button.hovered ? 0.48 : 0.56)
            }

            ControlsImpl.ColorImage {
                anchors.centerIn: parent
                width: 18
                height: 18
                sourceSize.width: Math.ceil(width * Screen.devicePixelRatio)
                sourceSize.height: Math.ceil(height * Screen.devicePixelRatio)
                source: button.showsPlus
                    ? "qrc:/qt/qml/Notes/Editor/assets/lucide/plus.svg"
                    : "qrc:/qt/qml/Notes/Editor/assets/lucide/minus.svg"
                color: "white"
                opacity: button.canZoom ? 1 : 0.4
            }
        }
    }

    CanvasMinimap {
        id: minimap
        readonly property bool wanted: GeneralSettings.canvasMinimap && !root.snapshotMode && root.cards.length > 0
        readonly property real visibleWidth: viewport.width - root.leftInset - root.rightInset
        // Beside the zoom controls when there is room, otherwise above them.
        readonly property bool besideControls: x + width + 16 <= zoomControls.x
        readonly property real bottomEdge: besideControls
            ? viewport.y + viewport.height - zoomControls.bottomMargin
            : zoomControls.y - zoomControls.slideOffset - 10
        readonly property bool fits: width >= 140 && bottomEdge - height >= viewport.y + 16
        readonly property bool shown: wanted && zoomControls.shown && fits
        property real slideOffset: shown ? 0 : 14

        width: Math.min(224, Math.round(visibleWidth - 32))
        height: 148
        x: Math.round(viewport.x + root.leftInset + 16)
        y: bottomEdge - height + slideOffset
        opacity: shown ? 1 : 0
        visible: opacity > 0.001
        enabled: shown && root.zoomEnabled

        Behavior on slideOffset {
            NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
        }
        Behavior on opacity {
            NumberAnimation { duration: 160; easing.type: Easing.OutCubic }
        }

        model: cardModel
        folderMembers: root.folderMembers
        selectedIds: root.selectedIds
        contentBounds: root.contentBounds(root.cards)
        viewRect: Qt.rect((root.leftInset - root.offsetX) / root.zoom, -root.offsetY / root.zoom,
            Math.max(1, viewport.width - root.leftInset - root.rightInset) / root.zoom,
            Math.max(1, viewport.height) / root.zoom)
        selectionOffset: Qt.point(root.cardDragDelta.x / root.zoom, root.cardDragDelta.y / root.zoom)
        mediaStore: root.mediaStore
        linkThumbnails: root.linkThumbnailStore
        mediaFreshnessKey: card => root.mediaFreshnessKey(card)
        noteExcerpt: reference => file.noteExcerpt(reference)
        webPreviewSource: card => root.webPreviewSource(card)
        backdropSource: visible ? viewport : null
        backdropRect: Qt.rect(x - viewport.x - blurPadding, y - viewport.y - blurPadding,
            width + 2 * blurPadding, height + 2 * blurPadding)
        nativeBlurActive: AppearanceSettings.translucent && shown && opacity > 0.15
        onCenterRequested: (canvasPoint, animated) => root.centerViewOn(canvasPoint, animated)
        onWheelReceived: event => root.minimapWheel(event)
    }

    RowLayout {
        id: zoomControls
        readonly property real bottomMargin: 16
        readonly property bool shown: !root.snapshotMode && !root.bottomControlsSuppressed
        property real slideOffset: shown ? 0 : 14

        x: Math.round(viewport.x + root.leftInset
            + Math.max(0, viewport.width - root.leftInset - root.rightInset - width) / 2)
        y: viewport.y + viewport.height - height - bottomMargin + slideOffset
        spacing: 6
        opacity: shown ? 1 : 0
        visible: opacity > 0.001
        enabled: root.zoomEnabled && shown

        Behavior on slideOffset {
            NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
        }
        Behavior on opacity {
            NumberAnimation { duration: 160; easing.type: Easing.OutCubic }
        }

        ZoomButton {
            id: zoomOutButton
            text: "−"
            Accessible.name: qsTr("Zoom out")
            shortcutSequence: zoomOutShortcut.sequence
            canZoom: root.zoom > root.minimumZoom
            onClicked: root.centerZoom(1 / 1.25)
        }

        ToolButton {
            text: qsTr("%1%").arg(Math.round(root.zoom * 100))
            Accessible.name: qsTr("Reset zoom to 100 percent")
            implicitWidth: 56
            implicitHeight: 34
            padding: 0
            focusPolicy: Qt.TabFocus
            background: null
            contentItem: Text {
                text: parent.text
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
                color: "white"
                font.pixelSize: 13
                font.weight: Font.DemiBold
                style: Text.Raised
                styleColor: Qt.rgba(0, 0, 0, 0.75)
            }
            onClicked: root.centerZoom(1 / root.zoom)
        }

        ZoomButton {
            id: zoomInButton
            text: "+"
            showsPlus: true
            Accessible.name: qsTr("Zoom in")
            shortcutSequence: zoomInShortcut.sequences[0]
            canZoom: root.zoom < root.maximumZoom
            onClicked: root.centerZoom(1.25)
        }
    }

    Item {
        id: viewer
        z: 20
        anchors.fill: parent
        readonly property bool opened: viewerLoader.item?.opened ?? false
        readonly property bool flyingHome: viewerLoader.item?.flyingHome ?? false
        readonly property real topBlurOpacity: viewerLoader.item?.topBlurOpacity ?? 1
        // The card that is away from its place in a folder or on the canvas.
        readonly property var homeCard: viewerLoader.item?.homeCard ?? null
        onHomeCardChanged: {
            const item = homeCard ? root.folderItem(root.openFolderId) : null
            const index = item ? item.members.findIndex(member => member.id === homeCard.id) : -1
            if (index >= 0)
                item.showMember(index)
        }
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
            // Media in a text card belongs to the canvas, so include the other cards too.
            if (!root.textEditingCard || !root.openCanvasMedia(item => item.fileUrl === items[index].fileUrl))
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
                cardDelegate: CanvasFolderThumbnail {
                    card: parent?.shownCard ?? null
                    stageBlend: parent?.stageBlend ?? 0
                    shadowStrength: parent?.shadowStrength ?? 1
                    mediaStore: root.mediaStore
                    linkThumbnails: root.linkThumbnailStore
                    mediaFreshnessKey: card => root.mediaFreshnessKey(card)
                    noteExcerpt: reference => file.noteExcerpt(reference)
                    mediaSize: Qt.size(Math.min(viewer.width, 1200), Math.min(viewer.height, 1200))
                }
                onCardActivated: card => root.openFolderMember(root.openFolder, card)
                onViewerClosed: root.focusEditor()
            }
        }
    }

    Menu {
        id: canvasMenu
        popupType: Popup.Native
        property point insertionPoint
        property point pastePoint
        property bool canPaste: false

        Menu {
            title: qsTr("Insert")

            MenuItem {
                text: qsTr("Text")
                onTriggered: root.insertCard("text", "")
            }
            MenuItem {
                text: qsTr("Link")
                onTriggered: linkDialog.open()
            }
            MenuItem {
                text: qsTr("Folder")
                onTriggered: root.insertCard("folder", "")
            }
            MenuItem {
                text: qsTr("Website")
                onTriggered: websiteDialog.open()
            }
            MenuItem {
                text: qsTr("Markdown File")
                onTriggered: root.chooseReference(qsTr("Choose a Markdown file"),
                    qsTr("Markdown files (*.md *.markdown)"), "markdown")
            }
            MenuItem {
                text: qsTr("Image/Video")
                onTriggered: root.chooseReference(qsTr("Choose an image or video"),
                    qsTr("Images and videos (*.png *.jpg *.jpeg *.gif *.webp *.svg *.bmp *.ico *.tif *.tiff *.avif *.heic *.heif *.mp4 *.mov *.avi *.mkv *.m4v *.webm)"),
                    "media")
            }
        }

        MenuSeparator {}

        MenuItem {
            text: qsTr("Cut")
            enabled: root.selectedIds.size > 0
            onTriggered: root.cutSelected()
        }
        MenuItem {
            text: qsTr("Copy")
            enabled: root.selectedIds.size > 0
            onTriggered: root.copySelected()
        }
        MenuItem {
            text: qsTr("Paste")
            enabled: canvasMenu.canPaste
            onTriggered: root.paste(canvasMenu.pastePoint)
        }

        MenuSeparator {}

        MenuItem {
            text: qsTr("Reset Zoom")
            onTriggered: root.centerZoom(1 / root.zoom)
        }
        MenuItem {
            text: qsTr("Zoom in")
            enabled: root.zoom < root.maximumZoom
            onTriggered: root.centerZoom(1.25)
        }
        MenuItem {
            text: qsTr("Zoom out")
            enabled: root.zoom > root.minimumZoom
            onTriggered: root.centerZoom(1 / 1.25)
        }
    }

    QtObject {
        id: cardMenuItems

        readonly property MenuItem openInNewTab: MenuItem {
            text: qsTr("Open in New Tab")
            enabled: !!root.selectedCard?.reference
            onTriggered: {
                if (root.selectedCard)
                    root.openReference(root.selectedCard)
            }
        }

        readonly property MenuItem reveal: MenuItem {
            text: root.revealMenuLabel
            onTriggered: {
                if (root.selectedCard)
                    root.revealReference(root.selectedCard)
            }
        }

        readonly property MenuItem locateFile: MenuItem {
            text: qsTr("Locate File…")
            enabled: !!root.selectedCard?.reference && !root.selectedCard?.referenceUrl
            onTriggered: {
                if (root.selectedCard)
                    root.promptRelinkCard(root.selectedCard.id)
            }
        }

        readonly property MenuItem rename: MenuItem {
            text: qsTr("Rename")
            onTriggered: {
                if (root.selectedCard)
                    root.renameCard(root.selectedCard.id)
            }
        }

        readonly property MenuItem ungroup: MenuItem {
            text: qsTr("Ungroup")
            onTriggered: root.ungroupSelected()
        }

        readonly property MenuItem linkPreview: MenuItem {
            enabled: !cardMenu.linkThumbnail?.loading
            text: cardMenu.linkThumbnail?.failed ? qsTr("Retry Link Preview")
                : cardMenu.linkThumbnail?.source.toString() ? qsTr("Load Link Details") : qsTr("Load Link Preview")
            onTriggered: {
                if (root.selectedCard?.webUrl)
                    linkThumbnails.requestThumbnail(root.selectedCard.webUrl)
            }
        }

        readonly property MenuItem toggleWebLoad: MenuItem {
            enabled: !!root.selectedCard?.webUrl
            text: root.selectedCard && root.loadedWebCardIds.has(root.selectedCard.id)
                ? qsTr("Unload Website") : qsTr("Load Website")
            onTriggered: {
                const card = root.selectedCard
                if (!card || card.kind !== "web")
                    return
                if (root.loadedWebCardIds.has(card.id))
                    root.unloadWebCard(card.id)
                else
                    root.loadWebCard(card.id)
            }
        }
    }

    Menu {
        id: cardMenu
        popupType: Popup.Native
        property point pastePoint
        property bool canPaste: false
        readonly property var linkThumbnail: root.selectedCard?.kind === "link"
            ? cardItems.itemAt(root.cards.indexOf(root.selectedCard))?.linkThumbnail : null

        function syncOptionalItems() {
            for (let i = count - 1; i >= 0; --i) {
                const item = itemAt(i)
                if ([cardMenuItems.openInNewTab, cardMenuItems.reveal, cardMenuItems.locateFile, cardMenuItems.linkPreview,
                     cardMenuItems.toggleWebLoad, cardMenuItems.rename, cardMenuItems.ungroup].includes(item))
                    takeItem(i)
            }
            const card = root.selectedCard
            const cardItem = card ? root.cardItemById(card.id) : null
            let insertAt = 1
            if (card && !!card.reference && !card.referenceUrl)
                insertItem(insertAt++, cardMenuItems.locateFile)
            if (card && (card.kind === "image" || card.kind === "video"))
                insertItem(insertAt++, cardMenuItems.openInNewTab)
            else if (cardMenu.linkThumbnail?.supported === true && !cardMenu.linkThumbnail.complete)
                insertItem(insertAt++, cardMenuItems.linkPreview)
            else if (card && card.kind === "web" && !!card.webUrl)
                insertItem(insertAt++, cardMenuItems.toggleWebLoad)
            if (card && !!card.reference && !!card.referenceUrl)
                insertItem(insertAt++, cardMenuItems.reveal)
            if (card && cardItem?.canRename
                    && (card.kind === "folder" || GeneralSettings.canvasNameLabels || !!card.referenceUrl))
                insertItem(insertAt++, cardMenuItems.rename)
            if (root.cards.some(item => item.kind === "folder" && root.selectedIds.has(item.id))) {
                for (let i = 0; i < count; ++i) {
                    if (itemAt(i) === groupMenuItem) {
                        insertItem(i + 1, cardMenuItems.ungroup)
                        break
                    }
                }
            }
        }

        function openForSelection(point) {
            pastePoint = point
            canPaste = file.canPaste()
            syncOptionalItems()
            popup()
        }

        MenuItem {
            text: root.selectedCard?.kind === "text" ? qsTr("Edit text")
                : root.selectedCard?.kind === "markdown" ? qsTr("Open in New Tab")
                : root.selectedCard?.kind === "web" ? qsTr("Open in Browser")
                : root.openFolder && root.selectedCard?.id === root.openFolderId ? qsTr("Close")
                : qsTr("Open")
            enabled: !!(root.selectedCard?.kind === "text" || root.selectedCard?.kind === "folder" || root.selectedCard?.reference || root.selectedCard?.webUrl)
            onTriggered: {
                const card = root.selectedCard
                if (!card)
                    return
                if (card.kind === "markdown")
                    root.openReference(card)
                else if (card.kind === "web")
                    Qt.openUrlExternally(card.webUrl)
                else
                    root.activateCard(card)
            }
        }
        MenuSeparator {}
        MenuItem {
            text: qsTr("Cut")
            enabled: root.selectedIds.size > 0
            onTriggered: root.cutSelected()
        }
        MenuItem {
            text: qsTr("Copy")
            enabled: root.selectedIds.size > 0
            onTriggered: root.copySelected()
        }
        MenuItem {
            text: qsTr("Paste")
            enabled: cardMenu.canPaste
            onTriggered: root.paste(cardMenu.pastePoint)
        }
        MenuItem {
            text: qsTr("Duplicate")
            enabled: !!root.selectedCard
            onTriggered: root.duplicateSelected()
        }
        MenuSeparator {}
        MenuItem {
            id: groupMenuItem
            text: qsTr("Group into Folder")
            enabled: root.selectedIds.size > 0 && root.selectedCard?.kind !== "folder"
            onTriggered: root.groupSelected()
        }
        MenuSeparator {}
        MenuItem {
            text: qsTr("Bring to front")
            enabled: !!root.selectedCard
            onTriggered: root.reorderSelected(true)
        }
        MenuItem {
            text: qsTr("Bring forward")
            enabled: !!root.selectedCard
            onTriggered: root.reorderSelected(true, true)
        }
        MenuItem {
            text: qsTr("Send backward")
            enabled: !!root.selectedCard
            onTriggered: root.reorderSelected(false, true)
        }
        MenuItem {
            text: qsTr("Send to back")
            enabled: !!root.selectedCard
            onTriggered: root.reorderSelected(false)
        }
        MenuSeparator {}
        MenuItem {
            text: qsTr("Delete")
            enabled: root.selectedIds.size > 0
            onTriggered: root.deleteSelected()
        }
    }

    QtObject {
        id: memberMenuItems

        readonly property MenuItem locateFile: MenuItem {
            text: qsTr("Locate File…")
            enabled: !!memberMenu.member?.reference && !memberMenu.member?.referenceUrl
            onTriggered: {
                if (memberMenu.member)
                    root.promptRelinkCard(memberMenu.member.id)
            }
        }
    }

    Menu {
        id: memberMenu
        popupType: Popup.Native
        property var folder: null
        property var member: null

        function syncOptionalItems() {
            for (let i = count - 1; i >= 0; --i) {
                if (itemAt(i) === memberMenuItems.locateFile)
                    takeItem(i)
            }
            if (member && !!member.reference && !member.referenceUrl)
                insertItem(1, memberMenuItems.locateFile)
        }

        function openFor(folderData, memberData) {
            folder = folderData
            member = memberData
            syncOptionalItems()
            popup()
        }

        MenuItem {
            text: memberMenu.member?.webUrl ? qsTr("Open in Browser") : qsTr("Open")
            enabled: !!(memberMenu.member?.reference || memberMenu.member?.webUrl)
            onTriggered: root.openFolderMember(memberMenu.folder, memberMenu.member)
        }
        MenuItem {
            text: qsTr("Open in New Tab")
            enabled: !!memberMenu.member?.reference
            onTriggered: root.openReference(memberMenu.member)
        }
        MenuItem {
            text: root.revealMenuLabel
            enabled: !!memberMenu.member?.reference && !!memberMenu.member?.referenceUrl
            onTriggered: root.revealReference(memberMenu.member)
        }
        MenuSeparator {}
        MenuItem {
            text: qsTr("Copy")
            onTriggered: file.copyCards([memberMenu.member.id])
        }
        MenuItem {
            text: qsTr("Take out of Folder")
            onTriggered: root.takeOutBesideFolder(memberMenu.folder, memberMenu.member.id)
        }
        MenuSeparator {}
        MenuItem {
            text: qsTr("Delete")
            onTriggered: {
                if (file.removeCards([memberMenu.member.id]))
                    root.refreshCards()
                root.focusEditor()
            }
        }
    }

    ModalDialog {
        id: inlineSaveDialog

        title: qsTr("Save changes?")
        message: qsTr("“%1” has unsaved changes.").arg(root.markdownEditor?.fileName ?? "")
        acceptText: qsTr("Save")
        discardText: qsTr("Don't Save")

        onAccepted: {
            if (root.finishMarkdownEditing(true))
                root.focusEditor()
        }
        onDiscarded: {
            const editor = root.markdownEditor
            root.closeMarkdownEditor(editor)
            editor.loadFile(editor.fileUrl, true)
            close()
            root.focusEditor()
        }
        onRejected: root.focusEditor()
    }

    Dialog {
        id: linkDialog

        anchors.centerIn: Overlay.overlay
        implicitWidth: Math.min(420, Math.max(300, root.width - 64))
        title: qsTr("Add Link")
        modal: true
        focus: true
        standardButtons: Dialog.Ok | Dialog.Cancel

        contentItem: ColumnLayout {
            TextField {
                id: linkUrlField
                Layout.fillWidth: true
                Accessible.name: qsTr("Link URL")
                placeholderText: "https://"
                inputMethodHints: Qt.ImhUrlCharactersOnly
                onAccepted: linkDialog.accept()
            }
            CheckBox {
                id: loadLinkThumbnail
                text: qsTr("Load link preview")
            }
        }

        onAboutToShow: {
            linkUrlField.clear()
            loadLinkThumbnail.checked = false
        }
        onOpened: linkUrlField.forceActiveFocus()
        onAccepted: root.insertCard("link", linkUrlField.text, loadLinkThumbnail.checked)
        onRejected: root.focusEditor()
    }

    Dialog {
        id: websiteDialog

        anchors.centerIn: Overlay.overlay
        implicitWidth: Math.min(420, Math.max(300, root.width - 64))
        title: qsTr("Add Website")
        modal: true
        focus: true
        standardButtons: Dialog.Ok | Dialog.Cancel

        contentItem: TextField {
            id: websiteUrlField
            Accessible.name: qsTr("Website URL")
            placeholderText: "https://"
            inputMethodHints: Qt.ImhUrlCharactersOnly
            onAccepted: websiteDialog.accept()
        }

        onAboutToShow: websiteUrlField.clear()
        onOpened: websiteUrlField.forceActiveFocus()
        onAccepted: root.insertCard("web", websiteUrlField.text)
        onRejected: root.focusEditor()
    }

    NativeDialogs.FileDialog {
        id: referenceDialog
        property string referenceKind: "media"
        onAccepted: root.insertPickedReference(selectedFile)
        onRejected: root.focusEditor()
    }

    NativeDialogs.FileDialog {
        id: relinkDialog
        onAccepted: root.commitRelinkCard(selectedFile)
        onRejected: {
            root.relinkCardId = ""
            root.focusEditor()
        }
    }
}
