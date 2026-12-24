use std::collections::HashMap;

use notes_core::{
    editor_session::{
        CodeBlockFormat, EditorPresentation, HeadingFormat, InlineMathFormat, ListBlockFormat,
        LivePreviewTableSelection, MarkdownFormatting, MediaBlockFormat, OutlineEntryUtf16,
        ReadingDecoration, RenderedCell, RenderedCodeBlock, RenderedHeading, RenderedListMarker,
        RenderedMedia, RenderedTable, ResolvedMediaLink, SearchResponse, SyntaxHighlightSpan,
        TableArrowEntryUtf16, TableBlockFormat, TableCellPositionUtf16, ToggleHeadingUtf16Outcome,
        Utf16ListTabResult, Utf16TableTabResult, Utf16TextEdit,
    },
    math::RenderedMathOverlay,
    ActiveFormats, BlockType, ColumnSide, InlineFormat, LineInsertPosition, ListToggleKind,
    MediaLayout, ParagraphDuplicateDirection, ParagraphMoveDirection,
};

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct HeadingFormatDto {
    pub start: i32,
    pub end: i32,
    pub level: u8,
    pub top_margin: i32,
    pub bottom_margin: i32,
}

impl From<HeadingFormat> for HeadingFormatDto {
    fn from(v: HeadingFormat) -> Self {
        Self {
            start: v.start,
            end: v.end,
            level: v.level,
            top_margin: v.top_margin,
            bottom_margin: v.bottom_margin,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ListBlockFormatDto {
    pub start: i32,
    pub end: i32,
    pub left_margin: i32,
    pub separator_pos: i32,
}

impl From<ListBlockFormat> for ListBlockFormatDto {
    fn from(v: ListBlockFormat) -> Self {
        Self {
            start: v.start,
            end: v.end,
            left_margin: v.left_margin,
            separator_pos: v.separator_pos,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TableBlockFormatDto {
    pub start: i32,
    pub end: i32,
    pub header_start: i32,
    pub header_end: i32,
    pub delimiter_start: i32,
    pub delimiter_end: i32,
    pub active: bool,
    pub rendered_height: i32,
}

impl From<TableBlockFormat> for TableBlockFormatDto {
    fn from(v: TableBlockFormat) -> Self {
        Self {
            start: v.start,
            end: v.end,
            header_start: v.header_start,
            header_end: v.header_end,
            delimiter_start: v.delimiter_start,
            delimiter_end: v.delimiter_end,
            active: v.active,
            rendered_height: v.rendered_height,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MediaBlockFormatDto {
    pub start: i32,
    pub end: i32,
    pub active: bool,
    pub reserved_height: i32,
    pub top_margin: i32,
    pub bottom_margin: i32,
}

impl From<MediaBlockFormat> for MediaBlockFormatDto {
    fn from(v: MediaBlockFormat) -> Self {
        Self {
            start: v.start,
            end: v.end,
            active: v.active,
            reserved_height: v.reserved_height,
            top_margin: v.top_margin,
            bottom_margin: v.bottom_margin,
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct InlineMathFormatDto {
    pub start: i32,
    pub end: i32,
    pub width: f64,
    pub ascent: f64,
    pub descent: f64,
}

impl From<InlineMathFormat> for InlineMathFormatDto {
    fn from(v: InlineMathFormat) -> Self {
        Self {
            start: v.start,
            end: v.end,
            width: v.width,
            ascent: v.ascent,
            descent: v.descent,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CodeBlockFormatDto {
    pub has_card: bool,
    pub start: i32,
    pub end: i32,
    pub opening_start: i32,
    pub opening_end: i32,
    pub opening_active: bool,
    pub closing_start: i32,
    pub closing_end: i32,
    pub closing_active: bool,
}

impl From<CodeBlockFormat> for CodeBlockFormatDto {
    fn from(v: CodeBlockFormat) -> Self {
        Self {
            has_card: v.has_card,
            start: v.start,
            end: v.end,
            opening_start: v.opening_start,
            opening_end: v.opening_end,
            opening_active: v.opening_active,
            closing_start: v.closing_start,
            closing_end: v.closing_end,
            closing_active: v.closing_active,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SyntaxHighlightSpanDto {
    pub start: i32,
    pub end: i32,
    pub kind: u8,
}

impl From<SyntaxHighlightSpan> for SyntaxHighlightSpanDto {
    fn from(v: SyntaxHighlightSpan) -> Self {
        Self {
            start: v.start,
            end: v.end,
            kind: v.kind,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ReadingDecorationDto {
    pub kind: String,
    pub start: i32,
    pub end: i32,
    pub depth: i32,
}

impl From<ReadingDecoration> for ReadingDecorationDto {
    fn from(v: ReadingDecoration) -> Self {
        Self {
            kind: v.kind,
            start: v.start,
            end: v.end,
            depth: v.depth,
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct MarkdownFormattingDto {
    pub headings: Vec<HeadingFormatDto>,
    pub list_blocks: Vec<ListBlockFormatDto>,
    pub tables: Vec<TableBlockFormatDto>,
    pub media: Vec<MediaBlockFormatDto>,
    pub code_blocks: Vec<CodeBlockFormatDto>,
    pub syntax_tokens: Vec<SyntaxHighlightSpanDto>,
    pub inline_code: Vec<i32>,
    pub inline_math: Vec<InlineMathFormatDto>,
    pub math_source: Vec<i32>,
    pub math_tokens: Vec<SyntaxHighlightSpanDto>,
    pub table_pipes: Vec<i32>,
    pub bold: Vec<i32>,
    pub italic: Vec<i32>,
    pub highlight: Vec<i32>,
    pub strikethrough: Vec<i32>,
    pub checked_tasks: Vec<i32>,
    pub links: Vec<i32>,
    pub broken_links: Vec<i32>,
    pub revealed: Vec<i32>,
    pub hidden: Vec<i32>,
    pub collapsed_ranges: Vec<i32>,
    pub reading_decorations: Vec<ReadingDecorationDto>,
}

impl From<&MarkdownFormatting> for MarkdownFormattingDto {
    fn from(v: &MarkdownFormatting) -> Self {
        Self {
            headings: v.headings.iter().cloned().map(Into::into).collect(),
            list_blocks: v.list_blocks.iter().cloned().map(Into::into).collect(),
            tables: v.tables.iter().cloned().map(Into::into).collect(),
            media: v.media.iter().cloned().map(Into::into).collect(),
            code_blocks: v.code_blocks.iter().cloned().map(Into::into).collect(),
            syntax_tokens: v.syntax_tokens.iter().cloned().map(Into::into).collect(),
            inline_code: v.inline_code.clone(),
            inline_math: v.inline_math.iter().cloned().map(Into::into).collect(),
            math_source: v.math_source.clone(),
            math_tokens: v.math_tokens.iter().cloned().map(Into::into).collect(),
            table_pipes: v.table_pipes.clone(),
            bold: v.bold.clone(),
            italic: v.italic.clone(),
            highlight: v.highlight.clone(),
            strikethrough: v.strikethrough.clone(),
            checked_tasks: v.checked_tasks.clone(),
            links: v.links.clone(),
            broken_links: v.broken_links.clone(),
            revealed: v.revealed.clone(),
            hidden: v.hidden.clone(),
            collapsed_ranges: v.collapsed_ranges.clone(),
            reading_decorations: v
                .reading_decorations
                .iter()
                .cloned()
                .map(Into::into)
                .collect(),
        }
    }
}

impl From<MarkdownFormatting> for MarkdownFormattingDto {
    fn from(v: MarkdownFormatting) -> Self {
        Self::from(&v)
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct RenderedMathOverlayDto {
    pub start: i32,
    pub edit_position: i32,
    pub display: bool,
    pub svg: String,
    pub data_uri: String,
    pub width: f64,
    pub height: f64,
    pub ascent: f64,
    pub descent: f64,
    pub preview_end: Option<i32>,
    pub preview_offset: Option<i32>,
}

impl From<RenderedMathOverlay> for RenderedMathOverlayDto {
    fn from(v: RenderedMathOverlay) -> Self {
        Self {
            start: v.start,
            edit_position: v.edit_position,
            display: v.display,
            svg: v.svg,
            data_uri: v.data_uri,
            width: v.width,
            height: v.height,
            ascent: v.ascent,
            descent: v.descent,
            preview_end: v.preview_end,
            preview_offset: v.preview_offset,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RenderedCellDto {
    pub row: i32,
    pub col: i32,
    pub is_header: bool,
    pub html: String,
    pub raw_text: String,
    pub plain_text: String,
    pub edit_position: i32,
}

impl From<RenderedCell> for RenderedCellDto {
    fn from(v: RenderedCell) -> Self {
        Self {
            row: v.row,
            col: v.col,
            is_header: v.is_header,
            html: v.html,
            raw_text: v.raw_text,
            plain_text: v.plain_text,
            edit_position: v.edit_position,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RenderedTableDto {
    pub key: String,
    pub start: i32,
    pub end: i32,
    pub columns: i32,
    pub row_count: i32,
    pub cells: Vec<RenderedCellDto>,
}

impl From<RenderedTable> for RenderedTableDto {
    fn from(v: RenderedTable) -> Self {
        Self {
            key: v.key,
            start: v.start,
            end: v.end,
            columns: v.columns,
            row_count: v.row_count,
            cells: v.cells.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RenderedListMarkerDto {
    pub line_start: i32,
    pub content_start: i32,
    pub depth: i32,
    pub is_ordered: bool,
    pub is_task: bool,
    pub is_checked: bool,
    pub label: String,
    pub gutter_width: i32,
}

impl From<RenderedListMarker> for RenderedListMarkerDto {
    fn from(v: RenderedListMarker) -> Self {
        Self {
            line_start: v.line_start,
            content_start: v.content_start,
            depth: v.depth,
            is_ordered: v.is_ordered,
            is_task: v.is_task,
            is_checked: v.is_checked,
            label: v.label,
            gutter_width: v.gutter_width,
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct RenderedMediaDto {
    pub occurrence_id: String,
    pub start: i32,
    pub end: i32,
    pub paragraph_start: i32,
    pub paragraph_end: i32,
    pub active: bool,
    pub is_wiki: bool,
    pub is_video: bool,
    pub reference: String,
    pub file_url: String,
    pub file_name: String,
    pub freshness_key: String,
    pub alt: String,
    pub uuid: String,
    pub requested_width: f64,
    pub reserved_height: i32,
    pub stack_offset: i32,
}

impl From<RenderedMedia> for RenderedMediaDto {
    fn from(v: RenderedMedia) -> Self {
        Self {
            occurrence_id: v.occurrence_id,
            start: v.start,
            end: v.end,
            paragraph_start: v.paragraph_start,
            paragraph_end: v.paragraph_end,
            active: v.active,
            is_wiki: v.is_wiki,
            is_video: v.is_video,
            reference: v.reference,
            file_url: v.file_url,
            file_name: v.file_name,
            freshness_key: v.freshness_key,
            alt: v.alt,
            uuid: v.uuid,
            requested_width: v.requested_width,
            reserved_height: v.reserved_height,
            stack_offset: v.stack_offset,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RenderedHeadingDto {
    pub key: String,
    pub heading_index: i32,
    pub level: i32,
    pub start: i32,
    pub end: i32,
    pub content_start: i32,
    pub trailing_end: i32,
    pub body_start: i32,
    pub body_end: i32,
    pub collapsed: bool,
    pub title: String,
}

impl From<RenderedHeading> for RenderedHeadingDto {
    fn from(v: RenderedHeading) -> Self {
        Self {
            key: v.key,
            heading_index: v.heading_index,
            level: v.level,
            start: v.start,
            end: v.end,
            content_start: v.content_start,
            trailing_end: v.trailing_end,
            body_start: v.body_start,
            body_end: v.body_end,
            collapsed: v.collapsed,
            title: v.title,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RenderedCodeBlockDto {
    pub key: String,
    pub start: i32,
    pub end: i32,
    pub opening_start: i32,
    pub opening_end: i32,
    pub opening_active: bool,
    pub has_closing_fence: bool,
    pub closing_start: i32,
    pub closing_end: i32,
    pub closing_active: bool,
    pub language: String,
    pub canonical_language: String,
    pub display_language: String,
}

impl From<RenderedCodeBlock> for RenderedCodeBlockDto {
    fn from(v: RenderedCodeBlock) -> Self {
        Self {
            key: v.key,
            start: v.start,
            end: v.end,
            opening_start: v.opening_start,
            opening_end: v.opening_end,
            opening_active: v.opening_active,
            has_closing_fence: v.has_closing_fence,
            closing_start: v.closing_start,
            closing_end: v.closing_end,
            closing_active: v.closing_active,
            language: v.language,
            canonical_language: v.canonical_language,
            display_language: v.display_language,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct OutlineEntryDto {
    pub key: String,
    pub heading_index: i32,
    pub level: i32,
    pub depth: i32,
    pub parent_index: i32,
    pub has_children: bool,
    pub title: String,
    pub raw_markdown: String,
    pub start: i32,
    pub end: i32,
    pub content_start: i32,
    pub content_end: i32,
    pub section_start: i32,
    pub section_end: i32,
    pub line_number: i32,
    pub collapsible: bool,
    pub section_collapsed: bool,
}

impl From<OutlineEntryUtf16> for OutlineEntryDto {
    fn from(v: OutlineEntryUtf16) -> Self {
        Self {
            key: v.key,
            heading_index: v.heading_index,
            level: v.level,
            depth: v.depth,
            parent_index: v.parent_index,
            has_children: v.has_children,
            title: v.title,
            raw_markdown: v.raw_markdown,
            start: v.start,
            end: v.end,
            content_start: v.content_start,
            content_end: v.content_end,
            section_start: v.section_start,
            section_end: v.section_end,
            line_number: v.line_number,
            collapsible: v.collapsible,
            section_collapsed: v.section_collapsed,
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct EditorPresentationDto {
    pub formatting: MarkdownFormattingDto,
    pub math: Vec<RenderedMathOverlayDto>,
    pub tables: Vec<RenderedTableDto>,
    pub media: Vec<RenderedMediaDto>,
    pub list_markers: Vec<RenderedListMarkerDto>,
    pub headings: Vec<RenderedHeadingDto>,
    pub code_blocks: Vec<RenderedCodeBlockDto>,
}

impl From<EditorPresentation> for EditorPresentationDto {
    fn from(v: EditorPresentation) -> Self {
        Self {
            formatting: v.formatting.into(),
            math: v.math.into_iter().map(Into::into).collect(),
            tables: v.tables.into_iter().map(Into::into).collect(),
            media: v.media.into_iter().map(Into::into).collect(),
            list_markers: v.list_markers.into_iter().map(Into::into).collect(),
            headings: v.headings.into_iter().map(Into::into).collect(),
            code_blocks: v.code_blocks.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct PresentationRequestDto {
    pub selection_start: i32,
    pub selection_end: i32,
    pub reading_mode: bool,
    pub table_heights: HashMap<String, i32>,
    pub media_heights: HashMap<String, i32>,
    pub link_color_hex: String,
    pub math_size: f64,
    pub math_ink_color: String,
    pub text_width: f64,
    pub device_pixel_ratio: f64,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct Utf16TextEditDto {
    pub start: i32,
    pub end: i32,
    pub replacement: String,
    pub selection_start: i32,
    pub selection_end: i32,
}

impl From<Utf16TextEdit> for Utf16TextEditDto {
    fn from(v: Utf16TextEdit) -> Self {
        Self {
            start: v.start,
            end: v.end,
            replacement: v.replacement,
            selection_start: v.selection_start,
            selection_end: v.selection_end,
        }
    }
}

impl From<Utf16TextEditDto> for Utf16TextEdit {
    fn from(v: Utf16TextEditDto) -> Self {
        Self {
            start: v.start,
            end: v.end,
            replacement: v.replacement,
            selection_start: v.selection_start,
            selection_end: v.selection_end,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CutParagraphResultDto {
    pub edit: Utf16TextEditDto,
    pub clipboard: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct Utf16SelectionDto {
    pub start: i32,
    pub end: i32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum BlockTypeDto {
    Paragraph,
    Heading { level: u8 },
    Quote,
    BulletList,
    NumberedList,
    Checklist,
    Code,
    Mixed,
}

impl From<BlockType> for BlockTypeDto {
    fn from(v: BlockType) -> Self {
        match v {
            BlockType::Paragraph => Self::Paragraph,
            BlockType::Heading(level) => Self::Heading { level },
            BlockType::Quote => Self::Quote,
            BlockType::BulletList => Self::BulletList,
            BlockType::NumberedList => Self::NumberedList,
            BlockType::Checklist => Self::Checklist,
            BlockType::Code => Self::Code,
            BlockType::Mixed => Self::Mixed,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct ActiveFormatsDto {
    pub bold: bool,
    pub italic: bool,
    pub strikethrough: bool,
    pub highlight: bool,
    pub link: bool,
    pub bullet_list: bool,
    pub numbered_list: bool,
    pub checklist: bool,
    pub block: BlockTypeDto,
}

impl From<ActiveFormats> for ActiveFormatsDto {
    fn from(v: ActiveFormats) -> Self {
        Self {
            bold: v.bold,
            italic: v.italic,
            strikethrough: v.strikethrough,
            highlight: v.highlight,
            link: v.link,
            bullet_list: v.bullet_list,
            numbered_list: v.numbered_list,
            checklist: v.checklist,
            block: v.block.into(),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum InlineFormatDto {
    Bold,
    Italic,
    Highlight,
    Strikethrough,
}

impl From<InlineFormatDto> for InlineFormat {
    fn from(v: InlineFormatDto) -> Self {
        match v {
            InlineFormatDto::Bold => Self::Bold,
            InlineFormatDto::Italic => Self::Italic,
            InlineFormatDto::Highlight => Self::Highlight,
            InlineFormatDto::Strikethrough => Self::Strikethrough,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ListToggleKindDto {
    Bullet,
    Ordered,
    Task,
}

impl From<ListToggleKindDto> for ListToggleKind {
    fn from(v: ListToggleKindDto) -> Self {
        match v {
            ListToggleKindDto::Bullet => Self::Bullet,
            ListToggleKindDto::Ordered => Self::Ordered,
            ListToggleKindDto::Task => Self::Task,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum LineInsertPositionDto {
    Above,
    Below,
}

impl From<LineInsertPositionDto> for LineInsertPosition {
    fn from(v: LineInsertPositionDto) -> Self {
        match v {
            LineInsertPositionDto::Above => Self::Above,
            LineInsertPositionDto::Below => Self::Below,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ParagraphMoveDirectionDto {
    Up,
    Down,
}

impl From<ParagraphMoveDirectionDto> for ParagraphMoveDirection {
    fn from(v: ParagraphMoveDirectionDto) -> Self {
        match v {
            ParagraphMoveDirectionDto::Up => Self::Up,
            ParagraphMoveDirectionDto::Down => Self::Down,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ParagraphDuplicateDirectionDto {
    Up,
    Down,
}

impl From<ParagraphDuplicateDirectionDto> for ParagraphDuplicateDirection {
    fn from(v: ParagraphDuplicateDirectionDto) -> Self {
        match v {
            ParagraphDuplicateDirectionDto::Up => Self::Up,
            ParagraphDuplicateDirectionDto::Down => Self::Down,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ColumnSideDto {
    Left,
    Right,
}

impl From<ColumnSideDto> for ColumnSide {
    fn from(v: ColumnSideDto) -> Self {
        match v {
            ColumnSideDto::Left => Self::Left,
            ColumnSideDto::Right => Self::Right,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum Utf16ListTabResultDto {
    NotInList,
    ConsumedNoOp,
    Edit { edit: Utf16TextEditDto },
}

impl From<Utf16ListTabResult> for Utf16ListTabResultDto {
    fn from(v: Utf16ListTabResult) -> Self {
        match v {
            Utf16ListTabResult::NotInList => Self::NotInList,
            Utf16ListTabResult::ConsumedNoOp => Self::ConsumedNoOp,
            Utf16ListTabResult::Edit(edit) => Self::Edit { edit: edit.into() },
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum Utf16TableTabResultDto {
    MoveSelection { start: i32, end: i32 },
    Edit { edit: Utf16TextEditDto },
}

impl From<Utf16TableTabResult> for Utf16TableTabResultDto {
    fn from(v: Utf16TableTabResult) -> Self {
        match v {
            Utf16TableTabResult::MoveSelection(start, end) => Self::MoveSelection { start, end },
            Utf16TableTabResult::Edit(edit) => Self::Edit { edit: edit.into() },
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TableAppendResultDto {
    pub edit: Utf16TextEditDto,
    pub index: i32,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TableArrowEntryDto {
    pub table_index: i32,
    pub row: i32,
    pub col: i32,
    pub at_end: bool,
}

impl From<TableArrowEntryUtf16> for TableArrowEntryDto {
    fn from(v: TableArrowEntryUtf16) -> Self {
        Self {
            table_index: v.table_index,
            row: v.row,
            col: v.col,
            at_end: v.at_end,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TableCellPositionDto {
    pub table_index: i32,
    pub row: i32,
    pub col: i32,
}

impl From<TableCellPositionUtf16> for TableCellPositionDto {
    fn from(v: TableCellPositionUtf16) -> Self {
        Self {
            table_index: v.table_index,
            row: v.row,
            col: v.col,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct LivePreviewTableSelectionDto {
    pub table_index: i32,
    pub row: i32,
    pub col: i32,
    pub start: i32,
    pub end: i32,
}

impl From<LivePreviewTableSelection> for LivePreviewTableSelectionDto {
    fn from(v: LivePreviewTableSelection) -> Self {
        Self {
            table_index: v.table_index,
            row: v.row,
            col: v.col,
            start: v.start,
            end: v.end,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ToggleHeadingResultDto {
    pub collapsed: bool,
    pub move_cursor_to: i32,
    pub body_start: i32,
    pub body_end: i32,
}

impl From<ToggleHeadingUtf16Outcome> for ToggleHeadingResultDto {
    fn from(v: ToggleHeadingUtf16Outcome) -> Self {
        Self {
            collapsed: v.collapsed,
            move_cursor_to: v.move_cursor_to,
            body_start: v.body_start,
            body_end: v.body_end,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct EditorSearchResponseDto {
    pub count: i32,
    pub active_index: i32,
    pub active_start: i32,
    pub active_end: i32,
    pub error: String,
    pub table_index: i32,
    pub table_row: i32,
    pub table_col: i32,
    pub needs_table_refresh: bool,
    pub expanded_heading: bool,
    pub replaced_count: Option<i32>,
    pub match_utf16_ranges: Vec<i32>,
    pub active_utf16_ranges: Vec<i32>,
}

impl From<SearchResponse> for EditorSearchResponseDto {
    fn from(v: SearchResponse) -> Self {
        Self {
            count: v.count,
            active_index: v.active_index,
            active_start: v.active_start,
            active_end: v.active_end,
            error: v.error,
            table_index: v.table_index,
            table_row: v.table_row,
            table_col: v.table_col,
            needs_table_refresh: v.needs_table_refresh,
            expanded_heading: v.expanded_heading,
            replaced_count: v.replaced_count,
            match_utf16_ranges: v.match_utf16_ranges,
            active_utf16_ranges: v.active_utf16_ranges,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ResolvedMediaLinkDto {
    pub start: i32,
    pub end: i32,
    pub file_url: String,
    pub file_name: String,
    pub alt: String,
    pub kind: String,
    pub is_video: bool,
    pub is_remote: bool,
    pub is_missing: bool,
    pub can_preview: bool,
}

impl From<ResolvedMediaLink> for ResolvedMediaLinkDto {
    fn from(v: ResolvedMediaLink) -> Self {
        Self {
            start: v.start,
            end: v.end,
            file_url: v.file_url,
            file_name: v.file_name,
            alt: v.alt,
            kind: v.kind,
            is_video: v.is_video,
            is_remote: v.is_remote,
            is_missing: v.is_missing,
            can_preview: v.can_preview,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DocumentMediaSequenceDto {
    pub items: Vec<ResolvedMediaLinkDto>,
    pub index: i32,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CodeLanguageInfoDto {
    pub id: String,
    pub display_name: String,
    pub aliases: Vec<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, uniffi::Record)]
pub struct MediaLayoutDto {
    pub media_width: f64,
    pub media_height: f64,
    pub caption_height: f64,
    pub caption_font_size: f64,
    pub total_height: f64,
}

impl From<MediaLayout> for MediaLayoutDto {
    fn from(v: MediaLayout) -> Self {
        Self {
            media_width: v.media_width,
            media_height: v.media_height,
            caption_height: v.caption_height,
            caption_font_size: v.caption_font_size,
            total_height: v.total_height,
        }
    }
}
