package org.happynotes.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Clear
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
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
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import org.happynotes.data.NotesUiState
import org.happynotes.ffi.EntryKindDto
import org.happynotes.ffi.QuickOpenHitDto

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SearchScreen(
    state: NotesUiState,
    onQueryChange: (String) -> Unit,
    onToggleCurrentSpaceOnly: (Boolean) -> Unit,
    onToggleFileKind: (EntryKindDto) -> Unit,
    onOpenPath: (String, EntryKindDto?, Int?, Int?) -> Unit,
    onNavigateFolder: (String) -> Unit,
    modifier: Modifier = Modifier
) {
    Scaffold(
        modifier = modifier,
        topBar = {
            TopAppBar(title = { Text("Search") })
        }
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
        ) {
            OutlinedTextField(
                value = state.searchQuery,
                onValueChange = onQueryChange,
                placeholder = { Text("Search notes, canvases, and files…") },
                leadingIcon = { Icon(Icons.Default.Search, contentDescription = null) },
                trailingIcon = {
                    if (state.searchQuery.isNotEmpty()) {
                        IconButton(onClick = { onQueryChange("") }) {
                            Icon(Icons.Default.Clear, contentDescription = "Clear search")
                        }
                    }
                },
                singleLine = true,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 8.dp)
            )

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState())
                    .padding(horizontal = 16.dp, vertical = 4.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                FilterChip(
                    selected = state.searchCurrentSpaceOnly,
                    onClick = { onToggleCurrentSpaceOnly(!state.searchCurrentSpaceOnly) },
                    label = { Text("Current Space") }
                )
                listOf(
                    EntryKindDto.MARKDOWN to "Notes",
                    EntryKindDto.CANVAS to "Canvases",
                    EntryKindDto.IMAGE to "Images",
                    EntryKindDto.VIDEO to "Videos"
                ).forEach { (kind, label) ->
                    FilterChip(
                        selected = kind in state.searchFileKinds,
                        onClick = { onToggleFileKind(kind) },
                        label = { Text(label) }
                    )
                }
            }

            if (state.isSearching) {
                LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
            }

            val results = state.searchResults
            if (results == null) {
                Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    Text(
                        "Type to search across all your Spaces",
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            } else if (results.spaces.all { it.itemMatches.isEmpty() && it.contentGroups.isEmpty() }) {
                Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    Text(
                        "No matches found",
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            } else {
                val highlightBg = MaterialTheme.colorScheme.primaryContainer
                val highlightFg = MaterialTheme.colorScheme.onPrimaryContainer

                LazyColumn(
                    modifier = Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(bottom = 24.dp)
                ) {
                    results.spaces.forEach { spaceResult ->
                        if (spaceResult.itemMatches.isEmpty() && spaceResult.contentGroups.isEmpty()) {
                            return@forEach
                        }
                        item(key = "header_${spaceResult.spacePath}") {
                            Text(
                                text = spaceResult.spaceName,
                                style = MaterialTheme.typography.labelLarge,
                                color = MaterialTheme.colorScheme.primary,
                                modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 14.dp, bottom = 4.dp)
                            )
                        }

                        items(spaceResult.itemMatches, key = { "item_${spaceResult.spacePath}_${it.key}" }) { item ->
                            ListItem(
                                modifier = Modifier.clickable {
                                    if (item.isDir) {
                                        onNavigateFolder(item.path)
                                    } else {
                                        onOpenPath(item.path, item.kind, null, null)
                                    }
                                },
                                leadingContent = {
                                    Icon(entryIcon(item.kind), contentDescription = null)
                                },
                                headlineContent = {
                                    Text(item.name, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                },
                                supportingContent = item.relativeDir.takeIf { it.isNotEmpty() }?.let { dir ->
                                    { Text(dir, maxLines = 1, overflow = TextOverflow.Ellipsis) }
                                }
                            )
                        }

                        spaceResult.contentGroups.forEach { group ->
                            item(key = "group_${spaceResult.spacePath}_${group.key}") {
                                Column(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clickable {
                                            group.path?.let { p ->
                                                val first = group.matches.firstOrNull()
                                                onOpenPath(
                                                    p,
                                                    null,
                                                    first?.utf16Start?.toInt(),
                                                    first?.utf16End?.toInt()
                                                )
                                            }
                                        }
                                        .padding(horizontal = 16.dp, vertical = 10.dp)
                                ) {
                                    Text(
                                        text = group.name,
                                        style = MaterialTheme.typography.titleSmall,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                    group.matches.take(3).forEach { match ->
                                        val annotated = remember(match.snippet, match.highlightStart, match.highlightEnd) {
                                            buildAnnotatedString {
                                                val start = match.highlightStart.toInt().coerceIn(0, match.snippet.length)
                                                val end = match.highlightEnd.toInt().coerceIn(start, match.snippet.length)
                                                append(match.snippet.substring(0, start))
                                                withStyle(
                                                    SpanStyle(
                                                        background = highlightBg,
                                                        color = highlightFg,
                                                        fontWeight = FontWeight.SemiBold
                                                    )
                                                ) {
                                                    append(match.snippet.substring(start, end))
                                                }
                                                append(match.snippet.substring(end))
                                            }
                                        }
                                        Text(
                                            text = annotated,
                                            style = MaterialTheme.typography.bodySmall,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                                            maxLines = 2,
                                            overflow = TextOverflow.Ellipsis,
                                            modifier = Modifier.padding(top = 4.dp)
                                        )
                                    }
                                }
                                HorizontalDivider(modifier = Modifier.padding(horizontal = 16.dp))
                            }
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun QuickOpenSheet(
    spaceName: String?,
    hits: List<QuickOpenHitDto>,
    onQueryChange: (String) -> Unit,
    onSelectHit: (QuickOpenHitDto) -> Unit,
    onDismiss: () -> Unit
) {
    var query by remember { mutableStateOf("") }
    LaunchedEffect(Unit) {
        onQueryChange("")
    }

    ModalBottomSheet(onDismissRequest = onDismiss) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 8.dp)
        ) {
            OutlinedTextField(
                value = query,
                onValueChange = {
                    query = it
                    onQueryChange(it)
                },
                placeholder = {
                    Text(
                        if (spaceName != null) "Open quickly in $spaceName…" else "Open quickly…"
                    )
                },
                leadingIcon = { Icon(Icons.Default.Search, contentDescription = null) },
                singleLine = true,
                modifier = Modifier.fillMaxWidth()
            )

            LazyColumn(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(top = 8.dp),
                contentPadding = PaddingValues(bottom = 24.dp)
            ) {
                items(hits, key = { it.key }) { hit ->
                    ListItem(
                        modifier = Modifier.clickable {
                            onSelectHit(hit)
                            onDismiss()
                        },
                        headlineContent = { Text(hit.name, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                        supportingContent = hit.path?.let {
                            { Text(it, maxLines = 1, overflow = TextOverflow.Ellipsis) }
                        }
                    )
                }
            }
        }
    }
}
