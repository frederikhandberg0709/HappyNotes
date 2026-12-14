package org.happynotes.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.BookmarkRemove
import androidx.compose.material.icons.filled.Clear
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import org.happynotes.data.NotesUiState
import org.happynotes.ffi.EntryKindDto

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun BookmarksScreen(
    state: NotesUiState,
    onFilterChange: (String) -> Unit,
    onOpenPath: (String, EntryKindDto) -> Unit,
    onRemoveBookmark: (String) -> Unit,
    modifier: Modifier = Modifier
) {
    val filtered = remember(state.bookmarks, state.bookmarkFilter) {
        val needle = state.bookmarkFilter.trim().lowercase()
        if (needle.isEmpty()) {
            state.bookmarks
        } else {
            state.bookmarks.filter {
                it.name.lowercase().contains(needle) || it.path.lowercase().contains(needle)
            }
        }
    }

    Scaffold(
        modifier = modifier,
        topBar = {
            TopAppBar(title = { Text("Bookmarks") })
        }
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
        ) {
            if (state.bookmarks.isNotEmpty()) {
                OutlinedTextField(
                    value = state.bookmarkFilter,
                    onValueChange = onFilterChange,
                    placeholder = { Text("Filter bookmarks…") },
                    leadingIcon = { Icon(Icons.Default.Search, contentDescription = null) },
                    trailingIcon = {
                        if (state.bookmarkFilter.isNotEmpty()) {
                            IconButton(onClick = { onFilterChange("") }) {
                                Icon(Icons.Default.Clear, contentDescription = "Clear filter")
                            }
                        }
                    },
                    singleLine = true,
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 8.dp)
                )
            }

            if (filtered.isEmpty()) {
                Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    Text(
                        text = if (state.bookmarks.isEmpty()) {
                            "No bookmarks in ${state.activeSpace?.name ?: "this Space"} yet."
                        } else {
                            "No matching bookmarks."
                        },
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            } else {
                LazyColumn(
                    modifier = Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(bottom = 24.dp)
                ) {
                    items(filtered, key = { it.absolutePath }) { bookmark ->
                        ListItem(
                            modifier = Modifier.clickable(enabled = bookmark.exists) {
                                onOpenPath(bookmark.absolutePath, bookmark.kind)
                            },
                            leadingContent = {
                                Icon(
                                    entryIcon(bookmark.kind),
                                    contentDescription = null,
                                    tint = if (bookmark.exists) {
                                        MaterialTheme.colorScheme.onSurfaceVariant
                                    } else {
                                        MaterialTheme.colorScheme.error
                                    }
                                )
                            },
                            headlineContent = {
                                Text(
                                    text = bookmark.name,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                            },
                            supportingContent = {
                                val subtitle = if (!bookmark.exists) {
                                    "Missing"
                                } else {
                                    bookmark.relativeDir.ifEmpty { state.activeSpace?.name.orEmpty() }
                                }
                                Text(subtitle, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            },
                            trailingContent = {
                                IconButton(onClick = { onRemoveBookmark(bookmark.absolutePath) }) {
                                    Icon(Icons.Default.BookmarkRemove, contentDescription = "Remove bookmark")
                                }
                            }
                        )
                    }
                }
            }
        }
    }
}
