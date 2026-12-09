use serde::{Deserialize, Serialize};

const EPS: f64 = 1e-2;
const SPACING_EPS: f64 = 0.5;
const MIN_SPACING_GAP: f64 = 0.5;

#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GuideRect {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

impl GuideRect {
    pub fn new(x: f64, y: f64, width: f64, height: f64) -> Self {
        Self {
            x,
            y,
            width,
            height,
        }
    }

    pub fn is_valid(self) -> bool {
        self.x.is_finite()
            && self.y.is_finite()
            && self.width.is_finite()
            && self.height.is_finite()
            && self.width > 0.0
            && self.height > 0.0
    }

    pub fn left(self) -> f64 {
        self.x
    }

    pub fn right(self) -> f64 {
        self.x + self.width
    }

    pub fn center_x(self) -> f64 {
        self.x + self.width * 0.5
    }

    pub fn top(self) -> f64 {
        self.y
    }

    pub fn bottom(self) -> f64 {
        self.y + self.height
    }

    pub fn center_y(self) -> f64 {
        self.y + self.height * 0.5
    }

    pub fn shifted(self, dx: f64, dy: f64) -> Self {
        Self {
            x: self.x + dx,
            y: self.y + dy,
            width: self.width,
            height: self.height,
        }
    }

    pub fn intersects(self, other: Self) -> bool {
        self.right() >= other.left()
            && self.left() <= other.right()
            && self.bottom() >= other.top()
            && self.top() <= other.bottom()
    }

    fn axis_start(self, axis: Axis) -> f64 {
        match axis {
            Axis::X => self.left(),
            Axis::Y => self.top(),
        }
    }

    fn axis_end(self, axis: Axis) -> f64 {
        match axis {
            Axis::X => self.right(),
            Axis::Y => self.bottom(),
        }
    }

    fn axis_center(self, axis: Axis) -> f64 {
        match axis {
            Axis::X => self.center_x(),
            Axis::Y => self.center_y(),
        }
    }

    fn axis_size(self, axis: Axis) -> f64 {
        match axis {
            Axis::X => self.width,
            Axis::Y => self.height,
        }
    }

    fn cross_start(self, axis: Axis) -> f64 {
        self.axis_start(axis.other())
    }

    fn cross_end(self, axis: Axis) -> f64 {
        self.axis_end(axis.other())
    }

    fn cross_center(self, axis: Axis) -> f64 {
        self.axis_center(axis.other())
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Axis {
    X,
    Y,
}

impl Axis {
    fn other(self) -> Self {
        match self {
            Axis::X => Axis::Y,
            Axis::Y => Axis::X,
        }
    }

    /// Orientation of an alignment line locking a coordinate on this axis.
    fn alignment_orientation(self) -> GuideOrientation {
        match self {
            Axis::X => GuideOrientation::Vertical,
            Axis::Y => GuideOrientation::Horizontal,
        }
    }

    /// Orientation of a spacing line measuring a gap along this axis.
    fn spacing_orientation(self) -> GuideOrientation {
        match self {
            Axis::X => GuideOrientation::Horizontal,
            Axis::Y => GuideOrientation::Vertical,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum GuideOrientation {
    Vertical,
    Horizontal,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AlignmentGuide {
    pub orientation: GuideOrientation,
    pub position: f64,
    pub start: f64,
    pub end: f64,
    pub markers: Vec<f64>,
}

#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ExtensionLine {
    pub orientation: GuideOrientation,
    pub position: f64,
    pub start: f64,
    pub end: f64,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SpacingGuide {
    pub orientation: GuideOrientation,
    pub start: f64,
    pub end: f64,
    pub cross_position: f64,
    pub distance: f64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub extension: Option<ExtensionLine>,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MoveSnapResult {
    pub x: f64,
    pub y: f64,
    pub snapped_x: bool,
    pub snapped_y: bool,
    pub alignment_guides: Vec<AlignmentGuide>,
    pub spacing_guides: Vec<SpacingGuide>,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ResizeSnapResult {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
    pub scale: f64,
    pub snapped: bool,
    pub alignment_guides: Vec<AlignmentGuide>,
    pub spacing_guides: Vec<SpacingGuide>,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DistanceMeasurementResult {
    pub spacing_guides: Vec<SpacingGuide>,
}

#[derive(Clone, Copy, Debug)]
struct SnapCandidate {
    delta: f64,
    dist: f64,
    cross_dist: f64,
    is_alignment: bool,
}

fn better_candidate(next: SnapCandidate, current: Option<SnapCandidate>) -> SnapCandidate {
    let Some(best) = current else {
        return next;
    };
    if next.dist + 1e-4 < best.dist {
        return next;
    }
    if best.dist + 1e-4 < next.dist {
        return best;
    }
    if next.is_alignment != best.is_alignment {
        return if next.is_alignment { next } else { best };
    }
    if next.cross_dist < best.cross_dist {
        next
    } else {
        best
    }
}

fn cross_overlap(a: GuideRect, b: GuideRect, axis: Axis) -> Option<(f64, f64)> {
    let lo = a.cross_start(axis).max(b.cross_start(axis));
    let hi = a.cross_end(axis).min(b.cross_end(axis));
    (hi > lo + 1e-3).then_some((lo, hi))
}

fn cross_distance(a: GuideRect, b: GuideRect, axis: Axis) -> f64 {
    if a.cross_end(axis) < b.cross_start(axis) {
        b.cross_start(axis) - a.cross_end(axis)
    } else if b.cross_end(axis) < a.cross_start(axis) {
        a.cross_start(axis) - b.cross_end(axis)
    } else {
        0.0
    }
}

fn visible_references<'a>(
    references: &'a [GuideRect],
    viewport: Option<GuideRect>,
) -> Vec<GuideRect> {
    references
        .iter()
        .copied()
        .filter(|rect| rect.is_valid() && viewport.is_none_or(|view| rect.intersects(view)))
        .collect()
}

fn best_alignment_snap(
    moving: GuideRect,
    references: &[GuideRect],
    axis: Axis,
    threshold: f64,
) -> Option<SnapCandidate> {
    let m_start = moving.axis_start(axis);
    let m_center = moving.axis_center(axis);
    let m_end = moving.axis_end(axis);
    let mut best: Option<SnapCandidate> = None;

    for &reference in references {
        let r_start = reference.axis_start(axis);
        let r_center = reference.axis_center(axis);
        let r_end = reference.axis_end(axis);
        let cross_dist = cross_distance(moving, reference, axis);

        let pairs = [
            (m_start, r_start),
            (m_start, r_end),
            (m_end, r_start),
            (m_end, r_end),
            (m_center, r_center),
        ];

        for (m_val, r_val) in pairs {
            let delta = r_val - m_val;
            let dist = delta.abs();
            if dist <= threshold {
                best = Some(better_candidate(
                    SnapCandidate {
                        delta,
                        dist,
                        cross_dist,
                        is_alignment: true,
                    },
                    best,
                ));
            }
        }
    }

    best
}

fn immediate_neighbor_before(
    target: GuideRect,
    references: &[GuideRect],
    axis: Axis,
    tolerance: f64,
    min_gap: f64,
) -> Option<GuideRect> {
    let limit = target.axis_start(axis) + tolerance;
    let mut best: Option<(GuideRect, f64, f64)> = None;

    for &reference in references {
        if cross_overlap(target, reference, axis).is_none() {
            continue;
        }
        let ref_end = reference.axis_end(axis);
        if ref_end > limit {
            continue;
        }
        if target.axis_start(axis) - ref_end < min_gap {
            continue;
        }
        let center_diff = (reference.cross_center(axis) - target.cross_center(axis)).abs();
        let replace = match best {
            None => true,
            Some((_, best_end, best_center_diff)) => {
                ref_end > best_end + 1e-3
                    || ((ref_end - best_end).abs() <= 1e-3 && center_diff < best_center_diff)
            }
        };
        if replace {
            best = Some((reference, ref_end, center_diff));
        }
    }

    best.map(|(rect, _, _)| rect)
}

fn immediate_neighbor_after(
    target: GuideRect,
    references: &[GuideRect],
    axis: Axis,
    tolerance: f64,
    min_gap: f64,
) -> Option<GuideRect> {
    let limit = target.axis_end(axis) - tolerance;
    let mut best: Option<(GuideRect, f64, f64)> = None;

    for &reference in references {
        if cross_overlap(target, reference, axis).is_none() {
            continue;
        }
        let ref_start = reference.axis_start(axis);
        if ref_start < limit {
            continue;
        }
        if ref_start - target.axis_end(axis) < min_gap {
            continue;
        }
        let center_diff = (reference.cross_center(axis) - target.cross_center(axis)).abs();
        let replace = match best {
            None => true,
            Some((_, best_start, best_center_diff)) => {
                ref_start < best_start - 1e-3
                    || ((ref_start - best_start).abs() <= 1e-3 && center_diff < best_center_diff)
            }
        };
        if replace {
            best = Some((reference, ref_start, center_diff));
        }
    }

    best.map(|(rect, _, _)| rect)
}

fn best_spacing_snap(
    moving: GuideRect,
    references: &[GuideRect],
    axis: Axis,
    threshold: f64,
) -> Option<SnapCandidate> {
    let mut best: Option<SnapCandidate> = None;

    let before = immediate_neighbor_before(moving, references, axis, threshold, -threshold);
    let after = immediate_neighbor_after(moving, references, axis, threshold, -threshold);

    // 1. Centered equally between two flanking neighbors.
    if let (Some(left), Some(right)) = (before, after) {
        let available = right.axis_start(axis) - left.axis_end(axis) - moving.axis_size(axis);
        let gap = available * 0.5;
        if gap >= MIN_SPACING_GAP {
            let target_start = left.axis_end(axis) + gap;
            let delta = target_start - moving.axis_start(axis);
            let dist = delta.abs();
            if dist <= threshold {
                best = Some(better_candidate(
                    SnapCandidate {
                        delta,
                        dist,
                        cross_dist: 0.0,
                        is_alignment: false,
                    },
                    best,
                ));
            }
        }
    }

    // 2. Continuing an existing equal gap after a pair on the "before" side.
    if let Some(near) = before {
        if let Some(prev) =
            immediate_neighbor_before(near, references, axis, EPS, MIN_SPACING_GAP)
        {
            let gap = near.axis_start(axis) - prev.axis_end(axis);
            if gap >= MIN_SPACING_GAP {
                let target_start = near.axis_end(axis) + gap;
                let delta = target_start - moving.axis_start(axis);
                let dist = delta.abs();
                if dist <= threshold {
                    best = Some(better_candidate(
                        SnapCandidate {
                            delta,
                            dist,
                            cross_dist: 0.0,
                            is_alignment: false,
                        },
                        best,
                    ));
                }
            }
        }
    }

    // 3. Continuing an existing equal gap before a pair on the "after" side.
    if let Some(near) = after {
        if let Some(next) =
            immediate_neighbor_after(near, references, axis, EPS, MIN_SPACING_GAP)
        {
            let gap = next.axis_start(axis) - near.axis_end(axis);
            if gap >= MIN_SPACING_GAP {
                let target_start = near.axis_start(axis) - gap - moving.axis_size(axis);
                let delta = target_start - moving.axis_start(axis);
                let dist = delta.abs();
                if dist <= threshold {
                    best = Some(better_candidate(
                        SnapCandidate {
                            delta,
                            dist,
                            cross_dist: 0.0,
                            is_alignment: false,
                        },
                        best,
                    ));
                }
            }
        }
    }

    best
}

fn push_unique_marker(markers: &mut Vec<f64>, value: f64) {
    if !markers.iter().any(|&existing| (existing - value).abs() <= 0.25) {
        markers.push(value);
    }
}

#[derive(Clone, Copy)]
enum AnchorKind {
    Edge,
    Center,
}

fn collect_alignment_guides_for_axis(
    subject: GuideRect,
    references: &[GuideRect],
    axis: Axis,
    check_start: bool,
    check_center: bool,
    check_end: bool,
    out: &mut Vec<AlignmentGuide>,
) {
    let mut subject_anchors: Vec<(f64, AnchorKind)> = Vec::new();
    if check_start {
        subject_anchors.push((subject.axis_start(axis), AnchorKind::Edge));
    }
    if check_center {
        subject_anchors.push((subject.axis_center(axis), AnchorKind::Center));
    }
    if check_end {
        subject_anchors.push((subject.axis_end(axis), AnchorKind::Edge));
    }

    // Coalesce distinct alignment coordinates across the subject's checked anchors.
    let mut positions: Vec<(f64, bool, bool)> = Vec::new(); // (pos, matched_edge, matched_center)
    for (pos, kind) in subject_anchors {
        if let Some(entry) = positions
            .iter_mut()
            .find(|(existing, _, _)| (*existing - pos).abs() <= EPS)
        {
            match kind {
                AnchorKind::Edge => entry.1 = true,
                AnchorKind::Center => entry.2 = true,
            }
        } else {
            positions.push((
                pos,
                matches!(kind, AnchorKind::Edge),
                matches!(kind, AnchorKind::Center),
            ));
        }
    }

    for (pos, subject_edge, subject_center) in positions {
        let mut markers = Vec::new();
        let mut fallback_min = f64::INFINITY;
        let mut fallback_max = f64::NEG_INFINITY;
        let mut matched_any = false;

        for &reference in references {
            let edge_match = subject_edge
                && ((reference.axis_start(axis) - pos).abs() <= EPS
                    || (reference.axis_end(axis) - pos).abs() <= EPS);
            // When both outer edges of a reference already align with the subject's outer edges,
            // omit the redundant center-to-center line between those same two boxes (matches Figma).
            let same_span_as_subject = check_start
                && check_end
                && (reference.axis_start(axis) - subject.axis_start(axis)).abs() <= EPS
                && (reference.axis_end(axis) - subject.axis_end(axis)).abs() <= EPS;
            let center_match = subject_center
                && !same_span_as_subject
                && (reference.axis_center(axis) - pos).abs() <= EPS;

            if !edge_match && !center_match {
                continue;
            }
            matched_any = true;
            fallback_min = fallback_min.min(reference.cross_start(axis));
            fallback_max = fallback_max.max(reference.cross_end(axis));
            if edge_match {
                push_unique_marker(&mut markers, reference.cross_start(axis));
                push_unique_marker(&mut markers, reference.cross_end(axis));
            }
            if center_match {
                push_unique_marker(&mut markers, reference.cross_center(axis));
            }
        }

        if !matched_any {
            continue;
        }

        fallback_min = fallback_min.min(subject.cross_start(axis));
        fallback_max = fallback_max.max(subject.cross_end(axis));
        if subject_edge {
            push_unique_marker(&mut markers, subject.cross_start(axis));
            push_unique_marker(&mut markers, subject.cross_end(axis));
        }
        if subject_center {
            push_unique_marker(&mut markers, subject.cross_center(axis));
        }

        markers.sort_by(|a, b| a.total_cmp(b));
        let mut start = markers.first().copied().unwrap_or(fallback_min);
        let mut end = markers.last().copied().unwrap_or(fallback_max);
        if (end - start).abs() <= EPS {
            start = fallback_min;
            end = fallback_max;
        }

        out.push(AlignmentGuide {
            orientation: axis.alignment_orientation(),
            position: pos,
            start,
            end,
            markers,
        });
    }
}

fn make_spacing_guide(a: GuideRect, b: GuideRect, axis: Axis) -> Option<SpacingGuide> {
    let start = a.axis_end(axis);
    let end = b.axis_start(axis);
    let distance = end - start;
    if distance < MIN_SPACING_GAP {
        return None;
    }
    let (ov_lo, ov_hi) = cross_overlap(a, b, axis)?;
    Some(SpacingGuide {
        orientation: axis.spacing_orientation(),
        start,
        end,
        cross_position: (ov_lo + ov_hi) * 0.5,
        distance,
        extension: None,
    })
}

fn push_unique_spacing(out: &mut Vec<SpacingGuide>, guide: SpacingGuide) {
    let duplicate = out.iter().any(|existing| {
        existing.orientation == guide.orientation
            && (existing.start - guide.start).abs() <= 0.25
            && (existing.end - guide.end).abs() <= 0.25
            && (existing.cross_position - guide.cross_position).abs() <= 0.5
    });
    if !duplicate {
        out.push(guide);
    }
}

fn collect_chain_before(
    start_rect: GuideRect,
    references: &[GuideRect],
    axis: Axis,
    target_gap: f64,
    out: &mut Vec<SpacingGuide>,
) {
    let mut current = start_rect;
    for _ in 0..32 {
        let Some(prev) =
            immediate_neighbor_before(current, references, axis, EPS, MIN_SPACING_GAP)
        else {
            break;
        };
        let gap = current.axis_start(axis) - prev.axis_end(axis);
        if (gap - target_gap).abs() > SPACING_EPS {
            break;
        }
        if let Some(guide) = make_spacing_guide(prev, current, axis) {
            push_unique_spacing(out, guide);
        }
        current = prev;
    }
}

fn collect_chain_after(
    start_rect: GuideRect,
    references: &[GuideRect],
    axis: Axis,
    target_gap: f64,
    out: &mut Vec<SpacingGuide>,
) {
    let mut current = start_rect;
    for _ in 0..32 {
        let Some(next) =
            immediate_neighbor_after(current, references, axis, EPS, MIN_SPACING_GAP)
        else {
            break;
        };
        let gap = next.axis_start(axis) - current.axis_end(axis);
        if (gap - target_gap).abs() > SPACING_EPS {
            break;
        }
        if let Some(guide) = make_spacing_guide(current, next, axis) {
            push_unique_spacing(out, guide);
        }
        current = next;
    }
}

fn collect_spacing_guides_for_axis(
    subject: GuideRect,
    references: &[GuideRect],
    axis: Axis,
    moving_before: bool,
    moving_after: bool,
    out: &mut Vec<SpacingGuide>,
) {
    if !moving_before && !moving_after {
        return;
    }
    let before = immediate_neighbor_before(subject, references, axis, EPS, MIN_SPACING_GAP);
    let after = immediate_neighbor_after(subject, references, axis, EPS, MIN_SPACING_GAP);

    let gap_before = before.map(|rect| subject.axis_start(axis) - rect.axis_end(axis));
    let gap_after = after.map(|rect| rect.axis_start(axis) - subject.axis_end(axis));

    // Equal spacing between flanking neighbors (valid whenever either flanking edge moved).
    if let (Some(left), Some(right), Some(gb), Some(ga)) = (before, after, gap_before, gap_after) {
        if gb >= MIN_SPACING_GAP && ga >= MIN_SPACING_GAP && (gb - ga).abs() <= SPACING_EPS {
            let target_gap = (gb + ga) * 0.5;
            if let Some(guide) = make_spacing_guide(left, subject, axis) {
                push_unique_spacing(out, guide);
            }
            if let Some(guide) = make_spacing_guide(subject, right, axis) {
                push_unique_spacing(out, guide);
            }
            collect_chain_before(left, references, axis, target_gap, out);
            collect_chain_after(right, references, axis, target_gap, out);
            return;
        }
    }

    // Equal spacing continuing from neighbors on the "before" side (requires the "before" edge to move).
    if moving_before {
        if let (Some(near), Some(gb)) = (before, gap_before) {
            if gb >= MIN_SPACING_GAP {
                if let Some(prev) =
                    immediate_neighbor_before(near, references, axis, EPS, MIN_SPACING_GAP)
                {
                    let prev_gap = near.axis_start(axis) - prev.axis_end(axis);
                    if (prev_gap - gb).abs() <= SPACING_EPS {
                        if let Some(guide) = make_spacing_guide(near, subject, axis) {
                            push_unique_spacing(out, guide);
                        }
                        collect_chain_before(near, references, axis, gb, out);
                    }
                }
            }
        }
    }

    // Equal spacing continuing toward neighbors on the "after" side (requires the "after" edge to move).
    if moving_after {
        if let (Some(near), Some(ga)) = (after, gap_after) {
            if ga >= MIN_SPACING_GAP {
                if let Some(next) =
                    immediate_neighbor_after(near, references, axis, EPS, MIN_SPACING_GAP)
                {
                    let next_gap = next.axis_start(axis) - near.axis_end(axis);
                    if (next_gap - ga).abs() <= SPACING_EPS {
                        if let Some(guide) = make_spacing_guide(subject, near, axis) {
                            push_unique_spacing(out, guide);
                        }
                        collect_chain_after(near, references, axis, ga, out);
                    }
                }
            }
        }
    }
}

/// Snaps a moving bounding box against reference objects and returns all active alignment and
/// equal-spacing guides.
pub fn snap_move(
    moving: GuideRect,
    references: &[GuideRect],
    threshold: f64,
    viewport: Option<GuideRect>,
) -> MoveSnapResult {
    if !moving.is_valid() || !threshold.is_finite() || threshold <= 0.0 {
        return MoveSnapResult {
            x: moving.x,
            y: moving.y,
            snapped_x: false,
            snapped_y: false,
            alignment_guides: Vec::new(),
            spacing_guides: Vec::new(),
        };
    }

    let refs = visible_references(references, viewport);
    if refs.is_empty() {
        return MoveSnapResult {
            x: moving.x,
            y: moving.y,
            snapped_x: false,
            snapped_y: false,
            alignment_guides: Vec::new(),
            spacing_guides: Vec::new(),
        };
    }

    let align_x = best_alignment_snap(moving, &refs, Axis::X, threshold);
    let align_y = best_alignment_snap(moving, &refs, Axis::Y, threshold);

    // Evaluate spacing using the provisional alignment snap on the perpendicular axis so dragging
    // into a row/column can snap both alignment and equal spacing on the same frame.
    let moving_for_x_spacing = moving.shifted(0.0, align_y.map_or(0.0, |c| c.delta));
    let moving_for_y_spacing = moving.shifted(align_x.map_or(0.0, |c| c.delta), 0.0);

    let space_x = best_spacing_snap(moving_for_x_spacing, &refs, Axis::X, threshold);
    let space_y = best_spacing_snap(moving_for_y_spacing, &refs, Axis::Y, threshold);

    let best_x = match (align_x, space_x) {
        (Some(a), Some(s)) => Some(better_candidate(s, Some(a))),
        (a, s) => a.or(s),
    };
    let best_y = match (align_y, space_y) {
        (Some(a), Some(s)) => Some(better_candidate(s, Some(a))),
        (a, s) => a.or(s),
    };

    let dx = best_x.map_or(0.0, |c| c.delta);
    let dy = best_y.map_or(0.0, |c| c.delta);
    let snapped = moving.shifted(dx, dy);

    let mut alignment_guides = Vec::new();
    collect_alignment_guides_for_axis(snapped, &refs, Axis::X, true, true, true, &mut alignment_guides);
    collect_alignment_guides_for_axis(snapped, &refs, Axis::Y, true, true, true, &mut alignment_guides);

    let mut spacing_guides = Vec::new();
    collect_spacing_guides_for_axis(snapped, &refs, Axis::X, true, true, &mut spacing_guides);
    collect_spacing_guides_for_axis(snapped, &refs, Axis::Y, true, true, &mut spacing_guides);

    MoveSnapResult {
        x: snapped.x,
        y: snapped.y,
        snapped_x: best_x.is_some(),
        snapped_y: best_y.is_some(),
        alignment_guides,
        spacing_guides,
    }
}

/// Snaps a freely resized rectangle (independent X/Y edges, no aspect lock or center resize).
pub fn snap_free_resize(
    rect: GuideRect,
    edge_x: i32,
    edge_y: i32,
    min_width: f64,
    min_height: f64,
    references: &[GuideRect],
    threshold: f64,
    viewport: Option<GuideRect>,
) -> ResizeSnapResult {
    let mut x = rect.x;
    let mut y = rect.y;
    let mut width = rect.width;
    let mut height = rect.height;

    if !rect.is_valid() || !threshold.is_finite() || threshold <= 0.0 {
        return ResizeSnapResult {
            x,
            y,
            width,
            height,
            scale: 1.0,
            snapped: false,
            alignment_guides: Vec::new(),
            spacing_guides: Vec::new(),
        };
    }

    let refs = visible_references(references, viewport);
    if refs.is_empty() {
        return ResizeSnapResult {
            x,
            y,
            width,
            height,
            scale: 1.0,
            snapped: false,
            alignment_guides: Vec::new(),
            spacing_guides: Vec::new(),
        };
    }

    let mut snapped_any = false;

    if edge_x != 0 {
        let fixed_edge = if edge_x < 0 { rect.right() } else { rect.left() };
        let moving_edge = if edge_x < 0 { rect.left() } else { rect.right() };
        let mut best: Option<SnapCandidate> = None;

        for &reference in &refs {
            let cross_dist = cross_distance(rect, reference, Axis::X);
            for target in [reference.left(), reference.right()] {
                let new_width = if edge_x < 0 {
                    fixed_edge - target
                } else {
                    target - fixed_edge
                };
                if new_width < min_width - 1e-6 {
                    continue;
                }
                let delta = target - moving_edge;
                let dist = delta.abs();
                if dist <= threshold {
                    best = Some(better_candidate(
                        SnapCandidate {
                            delta,
                            dist,
                            cross_dist,
                            is_alignment: true,
                        },
                        best,
                    ));
                }
            }
        }

        // Equal spacing snap for the dragged X edge.
        if let Some(spacing_cand) =
            resize_edge_spacing_candidate(rect, &refs, Axis::X, edge_x, min_width, threshold)
        {
            best = Some(better_candidate(spacing_cand, best));
        }

        if let Some(cand) = best {
            let new_edge = moving_edge + cand.delta;
            if edge_x < 0 {
                x = new_edge;
                width = fixed_edge - new_edge;
            } else {
                width = new_edge - fixed_edge;
            }
            snapped_any = true;
        }
    }

    if edge_y != 0 {
        let current = GuideRect::new(x, y, width, height);
        let fixed_edge = if edge_y < 0 {
            current.bottom()
        } else {
            current.top()
        };
        let moving_edge = if edge_y < 0 {
            current.top()
        } else {
            current.bottom()
        };
        let mut best: Option<SnapCandidate> = None;

        for &reference in &refs {
            let cross_dist = cross_distance(current, reference, Axis::Y);
            for target in [reference.top(), reference.bottom()] {
                let new_height = if edge_y < 0 {
                    fixed_edge - target
                } else {
                    target - fixed_edge
                };
                if new_height < min_height - 1e-6 {
                    continue;
                }
                let delta = target - moving_edge;
                let dist = delta.abs();
                if dist <= threshold {
                    best = Some(better_candidate(
                        SnapCandidate {
                            delta,
                            dist,
                            cross_dist,
                            is_alignment: true,
                        },
                        best,
                    ));
                }
            }
        }

        if let Some(spacing_cand) =
            resize_edge_spacing_candidate(current, &refs, Axis::Y, edge_y, min_height, threshold)
        {
            best = Some(better_candidate(spacing_cand, best));
        }

        if let Some(cand) = best {
            let new_edge = moving_edge + cand.delta;
            if edge_y < 0 {
                y = new_edge;
                height = fixed_edge - new_edge;
            } else {
                height = new_edge - fixed_edge;
            }
            snapped_any = true;
        }
    }

    let final_rect = GuideRect::new(x, y, width, height);
    let mut alignment_guides = Vec::new();
    if edge_x != 0 {
        collect_alignment_guides_for_axis(
            final_rect,
            &refs,
            Axis::X,
            edge_x < 0,
            false,
            edge_x > 0,
            &mut alignment_guides,
        );
    }
    if edge_y != 0 {
        collect_alignment_guides_for_axis(
            final_rect,
            &refs,
            Axis::Y,
            edge_y < 0,
            false,
            edge_y > 0,
            &mut alignment_guides,
        );
    }

    let mut spacing_guides = Vec::new();
    if edge_x != 0 {
        collect_spacing_guides_for_axis(
            final_rect,
            &refs,
            Axis::X,
            edge_x < 0,
            edge_x > 0,
            &mut spacing_guides,
        );
    }
    if edge_y != 0 {
        collect_spacing_guides_for_axis(
            final_rect,
            &refs,
            Axis::Y,
            edge_y < 0,
            edge_y > 0,
            &mut spacing_guides,
        );
    }

    ResizeSnapResult {
        x,
        y,
        width,
        height,
        scale: 1.0,
        snapped: snapped_any,
        alignment_guides,
        spacing_guides,
    }
}

fn resize_edge_spacing_candidate(
    rect: GuideRect,
    references: &[GuideRect],
    axis: Axis,
    edge_dir: i32,
    min_size: f64,
    threshold: f64,
) -> Option<SnapCandidate> {
    let mut best: Option<SnapCandidate> = None;

    if edge_dir > 0 {
        let fixed_start = rect.axis_start(axis);
        let moving_end = rect.axis_end(axis);
        let after = immediate_neighbor_after(rect, references, axis, threshold, -threshold);

        // Match gap on the left side when resizing the right edge toward a right neighbor.
        if let (Some(before), Some(right)) = (
            immediate_neighbor_before(rect, references, axis, EPS, MIN_SPACING_GAP),
            after,
        ) {
            let gap_before = fixed_start - before.axis_end(axis);
            if gap_before >= MIN_SPACING_GAP {
                let target_end = right.axis_start(axis) - gap_before;
                if target_end - fixed_start >= min_size - 1e-6 {
                    let delta = target_end - moving_end;
                    let dist = delta.abs();
                    if dist <= threshold {
                        best = Some(better_candidate(
                            SnapCandidate {
                                delta,
                                dist,
                                cross_dist: 0.0,
                                is_alignment: false,
                            },
                            best,
                        ));
                    }
                }
            }
        }

        // Match gap between two neighbors further right.
        if let Some(right) = after {
            if let Some(next) =
                immediate_neighbor_after(right, references, axis, EPS, MIN_SPACING_GAP)
            {
                let gap = next.axis_start(axis) - right.axis_end(axis);
                if gap >= MIN_SPACING_GAP {
                    let target_end = right.axis_start(axis) - gap;
                    if target_end - fixed_start >= min_size - 1e-6 {
                        let delta = target_end - moving_end;
                        let dist = delta.abs();
                        if dist <= threshold {
                            best = Some(better_candidate(
                                SnapCandidate {
                                    delta,
                                    dist,
                                    cross_dist: 0.0,
                                    is_alignment: false,
                                },
                                best,
                            ));
                        }
                    }
                }
            }
        }
    } else if edge_dir < 0 {
        let fixed_end = rect.axis_end(axis);
        let moving_start = rect.axis_start(axis);
        let before = immediate_neighbor_before(rect, references, axis, threshold, -threshold);

        // Match gap on the right side when resizing the left edge toward a left neighbor.
        if let (Some(left), Some(after)) = (
            before,
            immediate_neighbor_after(rect, references, axis, EPS, MIN_SPACING_GAP),
        ) {
            let gap_after = after.axis_start(axis) - fixed_end;
            if gap_after >= MIN_SPACING_GAP {
                let target_start = left.axis_end(axis) + gap_after;
                if fixed_end - target_start >= min_size - 1e-6 {
                    let delta = target_start - moving_start;
                    let dist = delta.abs();
                    if dist <= threshold {
                        best = Some(better_candidate(
                            SnapCandidate {
                                delta,
                                dist,
                                cross_dist: 0.0,
                                is_alignment: false,
                            },
                            best,
                        ));
                    }
                }
            }
        }

        // Match gap between two neighbors further left.
        if let Some(left) = before {
            if let Some(prev) =
                immediate_neighbor_before(left, references, axis, EPS, MIN_SPACING_GAP)
            {
                let gap = left.axis_start(axis) - prev.axis_end(axis);
                if gap >= MIN_SPACING_GAP {
                    let target_start = left.axis_end(axis) + gap;
                    if fixed_end - target_start >= min_size - 1e-6 {
                        let delta = target_start - moving_start;
                        let dist = delta.abs();
                        if dist <= threshold {
                            best = Some(better_candidate(
                                SnapCandidate {
                                    delta,
                                    dist,
                                    cross_dist: 0.0,
                                    is_alignment: false,
                                },
                                best,
                            ));
                        }
                    }
                }
            }
        }
    }

    best
}

fn scaled_visible_rect(
    start_rect: GuideRect,
    scale: f64,
    edge_x: i32,
    edge_y: i32,
    from_center: bool,
) -> GuideRect {
    let width = start_rect.width * scale;
    let height = start_rect.height * scale;
    let x = if from_center || edge_x == 0 {
        start_rect.center_x() - width * 0.5
    } else if edge_x > 0 {
        start_rect.left()
    } else {
        start_rect.right() - width
    };
    let y = if from_center || edge_y == 0 {
        start_rect.center_y() - height * 0.5
    } else if edge_y > 0 {
        start_rect.top()
    } else {
        start_rect.bottom() - height
    };
    GuideRect::new(x, y, width, height)
}

/// Snaps a uniform / aspect-locked resize (or center-anchored resize) of a non-rotated object.
pub fn snap_uniform_resize(
    start_rect: GuideRect,
    raw_scale: f64,
    min_scale: f64,
    edge_x: i32,
    edge_y: i32,
    from_center: bool,
    references: &[GuideRect],
    threshold: f64,
    viewport: Option<GuideRect>,
) -> ResizeSnapResult {
    let current = scaled_visible_rect(start_rect, raw_scale, edge_x, edge_y, from_center);
    if !start_rect.is_valid()
        || !raw_scale.is_finite()
        || raw_scale <= 0.0
        || !threshold.is_finite()
        || threshold <= 0.0
    {
        return ResizeSnapResult {
            x: current.x,
            y: current.y,
            width: current.width,
            height: current.height,
            scale: raw_scale,
            snapped: false,
            alignment_guides: Vec::new(),
            spacing_guides: Vec::new(),
        };
    }

    let refs = visible_references(references, viewport);
    if refs.is_empty() {
        return ResizeSnapResult {
            x: current.x,
            y: current.y,
            width: current.width,
            height: current.height,
            scale: raw_scale,
            snapped: false,
            alignment_guides: Vec::new(),
            spacing_guides: Vec::new(),
        };
    }

    // Moving edges expressed as: pos(scale) = anchor + coeff * scale
    let mut moving_edges: Vec<(Axis, f64, f64)> = Vec::new();
    if from_center || edge_x == 0 {
        moving_edges.push((Axis::X, start_rect.center_x(), -start_rect.width * 0.5));
        moving_edges.push((Axis::X, start_rect.center_x(), start_rect.width * 0.5));
    } else if edge_x > 0 {
        moving_edges.push((Axis::X, start_rect.left(), start_rect.width));
    } else {
        moving_edges.push((Axis::X, start_rect.right(), -start_rect.width));
    }

    if from_center || edge_y == 0 {
        moving_edges.push((Axis::Y, start_rect.center_y(), -start_rect.height * 0.5));
        moving_edges.push((Axis::Y, start_rect.center_y(), start_rect.height * 0.5));
    } else if edge_y > 0 {
        moving_edges.push((Axis::Y, start_rect.top(), start_rect.height));
    } else {
        moving_edges.push((Axis::Y, start_rect.bottom(), -start_rect.height));
    }

    let mut best_scale: Option<(f64, f64, f64)> = None; // (scale, edge_dist, cross_dist)
    for (axis, anchor, coeff) in &moving_edges {
        if coeff.abs() < 1e-9 {
            continue;
        }
        let current_pos = anchor + coeff * raw_scale;
        for &reference in &refs {
            let cross_dist = cross_distance(current, reference, *axis);
            for target in [reference.axis_start(*axis), reference.axis_end(*axis)] {
                let dist = (target - current_pos).abs();
                if dist > threshold {
                    continue;
                }
                let candidate_scale = (target - anchor) / coeff;
                if !candidate_scale.is_finite() || candidate_scale < min_scale - 1e-6 {
                    continue;
                }
                let replace = match best_scale {
                    None => true,
                    Some((_, best_dist, best_cross)) => {
                        dist + 1e-4 < best_dist
                            || ((dist - best_dist).abs() <= 1e-4 && cross_dist < best_cross)
                    }
                };
                if replace {
                    best_scale = Some((candidate_scale.max(min_scale), dist, cross_dist));
                }
            }
        }
    }

    let final_scale = best_scale.map_or(raw_scale, |(s, _, _)| s);
    let final_rect = scaled_visible_rect(start_rect, final_scale, edge_x, edge_y, from_center);

    let check_left = from_center || edge_x <= 0;
    let check_right = from_center || edge_x >= 0;
    let check_top = from_center || edge_y <= 0;
    let check_bottom = from_center || edge_y >= 0;

    let mut alignment_guides = Vec::new();
    collect_alignment_guides_for_axis(
        final_rect,
        &refs,
        Axis::X,
        check_left,
        false,
        check_right,
        &mut alignment_guides,
    );
    collect_alignment_guides_for_axis(
        final_rect,
        &refs,
        Axis::Y,
        check_top,
        false,
        check_bottom,
        &mut alignment_guides,
    );

    let mut spacing_guides = Vec::new();
    collect_spacing_guides_for_axis(
        final_rect,
        &refs,
        Axis::X,
        check_left,
        check_right,
        &mut spacing_guides,
    );
    collect_spacing_guides_for_axis(
        final_rect,
        &refs,
        Axis::Y,
        check_top,
        check_bottom,
        &mut spacing_guides,
    );

    ResizeSnapResult {
        x: final_rect.x,
        y: final_rect.y,
        width: final_rect.width,
        height: final_rect.height,
        scale: final_scale,
        snapped: best_scale.is_some(),
        alignment_guides,
        spacing_guides,
    }
}

fn contains_rect(outer: GuideRect, inner: GuideRect) -> bool {
    outer.left() <= inner.left() + EPS
        && outer.right() >= inner.right() - EPS
        && outer.top() <= inner.top() + EPS
        && outer.bottom() >= inner.bottom() - EPS
}

/// Computes Figma-style Alt/Option-hover distance redlines between a selected bounding box
/// (`source`) and a hovered target object (`target`).
pub fn measure_distances(source: GuideRect, target: GuideRect) -> DistanceMeasurementResult {
    let mut guides = Vec::new();
    if !source.is_valid() || !target.is_valid() {
        return DistanceMeasurementResult {
            spacing_guides: guides,
        };
    }

    // Nested case: measure all 4 inner margins between the inner and outer boxes.
    let nested = if contains_rect(target, source) {
        Some((source, target))
    } else if contains_rect(source, target) {
        Some((target, source))
    } else {
        None
    };

    if let Some((inner, outer)) = nested {
        let left_gap = inner.left() - outer.left();
        if left_gap >= MIN_SPACING_GAP {
            guides.push(SpacingGuide {
                orientation: GuideOrientation::Horizontal,
                start: outer.left(),
                end: inner.left(),
                cross_position: inner.center_y(),
                distance: left_gap,
                extension: None,
            });
        }
        let right_gap = outer.right() - inner.right();
        if right_gap >= MIN_SPACING_GAP {
            guides.push(SpacingGuide {
                orientation: GuideOrientation::Horizontal,
                start: inner.right(),
                end: outer.right(),
                cross_position: inner.center_y(),
                distance: right_gap,
                extension: None,
            });
        }
        let top_gap = inner.top() - outer.top();
        if top_gap >= MIN_SPACING_GAP {
            guides.push(SpacingGuide {
                orientation: GuideOrientation::Vertical,
                start: outer.top(),
                end: inner.top(),
                cross_position: inner.center_x(),
                distance: top_gap,
                extension: None,
            });
        }
        let bottom_gap = outer.bottom() - inner.bottom();
        if bottom_gap >= MIN_SPACING_GAP {
            guides.push(SpacingGuide {
                orientation: GuideOrientation::Vertical,
                start: inner.bottom(),
                end: outer.bottom(),
                cross_position: inner.center_x(),
                distance: bottom_gap,
                extension: None,
            });
        }
        return DistanceMeasurementResult {
            spacing_guides: guides,
        };
    }

    // Horizontal separation.
    let horiz_gap = if source.right() < target.left() {
        Some((source.right(), target.left(), target.left()))
    } else if target.right() < source.left() {
        Some((target.right(), source.left(), target.right()))
    } else {
        None
    };

    if let Some((start, end, target_edge_x)) = horiz_gap {
        let distance = end - start;
        if distance >= MIN_SPACING_GAP {
            if let Some((ov_top, ov_bottom)) = cross_overlap(source, target, Axis::X) {
                guides.push(SpacingGuide {
                    orientation: GuideOrientation::Horizontal,
                    start,
                    end,
                    cross_position: (ov_top + ov_bottom) * 0.5,
                    distance,
                    extension: None,
                });
            } else {
                let cross_y = source.center_y();
                let ext_end = if target.top() > cross_y {
                    target.top()
                } else {
                    target.bottom()
                };
                guides.push(SpacingGuide {
                    orientation: GuideOrientation::Horizontal,
                    start,
                    end,
                    cross_position: cross_y,
                    distance,
                    extension: Some(ExtensionLine {
                        orientation: GuideOrientation::Vertical,
                        position: target_edge_x,
                        start: cross_y.min(ext_end),
                        end: cross_y.max(ext_end),
                    }),
                });
            }
        }
    }

    // Vertical separation.
    let vert_gap = if source.bottom() < target.top() {
        Some((source.bottom(), target.top(), target.top()))
    } else if target.bottom() < source.top() {
        Some((target.bottom(), source.top(), target.bottom()))
    } else {
        None
    };

    if let Some((start, end, target_edge_y)) = vert_gap {
        let distance = end - start;
        if distance >= MIN_SPACING_GAP {
            if let Some((ov_left, ov_right)) = cross_overlap(source, target, Axis::Y) {
                guides.push(SpacingGuide {
                    orientation: GuideOrientation::Vertical,
                    start,
                    end,
                    cross_position: (ov_left + ov_right) * 0.5,
                    distance,
                    extension: None,
                });
            } else {
                let cross_x = source.center_x();
                let ext_end = if target.left() > cross_x {
                    target.left()
                } else {
                    target.right()
                };
                guides.push(SpacingGuide {
                    orientation: GuideOrientation::Vertical,
                    start,
                    end,
                    cross_position: cross_x,
                    distance,
                    extension: Some(ExtensionLine {
                        orientation: GuideOrientation::Horizontal,
                        position: target_edge_y,
                        start: cross_x.min(ext_end),
                        end: cross_x.max(ext_end),
                    }),
                });
            }
        }
    }

    // Partially overlapping on both axes (neither contains the other): measure edge offsets.
    if horiz_gap.is_none() && vert_gap.is_none() {
        let left_diff = (source.left() - target.left()).abs();
        if left_diff >= MIN_SPACING_GAP {
            guides.push(SpacingGuide {
                orientation: GuideOrientation::Horizontal,
                start: source.left().min(target.left()),
                end: source.left().max(target.left()),
                cross_position: source.center_y(),
                distance: left_diff,
                extension: None,
            });
        }
        let top_diff = (source.top() - target.top()).abs();
        if top_diff >= MIN_SPACING_GAP {
            guides.push(SpacingGuide {
                orientation: GuideOrientation::Vertical,
                start: source.top().min(target.top()),
                end: source.top().max(target.top()),
                cross_position: source.center_x(),
                distance: top_diff,
                extension: None,
            });
        }
    }

    DistanceMeasurementResult {
        spacing_guides: guides,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn approx(a: f64, b: f64) -> bool {
        (a - b).abs() < 1e-4
    }

    #[test]
    fn snaps_moving_edges_and_centers_with_markers() {
        let reference = GuideRect::new(100.0, 100.0, 200.0, 100.0);
        // Slightly off from left edge (103 vs 100) and vertically below.
        let moving = GuideRect::new(103.0, 260.0, 120.0, 80.0);

        let result = snap_move(moving, &[reference], 6.0, None);
        assert!(result.snapped_x);
        assert!(!result.snapped_y);
        assert!(approx(result.x, 100.0));
        assert!(approx(result.y, 260.0));
        assert_eq!(result.alignment_guides.len(), 1);
        let guide = &result.alignment_guides[0];
        assert_eq!(guide.orientation, GuideOrientation::Vertical);
        assert!(approx(guide.position, 100.0));
        assert!(approx(guide.start, 100.0));
        assert!(approx(guide.end, 340.0));
        assert_eq!(guide.markers.len(), 4);

        // Center alignment (reference center_x = 200, moving width = 100 -> x = 150).
        let center_moving = GuideRect::new(153.0, 260.0, 100.0, 80.0);
        let center_result = snap_move(center_moving, &[reference], 6.0, None);
        assert!(center_result.snapped_x);
        assert!(approx(center_result.x, 150.0));
        assert_eq!(center_result.alignment_guides.len(), 1);
        let center_guide = &center_result.alignment_guides[0];
        assert!(approx(center_guide.position, 200.0));
        assert!(approx(center_guide.start, 150.0)); // reference center_y
        assert!(approx(center_guide.end, 300.0)); // moving center_y
        assert_eq!(center_guide.markers.len(), 2);
    }

    #[test]
    fn snaps_both_outer_edges_without_redundant_center_guide() {
        let a = GuideRect::new(100.0, 100.0, 100.0, 80.0);
        let moving = GuideRect::new(102.0, 204.0, 100.0, 80.0);
        let result = snap_move(moving, &[a], 6.0, None);
        assert!(result.snapped_x);
        assert!(approx(result.x, 100.0));
        // Left (100) and right (200) align; redundant center (150) is omitted for the same-width pair.
        assert_eq!(result.alignment_guides.len(), 2);
        assert!(approx(result.alignment_guides[0].position, 100.0));
        assert!(approx(result.alignment_guides[1].position, 200.0));
    }

    #[test]
    fn resize_spacing_ignores_stationary_side_and_snaps_dragged_side() {
        let a = GuideRect::new(0.0, 100.0, 100.0, 80.0);
        let b = GuideRect::new(124.0, 100.0, 100.0, 80.0); // 24px after a
        // C is 24px after b; dragging C's right edge with no neighbor on the right should not show A-B-C spacing.
        let c = GuideRect::new(248.0, 100.0, 140.0, 80.0);
        let no_right = snap_free_resize(c, 1, 0, 48.0, 36.0, &[a, b], 6.0, None);
        assert!(no_right.spacing_guides.is_empty());

        // Adding D at x=420: dragging C's right edge near 396 (24px before D) snaps to equal 24px gap!
        let d = GuideRect::new(420.0, 100.0, 100.0, 80.0);
        let c_near = GuideRect::new(248.0, 100.0, 145.0, 80.0); // right = 393, target = 396
        let with_right = snap_free_resize(c_near, 1, 0, 48.0, 36.0, &[a, b, d], 6.0, None);
        assert!(with_right.snapped);
        assert!(approx(with_right.x + with_right.width, 396.0));
        assert_eq!(with_right.spacing_guides.len(), 3);
    }

    #[test]
    fn snaps_equal_spacing_between_two_objects() {
        let left = GuideRect::new(0.0, 100.0, 100.0, 100.0);
        let right = GuideRect::new(300.0, 100.0, 100.0, 100.0);
        // Available space = 200, moving width = 100 -> centered at x = 150 (gaps = 50 each).
        let moving = GuideRect::new(153.0, 102.0, 100.0, 100.0);

        let result = snap_move(moving, &[left, right], 6.0, None);
        assert!(result.snapped_x);
        assert!(result.snapped_y);
        assert!(approx(result.x, 150.0));
        assert!(approx(result.y, 100.0));
        assert_eq!(result.spacing_guides.len(), 2);
        assert!(approx(result.spacing_guides[0].distance, 50.0));
        assert!(approx(result.spacing_guides[1].distance, 50.0));
    }

    #[test]
    fn snaps_equal_spacing_continuation_across_chain() {
        let a = GuideRect::new(0.0, 100.0, 100.0, 80.0);
        let b = GuideRect::new(124.0, 100.0, 100.0, 80.0); // 24px gap
        let c = GuideRect::new(248.0, 100.0, 100.0, 80.0); // 24px gap
        // Moving near x = 372 (24px after c).
        let moving = GuideRect::new(375.0, 101.0, 100.0, 80.0);

        let result = snap_move(moving, &[a, b, c], 6.0, None);
        assert!(result.snapped_x);
        assert!(approx(result.x, 372.0));
        assert!(approx(result.y, 100.0));
        // Entire chain of 3 equal 24px gaps lights up!
        assert_eq!(result.spacing_guides.len(), 3);
        for guide in &result.spacing_guides {
            assert_eq!(guide.orientation, GuideOrientation::Horizontal);
            assert!(approx(guide.distance, 24.0));
        }
    }

    #[test]
    fn viewport_culls_offscreen_references() {
        let offscreen = GuideRect::new(100.0, 5000.0, 100.0, 100.0);
        let moving = GuideRect::new(102.0, 100.0, 100.0, 100.0);
        let viewport = GuideRect::new(0.0, 0.0, 800.0, 600.0);

        let result = snap_move(moving, &[offscreen], 6.0, Some(viewport));
        assert!(!result.snapped_x);
        assert!(approx(result.x, 102.0));
        assert!(result.alignment_guides.is_empty());
    }

    #[test]
    fn snaps_free_resize_only_on_dragged_edge() {
        let reference = GuideRect::new(100.0, 100.0, 200.0, 100.0); // right = 300
        // Resizing right edge of a card starting at x=100, width=197 (right=297 -> snaps to 300).
        let rect = GuideRect::new(100.0, 250.0, 197.0, 80.0);

        let result = snap_free_resize(rect, 1, 0, 48.0, 36.0, &[reference], 6.0, None);
        assert!(result.snapped);
        assert!(approx(result.x, 100.0));
        assert!(approx(result.width, 200.0));
        // Only the dragged right edge produces a guide, not the stationary left edge.
        assert_eq!(result.alignment_guides.len(), 1);
        assert!(approx(result.alignment_guides[0].position, 300.0));
    }

    #[test]
    fn snaps_uniform_resize_preserving_aspect_ratio() {
        let reference = GuideRect::new(400.0, 0.0, 100.0, 100.0); // left = 400
        // Start rect at x=200..300 (w=100, h=50). Dragging right edge to scale=1.97 (right=397).
        let start = GuideRect::new(200.0, 150.0, 100.0, 50.0);

        let result = snap_uniform_resize(start, 1.97, 0.2, 1, 0, false, &[reference], 6.0, None);
        assert!(result.snapped);
        assert!(approx(result.scale, 2.0));
        assert!(approx(result.x, 200.0));
        assert!(approx(result.width, 200.0));
        assert!(approx(result.height, 100.0));
        assert_eq!(result.alignment_guides.len(), 1);
        assert!(approx(result.alignment_guides[0].position, 400.0));
    }

    #[test]
    fn measures_separated_diagonal_and_nested_distances() {
        // Horizontally separated, overlapping vertically.
        let a = GuideRect::new(0.0, 100.0, 100.0, 100.0);
        let b = GuideRect::new(140.0, 120.0, 100.0, 100.0);
        let aligned = measure_distances(a, b);
        assert_eq!(aligned.spacing_guides.len(), 1);
        assert_eq!(aligned.spacing_guides[0].orientation, GuideOrientation::Horizontal);
        assert!(approx(aligned.spacing_guides[0].distance, 40.0));
        assert!(aligned.spacing_guides[0].extension.is_none());

        // Diagonally offset: both X and Y gaps with extension lines.
        let c = GuideRect::new(200.0, 300.0, 100.0, 100.0);
        let diag = measure_distances(a, c);
        assert_eq!(diag.spacing_guides.len(), 2);
        assert!(diag.spacing_guides.iter().all(|g| g.extension.is_some()));

        // Nested: 4 inner margins.
        let outer = GuideRect::new(0.0, 0.0, 300.0, 200.0);
        let inner = GuideRect::new(20.0, 30.0, 200.0, 100.0);
        let nested = measure_distances(inner, outer);
        assert_eq!(nested.spacing_guides.len(), 4);
    }
}
