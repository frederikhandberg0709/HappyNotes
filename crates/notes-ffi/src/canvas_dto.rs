use notes_core::{
    canvas::{Card, Position, Size},
    canvas_guides::{
        AlignmentGuide, ExtensionLine, GuideOrientation, GuideRect, MoveSnapResult,
        ResizeSnapResult, SpacingGuide,
    },
    canvas_store::{
        CanvasStore, CopyPayload, PasteOutcome, RelinkOutcome, RenameCardOutcome,
    },
    workspace::{parse_file_display_name, path_to_file_url},
};

#[derive(Debug, Clone, Copy, PartialEq, uniffi::Record)]
pub struct CanvasPositionDto {
    pub x: f64,
    pub y: f64,
}

impl From<Position> for CanvasPositionDto {
    fn from(v: Position) -> Self {
        Self { x: v.x, y: v.y }
    }
}

impl From<CanvasPositionDto> for Position {
    fn from(v: CanvasPositionDto) -> Self {
        Self { x: v.x, y: v.y }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, uniffi::Record)]
pub struct CanvasSizeDto {
    pub width: f64,
    pub height: f64,
}

impl From<Size> for CanvasSizeDto {
    fn from(v: Size) -> Self {
        Self {
            width: v.width,
            height: v.height,
        }
    }
}

impl From<CanvasSizeDto> for Size {
    fn from(v: CanvasSizeDto) -> Self {
        Self {
            width: v.width,
            height: v.height,
        }
    }
}

/// A card's new position and size, for `set_geometries`.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct CanvasGeometryDto {
    pub card_id: String,
    pub position: CanvasPositionDto,
    pub size: CanvasSizeDto,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct CanvasCardDto {
    pub id: String,
    pub kind: String,
    pub position: CanvasPositionDto,
    pub size: CanvasSizeDto,
    pub z_index: i64,
    pub folder_id: Option<String>,
    pub title: Option<String>,
    pub markdown_source: Option<String>,
    pub relative_path: Option<String>,
    /// The referenced file's name without its folder or visible extension, empty without a file.
    pub reference_base_name: String,
    /// The extension shown faded after `reference_base_name`, such as `.md`.
    pub reference_extension: String,
    pub resolved_path: Option<String>,
    pub file_url: Option<String>,
    pub url: Option<String>,
    pub background_color: Option<String>,
    pub border_color: Option<String>,
    pub font_size_points: Option<f64>,
    pub content_scale: f64,
    pub scroll_offset: Option<CanvasPositionDto>,
    pub magnification: Option<f64>,
    pub fields_json: String,
}

impl CanvasCardDto {
    pub(crate) fn from_card(card: &Card, store: &CanvasStore) -> Self {
        let relative_path = card.field("relativePath").map(str::to_owned);
        let resolved = relative_path
            .as_deref()
            .and_then(|rel| store.resolve_reference(rel));
        let file_url = resolved.as_deref().and_then(path_to_file_url);
        let resolved_path = resolved.map(|p| p.to_string_lossy().into_owned());
        let file_name = relative_path
            .as_deref()
            .map(|rel| rel.rsplit_once('/').map_or(rel, |(_, name)| name))
            .unwrap_or_default();
        let display_name = parse_file_display_name(file_name);
        let reference_base_name = display_name.base_name.to_owned();
        let reference_extension = display_name.visible_extension.to_owned();
        Self {
            id: card.id.to_string(),
            kind: card.kind.clone(),
            position: card.position.into(),
            size: card.size.into(),
            z_index: card.z_index,
            folder_id: card.field("folderId").map(str::to_owned),
            title: card.field("title").map(str::to_owned),
            markdown_source: card.markdown_source(),
            relative_path,
            reference_base_name,
            reference_extension,
            resolved_path,
            file_url,
            url: card.field("url").map(str::to_owned),
            background_color: card.color("backgroundColor").map(str::to_owned),
            border_color: card.color("borderColor").map(str::to_owned),
            font_size_points: card.font_size_points(),
            content_scale: card.content_scale(),
            scroll_offset: card.scroll_offset().map(Into::into),
            magnification: card.magnification(),
            fields_json: serde_json::to_string(&card.fields).unwrap_or_else(|_| "{}".to_string()),
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct CanvasStateDto {
    pub session_id: u64,
    pub path: Option<String>,
    pub reference_root: Option<String>,
    pub revision: u64,
    pub is_modified: bool,
    pub disk_changed: bool,
    pub can_undo: bool,
    pub can_redo: bool,
    pub cards: Vec<CanvasCardDto>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum NewCanvasCardDto {
    Text { text: String },
    Link { url: String },
    Web { url: String },
    Folder,
    File { path: String },
}

#[derive(Debug, Clone, Copy, PartialEq, uniffi::Record)]
pub struct GuideRectDto {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

impl From<GuideRectDto> for GuideRect {
    fn from(v: GuideRectDto) -> Self {
        GuideRect::new(v.x, v.y, v.width, v.height)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum GuideOrientationDto {
    Vertical,
    Horizontal,
}

impl From<GuideOrientation> for GuideOrientationDto {
    fn from(v: GuideOrientation) -> Self {
        match v {
            GuideOrientation::Vertical => Self::Vertical,
            GuideOrientation::Horizontal => Self::Horizontal,
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct AlignmentGuideDto {
    pub orientation: GuideOrientationDto,
    pub position: f64,
    pub start: f64,
    pub end: f64,
    pub markers: Vec<f64>,
}

impl From<AlignmentGuide> for AlignmentGuideDto {
    fn from(v: AlignmentGuide) -> Self {
        Self {
            orientation: v.orientation.into(),
            position: v.position,
            start: v.start,
            end: v.end,
            markers: v.markers,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, uniffi::Record)]
pub struct ExtensionLineDto {
    pub orientation: GuideOrientationDto,
    pub position: f64,
    pub start: f64,
    pub end: f64,
}

impl From<ExtensionLine> for ExtensionLineDto {
    fn from(v: ExtensionLine) -> Self {
        Self {
            orientation: v.orientation.into(),
            position: v.position,
            start: v.start,
            end: v.end,
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct SpacingGuideDto {
    pub orientation: GuideOrientationDto,
    pub start: f64,
    pub end: f64,
    pub cross_position: f64,
    pub distance: f64,
    pub extension: Option<ExtensionLineDto>,
}

impl From<SpacingGuide> for SpacingGuideDto {
    fn from(v: SpacingGuide) -> Self {
        Self {
            orientation: v.orientation.into(),
            start: v.start,
            end: v.end,
            cross_position: v.cross_position,
            distance: v.distance,
            extension: v.extension.map(Into::into),
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct CanvasGuideResultDto {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
    pub scale: f64,
    pub snapped_x: bool,
    pub snapped_y: bool,
    pub alignment_guides: Vec<AlignmentGuideDto>,
    pub spacing_guides: Vec<SpacingGuideDto>,
}

impl CanvasGuideResultDto {
    pub(crate) fn from_move(rect: GuideRect, v: MoveSnapResult) -> Self {
        Self {
            x: v.x,
            y: v.y,
            width: rect.width,
            height: rect.height,
            scale: 1.0,
            snapped_x: v.snapped_x,
            snapped_y: v.snapped_y,
            alignment_guides: v.alignment_guides.into_iter().map(Into::into).collect(),
            spacing_guides: v.spacing_guides.into_iter().map(Into::into).collect(),
        }
    }

    pub(crate) fn from_resize(v: ResizeSnapResult) -> Self {
        Self {
            x: v.x,
            y: v.y,
            width: v.width,
            height: v.height,
            scale: v.scale,
            snapped_x: v.snapped,
            snapped_y: v.snapped,
            alignment_guides: v.alignment_guides.into_iter().map(Into::into).collect(),
            spacing_guides: v.spacing_guides.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum CanvasRenameCardResultDto {
    Unchanged,
    CardRenamed,
    FileRenamed {
        old_path: String,
        new_path: String,
        new_name: String,
    },
}

impl From<RenameCardOutcome> for CanvasRenameCardResultDto {
    fn from(v: RenameCardOutcome) -> Self {
        match v {
            RenameCardOutcome::Unchanged => Self::Unchanged,
            RenameCardOutcome::CardRenamed => Self::CardRenamed,
            RenameCardOutcome::FileRenamed {
                old_path,
                new_path,
                new_name,
            } => Self::FileRenamed {
                old_path: old_path.to_string_lossy().into_owned(),
                new_path: new_path.to_string_lossy().into_owned(),
                new_name,
            },
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CanvasRelinkResultDto {
    pub changed: bool,
    pub relative_path: String,
    pub resolved_path: String,
    pub copied: bool,
}

impl From<RelinkOutcome> for CanvasRelinkResultDto {
    fn from(v: RelinkOutcome) -> Self {
        Self {
            changed: v.changed,
            relative_path: v.relative_path,
            resolved_path: v.resolved_path.to_string_lossy().into_owned(),
            copied: v.copied,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CanvasCopyPayloadDto {
    pub serialized_cards: String,
    pub plain_text: String,
    pub file_paths: Vec<String>,
}

impl From<CopyPayload> for CanvasCopyPayloadDto {
    fn from(v: CopyPayload) -> Self {
        Self {
            serialized_cards: v.serialized_cards,
            plain_text: v.plain_text,
            file_paths: v
                .file_paths
                .into_iter()
                .map(|p| p.to_string_lossy().into_owned())
                .collect(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CanvasPasteResultDto {
    pub ids: Vec<String>,
    pub skipped: u64,
    pub imported_files: u64,
}

impl From<PasteOutcome> for CanvasPasteResultDto {
    fn from(v: PasteOutcome) -> Self {
        Self {
            ids: v.ids.into_iter().map(|id| id.to_string()).collect(),
            skipped: v.skipped as u64,
            imported_files: v.imported_files as u64,
        }
    }
}
