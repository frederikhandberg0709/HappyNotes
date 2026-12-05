use std::cmp::Ordering;
use std::ops::Range;

/// A candidate file or open tab searchable via Open Quickly.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct QuickOpenCandidate {
    /// Stable identifier (typically the file URL).
    pub id: String,
    /// File name without its visible extension (e.g. `"Architecture"`).
    pub base_name: String,
    /// Visible extension including leading dot (e.g. `".md"`, `".canvas"`, or `""`).
    pub visible_extension: String,
    /// Workspace-relative parent directory (e.g. `"docs/design"`), empty at workspace root.
    pub relative_dir: String,
    /// Rank in recent files list (`Some(0)` is most recently opened).
    pub recent_rank: Option<usize>,
    /// Whether this item is currently open in a tab.
    pub is_open_tab: bool,
    /// Whether this item is the currently selected tab.
    pub is_active_tab: bool,
    /// File modification timestamp in milliseconds since UNIX epoch (0 if unavailable).
    pub modified_ms: u64,
}

/// A ranked Open Quickly search result with highlighted UTF-16 ranges for UI rendering.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct QuickOpenMatch {
    /// Index into the candidate slice passed to [`rank_quick_open`].
    pub candidate_index: usize,
    /// Ranking score (higher is better).
    pub score: i64,
    /// Non-overlapping, sorted UTF-16 code unit ranges matching in `base_name`.
    pub base_matches: Vec<Range<usize>>,
    /// Non-overlapping, sorted UTF-16 code unit ranges matching in `visible_extension`.
    pub extension_matches: Vec<Range<usize>>,
    /// Non-overlapping, sorted UTF-16 code unit ranges matching in `relative_dir`.
    pub dir_matches: Vec<Range<usize>>,
}

/// Full result of an Open Quickly query, including total matching count before truncation.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct QuickOpenSearchResult {
    /// Top ranked matches, truncated to the requested `limit`.
    pub matches: Vec<QuickOpenMatch>,
    /// Total number of candidates matching the query before truncation.
    pub total_matches: usize,
}

/// Rank and filter `candidates` against `query`, returning up to `limit` best matches.
///
/// When `query` is empty/whitespace, candidates are ordered by recency (demoting the currently
/// active tab below other recent/open tabs so quick switching jumps to the previous note first),
/// followed by open tabs and workspace files.
pub fn rank_quick_open(
    candidates: &[QuickOpenCandidate],
    query: &str,
    limit: usize,
) -> Vec<QuickOpenMatch> {
    search_quick_open(candidates, query, limit).matches
}

/// Rank and filter `candidates` against `query`, returning top `limit` matches and total count.
pub fn search_quick_open(
    candidates: &[QuickOpenCandidate],
    query: &str,
    limit: usize,
) -> QuickOpenSearchResult {
    if candidates.is_empty() || limit == 0 {
        return QuickOpenSearchResult::default();
    }

    let trimmed = query.trim();
    if trimmed.is_empty() {
        let total_matches = candidates.len();
        let mut indices: Vec<usize> = (0..candidates.len()).collect();
        indices.sort_by(|&a, &b| compare_empty_query(&candidates[a], &candidates[b]));
        indices.truncate(limit);
        let matches = indices
            .into_iter()
            .map(|candidate_index| QuickOpenMatch {
                candidate_index,
                score: 0,
                base_matches: Vec::new(),
                extension_matches: Vec::new(),
                dir_matches: Vec::new(),
            })
            .collect();
        return QuickOpenSearchResult {
            matches,
            total_matches,
        };
    }

    let tokens: Vec<Vec<char>> = trimmed
        .split_whitespace()
        .map(|token| token.chars().collect())
        .filter(|chars: &Vec<char>| !chars.is_empty())
        .collect();
    if tokens.is_empty() {
        return search_quick_open(candidates, "", limit);
    }

    let token_lowers: Vec<Vec<char>> = tokens
        .iter()
        .map(|chars| chars.iter().map(|&c| lowercase_char(c)).collect())
        .collect();

    let mut matches: Vec<QuickOpenMatch> = Vec::new();

    for (candidate_index, candidate) in candidates.iter().enumerate() {
        if let Some(matched) = score_candidate(candidate_index, candidate, &tokens, &token_lowers) {
            matches.push(matched);
        }
    }

    let total_matches = matches.len();
    matches.sort_by(|a, b| {
        b.score.cmp(&a.score).then_with(|| {
            compare_tiebreak(
                &candidates[a.candidate_index],
                &candidates[b.candidate_index],
            )
        })
    });
    matches.truncate(limit);
    QuickOpenSearchResult {
        matches,
        total_matches,
    }
}

fn empty_query_group(candidate: &QuickOpenCandidate) -> u8 {
    if candidate.is_active_tab {
        2
    } else if candidate.recent_rank.is_some() {
        0
    } else if candidate.is_open_tab {
        1
    } else {
        3
    }
}

fn compare_empty_query(a: &QuickOpenCandidate, b: &QuickOpenCandidate) -> Ordering {
    empty_query_group(a)
        .cmp(&empty_query_group(b))
        .then_with(|| match (a.recent_rank, b.recent_rank) {
            (Some(ra), Some(rb)) => ra.cmp(&rb),
            (Some(_), None) => Ordering::Less,
            (None, Some(_)) => Ordering::Greater,
            (None, None) => Ordering::Equal,
        })
        .then_with(|| b.modified_ms.cmp(&a.modified_ms))
        .then_with(|| compare_names(a, b))
}

fn compare_tiebreak(a: &QuickOpenCandidate, b: &QuickOpenCandidate) -> Ordering {
    b.is_open_tab
        .cmp(&a.is_open_tab)
        .then_with(|| match (a.recent_rank, b.recent_rank) {
            (Some(ra), Some(rb)) => ra.cmp(&rb),
            (Some(_), None) => Ordering::Less,
            (None, Some(_)) => Ordering::Greater,
            (None, None) => Ordering::Equal,
        })
        .then_with(|| b.modified_ms.cmp(&a.modified_ms))
        .then_with(|| compare_names(a, b))
}

fn compare_names(a: &QuickOpenCandidate, b: &QuickOpenCandidate) -> Ordering {
    a.base_name
        .to_lowercase()
        .cmp(&b.base_name.to_lowercase())
        .then_with(|| {
            a.visible_extension
                .to_lowercase()
                .cmp(&b.visible_extension.to_lowercase())
        })
        .then_with(|| {
            a.relative_dir
                .to_lowercase()
                .cmp(&b.relative_dir.to_lowercase())
        })
        .then_with(|| a.id.cmp(&b.id))
}

fn lowercase_char(ch: char) -> char {
    ch.to_lowercase().next().unwrap_or(ch)
}

fn is_path_separator(ch: char) -> bool {
    ch == '/' || ch == '\\'
}

fn is_word_separator(ch: char) -> bool {
    matches!(ch, '-' | '_' | ' ' | '.' | '(' | ')' | '[' | ']')
}

fn boundary_bonus(chars: &[char], idx: usize) -> i64 {
    if idx == 0 {
        return 24;
    }
    let prev = chars[idx - 1];
    let curr = chars[idx];
    if is_path_separator(prev) {
        22
    } else if is_word_separator(prev) {
        18
    } else if prev.is_lowercase() && curr.is_uppercase() {
        16
    } else if !prev.is_ascii_digit() && curr.is_ascii_digit() {
        10
    } else {
        0
    }
}

/// Fast linear pre-check to reject non-matching candidates before running DP.
fn is_subsequence(needle_lower: &[char], hay_lower: &[char]) -> bool {
    if needle_lower.is_empty() {
        return true;
    }
    if needle_lower.len() > hay_lower.len() {
        return false;
    }
    let mut ni = 0;
    for &hc in hay_lower {
        if hc == needle_lower[ni] {
            ni += 1;
            if ni == needle_lower.len() {
                return true;
            }
        }
    }
    false
}

struct TokenMatch {
    score: i64,
    positions: Vec<usize>,
}

/// Optimal subsequence fuzzy match using dynamic programming.
/// Prefers word/path boundaries, camelCase transitions, contiguous runs, and minimal gaps.
fn fuzzy_match_token(
    needle: &[char],
    needle_lower: &[char],
    hay: &[char],
    hay_lower: &[char],
) -> Option<TokenMatch> {
    let m = needle.len();
    let n = hay.len();
    if m == 0 {
        return Some(TokenMatch {
            score: 0,
            positions: Vec::new(),
        });
    }
    if m > n || !is_subsequence(needle_lower, hay_lower) {
        return None;
    }

    // Safety fallback for unusually long paths/queries to keep DP bounded.
    if m * n > 32_768 {
        return greedy_fallback_match(needle, needle_lower, hay, hay_lower);
    }

    const NEG_INF: i64 = i64::MIN / 4;

    // `diag[i][j]` = best score ending with `needle[i]` matched at `hay[j]`.
    // `best[i][j]` = best score matching `needle[0..=i]` within `hay[0..=j]`.
    let mut diag = vec![NEG_INF; m * n];
    let mut best = vec![NEG_INF; m * n];
    let mut prev_pos = vec![usize::MAX; m * n];
    let mut best_pos = vec![usize::MAX; m * n];

    let boundaries: Vec<i64> = (0..n).map(|j| boundary_bonus(hay, j)).collect();

    // Row 0: matching needle[0] at hay[j].
    for j in 0..n {
        if hay_lower[j] == needle_lower[0] {
            let case_bonus = if hay[j] == needle[0] { 2 } else { 0 };
            let lead_penalty = (j as i64).min(16);
            diag[j] = 16 + boundaries[j] + case_bonus - lead_penalty;
        }
        if j == 0 {
            best[0] = diag[0];
            best_pos[0] = if diag[0] > NEG_INF / 2 { 0 } else { usize::MAX };
        } else if diag[j] >= best[j - 1] && diag[j] > NEG_INF / 2 {
            best[j] = diag[j];
            best_pos[j] = j;
        } else {
            best[j] = best[j - 1];
            best_pos[j] = best_pos[j - 1];
        }
    }

    // Rows 1..m.
    for i in 1..m {
        let row = i * n;
        let prev_row = (i - 1) * n;
        for j in i..n {
            if hay_lower[j] == needle_lower[i] {
                let case_bonus = if hay[j] == needle[i] { 2 } else { 0 };
                let char_score = 16 + boundaries[j] + case_bonus;

                // Option 1: consecutive match directly after `hay[j - 1]`.
                let mut best_for_cell = NEG_INF;
                let mut chosen_prev = usize::MAX;
                let consec_prev = diag[prev_row + (j - 1)];
                if consec_prev > NEG_INF / 2 {
                    let consec_score = consec_prev + char_score + 14;
                    best_for_cell = consec_score;
                    chosen_prev = j - 1;
                }

                // Option 2: match with a gap from the best match of `needle[i - 1]` in `0..j`.
                let gap_prev_idx = best_pos[prev_row + (j - 1)];
                if gap_prev_idx != usize::MAX && gap_prev_idx < j - 1 {
                    let gap_prev_score = best[prev_row + (j - 1)];
                    let skipped = (j - 1 - gap_prev_idx) as i64;
                    let gap_penalty = 3 + (skipped - 1).min(24);
                    let gap_score = gap_prev_score + char_score - gap_penalty;
                    if gap_score > best_for_cell {
                        best_for_cell = gap_score;
                        chosen_prev = gap_prev_idx;
                    }
                }

                diag[row + j] = best_for_cell;
                prev_pos[row + j] = chosen_prev;
            }

            if j == i {
                best[row + j] = diag[row + j];
                best_pos[row + j] = if diag[row + j] > NEG_INF / 2 {
                    j
                } else {
                    usize::MAX
                };
            } else if diag[row + j] >= best[row + j - 1] && diag[row + j] > NEG_INF / 2 {
                best[row + j] = diag[row + j];
                best_pos[row + j] = j;
            } else {
                best[row + j] = best[row + j - 1];
                best_pos[row + j] = best_pos[row + j - 1];
            }
        }
    }

    let last_row = (m - 1) * n;
    let end_j = best_pos[last_row + (n - 1)];
    if end_j == usize::MAX {
        return None;
    }
    let score = best[last_row + (n - 1)];
    if score <= NEG_INF / 2 {
        return None;
    }

    let mut positions = vec![0usize; m];
    let mut cur_j = end_j;
    for i in (0..m).rev() {
        positions[i] = cur_j;
        if i > 0 {
            cur_j = prev_pos[i * n + cur_j];
            if cur_j == usize::MAX {
                return None;
            }
        }
    }

    Some(TokenMatch { score, positions })
}

fn greedy_fallback_match(
    needle: &[char],
    needle_lower: &[char],
    hay: &[char],
    hay_lower: &[char],
) -> Option<TokenMatch> {
    let mut positions = Vec::with_capacity(needle.len());
    let mut score = 0i64;
    let mut ni = 0;
    let mut prev_match: Option<usize> = None;

    for (j, &hc) in hay_lower.iter().enumerate() {
        if hc == needle_lower[ni] {
            score += 16 + boundary_bonus(hay, j);
            if hay[j] == needle[ni] {
                score += 2;
            }
            if let Some(prev) = prev_match {
                if j == prev + 1 {
                    score += 14;
                } else {
                    score -= 3 + ((j - prev - 2) as i64).min(24);
                }
            }
            prev_match = Some(j);
            positions.push(j);
            ni += 1;
            if ni == needle.len() {
                return Some(TokenMatch { score, positions });
            }
        }
    }
    None
}

fn is_contiguous(positions: &[usize]) -> bool {
    positions.windows(2).all(|w| w[1] == w[0] + 1)
}

fn score_candidate(
    candidate_index: usize,
    candidate: &QuickOpenCandidate,
    tokens: &[Vec<char>],
    token_lowers: &[Vec<char>],
) -> Option<QuickOpenMatch> {
    let base_chars: Vec<char> = candidate.base_name.chars().collect();
    let ext_chars: Vec<char> = candidate.visible_extension.chars().collect();
    let dir_chars: Vec<char> = candidate.relative_dir.chars().collect();

    let base_len = base_chars.len();
    let ext_len = ext_chars.len();
    let dir_len = dir_chars.len();

    let mut name_chars = Vec::with_capacity(base_len + ext_len);
    name_chars.extend_from_slice(&base_chars);
    name_chars.extend_from_slice(&ext_chars);
    let name_lower: Vec<char> = name_chars.iter().map(|&c| lowercase_char(c)).collect();

    let has_dir = dir_len > 0;
    let mut full_chars = Vec::with_capacity(if has_dir {
        dir_len + 1 + name_chars.len()
    } else {
        name_chars.len()
    });
    if has_dir {
        full_chars.extend_from_slice(&dir_chars);
        full_chars.push('/');
    }
    let name_offset_in_full = full_chars.len();
    full_chars.extend_from_slice(&name_chars);
    let full_lower: Vec<char> = full_chars.iter().map(|&c| lowercase_char(c)).collect();

    let mut base_mask = vec![false; base_len];
    let mut ext_mask = vec![false; ext_len];
    let mut dir_mask = vec![false; dir_len];

    let mut total_score = 0i64;

    for (token, token_lower) in tokens.iter().zip(token_lowers.iter()) {
        let has_sep = token.iter().any(|&c| is_path_separator(c));

        let name_hit = if has_sep {
            None
        } else {
            fuzzy_match_token(token, token_lower, &name_chars, &name_lower).map(|mut m| {
                // Prefer filename matches over directory-only matches.
                m.score += 40;
                if is_contiguous(&m.positions) {
                    if m.positions.first() == Some(&0) {
                        if m.positions.len() == base_len {
                            m.score += 120;
                        } else if m.positions.len() == name_chars.len() {
                            m.score += 100;
                        } else if *m.positions.last().unwrap_or(&0) < base_len {
                            m.score += 55;
                        } else {
                            m.score += 45;
                        }
                    } else if *m.positions.last().unwrap_or(&0) < base_len {
                        m.score += 18;
                    }
                }
                m
            })
        };

        let full_hit = if has_dir || has_sep {
            fuzzy_match_token(token, token_lower, &full_chars, &full_lower).map(|mut m| {
                // Small bonus if all matched characters still fall inside the filename.
                if m.positions.iter().all(|&p| p >= name_offset_in_full) {
                    m.score += 36;
                }
                m
            })
        } else {
            None
        };

        match (name_hit, full_hit) {
            (Some(nh), Some(fh)) => {
                if nh.score >= fh.score {
                    total_score += nh.score;
                    mark_name_positions(&nh.positions, base_len, &mut base_mask, &mut ext_mask);
                } else {
                    total_score += fh.score;
                    mark_full_positions(
                        &fh.positions,
                        dir_len,
                        name_offset_in_full,
                        base_len,
                        &mut dir_mask,
                        &mut base_mask,
                        &mut ext_mask,
                    );
                }
            }
            (Some(nh), None) => {
                total_score += nh.score;
                mark_name_positions(&nh.positions, base_len, &mut base_mask, &mut ext_mask);
            }
            (None, Some(fh)) => {
                total_score += fh.score;
                mark_full_positions(
                    &fh.positions,
                    dir_len,
                    name_offset_in_full,
                    base_len,
                    &mut dir_mask,
                    &mut base_mask,
                    &mut ext_mask,
                );
            }
            (None, None) => return None,
        }
    }

    // Subtle contextual tie-breakers: shorter filenames, shallower paths, open tabs, recency.
    total_score -= ((name_chars.len() as i64) / 4).min(20);
    if has_dir {
        let depth = dir_chars.iter().filter(|&&c| is_path_separator(c)).count() as i64 + 1;
        total_score -= depth * 3;
    }
    if candidate.is_open_tab {
        total_score += 18;
    }
    if let Some(rank) = candidate.recent_rank {
        total_score += (20i64 - (rank.min(19) as i64)).max(1);
    }

    Some(QuickOpenMatch {
        candidate_index,
        score: total_score,
        base_matches: char_mask_to_utf16_ranges(&base_chars, &base_mask),
        extension_matches: char_mask_to_utf16_ranges(&ext_chars, &ext_mask),
        dir_matches: char_mask_to_utf16_ranges(&dir_chars, &dir_mask),
    })
}

fn mark_name_positions(
    positions: &[usize],
    base_len: usize,
    base_mask: &mut [bool],
    ext_mask: &mut [bool],
) {
    for &pos in positions {
        if pos < base_len {
            base_mask[pos] = true;
        } else if let Some(slot) = ext_mask.get_mut(pos - base_len) {
            *slot = true;
        }
    }
}

fn mark_full_positions(
    positions: &[usize],
    dir_len: usize,
    name_offset: usize,
    base_len: usize,
    dir_mask: &mut [bool],
    base_mask: &mut [bool],
    ext_mask: &mut [bool],
) {
    for &pos in positions {
        if pos < dir_len {
            dir_mask[pos] = true;
        } else if pos >= name_offset {
            let name_pos = pos - name_offset;
            if name_pos < base_len {
                base_mask[name_pos] = true;
            } else if let Some(slot) = ext_mask.get_mut(name_pos - base_len) {
                *slot = true;
            }
        }
    }
}

fn char_mask_to_utf16_ranges(chars: &[char], mask: &[bool]) -> Vec<Range<usize>> {
    let mut ranges = Vec::new();
    let mut utf16_pos = 0usize;
    let mut current_start: Option<usize> = None;

    for (&ch, &matched) in chars.iter().zip(mask.iter()) {
        let len16 = ch.len_utf16();
        if matched {
            if current_start.is_none() {
                current_start = Some(utf16_pos);
            }
        } else if let Some(start) = current_start.take() {
            ranges.push(start..utf16_pos);
        }
        utf16_pos += len16;
    }
    if let Some(start) = current_start {
        ranges.push(start..utf16_pos);
    }
    ranges
}

#[cfg(test)]
mod tests {
    use super::*;

    fn make_candidate(
        id: &str,
        base_name: &str,
        ext: &str,
        dir: &str,
        recent_rank: Option<usize>,
        is_open_tab: bool,
        is_active_tab: bool,
        modified_ms: u64,
    ) -> QuickOpenCandidate {
        QuickOpenCandidate {
            id: id.into(),
            base_name: base_name.into(),
            visible_extension: ext.into(),
            relative_dir: dir.into(),
            recent_rank,
            is_open_tab,
            is_active_tab,
            modified_ms,
        }
    }

    #[test]
    fn empty_query_orders_recents_before_open_tabs_active_tab_and_workspace_files() {
        let candidates = vec![
            make_candidate("1", "ActiveNote", ".md", "", Some(0), true, true, 500),
            make_candidate("2", "RecentOld", ".md", "", Some(2), false, false, 100),
            make_candidate("3", "RecentPrev", ".md", "", Some(1), true, false, 200),
            make_candidate("4", "OpenOnly", ".md", "", None, true, false, 300),
            make_candidate("5", "WorkspaceNew", ".md", "", None, false, false, 900),
            make_candidate("6", "WorkspaceOld", ".md", "", None, false, false, 50),
        ];

        let ranked = rank_quick_open(&candidates, "", 10);
        let ids: Vec<&str> = ranked
            .iter()
            .map(|m| candidates[m.candidate_index].id.as_str())
            .collect();

        assert_eq!(ids, vec!["3", "2", "4", "1", "5", "6"]);
    }

    #[test]
    fn prefers_exact_and_prefix_filename_matches_over_scattered_or_dir_matches() {
        let candidates = vec![
            make_candidate("dir", "Overview", ".md", "notes/meeting", None, false, false, 0),
            make_candidate("scattered", "My_E_T_Plan", ".md", "", None, false, false, 0),
            make_candidate("prefix", "Meeting Notes", ".md", "work", None, false, false, 0),
            make_candidate("exact", "meeting", ".md", "archive", None, false, false, 0),
        ];

        let ranked = rank_quick_open(&candidates, "meeting", 10);
        let ids: Vec<&str> = ranked
            .iter()
            .map(|m| candidates[m.candidate_index].id.as_str())
            .collect();

        assert_eq!(ids, vec!["exact", "prefix", "dir"]);
        assert_eq!(ranked[0].base_matches, vec![0..7]);
        assert_eq!(ranked[1].base_matches, vec![0..7]);
        assert_eq!(ranked[2].dir_matches, vec![6..13]);
    }

    #[test]
    fn supports_multi_token_and_path_queries_with_highlight_ranges() {
        let candidates = vec![
            make_candidate(
                "target",
                "Architecture",
                ".md",
                "docs/design",
                None,
                false,
                false,
                0,
            ),
            make_candidate(
                "other",
                "Architecture",
                ".md",
                "archive/old",
                None,
                false,
                false,
                0,
            ),
            make_candidate(
                "miss",
                "Readme",
                ".md",
                "docs/design",
                None,
                false,
                false,
                0,
            ),
        ];

        let ranked = rank_quick_open(&candidates, "design arch", 10);
        assert_eq!(ranked.len(), 1);
        assert_eq!(candidates[ranked[0].candidate_index].id, "target");
        assert_eq!(ranked[0].dir_matches, vec![5..11]);
        assert_eq!(ranked[0].base_matches, vec![0..4]);

        let slash = rank_quick_open(&candidates, "docs/arch", 10);
        assert_eq!(slash.len(), 1);
        assert_eq!(candidates[slash[0].candidate_index].id, "target");
        assert_eq!(slash[0].dir_matches, vec![0..4]);
        assert_eq!(slash[0].base_matches, vec![0..4]);
    }

    #[test]
    fn optimal_dp_prefers_word_and_camel_case_boundaries() {
        let candidates = vec![make_candidate(
            "1",
            "QuickOpenOverlay",
            ".qml",
            "",
            None,
            false,
            false,
            0,
        )];

        let ranked = rank_quick_open(&candidates, "qoo", 5);
        assert_eq!(ranked.len(), 1);
        // Should highlight 'Q' (0), 'O' (5), 'O' (9) rather than lowercase 'o'.
        assert_eq!(ranked[0].base_matches, vec![0..1, 5..6, 9..10]);
    }

    #[test]
    fn utf16_match_ranges_account_for_surrogate_pairs() {
        // Rocket emoji 🚀 takes 2 UTF-16 code units.
        let candidates = vec![make_candidate(
            "1",
            "🚀 Launch Plan",
            ".md",
            "",
            None,
            false,
            false,
            0,
        )];

        let ranked = rank_quick_open(&candidates, "launch", 5);
        assert_eq!(ranked.len(), 1);
        // "🚀 " is 2 + 1 = 3 UTF-16 code units, so "Launch" is 3..9.
        assert_eq!(ranked[0].base_matches, vec![3..9]);
    }
}
