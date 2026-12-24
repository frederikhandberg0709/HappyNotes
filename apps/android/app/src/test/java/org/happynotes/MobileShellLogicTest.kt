package org.happynotes

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import org.happynotes.ffi.MarkdownFormattingDto
import org.happynotes.ffi.ReadingDecorationDto
import org.happynotes.ffi.Utf16TextEditDto
import org.happynotes.ui.CanvasViewportMath
import org.happynotes.ui.MarkdownPalette
import org.happynotes.ui.MarkdownVisualTransformation
import org.happynotes.ui.applyUtf16EditToField
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MobileShellLogicTest {
    private val palette = MarkdownPalette(
        textColor = Color.Black,
        accentColor = Color.Blue,
        mutedColor = Color.Gray,
        errorColor = Color.Red,
        codeBackground = Color.LightGray,
        highlightBackground = Color.Yellow,
        baseFontSizeSp = 16f
    )

    private fun emptyFormatting(
        bold: List<Int> = emptyList(),
        hidden: List<Int> = emptyList(),
        readingDecorations: List<ReadingDecorationDto> = emptyList()
    ) = MarkdownFormattingDto(
        headings = emptyList(),
        listBlocks = emptyList(),
        tables = emptyList(),
        media = emptyList(),
        codeBlocks = emptyList(),
        syntaxTokens = emptyList(),
        inlineCode = emptyList(),
        inlineMath = emptyList(),
        mathSource = emptyList(),
        mathTokens = emptyList(),
        tablePipes = emptyList(),
        bold = bold,
        italic = emptyList(),
        highlight = emptyList(),
        strikethrough = emptyList(),
        checkedTasks = emptyList(),
        links = emptyList(),
        brokenLinks = emptyList(),
        revealed = emptyList(),
        hidden = hidden,
        collapsedRanges = emptyList(),
        readingDecorations = readingDecorations
    )

    @Test
    fun markdownVisualTransformationHidesDelimitersAndPreservesOffsetMapping() {
        val raw = "Hello **world**!"
        // Hide the opening "**" [6,8) and closing "**" [13,15)
        val fmt = emptyFormatting(bold = listOf(8, 13), hidden = listOf(6, 8, 13, 15))
        val transform = MarkdownVisualTransformation(fmt, hideSyntax = true, palette = palette)

        val result = transform.filter(AnnotatedString(raw))
        assertEquals("Hello world!", result.text.text)
        assertEquals(6, result.offsetMapping.originalToTransformed(8))
        assertEquals(8, result.offsetMapping.transformedToOriginal(6))
        assertEquals(12, result.offsetMapping.originalToTransformed(raw.length))
        assertEquals(raw.length, result.offsetMapping.transformedToOriginal(result.text.length))
    }

    @Test
    fun markdownVisualTransformationDrawsBarsForQuoteMarkers() {
        val raw = "Intro\n> **a** > b\n> > c"
        val fmt = emptyFormatting(
            bold = listOf(10, 11),
            hidden = listOf(6, 8, 8, 10, 11, 13, 18, 22),
            readingDecorations = listOf(
                ReadingDecorationDto(kind = "quote", start = 6, end = 23, depth = 0),
                ReadingDecorationDto(kind = "quote", start = 18, end = 23, depth = 1)
            )
        )
        val result = MarkdownVisualTransformation(fmt, hideSyntax = true, palette = palette)
            .filter(AnnotatedString(raw))
        assertEquals("Intro\n▎ a > b\n▎ ▎ c", result.text.text)
        // Only the bars are muted, not the quoted text.
        val muted = result.text.spanStyles.filter { it.item.color == palette.mutedColor }
        assertEquals(listOf("▎", "▎", "▎"), muted.map { result.text.text.substring(it.start, it.end) })
        assertEquals(raw.length, result.offsetMapping.transformedToOriginal(result.text.length))
    }

    @Test
    fun markdownVisualTransformationDoesNotHideDuringComposition() {
        val raw = "Hello **world**"
        val fmt = emptyFormatting(hidden = listOf(6, 8, 13, 15))
        val transform = MarkdownVisualTransformation(
            fmt,
            hideSyntax = true,
            palette = palette,
            activeComposition = TextRange(6, 15)
        )
        val result = transform.filter(AnnotatedString(raw))
        assertEquals(raw, result.text.text)
    }

    @Test
    fun applyUtf16EditUpdatesSourceAndSelection() {
        val current = TextFieldValue("Hello world", TextRange(6, 11))
        val edit = Utf16TextEditDto(
            start = 6,
            end = 11,
            replacement = "**world**",
            selectionStart = 8,
            selectionEnd = 13
        )
        val updated = applyUtf16EditToField(current, edit)
        assertEquals("Hello **world**", updated.text)
        assertEquals(TextRange(8, 13), updated.selection)
    }

    @Test
    fun canvasViewportMathRoundTripsAndCullsOffscreenCards() {
        val (sx, sy) = CanvasViewportMath.worldToScreen(150f, -40f, panX = 32f, panY = 80f, zoom = 1.5f)
        val (wx, wy) = CanvasViewportMath.screenToWorld(sx, sy, panX = 32f, panY = 80f, zoom = 1.5f)
        assertEquals(150f, wx, 0.01f)
        assertEquals(-40f, wy, 0.01f)

        assertTrue(
            CanvasViewportMath.isRectVisible(
                worldX = 50.0,
                worldY = 50.0,
                worldW = 200.0,
                worldH = 120.0,
                viewportWidthPx = 1080,
                viewportHeightPx = 1920,
                panX = 0f,
                panY = 0f,
                zoom = 1f
            )
        )
        assertFalse(
            CanvasViewportMath.isRectVisible(
                worldX = 5000.0,
                worldY = 5000.0,
                worldW = 200.0,
                worldH = 120.0,
                viewportWidthPx = 1080,
                viewportHeightPx = 1920,
                panX = 0f,
                panY = 0f,
                zoom = 1f
            )
        )
    }
}
