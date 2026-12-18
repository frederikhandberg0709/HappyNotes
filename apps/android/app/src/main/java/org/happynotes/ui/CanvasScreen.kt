package org.happynotes.ui

import android.annotation.SuppressLint
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas as AndroidCanvas
import android.net.Uri
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.core.AnimationState
import androidx.compose.animation.core.animateDecay
import androidx.compose.animation.core.exponentialDecay
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateCentroid
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.OpenInNew
import androidx.compose.material.icons.automirrored.filled.Redo
import androidx.compose.material.icons.automirrored.filled.Undo
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.GridOn
import androidx.compose.material.icons.filled.Image
import androidx.compose.material.icons.filled.Language
import androidx.compose.material.icons.filled.Link
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Save
import androidx.compose.material.icons.filled.TextFields
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.happynotes.data.NotesViewModel
import org.happynotes.ffi.AlignmentGuideDto
import org.happynotes.ffi.CachedLinkPreviewDto
import org.happynotes.ffi.CanvasCardDto
import org.happynotes.ffi.CanvasPositionDto
import org.happynotes.ffi.CanvasSession
import org.happynotes.ffi.CanvasSizeDto
import org.happynotes.ffi.CanvasStateDto
import org.happynotes.ffi.EntryKindDto
import org.happynotes.ffi.GuideOrientationDto
import org.happynotes.ffi.GuideRectDto
import org.happynotes.ffi.NewCanvasCardDto
import org.happynotes.ffi.SpacingGuideDto
import org.happynotes.ui.theme.parseHexColorOrNull
import java.io.ByteArrayOutputStream
import java.io.File
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlin.math.sqrt

/** Coordinate conversion and viewport culling helpers for [CanvasScreen]. */
object CanvasViewportMath {
    const val MIN_ZOOM = 0.15f
    const val MAX_ZOOM = 4.0f

    fun screenToWorld(screenX: Float, screenY: Float, panX: Float, panY: Float, zoom: Float): Pair<Float, Float> {
        val safeZoom = zoom.coerceAtLeast(0.01f)
        return ((screenX - panX) / safeZoom) to ((screenY - panY) / safeZoom)
    }

    fun worldToScreen(worldX: Float, worldY: Float, panX: Float, panY: Float, zoom: Float): Pair<Float, Float> =
        (worldX * zoom + panX) to (worldY * zoom + panY)

    fun isRectVisible(
        worldX: Double,
        worldY: Double,
        worldW: Double,
        worldH: Double,
        viewportWidthPx: Int,
        viewportHeightPx: Int,
        panX: Float,
        panY: Float,
        zoom: Float,
        marginPx: Float = 240f
    ): Boolean {
        if (viewportWidthPx <= 0 || viewportHeightPx <= 0) return true
        val left = worldX.toFloat() * zoom + panX
        val top = worldY.toFloat() * zoom + panY
        val right = left + worldW.toFloat() * zoom
        val bottom = top + worldH.toFloat() * zoom
        return right >= -marginPx &&
            left <= viewportWidthPx + marginPx &&
            bottom >= -marginPx &&
            top <= viewportHeightPx + marginPx
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CanvasScreen(
    canvasPath: String,
    viewModel: NotesViewModel,
    onBack: () -> Unit,
    onOpenFile: (String, EntryKindDto) -> Unit
) {
    val scope = rememberCoroutineScope()
    val density = LocalDensity.current

    var session by remember(canvasPath) { mutableStateOf<CanvasSession?>(null) }
    var canvasState by remember(canvasPath) { mutableStateOf<CanvasStateDto?>(null) }
    var viewportSize by remember { mutableStateOf(IntSize.Zero) }
    var panX by remember(canvasPath) { mutableFloatStateOf(48f) }
    var panY by remember(canvasPath) { mutableFloatStateOf(96f) }
    var zoom by remember(canvasPath) { mutableFloatStateOf(1f) }
    var flingJob by remember(canvasPath) { mutableStateOf<Job?>(null) }
    var selectedCardId by remember(canvasPath) { mutableStateOf<String?>(null) }
    var editingTextCardId by remember(canvasPath) { mutableStateOf<String?>(null) }
    var activeWebCardIds by remember(canvasPath) { mutableStateOf<Set<String>>(emptySet()) }
    var alignmentGuides by remember(canvasPath) { mutableStateOf<List<AlignmentGuideDto>>(emptyList()) }
    var spacingGuides by remember(canvasPath) { mutableStateOf<List<SpacingGuideDto>>(emptyList()) }

    val dragOverrides = remember(canvasPath) { mutableStateMapOf<String, Pair<Float, Float>>() }
    val sizeOverrides = remember(canvasPath) { mutableStateMapOf<String, Pair<Float, Float>>() }
    val excerptCache = remember(canvasPath) { mutableStateMapOf<String, String>() }
    val linkPreviewCache = remember(canvasPath) { mutableStateMapOf<String, CachedLinkPreviewDto>() }
    val webSnapshotCache = remember(canvasPath) { mutableStateMapOf<String, String>() }

    var showAddMenu by remember { mutableStateOf(false) }
    var urlDialogIsWeb by remember { mutableStateOf<Boolean?>(null) }
    var relinkTargetCardId by remember { mutableStateOf<String?>(null) }
    var showConflictDialog by remember { mutableStateOf(false) }
    var autosaveNonce by remember(canvasPath) { mutableIntStateOf(0) }

    fun refreshState(active: CanvasSession) {
        runCatching {
            canvasState = active.state()
        }.onFailure { viewModel.reportError(it) }
    }

    suspend fun saveNow(active: CanvasSession) {
        if (!runCatching { active.isModified() }.getOrDefault(false)) return
        if (runCatching { active.diskChanged() }.getOrDefault(false)) {
            showConflictDialog = true
            return
        }
        runCatching {
            viewModel.saveCanvasSession(active)
            refreshState(active)
        }.onFailure { viewModel.reportError(it) }
    }

    val mediaPickerLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocument()
    ) { uri: Uri? ->
        if (uri == null) return@rememberLauncherForActivityResult
        val active = session ?: return@rememberLauncherForActivityResult
        scope.launch {
            val relinkId = relinkTargetCardId
            relinkTargetCardId = null
            runCatching {
                val imported = viewModel.importPickedMedia(uri, canvasPath)
                if (relinkId != null) {
                    active.relinkCard(relinkId, imported.path)
                } else {
                    val (wx, wy) = CanvasViewportMath.screenToWorld(
                        viewportSize.width / 2f,
                        viewportSize.height / 2f,
                        panX,
                        panY,
                        zoom
                    )
                    val newId = active.insertCard(
                        NewCanvasCardDto.File(imported.path),
                        CanvasPositionDto(wx.toDouble(), wy.toDouble()),
                        1.0
                    )
                    selectedCardId = newId
                }
                refreshState(active)
                autosaveNonce++
            }.onFailure { viewModel.reportError(it) }
        }
    }

    LaunchedEffect(canvasPath) {
        runCatching {
            val opened = viewModel.openCanvasSession(canvasPath)
            session = opened
            refreshState(opened)
        }.onFailure { viewModel.reportError(it) }
    }

    LaunchedEffect(autosaveNonce) {
        if (autosaveNonce == 0) return@LaunchedEffect
        delay(900)
        session?.let { saveNow(it) }
    }

    DisposableEffect(canvasPath) {
        onDispose {
            val active = session
            if (active != null) {
                runCatching {
                    if (active.isModified() && !active.diskChanged()) {
                        active.save()
                    }
                }
                viewModel.closeCanvasSession(active)
            }
        }
    }

    fun zoomToFit() {
        flingJob?.cancel()
        val state = canvasState ?: return
        val topLevel = state.cards.filter { it.folderId == null }
        if (topLevel.isEmpty() || viewportSize.width == 0 || viewportSize.height == 0) {
            zoom = 1f
            panX = viewportSize.width / 2f
            panY = viewportSize.height / 2f
            return
        }
        val minX = topLevel.minOf { it.position.x }.toFloat()
        val minY = topLevel.minOf { it.position.y }.toFloat()
        val maxX = topLevel.maxOf { it.position.x + it.size.width }.toFloat()
        val maxY = topLevel.maxOf { it.position.y + it.size.height }.toFloat()
        val w = (maxX - minX).coerceAtLeast(1f)
        val h = (maxY - minY).coerceAtLeast(1f)
        val pad = 96f
        val sx = (viewportSize.width - pad * 2) / w
        val sy = (viewportSize.height - pad * 2) / h
        val targetZoom = minOf(sx, sy, 1f).coerceIn(CanvasViewportMath.MIN_ZOOM, CanvasViewportMath.MAX_ZOOM)
        zoom = targetZoom
        panX = viewportSize.width / 2f - ((minX + maxX) / 2f) * targetZoom
        panY = viewportSize.height / 2f - ((minY + maxY) / 2f) * targetZoom
    }

    fun insertCardAtCenter(card: NewCanvasCardDto) {
        val active = session ?: return
        val (wx, wy) = CanvasViewportMath.screenToWorld(
            viewportSize.width / 2f,
            viewportSize.height / 2f,
            panX,
            panY,
            zoom
        )
        runCatching {
            val id = active.insertCard(card, CanvasPositionDto(wx.toDouble(), wy.toDouble()), 1.0)
            selectedCardId = id
            if (card is NewCanvasCardDto.Text) {
                editingTextCardId = id
            }
            refreshState(active)
            autosaveNonce++
        }.onFailure { viewModel.reportError(it) }
    }

    val displayName = remember(canvasPath) {
        val name = File(canvasPath).name
        if (name.endsWith(".canvas.json")) name.removeSuffix(".canvas.json") else File(canvasPath).nameWithoutExtension
    }
    val dotColor = MaterialTheme.colorScheme.onBackground.copy(alpha = 0.14f)
    val uiState by viewModel.uiState.collectAsState()
    val gridDotsShown = uiState.settings?.appearance?.canvasGridDots ?: true
    val cornerRadiusPercent = uiState.settings?.appearance?.canvasCornerRadius
        ?: uiState.settingsConstants?.defaultCanvasCornerRadius
        ?: 5

    Scaffold(
        topBar = {
            TopAppBar(
                navigationIcon = {
                    IconButton(onClick = {
                        scope.launch {
                            session?.let { saveNow(it) }
                            onBack()
                        }
                    }) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back")
                    }
                },
                title = {
                    Text(
                        text = if (canvasState?.isModified == true) "$displayName •" else displayName,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                },
                actions = {
                    Box {
                        IconButton(onClick = { showAddMenu = true }) {
                            Icon(Icons.Default.MoreVert, contentDescription = "Canvas options")
                        }
                        DropdownMenu(
                            expanded = showAddMenu,
                            onDismissRequest = { showAddMenu = false }
                        ) {
                            DropdownMenuItem(
                                leadingIcon = { Icon(Icons.Default.TextFields, contentDescription = null) },
                                text = { Text("Insert Text Card") },
                                onClick = {
                                    showAddMenu = false
                                    insertCardAtCenter(NewCanvasCardDto.Text(""))
                                }
                            )
                            DropdownMenuItem(
                                leadingIcon = { Icon(Icons.Default.Link, contentDescription = null) },
                                text = { Text("Insert Link Card…") },
                                onClick = {
                                    showAddMenu = false
                                    urlDialogIsWeb = false
                                }
                            )
                            DropdownMenuItem(
                                leadingIcon = { Icon(Icons.Default.Language, contentDescription = null) },
                                text = { Text("Insert Web Card…") },
                                onClick = {
                                    showAddMenu = false
                                    urlDialogIsWeb = true
                                }
                            )
                            DropdownMenuItem(
                                leadingIcon = { Icon(Icons.Default.Folder, contentDescription = null) },
                                text = { Text("Insert Folder") },
                                onClick = {
                                    showAddMenu = false
                                    insertCardAtCenter(NewCanvasCardDto.Folder)
                                }
                            )
                            DropdownMenuItem(
                                leadingIcon = { Icon(Icons.Default.Image, contentDescription = null) },
                                text = { Text("Import Photo / File…") },
                                onClick = {
                                    showAddMenu = false
                                    relinkTargetCardId = null
                                    mediaPickerLauncher.launch(arrayOf("image/*", "video/*", "*/*"))
                                }
                            )
                            HorizontalDivider()
                            DropdownMenuItem(
                                enabled = canvasState?.canUndo == true,
                                leadingIcon = { Icon(Icons.AutoMirrored.Filled.Undo, contentDescription = null) },
                                text = { Text("Undo") },
                                onClick = {
                                    showAddMenu = false
                                    session?.let { active ->
                                        if (runCatching { active.undo() }.getOrDefault(false)) {
                                            refreshState(active)
                                            autosaveNonce++
                                        }
                                    }
                                }
                            )
                            DropdownMenuItem(
                                enabled = canvasState?.canRedo == true,
                                leadingIcon = { Icon(Icons.AutoMirrored.Filled.Redo, contentDescription = null) },
                                text = { Text("Redo") },
                                onClick = {
                                    showAddMenu = false
                                    session?.let { active ->
                                        if (runCatching { active.redo() }.getOrDefault(false)) {
                                            refreshState(active)
                                            autosaveNonce++
                                        }
                                    }
                                }
                            )
                            HorizontalDivider()
                            DropdownMenuItem(
                                leadingIcon = { Icon(Icons.Default.GridOn, contentDescription = null) },
                                trailingIcon = if (gridDotsShown) {
                                    { Icon(Icons.Default.Check, contentDescription = "On") }
                                } else {
                                    null
                                },
                                text = { Text("Show Grid Dots") },
                                onClick = {
                                    showAddMenu = false
                                    viewModel.updateSettings { current ->
                                        current.copy(
                                            appearance = current.appearance.copy(canvasGridDots = !gridDotsShown)
                                        )
                                    }
                                }
                            )
                            HorizontalDivider()
                            DropdownMenuItem(
                                leadingIcon = { Icon(Icons.Default.Save, contentDescription = null) },
                                text = { Text("Save") },
                                onClick = {
                                    showAddMenu = false
                                    scope.launch { session?.let { saveNow(it) } }
                                }
                            )
                        }
                    }
                }
            )
        }
    ) { padding ->
        Box(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                .background(MaterialTheme.colorScheme.background)
                .onSizeChanged { viewportSize = it }
                .pointerInput(Unit) {
                    detectTapGestures(
                        onTap = {
                            selectedCardId = null
                            editingTextCardId = null
                        },
                        onLongPress = {
                            showAddMenu = true
                        },
                        onDoubleTap = { tapOffset ->
                            val (wx, wy) = CanvasViewportMath.screenToWorld(
                                tapOffset.x,
                                tapOffset.y,
                                panX,
                                panY,
                                zoom
                            )
                            val active = session ?: return@detectTapGestures
                            runCatching {
                                val id = active.insertCard(
                                    NewCanvasCardDto.Text(""),
                                    CanvasPositionDto(wx.toDouble(), wy.toDouble()),
                                    1.0
                                )
                                selectedCardId = id
                                editingTextCardId = id
                                refreshState(active)
                                autosaveNonce++
                            }
                        }
                    )
                }
                .pointerInput(Unit) {
                    awaitEachGesture {
                        val firstDown = awaitFirstDown(requireUnconsumed = false)
                        flingJob?.cancel()
                        val velocityTracker = VelocityTracker()
                        var cumulativePan = Offset.Zero
                        var lastTouchCount = 1
                        var didPinchInGesture = false
                        var moved = false
                        val touchSlop = viewConfiguration.touchSlop
                        var pastTouchSlop = false
                        var zoomAccum = 1f
                        var panAccum = Offset.Zero

                        velocityTracker.addPosition(firstDown.uptimeMillis, cumulativePan)

                        do {
                            val event = awaitPointerEvent()
                            val activeChanges = event.changes.filter { it.pressed }
                            val touchCount = activeChanges.size
                            if (touchCount == 0) break

                            if (touchCount >= 2) {
                                didPinchInGesture = true
                            }

                            val zoomChange = event.calculateZoom()
                            val panChange = event.calculatePan()
                            val centroid = event.calculateCentroid(useCurrent = false)

                            if (!pastTouchSlop) {
                                zoomAccum *= zoomChange
                                panAccum += panChange
                                val centroidSize = event.calculateCentroid(useCurrent = true)
                                val zoomMotion = abs(1f - zoomAccum) * 100f
                                if (panAccum.getDistance() > touchSlop || zoomMotion > touchSlop || (touchCount >= 2 && centroidSize != Offset.Unspecified)) {
                                    pastTouchSlop = true
                                }
                            }

                            if (pastTouchSlop) {
                                if (touchCount != lastTouchCount) {
                                    lastTouchCount = touchCount
                                    continue
                                }
                                if (didPinchInGesture && touchCount < 2) {
                                    // Suppress trailing 1-finger movement as fingers lift after pinching.
                                    lastTouchCount = touchCount
                                    continue
                                }
                                if (zoomChange != 1f || panChange != Offset.Zero) {
                                    moved = true
                                    val oldZoom = zoom
                                    val newZoom = (oldZoom * zoomChange).coerceIn(
                                        CanvasViewportMath.MIN_ZOOM,
                                        CanvasViewportMath.MAX_ZOOM
                                    )
                                    val factor = newZoom / oldZoom
                                    zoom = newZoom
                                    if (centroid != Offset.Unspecified && factor != 1f) {
                                        panX = centroid.x - (centroid.x - panX) * factor
                                        panY = centroid.y - (centroid.y - panY) * factor
                                    }
                                    if (!didPinchInGesture) {
                                        panX += panChange.x
                                        panY += panChange.y
                                        cumulativePan += panChange
                                        val uptime = activeChanges.maxOf { it.uptimeMillis }
                                        velocityTracker.addPosition(uptime, cumulativePan)
                                    }
                                    event.changes.forEach {
                                        if (it.positionChanged()) it.consume()
                                    }
                                }
                            }
                            lastTouchCount = touchCount
                        } while (event.changes.any { it.pressed })

                        if (moved && !didPinchInGesture) {
                            val velocity = velocityTracker.calculateVelocity()
                            val speed = sqrt(velocity.x * velocity.x + velocity.y * velocity.y)
                            if (speed >= 320f) {
                                val vx = (velocity.x * 0.65f).coerceIn(-3200f, 3200f)
                                val vy = (velocity.y * 0.65f).coerceIn(-3200f, 3200f)
                                val decay = exponentialDecay<Float>(frictionMultiplier = 2.6f)
                                flingJob = scope.launch {
                                    launch {
                                        var prev = 0f
                                        AnimationState(initialValue = 0f, initialVelocity = vx)
                                            .animateDecay(decay) {
                                                val delta = value - prev
                                                prev = value
                                                panX += delta
                                            }
                                    }
                                    launch {
                                        var prev = 0f
                                        AnimationState(initialValue = 0f, initialVelocity = vy)
                                            .animateDecay(decay) {
                                                val delta = value - prev
                                                prev = value
                                                panY += delta
                                            }
                                    }
                                }
                            }
                        }
                    }
                }
        ) {
            // 1. Adaptive dot-grid background ("Show Grid Dots")
            if (gridDotsShown) Canvas(modifier = Modifier.fillMaxSize()) {
                var step = 28f * density.density * zoom
                while (step < 32f) step *= 2f
                while (step > 128f) step /= 2f
                val radius = (1.1f * density.density * sqrt(zoom)).coerceIn(1.2f, 3.5f)
                val ox = ((panX % step) + step) % step
                val oy = ((panY % step) + step) % step
                var x = ox
                while (x <= size.width) {
                    var y = oy
                    while (y <= size.height) {
                        drawCircle(color = dotColor, radius = radius, center = Offset(x, y))
                        y += step
                    }
                    x += step
                }
            }

            // 2. Viewport-culled cards
            val state = canvasState
            if (state != null) {
                val folderCounts = remember(state.cards) {
                    state.cards.mapNotNull { it.folderId }.groupingBy { it }.eachCount()
                }
                val topLevelCards = remember(state.cards) {
                    state.cards.filter { it.folderId == null }.sortedBy { it.zIndex }
                }

                for (card in topLevelCards) {
                    val overridePos = dragOverrides[card.id]
                    val overrideSize = sizeOverrides[card.id]
                    val worldX = overridePos?.first?.toDouble() ?: card.position.x
                    val worldY = overridePos?.second?.toDouble() ?: card.position.y
                    val worldW = overrideSize?.first?.toDouble() ?: card.size.width
                    val worldH = overrideSize?.second?.toDouble() ?: card.size.height

                    val isSelected = selectedCardId == card.id
                    val isWebActive = card.id in activeWebCardIds
                    val isEditing = editingTextCardId == card.id

                    val visible = isSelected || isWebActive || isEditing || CanvasViewportMath.isRectVisible(
                        worldX = worldX,
                        worldY = worldY,
                        worldW = worldW,
                        worldH = worldH,
                        viewportWidthPx = viewportSize.width,
                        viewportHeightPx = viewportSize.height,
                        panX = panX,
                        panY = panY,
                        zoom = zoom
                    )
                    if (!visible) continue

                    val (sx, sy) = CanvasViewportMath.worldToScreen(
                        worldX.toFloat(),
                        worldY.toFloat(),
                        panX,
                        panY,
                        zoom
                    )
                    val widthDp = with(density) { (worldW.toFloat() * zoom).toDp() }
                    val heightDp = with(density) { (worldH.toFloat() * zoom).toDp() }

                    // Lazy-load markdown excerpt or cached web snapshot once
                    LaunchedEffect(card.id, card.relativePath) {
                        val active = session ?: return@LaunchedEffect
                        if ((card.kind == "markdown" || card.kind == "note") && card.relativePath != null && card.id !in excerptCache) {
                            val excerpt = withContext(Dispatchers.IO) {
                                runCatching { active.noteExcerpt(card.relativePath!!) }.getOrNull()
                            }
                            if (excerpt != null) excerptCache[card.id] = excerpt
                        }
                        if (card.kind == "web" && card.id !in webSnapshotCache) {
                            val snap = withContext(Dispatchers.IO) {
                                runCatching { active.webPreviewPath(card.id) }.getOrNull()
                            }
                            if (snap != null) webSnapshotCache[card.id] = snap
                        }
                    }

                    CanvasCardItem(
                        card = card,
                        isSelected = isSelected,
                        isEditingText = isEditing,
                        isWebActive = isWebActive,
                        excerpt = excerptCache[card.id],
                        linkPreview = linkPreviewCache[card.id],
                        webSnapshotPath = webSnapshotCache[card.id],
                        folderChildCount = folderCounts[card.id] ?: 0,
                        cornerRadiusPercent = cornerRadiusPercent,
                        modifier = Modifier
                            .offset { IntOffset(sx.roundToInt(), sy.roundToInt()) }
                            .size(width = widthDp, height = heightDp),
                        onSelect = {
                            selectedCardId = card.id
                            if (editingTextCardId != card.id) editingTextCardId = null
                        },
                        onDoubleTap = {
                            selectedCardId = card.id
                            when (card.kind) {
                                "text" -> editingTextCardId = card.id
                                "markdown", "note" -> card.resolvedPath?.let { onOpenFile(it, EntryKindDto.MARKDOWN) }
                                "image" -> card.resolvedPath?.let { onOpenFile(it, EntryKindDto.IMAGE) }
                                "video" -> card.resolvedPath?.let { onOpenFile(it, EntryKindDto.VIDEO) }
                                "web" -> activeWebCardIds = activeWebCardIds + card.id
                            }
                        },
                        onDragMove = { dragDeltaPx, phase ->
                            val active = session ?: return@CanvasCardItem
                            when (phase) {
                                DragPhase.START -> {
                                    selectedCardId = card.id
                                    val refs = topLevelCards.filter { it.id != card.id }.map {
                                        GuideRectDto(it.position.x, it.position.y, it.size.width, it.size.height)
                                    }
                                    // Settings ▸ Canvas ▸ Object Guidelines.
                                    if (uiState.settings?.appearance?.canvasObjectGuidelines != false) {
                                        runCatching { active.beginGuideSession(refs) }
                                    }
                                    dragOverrides[card.id] = card.position.x.toFloat() to card.position.y.toFloat()
                                }
                                DragPhase.MOVE -> {
                                    val current = dragOverrides[card.id]
                                        ?: (card.position.x.toFloat() to card.position.y.toFloat())
                                    val rawX = current.first + dragDeltaPx.x / zoom
                                    val rawY = current.second + dragDeltaPx.y / zoom
                                    val threshold = 6.0 / zoom.coerceAtLeast(0.25f)
                                    val snapped = if (uiState.settings?.appearance?.canvasObjectGuidelines == false) null else runCatching {
                                        active.snapMove(
                                            GuideRectDto(rawX.toDouble(), rawY.toDouble(), card.size.width, card.size.height),
                                            threshold
                                        )
                                    }.getOrNull()
                                    if (snapped != null) {
                                        dragOverrides[card.id] = snapped.x.toFloat() to snapped.y.toFloat()
                                        alignmentGuides = snapped.alignmentGuides
                                        spacingGuides = snapped.spacingGuides
                                    } else {
                                        dragOverrides[card.id] = rawX to rawY
                                    }
                                }
                                DragPhase.END -> {
                                    runCatching { active.endGuideSession() }
                                    alignmentGuides = emptyList()
                                    spacingGuides = emptyList()
                                    val finalPos = dragOverrides.remove(card.id)
                                    if (finalPos != null) {
                                        val dx = finalPos.first.toDouble() - card.position.x
                                        val dy = finalPos.second.toDouble() - card.position.y
                                        if (abs(dx) > 0.5 || abs(dy) > 0.5) {
                                            runCatching {
                                                active.moveCards(listOf(card.id), CanvasPositionDto(dx, dy))
                                                refreshState(active)
                                                autosaveNonce++
                                            }
                                        }
                                    }
                                }
                            }
                        },
                        onDragResize = { dragDeltaPx, phase ->
                            val active = session ?: return@CanvasCardItem
                            when (phase) {
                                DragPhase.START -> {
                                    val refs = topLevelCards.filter { it.id != card.id }.map {
                                        GuideRectDto(it.position.x, it.position.y, it.size.width, it.size.height)
                                    }
                                    if (uiState.settings?.appearance?.canvasObjectGuidelines != false) {
                                        runCatching { active.beginGuideSession(refs) }
                                    }
                                    sizeOverrides[card.id] = card.size.width.toFloat() to card.size.height.toFloat()
                                }
                                DragPhase.MOVE -> {
                                    val current = sizeOverrides[card.id]
                                        ?: (card.size.width.toFloat() to card.size.height.toFloat())
                                    val rawW = (current.first + dragDeltaPx.x / zoom).coerceAtLeast(120f)
                                    val rawH = (current.second + dragDeltaPx.y / zoom).coerceAtLeast(80f)
                                    val threshold = 6.0 / zoom.coerceAtLeast(0.25f)
                                    val snapped = if (uiState.settings?.appearance?.canvasObjectGuidelines == false) null else runCatching {
                                        active.snapFreeResize(
                                            GuideRectDto(card.position.x, card.position.y, rawW.toDouble(), rawH.toDouble()),
                                            edgeX = 1,
                                            edgeY = 1,
                                            minWidth = 120.0,
                                            minHeight = 80.0,
                                            threshold = threshold
                                        )
                                    }.getOrNull()
                                    if (snapped != null) {
                                        sizeOverrides[card.id] = snapped.width.toFloat() to snapped.height.toFloat()
                                        alignmentGuides = snapped.alignmentGuides
                                        spacingGuides = snapped.spacingGuides
                                    } else {
                                        sizeOverrides[card.id] = rawW to rawH
                                    }
                                }
                                DragPhase.END -> {
                                    runCatching { active.endGuideSession() }
                                    alignmentGuides = emptyList()
                                    spacingGuides = emptyList()
                                    val finalSize = sizeOverrides.remove(card.id)
                                    if (finalSize != null) {
                                        runCatching {
                                            active.setGeometry(
                                                card.id,
                                                card.position,
                                                CanvasSizeDto(finalSize.first.toDouble(), finalSize.second.toDouble())
                                            )
                                            refreshState(active)
                                            autosaveNonce++
                                        }
                                    }
                                }
                            }
                        },
                        onCommitText = { newText ->
                            val active = session ?: return@CanvasCardItem
                            editingTextCardId = null
                            runCatching {
                                active.updateTextCard(card.id, newText, null, null, null)
                                refreshState(active)
                                autosaveNonce++
                            }
                        },
                        onFetchLinkPreview = {
                            val url = card.url ?: return@CanvasCardItem
                            scope.launch {
                                runCatching {
                                    val preview = viewModel.fetchLinkPreview(url)
                                    linkPreviewCache[card.id] = preview
                                }.onFailure { viewModel.reportError(it) }
                            }
                        },
                        onActivateWeb = { activeWebCardIds = activeWebCardIds + card.id },
                        onDeactivateWeb = { pngBytes ->
                            activeWebCardIds = activeWebCardIds - card.id
                            val active = session ?: return@CanvasCardItem
                            if (pngBytes != null) {
                                scope.launch {
                                    val saved = withContext(Dispatchers.IO) {
                                        runCatching { active.saveWebPreviewBytes(card.id, pngBytes) }.getOrNull()
                                    }
                                    if (saved != null) webSnapshotCache[card.id] = saved
                                }
                            }
                        },
                        onUpdateWebUrl = { updatedUrl ->
                            val active = session ?: return@CanvasCardItem
                            runCatching {
                                active.updateWebCard(card.id, updatedUrl, null, null)
                                refreshState(active)
                                autosaveNonce++
                            }
                        },
                        onRelinkMissing = {
                            relinkTargetCardId = card.id
                            mediaPickerLauncher.launch(arrayOf("*/*"))
                        },
                        onDuplicate = {
                            val active = session ?: return@CanvasCardItem
                            runCatching {
                                val dup = active.duplicateCard(card.id)
                                if (dup != null) selectedCardId = dup
                                refreshState(active)
                                autosaveNonce++
                            }
                        },
                        onDelete = {
                            val active = session ?: return@CanvasCardItem
                            runCatching {
                                active.removeCards(listOf(card.id))
                                if (selectedCardId == card.id) selectedCardId = null
                                refreshState(active)
                                autosaveNonce++
                            }
                        },
                        onUngroupFolder = {
                            val active = session ?: return@CanvasCardItem
                            runCatching {
                                active.ungroupCards(listOf(card.id))
                                refreshState(active)
                                autosaveNonce++
                            }
                        }
                    )
                }
            }

            // 3. Snapping alignment & spacing guides overlay
            if (alignmentGuides.isNotEmpty() || spacingGuides.isNotEmpty()) {
                Canvas(modifier = Modifier.fillMaxSize()) {
                    val alignColor = Color(0xFFE91E63)
                    val spaceColor = Color(0xFFFF9800)

                    for (g in alignmentGuides) {
                        val (sx, sy) = when (g.orientation) {
                            GuideOrientationDto.VERTICAL ->
                                CanvasViewportMath.worldToScreen(g.position.toFloat(), g.start.toFloat(), panX, panY, zoom)
                            GuideOrientationDto.HORIZONTAL ->
                                CanvasViewportMath.worldToScreen(g.start.toFloat(), g.position.toFloat(), panX, panY, zoom)
                        }
                        val (ex, ey) = when (g.orientation) {
                            GuideOrientationDto.VERTICAL ->
                                CanvasViewportMath.worldToScreen(g.position.toFloat(), g.end.toFloat(), panX, panY, zoom)
                            GuideOrientationDto.HORIZONTAL ->
                                CanvasViewportMath.worldToScreen(g.end.toFloat(), g.position.toFloat(), panX, panY, zoom)
                        }
                        drawLine(color = alignColor, start = Offset(sx, sy), end = Offset(ex, ey), strokeWidth = 2f)
                    }

                    for (g in spacingGuides) {
                        val (sx, sy) = when (g.orientation) {
                            GuideOrientationDto.HORIZONTAL ->
                                CanvasViewportMath.worldToScreen(g.start.toFloat(), g.crossPosition.toFloat(), panX, panY, zoom)
                            GuideOrientationDto.VERTICAL ->
                                CanvasViewportMath.worldToScreen(g.crossPosition.toFloat(), g.start.toFloat(), panX, panY, zoom)
                        }
                        val (ex, ey) = when (g.orientation) {
                            GuideOrientationDto.HORIZONTAL ->
                                CanvasViewportMath.worldToScreen(g.end.toFloat(), g.crossPosition.toFloat(), panX, panY, zoom)
                            GuideOrientationDto.VERTICAL ->
                                CanvasViewportMath.worldToScreen(g.crossPosition.toFloat(), g.end.toFloat(), panX, panY, zoom)
                        }
                        drawLine(color = spaceColor, start = Offset(sx, sy), end = Offset(ex, ey), strokeWidth = 2.5f)
                    }
                }
            }

            // 4. Compact floating zoom pill
            Surface(
                shape = RoundedCornerShape(22.dp),
                tonalElevation = 6.dp,
                shadowElevation = 6.dp,
                border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline.copy(alpha = 0.4f)),
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .padding(bottom = 16.dp)
            ) {
                TextButton(
                    onClick = { zoomToFit() },
                    modifier = Modifier.padding(horizontal = 4.dp)
                ) {
                    Text("${(zoom * 100).roundToInt()}%")
                }
            }
        }
    }

    // URL dialog for Link / Web card
    urlDialogIsWeb?.let { isWeb ->
        var rawUrl by remember { mutableStateOf("") }
        AlertDialog(
            onDismissRequest = { urlDialogIsWeb = null },
            title = { Text(if (isWeb) "New Web Card" else "New Link Card") },
            text = {
                OutlinedTextField(
                    value = rawUrl,
                    onValueChange = { rawUrl = it },
                    label = { Text("https://example.com") },
                    singleLine = true
                )
            },
            confirmButton = {
                TextButton(
                    enabled = rawUrl.isNotBlank(),
                    onClick = {
                        val trimmed = rawUrl.trim()
                        val normalized = if ("://" in trimmed) trimmed else "https://$trimmed"
                        urlDialogIsWeb = null
                        insertCardAtCenter(
                            if (isWeb) NewCanvasCardDto.Web(normalized) else NewCanvasCardDto.Link(normalized)
                        )
                    }
                ) { Text("Add") }
            },
            dismissButton = {
                TextButton(onClick = { urlDialogIsWeb = null }) { Text("Cancel") }
            }
        )
    }

    if (showConflictDialog) {
        AlertDialog(
            onDismissRequest = { showConflictDialog = false },
            title = { Text("Canvas Changed on Disk") },
            text = { Text("This canvas was modified outside HappyNotes. Reload from disk or save a copy?") },
            confirmButton = {
                TextButton(onClick = {
                    showConflictDialog = false
                    scope.launch {
                        val active = session ?: return@launch
                        val file = File(canvasPath)
                        val copyPath = File(
                            file.parentFile,
                            "Canvas Conflict ${System.currentTimeMillis() / 1000}.canvas.json"
                        ).absolutePath
                        runCatching { viewModel.saveCanvasSessionAs(active, copyPath) }
                            .onFailure { viewModel.reportError(it) }
                    }
                }) { Text("Save Copy") }
            },
            dismissButton = {
                TextButton(onClick = {
                    showConflictDialog = false
                    scope.launch {
                        session?.let { viewModel.closeCanvasSession(it) }
                        runCatching {
                            val reopened = viewModel.openCanvasSession(canvasPath)
                            session = reopened
                            refreshState(reopened)
                        }.onFailure { viewModel.reportError(it) }
                    }
                }) { Text("Reload") }
            }
        )
    }
}

private enum class DragPhase { START, MOVE, END }

@SuppressLint("SetJavaScriptEnabled")
@Composable
private fun CanvasCardItem(
    card: CanvasCardDto,
    isSelected: Boolean,
    isEditingText: Boolean,
    isWebActive: Boolean,
    excerpt: String?,
    linkPreview: CachedLinkPreviewDto?,
    webSnapshotPath: String?,
    folderChildCount: Int,
    cornerRadiusPercent: Int,
    modifier: Modifier,
    onSelect: () -> Unit,
    onDoubleTap: () -> Unit,
    onDragMove: (Offset, DragPhase) -> Unit,
    onDragResize: (Offset, DragPhase) -> Unit,
    onCommitText: (String) -> Unit,
    onFetchLinkPreview: () -> Unit,
    onActivateWeb: () -> Unit,
    onDeactivateWeb: (ByteArray?) -> Unit,
    onUpdateWebUrl: (String) -> Unit,
    onRelinkMissing: () -> Unit,
    onDuplicate: () -> Unit,
    onDelete: () -> Unit,
    onUngroupFolder: () -> Unit
) {
    val bgColor = parseHexColorOrNull(card.backgroundColor) ?: MaterialTheme.colorScheme.surface
    val borderColor = if (isSelected) {
        MaterialTheme.colorScheme.primary
    } else {
        parseHexColorOrNull(card.borderColor) ?: MaterialTheme.colorScheme.outline.copy(alpha = 0.5f)
    }

    Box(modifier = modifier) {
        Surface(
            // Like desktop: a share of the shorter side, so corners look the same at any
            // size and zoom. Folders keep their own shape.
            shape = if (card.kind == "folder") {
                RoundedCornerShape(12.dp)
            } else {
                RoundedCornerShape(percent = cornerRadiusPercent.coerceIn(0, 50))
            },
            color = bgColor,
            border = BorderStroke(if (isSelected) 2.dp else 1.dp, borderColor),
            shadowElevation = if (isSelected) 6.dp else 2.dp,
            modifier = Modifier
                .fillMaxSize()
                .pointerInput(card.id, isWebActive, isEditingText) {
                    if (!isWebActive && !isEditingText) {
                        detectTapGestures(
                            onTap = { onSelect() },
                            onDoubleTap = { onDoubleTap() }
                        )
                    }
                }
                .pointerInput(card.id, isSelected, isWebActive, isEditingText) {
                    // Objects must be selected first before dragging moves them;
                    // dragging an unselected card falls through to pan the canvas.
                    if (isSelected && !isWebActive && !isEditingText) {
                        detectDragGestures(
                            onDragStart = { onDragMove(Offset.Zero, DragPhase.START) },
                            onDragEnd = { onDragMove(Offset.Zero, DragPhase.END) },
                            onDragCancel = { onDragMove(Offset.Zero, DragPhase.END) },
                            onDrag = { change, dragAmount ->
                                change.consume()
                                onDragMove(dragAmount, DragPhase.MOVE)
                            }
                        )
                    }
                }
        ) {
            when (card.kind) {
                "text" -> {
                    var draft by remember(card.id, card.markdownSource) {
                        mutableStateOf(card.markdownSource.orEmpty())
                    }
                    if (isEditingText) {
                        Column(modifier = Modifier.fillMaxSize().padding(10.dp)) {
                            BasicTextField(
                                value = draft,
                                onValueChange = { draft = it },
                                textStyle = TextStyle(
                                    color = MaterialTheme.colorScheme.onSurface,
                                    fontSize = (card.fontSizePoints?.toFloat() ?: 14f).sp
                                ),
                                cursorBrush = SolidColor(MaterialTheme.colorScheme.primary),
                                modifier = Modifier.weight(1f).fillMaxWidth()
                            )
                            TextButton(
                                onClick = { onCommitText(draft) },
                                modifier = Modifier.align(Alignment.End)
                            ) { Text("Done") }
                        }
                    } else {
                        Text(
                            text = card.markdownSource?.ifBlank { "Double-tap to edit" } ?: "Double-tap to edit",
                            style = MaterialTheme.typography.bodyMedium,
                            fontSize = (card.fontSizePoints?.toFloat() ?: 14f).sp,
                            color = MaterialTheme.colorScheme.onSurface,
                            modifier = Modifier.padding(12.dp)
                        )
                    }
                }

                "image", "video" -> {
                    val resolved = card.resolvedPath
                    if (resolved == null) {
                        MissingAssetCardContent(
                            label = card.title ?: card.relativePath ?: "Missing Media",
                            onRelink = onRelinkMissing
                        )
                    } else {
                        val bitmap = rememberDecodedBitmap(resolved)
                        Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                            if (bitmap != null) {
                                Image(
                                    bitmap = bitmap.asImageBitmap(),
                                    contentDescription = card.title,
                                    contentScale = ContentScale.Crop,
                                    modifier = Modifier.fillMaxSize()
                                )
                            } else {
                                Icon(Icons.Default.Image, contentDescription = null, modifier = Modifier.size(36.dp))
                            }
                            if (card.kind == "video") {
                                Surface(shape = CircleShape, color = Color.Black.copy(alpha = 0.6f)) {
                                    Icon(
                                        Icons.Default.PlayArrow,
                                        contentDescription = "Play video",
                                        tint = Color.White,
                                        modifier = Modifier.padding(8.dp)
                                    )
                                }
                            }
                        }
                    }
                }

                "markdown", "note" -> {
                    val resolved = card.resolvedPath
                    if (resolved == null) {
                        MissingAssetCardContent(
                            label = card.title ?: card.relativePath ?: "Missing Note",
                            onRelink = onRelinkMissing
                        )
                    } else {
                        Column(
                            modifier = Modifier.fillMaxSize().padding(12.dp),
                            verticalArrangement = Arrangement.spacedBy(6.dp)
                        ) {
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                Icon(Icons.Default.Description, contentDescription = null, modifier = Modifier.size(16.dp))
                                Text(
                                    text = card.title?.ifEmpty { null } ?: File(resolved).nameWithoutExtension,
                                    style = MaterialTheme.typography.titleSmall,
                                    fontWeight = FontWeight.SemiBold,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                            Text(
                                text = excerpt?.ifBlank { null } ?: "Double-tap to open note",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f)
                            )
                        }
                    }
                }

                "link" -> {
                    val url = card.url.orEmpty()
                    Column(
                        modifier = Modifier.fillMaxSize().padding(12.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        linkPreview?.imagePath?.takeIf { it.isNotEmpty() }?.let { imgPath ->
                            rememberDecodedBitmap(imgPath)?.let { bmp ->
                                Image(
                                    bitmap = bmp.asImageBitmap(),
                                    contentDescription = null,
                                    contentScale = ContentScale.Crop,
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .height(72.dp)
                                        .clip(RoundedCornerShape(8.dp))
                                )
                            }
                        }
                        Text(
                            text = linkPreview?.title?.ifEmpty { null } ?: card.title ?: url,
                            style = MaterialTheme.typography.titleSmall,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis
                        )
                        Text(
                            text = linkPreview?.website?.ifEmpty { null } ?: url,
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                        if (linkPreview == null) {
                            Spacer(Modifier.weight(1f))
                            FilledTonalButton(onClick = onFetchLinkPreview) {
                                Text("Fetch Preview", fontSize = 12.sp)
                            }
                        }
                    }
                }

                "web" -> {
                    val initialUrl = card.url.orEmpty()
                    if (isWebActive) {
                        var webViewRef by remember { mutableStateOf<WebView?>(null) }
                        var currentUrl by remember(initialUrl) { mutableStateOf(initialUrl) }
                        Column(modifier = Modifier.fillMaxSize()) {
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .background(MaterialTheme.colorScheme.surfaceVariant)
                                    .padding(horizontal = 8.dp, vertical = 2.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Text(
                                    text = currentUrl,
                                    style = MaterialTheme.typography.labelSmall,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f)
                                )
                                IconButton(
                                    onClick = { webViewRef?.reload() },
                                    modifier = Modifier.size(28.dp)
                                ) { Icon(Icons.Default.Refresh, contentDescription = "Reload", modifier = Modifier.size(16.dp)) }
                                IconButton(
                                    onClick = {
                                        val pngBytes = webViewRef?.let { captureViewAsPng(it) }
                                        onDeactivateWeb(pngBytes)
                                    },
                                    modifier = Modifier.size(28.dp)
                                ) { Icon(Icons.Default.Close, contentDescription = "Pause web view", modifier = Modifier.size(16.dp)) }
                            }
                            AndroidView(
                                factory = { ctx ->
                                    WebView(ctx).apply {
                                        settings.javaScriptEnabled = true
                                        settings.domStorageEnabled = true
                                        webViewClient = object : WebViewClient() {
                                            override fun shouldOverrideUrlLoading(
                                                view: WebView?,
                                                request: WebResourceRequest?
                                            ): Boolean = false

                                            override fun onPageFinished(view: WebView?, url: String?) {
                                                if (!url.isNullOrBlank()) {
                                                    currentUrl = url
                                                    if (url != initialUrl) onUpdateWebUrl(url)
                                                }
                                            }
                                        }
                                        loadUrl(initialUrl)
                                        webViewRef = this
                                    }
                                },
                                modifier = Modifier.weight(1f).fillMaxWidth()
                            )
                        }
                    } else {
                        Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                            webSnapshotPath?.let { path ->
                                rememberDecodedBitmap(path)?.let { bmp ->
                                    Image(
                                        bitmap = bmp.asImageBitmap(),
                                        contentDescription = null,
                                        contentScale = ContentScale.Crop,
                                        modifier = Modifier.fillMaxSize()
                                    )
                                }
                            }
                            Surface(
                                shape = RoundedCornerShape(12.dp),
                                color = MaterialTheme.colorScheme.surface.copy(alpha = 0.9f),
                                tonalElevation = 4.dp
                            ) {
                                Column(
                                    horizontalAlignment = Alignment.CenterHorizontally,
                                    verticalArrangement = Arrangement.spacedBy(6.dp),
                                    modifier = Modifier.padding(12.dp)
                                ) {
                                    Icon(Icons.Default.Language, contentDescription = null)
                                    Text(
                                        text = card.title?.ifEmpty { null } ?: initialUrl,
                                        style = MaterialTheme.typography.labelMedium,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                    Button(onClick = onActivateWeb) {
                                        Text("Load Page", fontSize = 12.sp)
                                    }
                                }
                            }
                        }
                    }
                }

                "folder" -> {
                    Column(
                        modifier = Modifier.fillMaxSize().padding(12.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.Center
                    ) {
                        Icon(
                            Icons.Default.Folder,
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.primary,
                            modifier = Modifier.size(32.dp)
                        )
                        Text(
                            text = card.title?.ifEmpty { null } ?: "Folder",
                            style = MaterialTheme.typography.titleSmall,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                        Text(
                            text = if (folderChildCount == 1) "1 card" else "$folderChildCount cards",
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                        if (folderChildCount > 0) {
                            TextButton(onClick = onUngroupFolder) { Text("Ungroup") }
                        }
                    }
                }

                else -> {
                    Text(card.title ?: card.kind, modifier = Modifier.padding(12.dp))
                }
            }
        }

        // Selected card action strip + bottom-right resize handle
        if (isSelected && !isEditingText) {
            Surface(
                shape = RoundedCornerShape(16.dp),
                tonalElevation = 4.dp,
                shadowElevation = 4.dp,
                modifier = Modifier
                    .align(Alignment.TopEnd)
                    .offset(y = (-36).dp)
            ) {
                Row {
                    if (card.kind == "markdown" || card.kind == "note" || card.kind == "image" || card.kind == "video") {
                        IconButton(onClick = onDoubleTap, modifier = Modifier.size(32.dp)) {
                            Icon(Icons.AutoMirrored.Filled.OpenInNew, contentDescription = "Open", modifier = Modifier.size(16.dp))
                        }
                    }
                    IconButton(onClick = onDuplicate, modifier = Modifier.size(32.dp)) {
                        Icon(Icons.Default.ContentCopy, contentDescription = "Duplicate", modifier = Modifier.size(16.dp))
                    }
                    IconButton(onClick = onDelete, modifier = Modifier.size(32.dp)) {
                        Icon(Icons.Default.Delete, contentDescription = "Delete", modifier = Modifier.size(16.dp))
                    }
                }
            }

            Box(
                modifier = Modifier
                    .align(Alignment.BottomEnd)
                    .size(22.dp)
                    .offset(x = 8.dp, y = 8.dp)
                    .clip(CircleShape)
                    .background(MaterialTheme.colorScheme.primary)
                    .pointerInput(card.id) {
                        detectDragGestures(
                            onDragStart = { onDragResize(Offset.Zero, DragPhase.START) },
                            onDragEnd = { onDragResize(Offset.Zero, DragPhase.END) },
                            onDragCancel = { onDragResize(Offset.Zero, DragPhase.END) },
                            onDrag = { change, amount ->
                                change.consume()
                                onDragResize(amount, DragPhase.MOVE)
                            }
                        )
                    }
            )
        }
    }
}

@Composable
private fun MissingAssetCardContent(label: String, onRelink: () -> Unit) {
    Column(
        modifier = Modifier.fillMaxSize().padding(12.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center
    ) {
        Text(label, style = MaterialTheme.typography.titleSmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Text("File not found", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.error)
        Spacer(Modifier.height(6.dp))
        FilledTonalButton(onClick = onRelink) {
            Text("Relink…", fontSize = 12.sp)
        }
    }
}

@Composable
private fun rememberDecodedBitmap(path: String): Bitmap? {
    var bitmap by remember(path) { mutableStateOf<Bitmap?>(null) }
    LaunchedEffect(path) {
        bitmap = withContext(Dispatchers.IO) {
            runCatching {
                val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeFile(path, opts)
                val longest = maxOf(opts.outWidth, opts.outHeight)
                var sample = 1
                while (longest / sample > 1024) sample *= 2
                BitmapFactory.decodeFile(path, BitmapFactory.Options().apply { inSampleSize = sample })
            }.getOrNull()
        }
    }
    return bitmap
}

private fun captureViewAsPng(view: WebView): ByteArray? {
    if (view.width <= 0 || view.height <= 0) return null
    return runCatching {
        val bitmap = Bitmap.createBitmap(view.width.coerceAtMost(800), view.height.coerceAtMost(800), Bitmap.Config.ARGB_8888)
        val canvas = AndroidCanvas(bitmap)
        val scale = minOf(bitmap.width.toFloat() / view.width, bitmap.height.toFloat() / view.height)
        canvas.scale(scale, scale)
        view.draw(canvas)
        val out = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.PNG, 90, out)
        bitmap.recycle()
        out.toByteArray()
    }.getOrNull()
}
