package org.happynotes.ui

import android.graphics.BitmapFactory
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Bookmark
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import org.happynotes.data.AppSection
import org.happynotes.data.NotesViewModel
import org.happynotes.data.OpenDocument
import org.happynotes.ui.theme.HappyNotesTheme

@Composable
fun HappyNotesApp(viewModel: NotesViewModel) {
    val state by viewModel.uiState.collectAsStateWithLifecycle()
    val snackbarHostState = remember { SnackbarHostState() }
    var showQuickOpen by remember { mutableStateOf(false) }

    val safFolderLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocumentTree()
    ) { treeUri ->
        if (treeUri != null) {
            viewModel.importSafFolderAsSpace(treeUri)
        }
    }

    LaunchedEffect(state.errorMessage) {
        val msg = state.errorMessage ?: return@LaunchedEffect
        snackbarHostState.showSnackbar(msg)
        viewModel.clearError()
    }

    HappyNotesTheme(appearance = state.settings?.appearance) {
        val openDoc = state.openDocument
        if (openDoc != null) {
            BackHandler { viewModel.closeOpenDocument() }
            when (openDoc) {
                is OpenDocument.Note -> NoteEditorScreen(
                    notePath = openDoc.path,
                    highlightStart = openDoc.highlightStart,
                    highlightEnd = openDoc.highlightEnd,
                    settings = state.settings,
                    viewModel = viewModel,
                    onBack = { viewModel.closeOpenDocument() },
                    onOpenLinkedNote = { target -> viewModel.openPath(target) }
                )

                is OpenDocument.Canvas -> CanvasScreen(
                    canvasPath = openDoc.path,
                    viewModel = viewModel,
                    onBack = { viewModel.closeOpenDocument() },
                    onOpenFile = { target, kind -> viewModel.openPath(target, kind) }
                )

                is OpenDocument.Media -> MediaPreviewScreen(
                    title = openDoc.entry.name,
                    path = openDoc.entry.path,
                    onBack = { viewModel.closeOpenDocument() }
                )
            }
        } else {
            Scaffold(
                snackbarHost = { SnackbarHost(snackbarHostState) },
                bottomBar = {
                    NavigationBar {
                        NavigationBarItem(
                            selected = state.selectedSection == AppSection.FILES,
                            onClick = { viewModel.selectSection(AppSection.FILES) },
                            icon = { Icon(Icons.Default.Folder, contentDescription = null) },
                            label = { Text("Files") }
                        )
                        NavigationBarItem(
                            selected = state.selectedSection == AppSection.SEARCH,
                            onClick = { viewModel.selectSection(AppSection.SEARCH) },
                            icon = { Icon(Icons.Default.Search, contentDescription = null) },
                            label = { Text("Search") }
                        )
                        NavigationBarItem(
                            selected = state.selectedSection == AppSection.BOOKMARKS,
                            onClick = { viewModel.selectSection(AppSection.BOOKMARKS) },
                            icon = { Icon(Icons.Default.Bookmark, contentDescription = null) },
                            label = { Text("Bookmarks") }
                        )
                        NavigationBarItem(
                            selected = state.selectedSection == AppSection.SETTINGS,
                            onClick = { viewModel.selectSection(AppSection.SETTINGS) },
                            icon = { Icon(Icons.Default.Settings, contentDescription = null) },
                            label = { Text("Settings") }
                        )
                    }
                }
            ) { innerPadding ->
                val contentModifier = Modifier
                    .fillMaxSize()
                    .padding(bottom = innerPadding.calculateBottomPadding())

                when (state.selectedSection) {
                    AppSection.FILES -> FilesScreen(
                        state = state,
                        isBookmarked = { viewModel.isBookmarked(it) },
                        onSelectSpace = { viewModel.openSpace(it) },
                        onCreateSpace = { viewModel.createLocalSpace(it) },
                        onImportSafFolder = { safFolderLauncher.launch(null) },
                        onNavigateToFolder = { viewModel.navigateToFolder(it) },
                        onNavigateUp = { viewModel.navigateUpFolder() },
                        onOpenEntry = { viewModel.openFileEntry(it) },
                        onCreateNote = { viewModel.createMarkdownNote(it) },
                        onCreateCanvas = { viewModel.createCanvasBoard(it) },
                        onCreateFolder = { viewModel.createSubfolder(it) },
                        onRenameEntry = { entry, name -> viewModel.renameItem(entry, name) },
                        onDuplicateEntry = { viewModel.duplicateItem(it) },
                        onTrashEntry = { viewModel.trashItem(it) },
                        onToggleBookmark = { viewModel.toggleBookmark(it) },
                        onOpenQuickOpen = {
                            viewModel.refreshQuickOpen("")
                            showQuickOpen = true
                        },
                        modifier = contentModifier
                    )

                    AppSection.SEARCH -> SearchScreen(
                        state = state,
                        onQueryChange = { viewModel.updateSearchQuery(it) },
                        onToggleCurrentSpaceOnly = { viewModel.setSearchCurrentSpaceOnly(it) },
                        onToggleFileKind = { viewModel.toggleSearchFileKind(it) },
                        onOpenPath = { path, kind, start, end -> viewModel.openPath(path, kind, start, end) },
                        onNavigateFolder = { folder ->
                            viewModel.selectSection(AppSection.FILES)
                            viewModel.navigateToFolder(folder)
                        },
                        modifier = contentModifier
                    )

                    AppSection.BOOKMARKS -> BookmarksScreen(
                        state = state,
                        onFilterChange = { viewModel.setBookmarkFilter(it) },
                        onOpenPath = { path, kind -> viewModel.openPath(path, kind) },
                        onRemoveBookmark = { viewModel.toggleBookmark(it) },
                        modifier = contentModifier
                    )

                    AppSection.SETTINGS -> SettingsScreen(
                        state = state,
                        onUpdateSettings = { viewModel.updateSettings(it) },
                        onValidateMediaFolder = { viewModel.validateMediaSubfolder(it) },
                        modifier = contentModifier
                    )
                }
            }
        }

        if (showQuickOpen) {
            QuickOpenSheet(
                spaceName = state.activeSpace?.name,
                hits = state.quickOpenHits,
                onQueryChange = { viewModel.searchQuickOpen(it) },
                onSelectHit = { hit ->
                    hit.path?.let { viewModel.openPath(it) }
                },
                onDismiss = { showQuickOpen = false }
            )
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun MediaPreviewScreen(
    title: String,
    path: String,
    onBack: () -> Unit
) {
    val bitmap = remember(path) {
        runCatching { BitmapFactory.decodeFile(path) }.getOrNull()
    }
    Scaffold(
        topBar = {
            TopAppBar(
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back")
                    }
                },
                title = { Text(title) }
            )
        }
    ) { padding ->
        Box(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding),
            contentAlignment = Alignment.Center
        ) {
            if (bitmap != null) {
                Image(
                    bitmap = bitmap.asImageBitmap(),
                    contentDescription = title,
                    contentScale = ContentScale.Fit,
                    modifier = Modifier.fillMaxSize()
                )
            } else {
                Text("Preview unavailable for $title")
            }
        }
    }
}
