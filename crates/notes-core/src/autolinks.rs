use std::ops::Range;

/// Match GFM extended autolinks within a parser-confirmed run of prose.
pub(super) fn bare_links(
    source: &str,
    prose: Range<usize>,
) -> impl Iterator<Item = Range<usize>> + '_ {
    let mut cursor = prose.start;
    std::iter::from_fn(move || {
        while cursor < prose.end {
            let start = cursor;
            let remaining = &source[start..prose.end];
            cursor += remaining.chars().next().unwrap().len_utf8();
            let previous = source[..start].chars().next_back();
            if !previous.is_none_or(|ch| ch.is_whitespace() || matches!(ch, '*' | '_' | '~' | '('))
            {
                continue;
            }
            let end = web_url_len(remaining).or_else(|| {
                // An underscore can open emphasis, but inside a prose run it
                // is part of the email local name we have already checked.
                if previous == Some('_') && start > prose.start {
                    None
                } else {
                    email_link_len(remaining)
                }
            });
            if let Some(length) = end {
                cursor = start + length;
                return Some(start..cursor);
            }
        }
        None
    })
}

fn web_url_len(text: &str) -> Option<usize> {
    let host_and_path = text
        .strip_prefix("https://")
        .or_else(|| text.strip_prefix("http://"))
        .or_else(|| text.strip_prefix("www."))?;
    let end = host_and_path
        .find(|ch: char| ch.is_whitespace() || ch == '<')
        .unwrap_or(host_and_path.len());
    let candidate = trim_web_url(&host_and_path[..end]);
    let domain = candidate.split(|ch| !domain_char(ch)).next()?;
    let mut labels = domain.split('.').rev();
    let last = labels.next()?;
    let second = labels.next()?;
    if [last, second]
        .iter()
        .any(|label| label.is_empty() || label.contains('_'))
        || labels.any(str::is_empty)
    {
        return None;
    }
    Some(text.len() - host_and_path.len() + candidate.len())
}

fn trim_web_url(candidate: &str) -> &str {
    let mut trimmed = candidate.trim_end_matches(['?', '!', '.', ',', ':', '*', '_', '~']);
    if trimmed.ends_with(')') {
        let opens = trimmed.bytes().filter(|&byte| byte == b'(').count();
        let closes = trimmed.bytes().filter(|&byte| byte == b')').count();
        let trailing = trimmed.len() - trimmed.trim_end_matches(')').len();
        trimmed = &trimmed[..trimmed.len() - trailing.min(closes.saturating_sub(opens))];
    }
    if let Some(without_semicolon) = trimmed.strip_suffix(';') {
        if let Some((url, name)) = without_semicolon.rsplit_once('&') {
            if !name.is_empty() && name.bytes().all(|byte| byte.is_ascii_alphanumeric()) {
                return url;
            }
        }
    }
    trimmed
}

fn email_link_len(text: &str) -> Option<usize> {
    let address = text
        .strip_prefix("mailto:")
        .or_else(|| text.strip_prefix("xmpp:"))
        .unwrap_or(text);
    let local_end = address
        .find(|ch: char| !ch.is_ascii_alphanumeric() && !matches!(ch, '.' | '-' | '_' | '+'))?;
    let after_at = address.get(local_end..)?.strip_prefix('@')?;
    let domain_end = after_at
        .find(|ch| !domain_char(ch))
        .unwrap_or(after_at.len());
    let domain = after_at[..domain_end].trim_end_matches('.');
    if local_end == 0
        || !domain.ends_with(|ch: char| ch.is_ascii_alphanumeric())
        || !domain.contains('.')
        || domain.split('.').any(str::is_empty)
        || after_at[domain_end..].starts_with(['+', '@'])
    {
        return None;
    }

    let mut length = text.len() - after_at.len() + domain.len();
    if text.starts_with("xmpp:") {
        if let Some(resource) = text[length..].strip_prefix('/') {
            let end = resource
                .find(|ch: char| !ch.is_ascii_alphanumeric() && !matches!(ch, '@' | '.'))
                .unwrap_or(resource.len());
            if end > 0 {
                length += 1 + end;
            }
        }
    }
    Some(length)
}

fn domain_char(ch: char) -> bool {
    ch.is_ascii_alphanumeric() || matches!(ch, '.' | '-' | '_')
}
