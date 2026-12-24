package org.happynotes.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.FormatListBulleted
import androidx.compose.material.icons.automirrored.filled.Redo
import androidx.compose.material.icons.automirrored.filled.Toc
import androidx.compose.material.icons.automirrored.filled.Undo
import androidx.compose.material.icons.filled.Bookmark
import androidx.compose.material.icons.filled.BookmarkBorder
import androidx.compose.material.icons.filled.CheckBox
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Code
import androidx.compose.material.icons.filled.FormatBold
import androidx.compose.material.icons.filled.FormatItalic
import androidx.compose.material.icons.filled.FormatListNumbered
import androidx.compose.material.icons.filled.FormatStrikethrough
import androidx.compose.material.icons.filled.Highlight
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material.icons.filled.Link
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Save
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.TableChart
import androidx.compose.material.icons.filled.Title
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.OffsetMapping
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.input.TransformedText
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.happynotes.data.NotesViewModel
import org.happynotes.ffi.InlineFormatDto
import org.happynotes.ffi.ListToggleKindDto
import org.happynotes.ffi.MarkdownFormattingDto
import org.happynotes.ffi.NoteSession
import org.happynotes.ffi.OutlineEntryDto
import org.happynotes.ffi.PastedMediaLinkDto
import org.happynotes.ffi.PresentationRequestDto
import org.happynotes.ffi.ReadingDecorationDto
import org.happynotes.ffi.SearchOptionsDto
import org.happynotes.ffi.SettingsDto
import org.happynotes.ffi.Utf16TextEditDto
import org.happynotes.ffi.pastedMediaLinks
import java.io.File

/** Image/video links just pasted at [start] as [text], awaiting the download offer. */
private data class PendingMediaPaste(
    val links: List<PastedMediaLinkDto>,
    val start: Int,
    val text: String
)

/**
 * The image/video links a text field change pasted, if that's what it was: the
 * old selection was replaced by text the caret now ends, and that text is only
 * media links. Typing never inserts a whole link at once.
 */
private fun pastedMediaLinksIn(old: TextFieldValue, next: TextFieldValue): PendingMediaPaste? {
    if (!next.selection.collapsed) return null
    val start = old.selection.min
    val replacedEnd = old.selection.max
    val end = next.selection.start
    if (end - start < 12) return null
    if (next.text.length != old.text.length - (replacedEnd - start) + (end - start)) return null
    if (!next.text.regionMatches(0, old.text, 0, start)) return null
    if (!next.text.regionMatches(end, old.text, replacedEnd, old.text.length - replacedEnd)) return null
    val inserted = next.text.substring(start, end)
    if (!inserted.contains("://")) return null
    val links = pastedMediaLinks(inserted)
    return if (links.isEmpty()) null else PendingMediaPaste(links, start, inserted)
}

data class MarkdownPalette(
    val textColor: Color,
    val accentColor: Color,
    val mutedColor: Color,
    val errorColor: Color,
    val codeBackground: Color,
    val highlightBackground: Color,
    val baseFontSizeSp: Float
)

/**
 * Pure visual projection from `notes-core`'s UTF-16 [MarkdownFormattingDto] into
 * Compose's [AnnotatedString] + reversible [OffsetMapping].
 *
 * Keeps `TextFieldValue.text` 1:1 with the authoritative Rust UTF-16 source while
 * collapsing hidden syntax delimiters in Live Preview mode without breaking caret
 * indices or IME composition.
 */
class MarkdownVisualTransformation(
    private val formatting: MarkdownFormattingDto?,
    private val hideSyntax: Boolean,
    private val palette: MarkdownPalette,
    private val activeComposition: TextRange? = null
) : VisualTransformation {
    override fun filter(text: AnnotatedString): TransformedText {
        val raw = text.text
        val fmt = formatting ?: return TransformedText(text, OffsetMapping.Identity)
        val n = raw.length
        if (n == 0) return TransformedText(text, OffsetMapping.Identity)

        val hiddenMask = BooleanArray(n)
        if (hideSyntax) {
            markPairsHidden(fmt.hidden, raw, hiddenMask, activeComposition)
        }
        val quotes = fmt.readingDecorations.filter { it.kind == "quote" }
        val quoteBars = quoteMarkers(quotes, raw, hiddenMask)
        if (hideSyntax) {
            markPairsHidden(fmt.collapsedRanges, raw, hiddenMask, activeComposition)
        }

        val origToTrans = IntArray(n + 1)
        val transToOrigList = ArrayList<Int>(n + 1)
        val visibleBuilder = StringBuilder(n)

        var transIdx = 0
        for (i in 0 until n) {
            origToTrans[i] = transIdx
            if (!hiddenMask[i]) {
                visibleBuilder.append(if (i in quoteBars) QUOTE_BAR else raw[i])
                transToOrigList.add(i)
                transIdx++
            }
        }
        origToTrans[n] = transIdx
        transToOrigList.add(n)

        val transToOrig = IntArray(transToOrigList.size) { transToOrigList[it] }
        val builder = AnnotatedString.Builder(visibleBuilder.toString())

        fun addStyle(origStart: Int, origEnd: Int, style: SpanStyle) {
            val s = origStart.coerceIn(0, n)
            val e = origEnd.coerceIn(s, n)
            val ts = origToTrans[s]
            val te = origToTrans[e]
            if (te > ts) {
                builder.addStyle(style, ts, te)
            }
        }

        fun addPairList(pairs: List<Int>, style: SpanStyle) {
            var i = 0
            while (i + 1 < pairs.size) {
                addStyle(pairs[i], pairs[i + 1], style)
                i += 2
            }
        }

        // Blockquote bars, which stand in for the `>` markers.
        for (bar in quoteBars) {
            addStyle(bar, bar + 1, SpanStyle(color = palette.mutedColor))
        }

        // Headings
        for (h in fmt.headings) {
            val factor = when (h.level.toInt()) {
                1 -> 1.65f
                2 -> 1.4f
                3 -> 1.22f
                4 -> 1.1f
                else -> 1.02f
            }
            addStyle(
                h.start,
                h.end,
                SpanStyle(
                    fontSize = (palette.baseFontSizeSp * factor).sp,
                    fontWeight = FontWeight.Bold
                )
            )
        }

        // Code blocks
        for (cb in fmt.codeBlocks) {
            addStyle(
                cb.start,
                cb.end,
                SpanStyle(
                    fontFamily = FontFamily.Monospace,
                    fontSize = (palette.baseFontSizeSp * 0.9f).sp,
                    background = palette.codeBackground
                )
            )
        }

        addPairList(fmt.bold, SpanStyle(fontWeight = FontWeight.Bold))
        addPairList(fmt.italic, SpanStyle(fontStyle = FontStyle.Italic))
        addPairList(fmt.strikethrough, SpanStyle(textDecoration = TextDecoration.LineThrough))
        addPairList(fmt.highlight, SpanStyle(background = palette.highlightBackground))
        addPairList(
            fmt.inlineCode,
            SpanStyle(
                fontFamily = FontFamily.Monospace,
                fontSize = (palette.baseFontSizeSp * 0.92f).sp,
                background = palette.codeBackground
            )
        )
        addPairList(
            fmt.links,
            SpanStyle(color = palette.accentColor, textDecoration = TextDecoration.Underline)
        )
        addPairList(
            fmt.brokenLinks,
            SpanStyle(color = palette.errorColor, textDecoration = TextDecoration.Underline)
        )
        addPairList(
            fmt.checkedTasks,
            SpanStyle(color = palette.mutedColor, textDecoration = TextDecoration.LineThrough)
        )
        addPairList(fmt.revealed, SpanStyle(color = palette.mutedColor))
        addPairList(fmt.tablePipes, SpanStyle(color = palette.mutedColor, fontFamily = FontFamily.Monospace))
        addPairList(fmt.mathSource, SpanStyle(fontFamily = FontFamily.Monospace, color = palette.accentColor))

        val mapping = object : OffsetMapping {
            override fun originalToTransformed(offset: Int): Int =
                origToTrans[offset.coerceIn(0, n)]

            override fun transformedToOriginal(offset: Int): Int =
                transToOrig[offset.coerceIn(0, transToOrig.lastIndex)]
        }

        return TransformedText(builder.toAnnotatedString(), mapping)
    }

    companion object {
        private const val QUOTE_BAR = '▎'

        /**
         * Positions of the hidden `>` markers at the start of quoted lines. Un-hides them and
         * their spaces in [hiddenMask], so a bar can be drawn in place of each marker.
         */
        private fun quoteMarkers(
            quotes: List<ReadingDecorationDto>,
            raw: String,
            hiddenMask: BooleanArray
        ): Set<Int> {
            val bars = mutableSetOf<Int>()
            // Nested quotes lie within the outermost ones.
            for (quote in quotes) {
                if (quote.depth > 0) continue
                val end = quote.end.coerceIn(0, raw.length)
                var i = quote.start.coerceIn(0, end)
                while (i < end) {
                    while (i < end && hiddenMask[i] && (raw[i] == '>' || raw[i] == ' ')) {
                        if (raw[i] == '>') bars.add(i)
                        hiddenMask[i] = false
                        i++
                    }
                    while (i < end && raw[i] != '\n') i++
                    i++
                }
            }
            return bars
        }

        fun markPairsHidden(
            pairs: List<Int>,
            raw: String,
            hiddenMask: BooleanArray,
            activeComposition: TextRange?
        ) {
            val n = raw.length
            var i = 0
            while (i + 1 < pairs.size) {
                val start = pairs[i].coerceIn(0, n)
                val end = pairs[i + 1].coerceIn(start, n)
                val touchesComposition = activeComposition != null &&
                    !activeComposition.collapsed &&
                    start < activeComposition.max &&
                    end > activeComposition.min
                if (!touchesComposition) {
                    for (idx in start until end) {
                        // Never strip newlines so paragraph structure stays intact.
                        if (raw[idx] != '\n' && raw[idx] != '\r') {
                            hiddenMask[idx] = true
                        }
                    }
                }
                i += 2
            }
        }
    }
}

/** Applies a Rust [Utf16TextEditDto] to a Compose [TextFieldValue] cleanly. */
fun applyUtf16EditToField(current: TextFieldValue, edit: Utf16TextEditDto): TextFieldValue {
    val src = current.text
    val start = edit.start.coerceIn(0, src.length)
    val end = edit.end.coerceIn(start, src.length)
    val updated = buildString {
        append(src, 0, start)
        append(edit.replacement)
        append(src, end, src.length)
    }
    val selStart = edit.selectionStart.coerceIn(0, updated.length)
    val selEnd = edit.selectionEnd.coerceIn(0, updated.length)
    return TextFieldValue(text = updated, selection = TextRange(selStart, selEnd))
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NoteEditorScreen(
    notePath: String,
    highlightStart: Int?,
    highlightEnd: Int?,
    settings: SettingsDto?,
    viewModel: NotesViewModel,
    onBack: () -> Unit,
    onOpenLinkedNote: (String) -> Unit
) {
    val scope = rememberCoroutineScope()
    val density = LocalDensity.current

    var session by remember(notePath) { mutableStateOf<NoteSession?>(null) }
    var textFieldValue by remember(notePath) { mutableStateOf(TextFieldValue("")) }
    var formatting by remember(notePath) { mutableStateOf<MarkdownFormattingDto?>(null) }
    var isModified by remember(notePath) { mutableStateOf(false) }
    var sourceMode by remember(notePath) { mutableStateOf(settings?.markdownEditor?.defaultSourceMode ?: false) }
    var readingMode by remember(notePath) { mutableStateOf(false) }
    var bookmarked by remember(notePath) { mutableStateOf(viewModel.isBookmarked(notePath)) }
    var showMoreMenu by remember { mutableStateOf(false) }
    var showOutline by remember { mutableStateOf(false) }
    var outlineEntries by remember { mutableStateOf<List<OutlineEntryDto>>(emptyList()) }
    var showFindBar by remember { mutableStateOf(false) }
    var findQuery by remember { mutableStateOf("") }
    var replaceQuery by remember { mutableStateOf("") }
    var findStatus by remember { mutableStateOf("") }
    var showConflictDialog by remember { mutableStateOf(false) }
    var pendingMediaPaste by remember(notePath) { mutableStateOf<PendingMediaPaste?>(null) }
    var mediaDownloads by remember(notePath) { mutableIntStateOf(0) }
    var mediaDownloadProgress by remember(notePath) { mutableStateOf<Float?>(null) }

    val undoStack = remember(notePath) { mutableStateListOf<TextFieldValue>() }
    val redoStack = remember(notePath) { mutableStateListOf<TextFieldValue>() }
    var autosaveNonce by remember(notePath) { mutableIntStateOf(0) }

    val textScale = (settings?.markdownEditor?.textScale ?: 1.0).toFloat()
    val baseFontSizeSp = 16f * textScale
    val accentColor = MaterialTheme.colorScheme.primary
    val textColor = MaterialTheme.colorScheme.onBackground
    val accentHex = remember(accentColor) {
        String.format("#%06X", 0xFFFFFF and accentColor.toArgb())
    }
    val inkHex = remember(textColor) {
        String.format("#%06Xff", 0xFFFFFF and textColor.toArgb())
    }

    fun refreshPresentation(activeSession: NoteSession, tfv: TextFieldValue) {
        if (tfv.composition != null) return
        runCatching {
            formatting = if (sourceMode) {
                activeSession.sourceFormatting()
            } else {
                activeSession.livePresentation(
                    PresentationRequestDto(
                        selectionStart = tfv.selection.min,
                        selectionEnd = tfv.selection.max,
                        readingMode = readingMode,
                        tableHeights = emptyMap(),
                        mediaHeights = emptyMap(),
                        linkColorHex = accentHex,
                        mathSize = baseFontSizeSp.toDouble(),
                        mathInkColor = inkHex,
                        textWidth = 640.0,
                        devicePixelRatio = density.density.toDouble()
                    )
                ).formatting
            }
            isModified = activeSession.isModified()
        }
    }

    fun applyRustEdit(edit: Utf16TextEditDto?) {
        val active = session ?: return
        val nonNullEdit = edit ?: return
        undoStack.add(textFieldValue)
        redoStack.clear()
        val next = applyUtf16EditToField(textFieldValue, nonNullEdit)
        runCatching {
            active.applyUtf16Edit(nonNullEdit)
            textFieldValue = next
            refreshPresentation(active, next)
            autosaveNonce++
        }.onFailure { viewModel.reportError(it) }
    }

    /** Removes the pasted link text if it's still where it was pasted. */
    fun removePastedText(pending: PendingMediaPaste) {
        val text = textFieldValue.text
        val end = pending.start + pending.text.length
        if (end > text.length || !text.regionMatches(pending.start, pending.text, 0, pending.text.length)) return
        applyRustEdit(Utf16TextEditDto(pending.start, end, "", pending.start, pending.start))
    }

    /** Inserts a media embed on its own line (outside Source mode, as desktop does); returns the position after it. */
    fun insertMediaEmbed(embed: String, position: Int): Int {
        val text = textFieldValue.text
        val at = position.coerceIn(0, text.length)
        val insertion = if (sourceMode) {
            embed
        } else {
            val leading = if (at > 0 && text[at - 1] != '\n') "\n" else ""
            val trailing = if (at < text.length && text[at] != '\n') "\n" else ""
            leading + embed + trailing
        }
        val end = at + insertion.length
        applyRustEdit(Utf16TextEditDto(at, at, insertion, end, end))
        return end
    }

    /** Like desktop's media paste: downloads the links into the media folder and embeds them where they were pasted. */
    fun downloadPastedMedia(pending: PendingMediaPaste) {
        removePastedText(pending)
        scope.launch {
            var position = pending.start
            mediaDownloads++
            mediaDownloadProgress = null
            try {
                for (link in pending.links) {
                    val imported = viewModel.downloadPastedMedia(link, notePath) { fraction ->
                        scope.launch { mediaDownloadProgress = fraction }
                    }
                    position = insertMediaEmbed(imported.markdownEmbed, position)
                }
            } catch (e: CancellationException) {
                throw e
            } catch (t: Throwable) {
                viewModel.reportError(t)
            } finally {
                mediaDownloads--
            }
        }
    }

    suspend fun saveNow(active: NoteSession) {
        if (!runCatching { active.isModified() }.getOrDefault(false)) return
        if (runCatching { active.diskChanged() }.getOrDefault(false)) {
            showConflictDialog = true
            return
        }
        runCatching {
            viewModel.saveNoteSession(active)
            isModified = active.isModified()
        }.onFailure { viewModel.reportError(it) }
    }

    LaunchedEffect(notePath) {
        runCatching {
            val opened = viewModel.openNoteSession(notePath)
            session = opened
            val src = opened.source()
            val sel = if (highlightStart != null) {
                val s = highlightStart.coerceIn(0, src.length)
                val e = (highlightEnd ?: s).coerceIn(s, src.length)
                TextRange(s, e)
            } else {
                TextRange(0)
            }
            val initial = TextFieldValue(text = src, selection = sel)
            textFieldValue = initial
            refreshPresentation(opened, initial)
        }.onFailure { viewModel.reportError(it) }
    }

    LaunchedEffect(sourceMode, readingMode, settings) {
        session?.let { refreshPresentation(it, textFieldValue) }
    }

    LaunchedEffect(autosaveNonce) {
        if (autosaveNonce == 0) return@LaunchedEffect
        delay(800)
        session?.let { saveNow(it) }
    }

    DisposableEffect(notePath) {
        onDispose {
            val active = session
            if (active != null) {
                runCatching {
                    if (active.isModified() && !active.diskChanged()) {
                        active.save()
                    }
                }
                viewModel.closeNoteSession(active)
            }
        }
    }

    val palette = MarkdownPalette(
        textColor = textColor,
        accentColor = accentColor,
        mutedColor = MaterialTheme.colorScheme.onSurfaceVariant,
        errorColor = MaterialTheme.colorScheme.error,
        codeBackground = MaterialTheme.colorScheme.surfaceVariant,
        highlightBackground = Color(0x55FFD54F),
        baseFontSizeSp = baseFontSizeSp
    )

    val visualTransformation = remember(formatting, sourceMode, palette, textFieldValue.composition) {
        MarkdownVisualTransformation(
            formatting = formatting,
            hideSyntax = !sourceMode,
            palette = palette,
            activeComposition = textFieldValue.composition
        )
    }

    val displayName = remember(notePath) {
        File(notePath).nameWithoutExtension
    }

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
                        text = if (isModified) "$displayName •" else displayName,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                },
                actions = {
                    IconButton(onClick = { showFindBar = !showFindBar }) {
                        Icon(Icons.Default.Search, contentDescription = "Find in note")
                    }
                    IconButton(onClick = {
                        session?.let { s ->
                            outlineEntries = runCatching { s.documentOutline() }.getOrDefault(emptyList())
                            showOutline = true
                        }
                    }) {
                        Icon(Icons.AutoMirrored.Filled.Toc, contentDescription = "Outline")
                    }
                    Box {
                        IconButton(onClick = { showMoreMenu = true }) {
                            Icon(Icons.Default.MoreVert, contentDescription = "More options")
                        }
                        DropdownMenu(
                            expanded = showMoreMenu,
                            onDismissRequest = { showMoreMenu = false }
                        ) {
                            DropdownMenuItem(
                                text = { Text(if (sourceMode) "Live Preview Mode" else "Source Mode") },
                                onClick = {
                                    showMoreMenu = false
                                    sourceMode = !sourceMode
                                    if (sourceMode) readingMode = false
                                }
                            )
                            DropdownMenuItem(
                                text = { Text(if (readingMode) "Exit Reading Mode" else "Reading Mode") },
                                onClick = {
                                    showMoreMenu = false
                                    readingMode = !readingMode
                                    if (readingMode) sourceMode = false
                                }
                            )
                            DropdownMenuItem(
                                leadingIcon = {
                                    Icon(
                                        if (bookmarked) Icons.Default.Bookmark else Icons.Default.BookmarkBorder,
                                        contentDescription = null
                                    )
                                },
                                text = { Text(if (bookmarked) "Remove Bookmark" else "Bookmark") },
                                onClick = {
                                    showMoreMenu = false
                                    viewModel.toggleBookmark(notePath)
                                    bookmarked = !bookmarked
                                }
                            )
                            DropdownMenuItem(
                                leadingIcon = { Icon(Icons.Default.Save, contentDescription = null) },
                                text = { Text("Save Now") },
                                onClick = {
                                    showMoreMenu = false
                                    scope.launch { session?.let { saveNow(it) } }
                                }
                            )
                        }
                    }
                }
            )
        }
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                .imePadding()
        ) {
            if (mediaDownloads > 0) {
                val fraction = mediaDownloadProgress
                if (fraction != null) {
                    LinearProgressIndicator(progress = { fraction }, modifier = Modifier.fillMaxWidth())
                } else {
                    LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
                }
            }
            if (showFindBar) {
                Surface(tonalElevation = 2.dp, modifier = Modifier.fillMaxWidth()) {
                    Column(
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(4.dp)
                        ) {
                            OutlinedTextField(
                                value = findQuery,
                                onValueChange = { q ->
                                    findQuery = q
                                    session?.let { s ->
                                        val res = runCatching {
                                            s.updateSearch(
                                                query = q,
                                                options = SearchOptionsDto(false, false, false),
                                                readingMode = readingMode,
                                                anchorPos = textFieldValue.selection.min,
                                                preserveActive = false,
                                                autoExpand = true,
                                                matchBgCss = "#fff59d",
                                                activeBgCss = "#ffd54f",
                                                activeFgCss = "#000000"
                                            )
                                        }.getOrNull()
                                        findStatus = if (res == null || res.count == 0) {
                                            "0"
                                        } else {
                                            "${res.activeIndex + 1}/${res.count}"
                                        }
                                        if (res != null && res.activeStart >= 0) {
                                            val start = res.activeStart.coerceIn(0, textFieldValue.text.length)
                                            val end = res.activeEnd.coerceIn(start, textFieldValue.text.length)
                                            textFieldValue = textFieldValue.copy(selection = TextRange(start, end))
                                        }
                                    }
                                },
                                placeholder = { Text("Find…") },
                                singleLine = true,
                                modifier = Modifier.weight(1f)
                            )
                            if (findStatus.isNotEmpty()) {
                                Text(findStatus, style = MaterialTheme.typography.labelMedium)
                            }
                            IconButton(onClick = {
                                session?.let { s ->
                                    val res = runCatching { s.navigateSearch(-1, "#fff59d", "#ffd54f", "#000000") }.getOrNull()
                                    if (res != null && res.activeStart >= 0) {
                                        findStatus = "${res.activeIndex + 1}/${res.count}"
                                        textFieldValue = textFieldValue.copy(
                                            selection = TextRange(
                                                res.activeStart.coerceIn(0, textFieldValue.text.length),
                                                res.activeEnd.coerceIn(0, textFieldValue.text.length)
                                            )
                                        )
                                    }
                                }
                            }) {
                                Icon(Icons.Default.KeyboardArrowUp, contentDescription = "Previous match")
                            }
                            IconButton(onClick = {
                                session?.let { s ->
                                    val res = runCatching { s.navigateSearch(1, "#fff59d", "#ffd54f", "#000000") }.getOrNull()
                                    if (res != null && res.activeStart >= 0) {
                                        findStatus = "${res.activeIndex + 1}/${res.count}"
                                        textFieldValue = textFieldValue.copy(
                                            selection = TextRange(
                                                res.activeStart.coerceIn(0, textFieldValue.text.length),
                                                res.activeEnd.coerceIn(0, textFieldValue.text.length)
                                            )
                                        )
                                    }
                                }
                            }) {
                                Icon(Icons.Default.KeyboardArrowDown, contentDescription = "Next match")
                            }
                            IconButton(onClick = {
                                showFindBar = false
                                runCatching { session?.clearSearch() }
                            }) {
                                Icon(Icons.Default.Close, contentDescription = "Close find")
                            }
                        }

                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            OutlinedTextField(
                                value = replaceQuery,
                                onValueChange = { replaceQuery = it },
                                placeholder = { Text("Replace…") },
                                singleLine = true,
                                modifier = Modifier.weight(1f)
                            )
                            TextButton(onClick = {
                                session?.let { s ->
                                    val res = runCatching {
                                        s.replaceActiveMatch(replaceQuery, "#fff59d", "#ffd54f", "#000000")
                                    }.getOrNull()
                                    if (res != null) {
                                        val updated = runCatching { s.source() }.getOrDefault(textFieldValue.text)
                                        undoStack.add(textFieldValue)
                                        redoStack.clear()
                                        textFieldValue = TextFieldValue(
                                            text = updated,
                                            selection = TextRange(
                                                res.activeStart.coerceIn(0, updated.length),
                                                res.activeEnd.coerceIn(0, updated.length)
                                            )
                                        )
                                        refreshPresentation(s, textFieldValue)
                                        autosaveNonce++
                                    }
                                }
                            }) { Text("Replace") }
                        }
                    }
                }
                HorizontalDivider()
            }

            // Main scrollable live Markdown editor
            Box(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = 20.dp, vertical = 16.dp)
            ) {
                BasicTextField(
                    value = textFieldValue,
                    onValueChange = { next ->
                        val active = session
                        val textChanged = next.text != textFieldValue.text
                        if (textChanged && next.composition == null) {
                            undoStack.add(textFieldValue)
                            if (undoStack.size > 100) undoStack.removeAt(0)
                            redoStack.clear()
                        }
                        if (textChanged && next.composition == null && !readingMode && active != null) {
                            pastedMediaLinksIn(textFieldValue, next)?.let { pendingMediaPaste = it }
                        }
                        textFieldValue = next
                        if (active != null && next.composition == null) {
                            if (textChanged) {
                                runCatching { active.setSource(next.text) }
                                autosaveNonce++
                            }
                            refreshPresentation(active, next)
                        }
                    },
                    readOnly = readingMode,
                    textStyle = TextStyle(
                        color = textColor,
                        fontSize = baseFontSizeSp.sp,
                        lineHeight = (baseFontSizeSp * 1.5f).sp
                    ),
                    cursorBrush = SolidColor(accentColor),
                    visualTransformation = visualTransformation,
                    modifier = Modifier.fillMaxSize()
                )
            }

            // Formatting toolbar
            if (!readingMode) {
                HorizontalDivider()
                Surface(tonalElevation = 2.dp, modifier = Modifier.fillMaxWidth()) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .horizontalScroll(rememberScrollState())
                            .padding(horizontal = 8.dp, vertical = 4.dp),
                        horizontalArrangement = Arrangement.spacedBy(2.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        IconButton(
                            enabled = undoStack.isNotEmpty(),
                            onClick = {
                                val prev = undoStack.removeLastOrNull() ?: return@IconButton
                                redoStack.add(textFieldValue)
                                textFieldValue = prev
                                session?.let { s ->
                                    runCatching { s.setSource(prev.text) }
                                    refreshPresentation(s, prev)
                                    autosaveNonce++
                                }
                            }
                        ) { Icon(Icons.AutoMirrored.Filled.Undo, contentDescription = "Undo") }

                        IconButton(
                            enabled = redoStack.isNotEmpty(),
                            onClick = {
                                val next = redoStack.removeLastOrNull() ?: return@IconButton
                                undoStack.add(textFieldValue)
                                textFieldValue = next
                                session?.let { s ->
                                    runCatching { s.setSource(next.text) }
                                    refreshPresentation(s, next)
                                    autosaveNonce++
                                }
                            }
                        ) { Icon(Icons.AutoMirrored.Filled.Redo, contentDescription = "Redo") }

                        val selStart = textFieldValue.selection.min
                        val selEnd = textFieldValue.selection.max

                        IconButton(onClick = {
                            applyRustEdit(session?.toggleInlineFormat(selStart, selEnd, InlineFormatDto.BOLD))
                        }) { Icon(Icons.Default.FormatBold, contentDescription = "Bold") }

                        IconButton(onClick = {
                            applyRustEdit(session?.toggleInlineFormat(selStart, selEnd, InlineFormatDto.ITALIC))
                        }) { Icon(Icons.Default.FormatItalic, contentDescription = "Italic") }

                        IconButton(onClick = {
                            applyRustEdit(session?.toggleInlineFormat(selStart, selEnd, InlineFormatDto.HIGHLIGHT))
                        }) { Icon(Icons.Default.Highlight, contentDescription = "Highlight") }

                        IconButton(onClick = {
                            applyRustEdit(session?.toggleInlineFormat(selStart, selEnd, InlineFormatDto.STRIKETHROUGH))
                        }) { Icon(Icons.Default.FormatStrikethrough, contentDescription = "Strikethrough") }

                        IconButton(onClick = {
                            applyRustEdit(session?.applyFormatAction(selStart, selEnd, "heading2"))
                        }) { Icon(Icons.Default.Title, contentDescription = "Heading") }

                        IconButton(onClick = {
                            applyRustEdit(session?.toggleList(selStart, selEnd, ListToggleKindDto.BULLET))
                        }) { Icon(Icons.AutoMirrored.Filled.FormatListBulleted, contentDescription = "Bullet list") }

                        IconButton(onClick = {
                            applyRustEdit(session?.toggleList(selStart, selEnd, ListToggleKindDto.ORDERED))
                        }) { Icon(Icons.Default.FormatListNumbered, contentDescription = "Numbered list") }

                        IconButton(onClick = {
                            applyRustEdit(session?.toggleList(selStart, selEnd, ListToggleKindDto.TASK))
                        }) { Icon(Icons.Default.CheckBox, contentDescription = "Checklist") }

                        IconButton(onClick = {
                            applyRustEdit(session?.applyFormatAction(selStart, selEnd, "link"))
                        }) { Icon(Icons.Default.Link, contentDescription = "Insert link") }

                        IconButton(onClick = {
                            applyRustEdit(session?.insertCodeBlock(selStart, selEnd))
                        }) { Icon(Icons.Default.Code, contentDescription = "Code block") }

                        IconButton(onClick = {
                            applyRustEdit(session?.insertTable(selStart, selEnd, 3, 2))
                        }) { Icon(Icons.Default.TableChart, contentDescription = "Insert table") }
                    }
                }
            }
        }
    }

    if (showOutline) {
        ModalBottomSheet(onDismissRequest = { showOutline = false }) {
            Column(modifier = Modifier.padding(bottom = 24.dp)) {
                Text(
                    "Outline",
                    style = MaterialTheme.typography.titleMedium,
                    modifier = Modifier.padding(horizontal = 20.dp, vertical = 12.dp)
                )
                if (outlineEntries.isEmpty()) {
                    Text(
                        "No headings in this note.",
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(horizontal = 20.dp, vertical = 16.dp)
                    )
                } else {
                    LazyColumn {
                        items(outlineEntries, key = { it.key }) { entry ->
                            ListItem(
                                modifier = Modifier
                                    .clickable {
                                        showOutline = false
                                        val pos = entry.start.coerceIn(0, textFieldValue.text.length)
                                        textFieldValue = textFieldValue.copy(selection = TextRange(pos))
                                        session?.let { refreshPresentation(it, textFieldValue) }
                                    }
                                    .padding(start = (entry.depth * 14).dp),
                                headlineContent = { Text(entry.title, maxLines = 1, overflow = TextOverflow.Ellipsis) }
                            )
                        }
                    }
                }
            }
        }
    }

    pendingMediaPaste?.let { pending ->
        val first = pending.links.first()
        AlertDialog(
            // Dismissing keeps the pasted link.
            onDismissRequest = { pendingMediaPaste = null },
            title = {
                Text(
                    when {
                        pending.links.size > 1 -> "Download ${pending.links.size} media items?"
                        first.isVideo -> "Download video?"
                        else -> "Download image?"
                    }
                )
            },
            text = {
                Text(
                    if (pending.links.size > 1) {
                        pending.links.take(3).joinToString(", ") { it.label }
                    } else {
                        first.source
                    }
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    pendingMediaPaste = null
                    downloadPastedMedia(pending)
                }) { Text("Download") }
            },
            dismissButton = {
                Row {
                    TextButton(onClick = {
                        pendingMediaPaste = null
                        removePastedText(pending)
                    }) { Text("Cancel") }
                    TextButton(onClick = { pendingMediaPaste = null }) { Text("Paste Link") }
                }
            }
        )
    }

    if (showConflictDialog) {
        AlertDialog(
            onDismissRequest = { showConflictDialog = false },
            title = { Text("Note Changed on Disk") },
            text = {
                Text("This file was modified outside HappyNotes. Reload the disk version or save your changes as a copy?")
            },
            confirmButton = {
                TextButton(onClick = {
                    showConflictDialog = false
                    scope.launch {
                        val active = session ?: return@launch
                        val file = File(notePath)
                        val copyPath = File(
                            file.parentFile,
                            "${file.nameWithoutExtension} (Conflict ${System.currentTimeMillis() / 1000}).md"
                        ).absolutePath
                        runCatching {
                            viewModel.saveNoteSessionAs(active, copyPath)
                            isModified = active.isModified()
                        }.onFailure { viewModel.reportError(it) }
                    }
                }) { Text("Save Copy") }
            },
            dismissButton = {
                Row {
                    TextButton(onClick = {
                        showConflictDialog = false
                        scope.launch {
                            session?.let { viewModel.closeNoteSession(it) }
                            runCatching {
                                val reopened = viewModel.openNoteSession(notePath)
                                session = reopened
                                val fresh = TextFieldValue(reopened.source())
                                textFieldValue = fresh
                                refreshPresentation(reopened, fresh)
                            }.onFailure { viewModel.reportError(it) }
                        }
                    }) { Text("Reload") }
                    TextButton(onClick = { showConflictDialog = false }) { Text("Cancel") }
                }
            }
        )
    }
}
