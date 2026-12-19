use std::collections::{HashMap, HashSet};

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

/// Where a Markdown card's note is scrolled to: the first visible source position (UTF-16
/// offset) and how far below the top of its line the view starts. A text anchor survives
/// card resizes and font changes that would move a pixel offset onto other content.
#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Serialize)]
pub struct ScrollAnchor {
    pub position: u64,
    pub offset: f64,
}

#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Serialize)]
pub struct Size {
    pub width: f64,
    pub height: f64,
}

impl Size {
    fn scaled(self, scale: f64) -> Self {
        Self {
            width: self.width * scale,
            height: self.height * scale,
        }
    }
}

const MIN_MARKDOWN_CARD_SIZE: Size = Size {
    width: 160.0,
    height: 120.0,
};

const MIN_WEB_CARD_SIZE: Size = Size {
    width: 200.0,
    height: 150.0,
};

const FOLDER_CARD_SIZE: Size = Size {
    width: 196.0,
    height: 196.0,
};

// A new folder's width compared to the cards in it.
const FOLDER_WIDTH_RATIO: f64 = 0.7;

const DEFAULT_FOLDER_TITLE: &str = "New Folder";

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

    pub fn is_folder(&self) -> bool {
        self.kind == "folder"
    }

    /// The folder this card claims to be in. Folders cannot be nested.
    fn folder_id(&self) -> Option<Uuid> {
        if self.is_folder() {
            return None;
        }
        Uuid::parse_str(self.field("folderId")?).ok()
    }

    fn set_folder_id(&mut self, folder: Option<Uuid>) {
        match folder {
            Some(id) => self.fields.insert("folderId".into(), json!(id)),
            None => self.fields.remove("folderId"),
        };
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

    /// How much the card's contents are magnified compared to a card inserted at normal zoom.
    pub fn content_scale(&self) -> f64 {
        self.fields
            .get("contentScale")
            .and_then(Value::as_f64)
            .filter(|scale| scale.is_finite() && *scale > 0.0)
            .unwrap_or(1.0)
    }

    pub fn minimum_size(&self) -> Option<Size> {
        let minimum = match self.kind.as_str() {
            "markdown" => MIN_MARKDOWN_CARD_SIZE,
            "web" => MIN_WEB_CARD_SIZE,
            _ => return None,
        };
        Some(minimum.scaled(self.content_scale()))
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

    pub fn scroll_anchor(&self) -> Option<ScrollAnchor> {
        self.fields.get("scrollAnchor").and_then(markdown_scroll_anchor)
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

fn markdown_scroll_anchor(value: &Value) -> Option<ScrollAnchor> {
    let object = value.as_object()?;
    let position = object.get("position")?.as_u64()?;
    let offset = object.get("offset")?.as_f64()?;
    (offset.is_finite() && offset >= 0.0).then_some(ScrollAnchor { position, offset })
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
    Folder,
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

    /// Cards that lie directly on the canvas, each with its contents when it is a folder.
    /// Both levels are sorted from back to front.
    pub fn top_level_cards(&self) -> Vec<(&Card, Vec<&Card>)> {
        let mut cards: Vec<_> = self.cards().iter().collect();
        cards.sort_by_key(|card| card.z_index);
        let mut contents: HashMap<Uuid, Vec<&Card>> = cards
            .iter()
            .filter(|card| card.is_folder())
            .map(|card| (card.id, Vec::new()))
            .collect();
        // Cards from a folder that no longer exists lie on the canvas again.
        cards.retain(|card| {
            match card.folder_id().and_then(|folder| contents.get_mut(&folder)) {
                Some(members) => {
                    members.push(card);
                    false
                }
                None => true,
            }
        });
        cards
            .into_iter()
            .map(|card| (card, contents.remove(&card.id).unwrap_or_default()))
            .collect()
    }

    /// Adds the contents of every folder in `ids`.
    pub fn with_folder_contents(&self, ids: &HashSet<Uuid>) -> HashSet<Uuid> {
        let mut all = ids.clone();
        for (card, members) in self.top_level_cards() {
            if ids.contains(&card.id) {
                all.extend(members.iter().map(|member| member.id));
            }
        }
        all
    }

    /// Cards row by row from the top, left to right. A card belongs to a row when it starts
    /// above the middle of the row's topmost card. Folders are followed by their contents.
    pub fn cards_in_reading_order(&self) -> Vec<&Card> {
        let mut cards = self.top_level_cards();
        cards.sort_by(|(a, _), (b, _)| a.position.y.total_cmp(&b.position.y));
        let mut rest = cards.as_mut_slice();
        while let Some((first, _)) = rest.first() {
            let middle = first.position.y + first.size.height / 2.0;
            let count = rest
                .partition_point(|(card, _)| card.position.y < middle)
                .max(1);
            let (row, below) = rest.split_at_mut(count);
            row.sort_by(|(a, _), (b, _)| a.position.x.total_cmp(&b.position.x));
            rest = below;
        }
        cards
            .into_iter()
            .flat_map(|(card, members)| std::iter::once(card).chain(members))
            .collect()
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
        self.add_scaled(position, content, 1.0)
    }

    /// Adds a card at `scale` times its usual size, together with its contents.
    pub fn add_scaled(
        &mut self,
        position: Position,
        content: NewCard<'_>,
        scale: f64,
    ) -> Option<Uuid> {
        if !scale.is_finite() || scale <= 0.0 {
            return None;
        }
        let (kind, mut fields) = match content {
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
            NewCard::Folder => ("folder", json!({ "title": DEFAULT_FOLDER_TITLE })),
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
            "folder" => FOLDER_CARD_SIZE,
            _ => Size {
                width: 280.0,
                height: 170.0,
            },
        }
        .scaled(scale);
        // Media and folders always fill their card.
        if scale != 1.0 && matches!(kind, "text" | "link" | "web" | "markdown") {
            fields["contentScale"] = json!(scale);
        }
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
                if let Some(minimum) = card.minimum_size() {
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

    /// Sets the geometry of several cards as one edit (one undo step), for resizing a
    /// selection together. Nothing changes when any card is missing, a geometry is invalid
    /// or a card would shrink below its minimum size. A folder's contents follow it by as
    /// much as its middle moves, so they come out where it now is, as they do after a move.
    pub fn set_geometries(&mut self, changes: &[(Uuid, Position, Size)]) -> bool {
        let mut updates: HashMap<Uuid, (Position, Size)> = HashMap::new();
        let mut folder_shifts: HashMap<Uuid, Position> = HashMap::new();
        for &(id, position, size) in changes {
            let Some(card) = self.cards().iter().find(|card| card.id == id) else {
                return false;
            };
            if !valid_geometry(position, size) {
                return false;
            }
            if let Some(minimum) = card.minimum_size() {
                if size.width < card.size.width.min(minimum.width)
                    || size.height < card.size.height.min(minimum.height)
                {
                    return false;
                }
            }
            if card.is_folder() {
                folder_shifts.insert(
                    id,
                    Position {
                        x: position.x + size.width / 2.0
                            - (card.position.x + card.size.width / 2.0),
                        y: position.y + size.height / 2.0
                            - (card.position.y + card.size.height / 2.0),
                    },
                );
            }
            updates.insert(id, (position, size));
        }
        if updates.is_empty() {
            return false;
        }
        // Folder contents that the selection doesn't also place itself.
        let mut member_moves: Vec<(usize, Position)> = Vec::new();
        for (index, card) in self.cards().iter().enumerate() {
            if updates.contains_key(&card.id) {
                continue;
            }
            let Some(shift) = card
                .folder_id()
                .and_then(|folder| folder_shifts.get(&folder))
            else {
                continue;
            };
            let position = Position {
                x: card.position.x + shift.x,
                y: card.position.y + shift.y,
            };
            if !valid_geometry(position, card.size) {
                return false;
            }
            member_moves.push((index, position));
        }
        self.edit(|cards| {
            for card in cards.iter_mut() {
                if let Some(&(position, size)) = updates.get(&card.id) {
                    card.position = position;
                    card.size = size;
                }
            }
            for (index, position) in member_moves {
                cards[index].position = position;
            }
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
            "scrollAnchor" => value.is_null() || markdown_scroll_anchor(value).is_some(),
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

    pub fn rename_folder(&mut self, id: Uuid, title: &str) -> bool {
        let title = title.trim();
        !title.is_empty()
            && self.edit_card(id, |card| {
                if card.is_folder() {
                    card.fields.insert("title".into(), json!(title));
                }
            })
    }

    pub fn rename_card(&mut self, id: Uuid, title: &str) -> bool {
        let title = title.trim();
        !title.is_empty()
            && self.edit_card(id, |card| {
                if matches!(card.kind.as_str(), "folder" | "text" | "link" | "web") {
                    card.fields.insert("title".into(), json!(title));
                }
            })
    }

    /// Relinks a file-backed card (`image`, `video`, `markdown`) to `relative_path` as a single
    /// undoable edit. Rejects empty paths, non-file cards, and no-op updates.
    pub fn relink_card(&mut self, id: Uuid, relative_path: &str) -> bool {
        if relative_path.is_empty() {
            return false;
        }
        let Some(card) = self.cards().iter().find(|card| card.id == id) else {
            return false;
        };
        if !matches!(card.kind.as_str(), "image" | "video" | "markdown") {
            return false;
        }
        if card.field("relativePath") == Some(relative_path) {
            return false;
        }
        self.edit_card(id, |card| {
            card.fields
                .insert("relativePath".into(), json!(relative_path));
        })
    }

    /// Updates every card referencing `old_relative` (including undo/redo history so undoing
    /// earlier edits does not restore a dead path after a file rename on disk).
    pub fn replace_reference(&mut self, old_relative: &str, new_relative: &str) -> bool {
        if old_relative.is_empty() || new_relative.is_empty() || old_relative == new_relative {
            return false;
        }
        let update_slice = |cards: &mut [Card]| -> bool {
            let mut changed = false;
            for card in cards {
                if card.field("relativePath") == Some(old_relative) {
                    card.fields
                        .insert("relativePath".into(), json!(new_relative));
                    changed = true;
                }
            }
            changed
        };
        let changed = update_slice(&mut self.board.objects);
        for snapshot in &mut self.undo {
            update_slice(snapshot);
        }
        for snapshot in &mut self.redo {
            update_slice(snapshot);
        }
        if changed {
            self.board.modified = timestamp();
        }
        changed
    }

    /// Updates every card referencing a file under `old_dir/` after a folder rename/move.
    pub fn replace_reference_prefix(&mut self, old_dir: &str, new_dir: &str) -> bool {
        let old_dir = old_dir.trim_end_matches('/');
        let new_dir = new_dir.trim_end_matches('/');
        if old_dir.is_empty() || new_dir.is_empty() || old_dir == new_dir {
            return false;
        }
        let old_prefix = format!("{old_dir}/");
        let new_prefix = format!("{new_dir}/");
        let update_slice = |cards: &mut [Card]| -> bool {
            let mut changed = false;
            for card in cards {
                if let Some(rest) = card
                    .field("relativePath")
                    .and_then(|path| path.strip_prefix(&old_prefix))
                    .map(str::to_owned)
                {
                    card.fields
                        .insert("relativePath".into(), json!(format!("{new_prefix}{rest}")));
                    changed = true;
                }
            }
            changed
        };
        let changed = update_slice(&mut self.board.objects);
        for snapshot in &mut self.undo {
            update_slice(snapshot);
        }
        for snapshot in &mut self.redo {
            update_slice(snapshot);
        }
        if changed {
            self.board.modified = timestamp();
        }
        changed
    }

    /// Puts the cards in `ids` into a new folder at the center of the selection. Selected
    /// folders are merged into it. The cards keep their positions, so ungrouping the folder
    /// lays them out as before. The folder's size follows a typical card in the selection, but
    /// it is at least `minimum_width` wide.
    pub fn group(&mut self, ids: &HashSet<Uuid>, minimum_width: f64) -> Option<Uuid> {
        let selected: Vec<_> = self
            .top_level_cards()
            .into_iter()
            .filter(|(card, _)| ids.contains(&card.id))
            .collect();
        if matches!(selected.as_slice(), [(card, _)] if card.is_folder()) {
            return None;
        }
        let merged: HashSet<_> = selected
            .iter()
            .filter(|(card, _)| card.is_folder())
            .map(|(card, _)| card.id)
            .collect();
        let members: HashSet<_> = selected
            .iter()
            .flat_map(|(card, members)| std::iter::once(card).chain(members))
            .map(|card| card.id)
            .filter(|id| !merged.contains(id))
            .collect();
        if members.is_empty() {
            return None;
        }
        let title = selected
            .iter()
            .find(|(card, _)| card.is_folder())
            .and_then(|(card, _)| card.field("title"))
            .unwrap_or(DEFAULT_FOLDER_TITLE)
            .to_owned();
        let mut min = Position { x: f64::INFINITY, y: f64::INFINITY };
        let mut max = Position { x: f64::NEG_INFINITY, y: f64::NEG_INFINITY };
        for (card, _) in &selected {
            min.x = min.x.min(card.position.x);
            min.y = min.y.min(card.position.y);
            max.x = max.x.max(card.position.x + card.size.width);
            max.y = max.y.max(card.position.y + card.size.height);
        }
        let mut widths: Vec<_> = selected
            .iter()
            .map(|(card, _)| match card.is_folder() {
                true => card.size.width,
                false => card.size.width * FOLDER_WIDTH_RATIO,
            })
            .collect();
        widths.sort_by(f64::total_cmp);
        let width = widths[(widths.len() - 1) / 2].max(minimum_width);
        let size = FOLDER_CARD_SIZE.scaled(width / FOLDER_CARD_SIZE.width);
        let position = Position {
            x: min.x + (max.x - min.x - size.width) / 2.0,
            y: min.y + (max.y - min.y - size.height) / 2.0,
        };
        if !valid_geometry(position, size) {
            return None;
        }
        let id = Uuid::new_v4();
        self.edit(|cards| {
            cards.retain(|card| !merged.contains(&card.id));
            for card in cards.iter_mut().filter(|card| members.contains(&card.id)) {
                card.set_folder_id(Some(id));
            }
            let z_index = next_z_index(cards);
            cards.push(Card {
                id,
                kind: "folder".into(),
                position,
                size,
                z_index,
                fields: Map::from_iter([("title".into(), json!(title))]),
            });
        });
        Some(id)
    }

    /// Adds cards from the canvas after the folder's existing contents.
    pub fn add_to_folder(&mut self, folder: Uuid, ids: &HashSet<Uuid>) -> bool {
        if !self
            .cards()
            .iter()
            .any(|card| card.id == folder && card.is_folder())
        {
            return false;
        }
        let added: Vec<_> = self
            .top_level_cards()
            .into_iter()
            .map(|(card, _)| card)
            .filter(|card| ids.contains(&card.id) && !card.is_folder())
            .map(|card| card.id)
            .collect();
        self.edit(|cards| {
            for id in added {
                let z_index = next_z_index(cards);
                if let Some(card) = cards.iter_mut().find(|card| card.id == id) {
                    card.set_folder_id(Some(folder));
                    card.z_index = z_index;
                }
            }
        })
    }

    /// Moves a card out of its folder to `position` on the canvas, above the other cards.
    pub fn take_out_of_folder(&mut self, id: Uuid, position: Position) -> bool {
        let Some(index) = self.cards().iter().position(|card| card.id == id) else {
            return false;
        };
        let card = &self.cards()[index];
        card.folder_id().is_some()
            && valid_geometry(position, card.size)
            && self.edit(|cards| {
                let z_index = next_z_index(cards);
                let card = &mut cards[index];
                card.set_folder_id(None);
                card.position = position;
                card.z_index = z_index;
            })
    }

    /// Removes the folders in `ids` and puts their contents back on the canvas.
    /// Returns the cards that came out.
    pub fn ungroup(&mut self, ids: &HashSet<Uuid>) -> Vec<Uuid> {
        let mut folders = HashSet::new();
        let mut released = Vec::new();
        for (card, members) in self.top_level_cards() {
            if card.is_folder() && ids.contains(&card.id) {
                folders.insert(card.id);
                released.extend(members.iter().map(|member| member.id));
            }
        }
        self.edit(|cards| {
            cards.retain(|card| !folders.contains(&card.id));
            for card in cards {
                if card.folder_id().is_some_and(|id| folders.contains(&id)) {
                    card.set_folder_id(None);
                }
            }
        });
        released
    }

    pub fn move_cards(&mut self, ids: &HashSet<Uuid>, delta: Position) -> bool {
        let ids = self.with_folder_contents(ids);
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
        let ids = self.with_folder_contents(ids);
        self.edit(|cards| cards.retain(|card| !ids.contains(&card.id)))
    }

    pub fn duplicate(&mut self, id: Uuid) -> Option<Uuid> {
        let ids = self.with_folder_contents(&HashSet::from([id]));
        let mut copies: Vec<_> = self
            .cards()
            .iter()
            .filter(|card| ids.contains(&card.id))
            .cloned()
            .collect();
        copies.sort_by_key(|card| card.z_index);
        let index = copies.iter().position(|card| card.id == id)?;
        assign_new_ids(&mut copies);
        let new_id = copies[index].id;
        self.edit(|cards| {
            for mut copy in copies {
                copy.position.x += 24.0;
                copy.position.y += 24.0;
                copy.z_index = next_z_index(cards);
                cards.push(copy);
            }
        });
        Some(new_id)
    }

    /// Adds copies of `cards` above the existing ones as a single edit. The top-left
    /// corner of the group lands on `origin`, or just beside it when a previous paste
    /// is already there.
    pub fn paste(&mut self, mut cards: Vec<Card>, mut origin: Position) -> Option<Vec<Uuid>> {
        cards.sort_by_key(|card| card.z_index);
        assign_new_ids(&mut cards);
        // Cards inside a pasted folder are hidden, so they don't affect the placement.
        let visible = || cards.iter().filter(|card| card.folder_id().is_none());
        let left = visible().map(|card| card.position.x).reduce(f64::min)?;
        let top = visible().map(|card| card.position.y).reduce(f64::min)?;
        let first = visible().next()?.position;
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
        // Cards inside folders keep their relative order but are not layers of their own.
        let mut layers = Vec::new();
        let mut contents = Vec::new();
        for (card, members) in self.top_level_cards() {
            layers.push(card.id);
            contents.extend(members.iter().map(|member| (member.z_index, member.id)));
        }
        contents.sort_by_key(|&(z_index, _)| z_index);
        let Some(index) = layers.iter().position(|&layer| layer == id) else {
            return false;
        };
        let target = target_index(index, layers.len() - 1);
        if index == target {
            return false;
        }
        layers.remove(index);
        layers.insert(target, id);
        let order: HashMap<_, _> = layers
            .into_iter()
            .chain(contents.into_iter().map(|(_, id)| id))
            .zip(0..)
            .collect();
        self.edit(|cards| {
            for card in cards {
                card.z_index = order[&card.id];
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

/// Gives copied cards their own IDs. Cards copied without their folder leave it.
fn assign_new_ids(cards: &mut [Card]) {
    let mut folders = HashMap::new();
    for card in cards.iter_mut() {
        let id = Uuid::new_v4();
        if card.is_folder() {
            folders.insert(card.id, id);
        }
        card.id = id;
    }
    for card in cards {
        if let Some(folder) = card.folder_id() {
            card.set_folder_id(folders.get(&folder).copied());
        }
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
    fn set_geometries_is_one_undo_step_and_all_or_nothing() {
        let mut document = CanvasDocument::default();
        let text = document
            .add(Position { x: 0.0, y: 0.0 }, NewCard::Text("Text"))
            .unwrap();
        let note = document
            .add(
                Position { x: 400.0, y: 0.0 },
                NewCard::File {
                    kind: "markdown",
                    relative_path: "Note.md",
                },
            )
            .unwrap();
        let before = document.cards().to_vec();

        // A note below its minimum size rejects the whole batch.
        assert!(!document.set_geometries(&[
            (
                text,
                Position { x: 10.0, y: 10.0 },
                Size {
                    width: 50.0,
                    height: 50.0
                }
            ),
            (
                note,
                Position { x: 200.0, y: 0.0 },
                Size {
                    width: 100.0,
                    height: 100.0
                }
            ),
        ]));
        assert_eq!(document.cards(), before.as_slice());

        assert!(document.set_geometries(&[
            (
                text,
                Position { x: 0.0, y: 0.0 },
                Size {
                    width: 140.0,
                    height: 60.0
                }
            ),
            (note, Position { x: 200.0, y: 0.0 }, MIN_MARKDOWN_CARD_SIZE),
        ]));
        let card = |document: &CanvasDocument, id| {
            document
                .cards()
                .iter()
                .find(|card| card.id == id)
                .unwrap()
                .clone()
        };
        assert_eq!(
            card(&document, text).size,
            Size {
                width: 140.0,
                height: 60.0
            }
        );
        assert_eq!(
            card(&document, note).position,
            Position { x: 200.0, y: 0.0 }
        );
        assert!(document.undo());
        assert_eq!(document.cards(), before.as_slice());
    }

    #[test]
    fn set_geometries_moves_folder_contents_with_the_folder() {
        let mut document = CanvasDocument::default();
        let a = document
            .add(Position { x: 0.0, y: 0.0 }, NewCard::Text("A"))
            .unwrap();
        let b = document
            .add(Position { x: 300.0, y: 0.0 }, NewCard::Text("B"))
            .unwrap();
        let folder = document.group(&HashSet::from([a, b]), 100.0).unwrap();
        let card = |document: &CanvasDocument, id| {
            document
                .cards()
                .iter()
                .find(|card| card.id == id)
                .unwrap()
                .clone()
        };
        let start = card(&document, folder);
        let start_a = card(&document, a).position;
        let size = start.size.scaled(2.0);
        // Doubling about the top-left corner moves the middle by half the old size.
        assert!(document.set_geometries(&[(folder, start.position, size)]));
        let moved_a = card(&document, a).position;
        assert_eq!(moved_a.x, start_a.x + start.size.width / 2.0);
        assert_eq!(moved_a.y, start_a.y + start.size.height / 2.0);
    }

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

    fn board_with_folder() -> (CanvasDocument, [Uuid; 3], Uuid) {
        let mut document = CanvasDocument::default();
        let cards = [0.0, 400.0, 800.0].map(|x| {
            document
                .add(Position { x, y: 0.0 }, NewCard::Text("Text"))
                .unwrap()
        });
        let folder = document
            .group(&HashSet::from([cards[0], cards[1]]), 0.0)
            .unwrap();
        (document, cards, folder)
    }

    fn contents(document: &CanvasDocument, folder: Uuid) -> Vec<Uuid> {
        document
            .top_level_cards()
            .into_iter()
            .find(|(card, _)| card.id == folder)
            .map(|(_, members)| members.iter().map(|card| card.id).collect())
            .unwrap()
    }

    #[test]
    fn grouped_cards_follow_their_folder_and_return_when_ungrouped() {
        let (mut document, cards, folder) = board_with_folder();
        assert_eq!(contents(&document, folder), cards[..2]);
        let center = &document.cards().last().unwrap().position;
        assert_eq!((center.x + 98.0, center.y + 98.0), (340.0, 85.0));

        let ids = HashSet::from([folder]);
        assert!(document.move_cards(&ids, Position { x: 10.0, y: 20.0 }));
        let mut reopened = CanvasDocument::read(&document.encode().unwrap()).unwrap();
        assert_eq!(reopened.ungroup(&ids), cards[..2]);
        let positions: Vec<_> = reopened
            .top_level_cards()
            .iter()
            .map(|(card, _)| (card.position.x, card.position.y))
            .collect();
        assert_eq!(positions, [(10.0, 20.0), (410.0, 20.0), (800.0, 0.0)]);
        assert!(reopened.undo());
        assert_eq!(contents(&reopened, folder), cards[..2]);

        assert!(document.remove_cards(&ids));
        assert_eq!(document.cards().len(), 1);
    }

    #[test]
    fn cards_move_in_and_out_of_folders() {
        let (mut document, cards, folder) = board_with_folder();
        assert!(document.add_to_folder(folder, &HashSet::from([cards[2], folder])));
        assert_eq!(contents(&document, folder), cards);
        assert!(!document.add_to_folder(cards[0], &HashSet::from([cards[2]])));

        let position = Position { x: -50.0, y: 60.0 };
        assert!(document.take_out_of_folder(cards[0], position));
        assert!(!document.take_out_of_folder(cards[0], position));
        assert_eq!(contents(&document, folder), cards[1..]);
        let front = document.top_level_cards().pop().unwrap().0;
        assert_eq!((front.id, front.position), (cards[0], position));

        assert!(document.rename_folder(folder, " Moodboard "));
        assert!(!document.rename_folder(folder, "  "));
        assert!(document.group(&HashSet::from([folder]), 0.0).is_none());
        let merged = document
            .group(&HashSet::from([folder, cards[0]]), 0.0)
            .unwrap();
        assert_eq!(contents(&document, merged), [cards[1], cards[2], cards[0]]);
        assert_eq!(document.cards().len(), 4);
        assert_eq!(document.cards()[3].field("title"), Some("Moodboard"));
    }

    #[test]
    fn copied_folders_bring_their_contents() {
        let (mut document, cards, folder) = board_with_folder();
        let copy = document.duplicate(folder).unwrap();
        let copies = contents(&document, copy);
        assert_eq!(copies.len(), 2);
        assert_eq!(contents(&document, folder), cards[..2]);

        let copied = document.cards().to_vec();
        let mut target = CanvasDocument::default();
        let origin = Position { x: 5.0, y: 5.0 };
        target
            .paste(
                copied
                    .iter()
                    .filter(|card| card.id == folder || cards[..2].contains(&card.id))
                    .cloned()
                    .collect(),
                origin,
            )
            .unwrap();
        let top_level = target.top_level_cards();
        assert_eq!(top_level.len(), 1);
        assert_eq!((top_level[0].0.position, top_level[0].1.len()), (origin, 2));

        // A card copied out of a folder lands on the canvas.
        let mut target = CanvasDocument::default();
        target.paste(vec![copied[0].clone()], origin).unwrap();
        assert_eq!(target.cards()[0].position, origin);
        assert!(target.cards()[0].field("folderId").is_none());
    }

    #[test]
    fn new_folders_match_the_size_of_their_cards() {
        let group_width = |scales: &[f64], minimum_width| {
            let mut document = CanvasDocument::default();
            let ids = scales
                .iter()
                .map(|&scale| {
                    document
                        .add_scaled(Position { x: 0.0, y: 0.0 }, NewCard::Text("Text"), scale)
                        .unwrap()
                })
                .collect();
            document.group(&ids, minimum_width).unwrap();
            let size = document.cards().last().unwrap().size;
            assert!((size.width - size.height).abs() < 1e-9);
            size.width.round()
        };
        assert_eq!(group_width(&[1.0, 1.0], 100.0), 196.0);
        // One unusually large card does not decide the size.
        assert_eq!(group_width(&[1.0, 1.0, 20.0], 100.0), 196.0);
        assert_eq!(group_width(&[5.0, 5.0, 1.0], 100.0), 980.0);
        assert_eq!(group_width(&[1.0], 1000.0), 1000.0);
    }

    #[test]
    fn scaled_cards_keep_their_proportions() {
        let mut document = CanvasDocument::default();
        let position = Position { x: 0.0, y: 0.0 };
        let id = document
            .add_scaled(position, NewCard::Web("https://example.com"), 0.25)
            .unwrap();
        document.add_scaled(position, NewCard::Folder, 5.0).unwrap();
        assert!(document
            .add_scaled(position, NewCard::Folder, 0.0)
            .is_none());

        let mut reopened = CanvasDocument::read(&document.encode().unwrap()).unwrap();
        let [web, folder] = reopened.cards() else {
            panic!("expected two cards");
        };
        assert_eq!((web.size.width, web.content_scale()), (200.0, 0.25));
        assert_eq!((folder.size.width, folder.content_scale()), (980.0, 1.0));
        assert!(reopened.set_geometry(id, position, MIN_WEB_CARD_SIZE.scaled(0.25)));
        assert!(!reopened.set_geometry(id, position, MIN_WEB_CARD_SIZE.scaled(0.2)));
    }

    #[test]
    fn layer_steps_skip_cards_inside_folders() {
        let (mut document, cards, folder) = board_with_folder();
        assert!(document.reorder_step(folder, false));
        let layers: Vec<_> = document
            .top_level_cards()
            .iter()
            .map(|(card, _)| card.id)
            .collect();
        assert_eq!(layers, [folder, cards[2]]);
        assert_eq!(contents(&document, folder), cards[..2]);
        assert!(!document.reorder_step(folder, false));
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
    fn updates_markdown_card_scroll_anchor() {
        let mut document = CanvasDocument::default();
        let id = document
            .add(
                Position { x: 0.0, y: 0.0 },
                NewCard::File {
                    kind: "markdown",
                    relative_path: "notes/demo.md",
                },
            )
            .unwrap();
        assert_eq!(document.cards()[0].scroll_anchor(), None);
        for invalid in [
            json!({ "position": -1, "offset": 0 }),
            json!({ "position": 3, "offset": -2 }),
            json!({ "position": 3 }),
            json!(12),
        ] {
            assert!(!document.update_markdown_card(
                id,
                Map::from_iter([("scrollAnchor".into(), invalid)]),
            ));
        }
        assert!(document.update_markdown_card(
            id,
            Map::from_iter([("scrollAnchor".into(), json!({ "position": 42, "offset": 7.5 }))]),
        ));
        let anchor = ScrollAnchor { position: 42, offset: 7.5 };
        assert_eq!(document.cards()[0].scroll_anchor(), Some(anchor));
        let mut reopened = CanvasDocument::read(&document.encode().unwrap()).unwrap();
        assert_eq!(reopened.cards()[0].scroll_anchor(), Some(anchor));
        assert!(reopened.update_markdown_card(
            id,
            Map::from_iter([("scrollAnchor".into(), Value::Null)]),
        ));
        assert_eq!(reopened.cards()[0].scroll_anchor(), None);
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

    #[test]
    fn renames_text_link_web_and_folder_cards_with_undo() {
        let mut document = CanvasDocument::default();
        let pos = Position { x: 0.0, y: 0.0 };
        let text_id = document.add(pos, NewCard::Text("Body text")).unwrap();
        let link_id = document.add(pos, NewCard::Link("https://example.com")).unwrap();
        let web_id = document.add(pos, NewCard::Web("https://example.org")).unwrap();
        let folder_id = document.add(pos, NewCard::Folder).unwrap();
        let image_id = document
            .add(
                pos,
                NewCard::File {
                    kind: "image",
                    relative_path: "assets/photo.png",
                },
            )
            .unwrap();

        assert!(!document.rename_card(text_id, "   "));
        assert!(document.rename_card(text_id, "  Notes  "));
        assert!(document.rename_card(link_id, "Reference"));
        assert!(document.rename_card(web_id, "Docs"));
        assert!(document.rename_card(folder_id, "Archive"));
        assert!(!document.rename_card(image_id, "Ignored"));

        assert_eq!(document.cards()[0].field("title"), Some("Notes"));
        assert_eq!(document.cards()[1].field("title"), Some("Reference"));
        assert_eq!(document.cards()[2].field("title"), Some("Docs"));
        assert_eq!(document.cards()[3].field("title"), Some("Archive"));
        assert_eq!(document.cards()[4].field("title"), None);

        assert!(document.undo());
        assert_eq!(document.cards()[3].field("title"), Some(DEFAULT_FOLDER_TITLE));
        assert!(document.redo());
        assert_eq!(document.cards()[3].field("title"), Some("Archive"));
    }

    #[test]
    fn replace_reference_updates_cards_and_history() {
        let mut document = CanvasDocument::default();
        let pos = Position { x: 10.0, y: 20.0 };
        let image_id = document
            .add(
                pos,
                NewCard::File {
                    kind: "image",
                    relative_path: "assets/photo.png",
                },
            )
            .unwrap();
        let note_id = document
            .add(
                pos,
                NewCard::File {
                    kind: "markdown",
                    relative_path: "notes/idea.md",
                },
            )
            .unwrap();
        document.mark_saved();

        let moved = HashSet::from([image_id]);
        assert!(document.move_cards(&moved, Position { x: 50.0, y: 0.0 }));
        assert!(document.replace_reference("assets/photo.png", "assets/sunset.png"));
        assert!(document.is_modified());
        assert_eq!(
            document.cards()[0].field("relativePath"),
            Some("assets/sunset.png")
        );

        // Undoing the earlier move must keep the renamed path rather than restoring the dead one.
        assert!(document.undo());
        assert_eq!(
            document.cards()[0].field("relativePath"),
            Some("assets/sunset.png")
        );
        assert!(document.redo());
        assert_eq!(
            document.cards()[0].field("relativePath"),
            Some("assets/sunset.png")
        );

        assert!(document.replace_reference_prefix("notes", "writing"));
        assert_eq!(
            document.cards().iter().find(|c| c.id == note_id).unwrap().field("relativePath"),
            Some("writing/idea.md")
        );
    }

    #[test]
    fn relink_card_is_undoable_and_preserves_other_fields() {
        let mut document = CanvasDocument::default();
        let pos = Position { x: 10.0, y: 20.0 };
        let image_id = document
            .add(
                pos,
                NewCard::File {
                    kind: "image",
                    relative_path: "missing/photo.png",
                },
            )
            .unwrap();
        let text_id = document.add(pos, NewCard::Text("Hello")).unwrap();
        let folder_id = document
            .group(&HashSet::from([image_id]), 120.0)
            .unwrap();
        document.board.objects[0]
            .fields
            .insert("rotation".into(), json!(15.0));
        document.mark_saved();

        // Rejects empty path, non-file cards, and no-op updates.
        assert!(!document.relink_card(image_id, ""));
        assert!(!document.relink_card(image_id, "missing/photo.png"));
        assert!(!document.relink_card(text_id, "notes/a.md"));
        assert!(!document.relink_card(folder_id, "notes/a.md"));
        assert!(!document.is_modified());

        // Valid relink updates relativePath in one undoable edit while preserving fields.
        assert!(document.relink_card(image_id, "media/recovered.png"));
        assert!(document.is_modified());
        let relinked = document.cards().iter().find(|c| c.id == image_id).unwrap();
        assert_eq!(relinked.field("relativePath"), Some("media/recovered.png"));
        assert_eq!(relinked.fields.get("rotation"), Some(&json!(15.0)));
        assert_eq!(relinked.folder_id(), Some(folder_id));

        assert!(document.undo());
        let undone = document.cards().iter().find(|c| c.id == image_id).unwrap();
        assert_eq!(undone.field("relativePath"), Some("missing/photo.png"));
        assert_eq!(undone.fields.get("rotation"), Some(&json!(15.0)));
        assert_eq!(undone.folder_id(), Some(folder_id));

        assert!(document.redo());
        let redone = document.cards().iter().find(|c| c.id == image_id).unwrap();
        assert_eq!(redone.field("relativePath"), Some("media/recovered.png"));
    }
}
