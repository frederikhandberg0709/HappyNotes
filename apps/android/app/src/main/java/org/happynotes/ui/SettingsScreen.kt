package org.happynotes.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Slider
import androidx.compose.material3.Switch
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import org.happynotes.data.NotesUiState
import org.happynotes.ffi.MediaAlignmentDto
import org.happynotes.ffi.MediaFolderModeDto
import org.happynotes.ffi.SettingsDto
import org.happynotes.ffi.ThemeModeDto
import org.happynotes.ui.theme.parseHexColorOrNull
import kotlin.math.roundToInt

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun SettingsScreen(
    state: NotesUiState,
    onUpdateSettings: ((SettingsDto) -> SettingsDto) -> Unit,
    onValidateMediaFolder: (String) -> Result<String>,
    modifier: Modifier = Modifier
) {
    val settings = state.settings ?: return
    val constants = state.settingsConstants
    var folderDraft by remember(settings.general.mediaFolderPath) {
        mutableStateOf(settings.general.mediaFolderPath)
    }
    var folderError by remember { mutableStateOf<String?>(null) }

    Scaffold(
        modifier = modifier,
        topBar = { TopAppBar(title = { Text("Settings") }) }
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(20.dp)
        ) {
            // Appearance
            SectionHeader("Appearance")

            Text("Theme", style = MaterialTheme.typography.titleSmall)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                listOf(
                    ThemeModeDto.SYSTEM to "System",
                    ThemeModeDto.LIGHT to "Light",
                    ThemeModeDto.DARK to "Dark"
                ).forEach { (mode, label) ->
                    FilterChip(
                        selected = settings.appearance.theme == mode,
                        onClick = {
                            onUpdateSettings { current ->
                                current.copy(appearance = current.appearance.copy(theme = mode))
                            }
                        },
                        label = { Text(label) }
                    )
                }
            }

            Text("Accent Color", style = MaterialTheme.typography.titleSmall)
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(12.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                state.colorPresets.forEach { preset ->
                    val swatch = parseHexColorOrNull(preset.hex) ?: MaterialTheme.colorScheme.primary
                    val selected = settings.appearance.primaryColor.equals(preset.hex, ignoreCase = true)
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .size(36.dp)
                            .clip(CircleShape)
                            .background(swatch)
                            .border(
                                width = if (selected) 2.5.dp else 1.dp,
                                color = if (selected) MaterialTheme.colorScheme.onSurface else Color.Black.copy(alpha = 0.15f),
                                shape = CircleShape
                            )
                            .clickable {
                                onUpdateSettings { current ->
                                    current.copy(appearance = current.appearance.copy(primaryColor = preset.hex))
                                }
                            }
                    ) {
                        if (selected) {
                            Icon(
                                Icons.Default.Check,
                                contentDescription = preset.name,
                                tint = Color.White,
                                modifier = Modifier.size(18.dp)
                            )
                        }
                    }
                }
            }

            HorizontalDivider()

            // Markdown Editor
            SectionHeader("Markdown Editor")

            val minScale = constants?.minTextScale?.toFloat() ?: 0.75f
            val maxScale = constants?.maxTextScale?.toFloat() ?: 1.6f
            val scalePct = (settings.markdownEditor.textScale * 100).roundToInt()
            Text("Font Size ($scalePct%)", style = MaterialTheme.typography.titleSmall)
            Slider(
                value = settings.markdownEditor.textScale.toFloat().coerceIn(minScale, maxScale),
                onValueChange = { value ->
                    onUpdateSettings { current ->
                        current.copy(
                            markdownEditor = current.markdownEditor.copy(
                                textScale = value.toDouble()
                            )
                        )
                    }
                },
                valueRange = minScale..maxScale
            )

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text("Default Source Mode", style = MaterialTheme.typography.titleSmall)
                    Text(
                        "Open notes showing raw Markdown instead of Live Preview",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
                Switch(
                    checked = settings.markdownEditor.defaultSourceMode,
                    onCheckedChange = { checked ->
                        onUpdateSettings { current ->
                            current.copy(
                                markdownEditor = current.markdownEditor.copy(defaultSourceMode = checked)
                            )
                        }
                    }
                )
            }

            Text("Media Alignment", style = MaterialTheme.typography.titleSmall)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                listOf(
                    MediaAlignmentDto.LEFT to "Left",
                    MediaAlignmentDto.CENTER to "Center"
                ).forEach { (alignment, label) ->
                    FilterChip(
                        selected = settings.markdownEditor.mediaAlignment == alignment,
                        onClick = {
                            onUpdateSettings { current ->
                                current.copy(
                                    markdownEditor = current.markdownEditor.copy(mediaAlignment = alignment)
                                )
                            }
                        },
                        label = { Text(label) }
                    )
                }
            }

            HorizontalDivider()

            // Canvas
            SectionHeader("Canvas")

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text("Show Grid Dots", style = MaterialTheme.typography.titleSmall)
                    Text(
                        "Draw a grid of dots behind the objects on the canvas. The grid moves and zooms with the canvas.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
                Switch(
                    checked = settings.appearance.canvasGridDots,
                    onCheckedChange = { checked ->
                        onUpdateSettings { current ->
                            current.copy(appearance = current.appearance.copy(canvasGridDots = checked))
                        }
                    }
                )
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text("Object Guidelines", style = MaterialTheme.typography.titleSmall)
                    Text(
                        "Show alignment and equal-spacing guides and snap objects while moving or resizing.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
                Switch(
                    checked = settings.appearance.canvasObjectGuidelines,
                    onCheckedChange = { checked ->
                        onUpdateSettings { current ->
                            current.copy(appearance = current.appearance.copy(canvasObjectGuidelines = checked))
                        }
                    }
                )
            }

            val minRadius = constants?.minCanvasCornerRadius ?: 0
            val maxRadius = constants?.maxCanvasCornerRadius ?: 50
            val defaultRadius = constants?.defaultCanvasCornerRadius ?: 5
            val cornerRadius = settings.appearance.canvasCornerRadius.coerceIn(minRadius, maxRadius)
            Column {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text("Corner Radius ($cornerRadius%)", style = MaterialTheme.typography.titleSmall)
                    TextButton(
                        enabled = cornerRadius != defaultRadius,
                        onClick = {
                            onUpdateSettings { current ->
                                current.copy(appearance = current.appearance.copy(canvasCornerRadius = defaultRadius))
                            }
                        }
                    ) {
                        Text("Default")
                    }
                }
                Text(
                    "Round the corners of objects on the canvas. The radius is a percentage of the object's shorter side, so corners look the same at any size.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
                Slider(
                    value = cornerRadius.toFloat(),
                    onValueChange = { value ->
                        val percent = value.roundToInt()
                        if (percent != settings.appearance.canvasCornerRadius) {
                            onUpdateSettings { current ->
                                current.copy(appearance = current.appearance.copy(canvasCornerRadius = percent))
                            }
                        }
                    },
                    valueRange = minRadius.toFloat()..maxRadius.toFloat(),
                    steps = (maxRadius - minRadius - 1).coerceAtLeast(0)
                )
            }

            HorizontalDivider()

            // Media
            SectionHeader("Media Storage")
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                listOf(
                    MediaFolderModeDto.SPACE_SUBFOLDER to "Space Subfolder",
                    MediaFolderModeDto.SPACE_ROOT to "Space Root",
                    MediaFolderModeDto.CURRENT_FILE_FOLDER to "Same Folder",
                    MediaFolderModeDto.CURRENT_FILE_SUBFOLDER to "Local Subfolder"
                ).forEach { (mode, label) ->
                    FilterChip(
                        selected = settings.general.mediaFolderMode == mode,
                        onClick = {
                            onUpdateSettings { current ->
                                current.copy(general = current.general.copy(mediaFolderMode = mode))
                            }
                        },
                        label = { Text(label) }
                    )
                }
            }

            val usesSubfolder = settings.general.mediaFolderMode == MediaFolderModeDto.SPACE_SUBFOLDER ||
                settings.general.mediaFolderMode == MediaFolderModeDto.CURRENT_FILE_SUBFOLDER
            if (usesSubfolder) {
                OutlinedTextField(
                    value = folderDraft,
                    onValueChange = { raw ->
                        folderDraft = raw
                        val validation = onValidateMediaFolder(raw)
                        validation.onSuccess { normalized ->
                            folderError = null
                            onUpdateSettings { current ->
                                current.copy(general = current.general.copy(mediaFolderPath = normalized))
                            }
                        }.onFailure { err ->
                            folderError = err.message
                        }
                    },
                    label = { Text("Media Folder") },
                    isError = folderError != null,
                    supportingText = folderError?.let { msg -> { Text(msg) } },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth()
                )
            }

            HorizontalDivider()

            // About
            SectionHeader("About")
            Text("HappyNotes for Android", style = MaterialTheme.typography.titleSmall)
            Text(
                "Engine: notes-core ${state.coreVersion}",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            state.revisions?.let { rev ->
                Text(
                    "Revisions: S${rev.spaces} · W${rev.workspace} · B${rev.bookmarks} · C${rev.settings} · T${rev.tabs}",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }

            Spacer(Modifier.height(24.dp))
        }
    }
}

@Composable
private fun SectionHeader(title: String) {
    Text(
        text = title,
        style = MaterialTheme.typography.titleMedium,
        color = MaterialTheme.colorScheme.primary
    )
}
