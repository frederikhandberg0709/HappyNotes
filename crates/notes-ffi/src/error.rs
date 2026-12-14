use std::fmt;

/// Typed error returned across the UniFFI boundary to Swift and Kotlin callers.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Error)]
pub enum NotesError {
    Message { detail: String },
    SessionNotFound { session_id: u64 },
    InvalidId { value: String },
}

impl fmt::Display for NotesError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Message { detail } => write!(f, "{detail}"),
            Self::SessionNotFound { session_id } => {
                write!(f, "Session {session_id} was not found or has been closed.")
            }
            Self::InvalidId { value } => write!(f, "Invalid UUID: {value}"),
        }
    }
}

impl std::error::Error for NotesError {}

impl From<String> for NotesError {
    fn from(detail: String) -> Self {
        Self::Message { detail }
    }
}

impl From<&str> for NotesError {
    fn from(detail: &str) -> Self {
        Self::Message {
            detail: detail.to_string(),
        }
    }
}

pub(crate) fn parse_uuid(raw: &str) -> Result<uuid::Uuid, NotesError> {
    uuid::Uuid::parse_str(raw.trim()).map_err(|_| NotesError::InvalidId {
        value: raw.to_string(),
    })
}
