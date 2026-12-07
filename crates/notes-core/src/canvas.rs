use std::collections::HashSet;

use chrono::{SecondsFormat, Utc};
use serde::{Deserialize, Serialize};
use serde_json::{json, Map, Value};
use uuid::Uuid;

const SCHEMA_VERSION: u32 = 1;
const HISTORY_LIMIT: usize = 50;

#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Serialize)]
pub struct Position {
    pub x: f64,
    pub y: f64,
}

#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Serialize)]
pub struct Size {
    pub width: f64,
    pub height: f64,
}

pub const MIN_MARKDOWN_CARD_SIZE: Size = Size {
    width: 160.0,
    height: 120.0,
};

pub const MIN_WEB_CARD_SIZE: Size = Size {
    width: 200.0,
    height: 150.0,
};

pub const WEB_MAGNIFICATION_MIN: f64 = 0.25;
pub const WEB_MAGNIFICATION_MAX: f64 = 5.0;

// Early AppKit versions used CoreGraphics' two-element array encoding.
#[derive(Deserialize)]
#[serde(untagged)]
enum AppKitGeometry<T> {
    Named(T),
    Pair([f64; 2]),
}

fn decode_position<'de, D: serde::Deserializer<'de>>(decoder: D) -> Result<Position, D::Error> {
    Ok(match AppKitGeometry::deserialize(decoder)? {
        AppKitGeometry::Named(position) => position,
        AppKitGeometry::Pair([x, y]) => Position { x, y },
    })
}

fn decode_size<'de, D: serde::Deserializer<'de>>(decoder: D) -> Result<Size, D::Error> {
    Ok(match AppKitGeometry::deserialize(decoder)? {
        AppKitGeometry::Named(size) => size,
        AppKitGeometry::Pair([width, height]) => Size { width, height },
    })
}

#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Card {
    pub id: Uuid,
    #[serde(rename = "type")]
    pub kind: String,
    #[serde(deserialize_with = "decode_position")]
    pub position: Position,
    #[serde(deserialize_with = "decode_size")]
    pub size: Size,
    pub z_index: i64,
    #[serde(flatten)]
    pub fields: Map<String, Value>,
}

impl Card {
    pub fn field(&self, key: &str) -> Option<&str> {
        self.fields.get(key).and_then(Value::as_str)
    }

    pub fn markdown_source(&self) -> Option<String> {
        if self.kind != "text" {
            return None;
        }
        if let Some(source) = self.field("markdown") {
            return Some(source.into());
        }

        // Older cards stored styled runs. Keep those runs in the file and derive
        // Markdown until the user edits the source.
        let Some(runs) = self.fields.get("content").and_then(Value::as_array) else {
            return Some(String::new());
        };
        let mut source = String::new();
        let mut pending = String::new();
        let mut markers = ("", "");
        for run in runs {
            let Some(text) = run.get("text").and_then(Value::as_str) else {
                continue;
            };
            let has_style = |style| {
                run.get("styles")
                    .and_then(Value::as_array)
                    .is_some_and(|styles| styles.iter().any(|value| value.as_str() == Some(style)))
            };
            let emphasis = match (has_style("bold"), has_style("italic")) {
                (true, true) => "***",
                (true, false) => "**",
                (false, true) => "*",
                _ => "",
            };
            let strike = if has_style("strikethrough") { "~~" } else { "" };
            if markers != (emphasis, strike) {
                append_markdown_run(&mut source, &pending, markers);
                pending.clear();
                markers = (emphasis, strike);
            }
            pending.push_str(text);
        }
        append_markdown_run(&mut source, &pending, markers);
        Some(source)
    }

    pub fn color(&self, key: &str) -> Option<&str> {
        self.field(key).filter(|color| valid_color(color))
    }

    pub fn font_size_points(&self) -> Option<f64> {
        self.fields.get("fontSizePoints").and_then(text_font_size)
    }

    pub fn scroll_offset(&self) -> Option<Position> {
        self.fields.get("scrollOffset").and_then(web_scroll_offset)
    }

    pub fn magnification(&self) -> Option<f64> {
        self.fields.get("magnification").and_then(web_magnification)
    }
}

pub const TEXT_FONT_SIZE_MIN: f64 = 1.0;
pub const TEXT_FONT_SIZE_MAX: f64 = 1000.0;

fn text_font_size(value: &Value) -> Option<f64> {
    value
        .as_f64()
        .filter(|size| (TEXT_FONT_SIZE_MIN..=TEXT_FONT_SIZE_MAX).contains(size))
}

fn web_magnification(value: &Value) -> Option<f64> {
    value.as_f64().filter(|scale| {
        scale.is_finite() && (WEB_MAGNIFICATION_MIN..=WEB_MAGNIFICATION_MAX).contains(scale)
    })
}

fn web_scroll_offset(value: &Value) -> Option<Position> {
    let object = value.as_object()?;
    let x = object.get("x")?.as_f64()?;
    let y = object.get("y")?.as_f64()?;
    (x.is_finite() && y.is_finite() && x >= 0.0 && y >= 0.0).then_some(Position { x, y })
}

fn append_markdown_run(source: &mut String, text: &str, (emphasis, strike): (&str, &str)) {
    if emphasis.is_empty() && strike.is_empty() {
        source.push_str(text);
        return;
    }
    for line in text.split_inclusive('\n') {
        let start = line.trim_start();
        let content = start.trim_end();
        if content.is_empty() {
            source.push_str(line);
            continue;
        }
        source.push_str(&line[..line.len() - start.len()]);
        source.push_str(strike);
        source.push_str(emphasis);
        for ch in content.chars() {
            if ch == '\\' || (ch == '*' && !emphasis.is_empty()) || (ch == '~' && !strike.is_empty())
            {
                source.push('\\');
            }
            source.push(ch);
        }
        source.push_str(emphasis);
        source.push_str(strike);
        source.push_str(&start[content.len()..]);
    }
}

fn valid_color(color: &str) -> bool {
    color.strip_prefix('#').is_some_and(|hex| {
        matches!(hex.len(), 3 | 6 | 8) && hex.bytes().all(|byte| byte.is_ascii_hexdigit())
    })
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct Board {
    schema_version: u32,
    id: Uuid,
    created: String,
    modified: String,
    objects: Vec<Card>,
    #[serde(flatten)]
    fields: Map<String, Value>,
}

pub struct CanvasDocument {
    board: Board,
    saved_objects: Vec<Card>,
    undo: Vec<Vec<Card>>,
    redo: Vec<Vec<Card>>,
}

pub enum NewCard<'a> {
    Text(&'a str),
    Link(&'a str),
    Web(&'a str),
    File {
        kind: &'a str,
        relative_path: &'a str,
    },
}

impl Default for CanvasDocument {
    fn default() -> Self {
        let now = timestamp();
        Self::from_board(Board {
            schema_version: SCHEMA_VERSION,
            id: Uuid::new_v4(),
            created: now.clone(),
            modified: now,
            objects: Vec::new(),
            fields: Map::new(),
        })
    }
}

impl CanvasDocument {
    fn from_board(board: Board) -> Self {
        Self {
            saved_objects: board.objects.clone(),
            board,
            undo: Vec::new(),
            redo: Vec::new(),
        }
    }

    pub fn read(bytes: &[u8]) -> Result<Self, String> {
        let bytes = bytes.strip_prefix(b"\xef\xbb\xbf").unwrap_or(bytes);
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Version {
            schema_version: u32,
        }
        let version: Version = serde_json::from_slice(bytes).map_err(invalid_json)?;
        if version.schema_version != SCHEMA_VERSION {
            return Err(format!(
                "Unsupported canvas schema version {}.",
                version.schema_version
            ));
        }
        let mut board: Board = serde_json::from_slice(bytes).map_err(invalid_json)?;
        let mut ids = HashSet::new();
        for card in &mut board.objects {
            if !ids.insert(card.id) {
                return Err(format!("Duplicate canvas card ID {}.", card.id));
            }
            if !valid_geometry(card.position, card.size) {
                return Err(format!("Invalid geometry for canvas card {}.", card.id));
            }
            if card.kind == "web" {
                if let Some(offset) = card.fields.get_mut("scrollOffset") {
                    if offset.is_array() {
                        let position = decode_position(&*offset).map_err(invalid_json)?;
                        *offset = json!(position);
                    }
                }
            }
        }
        Ok(Self::from_board(board))
    }

    pub fn encode(&self) -> Result<Vec<u8>, String> {
        let mut bytes = serde_json::to_vec_pretty(&self.board).map_err(invalid_json)?;
        bytes.push(b'\n');
        Ok(bytes)
    }

    pub fn cards(&self) -> &[Card] {
        &self.board.objects
    }

    /// Cards row by row from the top, left to right. A card belongs to a row when it starts
    /// above the middle of the row's topmost card.
    pub fn cards_in_reading_order(&self) -> Vec<&Card> {
        let mut cards: Vec<_> = self.cards().iter().collect();
        cards.sort_by(|a, b| a.position.y.total_cmp(&b.position.y));
        let mut rest = cards.as_mut_slice();
        while let Some(first) = rest.first() {
            let middle = first.position.y + first.size.height / 2.0;
            let count = rest.partition_point(|card| card.position.y < middle).max(1);
            let (row, below) = rest.split_at_mut(count);
            row.sort_by(|a, b| a.position.x.total_cmp(&b.position.x));
            rest = below;
        }
        cards
    }

    pub fn is_modified(&self) -> bool {
        self.board.objects != self.saved_objects
    }

    pub fn mark_saved(&mut self) {
        self.saved_objects.clone_from(&self.board.objects);
    }

    pub fn can_undo(&self) -> bool {
        !self.undo.is_empty()
    }

    pub fn can_redo(&self) -> bool {
        !self.redo.is_empty()
    }

    pub fn add(&mut self, position: Position, content: NewCard<'_>) -> Option<Uuid> {
        let (kind, fields) = match content {
            NewCard::Text(markdown) => (
                "text",
                json!({
                    "markdown": markdown, "isFixedWidth": true, "alignment": "left"
                }),
            ),
            NewCard::Link(url) => ("link", json!({ "url": url, "style": "compact" })),
            NewCard::Web(url) => (
                "web",
                json!({
                    "url": url,
                    "scrollOffset": { "x": 0.0, "y": 0.0 },
                    "magnification": 1.0,
                }),
            ),
            NewCard::File {
                kind,
                relative_path,
            } => {
                let mut fields = json!({ "relativePath": relative_path });
                match kind {
                    "image" | "video" => fields["rotation"] = json!(0),
                    "markdown" => {
                        fields["fileId"] = json!(Uuid::new_v4());
                        fields["rendersRichContent"] = json!(true);
                    }
                    _ => return None,
                }
                (kind, fields)
            }
        };
        let size = match kind {
            "markdown" => Size {
                width: 280.0,
                height: 280.0 * 297.0 / 210.0,
            },
            "web" => Size {
                width: 800.0,
                height: 600.0,
            },
            _ => Size {
                width: 280.0,
                height: 170.0,
            },
        };
        if !valid_geometry(position, size) {
            return None;
        }
        let id = Uuid::new_v4();
        self.edit(|cards| {
            let z_index = next_z_index(cards);
            cards.push(Card {
                id,
                kind: kind.into(),
                position,
                size,
                z_index,
                fields: fields
                    .as_object()
                    .expect("card fields are an object")
                    .clone(),
            });
        });
        Some(id)
    }

    pub fn set_geometry(&mut self, id: Uuid, position: Position, size: Size) -> bool {
        valid_geometry(position, size)
            && self.edit_card(id, |card| {
                let minimum_size = match card.kind.as_str() {
                    "markdown" => Some(MIN_MARKDOWN_CARD_SIZE),
                    "web" => Some(MIN_WEB_CARD_SIZE),
                    _ => None,
                };
                if let Some(minimum) = minimum_size {
                    if size.width < card.size.width.min(minimum.width)
                        || size.height < card.size.height.min(minimum.height)
                    {
                        return;
                    }
                }
                card.position = position;
                card.size = size;
            })
    }

    pub fn update_web_card(&mut self, id: Uuid, changes: Map<String, Value>) -> bool {
        if !changes.iter().all(|(key, value)| match key.as_str() {
            "url" => value.as_str().is_some_and(|url| !url.is_empty()),
            "title" => value.is_null() || value.is_string(),
            "magnification" => value.is_null() || web_magnification(value).is_some(),
            "scrollOffset" => value.is_null() || web_scroll_offset(value).is_some(),
            _ => false,
        }) {
            return false;
        }
        self.edit_card(id, |card| {
            if card.kind != "web" {
                return;
            }
            for (key, value) in changes {
                if value.is_null() {
                    card.fields.remove(&key);
                } else {
                    card.fields.insert(key, value);
                }
            }
        })
    }

    pub fn update_text_card(&mut self, id: Uuid, changes: Map<String, Value>) -> bool {
        if !changes.iter().all(|(key, value)| match key.as_str() {
            "markdown" => value.is_string(),
            "alignment" => matches!(value.as_str(), Some("left" | "center" | "right")),
            "fontSizePoints" => value.is_null() || text_font_size(value).is_some(),
            "backgroundColor" | "borderColor" => {
                value.is_null() || value.as_str().is_some_and(valid_color)
            }
            _ => false,
        }) {
            return false;
        }
        self.edit_card(id, |card| {
            if card.kind != "text" {
                return;
            }
            for (key, value) in changes {
                if value.is_null() {
                    card.fields.remove(&key);
                } else {
                    card.fields.insert(key, value);
                }
            }
        })
    }

    pub fn update_markdown_card(&mut self, id: Uuid, changes: Map<String, Value>) -> bool {
        if !changes.iter().all(|(key, value)| match key.as_str() {
            "fontSizePoints" => value.is_null() || text_font_size(value).is_some(),
            _ => false,
        }) {
            return false;
        }
        self.edit_card(id, |card| {
            if card.kind != "markdown" {
                return;
            }
            for (key, value) in changes {
                if value.is_null() {
                    card.fields.remove(&key);
                } else {
                    card.fields.insert(key, value);
                }
            }
        })
    }

    pub fn move_cards(&mut self, ids: &HashSet<Uuid>, delta: Position) -> bool {
        let moves: Vec<_> = self
            .cards()
            .iter()
            .enumerate()
            .filter(|(_, card)| ids.contains(&card.id))
            .map(|(index, card)| {
                (
                    index,
                    Position {
                        x: card.position.x + delta.x,
                        y: card.position.y + delta.y,
                    },
                )
            })
            .collect();
        if moves.is_empty()
            || moves
                .iter()
                .any(|&(index, position)| !valid_geometry(position, self.cards()[index].size))
        {
            return false;
        }
        self.edit(|cards| {
            for (index, position) in moves {
                cards[index].position = position;
            }
        })
    }

    pub fn remove_cards(&mut self, ids: &HashSet<Uuid>) -> bool {
        self.edit(|cards| cards.retain(|card| !ids.contains(&card.id)))
    }

    pub fn duplicate(&mut self, id: Uuid) -> Option<Uuid> {
        let mut copy = self.cards().iter().find(|card| card.id == id)?.clone();
        copy.id = Uuid::new_v4();
        copy.position.x += 24.0;
        copy.position.y += 24.0;
        let new_id = copy.id;
        self.edit(|cards| {
            copy.z_index = next_z_index(cards);
            cards.push(copy);
        });
        Some(new_id)
    }

    /// Adds copies of `cards` above the existing ones as a single edit. The top-left
    /// corner of the group lands on `origin`, or just beside it when a previous paste
    /// is already there.
    pub fn paste(&mut self, mut cards: Vec<Card>, mut origin: Position) -> Option<Vec<Uuid>> {
        cards.sort_by_key(|card| card.z_index);
        let left = cards.iter().map(|card| card.position.x).reduce(f64::min)?;
        let top = cards.iter().map(|card| card.position.y).reduce(f64::min)?;
        let first = cards[0].position;
        for _ in 0..self.cards().len() {
            let occupied = self.cards().iter().any(|card| {
                (card.position.x - (first.x - left + origin.x)).abs() < 1.0
                    && (card.position.y - (first.y - top + origin.y)).abs() < 1.0
            });
            if !occupied {
                break;
            }
            origin.x += 24.0;
            origin.y += 24.0;
        }
        for card in &mut cards {
            card.id = Uuid::new_v4();
            card.position.x += origin.x - left;
            card.position.y += origin.y - top;
            if !valid_geometry(card.position, card.size) {
                return None;
            }
        }
        let ids = cards.iter().map(|card| card.id).collect();
        self.edit(|existing| {
            for mut card in cards {
                card.z_index = next_z_index(existing);
                existing.push(card);
            }
        });
        Some(ids)
    }

    pub fn reorder(&mut self, id: Uuid, to_front: bool) -> bool {
        self.reorder_card(id, |_, last| if to_front { last } else { 0 })
    }

    pub fn reorder_step(&mut self, id: Uuid, forward: bool) -> bool {
        self.reorder_card(id, |index, last| {
            if forward {
                (index + 1).min(last)
            } else {
                index.saturating_sub(1)
            }
        })
    }

    fn reorder_card(&mut self, id: Uuid, target_index: impl FnOnce(usize, usize) -> usize) -> bool {
        let mut order: Vec<_> = (0..self.cards().len()).collect();
        order.sort_by_key(|&index| self.cards()[index].z_index);
        let Some(index) = order.iter().position(|&index| self.cards()[index].id == id) else {
            return false;
        };
        let target = target_index(index, order.len() - 1);
        if index == target {
            return false;
        }
        let card = order.remove(index);
        order.insert(target, card);
        self.edit(|cards| {
            for (z_index, index) in order.into_iter().enumerate() {
                cards[index].z_index = z_index as i64;
            }
        })
    }

    pub fn undo(&mut self) -> bool {
        restore(&mut self.board, &mut self.undo, &mut self.redo)
    }

    pub fn redo(&mut self) -> bool {
        restore(&mut self.board, &mut self.redo, &mut self.undo)
    }

    fn edit_card(&mut self, id: Uuid, apply: impl FnOnce(&mut Card)) -> bool {
        let Some(index) = self.cards().iter().position(|card| card.id == id) else {
            return false;
        };
        self.edit(|cards| apply(&mut cards[index]))
    }

    fn edit(&mut self, apply: impl FnOnce(&mut Vec<Card>)) -> bool {
        let old = self.board.objects.clone();
        apply(&mut self.board.objects);
        if self.board.objects == old {
            return false;
        }
        if self.undo.len() == HISTORY_LIMIT {
            self.undo.remove(0);
        }
        self.undo.push(old);
        self.redo.clear();
        self.board.modified = timestamp();
        true
    }
}

fn next_z_index(cards: &mut [Card]) -> i64 {
    match cards.iter().map(|card| card.z_index).max() {
        Some(i64::MAX) => {
            let mut order: Vec<_> = (0..cards.len()).collect();
            order.sort_by_key(|&index| cards[index].z_index);
            for (z_index, index) in order.into_iter().enumerate() {
                cards[index].z_index = z_index as i64;
            }
            cards.len() as i64
        }
        Some(index) => index + 1,
        None => 0,
    }
}

fn restore(board: &mut Board, from: &mut Vec<Vec<Card>>, to: &mut Vec<Vec<Card>>) -> bool {
    let Some(objects) = from.pop() else {
        return false;
    };
    to.push(std::mem::replace(&mut board.objects, objects));
    board.modified = timestamp();
    true
}

fn valid_geometry(position: Position, size: Size) -> bool {
    position.x.is_finite()
        && position.y.is_finite()
        && size.width.is_finite()
        && size.height.is_finite()
        && size.width >= 0.0
        && size.height >= 0.0
        && (position.x + size.width).is_finite()
        && (position.y + size.height).is_finite()
}

fn timestamp() -> String {
    Utc::now().to_rfc3339_opts(SecondsFormat::Secs, true)
}

fn invalid_json(error: serde_json::Error) -> String {
    format!("Invalid canvas JSON: {error}")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn markdown_cards_start_at_a4_and_enforce_minimum_resize_dimensions() {
        let mut document = CanvasDocument::default();
        let position = Position { x: 10.0, y: 20.0 };
        let id = document
            .add(
                position,
                NewCard::File {
                    kind: "markdown",
                    relative_path: "Note.md",
                },
            )
            .unwrap();
        let initial_size = document.cards()[0].size;
        assert_eq!(initial_size.width / initial_size.height, 210.0 / 297.0);
        assert!(!document.set_geometry(
            id,
            position,
            Size {
                width: 159.0,
                ..initial_size
            }
        ));
        assert!(!document.set_geometry(
            id,
            position,
            Size {
                height: 119.0,
                ..initial_size
            }
        ));
        assert!(document.set_geometry(id, position, MIN_MARKDOWN_CARD_SIZE));

        document.edit_card(id, |card| card.size.width = 48.0);
        let mut reopened = CanvasDocument::read(&document.encode().unwrap()).unwrap();
        assert!(reopened.set_geometry(
            id,
            position,
            Size { width: 48.0, height: 160.0 }
        ));
        assert!(reopened.set_geometry(
            id,
            position,
            Size { width: 50.0, height: 166.0 }
        ));
        assert!(!reopened.set_geometry(
            id,
            position,
            Size { width: 49.0, height: 165.0 }
        ));
        assert!(reopened.set_geometry(
            id,
            position,
            Size { width: 160.0, height: 160.0 }
        ));
    }

    const APPKIT_BOARD: &[u8] = br##"{
        "schemaVersion": 1,
        "id": "41B7ADAA-2533-4341-B8BC-FCAFFB00AB35",
        "created": "2026-02-13T04:05:06Z",
        "modified": "2026-02-13T04:05:06Z",
        "objects": [
            {
                "type": "text",
                "id": "1946629E-1AC8-4EB4-BBF8-849A9E9B231D",
                "position": { "x": -80.25, "y": 17 },
                "size": { "width": 200, "height": 80 },
                "zIndex": 4,
                "fontSize": 16,
                "alignment": "left",
                "isFixedWidth": true,
                "content": [{ "text": "Draft", "styles": ["bold"], "color": "#fff" }]
            },
            {
                "type": "web",
                "id": "7E7C608F-F1B0-456D-AAAB-1BEF0D8C8B83",
                "position": { "x": 400, "y": 200 },
                "size": { "width": 800, "height": 600 },
                "zIndex": 0,
                "url": "https://example.com",
                "scrollOffset": { "x": 0, "y": 150.25 },
                "magnification": 1.5
            }
        ],
        "extra": ["keep"]
    }"##;

    #[test]
    fn geometry_edits_preserve_appkit_payloads() {
        let mut document = CanvasDocument::read(APPKIT_BOARD).unwrap();
        let original = document.cards().to_vec();
        assert_eq!(original[0].markdown_source().as_deref(), Some("**Draft**"));
        assert!(document.set_geometry(
            original[0].id,
            Position {
                x: -300.75,
                y: 120.0
            },
            original[0].size,
        ));
        assert!(document.reorder(original[0].id, false));

        let bytes = document.encode().unwrap();
        let reopened = CanvasDocument::read(&bytes).unwrap();
        assert_eq!(reopened.cards()[0].position.x, -300.75);
        assert!(reopened.cards()[0].z_index < reopened.cards()[1].z_index);
        assert_eq!(reopened.cards()[0].fields, original[0].fields);
        assert_eq!(reopened.cards()[1].fields, original[1].fields);
        assert_eq!(reopened.board.fields["extra"], json!(["keep"]));
    }

    #[test]
    fn reorders_cards_one_layer_at_a_time() {
        let mut document = CanvasDocument::read(APPKIT_BOARD).unwrap();
        let last = document
            .add(Position { x: 0.0, y: 0.0 }, NewCard::Text("Text"))
            .unwrap();
        let middle = document.cards()[0].id;
        let first = document.cards()[1].id;
        let layer_order = |document: &CanvasDocument| {
            let mut cards: Vec<_> = document.cards().iter().collect();
            cards.sort_by_key(|card| card.z_index);
            cards.iter().map(|card| card.id).collect::<Vec<_>>()
        };

        assert!(document.reorder_step(first, true));
        assert_eq!(layer_order(&document), [middle, first, last]);
        assert!(!document.reorder_step(last, true));
        assert!(!document.reorder_step(middle, false));
        assert!(document.undo());
        assert_eq!(layer_order(&document), [first, middle, last]);
        assert!(document.redo());
        assert_eq!(layer_order(&document), [middle, first, last]);
        assert!(document.reorder_step(last, false));
        assert_eq!(layer_order(&document), [middle, last, first]);
    }

    #[test]
    fn pastes_cards_as_one_edit_and_keeps_their_layout() {
        let mut document = CanvasDocument::default();
        let back = document
            .add(Position { x: 100.0, y: 50.0 }, NewCard::Text("Back"))
            .unwrap();
        document
            .add(Position { x: 40.0, y: 80.0 }, NewCard::Text("Front"))
            .unwrap();
        document.reorder(back, false);
        let copied = document.cards().to_vec();

        let origin = Position { x: 1000.0, y: 1000.0 };
        let ids = document.paste(copied.clone(), origin).unwrap();
        let pasted = &document.cards()[2..];
        assert_eq!(ids, [pasted[0].id, pasted[1].id]);
        assert_eq!(pasted[0].field("markdown"), Some("Back"));
        assert_eq!(pasted[0].position, Position { x: 1060.0, y: 1000.0 });
        assert_eq!(pasted[1].position, Position { x: 1000.0, y: 1030.0 });
        assert!(copied.iter().all(|card| !ids.contains(&card.id)));
        assert!(copied.iter().all(|card| card.z_index < pasted[0].z_index));
        assert!(pasted[0].z_index < pasted[1].z_index);

        document.paste(copied.clone(), origin).unwrap();
        assert_eq!(
            document.cards()[4].position,
            Position { x: 1084.0, y: 1024.0 }
        );
        assert!(document.undo() && document.undo());
        assert_eq!(document.cards(), copied);
        assert!(document.paste(Vec::new(), origin).is_none());
    }

    #[test]
    fn reads_cards_row_by_row() {
        let mut document = CanvasDocument::default();
        for (text, x, y) in [
            ("below", -400.0, 300.0),
            ("right", 600.0, -10.0),
            ("left", 0.0, 20.0),
            ("middle", 300.0, 0.0),
        ] {
            document.add(Position { x, y }, NewCard::Text(text));
        }
        let order: Vec<_> = document
            .cards_in_reading_order()
            .iter()
            .filter_map(|card| card.field("markdown"))
            .collect();
        assert_eq!(order, ["left", "middle", "right", "below"]);
    }

    #[test]
    fn reads_legacy_core_graphics_geometry() {
        let mut board: Value = serde_json::from_slice(APPKIT_BOARD).unwrap();
        board["objects"][0]["position"] = json!([-20.5, 15]);
        board["objects"][0]["size"] = json!([240, 100]);
        board["objects"][1]["scrollOffset"] = json!([0, 150.25]);
        let document = CanvasDocument::read(board.to_string().as_bytes()).unwrap();
        assert_eq!(document.cards()[0].position, Position { x: -20.5, y: 15.0 });
        assert_eq!(
            document.cards()[0].size,
            Size {
                width: 240.0,
                height: 100.0
            }
        );
        assert_eq!(
            document.cards()[1].fields["scrollOffset"],
            json!({ "x": 0.0, "y": 150.25 })
        );
    }

    #[test]
    fn undo_and_redo_follow_the_saved_revision() {
        let mut document = CanvasDocument::default();
        let id = document
            .add(Position { x: -10.0, y: -20.0 }, NewCard::Text("Text"))
            .unwrap();
        document.update_text_card(
            id,
            Map::from_iter([("markdown".into(), json!("A new idea"))]),
        );
        document.mark_saved();
        assert!(document.undo());
        assert!(document.is_modified());
        assert!(document.redo());
        assert!(!document.is_modified());

        let copy = document.duplicate(id).unwrap();
        assert_ne!(copy, id);
        assert!(document.remove_cards(&HashSet::from([id])));
        assert!(document.undo());
        assert_eq!(document.cards().len(), 2);
        assert!(document.undo());
        assert!(!document.is_modified());
    }

    #[test]
    fn markdown_and_appearance_round_trip_with_undo_and_legacy_runs() {
        let mut document = CanvasDocument::read(APPKIT_BOARD).unwrap();
        let original = document.cards()[0].clone();
        let source = "# Draft\n\n- **A bold item**\n- An *italic* item";
        let changes = json!({
            "markdown": source,
            "alignment": "center",
            "fontSizePoints": 24,
            "backgroundColor": "#504080",
            "borderColor": "#00000000"
        });
        assert!(document.update_text_card(original.id, changes.as_object().unwrap().clone()));
        assert!(document.undo());
        assert_eq!(document.cards()[0], original);
        assert!(document.redo());
        let mut reopened = CanvasDocument::read(&document.encode().unwrap()).unwrap();
        let card = &reopened.cards()[0];
        assert_eq!(card.markdown_source().as_deref(), Some(source));
        assert_eq!(card.font_size_points(), Some(24.0));
        assert_eq!(card.fields["content"], original.fields["content"]);
        for (key, value) in changes.as_object().unwrap() {
            assert_eq!(card.fields[key], *value);
        }
        assert!(reopened.update_text_card(
            original.id,
            Map::from_iter([
                ("borderColor".into(), Value::Null),
                ("fontSizePoints".into(), Value::Null),
            ]),
        ));
        assert!(!reopened.cards()[0].fields.contains_key("borderColor"));
        assert_eq!(reopened.cards()[0].font_size_points(), None);
    }

    #[test]
    fn updates_markdown_card_font_size_with_undo_and_reset() {
        let mut document = CanvasDocument::default();
        let id = document
            .add(
                Position { x: 10.0, y: 20.0 },
                NewCard::File {
                    kind: "markdown",
                    relative_path: "notes/demo.md",
                },
            )
            .unwrap();
        assert_eq!(document.cards()[0].font_size_points(), None);
        assert!(!document.update_markdown_card(
            id,
            Map::from_iter([("backgroundColor".into(), json!("#112233"))]),
        ));
        assert!(document.update_markdown_card(
            id,
            Map::from_iter([("fontSizePoints".into(), json!(16))]),
        ));
        assert_eq!(document.cards()[0].font_size_points(), Some(16.0));
        assert!(document.undo());
        assert_eq!(document.cards()[0].font_size_points(), None);
        assert!(document.redo());
        let mut reopened = CanvasDocument::read(&document.encode().unwrap()).unwrap();
        assert_eq!(reopened.cards()[0].font_size_points(), Some(16.0));
        assert!(reopened.update_markdown_card(
            id,
            Map::from_iter([("fontSizePoints".into(), Value::Null)]),
        ));
        assert_eq!(reopened.cards()[0].font_size_points(), None);
    }

    #[test]
    fn converts_legacy_runs_without_changing_the_board() {
        let mut board: Value = serde_json::from_slice(APPKIT_BOARD).unwrap();
        board["objects"][0]["content"] = json!([
            { "text": "start " },
            { "text": "bold", "styles": ["bold"] },
            { "text": " and italic\r\nnext ", "styles": ["bold", "italic"] },
            { "text": "gone", "styles": ["strikethrough"] },
            { "text": " end", "styles": ["underline", "futureStyle"], "color": "#fff" }
        ]);
        let document = CanvasDocument::read(board.to_string().as_bytes()).unwrap();
        let source = document.cards()[0].markdown_source().unwrap();
        assert_eq!(source, "start **bold** ***and italic***\r\n***next*** ~~gone~~ end");
        let preview = crate::document_spans(&source);
        for style in [
            crate::InlineKind::Bold,
            crate::InlineKind::Italic,
            crate::InlineKind::Strikethrough,
        ] {
            assert!(preview.inlines.iter().any(|span| span.kind == style));
        }
        assert!(!document.is_modified());
        assert_eq!(
            document.cards()[0].fields["content"],
            board["objects"][0]["content"]
        );
    }

    #[test]
    fn rejects_newer_versions_invalid_geometry_and_duplicate_ids() {
        let mut board: Value = serde_json::from_slice(APPKIT_BOARD).unwrap();
        board["schemaVersion"] = json!(2);
        assert!(CanvasDocument::read(board.to_string().as_bytes())
            .err()
            .unwrap()
            .contains("version 2"));

        board["schemaVersion"] = json!(1);
        board["objects"][0]["size"]["width"] = json!(-1);
        assert!(CanvasDocument::read(board.to_string().as_bytes()).is_err());

        board["objects"][0]["size"]["width"] = json!(120);
        board["objects"][0]["id"] = board["objects"][1]["id"].clone();
        assert!(CanvasDocument::read(board.to_string().as_bytes()).is_err());
    }

    #[test]
    fn web_cards_start_at_browser_size_and_round_trip_scroll_and_magnification() {
        let mut document = CanvasDocument::default();
        let position = Position { x: 40.0, y: 60.0 };
        let id = document
            .add(position, NewCard::Web("https://example.com"))
            .unwrap();
        let card = &document.cards()[0];
        assert_eq!(card.kind, "web");
        assert_eq!(card.size, Size { width: 800.0, height: 600.0 });
        assert_eq!(card.field("url"), Some("https://example.com"));
        assert_eq!(card.scroll_offset(), Some(Position { x: 0.0, y: 0.0 }));
        assert_eq!(card.magnification(), Some(1.0));

        assert!(!document.set_geometry(
            id,
            position,
            Size { width: 199.0, height: 600.0 }
        ));
        assert!(!document.set_geometry(
            id,
            position,
            Size { width: 800.0, height: 149.0 }
        ));
        assert!(document.set_geometry(id, position, MIN_WEB_CARD_SIZE));

        let changes = json!({
            "url": "https://example.com/docs",
            "title": "Example Docs",
            "scrollOffset": { "x": 12.5, "y": 420.0 },
            "magnification": 1.25
        });
        assert!(document.update_web_card(id, changes.as_object().unwrap().clone()));
        assert!(!document.update_web_card(id, changes.as_object().unwrap().clone()));

        assert!(!document.update_web_card(
            id,
            Map::from_iter([("magnification".into(), json!(0.1))])
        ));
        assert!(!document.update_web_card(
            id,
            Map::from_iter([("magnification".into(), json!(6.0))])
        ));
        assert!(!document.update_web_card(
            id,
            Map::from_iter([("scrollOffset".into(), json!({ "x": -1.0, "y": 0.0 }))])
        ));
        assert!(!document.update_web_card(
            id,
            Map::from_iter([("unknown".into(), json!(true))])
        ));

        let reopened = CanvasDocument::read(&document.encode().unwrap()).unwrap();
        let card = &reopened.cards()[0];
        assert_eq!(card.field("url"), Some("https://example.com/docs"));
        assert_eq!(card.field("title"), Some("Example Docs"));
        assert_eq!(card.scroll_offset(), Some(Position { x: 12.5, y: 420.0 }));
        assert_eq!(card.magnification(), Some(1.25));

        assert!(document.undo());
        assert_eq!(document.cards()[0].field("url"), Some("https://example.com"));
        assert_eq!(document.cards()[0].magnification(), Some(1.0));
        assert!(document.redo());
        assert_eq!(document.cards()[0].field("url"), Some("https://example.com/docs"));
        assert_eq!(document.cards()[0].magnification(), Some(1.25));
    }
}
