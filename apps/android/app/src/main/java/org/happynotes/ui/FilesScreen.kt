package org.happynotes.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.InsertDriveFile
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Bookmark
import androidx.compose.material.icons.filled.BookmarkBorder
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.CreateNewFolder
import androidx.compose.material.icons.filled.Dashboard
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.DriveFileRenameOutline
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.FolderOpen
import androidx.compose.material.icons.filled.Image
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.VideoFile
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.AssistChip
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FloatingActionButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import org.happynotes.data.NotesUiState
import org.happynotes.ffi.EntryKindDto
import org.happynotes.ffi.FileEntryDto
import org.happynotes.ffi.SpaceDto
import org.happynotes.ffi.SpaceIconDto
import java.io.File

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun FilesScreen(
    state: NotesUiState,
    isBookmarked: (String) -> Boolean,
    onSelectSpace: (String) -> Unit,
    onCreateSpace: (String) -> Unit,
    onImportSafFolder: () -> Unit,
    onNavigateToFolder: (String) -> Unit,
    onNavigateUp: () -> Unit,
    onOpenEntry: (FileEntryDto) -> Unit,
    // Each takes the folder to create in; null means the current folder.
    onCreateNote: (String?) -> Unit,
    onCreateCanvas: (String?) -> Unit,
    onCreateFolder: (String?) -> Unit,
    onRenameEntry: (FileEntryDto, String) -> Unit,
    onDuplicateEntry: (FileEntryDto) -> Unit,
    onTrashEntry: (FileEntryDto) -> Unit,
    onToggleBookmark: (String) -> Unit,
    onOpenQuickOpen: () -> Unit,
    modifier: Modifier = Modifier
) {
    var showSpaceMenu by remember { mutableStateOf(false) }
    var showCreateMenu by remember { mutableStateOf(false) }
    var showNewSpaceDialog by remember { mutableStateOf(false) }
    var renamingEntry by remember { mutableStateOf<FileEntryDto?>(null) }

    val canNavigateUp = state.activeSpace != null &&
        state.currentFolder != null &&
        state.currentFolder != state.activeSpace.path

    Scaffold(
        modifier = modifier,
        topBar = {
            TopAppBar(
                navigationIcon = {
                    if (canNavigateUp) {
                        IconButton(onClick = onNavigateUp) {
                            Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Up")
                        }
                    }
                },
                title = {
                    Box {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            modifier = Modifier
                                .clickable { showSpaceMenu = true }
                                .padding(vertical = 4.dp)
                        ) {
                            val icon = state.activeSpace?.icon
                            if (icon is SpaceIconDto.Emoji && icon.emoji.isNotEmpty()) {
                                Text(icon.emoji, modifier = Modifier.padding(end = 6.dp))
                            }
                            Text(
                                text = state.activeSpace?.name ?: "HappyNotes",
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                            Icon(
                                Icons.Default.KeyboardArrowDown,
                                contentDescription = "Switch Space",
                                modifier = Modifier.size(20.dp)
                            )
                        }

                        DropdownMenu(
                            expanded = showSpaceMenu,
                            onDismissRequest = { showSpaceMenu = false }
                        ) {
                            state.spaces.forEach { space ->
                                val prefix = when (val icon = space.icon) {
                                    is SpaceIconDto.Emoji -> "${icon.emoji} "
                                    else -> ""
                                }
                                DropdownMenuItem(
                                    text = {
                                        Text(
                                            text = "$prefix${space.name}",
                                            color = if (space.path == state.activeSpace?.path) {
                                                MaterialTheme.colorScheme.primary
                                            } else {
                                                MaterialTheme.colorScheme.onSurface
                                            }
                                        )
                                    },
                                    onClick = {
                                        showSpaceMenu = false
                                        onSelectSpace(space.path)
                                    }
                                )
                            }
                            if (state.spaces.isNotEmpty()) {
                                HorizontalDivider()
                            }
                            DropdownMenuItem(
                                leadingIcon = { Icon(Icons.Default.CreateNewFolder, contentDescription = null) },
                                text = { Text("New Local Space…") },
                                onClick = {
                                    showSpaceMenu = false
                                    showNewSpaceDialog = true
                                }
                            )
                            DropdownMenuItem(
                                leadingIcon = { Icon(Icons.Default.FolderOpen, contentDescription = null) },
                                text = { Text("Import Folder (SAF)…") },
                                onClick = {
                                    showSpaceMenu = false
                                    onImportSafFolder()
                                }
                            )
                        }
                    }
                },
                actions = {
                    IconButton(onClick = onOpenQuickOpen) {
                        Icon(Icons.Default.Search, contentDescription = "Open Quickly")
                    }
                }
            )
        },
        floatingActionButton = {
            if (state.activeSpace != null) {
                Box {
                    FloatingActionButton(onClick = { showCreateMenu = true }) {
                        Icon(Icons.Default.Add, contentDescription = "Create")
                    }
                    DropdownMenu(
                        expanded = showCreateMenu,
                        onDismissRequest = { showCreateMenu = false }
                    ) {
                        DropdownMenuItem(
                            leadingIcon = { Icon(Icons.Default.Description, contentDescription = null) },
                            text = { Text("New Markdown Note") },
                            onClick = {
                                showCreateMenu = false
                                onCreateNote(null)
                            }
                        )
                        DropdownMenuItem(
                            leadingIcon = { Icon(Icons.Default.Dashboard, contentDescription = null) },
                            text = { Text("New Canvas") },
                            onClick = {
                                showCreateMenu = false
                                onCreateCanvas(null)
                            }
                        )
                        DropdownMenuItem(
                            leadingIcon = { Icon(Icons.Default.CreateNewFolder, contentDescription = null) },
                            text = { Text("New Folder") },
                            onClick = {
                                showCreateMenu = false
                                onCreateFolder(null)
                            }
                        )
                    }
                }
            }
        }
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
        ) {
            if (state.folderBreadcrumbs.size > 1) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .horizontalScroll(rememberScrollState())
                        .padding(horizontal = 16.dp, vertical = 6.dp),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    state.folderBreadcrumbs.forEachIndexed { index, crumbPath ->
                        val label = if (index == 0) {
                            state.activeSpace?.name ?: File(crumbPath).name
                        } else {
                            File(crumbPath).name
                        }
                        AssistChip(
                            onClick = { onNavigateToFolder(crumbPath) },
                            label = { Text(label) }
                        )
                        if (index < state.folderBreadcrumbs.lastIndex) {
                            Icon(
                                Icons.Default.ChevronRight,
                                contentDescription = null,
                                modifier = Modifier.size(16.dp),
                                tint = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                    }
                }
            }

            if (state.activeSpace == null) {
                EmptySpacesView(
                    onCreateSpace = { showNewSpaceDialog = true },
                    onImportSafFolder = onImportSafFolder
                )
            } else if (state.entries.isEmpty()) {
                Box(
                    modifier = Modifier.fillMaxSize(),
                    contentAlignment = Alignment.Center
                ) {
                    Column(
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                        modifier = Modifier.padding(32.dp)
                    ) {
                        Icon(
                            Icons.Default.FolderOpen,
                            contentDescription = null,
                            modifier = Modifier.size(48.dp),
                            tint = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                        Text("Empty Folder", style = MaterialTheme.typography.titleMedium)
                        Text(
                            "Tap + to create a Markdown note, canvas, or subfolder.",
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                }
            } else {
                LazyColumn(
                    modifier = Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(bottom = 88.dp)
                ) {
                    items(state.entries, key = { it.path }) { entry ->
                        FileEntryRow(
                            entry = entry,
                            bookmarked = !entry.isDir && isBookmarked(entry.path),
                            onClick = { onOpenEntry(entry) },
                            onRename = { renamingEntry = entry },
                            onCreateNote = { onCreateNote(entry.path) },
                            onCreateCanvas = { onCreateCanvas(entry.path) },
                            onCreateFolder = { onCreateFolder(entry.path) },
                            onDuplicate = { onDuplicateEntry(entry) },
                            onTrash = { onTrashEntry(entry) },
                            onToggleBookmark = { onToggleBookmark(entry.path) }
                        )
                    }
                }
            }
        }
    }

    if (showNewSpaceDialog) {
        var name by remember { mutableStateOf("") }
        AlertDialog(
            onDismissRequest = { showNewSpaceDialog = false },
            title = { Text("New Space") },
            text = {
                OutlinedTextField(
                    value = name,
                    onValueChange = { name = it },
                    label = { Text("Space name") },
                    singleLine = true
                )
            },
            confirmButton = {
                TextButton(
                    enabled = name.isNotBlank(),
                    onClick = {
                        showNewSpaceDialog = false
                        onCreateSpace(name)
                    }
                ) { Text("Create") }
            },
            dismissButton = {
                TextButton(onClick = { showNewSpaceDialog = false }) { Text("Cancel") }
            }
        )
    }

    renamingEntry?.let { entry ->
        var updatedName by remember(entry.path) { mutableStateOf(entry.baseName) }
        AlertDialog(
            onDismissRequest = { renamingEntry = null },
            title = { Text("Rename") },
            text = {
                OutlinedTextField(
                    value = updatedName,
                    onValueChange = { updatedName = it },
                    label = { Text("Name") },
                    singleLine = true
                )
            },
            confirmButton = {
                TextButton(
                    enabled = updatedName.isNotBlank(),
                    onClick = {
                        val finalName = if (entry.visibleExtension.isNotEmpty() &&
                            !updatedName.endsWith(entry.visibleExtension, ignoreCase = true)
                        ) {
                            updatedName.trim() + entry.visibleExtension
                        } else {
                            updatedName.trim()
                        }
                        renamingEntry = null
                        onRenameEntry(entry, finalName)
                    }
                ) { Text("Rename") }
            },
            dismissButton = {
                TextButton(onClick = { renamingEntry = null }) { Text("Cancel") }
            }
        )
    }
}

@Composable
private fun EmptySpacesView(
    onCreateSpace: () -> Unit,
    onImportSafFolder: () -> Unit
) {
    Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier.padding(32.dp)
        ) {
            Text("No Space Open", style = MaterialTheme.typography.titleLarge)
            Text(
                "Create a local Space or import an existing folder via Storage Access Framework.",
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            Spacer(Modifier.height(4.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                OutlinedButton(onClick = onCreateSpace) {
                    Text("New Space")
                }
                OutlinedButton(onClick = onImportSafFolder) {
                    Text("Import Folder")
                }
            }
        }
    }
}

@Composable
private fun FileEntryRow(
    entry: FileEntryDto,
    bookmarked: Boolean,
    onClick: () -> Unit,
    onRename: () -> Unit,
    onCreateNote: () -> Unit,
    onCreateCanvas: () -> Unit,
    onCreateFolder: () -> Unit,
    onDuplicate: () -> Unit,
    onTrash: () -> Unit,
    onToggleBookmark: () -> Unit
) {
    var menuExpanded by remember { mutableStateOf(false) }
    // DropdownMenu has no cascading submenus, so "New" swaps the menu's content in place.
    var showNewSubmenu by remember { mutableStateOf(false) }
    val dismissMenu = {
        menuExpanded = false
        showNewSubmenu = false
    }
    val primaryColor = MaterialTheme.colorScheme.onSurface
    val fadedColor = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.6f)

    val formattedName = remember(entry.baseName, entry.visibleExtension, primaryColor, fadedColor) {
        buildAnnotatedString {
            withStyle(SpanStyle(color = primaryColor)) {
                append(entry.baseName)
            }
            if (entry.visibleExtension.isNotEmpty()) {
                withStyle(SpanStyle(color = fadedColor)) {
                    append(entry.visibleExtension)
                }
            }
        }
    }

    ListItem(
        modifier = Modifier.clickable(onClick = onClick),
        leadingContent = {
            Icon(
                imageVector = entryIcon(entry.kind),
                contentDescription = null,
                tint = if (entry.kind == EntryKindDto.FOLDER) {
                    MaterialTheme.colorScheme.primary
                } else {
                    MaterialTheme.colorScheme.onSurfaceVariant
                }
            )
        },
        headlineContent = {
            Text(
                text = formattedName,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        },
        trailingContent = {
            Box {
                IconButton(onClick = { menuExpanded = true }) {
                    Icon(Icons.Default.MoreVert, contentDescription = "More actions")
                }
                DropdownMenu(
                    expanded = menuExpanded,
                    onDismissRequest = dismissMenu
                ) {
                    if (showNewSubmenu) {
                        DropdownMenuItem(
                            leadingIcon = { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = null) },
                            text = { Text("New", color = MaterialTheme.colorScheme.onSurfaceVariant) },
                            onClick = { showNewSubmenu = false }
                        )
                        HorizontalDivider()
                        DropdownMenuItem(
                            leadingIcon = { Icon(Icons.Default.Description, contentDescription = null) },
                            text = { Text("Markdown file") },
                            onClick = {
                                dismissMenu()
                                onCreateNote()
                            }
                        )
                        DropdownMenuItem(
                            leadingIcon = { Icon(Icons.Default.Dashboard, contentDescription = null) },
                            text = { Text("Canvas file") },
                            onClick = {
                                dismissMenu()
                                onCreateCanvas()
                            }
                        )
                        DropdownMenuItem(
                            leadingIcon = { Icon(Icons.Default.CreateNewFolder, contentDescription = null) },
                            text = { Text("Folder") },
                            onClick = {
                                dismissMenu()
                                onCreateFolder()
                            }
                        )
                    } else {
                        if (entry.isDir) {
                            DropdownMenuItem(
                                leadingIcon = { Icon(Icons.Default.Add, contentDescription = null) },
                                trailingIcon = { Icon(Icons.Default.ChevronRight, contentDescription = null) },
                                text = { Text("New") },
                                onClick = { showNewSubmenu = true }
                            )
                            HorizontalDivider()
                        }
                        if (!entry.isDir) {
                            DropdownMenuItem(
                                leadingIcon = {
                                    Icon(
                                        if (bookmarked) Icons.Default.Bookmark else Icons.Default.BookmarkBorder,
                                        contentDescription = null
                                    )
                                },
                                text = { Text(if (bookmarked) "Remove Bookmark" else "Bookmark") },
                                onClick = {
                                    dismissMenu()
                                    onToggleBookmark()
                                }
                            )
                        }
                        DropdownMenuItem(
                            leadingIcon = { Icon(Icons.Default.DriveFileRenameOutline, contentDescription = null) },
                            text = { Text("Rename") },
                            onClick = {
                                dismissMenu()
                                onRename()
                            }
                        )
                        DropdownMenuItem(
                            leadingIcon = { Icon(Icons.Default.ContentCopy, contentDescription = null) },
                            text = { Text("Duplicate") },
                            onClick = {
                                dismissMenu()
                                onDuplicate()
                            }
                        )
                        DropdownMenuItem(
                            leadingIcon = { Icon(Icons.Default.Delete, contentDescription = null) },
                            text = { Text("Delete") },
                            onClick = {
                                dismissMenu()
                                onTrash()
                            }
                        )
                    }
                }
            }
        }
    )
}

fun entryIcon(kind: EntryKindDto): ImageVector = when (kind) {
    EntryKindDto.FOLDER -> Icons.Default.Folder
    EntryKindDto.MARKDOWN -> Icons.Default.Description
    EntryKindDto.CANVAS -> Icons.Default.Dashboard
    EntryKindDto.IMAGE -> Icons.Default.Image
    EntryKindDto.VIDEO -> Icons.Default.VideoFile
    EntryKindDto.FILE -> Icons.AutoMirrored.Filled.InsertDriveFile
}
