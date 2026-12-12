use std::pin::Pin;

use cxx_qt::CxxQtType;
use cxx_qt_lib::{QMap, QMapPair_QString_QVariant, QString, QVariant};

type VariantMap = QMap<QMapPair_QString_QVariant>;

pub const INITIAL_HOVER_DELAY_MS: i32 = 1000;
pub const ACCELERATED_HOVER_DELAY_MS: i32 = 100;
pub const HOVER_ACCELERATION_WINDOW_MS: i64 = 1000;

pub const DEFAULT_PREVIEW_WIDTH: f64 = 200.0;
pub const DEFAULT_PREVIEW_HEIGHT: f64 = 250.0;
pub const IMAGE_PREVIEW_MAX_WIDTH: f64 = 250.0;
pub const IMAGE_PREVIEW_MAX_HEIGHT: f64 = 250.0;
pub const IMAGE_PREVIEW_MIN_WIDTH: f64 = 100.0;
pub const IMAGE_PREVIEW_MIN_HEIGHT: f64 = 100.0;
pub const OVERLAY_GAP: f64 = 12.0;
pub const OVERLAY_WINDOW_PADDING: f64 = 12.0;
pub const TOOLTIP_GAP: f64 = 4.0;
pub const TOOLTIP_WINDOW_PADDING: f64 = 8.0;

#[cxx_qt::bridge]
mod ffi {
    unsafe extern "C++" {
        include!("cxx-qt-lib/qstring.h");
        type QString = cxx_qt_lib::QString;
        include!("cxx-qt-lib/qvariant.h");
        type QVariant = cxx_qt_lib::QVariant;
    }

    extern "RustQt" {
        #[qobject]
        #[qml_element]
        #[qproperty(i32, initial_delay_ms, cxx_name = "initialDelayMs")]
        type HoverPreviewController = super::HoverPreviewControllerRust;

        #[qinvokable]
        #[cxx_name = "supportsKind"]
        fn supports_kind(self: &HoverPreviewController, kind: &QString) -> bool;

        #[qinvokable]
        #[cxx_name = "hoverEnter"]
        fn hover_enter(
            self: Pin<&mut HoverPreviewController>,
            url: &QString,
            kind: &QString,
            now_ms: i64,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "hoverExit"]
        fn hover_exit(
            self: Pin<&mut HoverPreviewController>,
            url: &QString,
            now_ms: i64,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "markPreviewShown"]
        fn mark_preview_shown(self: Pin<&mut HoverPreviewController>, url: &QString) -> bool;

        #[qinvokable]
        #[cxx_name = "dismiss"]
        fn dismiss(
            self: Pin<&mut HoverPreviewController>,
            now_ms: i64,
            record_acceleration: bool,
        ) -> bool;

        #[qinvokable]
        #[cxx_name = "imagePreviewSize"]
        fn image_preview_size(
            self: &HoverPreviewController,
            natural_width: f64,
            natural_height: f64,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "overlayPosition"]
        fn overlay_position(
            self: &HoverPreviewController,
            anchor_x: f64,
            anchor_y: f64,
            anchor_width: f64,
            anchor_height: f64,
            preview_width: f64,
            preview_height: f64,
            container_width: f64,
            container_height: f64,
            preferred_edge: &QString,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "tooltipPosition"]
        fn tooltip_position(
            self: &HoverPreviewController,
            anchor_x: f64,
            anchor_y: f64,
            anchor_width: f64,
            anchor_height: f64,
            tooltip_width: f64,
            tooltip_height: f64,
            container_width: f64,
            container_height: f64,
            corner_radius: f64,
            arrow_half_height: f64,
        ) -> QVariant;
    }
}

pub struct HoverPreviewControllerRust {
    state: HoverPreviewState,
    initial_delay_ms: i32,
}

impl Default for HoverPreviewControllerRust {
    fn default() -> Self {
        Self {
            state: HoverPreviewState::default(),
            initial_delay_ms: INITIAL_HOVER_DELAY_MS,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PreviewOverlayEdge {
    Above,
    Below,
    Left,
    Right,
}

impl PreviewOverlayEdge {
    fn from_str(value: &str) -> Self {
        match value {
            "above" => Self::Above,
            "below" => Self::Below,
            "left" => Self::Left,
            _ => Self::Right,
        }
    }

    fn opposite(self) -> Self {
        match self {
            Self::Above => Self::Below,
            Self::Below => Self::Above,
            Self::Left => Self::Right,
            Self::Right => Self::Left,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Rect {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

impl Rect {
    fn min_x(self) -> f64 {
        self.x
    }
    fn max_x(self) -> f64 {
        self.x + self.width
    }
    fn mid_x(self) -> f64 {
        self.x + self.width * 0.5
    }
    fn min_y(self) -> f64 {
        self.y
    }
    fn max_y(self) -> f64 {
        self.y + self.height
    }
    fn mid_y(self) -> f64 {
        self.y + self.height * 0.5
    }
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Size {
    pub width: f64,
    pub height: f64,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Point {
    pub x: f64,
    pub y: f64,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct TooltipLayout {
    pub x: f64,
    pub y: f64,
    pub arrow_side: PreviewOverlayEdge,
    pub arrow_center_y: f64,
}

/// Returns whether the target kind supports a timed hover overlay.
pub fn supports_hover_preview_kind(kind: &str) -> bool {
    matches!(
        kind,
        "image" | "video" | "markdown" | "canvas" | "folder" | "button-tooltip"
    )
}

/// Exact port of AppKit's `ImagePreviewOverlayUtility.calculatePreviewSize(for:)`.
pub fn calculate_image_preview_size(natural_width: f64, natural_height: f64) -> Size {
    if !natural_width.is_finite()
        || !natural_height.is_finite()
        || natural_width <= 0.0
        || natural_height <= 0.0
    {
        return Size {
            width: DEFAULT_PREVIEW_WIDTH,
            height: DEFAULT_PREVIEW_HEIGHT,
        };
    }

    let mut width = natural_width;
    let mut height = natural_height;

    let width_ratio = IMAGE_PREVIEW_MAX_WIDTH / width;
    let height_ratio = IMAGE_PREVIEW_MAX_HEIGHT / height;
    if width_ratio < 1.0 || height_ratio < 1.0 {
        let scale_down = width_ratio.min(height_ratio);
        width *= scale_down;
        height *= scale_down;
    }

    if width < IMAGE_PREVIEW_MIN_WIDTH && height < IMAGE_PREVIEW_MIN_HEIGHT {
        let width_scale_up = IMAGE_PREVIEW_MIN_WIDTH / width;
        let height_scale_up = IMAGE_PREVIEW_MIN_HEIGHT / height;
        let scale_up = width_scale_up.max(height_scale_up);
        width *= scale_up;
        height *= scale_up;

        let safe_scale = (IMAGE_PREVIEW_MAX_WIDTH / width).min(IMAGE_PREVIEW_MAX_HEIGHT / height);
        if safe_scale < 1.0 {
            width *= safe_scale;
            height *= safe_scale;
        }
    }

    Size { width, height }
}

/// Exact port of AppKit's `PreviewOverlayLayout.position(adjacentTo:previewSize:in:preferredEdge:)`,
/// returning the top-left origin in container coordinates.
pub fn compute_overlay_position(
    anchor: Rect,
    preview_size: Size,
    container_size: Size,
    preferred_edge: PreviewOverlayEdge,
) -> Point {
    let center = compute_overlay_center(anchor, preview_size, container_size, preferred_edge);
    Point {
        x: center.x - preview_size.width * 0.5,
        y: center.y - preview_size.height * 0.5,
    }
}

fn compute_overlay_center(
    anchor: Rect,
    preview_size: Size,
    container_size: Size,
    preferred_edge: PreviewOverlayEdge,
) -> Point {
    let preferred = center_adjacent_to(anchor, preview_size, preferred_edge);
    if fits(preferred, preview_size, container_size) {
        return preferred;
    }

    let fallback_edge = preferred_edge.opposite();
    let fallback = center_adjacent_to(anchor, preview_size, fallback_edge);
    if fits(fallback, preview_size, container_size) {
        return fallback;
    }

    let preferred_overflow = overflow_amount(preferred, preview_size, container_size);
    let fallback_overflow = overflow_amount(fallback, preview_size, container_size);
    let chosen = if fallback_overflow < preferred_overflow {
        fallback
    } else {
        preferred
    };
    clamp_center(chosen, preview_size, container_size)
}

fn center_adjacent_to(anchor: Rect, preview_size: Size, edge: PreviewOverlayEdge) -> Point {
    match edge {
        PreviewOverlayEdge::Above => Point {
            x: anchor.mid_x(),
            y: anchor.min_y() - OVERLAY_GAP - preview_size.height * 0.5,
        },
        PreviewOverlayEdge::Below => Point {
            x: anchor.mid_x(),
            y: anchor.max_y() + OVERLAY_GAP + preview_size.height * 0.5,
        },
        PreviewOverlayEdge::Left => Point {
            x: anchor.min_x() - OVERLAY_GAP - preview_size.width * 0.5,
            y: anchor.mid_y(),
        },
        PreviewOverlayEdge::Right => Point {
            x: anchor.max_x() + OVERLAY_GAP + preview_size.width * 0.5,
            y: anchor.mid_y(),
        },
    }
}

fn fits(center: Point, preview_size: Size, container_size: Size) -> bool {
    let min_x = center.x - preview_size.width * 0.5;
    let max_x = center.x + preview_size.width * 0.5;
    let min_y = center.y - preview_size.height * 0.5;
    let max_y = center.y + preview_size.height * 0.5;

    min_x >= OVERLAY_WINDOW_PADDING
        && min_y >= OVERLAY_WINDOW_PADDING
        && max_x <= container_size.width - OVERLAY_WINDOW_PADDING
        && max_y <= container_size.height - OVERLAY_WINDOW_PADDING
}

fn overflow_amount(center: Point, preview_size: Size, container_size: Size) -> f64 {
    let min_x = center.x - preview_size.width * 0.5;
    let max_x = center.x + preview_size.width * 0.5;
    let min_y = center.y - preview_size.height * 0.5;
    let max_y = center.y + preview_size.height * 0.5;

    (OVERLAY_WINDOW_PADDING - min_x).max(0.0)
        + (max_x - (container_size.width - OVERLAY_WINDOW_PADDING)).max(0.0)
        + (OVERLAY_WINDOW_PADDING - min_y).max(0.0)
        + (max_y - (container_size.height - OVERLAY_WINDOW_PADDING)).max(0.0)
}

fn clamp_center(center: Point, preview_size: Size, container_size: Size) -> Point {
    Point {
        x: clamp_coordinate(center.x, preview_size.width, container_size.width),
        y: clamp_coordinate(center.y, preview_size.height, container_size.height),
    }
}

fn clamp_coordinate(coord: f64, content_length: f64, container_length: f64) -> f64 {
    let minimum = OVERLAY_WINDOW_PADDING + content_length * 0.5;
    let maximum = container_length - OVERLAY_WINDOW_PADDING - content_length * 0.5;
    if minimum > maximum {
        return container_length * 0.5;
    }
    coord.clamp(minimum, maximum)
}

/// Position a compact sidebar tooltip with a pointer arrow adjacent to `anchor` (preferring
/// the right edge of the sidebar with a left-pointing arrow, falling back to the left edge
/// if the container is too narrow), keeping the arrow aligned with the hovered row even when
/// clamped vertically against the window edges.
pub fn compute_tooltip_position(
    anchor: Rect,
    tooltip_size: Size,
    container_size: Size,
    corner_radius: f64,
    arrow_half_height: f64,
) -> TooltipLayout {
    let right_x = anchor.max_x() + TOOLTIP_GAP;
    let left_x = anchor.min_x() - TOOLTIP_GAP - tooltip_size.width;
    let (x, arrow_side) = if right_x + tooltip_size.width <= container_size.width - TOOLTIP_WINDOW_PADDING {
        (right_x, PreviewOverlayEdge::Left)
    } else if left_x >= TOOLTIP_WINDOW_PADDING {
        (left_x, PreviewOverlayEdge::Right)
    } else {
        let max_x = (container_size.width - TOOLTIP_WINDOW_PADDING - tooltip_size.width)
            .max(TOOLTIP_WINDOW_PADDING);
        (right_x.clamp(TOOLTIP_WINDOW_PADDING, max_x), PreviewOverlayEdge::Left)
    };

    let anchor_mid_y = anchor.mid_y();
    let min_y = TOOLTIP_WINDOW_PADDING;
    let max_y = (container_size.height - TOOLTIP_WINDOW_PADDING - tooltip_size.height).max(min_y);
    let y = (anchor_mid_y - tooltip_size.height * 0.5).clamp(min_y, max_y);

    let min_arrow_y = (corner_radius + arrow_half_height).min(tooltip_size.height * 0.5);
    let max_arrow_y = (tooltip_size.height - min_arrow_y).max(min_arrow_y);
    let arrow_center_y = (anchor_mid_y - y).clamp(min_arrow_y, max_arrow_y);

    TooltipLayout {
        x,
        y,
        arrow_side,
        arrow_center_y,
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HoverEnterDecision {
    pub should_schedule: bool,
    pub delay_ms: i32,
    pub dismiss_current: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HoverExitDecision {
    pub should_dismiss: bool,
    pub cancel_timer: bool,
}

#[derive(Debug, Default)]
pub struct HoverPreviewState {
    hovered_url: Option<String>,
    active_url: Option<String>,
    last_dismiss_ms: Option<i64>,
}

impl HoverPreviewState {
    fn is_within_acceleration_window(&self, now_ms: i64) -> bool {
        self.last_dismiss_ms.is_some_and(|dismissed| {
            let elapsed = now_ms.saturating_sub(dismissed);
            (0..HOVER_ACCELERATION_WINDOW_MS).contains(&elapsed)
        })
    }

    pub fn hover_enter(&mut self, url: &str, kind: &str, now_ms: i64) -> HoverEnterDecision {
        if url.is_empty() || !supports_hover_preview_kind(kind) {
            let had_active = self.active_url.is_some();
            if had_active {
                self.last_dismiss_ms = Some(now_ms);
            }
            self.hovered_url = None;
            self.active_url = None;
            return HoverEnterDecision {
                should_schedule: false,
                delay_ms: 0,
                dismiss_current: had_active,
            };
        }

        // Already showing preview for this exact target.
        if self.active_url.as_deref() == Some(url) {
            self.hovered_url = Some(url.to_string());
            return HoverEnterDecision {
                should_schedule: false,
                delay_ms: 0,
                dismiss_current: false,
            };
        }

        // Switching from a different currently-visible overlay triggers accelerated hover.
        let mut dismiss_current = false;
        if self.active_url.is_some() {
            self.last_dismiss_ms = Some(now_ms);
            self.active_url = None;
            dismiss_current = true;
        }

        self.hovered_url = Some(url.to_string());
        let delay_ms = if self.is_within_acceleration_window(now_ms) {
            ACCELERATED_HOVER_DELAY_MS
        } else {
            INITIAL_HOVER_DELAY_MS
        };

        HoverEnterDecision {
            should_schedule: true,
            delay_ms,
            dismiss_current,
        }
    }

    pub fn hover_exit(&mut self, url: &str, now_ms: i64) -> HoverExitDecision {
        if url.is_empty() {
            return HoverExitDecision {
                should_dismiss: false,
                cancel_timer: false,
            };
        }

        let matches_hovered = self.hovered_url.as_deref() == Some(url);
        let matches_active = self.active_url.as_deref() == Some(url);
        if !matches_hovered && !matches_active {
            // Pointer already entered another row before Qt delivered this row's exit.
            return HoverExitDecision {
                should_dismiss: false,
                cancel_timer: false,
            };
        }

        if matches_hovered {
            self.hovered_url = None;
        }

        if matches_active {
            self.active_url = None;
            self.last_dismiss_ms = Some(now_ms);
            return HoverExitDecision {
                should_dismiss: true,
                cancel_timer: true,
            };
        }

        // Exited before the hover timer elapsed; cancel pending timer without
        // falsely arming hover acceleration.
        HoverExitDecision {
            should_dismiss: false,
            cancel_timer: true,
        }
    }

    pub fn mark_preview_shown(&mut self, url: &str) -> bool {
        if url.is_empty() {
            return false;
        }
        if self.hovered_url.as_deref() != Some(url) && self.active_url.as_deref() != Some(url) {
            return false;
        }
        self.active_url = Some(url.to_string());
        true
    }

    pub fn dismiss(&mut self, now_ms: i64, record_acceleration: bool) -> bool {
        let had_active = self.active_url.is_some();
        if record_acceleration {
            if had_active {
                self.last_dismiss_ms = Some(now_ms);
            }
        } else {
            self.last_dismiss_ms = None;
        }
        self.hovered_url = None;
        self.active_url = None;
        had_active
    }
}

impl ffi::HoverPreviewController {
    fn supports_kind(&self, kind: &QString) -> bool {
        supports_hover_preview_kind(&kind.to_string())
    }

    fn hover_enter(
        mut self: Pin<&mut Self>,
        url: &QString,
        kind: &QString,
        now_ms: i64,
    ) -> QVariant {
        let decision = self
            .as_mut()
            .rust_mut()
            .state
            .hover_enter(&url.to_string(), &kind.to_string(), now_ms);
        let delay_ms = if decision.delay_ms == INITIAL_HOVER_DELAY_MS {
            self.rust().initial_delay_ms
        } else {
            decision.delay_ms
        };
        let mut map = VariantMap::default();
        map.insert(
            QString::from("shouldSchedule"),
            QVariant::from(&decision.should_schedule),
        );
        map.insert(QString::from("delayMs"), QVariant::from(&delay_ms));
        map.insert(
            QString::from("dismissCurrent"),
            QVariant::from(&decision.dismiss_current),
        );
        QVariant::from(&map)
    }

    fn hover_exit(mut self: Pin<&mut Self>, url: &QString, now_ms: i64) -> QVariant {
        let decision = self
            .as_mut()
            .rust_mut()
            .state
            .hover_exit(&url.to_string(), now_ms);
        let mut map = VariantMap::default();
        map.insert(
            QString::from("shouldDismiss"),
            QVariant::from(&decision.should_dismiss),
        );
        map.insert(
            QString::from("cancelTimer"),
            QVariant::from(&decision.cancel_timer),
        );
        QVariant::from(&map)
    }

    fn mark_preview_shown(mut self: Pin<&mut Self>, url: &QString) -> bool {
        self.as_mut()
            .rust_mut()
            .state
            .mark_preview_shown(&url.to_string())
    }

    fn dismiss(mut self: Pin<&mut Self>, now_ms: i64, record_acceleration: bool) -> bool {
        self.as_mut()
            .rust_mut()
            .state
            .dismiss(now_ms, record_acceleration)
    }

    fn image_preview_size(&self, natural_width: f64, natural_height: f64) -> QVariant {
        let size = calculate_image_preview_size(natural_width, natural_height);
        let mut map = VariantMap::default();
        map.insert(QString::from("width"), QVariant::from(&size.width));
        map.insert(QString::from("height"), QVariant::from(&size.height));
        QVariant::from(&map)
    }

    #[allow(clippy::too_many_arguments)]
    fn overlay_position(
        &self,
        anchor_x: f64,
        anchor_y: f64,
        anchor_width: f64,
        anchor_height: f64,
        preview_width: f64,
        preview_height: f64,
        container_width: f64,
        container_height: f64,
        preferred_edge: &QString,
    ) -> QVariant {
        let edge = PreviewOverlayEdge::from_str(&preferred_edge.to_string());
        let pos = compute_overlay_position(
            Rect {
                x: anchor_x,
                y: anchor_y,
                width: anchor_width,
                height: anchor_height,
            },
            Size {
                width: preview_width,
                height: preview_height,
            },
            Size {
                width: container_width,
                height: container_height,
            },
            edge,
        );
        let mut map = VariantMap::default();
        map.insert(QString::from("x"), QVariant::from(&pos.x));
        map.insert(QString::from("y"), QVariant::from(&pos.y));
        QVariant::from(&map)
    }

    #[allow(clippy::too_many_arguments)]
    fn tooltip_position(
        &self,
        anchor_x: f64,
        anchor_y: f64,
        anchor_width: f64,
        anchor_height: f64,
        tooltip_width: f64,
        tooltip_height: f64,
        container_width: f64,
        container_height: f64,
        corner_radius: f64,
        arrow_half_height: f64,
    ) -> QVariant {
        let layout = compute_tooltip_position(
            Rect {
                x: anchor_x,
                y: anchor_y,
                width: anchor_width,
                height: anchor_height,
            },
            Size {
                width: tooltip_width,
                height: tooltip_height,
            },
            Size {
                width: container_width,
                height: container_height,
            },
            corner_radius,
            arrow_half_height,
        );
        let arrow_side = match layout.arrow_side {
            PreviewOverlayEdge::Right => "right",
            _ => "left",
        };
        let mut map = VariantMap::default();
        map.insert(QString::from("x"), QVariant::from(&layout.x));
        map.insert(QString::from("y"), QVariant::from(&layout.y));
        map.insert(
            QString::from("arrowSide"),
            QVariant::from(&QString::from(arrow_side)),
        );
        map.insert(
            QString::from("arrowCenterY"),
            QVariant::from(&layout.arrow_center_y),
        );
        QVariant::from(&map)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn approx_eq(a: f64, b: f64) -> bool {
        (a - b).abs() < 1e-6
    }

    #[test]
    fn calculates_image_preview_sizes_matching_appkit_rules() {
        // Invalid dimensions fall back to default 200x250.
        let invalid = calculate_image_preview_size(0.0, 100.0);
        assert!(approx_eq(invalid.width, 200.0) && approx_eq(invalid.height, 250.0));

        // Large landscape image scales down to fit 250x250.
        let landscape = calculate_image_preview_size(1000.0, 500.0);
        assert!(approx_eq(landscape.width, 250.0) && approx_eq(landscape.height, 125.0));

        // Large portrait image scales down to fit 250x250.
        let portrait = calculate_image_preview_size(600.0, 1200.0);
        assert!(approx_eq(portrait.width, 125.0) && approx_eq(portrait.height, 250.0));

        // Medium image within [100..250] stays at natural size.
        let medium = calculate_image_preview_size(180.0, 120.0);
        assert!(approx_eq(medium.width, 180.0) && approx_eq(medium.height, 120.0));

        // Small square scales up to min 100x100.
        let small = calculate_image_preview_size(50.0, 50.0);
        assert!(approx_eq(small.width, 100.0) && approx_eq(small.height, 100.0));

        // Tiny extreme aspect ratio scales up then safety-clamps to max 250.
        let extreme = calculate_image_preview_size(10.0, 40.0);
        assert!(approx_eq(extreme.width, 62.5) && approx_eq(extreme.height, 250.0));
    }

    #[test]
    fn positions_overlay_to_right_of_sidebar_and_clamps_near_window_edges() {
        let container = Size {
            width: 860.0,
            height: 480.0,
        };
        let preview = Size {
            width: 200.0,
            height: 150.0,
        };

        // Middle of sidebar: places 12px to the right, vertically centered on row.
        let mid_row = Rect {
            x: 0.0,
            y: 200.0,
            width: 240.0,
            height: 28.0,
        };
        let mid_pos = compute_overlay_position(mid_row, preview, container, PreviewOverlayEdge::Right);
        assert!(approx_eq(mid_pos.x, 252.0));
        assert!(approx_eq(mid_pos.y, 214.0 - 75.0));

        // Near bottom of window: keeps right side, clamps bottom edge to 12px padding.
        let bottom_row = Rect {
            x: 0.0,
            y: 440.0,
            width: 240.0,
            height: 28.0,
        };
        let bottom_pos =
            compute_overlay_position(bottom_row, preview, container, PreviewOverlayEdge::Right);
        assert!(approx_eq(bottom_pos.x, 252.0));
        assert!(approx_eq(bottom_pos.y, 480.0 - 12.0 - 150.0));

        // Near top of window: keeps right side, clamps top edge to 12px padding.
        let top_row = Rect {
            x: 0.0,
            y: 10.0,
            width: 240.0,
            height: 28.0,
        };
        let top_pos = compute_overlay_position(top_row, preview, container, PreviewOverlayEdge::Right);
        assert!(approx_eq(top_pos.x, 252.0));
        assert!(approx_eq(top_pos.y, 12.0));
    }

    #[test]
    fn positions_tab_overlay_below_tab_and_clamps_horizontally() {
        let container = Size {
            width: 860.0,
            height: 480.0,
        };
        let preview = Size {
            width: 200.0,
            height: 150.0,
        };

        // Centered tab: places 12px below the tab, horizontally centered on tab.
        let mid_tab = Rect {
            x: 400.0,
            y: 5.0,
            width: 120.0,
            height: 29.0,
        };
        let mid_pos =
            compute_overlay_position(mid_tab, preview, container, PreviewOverlayEdge::Below);
        assert!(approx_eq(mid_pos.x, 460.0 - 100.0));
        assert!(approx_eq(mid_pos.y, 34.0 + 12.0));

        // Tab near right edge of window: stays below tab, clamps right edge to 12px padding.
        let right_tab = Rect {
            x: 760.0,
            y: 5.0,
            width: 90.0,
            height: 29.0,
        };
        let right_pos =
            compute_overlay_position(right_tab, preview, container, PreviewOverlayEdge::Below);
        assert!(approx_eq(right_pos.x, 860.0 - 12.0 - 200.0));
        assert!(approx_eq(right_pos.y, 34.0 + 12.0));

        // Tab near left edge of window: stays below tab, clamps left edge to 12px padding.
        let left_tab = Rect {
            x: 20.0,
            y: 5.0,
            width: 90.0,
            height: 29.0,
        };
        let left_pos =
            compute_overlay_position(left_tab, preview, container, PreviewOverlayEdge::Below);
        assert!(approx_eq(left_pos.x, 12.0));
        assert!(approx_eq(left_pos.y, 34.0 + 12.0));
    }

    #[test]
    fn hover_timer_delays_initial_preview_and_accelerates_when_switching_files() {
        let mut state = HoverPreviewState::default();

        // 1. Initial hover uses full 1000ms delay.
        let enter_a = state.hover_enter("file:///a.png", "image", 1000);
        assert_eq!(
            enter_a,
            HoverEnterDecision {
                should_schedule: true,
                delay_ms: INITIAL_HOVER_DELAY_MS,
                dismiss_current: false,
            }
        );

        // Preview becomes visible after delay.
        assert!(state.mark_preview_shown("file:///a.png"));

        // 2. Exit file A -> dismisses visible preview and starts acceleration window.
        let exit_a = state.hover_exit("file:///a.png", 2500);
        assert_eq!(
            exit_a,
            HoverExitDecision {
                should_dismiss: true,
                cancel_timer: true,
            }
        );

        // 3. Enter file B within 1000ms -> uses accelerated 100ms delay.
        let enter_b = state.hover_enter("file:///b.png", "image", 2650);
        assert_eq!(
            enter_b,
            HoverEnterDecision {
                should_schedule: true,
                delay_ms: ACCELERATED_HOVER_DELAY_MS,
                dismiss_current: false,
            }
        );
        assert!(state.mark_preview_shown("file:///b.png"));

        // 4. Exit file B and wait longer than acceleration window -> back to 1000ms.
        state.hover_exit("file:///b.png", 3000);
        let enter_c = state.hover_enter("file:///c.png", "image", 4200);
        assert_eq!(enter_c.delay_ms, INITIAL_HOVER_DELAY_MS);
    }

    #[test]
    fn quick_sweep_before_preview_appears_does_not_arm_acceleration() {
        let mut state = HoverPreviewState::default();

        let enter_a = state.hover_enter("file:///a.png", "image", 1000);
        assert_eq!(enter_a.delay_ms, INITIAL_HOVER_DELAY_MS);

        // Exit after only 80ms before preview was ever shown.
        let exit_a = state.hover_exit("file:///a.png", 1080);
        assert_eq!(
            exit_a,
            HoverExitDecision {
                should_dismiss: false,
                cancel_timer: true,
            }
        );

        // Hovering file B must still wait the full 1000ms.
        let enter_b = state.hover_enter("file:///b.png", "image", 1100);
        assert_eq!(enter_b.delay_ms, INITIAL_HOVER_DELAY_MS);
    }

    #[test]
    fn out_of_order_enter_before_exit_switches_cleanly_with_acceleration() {
        let mut state = HoverPreviewState::default();

        state.hover_enter("file:///a.png", "image", 1000);
        assert!(state.mark_preview_shown("file:///a.png"));

        // Row B enters before Qt delivers Row A's exit.
        let enter_b = state.hover_enter("file:///b.png", "image", 2500);
        assert_eq!(
            enter_b,
            HoverEnterDecision {
                should_schedule: true,
                delay_ms: ACCELERATED_HOVER_DELAY_MS,
                dismiss_current: true,
            }
        );

        // Late exit for Row A must be ignored so Row B stays armed.
        let late_exit_a = state.hover_exit("file:///a.png", 2505);
        assert_eq!(
            late_exit_a,
            HoverExitDecision {
                should_dismiss: false,
                cancel_timer: false,
            }
        );

        assert!(state.mark_preview_shown("file:///b.png"));
    }

    #[test]
    fn moving_across_unsupported_file_preserves_acceleration_window() {
        let mut state = HoverPreviewState::default();

        state.hover_enter("file:///a.png", "image", 1000);
        assert!(state.mark_preview_shown("file:///a.png"));

        // An unsupported file dismisses A and arms the acceleration window.
        let enter_text = state.hover_enter("file:///note.txt", "file", 2200);
        assert_eq!(
            enter_text,
            HoverEnterDecision {
                should_schedule: false,
                delay_ms: 0,
                dismiss_current: true,
            }
        );

        // Move onto image B 300ms later: accelerated!
        let enter_b = state.hover_enter("file:///b.png", "image", 2500);
        assert_eq!(enter_b.delay_ms, ACCELERATED_HOVER_DELAY_MS);
    }

    #[test]
    fn dismiss_without_acceleration_resets_delay_back_to_initial() {
        let mut state = HoverPreviewState::default();

        state.hover_enter("file:///a.png", "image", 1000);
        assert!(state.mark_preview_shown("file:///a.png"));

        // Clicking a file or opening a modal resets acceleration.
        assert!(state.dismiss(2200, false));

        let enter_b = state.hover_enter("file:///b.png", "image", 2300);
        assert_eq!(enter_b.delay_ms, INITIAL_HOVER_DELAY_MS);
    }

    #[test]
    fn shares_hover_acceleration_between_previews_and_tooltips() {
        assert!(supports_hover_preview_kind("image"));
        assert!(supports_hover_preview_kind("video"));
        assert!(supports_hover_preview_kind("folder"));
        assert!(supports_hover_preview_kind("button-tooltip"));
        assert!(supports_hover_preview_kind("markdown"));
        assert!(supports_hover_preview_kind("canvas"));
        assert!(!supports_hover_preview_kind("note"));
        assert!(!supports_hover_preview_kind("empty"));
        assert!(!supports_hover_preview_kind("file"));

        let mut state = HoverPreviewState::default();

        // Initial hover on a video uses full 1000ms delay.
        let enter_video = state.hover_enter("file:///clip.mp4", "video", 1000);
        assert_eq!(
            enter_video,
            HoverEnterDecision {
                should_schedule: true,
                delay_ms: INITIAL_HOVER_DELAY_MS,
                dismiss_current: false,
            }
        );
        assert!(state.mark_preview_shown("file:///clip.mp4"));

        // Moving directly from video to image accelerates to 100ms.
        let enter_image = state.hover_enter("file:///photo.png", "image", 2200);
        assert_eq!(
            enter_image,
            HoverEnterDecision {
                should_schedule: true,
                delay_ms: ACCELERATED_HOVER_DELAY_MS,
                dismiss_current: true,
            }
        );
        assert!(state.mark_preview_shown("file:///photo.png"));

        // Moving directly from image to Markdown shares acceleration.
        let enter_markdown = state.hover_enter("file:///notes/plan.md", "markdown", 2400);
        assert_eq!(
            enter_markdown,
            HoverEnterDecision {
                should_schedule: true,
                delay_ms: ACCELERATED_HOVER_DELAY_MS,
                dismiss_current: true,
            }
        );
        assert!(state.mark_preview_shown("file:///notes/plan.md"));

        // Moving from Markdown to a folder also accelerates.
        let enter_folder = state.hover_enter("file:///notes/Fashion", "folder", 2500);
        assert_eq!(
            enter_folder,
            HoverEnterDecision {
                should_schedule: true,
                delay_ms: ACCELERATED_HOVER_DELAY_MS,
                dismiss_current: true,
            }
        );
        assert!(state.mark_preview_shown("file:///notes/Fashion"));

        // Moving from folder back to video within acceleration window also accelerates.
        let exit_folder = state.hover_exit("file:///notes/Fashion", 2700);
        assert!(exit_folder.should_dismiss);
        let enter_video_b = state.hover_enter("tab:7", "video", 2900);
        assert_eq!(
            enter_video_b,
            HoverEnterDecision {
                should_schedule: true,
                delay_ms: ACCELERATED_HOVER_DELAY_MS,
                dismiss_current: false,
            }
        );
        assert!(state.mark_preview_shown("tab:7"));

        let enter_button = state.hover_enter("button:new-tab", "button-tooltip", 3100);
        assert_eq!(
            enter_button,
            HoverEnterDecision {
                should_schedule: true,
                delay_ms: ACCELERATED_HOVER_DELAY_MS,
                dismiss_current: true,
            }
        );
        assert!(state.mark_preview_shown("button:new-tab"));
        assert!(state.hover_exit("button:new-tab", 3300).should_dismiss);
    }

    #[test]
    fn positions_folder_tooltip_to_right_of_sidebar_with_clamped_arrow() {
        let container = Size {
            width: 860.0,
            height: 480.0,
        };
        let tooltip = Size {
            width: 140.0,
            height: 30.0,
        };

        // Middle of sidebar: right of sidebar with centered left-pointing arrow.
        let mid_row = Rect {
            x: 0.0,
            y: 200.0,
            width: 240.0,
            height: 28.0,
        };
        let mid = compute_tooltip_position(mid_row, tooltip, container, 8.0, 5.5);
        assert!(approx_eq(mid.x, 240.0 + TOOLTIP_GAP));
        assert!(approx_eq(mid.y, 214.0 - 15.0));
        assert_eq!(mid.arrow_side, PreviewOverlayEdge::Left);
        assert!(approx_eq(mid.arrow_center_y, 15.0));

        // Near bottom of window: clamps tooltip vertically and shifts arrow toward row within corner bounds.
        let bottom_row = Rect {
            x: 0.0,
            y: 454.0,
            width: 240.0,
            height: 28.0,
        };
        let bottom = compute_tooltip_position(bottom_row, tooltip, container, 8.0, 5.5);
        assert!(approx_eq(bottom.x, 240.0 + TOOLTIP_GAP));
        assert!(approx_eq(bottom.y, 480.0 - TOOLTIP_WINDOW_PADDING - 30.0));
        assert_eq!(bottom.arrow_side, PreviewOverlayEdge::Left);
        assert!(approx_eq(bottom.arrow_center_y, 30.0 - (8.0 + 5.5)));

        // Narrow window where right side overflows but left side fits: flips arrow to right.
        let shifted_anchor = Rect {
            x: 200.0,
            y: 200.0,
            width: 240.0,
            height: 28.0,
        };
        let narrow = Size {
            width: 500.0,
            height: 480.0,
        };
        let flipped = compute_tooltip_position(shifted_anchor, tooltip, narrow, 8.0, 5.5);
        assert!(approx_eq(flipped.x, 200.0 - TOOLTIP_GAP - 140.0));
        assert_eq!(flipped.arrow_side, PreviewOverlayEdge::Right);
        assert!(approx_eq(flipped.arrow_center_y, 15.0));
    }
}
