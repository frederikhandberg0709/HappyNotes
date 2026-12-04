use std::ops::Range;

use pulldown_cmark::Alignment;

use crate::{range_is_active, DocumentSpans, InlineKind, LineInsertPosition, TextEdit};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TableAlignment {
    None,
    Left,
    Center,
    Right,
}

impl TableAlignment {
    pub(crate) fn from_cmark(alignment: Alignment) -> Self {
        match alignment {
            Alignment::None => Self::None,
            Alignment::Left => Self::Left,
            Alignment::Center => Self::Center,
            Alignment::Right => Self::Right,
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::None | Self::Left => "left",
            Self::Center => "center",
            Self::Right => "right",
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ColumnSide {
    Left,
    Right,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ArrowDirection {
    Up,
    Down,
    Left,
    Right,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct TableEntry {
    pub table_index: usize,
    pub row: usize,
    pub col: usize,
    pub at_end: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum TableNavigation {
    MoveSelection(Range<usize>),
    Edit(TextEdit),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TableCell {
    /// Raw cell span between pipe delimiters (excluding the pipes themselves), in UTF-8 bytes.
    pub source: Range<usize>,
    /// Trimmed cell content span in UTF-8 bytes.
    /// For empty cells, this is an empty range at the preferred caret insertion point inside `source`.
    pub content: Range<usize>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TableRow {
    /// Full row line, excluding trailing `\r` / `\n`, in UTF-8 bytes.
    pub source: Range<usize>,
    /// True for the table header row.
    pub is_header: bool,
    /// Byte ranges of unescaped `|` pipe delimiters on this row.
    pub pipes: Vec<Range<usize>>,
    /// Parsed cells in column order (up to the table's column count).
    pub cells: Vec<TableCell>,
}

impl TableRow {
    /// Preferred byte offset to place the caret when clicking or jumping to `column`.
    pub fn cell_edit_offset(&self, column: usize) -> usize {
        if let Some(cell) = self.cells.get(column) {
            cell.content.end
        } else {
            self.append_cell_offset()
        }
    }

    fn append_cell_offset(&self) -> usize {
        if let Some(last_cell) = self.cells.last() {
            last_cell.source.end
        } else {
            self.source.end
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TableSpan {
    /// Full table span, excluding any trailing `\r` / `\n`, in UTF-8 bytes.
    pub source: Range<usize>,
    /// Column alignments parsed from the delimiter row.
    pub alignments: Vec<TableAlignment>,
    /// Header row (line 0 of the table).
    pub header: TableRow,
    /// Delimiter row (line 1 of the table), excluding trailing `\r` / `\n`.
    pub delimiter: Range<usize>,
    /// Pipe ranges on the delimiter row.
    pub delimiter_pipes: Vec<Range<usize>>,
    /// Body rows (lines 2.. of the table).
    pub rows: Vec<TableRow>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TableLocation {
    Header(usize),
    Delimiter(usize),
    Body { row: usize, col: usize },
}

impl TableSpan {
    pub fn is_active(&self, selection: &Range<usize>) -> bool {
        range_is_active(&self.source, selection)
    }

    pub fn column_count(&self) -> usize {
        self.alignments.len()
    }

    pub fn all_rows(&self) -> impl Iterator<Item = &TableRow> {
        std::iter::once(&self.header).chain(self.rows.iter())
    }

    /// Locate which row and column contain `byte_pos`, if `byte_pos` lies inside this table.
    pub fn location_at(&self, source: &str, byte_pos: usize) -> Option<TableLocation> {
        if byte_pos < self.source.start || byte_pos > self.source.end {
            return None;
        }
        if byte_pos <= self.header.source.end {
            return Some(TableLocation::Header(column_in_row(
                &self.header,
                byte_pos,
                self.column_count(),
            )));
        }
        if byte_pos >= self.delimiter.start && byte_pos <= self.delimiter.end {
            return Some(TableLocation::Delimiter(column_in_delimiter(
                source,
                &self.delimiter_pipes,
                &self.delimiter,
                byte_pos,
                self.column_count(),
            )));
        }
        for (row_index, row) in self.rows.iter().enumerate() {
            if byte_pos >= row.source.start && byte_pos <= row.source.end {
                return Some(TableLocation::Body {
                    row: row_index,
                    col: column_in_row(row, byte_pos, self.column_count()),
                });
            }
        }
        // Caret on a line break between rows: map to the preceding row.
        if byte_pos < self.delimiter.start {
            return Some(TableLocation::Header(self.column_count().saturating_sub(1)));
        }
        for (row_index, row) in self.rows.iter().enumerate() {
            if byte_pos < row.source.start {
                if row_index == 0 {
                    return Some(TableLocation::Delimiter(
                        self.column_count().saturating_sub(1),
                    ));
                }
                return Some(TableLocation::Body {
                    row: row_index - 1,
                    col: self.column_count().saturating_sub(1),
                });
            }
        }
        None
    }
}

pub(crate) fn parse_table_span(
    source: &str,
    raw_range: Range<usize>,
    alignments: Vec<TableAlignment>,
) -> Option<TableSpan> {
    if alignments.is_empty() {
        return None;
    }
    let trimmed = source[raw_range.clone()].trim_end_matches(['\r', '\n']);
    let table_range = raw_range.start..raw_range.start + trimmed.len();
    let lines = line_ranges(source, table_range.clone());
    if lines.len() < 2 {
        return None;
    }

    let col_count = alignments.len();
    let header = parse_table_row(source, lines[0].clone(), true, col_count);
    let delimiter = lines[1].clone();
    let delimiter_pipes = find_unescaped_pipes(source, delimiter.clone());
    let rows = lines[2..]
        .iter()
        .cloned()
        .map(|line| parse_table_row(source, line, false, col_count))
        .collect();

    Some(TableSpan {
        source: table_range,
        alignments,
        header,
        delimiter,
        delimiter_pipes,
        rows,
    })
}

fn line_ranges(source: &str, range: Range<usize>) -> Vec<Range<usize>> {
    let mut result = Vec::new();
    let mut offset = range.start;
    for chunk in source[range].split_inclusive('\n') {
        let content = chunk.trim_end_matches(['\r', '\n']);
        result.push(offset..offset + content.len());
        offset += chunk.len();
    }
    result
}

fn find_unescaped_pipes(source: &str, line: Range<usize>) -> Vec<Range<usize>> {
    let bytes = source.as_bytes();
    let mut pipes = Vec::new();
    let mut i = line.start;
    while i < line.end {
        if bytes[i] == b'|' {
            let mut backslashes = 0;
            let mut j = i;
            while j > line.start && bytes[j - 1] == b'\\' {
                backslashes += 1;
                j -= 1;
            }
            if backslashes % 2 == 0 {
                pipes.push(i..i + 1);
            }
        }
        i += 1;
    }
    pipes
}

fn parse_table_row(
    source: &str,
    line: Range<usize>,
    is_header: bool,
    col_count: usize,
) -> TableRow {
    let pipes = find_unescaped_pipes(source, line.clone());
    let mut cells = Vec::new();

    if pipes.is_empty() {
        cells.push(make_cell(source, line.clone()));
    } else {
        let has_leading = source[line.start..pipes[0].start]
            .trim_matches([' ', '\t'])
            .is_empty();
        let has_trailing = pipes.len() > 1
            && source[pipes.last().unwrap().end..line.end]
                .trim_matches([' ', '\t'])
                .is_empty()
            || (pipes.len() == 1
                && !has_leading
                && source[pipes[0].end..line.end]
                    .trim_matches([' ', '\t'])
                    .is_empty());

        let first_sep_idx = usize::from(has_leading);
        let last_sep_end = if has_trailing {
            pipes.len() - 1
        } else {
            pipes.len()
        };

        let mut cell_start = if has_leading {
            pipes[0].end
        } else {
            line.start
        };

        for pipe in &pipes[first_sep_idx..last_sep_end] {
            cells.push(make_cell(source, cell_start..pipe.start));
            cell_start = pipe.end;
        }

        if has_trailing {
            let last_pipe = pipes.last().unwrap();
            if !(pipes.len() == 1 && has_leading) {
                cells.push(make_cell(source, cell_start..last_pipe.start));
            }
        } else {
            cells.push(make_cell(source, cell_start..line.end));
        }
    }

    if cells.len() > col_count {
        cells.truncate(col_count);
    }

    TableRow {
        source: line,
        is_header,
        pipes,
        cells,
    }
}

fn make_cell(source: &str, raw: Range<usize>) -> TableCell {
    let text = &source[raw.clone()];
    let trimmed_start = text.trim_start_matches([' ', '\t']);
    let content = if trimmed_start.is_empty() {
        let caret = if raw.len() >= 2 {
            raw.start + 1
        } else if raw.len() == 1 {
            raw.end
        } else {
            raw.start
        };
        caret..caret
    } else {
        let start = raw.start + (text.len() - trimmed_start.len());
        let trimmed = trimmed_start.trim_end_matches([' ', '\t']);
        start..start + trimmed.len()
    };
    TableCell {
        source: raw,
        content,
    }
}

fn column_in_row(row: &TableRow, byte_pos: usize, col_count: usize) -> usize {
    if row.cells.is_empty() {
        return 0;
    }
    for (idx, cell) in row.cells.iter().enumerate() {
        if byte_pos <= cell.source.end {
            return idx;
        }
    }
    row.cells.len().min(col_count).saturating_sub(1)
}

fn column_in_delimiter(
    source: &str,
    pipes: &[Range<usize>],
    delimiter: &Range<usize>,
    byte_pos: usize,
    col_count: usize,
) -> usize {
    if col_count <= 1 || pipes.is_empty() {
        return 0;
    }
    let has_leading = source[delimiter.start..pipes[0].start]
        .trim_matches([' ', '\t'])
        .is_empty();
    let sep_start = usize::from(has_leading);
    let mut col = 0;
    for pipe in pipes.iter().skip(sep_start) {
        if byte_pos <= pipe.start {
            break;
        }
        if col + 1 < col_count {
            col += 1;
        }
    }
    col
}

/// Colors for highlighting search matches inside rendered table cells.
#[derive(Clone, Copy, Debug)]
pub struct TableSearchHighlight<'a> {
    pub match_ranges: &'a [Range<usize>],
    pub active_ranges: &'a [Range<usize>],
    pub match_bg: &'a str,
    pub active_bg: &'a str,
    pub active_fg: &'a str,
}

/// Render a single table cell's inline Markdown content to safe Qt RichText HTML.
pub fn render_cell_html(
    source: &str,
    cell: &TableCell,
    spans: &DocumentSpans,
    link_color: &str,
) -> String {
    render_cell_html_with_links(source, cell, spans, link_color, &[])
}

pub fn render_cell_html_with_links(
    source: &str,
    cell: &TableCell,
    spans: &DocumentSpans,
    link_color: &str,
    links: &[(Range<usize>, String)],
) -> String {
    render_cell_html_with_search(source, cell, spans, link_color, links, None)
}

pub fn render_cell_html_with_search(
    source: &str,
    cell: &TableCell,
    spans: &DocumentSpans,
    link_color: &str,
    links: &[(Range<usize>, String)],
    search: Option<&TableSearchHighlight<'_>>,
) -> String {
    let range = &cell.content;
    if range.is_empty() {
        return String::new();
    }

    let len = range.len();
    let base = range.start;

    // Flags per byte offset within `range`.
    const BOLD: u8 = 1 << 0;
    const ITALIC: u8 = 1 << 1;
    const HIGHLIGHT: u8 = 1 << 2;
    const STRIKE: u8 = 1 << 3;
    const LINK: u8 = 1 << 4;
    const CODE: u8 = 1 << 5;
    const SEARCH_MATCH: u8 = 1 << 6;
    const ACTIVE_SEARCH: u8 = 1 << 7;

    let mut flags = vec![0u8; len];
    let mut hidden = vec![false; len];

    let mark_hidden = |hidden: &mut [bool], r: Range<usize>| {
        let s = r.start.max(range.start).min(range.end) - base;
        let e = r.end.max(range.start).min(range.end) - base;
        for b in &mut hidden[s..e] {
            *b = true;
        }
    };
    let mark_flag = |flags: &mut [u8], r: Range<usize>, bit: u8| {
        let s = r.start.max(range.start).min(range.end) - base;
        let e = r.end.max(range.start).min(range.end) - base;
        for f in &mut flags[s..e] {
            *f |= bit;
        }
    };

    // Inline code spans (backticks) inside this cell.
    for (full, inner) in find_code_spans(source, range.clone()) {
        mark_hidden(&mut hidden, full.start..inner.start);
        mark_hidden(&mut hidden, inner.end..full.end);
        mark_flag(&mut flags, inner, CODE);
    }

    for span in &spans.inlines {
        if span.source.end <= range.start || span.source.start >= range.end {
            continue;
        }
        let bit = match span.kind {
            InlineKind::Bold => BOLD,
            InlineKind::Italic => ITALIC,
            InlineKind::Highlight => HIGHLIGHT,
            InlineKind::Strikethrough => STRIKE,
            InlineKind::Link => continue,
        };
        if let Some([open, close]) = span.emphasis_markers() {
            mark_hidden(&mut hidden, open.clone());
            mark_hidden(&mut hidden, close.clone());
            mark_flag(&mut flags, open.end..close.start, bit);
        }
    }

    for link in &spans.links {
        if link.source.end <= range.start || link.source.start >= range.end {
            continue;
        }
        for marker in link.markers() {
            mark_hidden(&mut hidden, marker);
        }
        mark_flag(&mut flags, link.label.clone(), LINK);
    }

    if let Some(search) = search {
        for r in search.match_ranges {
            if r.end > range.start && r.start < range.end {
                mark_flag(&mut flags, r.clone(), SEARCH_MATCH);
            }
        }
        for r in search.active_ranges {
            if r.end > range.start && r.start < range.end {
                mark_flag(&mut flags, r.clone(), ACTIVE_SEARCH);
            }
        }
    }

    let text = &source[range.clone()];
    let mut out = String::with_capacity(len + 32);
    let mut i = 0;

    while i < len {
        if hidden[i] {
            let ch = text[i..].chars().next().unwrap();
            i += ch.len_utf8();
            continue;
        }

        // Handle `<br>`, `<br/>`, `<br />` outside code spans.
        if (flags[i] & CODE) == 0 {
            if let Some(br_len) = match_html_br(&text[i..]) {
                out.push_str("<br/>");
                i += br_len;
                continue;
            }
        }

        let current_flags = flags[i];
        let link = (current_flags & LINK != 0)
            .then(|| links.iter().find(|(range, _)| range.contains(&(base + i))))
            .flatten();
        let run_limit = link.map_or(len, |(range, _)| range.end - base);
        let mut run = String::new();
        while i < len && i < run_limit && !hidden[i] && flags[i] == current_flags {
            if (current_flags & CODE) == 0 && match_html_br(&text[i..]).is_some() {
                break;
            }
            // In GFM tables, `\|` is always unescaped to `|` (even inside code spans).
            if text[i..].starts_with(r"\|") && (i + 1 < len) && !hidden[i + 1] {
                run.push('|');
                i += 2;
                continue;
            }
            let ch = text[i..].chars().next().unwrap();
            push_html_escaped(&mut run, ch);
            i += ch.len_utf8();
        }

        if run.is_empty() {
            continue;
        }

        // Open tags in deterministic order.
        let search_span = if let Some(search) = search {
            if (current_flags & ACTIVE_SEARCH) != 0 {
                Some(format!(
                    r#"<span style="background-color: {}; color: {};">"#,
                    search.active_bg, search.active_fg
                ))
            } else if (current_flags & SEARCH_MATCH) != 0 {
                Some(format!(
                    r#"<span style="background-color: {};">"#,
                    search.match_bg
                ))
            } else {
                None
            }
        } else {
            None
        };
        if (current_flags & HIGHLIGHT) != 0 && search_span.is_none() {
            out.push_str(r#"<span style="background-color: rgba(255, 196, 32, 0.4);">"#);
        }
        if let Some((_, url)) = link {
            out.push_str(r#"<a href=""#);
            for ch in url.chars() {
                push_html_escaped(&mut out, ch);
            }
            out.push_str(&format!(r#"" style="color: {link_color};">"#));
        } else if (current_flags & LINK) != 0 {
            out.push_str(&format!(
                r#"<span style="color: {link_color}; text-decoration: underline;">"#
            ));
        }
        if (current_flags & CODE) != 0 {
            out.push_str(r#"<code style="background-color: rgba(128, 128, 128, 0.16);">"#);
        }
        if let Some(open_span) = &search_span {
            out.push_str(open_span);
        }
        if (current_flags & STRIKE) != 0 {
            out.push_str("<s>");
        }
        if (current_flags & BOLD) != 0 {
            out.push_str("<b>");
        }
        if (current_flags & ITALIC) != 0 {
            out.push_str("<i>");
        }

        out.push_str(&run);

        // Close tags in reverse order.
        if (current_flags & ITALIC) != 0 {
            out.push_str("</i>");
        }
        if (current_flags & BOLD) != 0 {
            out.push_str("</b>");
        }
        if (current_flags & STRIKE) != 0 {
            out.push_str("</s>");
        }
        if search_span.is_some() {
            out.push_str("</span>");
        }
        if (current_flags & CODE) != 0 {
            out.push_str("</code>");
        }
        if link.is_some() {
            out.push_str("</a>");
        } else if (current_flags & LINK) != 0 {
            out.push_str("</span>");
        }
        if (current_flags & HIGHLIGHT) != 0 && search_span.is_none() {
            out.push_str("</span>");
        }
    }

    out
}

fn find_code_spans(source: &str, range: Range<usize>) -> Vec<(Range<usize>, Range<usize>)> {
    let bytes = source.as_bytes();
    let mut result = Vec::new();
    let mut i = range.start;
    while i < range.end {
        if bytes[i] == b'\\' && i + 1 < range.end {
            i += 2;
            continue;
        }
        if bytes[i] == b'`' {
            let open_start = i;
            while i < range.end && bytes[i] == b'`' {
                i += 1;
            }
            let tick_len = i - open_start;
            let inner_start = i;
            let mut search = i;
            let mut found = None;
            while search < range.end {
                if bytes[search] == b'`' {
                    let close_start = search;
                    while search < range.end && bytes[search] == b'`' {
                        search += 1;
                    }
                    if search - close_start == tick_len {
                        found = Some((close_start, search));
                        break;
                    }
                } else {
                    search += 1;
                }
            }
            if let Some((close_start, close_end)) = found {
                let mut inner = inner_start..close_start;
                if inner.len() >= 2
                    && bytes[inner.start] == b' '
                    && bytes[inner.end - 1] == b' '
                    && bytes[inner.clone()].iter().any(|&b| b != b' ')
                {
                    inner = (inner.start + 1)..(inner.end - 1);
                }
                result.push((open_start..close_end, inner));
                i = close_end;
            }
        } else {
            i += 1;
        }
    }
    result
}

fn match_html_br(text: &str) -> Option<usize> {
    let bytes = text.as_bytes();
    if bytes.len() < 4 || bytes[0] != b'<' {
        return None;
    }
    if !bytes[1].eq_ignore_ascii_case(&b'b') || !bytes[2].eq_ignore_ascii_case(&b'r') {
        return None;
    }
    let mut i = 3;
    while i < bytes.len() && matches!(bytes[i], b' ' | b'\t') {
        i += 1;
    }
    if i < bytes.len() && bytes[i] == b'/' {
        i += 1;
    }
    if i < bytes.len() && bytes[i] == b'>' {
        Some(i + 1)
    } else {
        None
    }
}

fn push_html_escaped(out: &mut String, ch: char) {
    match ch {
        '&' => out.push_str("&amp;"),
        '<' => out.push_str("&lt;"),
        '>' => out.push_str("&gt;"),
        '"' => out.push_str("&quot;"),
        _ => out.push(ch),
    }
}

/// Convert raw Markdown table cell content into editable cell text
/// (`\|` -> `|`, `<br>` outside code spans -> `\n`).
pub fn unescape_cell_text(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    out.extend(unescaped_cell_chars(raw).map(|(_, ch)| ch));
    out
}

/// Iterate editable cell characters and the source byte offset immediately after each one.
pub fn unescaped_cell_chars(raw: &str) -> impl Iterator<Item = (usize, char)> + '_ {
    let code_spans = find_code_spans(raw, 0..raw.len());
    let mut offset = 0;
    std::iter::from_fn(move || {
        let rest = raw.get(offset..)?;
        if !code_spans.iter().any(|(full, _)| full.contains(&offset)) {
            if let Some(len) = match_html_br(rest) {
                offset += len;
                return Some((offset, '\n'));
            }
        }
        let (ch, len) = if rest.starts_with(r"\|") {
            ('|', 2)
        } else {
            let ch = rest.chars().next()?;
            (ch, ch.len_utf8())
        };
        offset += len;
        Some((offset, ch))
    })
}

/// Convert editable cell text back into safe GFM Markdown table cell content
/// (newlines -> `<br>`, unescaped `|` -> `\|`).
pub fn escape_cell_text(editable: &str) -> String {
    let mut out = String::with_capacity(editable.len());
    let bytes = editable.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'\r' {
            out.push_str("<br>");
            if bytes.get(i + 1) == Some(&b'\n') {
                i += 2;
            } else {
                i += 1;
            }
            continue;
        }
        if bytes[i] == b'\n' {
            out.push_str("<br>");
            i += 1;
            continue;
        }
        if bytes[i] == b'|' {
            let mut backslashes = 0;
            let mut j = i;
            while j > 0 && bytes[j - 1] == b'\\' {
                backslashes += 1;
                j -= 1;
            }
            if backslashes % 2 == 0 {
                out.push('\\');
            }
            out.push('|');
            i += 1;
            continue;
        }
        let ch = editable[i..].chars().next().unwrap();
        out.push(ch);
        i += ch.len_utf8();
    }
    out.trim_matches([' ', '\t']).to_string()
}

/// Return the visible plain text of a table cell (markers stripped, `<br>` as `\n`, `\|` as `|`)
/// for measuring compact column widths.
pub fn render_cell_plain_text(source: &str, cell: &TableCell, spans: &DocumentSpans) -> String {
    let range = &cell.content;
    if range.is_empty() {
        return String::new();
    }
    let len = range.len();
    let base = range.start;
    let mut hidden = vec![false; len];
    let mut in_code = vec![false; len];

    let mark_hidden = |hidden: &mut [bool], r: Range<usize>| {
        let s = r.start.max(range.start).min(range.end) - base;
        let e = r.end.max(range.start).min(range.end) - base;
        for b in &mut hidden[s..e] {
            *b = true;
        }
    };

    for (full, inner) in find_code_spans(source, range.clone()) {
        mark_hidden(&mut hidden, full.start..inner.start);
        mark_hidden(&mut hidden, inner.end..full.end);
        let s = inner.start.max(range.start).min(range.end) - base;
        let e = inner.end.max(range.start).min(range.end) - base;
        for c in &mut in_code[s..e] {
            *c = true;
        }
    }
    for span in &spans.inlines {
        if span.source.end <= range.start || span.source.start >= range.end {
            continue;
        }
        if let Some([open, close]) = span.emphasis_markers() {
            mark_hidden(&mut hidden, open);
            mark_hidden(&mut hidden, close);
        }
    }
    for link in &spans.links {
        if link.source.end <= range.start || link.source.start >= range.end {
            continue;
        }
        for marker in link.markers() {
            mark_hidden(&mut hidden, marker);
        }
    }

    let text = &source[range.clone()];
    let mut out = String::with_capacity(len);
    let mut i = 0;
    while i < len {
        if hidden[i] {
            let ch = text[i..].chars().next().unwrap();
            i += ch.len_utf8();
            continue;
        }
        if !in_code[i] {
            if let Some(br_len) = match_html_br(&text[i..]) {
                out.push('\n');
                i += br_len;
                continue;
            }
        }
        if text[i..].starts_with(r"\|") && (i + 1 < len) && !hidden[i + 1] {
            out.push('|');
            i += 2;
            continue;
        }
        let ch = text[i..].chars().next().unwrap();
        out.push(ch);
        i += ch.len_utf8();
    }
    out
}

/// Update the content of cell `(row, col)` (where `row == 0` is the header and `1..` are body rows)
/// in the table starting at `table_start`. Returns `None` if unchanged or invalid.
pub fn table_set_cell(
    source: &str,
    table_start: usize,
    row: usize,
    col: usize,
    editable_text: &str,
) -> Option<TextEdit> {
    let spans = crate::document_spans(source);
    let table = spans
        .tables
        .iter()
        .find(|t| t.source.start == table_start)?;
    if col >= table.column_count() {
        return None;
    }
    let target_row = if row == 0 {
        &table.header
    } else {
        table.rows.get(row - 1)?
    };
    let sanitized = escape_cell_text(editable_text);

    if let Some(cell) = target_row.cells.get(col) {
        if source[cell.content.clone()] == sanitized {
            return None;
        }
        let replacement = if sanitized.is_empty() {
            String::from("  ")
        } else {
            format!(" {sanitized} ")
        };
        let caret = cell.source.start + 1 + sanitized.len();
        return Some(TextEdit {
            range: cell.source.clone(),
            replacement,
            selection: caret..caret,
        });
    }

    // Short row: rebuild this row with enough cells up to the table's column count.
    let mut cells: Vec<String> = target_row
        .cells
        .iter()
        .map(|c| source[c.content.clone()].to_string())
        .collect();
    while cells.len() < table.column_count() {
        cells.push(String::new());
    }
    if cells[col] == sanitized {
        return None;
    }
    cells[col] = sanitized;
    let mut replacement = String::from("|");
    let mut caret = 0;
    for (idx, value) in cells.iter().enumerate() {
        replacement.push(' ');
        let start = replacement.len();
        replacement.push_str(value);
        if idx == col {
            caret = if value.is_empty() {
                start
            } else {
                replacement.len()
            };
        }
        replacement.push_str(" |");
    }
    let abs_caret = target_row.source.start + caret;
    Some(TextEdit {
        range: target_row.source.clone(),
        replacement,
        selection: abs_caret..abs_caret,
    })
}

/// Append a new empty column on the right side of the table starting at `table_start`.
/// Returns the edit and the index of the newly appended column.
pub fn table_append_column(source: &str, table_start: usize) -> Option<(TextEdit, usize)> {
    let spans = crate::document_spans(source);
    let table = spans
        .tables
        .iter()
        .find(|t| t.source.start == table_start)?;
    let new_col = table.column_count();
    let mut alignments = table.alignments.clone();
    alignments.push(TableAlignment::None);

    let mut grid = extract_grid(source, table);
    for row_cells in &mut grid {
        row_cells.push(String::new());
    }

    let nl = detect_line_ending(source);
    let (formatted, caret_range) = render_formatted_table(&grid, &alignments, nl, 0, new_col);
    let base = table.source.start;
    Some((
        TextEdit {
            range: table.source.clone(),
            replacement: formatted,
            selection: (base + caret_range.start)..(base + caret_range.end),
        },
        new_col,
    ))
}

/// Append a new empty body row to the bottom of the table starting at `table_start`.
/// Returns the edit and the row index (`1..`) of the new row.
pub fn table_append_row(source: &str, table_start: usize) -> Option<(TextEdit, usize)> {
    let spans = crate::document_spans(source);
    let table = spans
        .tables
        .iter()
        .find(|t| t.source.start == table_start)?;
    let new_row_idx = table.rows.len() + 1;
    Some((append_empty_row(source, table), new_row_idx))
}

/// Move column `from_col` to index `to_col` in the table starting at `table_start`.
pub fn table_move_column(
    source: &str,
    table_start: usize,
    from_col: usize,
    to_col: usize,
) -> Option<TextEdit> {
    let spans = crate::document_spans(source);
    let table = spans
        .tables
        .iter()
        .find(|t| t.source.start == table_start)?;
    let cols = table.column_count();
    if from_col >= cols || to_col >= cols || from_col == to_col {
        return None;
    }

    let mut alignments = table.alignments.clone();
    let moved_align = alignments.remove(from_col);
    alignments.insert(to_col, moved_align);

    let mut grid = extract_grid(source, table);
    for row_cells in &mut grid {
        let moved = row_cells.remove(from_col);
        row_cells.insert(to_col, moved);
    }

    let nl = detect_line_ending(source);
    let (formatted, caret_range) = render_formatted_table(&grid, &alignments, nl, 0, to_col);
    let base = table.source.start;
    Some(TextEdit {
        range: table.source.clone(),
        replacement: formatted,
        selection: (base + caret_range.end)..(base + caret_range.end),
    })
}

/// Determine whether pressing an arrow key at `byte_pos` in the main document should enter a table.
pub fn table_arrow_entry(
    source: &str,
    byte_pos: usize,
    direction: ArrowDirection,
) -> Option<TableEntry> {
    if byte_pos > source.len() || !source.is_char_boundary(byte_pos) {
        return None;
    }
    let spans = crate::document_spans(source);
    if spans.tables.is_empty() {
        return None;
    }

    let bytes = source.as_bytes();
    let cur_line_start = line_start_at(source, byte_pos);
    let cur_line_end = line_end_at(source, byte_pos);

    match direction {
        ArrowDirection::Down => {
            let next_start = next_line_start(bytes, cur_line_end)?;
            for (idx, table) in spans.tables.iter().enumerate() {
                if table.source.start == next_start {
                    return Some(TableEntry {
                        table_index: idx,
                        row: 0,
                        col: 0,
                        at_end: false,
                    });
                }
            }
            None
        }
        ArrowDirection::Right => {
            if byte_pos != cur_line_end {
                return None;
            }
            let next_start = next_line_start(bytes, cur_line_end)?;
            for (idx, table) in spans.tables.iter().enumerate() {
                if table.source.start == next_start {
                    return Some(TableEntry {
                        table_index: idx,
                        row: 0,
                        col: 0,
                        at_end: false,
                    });
                }
            }
            None
        }
        ArrowDirection::Up => {
            let prev_end = prev_line_end(bytes, cur_line_start)?;
            for (idx, table) in spans.tables.iter().enumerate() {
                if table.source.end == prev_end {
                    let last_row = table.rows.len();
                    return Some(TableEntry {
                        table_index: idx,
                        row: last_row,
                        col: 0,
                        at_end: false,
                    });
                }
            }
            None
        }
        ArrowDirection::Left => {
            if byte_pos != cur_line_start {
                return None;
            }
            let prev_end = prev_line_end(bytes, cur_line_start)?;
            for (idx, table) in spans.tables.iter().enumerate() {
                if table.source.end == prev_end {
                    let last_row = table.rows.len();
                    let last_col = table.column_count().saturating_sub(1);
                    return Some(TableEntry {
                        table_index: idx,
                        row: last_row,
                        col: last_col,
                        at_end: true,
                    });
                }
            }
            None
        }
    }
}

/// Byte offset on the line immediately before `table_start`, if one exists.
pub fn position_before_table(source: &str, table_start: usize) -> Option<usize> {
    if table_start > source.len() {
        return None;
    }
    prev_line_end(source.as_bytes(), table_start)
}

/// Byte offset at the start of the line immediately after `table_end`, if one exists.
pub fn position_after_table(source: &str, table_end: usize) -> Option<usize> {
    if table_end > source.len() {
        return None;
    }
    next_line_start(source.as_bytes(), table_end)
}

fn line_start_at(source: &str, pos: usize) -> usize {
    let bytes = source.as_bytes();
    let mut i = pos;
    while i > 0 {
        if matches!(bytes[i - 1], b'\n' | b'\r') {
            return i;
        }
        i -= 1;
    }
    0
}

fn line_end_at(source: &str, pos: usize) -> usize {
    let bytes = source.as_bytes();
    let mut i = pos;
    while i < bytes.len() {
        if matches!(bytes[i], b'\n' | b'\r') {
            return i;
        }
        i += 1;
    }
    bytes.len()
}

fn next_line_start(bytes: &[u8], line_end: usize) -> Option<usize> {
    match bytes.get(line_end) {
        Some(&b'\r') => Some(if bytes.get(line_end + 1) == Some(&b'\n') {
            line_end + 2
        } else {
            line_end + 1
        }),
        Some(&b'\n') => Some(line_end + 1),
        _ => None,
    }
}

fn prev_line_end(bytes: &[u8], line_start: usize) -> Option<usize> {
    if line_start == 0 {
        return None;
    }
    match bytes[line_start - 1] {
        b'\n' => Some(if line_start >= 2 && bytes[line_start - 2] == b'\r' {
            line_start - 2
        } else {
            line_start - 1
        }),
        b'\r' => Some(line_start - 1),
        _ => None,
    }
}

/// Insert a new GFM table at the current selection or caret.
pub fn insert_table(
    source: &str,
    selection: Range<usize>,
    columns: usize,
    body_rows: usize,
) -> Option<TextEdit> {
    if !valid_selection(source, &selection) || columns == 0 {
        return None;
    }

    let nl = detect_line_ending(source);
    let mut table = String::new();

    // Header row.
    table.push('|');
    let mut first_header_start = 0;
    let mut first_header_end = 0;
    for col in 0..columns {
        table.push(' ');
        let start = table.len();
        table.push_str(&format!("Column {}", col + 1));
        let end = table.len();
        if col == 0 {
            first_header_start = start;
            first_header_end = end;
        }
        table.push_str(" |");
    }

    // Delimiter row.
    table.push_str(nl);
    table.push('|');
    for _ in 0..columns {
        table.push_str(" --- |");
    }

    // Body rows.
    for _ in 0..body_rows {
        table.push_str(nl);
        table.push('|');
        for _ in 0..columns {
            table.push_str("  |");
        }
    }

    let before = &source[..selection.start];
    let after = &source[selection.end..];

    let prefix = if before.is_empty() || before.ends_with("\n\n") || before.ends_with("\r\n\r\n") {
        String::new()
    } else if before.ends_with('\n') || before.ends_with('\r') {
        nl.to_string()
    } else {
        format!("{nl}{nl}")
    };

    let suffix = if after.is_empty() || after.starts_with("\n\n") || after.starts_with("\r\n\r\n") {
        String::new()
    } else if after.starts_with('\n') || after.starts_with('\r') {
        nl.to_string()
    } else {
        format!("{nl}{nl}")
    };

    let replacement = format!("{prefix}{table}{suffix}");
    let sel_start = selection.start + prefix.len() + first_header_start;
    let sel_end = selection.start + prefix.len() + first_header_end;
    Some(TextEdit {
        range: selection,
        replacement,
        selection: sel_start..sel_end,
    })
}

/// Handle `Tab` / `Shift+Tab` inside a Markdown table.
/// Returns `None` if the selection is not inside a table.
pub fn table_tab(
    source: &str,
    selection: Range<usize>,
    backwards: bool,
) -> Option<TableNavigation> {
    if !valid_selection(source, &selection) {
        return None;
    }
    let spans = crate::document_spans(source);
    let table = spans.tables.iter().find(|t| t.is_active(&selection))?;
    let loc = table.location_at(source, selection.start)?;
    let cols = table.column_count();

    if backwards {
        let target = match loc {
            TableLocation::Header(0) => select_cell_range(&table.header, 0),
            TableLocation::Header(c) => select_cell_range(&table.header, c - 1),
            TableLocation::Delimiter(_) => select_cell_range(&table.header, cols - 1),
            TableLocation::Body { row: 0, col: 0 } => select_cell_range(&table.header, cols - 1),
            TableLocation::Body { row, col: 0 } => select_cell_range(&table.rows[row - 1], cols - 1),
            TableLocation::Body { row, col } => select_cell_range(&table.rows[row], col - 1),
        };
        return Some(TableNavigation::MoveSelection(target));
    }

    // Forward Tab.
    match loc {
        TableLocation::Header(c) if c + 1 < cols => Some(TableNavigation::MoveSelection(
            select_cell_range(&table.header, c + 1),
        )),
        TableLocation::Header(_) | TableLocation::Delimiter(_) => {
            if let Some(first_body) = table.rows.first() {
                Some(TableNavigation::MoveSelection(select_cell_range(
                    first_body, 0,
                )))
            } else {
                Some(TableNavigation::Edit(append_empty_row(source, table)))
            }
        }
        TableLocation::Body { row, col } if col + 1 < cols => {
            let target_row = &table.rows[row];
            if col + 1 < target_row.cells.len() {
                Some(TableNavigation::MoveSelection(select_cell_range(
                    target_row,
                    col + 1,
                )))
            } else {
                // Short row: pad missing cells up to col_count and place caret in next cell.
                Some(TableNavigation::Edit(pad_row_and_focus(
                    source,
                    target_row,
                    cols,
                    col + 1,
                )))
            }
        }
        TableLocation::Body { row, .. } if row + 1 < table.rows.len() => Some(
            TableNavigation::MoveSelection(select_cell_range(&table.rows[row + 1], 0)),
        ),
        TableLocation::Body { .. } => Some(TableNavigation::Edit(append_empty_row(source, table))),
    }
}

/// Handle `Enter` inside a Markdown table: inserts a new row below, or exits the table
/// when pressed on an empty trailing body row.
pub fn table_enter(source: &str, selection: Range<usize>) -> Option<TextEdit> {
    if !valid_selection(source, &selection)
        || (!selection.is_empty() && source[selection.clone()].contains('\n'))
    {
        return None;
    }
    let spans = crate::document_spans(source);
    let table = spans.tables.iter().find(|t| t.is_active(&selection))?;
    let loc = table.location_at(source, selection.start)?;
    let nl = detect_line_ending(source);

    // Pressing Enter on an empty last body row exits the table cleanly.
    if let TableLocation::Body { row, .. } = loc {
        if row + 1 == table.rows.len()
            && table.rows[row]
                .cells
                .iter()
                .all(|cell| cell.content.is_empty())
        {
            let row_range = &table.rows[row].source;
            return Some(TextEdit {
                range: row_range.clone(),
                replacement: String::new(),
                selection: row_range.start..row_range.start,
            });
        }
    }

    let insert_at = match loc {
        TableLocation::Header(_) | TableLocation::Delimiter(_) => table.delimiter.end,
        TableLocation::Body { row, .. } => table.rows[row].source.end,
    };
    let empty_row = build_empty_row(table.column_count());
    let replacement = format!("{nl}{empty_row}");
    let caret = insert_at + nl.len() + 2; // Inside `|  |` after `| `
    Some(TextEdit {
        range: insert_at..insert_at,
        replacement,
        selection: caret..caret,
    })
}

/// Insert `<br>` inside the current table cell (for `Shift+Enter`).
pub fn table_insert_line_break(source: &str, selection: Range<usize>) -> Option<TextEdit> {
    if !valid_selection(source, &selection) {
        return None;
    }
    let spans = crate::document_spans(source);
    let table = spans.tables.iter().find(|t| t.is_active(&selection))?;
    let loc = table.location_at(source, selection.start)?;
    if matches!(loc, TableLocation::Delimiter(_)) {
        return None;
    }
    let caret = selection.start + 4;
    Some(TextEdit {
        range: selection,
        replacement: "<br>".to_string(),
        selection: caret..caret,
    })
}

/// Add an empty row above or below the current row in a table.
pub fn table_add_row(
    source: &str,
    selection: Range<usize>,
    position: LineInsertPosition,
) -> Option<TextEdit> {
    if !valid_selection(source, &selection) {
        return None;
    }
    let spans = crate::document_spans(source);
    let table = spans.tables.iter().find(|t| t.is_active(&selection))?;
    let loc = table.location_at(source, selection.start)?;
    let nl = detect_line_ending(source);
    let empty_row = build_empty_row(table.column_count());

    match position {
        LineInsertPosition::Above => match loc {
            TableLocation::Header(_) | TableLocation::Delimiter(_) => None,
            TableLocation::Body { row, .. } => {
                let insert_at = table.rows[row].source.start;
                let replacement = format!("{empty_row}{nl}");
                let caret = insert_at + 2;
                Some(TextEdit {
                    range: insert_at..insert_at,
                    replacement,
                    selection: caret..caret,
                })
            }
        },
        LineInsertPosition::Below => {
            let insert_at = match loc {
                TableLocation::Header(_) | TableLocation::Delimiter(_) => table.delimiter.end,
                TableLocation::Body { row, .. } => table.rows[row].source.end,
            };
            let replacement = format!("{nl}{empty_row}");
            let caret = insert_at + nl.len() + 2;
            Some(TextEdit {
                range: insert_at..insert_at,
                replacement,
                selection: caret..caret,
            })
        }
    }
}

/// Delete the current body row of a table. Returns `None` on the header or delimiter row.
pub fn table_delete_row(source: &str, selection: Range<usize>) -> Option<TextEdit> {
    if !valid_selection(source, &selection) {
        return None;
    }
    let spans = crate::document_spans(source);
    let table = spans.tables.iter().find(|t| t.is_active(&selection))?;
    let TableLocation::Body { row, col } = table.location_at(source, selection.start)? else {
        return None;
    };

    let row_range = &table.rows[row].source;
    let prev_end = if row == 0 {
        table.delimiter.end
    } else {
        table.rows[row - 1].source.end
    };
    let remove_range = prev_end..row_range.end;

    let caret = if row + 1 < table.rows.len() {
        let next = &table.rows[row + 1];
        let old_pos = next.cell_edit_offset(col);
        old_pos - remove_range.len()
    } else if row > 0 {
        table.rows[row - 1].cell_edit_offset(col)
    } else {
        table.header.cell_edit_offset(col)
    };

    Some(TextEdit {
        range: remove_range,
        replacement: String::new(),
        selection: caret..caret,
    })
}

/// Delete the entire active table (and one adjacent line break if present).
pub fn delete_table(source: &str, selection: Range<usize>) -> Option<TextEdit> {
    if !valid_selection(source, &selection) {
        return None;
    }
    let spans = crate::document_spans(source);
    let table = spans.tables.iter().find(|t| t.is_active(&selection))?;
    let mut range = table.source.clone();
    let bytes = source.as_bytes();
    if bytes.get(range.end) == Some(&b'\r') && bytes.get(range.end + 1) == Some(&b'\n') {
        range.end += 2;
    } else if matches!(bytes.get(range.end), Some(&b'\n' | &b'\r')) {
        range.end += 1;
    } else if range.start >= 2 && &bytes[range.start - 2..range.start] == b"\r\n" {
        range.start -= 2;
    } else if range.start >= 1 && matches!(bytes[range.start - 1], b'\n' | b'\r') {
        range.start -= 1;
    }
    let caret = range.start;
    Some(TextEdit {
        range,
        replacement: String::new(),
        selection: caret..caret,
    })
}

/// Add a column to the left or right of the active column in a table.
pub fn table_add_column(
    source: &str,
    selection: Range<usize>,
    side: ColumnSide,
) -> Option<TextEdit> {
    if !valid_selection(source, &selection) {
        return None;
    }
    let spans = crate::document_spans(source);
    let table = spans.tables.iter().find(|t| t.is_active(&selection))?;
    let loc = table.location_at(source, selection.start)?;
    let (target_row_idx, current_col) = match loc {
        TableLocation::Header(c) => (0usize, c),
        TableLocation::Delimiter(c) => (0usize, c),
        TableLocation::Body { row, col } => (row + 1, col),
    };
    let insert_col = match side {
        ColumnSide::Left => current_col,
        ColumnSide::Right => current_col + 1,
    };

    let mut alignments = table.alignments.clone();
    alignments.insert(insert_col, TableAlignment::None);

    let mut grid = extract_grid(source, table);
    for (r_idx, row_cells) in grid.iter_mut().enumerate() {
        let new_val = if r_idx == 0 {
            format!("Column {}", insert_col + 1)
        } else {
            String::new()
        };
        row_cells.insert(insert_col, new_val);
    }

    let nl = detect_line_ending(source);
    let (formatted, caret_range) =
        render_formatted_table(&grid, &alignments, nl, target_row_idx, insert_col);
    let base = table.source.start;
    Some(TextEdit {
        range: table.source.clone(),
        replacement: formatted,
        selection: (base + caret_range.start)..(base + caret_range.end),
    })
}

/// Delete the active column from a table (requires at least 2 columns).
pub fn table_delete_column(source: &str, selection: Range<usize>) -> Option<TextEdit> {
    if !valid_selection(source, &selection) {
        return None;
    }
    let spans = crate::document_spans(source);
    let table = spans.tables.iter().find(|t| t.is_active(&selection))?;
    if table.column_count() <= 1 {
        return None;
    }
    let loc = table.location_at(source, selection.start)?;
    let (target_row_idx, col) = match loc {
        TableLocation::Header(c) => (0usize, c),
        TableLocation::Delimiter(c) => (0usize, c),
        TableLocation::Body { row, col } => (row + 1, col),
    };

    let mut alignments = table.alignments.clone();
    alignments.remove(col);

    let mut grid = extract_grid(source, table);
    for row_cells in &mut grid {
        if col < row_cells.len() {
            row_cells.remove(col);
        }
    }

    let next_col = col.min(alignments.len() - 1);
    let nl = detect_line_ending(source);
    let (formatted, caret_range) =
        render_formatted_table(&grid, &alignments, nl, target_row_idx, next_col);
    let base = table.source.start;
    Some(TextEdit {
        range: table.source.clone(),
        replacement: formatted,
        selection: (base + caret_range.end)..(base + caret_range.end),
    })
}

/// Set the alignment of the active column in a table.
pub fn table_set_alignment(
    source: &str,
    selection: Range<usize>,
    alignment: TableAlignment,
) -> Option<TextEdit> {
    if !valid_selection(source, &selection) {
        return None;
    }
    let spans = crate::document_spans(source);
    let table = spans.tables.iter().find(|t| t.is_active(&selection))?;
    let loc = table.location_at(source, selection.start)?;
    let (target_row_idx, col) = match loc {
        TableLocation::Header(c) => (0usize, c),
        TableLocation::Delimiter(c) => (0usize, c),
        TableLocation::Body { row, col } => (row + 1, col),
    };

    let mut alignments = table.alignments.clone();
    if alignments[col] == alignment {
        return None;
    }
    alignments[col] = alignment;

    let grid = extract_grid(source, table);
    let nl = detect_line_ending(source);
    let (formatted, caret_range) =
        render_formatted_table(&grid, &alignments, nl, target_row_idx, col);
    let base = table.source.start;
    Some(TextEdit {
        range: table.source.clone(),
        replacement: formatted,
        selection: (base + caret_range.end)..(base + caret_range.end),
    })
}

/// Pretty-format the active table with aligned pipes and padded columns.
pub fn format_table(source: &str, selection: Range<usize>) -> Option<TextEdit> {
    if !valid_selection(source, &selection) {
        return None;
    }
    let spans = crate::document_spans(source);
    let table = spans.tables.iter().find(|t| t.is_active(&selection))?;
    let loc = table.location_at(source, selection.start)?;
    let (target_row_idx, col) = match loc {
        TableLocation::Header(c) => (0usize, c),
        TableLocation::Delimiter(c) => (0usize, c),
        TableLocation::Body { row, col } => (row + 1, col),
    };

    let grid = extract_grid(source, table);
    let nl = detect_line_ending(source);
    let (formatted, caret_range) =
        render_formatted_table(&grid, &table.alignments, nl, target_row_idx, col);
    if formatted == source[table.source.clone()] {
        return None;
    }
    let base = table.source.start;
    Some(TextEdit {
        range: table.source.clone(),
        replacement: formatted,
        selection: (base + caret_range.end)..(base + caret_range.end),
    })
}

fn select_cell_range(row: &TableRow, col: usize) -> Range<usize> {
    if let Some(cell) = row.cells.get(col) {
        cell.content.clone()
    } else {
        let pos = row.append_cell_offset();
        pos..pos
    }
}

fn append_empty_row(source: &str, table: &TableSpan) -> TextEdit {
    let nl = detect_line_ending(source);
    let insert_at = table.source.end;
    let empty_row = build_empty_row(table.column_count());
    let replacement = format!("{nl}{empty_row}");
    let caret = insert_at + nl.len() + 2;
    TextEdit {
        range: insert_at..insert_at,
        replacement,
        selection: caret..caret,
    }
}

fn pad_row_and_focus(
    source: &str,
    row: &TableRow,
    col_count: usize,
    target_col: usize,
) -> TextEdit {
    let mut cells: Vec<String> = row
        .cells
        .iter()
        .map(|c| source[c.content.clone()].to_string())
        .collect();
    while cells.len() < col_count {
        cells.push(String::new());
    }
    let mut replacement = String::from("|");
    let mut caret = 0;
    for (idx, cell) in cells.iter().enumerate() {
        replacement.push(' ');
        let content_start = replacement.len();
        replacement.push_str(cell);
        let content_end = replacement.len();
        if idx == target_col {
            caret = if cell.is_empty() {
                content_start
            } else {
                content_end
            };
        }
        replacement.push_str(" |");
    }
    let abs_caret = row.source.start + caret;
    TextEdit {
        range: row.source.clone(),
        replacement,
        selection: abs_caret..abs_caret,
    }
}

fn build_empty_row(columns: usize) -> String {
    let mut row = String::with_capacity(1 + columns * 3);
    row.push('|');
    for _ in 0..columns {
        row.push_str("  |");
    }
    row
}

fn extract_grid(source: &str, table: &TableSpan) -> Vec<Vec<String>> {
    let cols = table.column_count();
    table
        .all_rows()
        .map(|row| {
            let mut values: Vec<String> = row
                .cells
                .iter()
                .map(|cell| source[cell.content.clone()].to_string())
                .collect();
            while values.len() < cols {
                values.push(String::new());
            }
            values
        })
        .collect()
}

fn render_formatted_table(
    grid: &[Vec<String>],
    alignments: &[TableAlignment],
    nl: &str,
    target_row: usize,
    target_col: usize,
) -> (String, Range<usize>) {
    let cols = alignments.len();
    let mut widths = vec![3usize; cols];
    for row in grid {
        for (c, cell) in row.iter().enumerate().take(cols) {
            widths[c] = widths[c].max(cell.chars().count());
        }
    }

    let mut out = String::new();
    let mut target_range = 0..0;

    for (r_idx, row) in grid.iter().enumerate() {
        if r_idx == 1 {
            // Emit delimiter row between header (0) and first body row (1).
            out.push_str(nl);
            push_delimiter_row(&mut out, alignments, &widths);
        }
        if r_idx > 0 {
            out.push_str(nl);
        }
        out.push('|');
        for (c_idx, cell) in row.iter().enumerate().take(cols) {
            out.push(' ');
            let content_len = cell.chars().count();
            let pad = widths[c_idx].saturating_sub(content_len);
            let (left_pad, right_pad) = match alignments[c_idx] {
                TableAlignment::Right => (pad, 0),
                TableAlignment::Center => (pad / 2, pad - pad / 2),
                TableAlignment::None | TableAlignment::Left => (0, pad),
            };
            for _ in 0..left_pad {
                out.push(' ');
            }
            let content_start = out.len();
            out.push_str(cell);
            let content_end = out.len();
            if r_idx == target_row && c_idx == target_col {
                target_range = content_start..content_end;
            }
            for _ in 0..right_pad {
                out.push(' ');
            }
            out.push_str(" |");
        }
    }

    if grid.len() == 1 {
        out.push_str(nl);
        push_delimiter_row(&mut out, alignments, &widths);
    }

    (out, target_range)
}

fn push_delimiter_row(out: &mut String, alignments: &[TableAlignment], widths: &[usize]) {
    out.push('|');
    for (&align, &width) in alignments.iter().zip(widths.iter()) {
        out.push(' ');
        let w = width.max(3);
        match align {
            TableAlignment::None => {
                for _ in 0..w {
                    out.push('-');
                }
            }
            TableAlignment::Left => {
                out.push(':');
                for _ in 0..(w - 1) {
                    out.push('-');
                }
            }
            TableAlignment::Right => {
                for _ in 0..(w - 1) {
                    out.push('-');
                }
                out.push(':');
            }
            TableAlignment::Center => {
                out.push(':');
                for _ in 0..(w.saturating_sub(2).max(1)) {
                    out.push('-');
                }
                out.push(':');
            }
        }
        out.push_str(" |");
    }
}

fn valid_selection(source: &str, selection: &Range<usize>) -> bool {
    selection.start <= selection.end
        && selection.end <= source.len()
        && source.is_char_boundary(selection.start)
        && source.is_char_boundary(selection.end)
}

fn detect_line_ending(source: &str) -> &'static str {
    let bytes = source.as_bytes();
    for (index, &byte) in bytes.iter().enumerate() {
        if byte == b'\r' {
            return if bytes.get(index + 1) == Some(&b'\n') {
                "\r\n"
            } else {
                "\r"
            };
        }
        if byte == b'\n' {
            return "\n";
        }
    }
    "\n"
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::document_spans;

    #[test]
    fn parses_gfm_table_alignments_rows_cells_and_escaped_pipes() {
        let source = "Intro\n\n| Name | Role | Notes |\n| :--- | :---: | ---: |\n| **Alice** | Eng | a \\| b |\n| Bob | Design |\n\nAfter";
        let spans = document_spans(source);
        assert_eq!(spans.tables.len(), 1);
        let table = &spans.tables[0];
        assert_eq!(
            table.alignments,
            [
                TableAlignment::Left,
                TableAlignment::Center,
                TableAlignment::Right
            ]
        );
        assert_eq!(
            table
                .header
                .cells
                .iter()
                .map(|c| &source[c.content.clone()])
                .collect::<Vec<_>>(),
            ["Name", "Role", "Notes"]
        );
        assert_eq!(table.rows.len(), 2);
        assert_eq!(
            table.rows[0]
                .cells
                .iter()
                .map(|c| &source[c.content.clone()])
                .collect::<Vec<_>>(),
            ["**Alice**", "Eng", r"a \| b"]
        );
        // Short row has 2 parsed cells.
        assert_eq!(
            table.rows[1]
                .cells
                .iter()
                .map(|c| &source[c.content.clone()])
                .collect::<Vec<_>>(),
            ["Bob", "Design"]
        );
        // Inline bold inside table cell is also parsed.
        assert_eq!(spans.inlines.len(), 1);
        assert_eq!(&source[spans.inlines[0].source.clone()], "**Alice**");
    }

    #[test]
    fn parses_tables_without_outer_pipes_and_header_only_tables() {
        let source = "A | B\n- | -\n1 | 2\n\n| Only |\n| --- |";
        let spans = document_spans(source);
        assert_eq!(spans.tables.len(), 2);
        assert_eq!(
            spans.tables[0]
                .header
                .cells
                .iter()
                .map(|c| &source[c.content.clone()])
                .collect::<Vec<_>>(),
            ["A", "B"]
        );
        assert_eq!(
            spans.tables[0].rows[0]
                .cells
                .iter()
                .map(|c| &source[c.content.clone()])
                .collect::<Vec<_>>(),
            ["1", "2"]
        );
        assert!(spans.tables[1].rows.is_empty());
        assert_eq!(
            &source[spans.tables[1].header.cells[0].content.clone()],
            "Only"
        );
    }

    #[test]
    fn ignores_table_like_text_inside_fenced_code_blocks() {
        let source = "```\n| A | B |\n| --- | --- |\n| 1 | 2 |\n```";
        assert!(document_spans(source).tables.is_empty());
    }

    #[test]
    fn renders_cell_html_with_inline_formatting_links_code_br_and_escaped_pipes() {
        let source = "| **Bold** *it* ==hi== ~~del~~ `a < b` [site](https://example.com) x\\|y<br>z & q |\n| --- |";
        let spans = document_spans(source);
        let cell = &spans.tables[0].header.cells[0];
        let html = render_cell_html(source, cell, &spans, "#1a73e8");
        assert_eq!(
            html,
            concat!(
                "<b>Bold</b> <i>it</i> ",
                r#"<span style="background-color: rgba(255, 196, 32, 0.4);">hi</span> "#,
                "<s>del</s> ",
                r#"<code style="background-color: rgba(128, 128, 128, 0.16);">a &lt; b</code> "#,
                r#"<span style="color: #1a73e8; text-decoration: underline;">site</span> "#,
                "x|y<br/>z &amp; q"
            )
        );
    }

    #[test]
    fn highlights_do_not_cross_table_cell_boundaries() {
        let source = "| ==unclosed | closed== |\n| --- | --- |";
        let spans = document_spans(source);
        assert!(spans.inlines.is_empty());
    }

    #[test]
    fn navigates_cells_with_tab_and_appends_row_at_end() {
        let source = "| A | B |\n| --- | --- |\n| 1 | 2 |";
        let a_start = source.find('A').unwrap();
        let b_start = source.find('B').unwrap();
        let one_start = source.find('1').unwrap();
        let two_start = source.find('2').unwrap();

        // Header col 0 -> col 1 (no text edit).
        assert_eq!(
            table_tab(source, a_start..a_start, false),
            Some(TableNavigation::MoveSelection(b_start..b_start + 1))
        );
        // Header col 1 -> body row 0 col 0 (skips delimiter row).
        assert_eq!(
            table_tab(source, b_start..b_start, false),
            Some(TableNavigation::MoveSelection(one_start..one_start + 1))
        );
        // Shift+Tab from body row 0 col 0 -> header col 1.
        assert_eq!(
            table_tab(source, one_start..one_start, true),
            Some(TableNavigation::MoveSelection(b_start..b_start + 1))
        );
        // Tab from last cell appends a new empty row.
        let Some(TableNavigation::Edit(edit)) = table_tab(source, two_start..two_start, false)
        else {
            panic!("expected edit");
        };
        assert_eq!(
            edit.apply(source),
            "| A | B |\n| --- | --- |\n| 1 | 2 |\n|  |  |"
        );
        assert_eq!(edit.selection, (source.len() + 3)..(source.len() + 3));
    }

    #[test]
    fn enter_adds_row_below_and_exits_on_empty_trailing_row() {
        let source = "| A | B |\n| --- | --- |\n| 1 | 2 |";
        let one = source.find('1').unwrap();
        let edit = table_enter(source, one..one).unwrap();
        let after = edit.apply(source);
        assert_eq!(after, "| A | B |\n| --- | --- |\n| 1 | 2 |\n|  |  |");

        // Pressing Enter again on the newly created empty last row exits the table.
        let exit = table_enter(&after, edit.selection).unwrap();
        assert_eq!(exit.apply(&after), "| A | B |\n| --- | --- |\n| 1 | 2 |\n");
        assert_eq!(exit.selection.start, "| A | B |\n| --- | --- |\n| 1 | 2 |\n".len());
    }

    #[test]
    fn inserts_table_and_handles_row_column_alignment_and_formatting() {
        let insert = insert_table("Hello", 5..5, 2, 1).unwrap();
        let doc = insert.apply("Hello");
        assert_eq!(
            doc,
            "Hello\n\n| Column 1 | Column 2 |\n| --- | --- |\n|  |  |"
        );
        assert_eq!(&doc[insert.selection.clone()], "Column 1");

        // Add column right of column 0.
        let add_col = table_add_column(&doc, insert.selection, ColumnSide::Right).unwrap();
        let doc = add_col.apply(&doc);
        assert_eq!(
            doc,
            "Hello\n\n| Column 1 | Column 2 | Column 2 |\n| -------- | -------- | -------- |\n|          |          |          |"
        );

        // Set center alignment on column 1.
        let align = table_set_alignment(&doc, add_col.selection, TableAlignment::Center).unwrap();
        let doc = align.apply(&doc);
        assert!(doc.contains("| :------: |"));

        // Delete column 1.
        let del_col = table_delete_column(&doc, align.selection).unwrap();
        let doc = del_col.apply(&doc);
        assert_eq!(
            doc,
            "Hello\n\n| Column 1 | Column 2 |\n| -------- | -------- |\n|          |          |"
        );

        // Add row below and delete it.
        let add_row = table_add_row(&doc, del_col.selection, LineInsertPosition::Below).unwrap();
        let doc2 = add_row.apply(&doc);
        assert_eq!(document_spans(&doc2).tables[0].rows.len(), 2);
        let del_row = table_delete_row(&doc2, add_row.selection).unwrap();
        assert_eq!(del_row.apply(&doc2), doc);
    }

    #[test]
    fn formats_unaligned_table_preserving_alignments_and_crlf() {
        let source = "| a | longer |\r\n| :--- | ---: |\r\n| 📝 | 42 |";
        let edit = format_table(source, 2..2).unwrap();
        assert_eq!(
            edit.apply(source),
            "| a   | longer |\r\n| :-- | -----: |\r\n| 📝   |     42 |"
        );
    }

    #[test]
    fn deletes_active_table_cleanly() {
        let source = "Before\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n\nAfter";
        let inside = source.find('A').unwrap();
        let edit = delete_table(source, inside..inside).unwrap();
        assert_eq!(edit.apply(source), "Before\n\n\nAfter");
        assert_eq!(edit.selection, 8..8);
    }

    #[test]
    fn sets_cell_text_escaping_pipes_and_newlines_and_round_trips() {
        let source = "| A | B |\n| --- | --- |\n| 1 | 2 |";
        let edit = table_set_cell(source, 0, 1, 0, "x | y\nz").unwrap();
        let updated = edit.apply(source);
        assert_eq!(updated, "| A | B |\n| --- | --- |\n| x \\| y<br>z | 2 |");
        assert_eq!(unescape_cell_text(r"x \| y<br>z"), "x | y\nz");
        assert_eq!(escape_cell_text("x | y\nz"), r"x \| y<br>z");
        // Setting identical text returns None (no dirty edit).
        assert_eq!(table_set_cell(&updated, 0, 1, 0, "x | y\nz"), None);
    }

    #[test]
    fn appends_columns_and_rows_and_reorders_columns() {
        let source = "| A | B | C |\n| --- | --- | --- |\n| 1 | 2 | 3 |";
        let (add_col, col_idx) = table_append_column(source, 0).unwrap();
        assert_eq!(col_idx, 3);
        let with_col = add_col.apply(source);
        assert_eq!(
            with_col,
            "| A   | B   | C   |     |\n| --- | --- | --- | --- |\n| 1   | 2   | 3   |     |"
        );

        let (add_row, row_idx) = table_append_row(&with_col, 0).unwrap();
        assert_eq!(row_idx, 2);
        let with_row = add_row.apply(&with_col);
        assert_eq!(document_spans(&with_row).tables[0].rows.len(), 2);

        // Move column 2 ("C") to column 0.
        let moved = table_move_column(source, 0, 2, 0).unwrap();
        assert_eq!(
            moved.apply(source),
            "| C   | A   | B   |\n| --- | --- | --- |\n| 3   | 1   | 2   |"
        );
        // Move column 0 ("A") to column 2.
        let moved_right = table_move_column(source, 0, 0, 2).unwrap();
        assert_eq!(
            moved_right.apply(source),
            "| B   | C   | A   |\n| --- | --- | --- |\n| 2   | 3   | 1   |"
        );
        // Moving to same column is a no-op.
        assert_eq!(table_move_column(source, 0, 1, 1), None);
    }

    #[test]
    fn detects_arrow_key_entry_into_tables_and_exit_positions() {
        let source = "Above\n| A | B |\n| --- | --- |\n| 1 | 2 |\n\nBelow";
        let table = &document_spans(source).tables[0];
        assert_eq!(
            table_arrow_entry(source, 2, ArrowDirection::Down),
            Some(TableEntry {
                table_index: 0,
                row: 0,
                col: 0,
                at_end: false
            })
        );
        assert_eq!(
            table_arrow_entry(source, 5, ArrowDirection::Right),
            Some(TableEntry {
                table_index: 0,
                row: 0,
                col: 0,
                at_end: false
            })
        );
        assert_eq!(table_arrow_entry(source, 2, ArrowDirection::Right), None);

        // Blank line immediately following the table.
        let blank_after = table.source.end + 1;
        assert_eq!(
            table_arrow_entry(source, blank_after, ArrowDirection::Up),
            Some(TableEntry {
                table_index: 0,
                row: 1,
                col: 0,
                at_end: false
            })
        );
        assert_eq!(
            table_arrow_entry(source, blank_after, ArrowDirection::Left),
            Some(TableEntry {
                table_index: 0,
                row: 1,
                col: 1,
                at_end: true
            })
        );
        assert_eq!(position_before_table(source, table.source.start), Some(5));
        assert_eq!(
            position_after_table(source, table.source.end),
            Some(blank_after)
        );
    }
}
