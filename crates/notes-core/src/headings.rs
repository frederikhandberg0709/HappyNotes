use std::{
    collections::{HashMap, HashSet},
    ops::Range,
};

use crate::HeadingSpan;

/// Stable identity for a heading in a Markdown document, matching the AppKit
/// heading-collapse persistence schema (`level`, trimmed `text`, `occurrence`).
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct HeadingId {
    pub level: u8,
    pub text: String,
    pub occurrence: usize,
}

impl HeadingId {
    /// Stable string key suitable for UI delegate identity.
    pub fn key(&self) -> String {
        format!("{}:{}:{}", self.level, self.occurrence, self.text)
    }
}

/// A heading together with its collapsible section body in UTF-8 byte coordinates.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct HeadingSection {
    pub id: HeadingId,
    /// Index of this heading in `DocumentSpans::headings`.
    pub heading_index: usize,
    pub level: u8,
    /// The heading line, excluding its trailing line break, in UTF-8 bytes.
    pub heading: Range<usize>,
    /// The heading content between opening `#` syntax and optional closing `#` syntax.
    pub content: Range<usize>,
    /// The collapsible body immediately following the heading's line break up to
    /// the start of the next heading of same or higher level, or `source.len()`.
    pub body: Range<usize>,
}

impl HeadingSection {
    /// A heading is only collapsible when there is content beneath it.
    pub fn is_collapsible(&self) -> bool {
        !self.body.is_empty()
    }

    /// Byte offset right after the last visible character of the heading line,
    /// used to position the trailing `...` indicator when collapsed.
    /// When the heading is active, preserve trailing spaces so `...` stays after
    /// the live caret while typing.
    pub fn trailing_end(&self, source: &str, active: bool) -> usize {
        if active {
            return self.heading.end;
        }
        let trimmed_content = trim_end_ws(source, self.content.clone());
        if trimmed_content.end > trimmed_content.start {
            return trimmed_content.end;
        }
        let trimmed = trim_end_ws(source, self.heading.clone());
        if trimmed.end > trimmed.start {
            trimmed.end
        } else {
            self.heading.end
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CollapseArrowDirection {
    Left,
    Right,
    Up,
    Down,
}

/// Build collapsible heading sections in linear time using a monotonic stack,
/// matching the AppKit heading-collapse section boundary rules.
pub fn heading_sections(source: &str, headings: &[HeadingSpan]) -> Vec<HeadingSection> {
    if headings.is_empty() {
        return Vec::new();
    }

    let mut ends = vec![source.len(); headings.len()];
    let mut stack: Vec<usize> = Vec::new();

    for (pos, heading) in headings.iter().enumerate() {
        let heading_line_start = line_start(source, heading.source.start);
        while let Some(&prev) = stack.last() {
            if headings[prev].level >= heading.level {
                ends[prev] = heading_line_start;
                stack.remove(stack.len() - 1);
            } else {
                break;
            }
        }
        stack.push(pos);
    }

    let mut occurrences: HashMap<(u8, String), usize> = HashMap::new();
    headings
        .iter()
        .enumerate()
        .map(|(heading_index, heading)| {
            let content = heading.content_range();
            let text = heading.label(source).to_string();
            let entry = occurrences.entry((heading.level, text.clone())).or_insert(0);
            let occurrence = *entry;
            *entry += 1;

            let body_start = line_end_with_break(source, heading.source.end);
            let body_end = ends[heading_index].max(body_start);

            HeadingSection {
                id: HeadingId {
                    level: heading.level,
                    text,
                    occurrence,
                },
                heading_index,
                level: heading.level,
                heading: heading.source.clone(),
                content,
                body: body_start..body_end,
            }
        })
        .collect()
}

/// Return sorted, merged non-empty UTF-8 byte ranges for all collapsed sections.
pub fn collapsed_body_ranges(
    sections: &[HeadingSection],
    collapsed: &HashSet<HeadingId>,
) -> Vec<Range<usize>> {
    if collapsed.is_empty() {
        return Vec::new();
    }

    let mut ranges: Vec<Range<usize>> = sections
        .iter()
        .filter(|section| section.is_collapsible() && collapsed.contains(&section.id))
        .map(|section| section.body.clone())
        .collect();
    if ranges.is_empty() {
        return ranges;
    }

    ranges.sort_by_key(|r| (r.start, r.end));
    let mut merged: Vec<Range<usize>> = Vec::with_capacity(ranges.len());
    for range in ranges {
        if let Some(last) = merged.last_mut() {
            if range.start <= last.end {
                last.end = last.end.max(range.end);
                continue;
            }
        }
        merged.push(range);
    }
    merged
}

/// Return whether a span (heading, table, media, list item) starts inside any
/// collapsed section body and should therefore be hidden.
pub fn is_range_hidden_by_collapse(range: &Range<usize>, collapsed_ranges: &[Range<usize>]) -> bool {
    collapsed_ranges
        .iter()
        .any(|collapsed| collapsed.start <= range.start && range.start < collapsed.end)
}

/// Return whether a byte offset falls inside any collapsed section body
/// (including EOF when the trailing collapsed section extends to `source_len`).
pub fn is_offset_hidden_by_collapse(
    offset: usize,
    source_len: usize,
    collapsed_ranges: &[Range<usize>],
) -> bool {
    collapsed_ranges.iter().any(|r| {
        (r.start <= offset && offset < r.end)
            || (r.end >= source_len && offset >= source_len && offset > r.start)
    })
}

/// Reconcile `collapsed` across an edit from `old_source` to `new_source`:
/// - Auto-expands any collapsed section whose body is modified (or whose heading
///   line was split by inserting a newline).
/// - Tracks surviving collapsed headings when their heading text is edited or
///   when preceding edits shift their occurrence index.
/// - Preserves nested collapsed headings inside a still-collapsed parent.
///
/// Returns `true` if `collapsed` changed.
pub fn reconcile_collapsed_on_edit(
    old_source: &str,
    new_source: &str,
    old_sections: &[HeadingSection],
    new_sections: &[HeadingSection],
    collapsed: &mut HashSet<HeadingId>,
) -> bool {
    if collapsed.is_empty() || old_source == new_source {
        return false;
    }

    let (prefix, old_end, new_end) = minimal_edit_bounds(old_source, new_source);
    let delta = new_end as isize - old_end as isize;
    let inserted = &new_source[prefix..new_end];
    let inserted_newline = inserted.contains(['\n', '\r']);
    let old_len = old_source.len();

    let adjust = |pos: usize| -> usize {
        if pos <= prefix {
            pos
        } else if pos >= old_end {
            (pos as isize + delta).max(0) as usize
        } else {
            prefix
        }
    };

    let edit_touches_body = |body: &Range<usize>| -> bool {
        if body.is_empty() {
            return false;
        }
        if prefix < old_end {
            prefix < body.end && old_end > body.start
        } else {
            (body.start <= prefix && prefix < body.end)
                || (body.end == old_len && prefix == old_len)
        }
    };

    let mut next_collapsed: HashSet<HeadingId> = HashSet::new();
    let mut used_new = vec![false; new_sections.len()];

    for old_section in old_sections {
        if !collapsed.contains(&old_section.id) {
            continue;
        }
        if edit_touches_body(&old_section.body) {
            // An edit directly targeting hidden content reveals the section.
            continue;
        }

        let adj_start = adjust(old_section.heading.start);
        let adj_end = adjust(old_section.heading.end);

        // Pass A: exact edit-adjusted heading range.
        if let Some(idx) = new_sections.iter().enumerate().position(|(idx, s)| {
            !used_new[idx] && s.heading.start == adj_start && s.heading.end == adj_end
        }) {
            used_new[idx] = true;
            next_collapsed.insert(new_sections[idx].id.clone());
            continue;
        }

        // Pass B: intact shifted heading (handles inserting a heading prefix like
        // `# Intro\n\n` immediately before `# Parent` where common prefix overlaps `# `).
        if old_section.heading.end >= old_end {
            let expected_end = (old_section.heading.end as isize + delta).max(0) as usize;
            if let Some(idx) = new_sections.iter().enumerate().position(|(idx, s)| {
                !used_new[idx]
                    && s.level == old_section.level
                    && s.id.text == old_section.id.text
                    && s.heading.end == expected_end
            }) {
                used_new[idx] = true;
                next_collapsed.insert(new_sections[idx].id.clone());
                continue;
            }
        }

        // Pass C: in-place heading edit (e.g. renaming `# Parent` -> `# Parent 2`)
        // without inserting a newline that splits the heading line.
        let edit_in_heading =
            prefix >= old_section.heading.start && old_end <= old_section.heading.end;
        if edit_in_heading && !inserted_newline {
            let expected_start = old_section.heading.start;
            let expected_end = (old_section.heading.end as isize + delta).max(0) as usize;
            if let Some(idx) = new_sections.iter().enumerate().position(|(idx, s)| {
                !used_new[idx]
                    && s.heading.start == expected_start
                    && s.heading.end == expected_end
            }) {
                used_new[idx] = true;
                next_collapsed.insert(new_sections[idx].id.clone());
                continue;
            }
        }
    }

    if *collapsed != next_collapsed {
        *collapsed = next_collapsed;
        true
    } else {
        false
    }
}

/// Compute an explicit arrow-navigation target when moving across a collapsed
/// heading boundary, so Up/Down/Left/Right skip hidden blocks cleanly.
///
/// The caller should only invoke `Up` when on the first visual line of the
/// current block, and `Down` when on the last visual line of the current block.
pub fn collapsed_arrow_target(
    source: &str,
    sections: &[HeadingSection],
    collapsed: &HashSet<HeadingId>,
    byte_pos: usize,
    direction: CollapseArrowDirection,
) -> Option<usize> {
    if collapsed.is_empty() || byte_pos > source.len() {
        return None;
    }

    let merged = collapsed_body_ranges(sections, collapsed);
    if merged.is_empty() {
        return None;
    }

    match direction {
        CollapseArrowDirection::Down | CollapseArrowDirection::Right => {
            let cur_line_end = line_end_without_break(source, byte_pos);
            if direction == CollapseArrowDirection::Right && byte_pos != cur_line_end {
                return None;
            }
            let next_block_start = line_end_with_break(source, cur_line_end);
            let hidden = merged.iter().find(|r| r.start == next_block_start)?;
            if hidden.end >= source.len() {
                Some(cur_line_end)
            } else {
                Some(hidden.end)
            }
        }
        CollapseArrowDirection::Up | CollapseArrowDirection::Left => {
            let cur_line_start = line_start(source, byte_pos);
            if direction == CollapseArrowDirection::Left && byte_pos != cur_line_start {
                return None;
            }
            let hidden = merged.iter().find(|r| r.end == cur_line_start)?;
            let heading = outermost_heading_for_collapsed_range(sections, collapsed, hidden)?;
            if direction == CollapseArrowDirection::Left {
                Some(heading.heading.end)
            } else {
                Some(heading.content.start)
            }
        }
    }
}

/// If a collapsed caret (empty selection) lands inside a hidden section body,
/// return the visible position it should snap to.
pub fn repair_collapsed_caret(
    source: &str,
    sections: &[HeadingSection],
    collapsed: &HashSet<HeadingId>,
    byte_pos: usize,
    previous_byte_pos: Option<usize>,
) -> Option<usize> {
    if collapsed.is_empty() {
        return None;
    }
    let byte_pos = byte_pos.min(source.len());
    let merged = collapsed_body_ranges(sections, collapsed);
    let hidden = merged.iter().find(|r| {
        (r.start <= byte_pos && byte_pos < r.end)
            || (r.end >= source.len() && byte_pos >= source.len() && byte_pos > r.start)
    })?;
    let heading = outermost_heading_for_collapsed_range(sections, collapsed, hidden)?;
    let moving_back = previous_byte_pos.is_some_and(|prev| byte_pos < prev);
    if moving_back || hidden.end >= source.len() {
        Some(heading.heading.end)
    } else {
        Some(hidden.end)
    }
}

fn outermost_heading_for_collapsed_range<'a>(
    sections: &'a [HeadingSection],
    collapsed: &HashSet<HeadingId>,
    hidden: &Range<usize>,
) -> Option<&'a HeadingSection> {
    sections
        .iter()
        .find(|s| s.is_collapsible() && collapsed.contains(&s.id) && s.body.start == hidden.start)
        .or_else(|| {
            sections.iter().find(|s| {
                s.is_collapsible()
                    && collapsed.contains(&s.id)
                    && s.body.start <= hidden.start
                    && hidden.end <= s.body.end
            })
        })
}

fn minimal_edit_bounds(old_source: &str, new_source: &str) -> (usize, usize, usize) {
    let old_bytes = old_source.as_bytes();
    let new_bytes = new_source.as_bytes();
    let min_len = old_bytes.len().min(new_bytes.len());

    let mut prefix = 0usize;
    while prefix < min_len && old_bytes[prefix] == new_bytes[prefix] {
        prefix += 1;
    }
    while prefix > 0
        && (!old_source.is_char_boundary(prefix) || !new_source.is_char_boundary(prefix))
    {
        prefix -= 1;
    }

    let mut old_end = old_bytes.len();
    let mut new_end = new_bytes.len();
    while old_end > prefix && new_end > prefix && old_bytes[old_end - 1] == new_bytes[new_end - 1] {
        old_end -= 1;
        new_end -= 1;
    }
    while old_end < old_bytes.len() && !old_source.is_char_boundary(old_end) {
        old_end += 1;
        new_end = (new_end + 1).min(new_bytes.len());
    }
    while new_end < new_bytes.len() && !new_source.is_char_boundary(new_end) {
        new_end += 1;
        old_end = (old_end + 1).min(old_bytes.len());
    }

    (prefix, old_end, new_end)
}

fn line_start(source: &str, offset: usize) -> usize {
    let bytes = source.as_bytes();
    let mut pos = offset.min(bytes.len());
    while pos > 0 && bytes[pos - 1] != b'\n' && bytes[pos - 1] != b'\r' {
        pos -= 1;
    }
    pos
}

fn line_end_without_break(source: &str, offset: usize) -> usize {
    let bytes = source.as_bytes();
    let mut pos = offset.min(bytes.len());
    while pos < bytes.len() && bytes[pos] != b'\n' && bytes[pos] != b'\r' {
        pos += 1;
    }
    pos
}

fn line_end_with_break(source: &str, line_end: usize) -> usize {
    let rest = &source[line_end.min(source.len())..];
    if rest.starts_with("\r\n") {
        line_end + 2
    } else if rest.starts_with('\n') || rest.starts_with('\r') {
        line_end + 1
    } else {
        line_end
    }
}

fn trim_end_ws(source: &str, range: Range<usize>) -> Range<usize> {
    let slice = &source[range.clone()];
    let trimmed_len = slice.trim_end_matches([' ', '\t', '\r', '\n']).len();
    range.start..range.start + trimmed_len
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::document_spans;

    fn sections_for(source: &str) -> Vec<HeadingSection> {
        let spans = document_spans(source);
        heading_sections(source, &spans.headings)
    }

    #[test]
    fn builds_nested_and_sibling_sections_and_skips_fenced_code() {
        let source =
            "# Parent\nintro\n```rust\n## Fake\n```\n## Child\nchild body\n# Next\nvisible\n";
        let sections = sections_for(source);
        assert_eq!(sections.len(), 3);

        assert_eq!(sections[0].id.text, "Parent");
        assert_eq!(sections[0].level, 1);
        assert_eq!(
            &source[sections[0].body.clone()],
            "intro\n```rust\n## Fake\n```\n## Child\nchild body\n"
        );

        assert_eq!(sections[1].id.text, "Child");
        assert_eq!(sections[1].level, 2);
        assert_eq!(&source[sections[1].body.clone()], "child body\n");

        assert_eq!(sections[2].id.text, "Next");
        assert_eq!(sections[2].level, 1);
        assert_eq!(&source[sections[2].body.clone()], "visible\n");
    }

    #[test]
    fn empty_headings_are_not_collapsible_and_duplicates_get_distinct_occurrences() {
        let source = "# Same\n# Same\nbody\n## Same\nchild\n# Tail";
        let sections = sections_for(source);
        assert_eq!(sections.len(), 4);

        assert_eq!(sections[0].id.occurrence, 0);
        assert!(!sections[0].is_collapsible());

        assert_eq!(sections[1].id.occurrence, 1);
        assert!(sections[1].is_collapsible());
        assert_eq!(&source[sections[1].body.clone()], "body\n## Same\nchild\n");

        assert_eq!(sections[2].id.level, 2);
        assert_eq!(sections[2].id.occurrence, 0);
        assert!(sections[2].is_collapsible());

        assert_eq!(sections[3].id.text, "Tail");
        assert!(!sections[3].is_collapsible());
    }

    #[test]
    fn trailing_end_handles_closing_hashes_whitespace_and_active_state() {
        let source = "# Hello   ##  \nbody\n";
        let sections = sections_for(source);
        assert_eq!(sections.len(), 1);
        assert_eq!(&source[..sections[0].trailing_end(source, false)], "# Hello");
        assert_eq!(
            &source[..sections[0].trailing_end(source, true)],
            "# Hello   ##  "
        );
    }

    #[test]
    fn nested_collapsed_ranges_merge_while_preserving_nested_ids() {
        let source = "# Parent\nintro\n## Child\nchild body\n# Next\nvisible\n";
        let sections = sections_for(source);
        let mut collapsed = HashSet::new();
        collapsed.insert(sections[1].id.clone());
        collapsed.insert(sections[0].id.clone());

        let merged = collapsed_body_ranges(&sections, &collapsed);
        assert_eq!(merged, vec![sections[0].body.clone()]);
        assert!(is_range_hidden_by_collapse(&sections[1].heading, &merged));
        assert!(!is_range_hidden_by_collapse(&sections[2].heading, &merged));

        collapsed.remove(&sections[0].id);
        let after_parent_expand = collapsed_body_ranges(&sections, &collapsed);
        assert_eq!(after_parent_expand, vec![sections[1].body.clone()]);
        assert!(!is_range_hidden_by_collapse(
            &sections[1].heading,
            &after_parent_expand
        ));
    }

    #[test]
    fn reconcile_expands_on_body_edit_and_keeps_collapse_on_unrelated_or_title_edits() {
        let old = "# Parent\nbody\n# Next\nvisible\n";
        let old_sections = sections_for(old);

        // 1. Editing unrelated text after collapsed section keeps it collapsed.
        let mut collapsed = HashSet::from([old_sections[0].id.clone()]);
        let edited_after = "# Parent\nbody\n# Next\nchanged\n";
        let changed = reconcile_collapsed_on_edit(
            old,
            edited_after,
            &old_sections,
            &sections_for(edited_after),
            &mut collapsed,
        );
        assert!(!changed);
        assert!(collapsed.contains(&old_sections[0].id));

        // 2. Changing boundary heading level (`# Next` -> `## Next`) keeps Parent collapsed.
        let boundary_change = "# Parent\nbody\n## Next\nvisible\n";
        let mut collapsed = HashSet::from([old_sections[0].id.clone()]);
        reconcile_collapsed_on_edit(
            old,
            boundary_change,
            &old_sections,
            &sections_for(boundary_change),
            &mut collapsed,
        );
        assert!(collapsed.contains(&old_sections[0].id));

        // 3. Pressing Enter at end of collapsed heading auto-expands it.
        let enter_after_heading = "# Parent\n\nbody\n# Next\nvisible\n";
        let mut collapsed = HashSet::from([old_sections[0].id.clone()]);
        let changed = reconcile_collapsed_on_edit(
            old,
            enter_after_heading,
            &old_sections,
            &sections_for(enter_after_heading),
            &mut collapsed,
        );
        assert!(changed);
        assert!(collapsed.is_empty());

        // 4. Editing inside collapsed body auto-expands it.
        let edit_inside = "# Parent\ninserted body\n# Next\nvisible\n";
        let mut collapsed = HashSet::from([old_sections[0].id.clone()]);
        reconcile_collapsed_on_edit(
            old,
            edit_inside,
            &old_sections,
            &sections_for(edit_inside),
            &mut collapsed,
        );
        assert!(collapsed.is_empty());

        // 5. Renaming the collapsed heading keeps it collapsed under the new title.
        let renamed = "# Parent 2\nbody\n# Next\nvisible\n";
        let renamed_sections = sections_for(renamed);
        let mut collapsed = HashSet::from([old_sections[0].id.clone()]);
        let changed = reconcile_collapsed_on_edit(
            old,
            renamed,
            &old_sections,
            &renamed_sections,
            &mut collapsed,
        );
        assert!(changed);
        assert_eq!(collapsed, HashSet::from([renamed_sections[0].id.clone()]));

        // 6. Splitting the collapsed heading with a newline auto-expands it.
        let split = "# Par\nent\nbody\n# Next\nvisible\n";
        let mut collapsed = HashSet::from([old_sections[0].id.clone()]);
        reconcile_collapsed_on_edit(
            old,
            split,
            &old_sections,
            &sections_for(split),
            &mut collapsed,
        );
        assert!(collapsed.is_empty());

        // 7. Inserting a new heading before the collapsed heading keeps it collapsed.
        let prepended = "# Intro\n\n# Parent\nbody\n# Next\nvisible\n";
        let prepended_sections = sections_for(prepended);
        let mut collapsed = HashSet::from([old_sections[0].id.clone()]);
        reconcile_collapsed_on_edit(
            old,
            prepended,
            &old_sections,
            &prepended_sections,
            &mut collapsed,
        );
        assert_eq!(collapsed, HashSet::from([prepended_sections[1].id.clone()]));
    }

    #[test]
    fn arrow_navigation_and_caret_repair_skip_collapsed_bodies() {
        let source = "# First\nhidden 1\nhidden 2\n# Second\ntail\n";
        let sections = sections_for(source);
        let first_end = sections[0].heading.end;
        let second_start = sections[1].heading.start;
        let second_end = sections[1].heading.end;

        let mut collapsed = HashSet::from([sections[0].id.clone()]);

        // Down / Right from First jumps straight to Second.
        assert_eq!(
            collapsed_arrow_target(
                source,
                &sections,
                &collapsed,
                first_end,
                CollapseArrowDirection::Down
            ),
            Some(second_start)
        );
        assert_eq!(
            collapsed_arrow_target(
                source,
                &sections,
                &collapsed,
                first_end,
                CollapseArrowDirection::Right
            ),
            Some(second_start)
        );
        // Right in middle of First does not jump.
        assert_eq!(
            collapsed_arrow_target(
                source,
                &sections,
                &collapsed,
                3,
                CollapseArrowDirection::Right
            ),
            None
        );

        // Left / Up from Second jumps straight back to First.
        assert_eq!(
            collapsed_arrow_target(
                source,
                &sections,
                &collapsed,
                second_start,
                CollapseArrowDirection::Left
            ),
            Some(first_end)
        );
        assert_eq!(
            collapsed_arrow_target(
                source,
                &sections,
                &collapsed,
                second_start + 3,
                CollapseArrowDirection::Up
            ),
            Some(sections[0].content.start)
        );

        // Caret repair snaps out of hidden body based on direction.
        let inside_body = sections[0].body.start + 2;
        assert_eq!(
            repair_collapsed_caret(source, &sections, &collapsed, inside_body, Some(0)),
            Some(second_start)
        );
        assert_eq!(
            repair_collapsed_caret(
                source,
                &sections,
                &collapsed,
                inside_body,
                Some(second_start)
            ),
            Some(first_end)
        );

        // EOF collapsed section stays on heading end when arrowing down or repairing.
        collapsed.insert(sections[1].id.clone());
        assert_eq!(
            collapsed_arrow_target(
                source,
                &sections,
                &collapsed,
                second_end,
                CollapseArrowDirection::Down
            ),
            Some(second_end)
        );
        assert_eq!(
            repair_collapsed_caret(source, &sections, &collapsed, source.len(), Some(second_end)),
            Some(second_end)
        );
    }

    #[test]
    fn handles_crlf_line_endings_and_multibyte_utf8() {
        let source = "# Café 📝\r\nbody line\r\n# Next\r\nafter\r\n";
        let sections = sections_for(source);
        assert_eq!(sections.len(), 2);
        assert_eq!(sections[0].id.text, "Café 📝");
        assert_eq!(&source[sections[0].body.clone()], "body line\r\n");
        assert_eq!(&source[sections[1].body.clone()], "after\r\n");
    }

    #[test]
    fn typing_at_end_of_collapsed_heading_keeps_collapse_until_newline_or_line_break_delete() {
        let s0 = "# Hello\nbody\n# Next\ntail\n";
        let sec0 = sections_for(s0);
        let mut collapsed = HashSet::from([sec0[0].id.clone()]);

        // Typing a space at end of collapsed heading keeps it collapsed.
        let s1 = "# Hello \nbody\n# Next\ntail\n";
        let sec1 = sections_for(s1);
        reconcile_collapsed_on_edit(s0, s1, &sec0, &sec1, &mut collapsed);
        assert_eq!(collapsed, HashSet::from([sec1[0].id.clone()]));

        // Typing a character after the space remaps its id and keeps it collapsed.
        let s2 = "# Hello W\nbody\n# Next\ntail\n";
        let sec2 = sections_for(s2);
        reconcile_collapsed_on_edit(s1, s2, &sec1, &sec2, &mut collapsed);
        assert_eq!(collapsed, HashSet::from([sec2[0].id.clone()]));

        // Forward-deleting the heading's trailing newline reveals the merged body.
        let mut collapsed_del = collapsed.clone();
        let s_del = "# Hello Wbody\n# Next\ntail\n";
        reconcile_collapsed_on_edit(s2, s_del, &sec2, &sections_for(s_del), &mut collapsed_del);
        assert!(collapsed_del.is_empty());

        // Pressing Enter at the end of the collapsed heading auto-expands it.
        let s_enter = "# Hello W\n\nbody\n# Next\ntail\n";
        reconcile_collapsed_on_edit(s2, s_enter, &sec2, &sections_for(s_enter), &mut collapsed);
        assert!(collapsed.is_empty());
    }
}
