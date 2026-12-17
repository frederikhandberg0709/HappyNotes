package org.happynotes.data

import android.app.Application
import android.net.Uri
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.happynotes.ffi.BookmarkDto
import org.happynotes.ffi.CachedLinkPreviewDto
import org.happynotes.ffi.CanvasSession
import org.happynotes.ffi.ControllerRevisionsDto
import org.happynotes.ffi.EntryKindDto
import org.happynotes.ffi.FileEntryDto
import org.happynotes.ffi.FolderStatsDto
import org.happynotes.ffi.ImportedMediaDto
import org.happynotes.ffi.MultiSpaceSearchResponseDto
import org.happynotes.ffi.NoteSession
import org.happynotes.ffi.NotesController
import org.happynotes.ffi.PastedMediaLinkDto
import org.happynotes.ffi.PrimaryColorPresetDto
import org.happynotes.ffi.QuickOpenHitDto
import org.happynotes.ffi.ReferenceRelocationDto
import org.happynotes.ffi.SearchOptionsDto
import org.happynotes.ffi.SettingsConstantsDto
import org.happynotes.ffi.SettingsDto
import org.happynotes.ffi.SpaceDto
import org.happynotes.ffi.TabPlacementDto
import org.happynotes.ffi.TabsStateDto
import org.happynotes.ffi.primaryColorPresets
import org.happynotes.ffi.settingsConstants
import org.happynotes.ffi.validateMediaFolderPath
import java.io.File

enum class AppSection {
    FILES,
    SEARCH,
    BOOKMARKS,
    SETTINGS
}

sealed interface OpenDocument {
    val path: String

    data class Note(
        override val path: String,
        val highlightStart: Int? = null,
        val highlightEnd: Int? = null
    ) : OpenDocument

    data class Canvas(override val path: String) : OpenDocument
    data class Media(val entry: FileEntryDto) : OpenDocument {
        override val path: String get() = entry.path
    }
}

data class NotesUiState(
    val coreVersion: String = "",
    val revisions: ControllerRevisionsDto? = null,
    val selectedSection: AppSection = AppSection.FILES,
    val spaces: List<SpaceDto> = emptyList(),
    val activeSpace: SpaceDto? = null,
    val currentFolder: String? = null,
    val folderBreadcrumbs: List<String> = emptyList(),
    val entries: List<FileEntryDto> = emptyList(),
    val folderStats: FolderStatsDto? = null,
    val bookmarks: List<BookmarkDto> = emptyList(),
    val bookmarkFilter: String = "",
    val settings: SettingsDto? = null,
    val settingsConstants: SettingsConstantsDto? = null,
    val colorPresets: List<PrimaryColorPresetDto> = emptyList(),
    val tabsState: TabsStateDto? = null,
    val searchQuery: String = "",
    val searchCurrentSpaceOnly: Boolean = false,
    val searchFileKinds: Set<EntryKindDto> = emptySet(),
    val searchResults: MultiSpaceSearchResponseDto? = null,
    val isSearching: Boolean = false,
    val quickOpenHits: List<QuickOpenHitDto> = emptyList(),
    val openDocument: OpenDocument? = null,
    val errorMessage: String? = null
)

/**
 * Revision-cached ViewModel owning [NotesController] and exposing reactive
 * [StateFlow] state to Jetpack Compose screens.
 *
 * All business logic lives in `notes-core`; this class dispatches slow I/O,
 * search, and network operations on [Dispatchers.IO] and refreshes only the
 * UI slices whose monotonic revision counter advanced.
 */
class NotesViewModel(application: Application) : AndroidViewModel(application) {
    val storageBridge = SafStorageBridge(application)

    private val controller: NotesController = NotesController.withPlatformHooks(
        dataDir = storageBridge.dataDir.absolutePath,
        httpFetcher = AndroidHttpFetcher(),
        trashProvider = AndroidTrashProvider(storageBridge.trashDir)
    )

    private val _uiState = MutableStateFlow(
        NotesUiState(
            coreVersion = controller.version(),
            revisions = controller.revisions(),
            settings = controller.settings(),
            settingsConstants = settingsConstants(),
            colorPresets = primaryColorPresets(),
            tabsState = controller.tabsState()
        )
    )
    val uiState: StateFlow<NotesUiState> = _uiState.asStateFlow()

    private var lastRevisions: ControllerRevisionsDto = controller.revisions()
    private var searchJob: Job? = null

    init {
        viewModelScope.launch {
            bootstrapInitialSpace()
        }
    }

    override fun onCleared() {
        super.onCleared()
        controller.close()
    }

    private suspend fun bootstrapInitialSpace() {
        withContext(Dispatchers.IO) {
            var spaces = controller.spaces()
            if (spaces.isEmpty()) {
                val defaultPath = runCatching {
                    controller.createSpace(storageBridge.spacesRootDir.absolutePath, "Personal")
                }.getOrNull()
                if (defaultPath != null) {
                    val welcome = runCatching { controller.createMarkdownFile(defaultPath) }.getOrNull()
                    if (welcome != null) {
                        val session = runCatching { controller.openNoteSession(welcome.path) }.getOrNull()
                        if (session != null) {
                            runCatching {
                                session.setSource(
                                    "# Welcome to HappyNotes\n\n" +
                                        "Your notes and infinite canvases are powered by the shared **notes-core** Rust engine.\n\n" +
                                        "- Tap any formatted text to reveal its Markdown syntax\n" +
                                        "- Create a `.canvas.json` board from the **+** button\n" +
                                        "- Import an existing folder via Storage Access Framework in the Space menu\n"
                                )
                                session.save()
                            }
                            session.close()
                        }
                    }
                    spaces = controller.spaces()
                }
            }
            val activePath = controller.activeWorkspace() ?: spaces.firstOrNull()?.path
            if (activePath != null) {
                runCatching { controller.openWorkspace(activePath) }
            }
        }
        syncFromController(forceAll = true)
    }

    // -------------------------------------------------------------------------
    // Revision-driven synchronization
    // -------------------------------------------------------------------------

    private suspend fun syncFromController(forceAll: Boolean = false) {
        val snapshot = withContext(Dispatchers.IO) {
            val rev = controller.revisions()
            val prev = lastRevisions
            val spacesChanged = forceAll || rev.spaces != prev.spaces
            val workspaceChanged = forceAll || rev.workspace != prev.workspace
            val bookmarksChanged = forceAll || rev.bookmarks != prev.bookmarks
            val settingsChanged = forceAll || rev.settings != prev.settings
            val tabsChanged = forceAll || rev.tabs != prev.tabs
            lastRevisions = rev

            val spaces = if (spacesChanged) controller.spaces() else _uiState.value.spaces
            val activePath = controller.activeWorkspace()
            val activeSpace = spaces.firstOrNull { it.path == activePath } ?: spaces.firstOrNull()

            val currentFolder = when {
                activeSpace == null -> null
                _uiState.value.currentFolder != null &&
                    _uiState.value.currentFolder!!.startsWith(activeSpace.path) &&
                    File(_uiState.value.currentFolder!!).isDirectory -> _uiState.value.currentFolder
                else -> activeSpace.path
            }

            val entries = if ((workspaceChanged || spacesChanged) && currentFolder != null) {
                runCatching { controller.listDirectory(currentFolder) }.getOrDefault(emptyList())
            } else {
                _uiState.value.entries
            }
            val stats = if ((workspaceChanged || spacesChanged) && currentFolder != null) {
                runCatching { controller.folderStats(currentFolder) }.getOrNull()
            } else {
                _uiState.value.folderStats
            }
            val breadcrumbs = if (currentFolder != null) {
                buildBreadcrumbs(activeSpace?.path, currentFolder)
            } else {
                emptyList()
            }

            val bookmarks = if (bookmarksChanged || spacesChanged) {
                controller.bookmarks()
            } else {
                _uiState.value.bookmarks
            }
            val settings = if (settingsChanged) controller.settings() else _uiState.value.settings
            val tabsState = if (tabsChanged) controller.tabsState() else _uiState.value.tabsState

            _uiState.value.copy(
                revisions = rev,
                spaces = spaces,
                activeSpace = activeSpace,
                currentFolder = currentFolder,
                folderBreadcrumbs = breadcrumbs,
                entries = entries,
                folderStats = stats,
                bookmarks = bookmarks,
                settings = settings,
                tabsState = tabsState
            )
        }
        _uiState.value = snapshot
    }

    private fun buildBreadcrumbs(spaceRoot: String?, folder: String): List<String> {
        if (spaceRoot == null) return listOf(folder)
        val ancestors = controller.ancestorFolders(folder)
        val result = mutableListOf(spaceRoot)
        for (a in ancestors) {
            if (a != spaceRoot && !result.contains(a)) {
                result.add(a)
            }
        }
        if (folder != spaceRoot && !result.contains(folder)) {
            result.add(folder)
        }
        return result
    }

    fun selectSection(section: AppSection) {
        _uiState.update { it.copy(selectedSection = section) }
        if (section == AppSection.BOOKMARKS) {
            viewModelScope.launch {
                withContext(Dispatchers.IO) { controller.refreshBookmarks() }
                syncFromController()
            }
        }
    }

    fun clearError() {
        _uiState.update { it.copy(errorMessage = null) }
    }

    // -------------------------------------------------------------------------
    // Spaces & Files
    // -------------------------------------------------------------------------

    fun openSpace(spacePath: String) {
        viewModelScope.launch {
            runCatching {
                withContext(Dispatchers.IO) {
                    controller.openWorkspace(spacePath)
                }
            }.onFailure { reportError(it) }
            _uiState.update { it.copy(currentFolder = spacePath, openDocument = null) }
            syncFromController(forceAll = true)
        }
    }

    fun createLocalSpace(name: String) {
        val trimmed = name.trim()
        if (trimmed.isEmpty()) return
        viewModelScope.launch {
            runCatching {
                val created = withContext(Dispatchers.IO) {
                    controller.createSpace(storageBridge.spacesRootDir.absolutePath, trimmed)
                }
                _uiState.update { it.copy(currentFolder = created, openDocument = null) }
                syncFromController(forceAll = true)
            }.onFailure { reportError(it) }
        }
    }

    fun importSafFolderAsSpace(treeUri: Uri) {
        viewModelScope.launch {
            runCatching {
                val (_, localDir) = withContext(Dispatchers.IO) {
                    val imported = storageBridge.importSafTreeAsSpace(treeUri)
                    controller.openWorkspace(imported.second.absolutePath)
                    imported
                }
                _uiState.update { it.copy(currentFolder = localDir.absolutePath, openDocument = null) }
                syncFromController(forceAll = true)
            }.onFailure { reportError(it) }
        }
    }

    fun setSpaceEmoji(spacePath: String, emoji: String) {
        viewModelScope.launch {
            runCatching {
                withContext(Dispatchers.IO) {
                    if (emoji.isBlank()) {
                        controller.clearSpaceIcon(spacePath)
                    } else {
                        controller.setSpaceEmoji(spacePath, emoji.trim())
                    }
                }
                syncFromController()
            }.onFailure { reportError(it) }
        }
    }

    fun setSpacePinned(spacePath: String, pinned: Boolean) {
        viewModelScope.launch {
            withContext(Dispatchers.IO) {
                controller.setSpacePinned(spacePath, pinned)
            }
            syncFromController()
        }
    }

    fun removeSpace(spacePath: String) {
        viewModelScope.launch {
            withContext(Dispatchers.IO) {
                controller.removeSpace(spacePath)
            }
            syncFromController(forceAll = true)
        }
    }

    fun navigateToFolder(folderPath: String) {
        _uiState.update { it.copy(currentFolder = folderPath) }
        viewModelScope.launch {
            syncFromController(forceAll = true)
        }
    }

    fun navigateUpFolder() {
        val state = _uiState.value
        val activeRoot = state.activeSpace?.path ?: return
        val current = state.currentFolder ?: return
        if (current == activeRoot) return
        val parent = File(current).parent ?: return
        if (parent.startsWith(activeRoot)) {
            navigateToFolder(parent)
        }
    }

    /** Creates the file in [targetFolder], or in the current folder when null, and opens it. */
    fun createMarkdownNote(targetFolder: String? = null) {
        val folder = targetFolder ?: _uiState.value.currentFolder ?: return
        viewModelScope.launch {
            runCatching {
                val entry = withContext(Dispatchers.IO) {
                    controller.createMarkdownFile(folder)
                }
                syncFromController(forceAll = true)
                openFileEntry(entry)
            }.onFailure { reportError(it) }
        }
    }

    /** Creates the file in [targetFolder], or in the current folder when null, and opens it. */
    fun createCanvasBoard(targetFolder: String? = null) {
        val folder = targetFolder ?: _uiState.value.currentFolder ?: return
        viewModelScope.launch {
            runCatching {
                val entry = withContext(Dispatchers.IO) {
                    controller.createCanvasFile(folder)
                }
                syncFromController(forceAll = true)
                openFileEntry(entry)
            }.onFailure { reportError(it) }
        }
    }

    /**
     * Creates a folder in [targetFolder], or in the current folder when null. A folder created
     * inside a listed subfolder would be invisible from here, so we navigate into that subfolder.
     */
    fun createSubfolder(targetFolder: String? = null) {
        val folder = targetFolder ?: _uiState.value.currentFolder ?: return
        viewModelScope.launch {
            runCatching {
                withContext(Dispatchers.IO) {
                    controller.createFolder(folder)
                }
                if (folder != _uiState.value.currentFolder) {
                    navigateToFolder(folder)
                } else {
                    syncFromController(forceAll = true)
                }
            }.onFailure { reportError(it) }
        }
    }

    fun renameItem(entry: FileEntryDto, newName: String) {
        viewModelScope.launch {
            runCatching {
                withContext(Dispatchers.IO) {
                    val newPath = controller.renameItem(entry.path, newName)
                    if (newPath != entry.path) {
                        controller.rewriteClosedCanvases(
                            listOf(
                                ReferenceRelocationDto(
                                    oldPath = entry.path,
                                    newPath = newPath,
                                    isDir = entry.isDir
                                )
                            )
                        )
                    }
                }
                syncFromController(forceAll = true)
            }.onFailure { reportError(it) }
        }
    }

    fun duplicateItem(entry: FileEntryDto) {
        viewModelScope.launch {
            runCatching {
                withContext(Dispatchers.IO) {
                    controller.duplicateItem(entry.path)
                }
                syncFromController(forceAll = true)
            }.onFailure { reportError(it) }
        }
    }

    fun trashItem(entry: FileEntryDto) {
        viewModelScope.launch {
            runCatching {
                withContext(Dispatchers.IO) {
                    controller.trashItem(entry.path)
                }
                if (_uiState.value.openDocument?.path == entry.path) {
                    _uiState.update { it.copy(openDocument = null) }
                }
                syncFromController(forceAll = true)
            }.onFailure { reportError(it) }
        }
    }

    fun openFileEntry(entry: FileEntryDto, highlightStart: Int? = null, highlightEnd: Int? = null) {
        if (entry.isDir) {
            navigateToFolder(entry.path)
            return
        }
        viewModelScope.launch {
            withContext(Dispatchers.IO) {
                if (controller.canOpenInTab(entry.path)) {
                    runCatching {
                        controller.openFileTab(entry.path, TabPlacementDto.SELECTED_TAB)
                    }
                }
            }
            val doc = when (entry.kind) {
                EntryKindDto.MARKDOWN -> OpenDocument.Note(entry.path, highlightStart, highlightEnd)
                EntryKindDto.CANVAS -> OpenDocument.Canvas(entry.path)
                EntryKindDto.IMAGE, EntryKindDto.VIDEO -> OpenDocument.Media(entry)
                else -> OpenDocument.Note(entry.path, highlightStart, highlightEnd)
            }
            _uiState.update { it.copy(openDocument = doc) }
            syncFromController()
        }
    }

    fun openPath(path: String, kind: EntryKindDto? = null, highlightStart: Int? = null, highlightEnd: Int? = null) {
        val file = File(path)
        val resolvedKind = kind ?: when {
            file.isDirectory -> EntryKindDto.FOLDER
            path.endsWith(".canvas.json", ignoreCase = true) -> EntryKindDto.CANVAS
            path.endsWith(".md", ignoreCase = true) || path.endsWith(".markdown", ignoreCase = true) -> EntryKindDto.MARKDOWN
            path.endsWith(".png", true) || path.endsWith(".jpg", true) ||
                path.endsWith(".jpeg", true) || path.endsWith(".webp", true) ||
                path.endsWith(".gif", true) -> EntryKindDto.IMAGE
            path.endsWith(".mp4", true) || path.endsWith(".webm", true) ||
                path.endsWith(".mov", true) -> EntryKindDto.VIDEO
            else -> EntryKindDto.FILE
        }
        val name = file.name
        val dot = name.lastIndexOf('.')
        val entry = FileEntryDto(
            name = name,
            baseName = if (dot > 0) name.substring(0, dot) else name,
            visibleExtension = if (dot > 0) name.substring(dot) else "",
            path = path,
            fileUrl = file.toURI().toString(),
            isDir = file.isDirectory,
            kind = resolvedKind
        )
        openFileEntry(entry, highlightStart, highlightEnd)
    }

    fun closeOpenDocument() {
        _uiState.update { it.copy(openDocument = null) }
    }

    // -------------------------------------------------------------------------
    // Bookmarks
    // -------------------------------------------------------------------------

    fun isBookmarked(path: String): Boolean = controller.isBookmarked(path)

    fun toggleBookmark(path: String) {
        viewModelScope.launch {
            runCatching {
                withContext(Dispatchers.IO) {
                    if (controller.isBookmarked(path)) {
                        controller.removeBookmark(path)
                    } else {
                        controller.addBookmark(path)
                    }
                }
                syncFromController()
            }.onFailure { reportError(it) }
        }
    }

    fun setBookmarkFilter(filter: String) {
        _uiState.update { it.copy(bookmarkFilter = filter) }
    }

    // -------------------------------------------------------------------------
    // Search & Quick Open
    // -------------------------------------------------------------------------

    fun updateSearchQuery(query: String) {
        _uiState.update { it.copy(searchQuery = query) }
        runSearch()
    }

    fun setSearchCurrentSpaceOnly(currentOnly: Boolean) {
        _uiState.update { it.copy(searchCurrentSpaceOnly = currentOnly) }
        runSearch()
    }

    fun toggleSearchFileKind(kind: EntryKindDto) {
        _uiState.update { state ->
            val next = if (kind in state.searchFileKinds) {
                state.searchFileKinds - kind
            } else {
                state.searchFileKinds + kind
            }
            state.copy(searchFileKinds = next)
        }
        runSearch()
    }

    private fun runSearch() {
        val state = _uiState.value
        val query = state.searchQuery
        searchJob?.cancel()
        if (query.isBlank() && state.searchFileKinds.isEmpty()) {
            controller.cancelSearch()
            _uiState.update { it.copy(searchResults = null, isSearching = false) }
            return
        }
        _uiState.update { it.copy(isSearching = true) }
        searchJob = viewModelScope.launch {
            val response = withContext(Dispatchers.IO) {
                controller.searchAllSpaces(
                    openTabs = emptyList(),
                    activeFile = state.openDocument?.path,
                    query = query,
                    options = SearchOptionsDto(
                        caseSensitive = false,
                        wholeWord = false,
                        useRegex = false
                    ),
                    currentSpaceOnly = state.searchCurrentSpaceOnly,
                    fileKinds = state.searchFileKinds.toList()
                )
            }
            _uiState.update { it.copy(searchResults = response, isSearching = false) }
        }
    }

    fun refreshQuickOpen(query: String = "") {
        viewModelScope.launch {
            val hits = withContext(Dispatchers.IO) {
                controller.refreshQuickOpenFromTabs(_uiState.value.openDocument?.path)
                controller.searchQuickOpen(query, 40u).items
            }
            _uiState.update { it.copy(quickOpenHits = hits) }
        }
    }

    fun searchQuickOpen(query: String) {
        viewModelScope.launch {
            val hits = withContext(Dispatchers.IO) {
                controller.searchQuickOpen(query, 40u).items
            }
            _uiState.update { it.copy(quickOpenHits = hits) }
        }
    }

    // -------------------------------------------------------------------------
    // Settings
    // -------------------------------------------------------------------------

    fun updateSettings(transform: (SettingsDto) -> SettingsDto) {
        val current = _uiState.value.settings ?: return
        val next = transform(current)
        viewModelScope.launch {
            runCatching {
                val persisted = withContext(Dispatchers.IO) {
                    controller.updateSettings(next)
                }
                _uiState.update { it.copy(settings = persisted) }
                syncFromController()
            }.onFailure { reportError(it) }
        }
    }

    fun validateMediaSubfolder(raw: String): Result<String> = runCatching {
        validateMediaFolderPath(raw).normalized
    }

    // -------------------------------------------------------------------------
    // Note & Canvas Sessions + Media / Link Preview
    // -------------------------------------------------------------------------

    suspend fun openNoteSession(path: String): NoteSession = withContext(Dispatchers.IO) {
        controller.openNoteSession(path)
    }

    suspend fun saveNoteSession(session: NoteSession): ULong = withContext(Dispatchers.IO) {
        session.save()
    }

    suspend fun saveNoteSessionAs(session: NoteSession, path: String): ULong = withContext(Dispatchers.IO) {
        session.saveAs(path)
    }

    fun closeNoteSession(session: NoteSession) {
        runCatching {
            controller.closeNoteSession(session.id())
            session.close()
        }
    }

    suspend fun openCanvasSession(path: String): CanvasSession = withContext(Dispatchers.IO) {
        controller.openCanvasSession(path)
    }

    suspend fun saveCanvasSession(session: CanvasSession): ULong = withContext(Dispatchers.IO) {
        session.save()
    }

    suspend fun saveCanvasSessionAs(session: CanvasSession, path: String): ULong = withContext(Dispatchers.IO) {
        session.saveAs(path)
    }

    fun closeCanvasSession(session: CanvasSession) {
        runCatching {
            controller.closeCanvasSession(session.id())
            session.close()
        }
    }

    suspend fun fetchLinkPreview(url: String): CachedLinkPreviewDto = withContext(Dispatchers.IO) {
        controller.fetchLinkPreview(url)
    }

    suspend fun importPickedMedia(uri: Uri, targetDocumentPath: String?): ImportedMediaDto =
        withContext(Dispatchers.IO) {
            val staged = storageBridge.stageContentUriToTempFile(uri)
            try {
                controller.importLocalMedia(
                    sourcePath = staged.absolutePath,
                    targetDocumentPath = targetDocumentPath,
                    alt = staged.nameWithoutExtension
                )
            } finally {
                staged.delete()
            }
        }

    /**
     * Downloads a pasted image/video link (an X post link is resolved to its video
     * or photo first) and saves it into the media folder next to [targetDocumentPath],
     * as desktop does for pasted media links.
     */
    suspend fun downloadPastedMedia(
        link: PastedMediaLinkDto,
        targetDocumentPath: String?,
        onProgress: (Float?) -> Unit
    ): ImportedMediaDto = withContext(Dispatchers.IO) {
        val mediaUrl = controller.resolveMediaDownloadUrl(link.url)
        val download = WebMediaDownloader.download(
            url = mediaUrl,
            referer = link.referer,
            isVideo = link.isVideo,
            maxBytes = link.maxBytes.coerceAtMost(Long.MAX_VALUE.toULong()).toLong(),
            tempDir = File(getApplication<Application>().cacheDir, "web_media"),
            onProgress = onProgress
        )
        try {
            controller.saveDownloadedMedia(
                tempPath = download.file.absolutePath,
                finalUrl = download.finalUrl,
                contentDisposition = download.contentDisposition,
                contentType = download.contentType,
                targetDocumentPath = targetDocumentPath,
                alt = ""
            )
        } finally {
            download.file.delete()
        }
    }

    fun reportError(error: Throwable) {
        _uiState.update { it.copy(errorMessage = error.message ?: "Unexpected error") }
    }
}
