use std::ops::Range;

/// Semantic token kinds produced by the syntax highlighter.
///
/// The numeric `#[repr(u8)]` values are passed across the FFI boundary to Qt.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
#[repr(u8)]
pub enum SyntaxTokenKind {
    Keyword = 1,
    Type = 2,
    String = 3,
    Number = 4,
    Comment = 5,
    Function = 6,
    Property = 7,
    Operator = 8,
    Macro = 9,
    Constant = 10,
    Tag = 11,
    DiffAdded = 12,
    DiffRemoved = 13,
    Delimiter = 14,
}

/// A highlighted token span within a code snippet, in UTF-8 byte offsets.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SyntaxToken {
    pub range: Range<usize>,
    pub kind: SyntaxTokenKind,
}

/// Metadata for a language supported by the code block picker and highlighter.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct LanguageInfo {
    /// Canonical identifier written after the opening code fence (empty for Plain Text).
    pub id: &'static str,
    /// Human-readable display label shown in the editor UI.
    pub display_name: &'static str,
    /// Alternative tags recognized in Markdown fences and language search.
    pub aliases: &'static [&'static str],
}

pub const SUPPORTED_LANGUAGES: &[LanguageInfo] = &[
    LanguageInfo {
        id: "",
        display_name: "Plain Text",
        aliases: &["text", "plaintext", "plain", "txt"],
    },
    LanguageInfo {
        id: "bash",
        display_name: "Bash",
        aliases: &["sh", "shell", "zsh", "console"],
    },
    LanguageInfo {
        id: "c",
        display_name: "C",
        aliases: &["h"],
    },
    LanguageInfo {
        id: "cpp",
        display_name: "C++",
        aliases: &["c++", "cc", "cxx", "hpp", "hh", "hxx"],
    },
    LanguageInfo {
        id: "csharp",
        display_name: "C#",
        aliases: &["cs", "c#"],
    },
    LanguageInfo {
        id: "css",
        display_name: "CSS",
        aliases: &["scss", "sass", "less"],
    },
    LanguageInfo {
        id: "dart",
        display_name: "Dart",
        aliases: &[],
    },
    LanguageInfo {
        id: "diff",
        display_name: "Diff",
        aliases: &["patch"],
    },
    LanguageInfo {
        id: "dockerfile",
        display_name: "Dockerfile",
        aliases: &["docker"],
    },
    LanguageInfo {
        id: "go",
        display_name: "Go",
        aliases: &["golang"],
    },
    LanguageInfo {
        id: "html",
        display_name: "HTML",
        aliases: &["htm", "xhtml"],
    },
    LanguageInfo {
        id: "java",
        display_name: "Java",
        aliases: &[],
    },
    LanguageInfo {
        id: "javascript",
        display_name: "JavaScript",
        aliases: &["js", "jsx", "mjs", "cjs"],
    },
    LanguageInfo {
        id: "json",
        display_name: "JSON",
        aliases: &["jsonc", "jsonl"],
    },
    LanguageInfo {
        id: "kotlin",
        display_name: "Kotlin",
        aliases: &["kt", "kts"],
    },
    LanguageInfo {
        id: "lua",
        display_name: "Lua",
        aliases: &[],
    },
    LanguageInfo {
        id: "markdown",
        display_name: "Markdown",
        aliases: &["md"],
    },
    LanguageInfo {
        id: "php",
        display_name: "PHP",
        aliases: &[],
    },
    LanguageInfo {
        id: "python",
        display_name: "Python",
        aliases: &["py", "python3"],
    },
    LanguageInfo {
        id: "qml",
        display_name: "QML",
        aliases: &[],
    },
    LanguageInfo {
        id: "ruby",
        display_name: "Ruby",
        aliases: &["rb"],
    },
    LanguageInfo {
        id: "rust",
        display_name: "Rust",
        aliases: &["rs"],
    },
    LanguageInfo {
        id: "sql",
        display_name: "SQL",
        aliases: &["postgres", "postgresql", "sqlite", "mysql"],
    },
    LanguageInfo {
        id: "swift",
        display_name: "Swift",
        aliases: &[],
    },
    LanguageInfo {
        id: "toml",
        display_name: "TOML",
        aliases: &[],
    },
    LanguageInfo {
        id: "typescript",
        display_name: "TypeScript",
        aliases: &["ts", "tsx", "mts", "cts"],
    },
    LanguageInfo {
        id: "xml",
        display_name: "XML",
        aliases: &["svg", "plist"],
    },
    LanguageInfo {
        id: "yaml",
        display_name: "YAML",
        aliases: &["yml"],
    },
    LanguageInfo {
        id: "zig",
        display_name: "Zig",
        aliases: &[],
    },
];

/// Look up a supported language by its canonical id, display name, or alias (case-insensitive).
pub fn resolve_language(tag: &str) -> Option<&'static LanguageInfo> {
    let trimmed = tag.trim();
    if trimmed.is_empty() {
        return Some(&SUPPORTED_LANGUAGES[0]);
    }
    SUPPORTED_LANGUAGES.iter().find(|info| {
        info.id.eq_ignore_ascii_case(trimmed)
            || info.display_name.eq_ignore_ascii_case(trimmed)
            || info
                .aliases
                .iter()
                .any(|alias| alias.eq_ignore_ascii_case(trimmed))
    })
}

/// Return the user-facing display label for a code fence language tag.
pub fn language_display_name(tag: &str) -> String {
    let trimmed = tag.trim();
    if let Some(info) = resolve_language(trimmed) {
        info.display_name.to_string()
    } else {
        trimmed.to_string()
    }
}

/// Return the canonical language id for a code fence language tag.
pub fn canonical_language_id(tag: &str) -> String {
    let trimmed = tag.trim();
    if let Some(info) = resolve_language(trimmed) {
        info.id.to_string()
    } else {
        trimmed.to_ascii_lowercase()
    }
}

/// Produce sorted, non-overlapping semantic syntax tokens for `code` in `language`.
pub fn highlight_code(code: &str, language: &str) -> Vec<SyntaxToken> {
    if code.is_empty() {
        return Vec::new();
    }
    let canonical = canonical_language_id(language);
    let mut tokens = match canonical.as_str() {
        "" => Vec::new(),
        "rust" => lex_clike(code, &RUST_SPEC),
        "python" => lex_python(code),
        "javascript" => lex_clike(code, &JS_SPEC),
        "typescript" => lex_clike(code, &TS_SPEC),
        "qml" => lex_clike(code, &QML_SPEC),
        "swift" => lex_clike(code, &SWIFT_SPEC),
        "c" => lex_clike(code, &C_SPEC),
        "cpp" => lex_clike(code, &CPP_SPEC),
        "csharp" => lex_clike(code, &CSHARP_SPEC),
        "java" => lex_clike(code, &JAVA_SPEC),
        "kotlin" => lex_clike(code, &KOTLIN_SPEC),
        "go" => lex_clike(code, &GO_SPEC),
        "dart" => lex_clike(code, &DART_SPEC),
        "zig" => lex_clike(code, &ZIG_SPEC),
        "php" => lex_clike(code, &PHP_SPEC),
        "ruby" => lex_ruby(code),
        "bash" => lex_shell(code),
        "dockerfile" => lex_dockerfile(code),
        "lua" => lex_lua(code),
        "sql" => lex_sql(code),
        "html" | "xml" => lex_markup(code),
        "css" => lex_css(code),
        "json" => lex_json(code),
        "yaml" => lex_yaml(code),
        "toml" => lex_toml(code),
        "markdown" => lex_markdown(code),
        "diff" => lex_diff(code),
        _ => Vec::new(),
    };

    // Defensive invariant enforcement: ensure tokens are valid, non-empty, sorted, non-overlapping.
    tokens.retain(|t| {
        t.range.start < t.range.end
            && t.range.end <= code.len()
            && code.is_char_boundary(t.range.start)
            && code.is_char_boundary(t.range.end)
    });
    tokens.sort_by_key(|t| (t.range.start, t.range.end));
    let mut deduped = Vec::with_capacity(tokens.len());
    let mut last_end = 0usize;
    for tok in tokens {
        if tok.range.start >= last_end {
            last_end = tok.range.end;
            deduped.push(tok);
        }
    }
    deduped
}

/// Color the syntax of an editable LaTeX formula without interpreting its commands.
pub fn highlight_math(body: &str) -> Vec<SyntaxToken> {
    let mut tokens = Vec::new();
    let mut chars = body.char_indices().peekable();
    while let Some((start, ch)) = chars.next() {
        let kind = match ch {
            '\\' => {
                if chars
                    .peek()
                    .is_some_and(|(_, next)| next.is_ascii_alphabetic())
                {
                    while chars
                        .next_if(|(_, next)| next.is_ascii_alphabetic())
                        .is_some()
                    {}
                } else {
                    chars.next_if(|(_, next)| !matches!(next, '\r' | '\n'));
                }
                SyntaxTokenKind::Function
            }
            '0'..='9' | '.'
                if ch != '.' || chars.peek().is_some_and(|(_, next)| next.is_ascii_digit()) =>
            {
                while chars.next_if(|(_, next)| next.is_ascii_digit()).is_some() {}
                if ch != '.' && chars.next_if(|(_, next)| *next == '.').is_some() {
                    while chars.next_if(|(_, next)| next.is_ascii_digit()).is_some() {}
                }
                SyntaxTokenKind::Number
            }
            '%' => {
                while chars
                    .next_if(|(_, next)| !matches!(next, '\r' | '\n'))
                    .is_some()
                {}
                SyntaxTokenKind::Comment
            }
            '{' | '}' | '[' | ']' | '(' | ')' | '_' | '^' | '&' => SyntaxTokenKind::Delimiter,
            _ => continue,
        };
        let end = chars.peek().map_or(body.len(), |&(index, _)| index);
        tokens.push(SyntaxToken {
            range: start..end,
            kind,
        });
    }
    tokens
}

struct CLikeSpec {
    keywords: &'static [&'static str],
    types: &'static [&'static str],
    constants: &'static [&'static str],
    nested_block_comments: bool,
    backtick_strings: bool,
    triple_double_strings: bool,
    hash_comments: bool,
    hash_directives: bool,
    at_attributes: bool,
    rust_features: bool,
    php_vars: bool,
    single_quote_strings: bool,
}

const RUST_SPEC: CLikeSpec = CLikeSpec {
    keywords: &[
        "as", "async", "await", "break", "const", "continue", "crate", "dyn", "else", "enum",
        "extern", "fn", "for", "if", "impl", "in", "let", "loop", "match", "mod", "move", "mut",
        "pub", "ref", "return", "static", "struct", "super", "trait", "type", "unsafe", "use",
        "where", "while", "yield",
    ],
    types: &[
        "bool", "char", "str", "i8", "i16", "i32", "i64", "i128", "isize", "u8", "u16", "u32",
        "u64", "u128", "usize", "f32", "f64", "Self", "String", "Vec", "Option", "Result", "Box",
        "Rc", "Arc", "HashMap", "HashSet", "BTreeMap", "BTreeSet", "Path", "PathBuf", "Pin",
        "Range", "Cow",
    ],
    constants: &["true", "false", "self", "Some", "None", "Ok", "Err"],
    nested_block_comments: true,
    backtick_strings: false,
    triple_double_strings: false,
    hash_comments: false,
    hash_directives: false,
    at_attributes: false,
    rust_features: true,
    php_vars: false,
    single_quote_strings: false,
};

const JS_SPEC: CLikeSpec = CLikeSpec {
    keywords: &[
        "async", "await", "break", "case", "catch", "class", "const", "continue", "debugger",
        "default", "delete", "do", "else", "export", "extends", "finally", "for", "from",
        "function", "get", "if", "import", "in", "instanceof", "let", "new", "of", "return", "set",
        "static", "super", "switch", "throw", "try", "typeof", "var", "void", "while", "with",
        "yield",
    ],
    types: &[
        "Array", "BigInt", "Boolean", "Date", "Error", "Function", "Map", "Math", "Number",
        "Object", "Promise", "RegExp", "Set", "String", "Symbol", "WeakMap", "WeakSet", "JSON",
        "console", "window", "document",
    ],
    constants: &["true", "false", "null", "undefined", "NaN", "Infinity", "this"],
    nested_block_comments: false,
    backtick_strings: true,
    triple_double_strings: false,
    hash_comments: false,
    hash_directives: false,
    at_attributes: true,
    rust_features: false,
    php_vars: false,
    single_quote_strings: true,
};

const TS_SPEC: CLikeSpec = CLikeSpec {
    keywords: &[
        "abstract", "as", "asserts", "async", "await", "break", "case", "catch", "class", "const",
        "continue", "debugger", "declare", "default", "delete", "do", "else", "enum", "export",
        "extends", "finally", "for", "from", "function", "get", "if", "implements", "import", "in",
        "infer", "instanceof", "interface", "is", "keyof", "let", "module", "namespace", "new",
        "of", "override", "private", "protected", "public", "readonly", "return", "satisfies",
        "set", "static", "super", "switch", "throw", "try", "type", "typeof", "var", "void",
        "while", "with", "yield",
    ],
    types: &[
        "any", "bigint", "boolean", "never", "number", "object", "string", "symbol", "unknown",
        "void", "Array", "Date", "Error", "Map", "Promise", "Record", "Partial", "Required",
        "Readonly", "Pick", "Omit", "Set", "RegExp", "JSON", "Math", "console",
    ],
    constants: &["true", "false", "null", "undefined", "NaN", "Infinity", "this"],
    nested_block_comments: false,
    backtick_strings: true,
    triple_double_strings: false,
    hash_comments: false,
    hash_directives: false,
    at_attributes: true,
    rust_features: false,
    php_vars: false,
    single_quote_strings: true,
};

const QML_SPEC: CLikeSpec = CLikeSpec {
    keywords: &[
        "alias", "as", "async", "await", "break", "case", "catch", "component", "const",
        "continue", "default", "delete", "do", "else", "enum", "finally", "for", "function", "if",
        "import", "in", "instanceof", "let", "new", "of", "on", "pragma", "property", "readonly",
        "required", "return", "signal", "switch", "throw", "try", "typeof", "var", "void", "while",
    ],
    types: &[
        "bool", "color", "date", "double", "font", "int", "list", "point", "real", "rect", "size",
        "string", "url", "var", "vector2d", "vector3d", "Item", "Rectangle", "Text", "Label",
        "Button", "MouseArea", "Repeater", "ListView", "Column", "Row", "ColumnLayout",
        "RowLayout", "GridLayout", "Flickable", "ScrollView", "Popup", "Dialog", "Menu",
        "MenuItem", "Action", "Timer", "Canvas", "Image", "TextEdit", "TextArea", "TextField",
        "Qt", "Math", "console",
    ],
    constants: &["true", "false", "null", "undefined", "parent", "this"],
    nested_block_comments: false,
    backtick_strings: true,
    triple_double_strings: false,
    hash_comments: false,
    hash_directives: false,
    at_attributes: false,
    rust_features: false,
    php_vars: false,
    single_quote_strings: true,
};

const SWIFT_SPEC: CLikeSpec = CLikeSpec {
    keywords: &[
        "actor", "as", "associatedtype", "async", "await", "break", "case", "catch", "class",
        "continue", "default", "defer", "deinit", "do", "else", "enum", "extension", "fallthrough",
        "fileprivate", "for", "func", "guard", "if", "import", "in", "indirect", "infix", "init",
        "inout", "internal", "is", "isolated", "lazy", "let", "mutating", "nonisolated",
        "nonmutating", "open", "operator", "optional", "override", "postfix", "prefix", "private",
        "protocol", "public", "repeat", "required", "rethrows", "return", "some", "static",
        "struct", "subscript", "super", "switch", "throw", "throws", "try", "typealias", "unowned",
        "var", "weak", "where", "while", "any",
    ],
    types: &[
        "Any", "AnyObject", "Array", "Bool", "Character", "Data", "Date", "Dictionary", "Double",
        "Error", "Float", "Int", "Int8", "Int16", "Int32", "Int64", "Optional", "Result", "Self",
        "Set", "String", "Substring", "UInt", "URL", "UUID", "Void",
    ],
    constants: &["true", "false", "nil", "self"],
    nested_block_comments: true,
    backtick_strings: false,
    triple_double_strings: true,
    hash_comments: false,
    hash_directives: true,
    at_attributes: true,
    rust_features: false,
    php_vars: false,
    single_quote_strings: false,
};

const C_SPEC: CLikeSpec = CLikeSpec {
    keywords: &[
        "auto", "break", "case", "const", "continue", "default", "do", "else", "enum", "extern",
        "for", "goto", "if", "inline", "register", "restrict", "return", "sizeof", "static",
        "struct", "switch", "typedef", "union", "volatile", "while",
    ],
    types: &[
        "void", "char", "short", "int", "long", "float", "double", "signed", "unsigned", "bool",
        "size_t", "ssize_t", "ptrdiff_t", "int8_t", "int16_t", "int32_t", "int64_t", "uint8_t",
        "uint16_t", "uint32_t", "uint64_t", "FILE",
    ],
    constants: &["true", "false", "NULL", "EOF"],
    nested_block_comments: false,
    backtick_strings: false,
    triple_double_strings: false,
    hash_comments: false,
    hash_directives: true,
    at_attributes: false,
    rust_features: false,
    php_vars: false,
    single_quote_strings: true,
};

const CPP_SPEC: CLikeSpec = CLikeSpec {
    keywords: &[
        "alignas", "alignof", "auto", "break", "case", "catch", "class", "co_await", "co_return",
        "co_yield", "concept", "const", "const_cast", "consteval", "constexpr", "constinit",
        "continue", "decltype", "default", "delete", "do", "dynamic_cast", "else", "enum",
        "explicit", "export", "extern", "final", "for", "friend", "goto", "if", "inline",
        "mutable", "namespace", "new", "noexcept", "operator", "override", "private", "protected",
        "public", "reinterpret_cast", "requires", "return", "sizeof", "static", "static_assert",
        "static_cast", "struct", "switch", "template", "throw", "try", "typedef", "typeid",
        "typename", "union", "using", "virtual", "volatile", "while",
    ],
    types: &[
        "void", "bool", "char", "char8_t", "char16_t", "char32_t", "wchar_t", "short", "int",
        "long", "float", "double", "signed", "unsigned", "size_t", "int32_t", "int64_t",
        "uint32_t", "uint64_t", "string", "string_view", "vector", "map", "unordered_map", "set",
        "optional", "variant", "unique_ptr", "shared_ptr", "QString", "QColor", "QVariant",
        "QObject", "QTextDocument", "QTextBlock", "QTextCursor", "QFont",
    ],
    constants: &["true", "false", "nullptr", "NULL", "this"],
    nested_block_comments: false,
    backtick_strings: false,
    triple_double_strings: false,
    hash_comments: false,
    hash_directives: true,
    at_attributes: false,
    rust_features: false,
    php_vars: false,
    single_quote_strings: true,
};

const CSHARP_SPEC: CLikeSpec = CLikeSpec {
    keywords: &[
        "abstract", "as", "async", "await", "base", "break", "case", "catch", "checked", "class",
        "const", "continue", "default", "delegate", "do", "else", "enum", "event", "explicit",
        "extern", "finally", "fixed", "for", "foreach", "get", "goto", "if", "implicit", "in",
        "init", "interface", "internal", "is", "lock", "namespace", "new", "operator", "out",
        "override", "params", "partial", "private", "protected", "public", "readonly", "record",
        "ref", "required", "return", "sealed", "set", "sizeof", "stackalloc", "static", "struct",
        "switch", "throw", "try", "typeof", "unchecked", "unsafe", "using", "var", "virtual",
        "volatile", "when", "where", "while", "with", "yield",
    ],
    types: &[
        "bool", "byte", "char", "decimal", "double", "dynamic", "float", "int", "long", "nint",
        "nuint", "object", "sbyte", "short", "string", "uint", "ulong", "ushort", "void", "List",
        "Dictionary", "Task", "String", "Console",
    ],
    constants: &["true", "false", "null", "this"],
    nested_block_comments: false,
    backtick_strings: false,
    triple_double_strings: true,
    hash_comments: false,
    hash_directives: true,
    at_attributes: false,
    rust_features: false,
    php_vars: false,
    single_quote_strings: true,
};

const JAVA_SPEC: CLikeSpec = CLikeSpec {
    keywords: &[
        "abstract", "assert", "break", "case", "catch", "class", "const", "continue", "default",
        "do", "else", "enum", "extends", "final", "finally", "for", "goto", "if", "implements",
        "import", "instanceof", "interface", "native", "new", "non-sealed", "package", "permits",
        "private", "protected", "public", "record", "return", "sealed", "static", "strictfp",
        "super", "switch", "synchronized", "throw", "throws", "transient", "try", "var",
        "volatile", "while", "yield",
    ],
    types: &[
        "boolean", "byte", "char", "double", "float", "int", "long", "short", "void", "String",
        "Object", "Integer", "Long", "Double", "Boolean", "List", "Map", "Set", "Optional",
        "System",
    ],
    constants: &["true", "false", "null", "this"],
    nested_block_comments: false,
    backtick_strings: false,
    triple_double_strings: true,
    hash_comments: false,
    hash_directives: false,
    at_attributes: true,
    rust_features: false,
    php_vars: false,
    single_quote_strings: true,
};

const KOTLIN_SPEC: CLikeSpec = CLikeSpec {
    keywords: &[
        "abstract", "actual", "annotation", "as", "break", "by", "catch", "class", "companion",
        "const", "constructor", "continue", "crossinline", "data", "delegate", "do", "else",
        "enum", "expect", "external", "final", "finally", "for", "fun", "get", "if", "import",
        "in", "infix", "init", "inline", "inner", "interface", "internal", "is", "lateinit",
        "noinline", "object", "open", "operator", "out", "override", "package", "private",
        "protected", "public", "reified", "return", "sealed", "set", "super", "suspend",
        "tailrec", "throw", "try", "typealias", "typeof", "val", "value", "var", "vararg", "when",
        "where", "while",
    ],
    types: &[
        "Any", "Boolean", "Byte", "Char", "Double", "Float", "Int", "List", "Long", "Map",
        "MutableList", "MutableMap", "Nothing", "Set", "Short", "String", "Unit",
    ],
    constants: &["true", "false", "null", "this"],
    nested_block_comments: true,
    backtick_strings: false,
    triple_double_strings: true,
    hash_comments: false,
    hash_directives: false,
    at_attributes: true,
    rust_features: false,
    php_vars: false,
    single_quote_strings: true,
};

const GO_SPEC: CLikeSpec = CLikeSpec {
    keywords: &[
        "break", "case", "chan", "const", "continue", "default", "defer", "else", "fallthrough",
        "for", "func", "go", "goto", "if", "import", "interface", "map", "package", "range",
        "return", "select", "struct", "switch", "type", "var",
    ],
    types: &[
        "any", "bool", "byte", "comparable", "complex64", "complex128", "error", "float32",
        "float64", "int", "int8", "int16", "int32", "int64", "rune", "string", "uint", "uint8",
        "uint16", "uint32", "uint64", "uintptr",
    ],
    constants: &["true", "false", "nil", "iota"],
    nested_block_comments: false,
    backtick_strings: true,
    triple_double_strings: false,
    hash_comments: false,
    hash_directives: false,
    at_attributes: false,
    rust_features: false,
    php_vars: false,
    single_quote_strings: true,
};

const DART_SPEC: CLikeSpec = CLikeSpec {
    keywords: &[
        "abstract", "as", "assert", "async", "await", "base", "break", "case", "catch", "class",
        "const", "continue", "covariant", "default", "deferred", "do", "else", "enum", "export",
        "extends", "extension", "external", "factory", "final", "finally", "for", "get", "hide",
        "if", "implements", "import", "in", "interface", "is", "late", "library", "mixin", "new",
        "on", "operator", "part", "required", "rethrow", "return", "sealed", "set", "show",
        "static", "super", "switch", "sync", "throw", "try", "typedef", "var", "when", "while",
        "with", "yield",
    ],
    types: &[
        "bool", "double", "dynamic", "int", "num", "void", "String", "List", "Map", "Set",
        "Future", "Stream", "Object", "Never", "Widget",
    ],
    constants: &["true", "false", "null", "this"],
    nested_block_comments: false,
    backtick_strings: false,
    triple_double_strings: true,
    hash_comments: false,
    hash_directives: false,
    at_attributes: true,
    rust_features: false,
    php_vars: false,
    single_quote_strings: true,
};

const ZIG_SPEC: CLikeSpec = CLikeSpec {
    keywords: &[
        "addrspace", "align", "allowzero", "and", "anyframe", "anytype", "asm", "async", "await",
        "break", "callconv", "catch", "comptime", "const", "continue", "defer", "else", "enum",
        "errdefer", "error", "export", "extern", "fn", "for", "if", "inline", "linksection",
        "noalias", "noinline", "nosuspend", "opaque", "or", "orelse", "packed", "pub", "resume",
        "return", "struct", "suspend", "switch", "test", "threadlocal", "try", "union", "usingnamespace",
        "var", "volatile", "while",
    ],
    types: &[
        "bool", "void", "noreturn", "type", "anyerror", "comptime_int", "comptime_float", "usize",
        "isize", "u8", "u16", "u32", "u64", "u128", "i8", "i16", "i32", "i64", "i128", "f16",
        "f32", "f64", "f128", "c_int", "c_uint", "c_char",
    ],
    constants: &["true", "false", "null", "undefined"],
    nested_block_comments: false,
    backtick_strings: false,
    triple_double_strings: false,
    hash_comments: false,
    hash_directives: false,
    at_attributes: true,
    rust_features: false,
    php_vars: false,
    single_quote_strings: true,
};

const PHP_SPEC: CLikeSpec = CLikeSpec {
    keywords: &[
        "abstract", "and", "array", "as", "break", "callable", "case", "catch", "class", "clone",
        "const", "continue", "declare", "default", "do", "echo", "else", "elseif", "empty",
        "endfor", "endforeach", "endif", "endswitch", "endwhile", "enum", "extends", "final",
        "finally", "fn", "for", "foreach", "function", "global", "goto", "if", "implements",
        "include", "include_once", "instanceof", "interface", "isset", "list", "match",
        "namespace", "new", "or", "print", "private", "protected", "public", "readonly", "require",
        "require_once", "return", "static", "switch", "throw", "trait", "try", "unset", "use",
        "var", "while", "xor", "yield",
    ],
    types: &[
        "int", "float", "string", "bool", "array", "object", "void", "mixed", "never", "iterable",
        "self", "parent",
    ],
    constants: &["true", "false", "null", "TRUE", "FALSE", "NULL"],
    nested_block_comments: false,
    backtick_strings: true,
    triple_double_strings: false,
    hash_comments: true,
    hash_directives: false,
    at_attributes: false,
    rust_features: false,
    php_vars: true,
    single_quote_strings: true,
};

fn is_ident_start(b: u8) -> bool {
    b.is_ascii_alphabetic() || b == b'_'
}

fn is_ident_continue(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_'
}

fn skip_line(bytes: &[u8], mut i: usize) -> usize {
    while i < bytes.len() && bytes[i] != b'\n' && bytes[i] != b'\r' {
        i += 1;
    }
    i
}

fn scan_block_comment(bytes: &[u8], start: usize, nested: bool) -> usize {
    let mut i = start + 2;
    let mut depth = 1usize;
    while i < bytes.len() && depth > 0 {
        if nested && i + 1 < bytes.len() && bytes[i] == b'/' && bytes[i + 1] == b'*' {
            depth += 1;
            i += 2;
        } else if i + 1 < bytes.len() && bytes[i] == b'*' && bytes[i + 1] == b'/' {
            depth -= 1;
            i += 2;
        } else {
            i += 1;
        }
    }
    i
}

fn scan_quoted(bytes: &[u8], start: usize, quote: u8, allow_multiline: bool) -> usize {
    let mut i = start + 1;
    while i < bytes.len() {
        let b = bytes[i];
        if b == b'\\' {
            i += 1;
            if i < bytes.len() {
                i += 1;
            }
            continue;
        }
        if !allow_multiline && (b == b'\n' || b == b'\r') {
            return i;
        }
        if b == quote {
            return i + 1;
        }
        i += 1;
    }
    i
}

fn scan_triple_quoted(bytes: &[u8], start: usize, quote: u8) -> usize {
    let mut i = start + 3;
    while i < bytes.len() {
        if bytes[i] == b'\\' {
            i += 2;
            continue;
        }
        if i + 2 < bytes.len()
            && bytes[i] == quote
            && bytes[i + 1] == quote
            && bytes[i + 2] == quote
        {
            return i + 3;
        }
        i += 1;
    }
    bytes.len()
}

fn scan_rust_raw_string(bytes: &[u8], start: usize) -> Option<usize> {
    let mut i = start;
    if bytes.get(i) == Some(&b'b') || bytes.get(i) == Some(&b'c') {
        i += 1;
    }
    if bytes.get(i) != Some(&b'r') {
        return None;
    }
    i += 1;
    let mut hashes = 0usize;
    while i < bytes.len() && bytes[i] == b'#' {
        hashes += 1;
        i += 1;
    }
    if bytes.get(i) != Some(&b'"') {
        return None;
    }
    i += 1;
    while i < bytes.len() {
        if bytes[i] == b'"' {
            let mut matched = 0usize;
            while matched < hashes && i + 1 + matched < bytes.len() && bytes[i + 1 + matched] == b'#'
            {
                matched += 1;
            }
            if matched == hashes {
                return Some(i + 1 + hashes);
            }
        }
        i += 1;
    }
    Some(bytes.len())
}

fn scan_number(bytes: &[u8], start: usize) -> usize {
    let mut i = start;
    if bytes[i] == b'0' && i + 1 < bytes.len() {
        match bytes[i + 1] {
            b'x' | b'X' => {
                i += 2;
                while i < bytes.len() && (bytes[i].is_ascii_hexdigit() || bytes[i] == b'_') {
                    i += 1;
                }
                return scan_number_suffix(bytes, i);
            }
            b'b' | b'B' => {
                i += 2;
                while i < bytes.len() && (matches!(bytes[i], b'0' | b'1' | b'_')) {
                    i += 1;
                }
                return scan_number_suffix(bytes, i);
            }
            b'o' | b'O' => {
                i += 2;
                while i < bytes.len() && ((b'0'..=b'7').contains(&bytes[i]) || bytes[i] == b'_') {
                    i += 1;
                }
                return scan_number_suffix(bytes, i);
            }
            _ => {}
        }
    }
    while i < bytes.len() && (bytes[i].is_ascii_digit() || bytes[i] == b'_') {
        i += 1;
    }
    if i + 1 < bytes.len() && bytes[i] == b'.' && bytes[i + 1].is_ascii_digit() {
        i += 1;
        while i < bytes.len() && (bytes[i].is_ascii_digit() || bytes[i] == b'_') {
            i += 1;
        }
    }
    if i < bytes.len() && matches!(bytes[i], b'e' | b'E') {
        let mut j = i + 1;
        if j < bytes.len() && matches!(bytes[j], b'+' | b'-') {
            j += 1;
        }
        if j < bytes.len() && bytes[j].is_ascii_digit() {
            i = j;
            while i < bytes.len() && (bytes[i].is_ascii_digit() || bytes[i] == b'_') {
                i += 1;
            }
        }
    }
    scan_number_suffix(bytes, i)
}

fn scan_number_suffix(bytes: &[u8], mut i: usize) -> usize {
    while i < bytes.len() && (bytes[i].is_ascii_alphanumeric() || bytes[i] == b'_') {
        i += 1;
    }
    i
}

fn next_non_ws_byte(bytes: &[u8], mut i: usize) -> Option<u8> {
    while i < bytes.len() && matches!(bytes[i], b' ' | b'\t') {
        i += 1;
    }
    bytes.get(i).copied()
}

fn is_screaming_const(ident: &str) -> bool {
    ident.len() >= 2
        && ident.bytes().any(|b| b.is_ascii_uppercase())
        && ident
            .bytes()
            .all(|b| b.is_ascii_uppercase() || b.is_ascii_digit() || b == b'_')
}

fn is_pascal_type(ident: &str) -> bool {
    let bytes = ident.as_bytes();
    bytes.len() >= 2
        && bytes[0].is_ascii_uppercase()
        && bytes[1..].iter().any(|b| b.is_ascii_lowercase())
}

fn lex_clike(code: &str, spec: &CLikeSpec) -> Vec<SyntaxToken> {
    let bytes = code.as_bytes();
    let mut tokens = Vec::new();
    let mut i = 0usize;
    let mut at_line_start = true;
    let mut expect_fn_name = false;

    while i < bytes.len() {
        let b = bytes[i];
        if b == b'\n' || b == b'\r' {
            at_line_start = true;
            i += 1;
            continue;
        }
        if b == b' ' || b == b'\t' {
            i += 1;
            continue;
        }

        // Line comment `//`
        if b == b'/' && bytes.get(i + 1) == Some(&b'/') {
            let end = skip_line(bytes, i);
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::Comment,
            });
            i = end;
            at_line_start = false;
            continue;
        }

        // Block comment `/* ... */`
        if b == b'/' && bytes.get(i + 1) == Some(&b'*') {
            let end = scan_block_comment(bytes, i, spec.nested_block_comments);
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::Comment,
            });
            i = end;
            at_line_start = false;
            continue;
        }

        // Hash comments (PHP)
        if spec.hash_comments && b == b'#' {
            let end = skip_line(bytes, i);
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::Comment,
            });
            i = end;
            at_line_start = false;
            continue;
        }

        // Rust attributes `#[...]` / `#![...]`
        if spec.rust_features && b == b'#' {
            let mut j = i + 1;
            if bytes.get(j) == Some(&b'!') {
                j += 1;
            }
            if bytes.get(j) == Some(&b'[') {
                let mut depth = 1usize;
                j += 1;
                while j < bytes.len() && depth > 0 {
                    match bytes[j] {
                        b'[' => depth += 1,
                        b']' => depth -= 1,
                        b'"' => {
                            j = scan_quoted(bytes, j, b'"', false);
                            continue;
                        }
                        _ => {}
                    }
                    j += 1;
                }
                tokens.push(SyntaxToken {
                    range: i..j,
                    kind: SyntaxTokenKind::Macro,
                });
                i = j;
                at_line_start = false;
                continue;
            }
        }

        // Preprocessor / `#directive`
        if spec.hash_directives && b == b'#' {
            let mut j = i + 1;
            while j < bytes.len() && matches!(bytes[j], b' ' | b'\t') {
                j += 1;
            }
            let name_start = j;
            while j < bytes.len() && is_ident_continue(bytes[j]) {
                j += 1;
            }
            if j > name_start && (at_line_start || !spec.hash_comments) {
                tokens.push(SyntaxToken {
                    range: i..j,
                    kind: SyntaxTokenKind::Macro,
                });
                i = j;
                at_line_start = false;
                continue;
            }
        }

        // `@decorator` / `@Attribute` / Zig `@builtin`
        if spec.at_attributes && b == b'@' && bytes.get(i + 1).is_some_and(|&c| is_ident_start(c)) {
            let mut j = i + 1;
            while j < bytes.len() && is_ident_continue(bytes[j]) {
                j += 1;
            }
            tokens.push(SyntaxToken {
                range: i..j,
                kind: SyntaxTokenKind::Macro,
            });
            i = j;
            at_line_start = false;
            continue;
        }

        // PHP `$variable`
        if spec.php_vars && b == b'$' && bytes.get(i + 1).is_some_and(|&c| is_ident_start(c)) {
            let mut j = i + 1;
            while j < bytes.len() && is_ident_continue(bytes[j]) {
                j += 1;
            }
            tokens.push(SyntaxToken {
                range: i..j,
                kind: SyntaxTokenKind::Property,
            });
            i = j;
            at_line_start = false;
            continue;
        }

        // Rust raw strings `r#"..."#` / `br#"..."#`
        if spec.rust_features {
            if let Some(end) = scan_rust_raw_string(bytes, i) {
                tokens.push(SyntaxToken {
                    range: i..end,
                    kind: SyntaxTokenKind::String,
                });
                i = end;
                at_line_start = false;
                continue;
            }
        }

        // Triple double-quoted strings `"""..."""`
        if spec.triple_double_strings
            && b == b'"'
            && bytes.get(i + 1) == Some(&b'"')
            && bytes.get(i + 2) == Some(&b'"')
        {
            let end = scan_triple_quoted(bytes, i, b'"');
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::String,
            });
            i = end;
            at_line_start = false;
            continue;
        }

        // Double-quoted strings
        if b == b'"' {
            let end = scan_quoted(bytes, i, b'"', false);
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::String,
            });
            i = end;
            at_line_start = false;
            continue;
        }

        // Backtick strings (JS/TS/Go/QML/PHP)
        if spec.backtick_strings && b == b'`' {
            let end = scan_quoted(bytes, i, b'`', true);
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::String,
            });
            i = end;
            at_line_start = false;
            continue;
        }

        // Single-quoted strings / char literals / Rust lifetimes
        if b == b'\'' {
            if spec.rust_features {
                // Distinguish char literal `'a'` / `'\n'` from lifetime `'a` / `'static`.
                if let Some(char_end) = scan_rust_char_literal(bytes, i) {
                    tokens.push(SyntaxToken {
                        range: i..char_end,
                        kind: SyntaxTokenKind::String,
                    });
                    i = char_end;
                } else if bytes.get(i + 1).is_some_and(|&c| is_ident_start(c)) {
                    let mut j = i + 1;
                    while j < bytes.len() && is_ident_continue(bytes[j]) {
                        j += 1;
                    }
                    tokens.push(SyntaxToken {
                        range: i..j,
                        kind: SyntaxTokenKind::Type,
                    });
                    i = j;
                } else {
                    i += 1;
                }
                at_line_start = false;
                continue;
            } else if spec.single_quote_strings {
                let end = scan_quoted(bytes, i, b'\'', false);
                tokens.push(SyntaxToken {
                    range: i..end,
                    kind: SyntaxTokenKind::String,
                });
                i = end;
                at_line_start = false;
                continue;
            }
        }

        // Numbers
        if b.is_ascii_digit() {
            let end = scan_number(bytes, i);
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::Number,
            });
            i = end;
            at_line_start = false;
            continue;
        }

        // Identifiers, keywords, types, macros, functions
        if is_ident_start(b) {
            let mut j = i + 1;
            while j < bytes.len() && is_ident_continue(bytes[j]) {
                j += 1;
            }
            let ident = &code[i..j];

            if spec.rust_features && bytes.get(j) == Some(&b'!') {
                // Macro invocation `println!` (avoid `!=`).
                if bytes.get(j + 1) != Some(&b'=') {
                    tokens.push(SyntaxToken {
                        range: i..j + 1,
                        kind: SyntaxTokenKind::Macro,
                    });
                    i = j + 1;
                    at_line_start = false;
                    continue;
                }
            }

            let is_fn_decl_kw = matches!(ident, "fn" | "func" | "fun" | "function");
            let kind = if spec.keywords.contains(&ident) {
                Some(SyntaxTokenKind::Keyword)
            } else if spec.constants.contains(&ident) {
                Some(SyntaxTokenKind::Constant)
            } else if spec.types.contains(&ident) {
                Some(SyntaxTokenKind::Type)
            } else if expect_fn_name || next_non_ws_byte(bytes, j) == Some(b'(') {
                Some(SyntaxTokenKind::Function)
            } else if is_screaming_const(ident) {
                Some(SyntaxTokenKind::Constant)
            } else if is_pascal_type(ident) {
                Some(SyntaxTokenKind::Type)
            } else {
                None
            };

            expect_fn_name = is_fn_decl_kw;

            if let Some(kind) = kind {
                tokens.push(SyntaxToken {
                    range: i..j,
                    kind,
                });
            }
            i = j;
            at_line_start = false;
            continue;
        }

        // Advance safely over multi-byte UTF-8 or single ASCII punctuation.
        at_line_start = false;
        expect_fn_name = false;
        let ch_len = code[i..].chars().next().map_or(1, char::len_utf8);
        i += ch_len;
    }

    tokens
}

fn scan_rust_char_literal(bytes: &[u8], start: usize) -> Option<usize> {
    if bytes.get(start) != Some(&b'\'') {
        return None;
    }
    let next = *bytes.get(start + 1)?;
    if next == b'\\' {
        let mut j = start + 2;
        if j >= bytes.len() {
            return None;
        }
        j += 1;
        while j < bytes.len() && j <= start + 12 {
            if bytes[j] == b'\'' {
                return Some(j + 1);
            }
            if bytes[j] == b'\n' || bytes[j] == b'\r' {
                return None;
            }
            j += 1;
        }
        None
    } else if next != b'\'' && next != b'\n' && next != b'\r' {
        // Handle single UTF-8 char between `'...'`.
        let s = std::str::from_utf8(&bytes[start + 1..]).ok()?;
        let ch = s.chars().next()?;
        let close = start + 1 + ch.len_utf8();
        (bytes.get(close) == Some(&b'\'')).then_some(close + 1)
    } else {
        None
    }
}

fn lex_python(code: &str) -> Vec<SyntaxToken> {
    const KEYWORDS: &[&str] = &[
        "and", "as", "assert", "async", "await", "break", "case", "class", "continue", "def",
        "del", "elif", "else", "except", "finally", "for", "from", "global", "if", "import", "in",
        "is", "lambda", "match", "nonlocal", "not", "or", "pass", "raise", "return", "try",
        "while", "with", "yield",
    ];
    const TYPES: &[&str] = &[
        "bool", "bytes", "complex", "dict", "float", "frozenset", "int", "list", "object", "set",
        "str", "tuple", "type", "Any", "Dict", "List", "Optional", "Sequence", "Set", "Tuple",
        "Union",
    ];
    const CONSTANTS: &[&str] = &["True", "False", "None", "self", "cls", "NotImplemented"];

    let bytes = code.as_bytes();
    let mut tokens = Vec::new();
    let mut i = 0usize;

    while i < bytes.len() {
        let b = bytes[i];
        if b == b'#' {
            let end = skip_line(bytes, i);
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::Comment,
            });
            i = end;
            continue;
        }
        if b == b'@' && bytes.get(i + 1).is_some_and(|&c| is_ident_start(c)) {
            let mut j = i + 1;
            while j < bytes.len() && (is_ident_continue(bytes[j]) || bytes[j] == b'.') {
                j += 1;
            }
            tokens.push(SyntaxToken {
                range: i..j,
                kind: SyntaxTokenKind::Macro,
            });
            i = j;
            continue;
        }
        // String prefixes: r, f, b, u, rf, fr, br, rb
        if matches!(b, b'r' | b'R' | b'f' | b'F' | b'b' | b'B' | b'u' | b'U') {
            let mut p = i + 1;
            if p < bytes.len() && matches!(bytes[p], b'r' | b'R' | b'f' | b'F' | b'b' | b'B') {
                p += 1;
            }
            if let Some(&q @ (b'"' | b'\'')) = bytes.get(p) {
                let end = if bytes.get(p + 1) == Some(&q) && bytes.get(p + 2) == Some(&q) {
                    scan_triple_quoted(bytes, p, q)
                } else {
                    scan_quoted(bytes, p, q, false)
                };
                tokens.push(SyntaxToken {
                    range: i..end,
                    kind: SyntaxTokenKind::String,
                });
                i = end;
                continue;
            }
        }
        if b == b'"' || b == b'\'' {
            let end = if bytes.get(i + 1) == Some(&b) && bytes.get(i + 2) == Some(&b) {
                scan_triple_quoted(bytes, i, b)
            } else {
                scan_quoted(bytes, i, b, false)
            };
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::String,
            });
            i = end;
            continue;
        }
        if b.is_ascii_digit() {
            let end = scan_number(bytes, i);
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::Number,
            });
            i = end;
            continue;
        }
        if is_ident_start(b) {
            let mut j = i + 1;
            while j < bytes.len() && is_ident_continue(bytes[j]) {
                j += 1;
            }
            let ident = &code[i..j];
            let kind = if KEYWORDS.contains(&ident) {
                Some(SyntaxTokenKind::Keyword)
            } else if CONSTANTS.contains(&ident) {
                Some(SyntaxTokenKind::Constant)
            } else if TYPES.contains(&ident) {
                Some(SyntaxTokenKind::Type)
            } else if next_non_ws_byte(bytes, j) == Some(b'(') {
                Some(SyntaxTokenKind::Function)
            } else if is_screaming_const(ident) {
                Some(SyntaxTokenKind::Constant)
            } else if is_pascal_type(ident) {
                Some(SyntaxTokenKind::Type)
            } else {
                None
            };
            if let Some(kind) = kind {
                tokens.push(SyntaxToken {
                    range: i..j,
                    kind,
                });
            }
            i = j;
            continue;
        }
        let ch_len = code[i..].chars().next().map_or(1, char::len_utf8);
        i += ch_len;
    }

    tokens
}

fn lex_ruby(code: &str) -> Vec<SyntaxToken> {
    const KEYWORDS: &[&str] = &[
        "alias", "and", "begin", "break", "case", "class", "def", "defined?", "do", "else",
        "elsif", "end", "ensure", "for", "if", "in", "module", "next", "not", "or", "redo",
        "require", "require_relative", "rescue", "retry", "return", "super", "then", "undef",
        "unless", "until", "when", "while", "yield", "attr_reader", "attr_writer", "attr_accessor",
    ];
    const CONSTANTS: &[&str] = &["true", "false", "nil", "self"];

    let bytes = code.as_bytes();
    let mut tokens = Vec::new();
    let mut i = 0usize;

    while i < bytes.len() {
        let b = bytes[i];
        if b == b'#' {
            let end = skip_line(bytes, i);
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::Comment,
            });
            i = end;
            continue;
        }
        if b == b'"' || b == b'\'' {
            let end = scan_quoted(bytes, i, b, false);
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::String,
            });
            i = end;
            continue;
        }
        if b == b':'
            && bytes.get(i + 1).is_some_and(|&c| is_ident_start(c))
            && (i == 0 || bytes[i - 1] != b':')
        {
            let mut j = i + 1;
            while j < bytes.len() && is_ident_continue(bytes[j]) {
                j += 1;
            }
            tokens.push(SyntaxToken {
                range: i..j,
                kind: SyntaxTokenKind::Constant,
            });
            i = j;
            continue;
        }
        if b == b'@' && bytes.get(i + 1).is_some_and(|&c| c == b'@' || is_ident_start(c)) {
            let mut j = i + 1;
            if bytes.get(j) == Some(&b'@') {
                j += 1;
            }
            while j < bytes.len() && is_ident_continue(bytes[j]) {
                j += 1;
            }
            tokens.push(SyntaxToken {
                range: i..j,
                kind: SyntaxTokenKind::Property,
            });
            i = j;
            continue;
        }
        if b.is_ascii_digit() {
            let end = scan_number(bytes, i);
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::Number,
            });
            i = end;
            continue;
        }
        if is_ident_start(b) {
            let mut j = i + 1;
            while j < bytes.len() && is_ident_continue(bytes[j]) {
                j += 1;
            }
            if bytes.get(j).is_some_and(|&c| c == b'?' || c == b'!') {
                j += 1;
            }
            let ident = &code[i..j];
            let kind = if KEYWORDS.contains(&ident) {
                Some(SyntaxTokenKind::Keyword)
            } else if CONSTANTS.contains(&ident) {
                Some(SyntaxTokenKind::Constant)
            } else if next_non_ws_byte(bytes, j) == Some(b'(') {
                Some(SyntaxTokenKind::Function)
            } else if is_pascal_type(ident) {
                Some(SyntaxTokenKind::Type)
            } else {
                None
            };
            if let Some(kind) = kind {
                tokens.push(SyntaxToken {
                    range: i..j,
                    kind,
                });
            }
            i = j;
            continue;
        }
        let ch_len = code[i..].chars().next().map_or(1, char::len_utf8);
        i += ch_len;
    }

    tokens
}

fn lex_shell(code: &str) -> Vec<SyntaxToken> {
    const KEYWORDS: &[&str] = &[
        "if", "then", "else", "elif", "fi", "for", "in", "do", "done", "while", "until", "case",
        "esac", "function", "select", "return", "exit", "break", "continue", "export", "local",
        "readonly", "unset", "source", "eval", "exec", "set", "shift", "trap",
    ];
    const BUILTINS: &[&str] = &[
        "echo", "printf", "cd", "pwd", "ls", "cp", "mv", "rm", "mkdir", "cat", "grep", "sed",
        "awk", "find", "xargs", "curl", "git", "cargo", "npm", "pnpm", "python", "python3",
        "docker", "sudo", "chmod", "chown", "test", "true", "false",
    ];

    let bytes = code.as_bytes();
    let mut tokens = Vec::new();
    let mut i = 0usize;

    while i < bytes.len() {
        let b = bytes[i];
        if b == b'#' {
            let end = skip_line(bytes, i);
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::Comment,
            });
            i = end;
            continue;
        }
        if b == b'"' || b == b'\'' || b == b'`' {
            let end = scan_quoted(bytes, i, b, true);
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::String,
            });
            i = end;
            continue;
        }
        if b == b'$' {
            let mut j = i + 1;
            if bytes.get(j) == Some(&b'{') {
                j += 1;
                while j < bytes.len() && bytes[j] != b'}' && bytes[j] != b'\n' {
                    j += 1;
                }
                if bytes.get(j) == Some(&b'}') {
                    j += 1;
                }
                tokens.push(SyntaxToken {
                    range: i..j,
                    kind: SyntaxTokenKind::Macro,
                });
                i = j;
                continue;
            } else if bytes
                .get(j)
                .is_some_and(|&c| is_ident_continue(c) || matches!(c, b'?' | b'@' | b'*' | b'#'))
            {
                j += 1;
                while j < bytes.len() && is_ident_continue(bytes[j]) {
                    j += 1;
                }
                tokens.push(SyntaxToken {
                    range: i..j,
                    kind: SyntaxTokenKind::Macro,
                });
                i = j;
                continue;
            }
        }
        if b.is_ascii_digit() && (i == 0 || !is_ident_continue(bytes[i - 1])) {
            let end = scan_number(bytes, i);
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::Number,
            });
            i = end;
            continue;
        }
        if is_ident_start(b) {
            let mut j = i + 1;
            while j < bytes.len() && (is_ident_continue(bytes[j]) || bytes[j] == b'-') {
                j += 1;
            }
            let ident = &code[i..j];
            if bytes.get(j) == Some(&b'=') && !ident.contains('-') {
                tokens.push(SyntaxToken {
                    range: i..j,
                    kind: SyntaxTokenKind::Property,
                });
            } else if KEYWORDS.contains(&ident) {
                tokens.push(SyntaxToken {
                    range: i..j,
                    kind: SyntaxTokenKind::Keyword,
                });
            } else if BUILTINS.contains(&ident) {
                tokens.push(SyntaxToken {
                    range: i..j,
                    kind: SyntaxTokenKind::Function,
                });
            }
            i = j;
            continue;
        }
        let ch_len = code[i..].chars().next().map_or(1, char::len_utf8);
        i += ch_len;
    }

    tokens
}

fn lex_dockerfile(code: &str) -> Vec<SyntaxToken> {
    const INSTRUCTIONS: &[&str] = &[
        "ADD", "ARG", "CMD", "COPY", "ENTRYPOINT", "ENV", "EXPOSE", "FROM", "HEALTHCHECK",
        "LABEL", "MAINTAINER", "ONBUILD", "RUN", "SHELL", "STOPSIGNAL", "USER", "VOLUME",
        "WORKDIR", "AS",
    ];
    let bytes = code.as_bytes();
    let mut tokens = Vec::new();
    let mut i = 0usize;

    while i < bytes.len() {
        let b = bytes[i];
        if b == b'#' {
            let end = skip_line(bytes, i);
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::Comment,
            });
            i = end;
            continue;
        }
        if b == b'"' || b == b'\'' {
            let end = scan_quoted(bytes, i, b, false);
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::String,
            });
            i = end;
            continue;
        }
        if b == b'$' {
            let mut j = i + 1;
            if bytes.get(j) == Some(&b'{') {
                while j < bytes.len() && bytes[j] != b'}' && bytes[j] != b'\n' {
                    j += 1;
                }
                if bytes.get(j) == Some(&b'}') {
                    j += 1;
                }
            } else {
                while j < bytes.len() && is_ident_continue(bytes[j]) {
                    j += 1;
                }
            }
            if j > i + 1 {
                tokens.push(SyntaxToken {
                    range: i..j,
                    kind: SyntaxTokenKind::Macro,
                });
                i = j;
                continue;
            }
        }
        if is_ident_start(b) {
            let mut j = i + 1;
            while j < bytes.len() && is_ident_continue(bytes[j]) {
                j += 1;
            }
            let ident = &code[i..j];
            if INSTRUCTIONS.iter().any(|k| k.eq_ignore_ascii_case(ident)) {
                tokens.push(SyntaxToken {
                    range: i..j,
                    kind: SyntaxTokenKind::Keyword,
                });
            }
            i = j;
            continue;
        }
        let ch_len = code[i..].chars().next().map_or(1, char::len_utf8);
        i += ch_len;
    }

    tokens
}

fn lex_lua(code: &str) -> Vec<SyntaxToken> {
    const KEYWORDS: &[&str] = &[
        "and", "break", "do", "else", "elseif", "end", "for", "function", "goto", "if", "in",
        "local", "not", "or", "repeat", "return", "then", "until", "while",
    ];
    const CONSTANTS: &[&str] = &["true", "false", "nil", "self"];

    let bytes = code.as_bytes();
    let mut tokens = Vec::new();
    let mut i = 0usize;

    while i < bytes.len() {
        let b = bytes[i];
        if b == b'-' && bytes.get(i + 1) == Some(&b'-') {
            if bytes.get(i + 2) == Some(&b'[') && bytes.get(i + 3) == Some(&b'[') {
                let mut j = i + 4;
                while j + 1 < bytes.len() && !(bytes[j] == b']' && bytes[j + 1] == b']') {
                    j += 1;
                }
                let end = if j + 1 < bytes.len() {
                    j + 2
                } else {
                    bytes.len()
                };
                tokens.push(SyntaxToken {
                    range: i..end,
                    kind: SyntaxTokenKind::Comment,
                });
                i = end;
            } else {
                let end = skip_line(bytes, i);
                tokens.push(SyntaxToken {
                    range: i..end,
                    kind: SyntaxTokenKind::Comment,
                });
                i = end;
            }
            continue;
        }
        if b == b'"' || b == b'\'' {
            let end = scan_quoted(bytes, i, b, false);
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::String,
            });
            i = end;
            continue;
        }
        if b.is_ascii_digit() {
            let end = scan_number(bytes, i);
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::Number,
            });
            i = end;
            continue;
        }
        if is_ident_start(b) {
            let mut j = i + 1;
            while j < bytes.len() && is_ident_continue(bytes[j]) {
                j += 1;
            }
            let ident = &code[i..j];
            let kind = if KEYWORDS.contains(&ident) {
                Some(SyntaxTokenKind::Keyword)
            } else if CONSTANTS.contains(&ident) {
                Some(SyntaxTokenKind::Constant)
            } else if next_non_ws_byte(bytes, j) == Some(b'(') {
                Some(SyntaxTokenKind::Function)
            } else {
                None
            };
            if let Some(kind) = kind {
                tokens.push(SyntaxToken {
                    range: i..j,
                    kind,
                });
            }
            i = j;
            continue;
        }
        let ch_len = code[i..].chars().next().map_or(1, char::len_utf8);
        i += ch_len;
    }

    tokens
}

fn lex_sql(code: &str) -> Vec<SyntaxToken> {
    const KEYWORDS: &[&str] = &[
        "ADD", "ALL", "ALTER", "AND", "AS", "ASC", "BETWEEN", "BY", "CASE", "CHECK", "COLUMN",
        "CONSTRAINT", "CREATE", "CROSS", "DATABASE", "DEFAULT", "DELETE", "DESC", "DISTINCT",
        "DROP", "ELSE", "END", "EXISTS", "FOREIGN", "FROM", "FULL", "GROUP", "HAVING", "IF", "IN",
        "INDEX", "INNER", "INSERT", "INTO", "IS", "JOIN", "KEY", "LEFT", "LIKE", "LIMIT", "NOT",
        "OFFSET", "ON", "OR", "ORDER", "OUTER", "PRIMARY", "REFERENCES", "RETURNING", "RIGHT",
        "SELECT", "SET", "TABLE", "THEN", "UNION", "UNIQUE", "UPDATE", "VALUES", "VIEW", "WHEN",
        "WHERE", "WITH",
    ];
    const TYPES: &[&str] = &[
        "BIGINT", "BLOB", "BOOL", "BOOLEAN", "CHAR", "DATE", "DATETIME", "DECIMAL", "DOUBLE",
        "FLOAT", "INT", "INTEGER", "JSON", "JSONB", "NUMERIC", "REAL", "SERIAL", "SMALLINT",
        "TEXT", "TIME", "TIMESTAMP", "UUID", "VARCHAR",
    ];
    const CONSTANTS: &[&str] = &["TRUE", "FALSE", "NULL"];

    let bytes = code.as_bytes();
    let mut tokens = Vec::new();
    let mut i = 0usize;

    while i < bytes.len() {
        let b = bytes[i];
        if b == b'-' && bytes.get(i + 1) == Some(&b'-') {
            let end = skip_line(bytes, i);
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::Comment,
            });
            i = end;
            continue;
        }
        if b == b'/' && bytes.get(i + 1) == Some(&b'*') {
            let end = scan_block_comment(bytes, i, false);
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::Comment,
            });
            i = end;
            continue;
        }
        if b == b'\'' {
            let mut j = i + 1;
            while j < bytes.len() {
                if bytes[j] == b'\'' {
                    if bytes.get(j + 1) == Some(&b'\'') {
                        j += 2;
                        continue;
                    }
                    j += 1;
                    break;
                }
                j += 1;
            }
            tokens.push(SyntaxToken {
                range: i..j,
                kind: SyntaxTokenKind::String,
            });
            i = j;
            continue;
        }
        if b == b'"' || b == b'`' {
            let end = scan_quoted(bytes, i, b, false);
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::Property,
            });
            i = end;
            continue;
        }
        if b.is_ascii_digit() {
            let end = scan_number(bytes, i);
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::Number,
            });
            i = end;
            continue;
        }
        if is_ident_start(b) {
            let mut j = i + 1;
            while j < bytes.len() && is_ident_continue(bytes[j]) {
                j += 1;
            }
            let ident = &code[i..j];
            let kind = if KEYWORDS.iter().any(|k| k.eq_ignore_ascii_case(ident)) {
                Some(SyntaxTokenKind::Keyword)
            } else if CONSTANTS.iter().any(|k| k.eq_ignore_ascii_case(ident)) {
                Some(SyntaxTokenKind::Constant)
            } else if TYPES.iter().any(|k| k.eq_ignore_ascii_case(ident)) {
                Some(SyntaxTokenKind::Type)
            } else if next_non_ws_byte(bytes, j) == Some(b'(') {
                Some(SyntaxTokenKind::Function)
            } else {
                None
            };
            if let Some(kind) = kind {
                tokens.push(SyntaxToken {
                    range: i..j,
                    kind,
                });
            }
            i = j;
            continue;
        }
        let ch_len = code[i..].chars().next().map_or(1, char::len_utf8);
        i += ch_len;
    }

    tokens
}

fn lex_markup(code: &str) -> Vec<SyntaxToken> {
    let bytes = code.as_bytes();
    let mut tokens = Vec::new();
    let mut i = 0usize;

    while i < bytes.len() {
        let b = bytes[i];
        // Comment `<!-- ... -->`
        if b == b'<'
            && bytes.get(i + 1) == Some(&b'!')
            && bytes.get(i + 2) == Some(&b'-')
            && bytes.get(i + 3) == Some(&b'-')
        {
            let mut j = i + 4;
            while j + 2 < bytes.len()
                && !(bytes[j] == b'-' && bytes[j + 1] == b'-' && bytes[j + 2] == b'>')
            {
                j += 1;
            }
            let end = if j + 2 < bytes.len() {
                j + 3
            } else {
                bytes.len()
            };
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::Comment,
            });
            i = end;
            continue;
        }

        // `<!DOCTYPE ...>` / `<?xml ...?>`
        if b == b'<' && bytes.get(i + 1).is_some_and(|&c| c == b'!' || c == b'?') {
            let mut j = i + 2;
            while j < bytes.len() && bytes[j] != b'>' {
                j += 1;
            }
            if j < bytes.len() {
                j += 1;
            }
            tokens.push(SyntaxToken {
                range: i..j,
                kind: SyntaxTokenKind::Macro,
            });
            i = j;
            continue;
        }

        // Tag `<tag attr="val">` or `</tag>`
        if b == b'<' {
            let mut j = i + 1;
            if bytes.get(j) == Some(&b'/') {
                j += 1;
            }
            let name_start = j;
            while j < bytes.len()
                && (bytes[j].is_ascii_alphanumeric() || matches!(bytes[j], b'-' | b'_' | b':'))
            {
                j += 1;
            }
            if j > name_start {
                tokens.push(SyntaxToken {
                    range: name_start..j,
                    kind: SyntaxTokenKind::Tag,
                });
                // Scan attributes inside tag until `>`
                while j < bytes.len() && bytes[j] != b'>' {
                    if bytes[j] == b'"' || bytes[j] == b'\'' {
                        let end = scan_quoted(bytes, j, bytes[j], true);
                        tokens.push(SyntaxToken {
                            range: j..end,
                            kind: SyntaxTokenKind::String,
                        });
                        j = end;
                    } else if is_ident_start(bytes[j]) || bytes[j] == b':' {
                        let attr_start = j;
                        while j < bytes.len()
                            && (bytes[j].is_ascii_alphanumeric()
                                || matches!(bytes[j], b'-' | b'_' | b':'))
                        {
                            j += 1;
                        }
                        tokens.push(SyntaxToken {
                            range: attr_start..j,
                            kind: SyntaxTokenKind::Property,
                        });
                    } else {
                        let ch_len = code[j..].chars().next().map_or(1, char::len_utf8);
                        j += ch_len;
                    }
                }
                if j < bytes.len() && bytes[j] == b'>' {
                    j += 1;
                }
                i = j;
                continue;
            }
        }

        // Entity `&amp;`
        if b == b'&' {
            let mut j = i + 1;
            if bytes.get(j) == Some(&b'#') {
                j += 1;
            }
            while j < bytes.len() && bytes[j].is_ascii_alphanumeric() && j - i < 16 {
                j += 1;
            }
            if j > i + 1 && bytes.get(j) == Some(&b';') {
                tokens.push(SyntaxToken {
                    range: i..j + 1,
                    kind: SyntaxTokenKind::Constant,
                });
                i = j + 1;
                continue;
            }
        }

        let ch_len = code[i..].chars().next().map_or(1, char::len_utf8);
        i += ch_len;
    }

    tokens
}

fn lex_css(code: &str) -> Vec<SyntaxToken> {
    let bytes = code.as_bytes();
    let mut tokens = Vec::new();
    let mut i = 0usize;
    let mut brace_depth = 0usize;

    while i < bytes.len() {
        let b = bytes[i];
        if b == b'/' && bytes.get(i + 1) == Some(&b'*') {
            let end = scan_block_comment(bytes, i, false);
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::Comment,
            });
            i = end;
            continue;
        }
        if b == b'/' && bytes.get(i + 1) == Some(&b'/') {
            let end = skip_line(bytes, i);
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::Comment,
            });
            i = end;
            continue;
        }
        if b == b'{' {
            brace_depth += 1;
            i += 1;
            continue;
        }
        if b == b'}' {
            brace_depth = brace_depth.saturating_sub(1);
            i += 1;
            continue;
        }
        if b == b'"' || b == b'\'' {
            let end = scan_quoted(bytes, i, b, false);
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::String,
            });
            i = end;
            continue;
        }
        if b == b'@' && bytes.get(i + 1).is_some_and(|&c| c.is_ascii_alphabetic()) {
            let mut j = i + 1;
            while j < bytes.len() && (bytes[j].is_ascii_alphanumeric() || bytes[j] == b'-') {
                j += 1;
            }
            tokens.push(SyntaxToken {
                range: i..j,
                kind: SyntaxTokenKind::Keyword,
            });
            i = j;
            continue;
        }
        if b == b'#' && bytes.get(i + 1).is_some_and(|&c| c.is_ascii_hexdigit() || c.is_ascii_alphabetic()) {
            let mut j = i + 1;
            while j < bytes.len() && (bytes[j].is_ascii_alphanumeric() || matches!(bytes[j], b'-' | b'_')) {
                j += 1;
            }
            let kind = if brace_depth > 0 {
                SyntaxTokenKind::Number
            } else {
                SyntaxTokenKind::Tag
            };
            tokens.push(SyntaxToken {
                range: i..j,
                kind,
            });
            i = j;
            continue;
        }
        if b.is_ascii_digit() {
            let mut j = scan_number(bytes, i);
            if bytes.get(j) == Some(&b'%') {
                j += 1;
            }
            tokens.push(SyntaxToken {
                range: i..j,
                kind: SyntaxTokenKind::Number,
            });
            i = j;
            continue;
        }
        if is_ident_start(b) || (b == b'-' && bytes.get(i + 1).is_some_and(|&c| c == b'-' || c.is_ascii_alphabetic())) {
            let mut j = i + 1;
            while j < bytes.len() && (is_ident_continue(bytes[j]) || bytes[j] == b'-') {
                j += 1;
            }
            let next = next_non_ws_byte(bytes, j);
            let kind = if next == Some(b':') && brace_depth > 0 {
                Some(SyntaxTokenKind::Property)
            } else if next == Some(b'(') {
                Some(SyntaxTokenKind::Function)
            } else if brace_depth == 0 {
                Some(SyntaxTokenKind::Tag)
            } else {
                None
            };
            if let Some(kind) = kind {
                tokens.push(SyntaxToken {
                    range: i..j,
                    kind,
                });
            }
            i = j;
            continue;
        }
        let ch_len = code[i..].chars().next().map_or(1, char::len_utf8);
        i += ch_len;
    }

    tokens
}

fn lex_json(code: &str) -> Vec<SyntaxToken> {
    let bytes = code.as_bytes();
    let mut tokens = Vec::new();
    let mut i = 0usize;

    while i < bytes.len() {
        let b = bytes[i];
        if b == b'/' && bytes.get(i + 1) == Some(&b'/') {
            let end = skip_line(bytes, i);
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::Comment,
            });
            i = end;
            continue;
        }
        if b == b'/' && bytes.get(i + 1) == Some(&b'*') {
            let end = scan_block_comment(bytes, i, false);
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::Comment,
            });
            i = end;
            continue;
        }
        if b == b'"' {
            let end = scan_quoted(bytes, i, b'"', false);
            let mut look = end;
            while look < bytes.len() && bytes[look].is_ascii_whitespace() {
                look += 1;
            }
            let kind = if bytes.get(look) == Some(&b':') {
                SyntaxTokenKind::Property
            } else {
                SyntaxTokenKind::String
            };
            tokens.push(SyntaxToken {
                range: i..end,
                kind,
            });
            i = end;
            continue;
        }
        if b.is_ascii_digit() || (b == b'-' && bytes.get(i + 1).is_some_and(|c| c.is_ascii_digit())) {
            let num_start = if b == b'-' { i + 1 } else { i };
            let end = scan_number(bytes, num_start);
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::Number,
            });
            i = end;
            continue;
        }
        if is_ident_start(b) {
            let mut j = i + 1;
            while j < bytes.len() && is_ident_continue(bytes[j]) {
                j += 1;
            }
            let ident = &code[i..j];
            if matches!(ident, "true" | "false" | "null") {
                tokens.push(SyntaxToken {
                    range: i..j,
                    kind: SyntaxTokenKind::Constant,
                });
            }
            i = j;
            continue;
        }
        let ch_len = code[i..].chars().next().map_or(1, char::len_utf8);
        i += ch_len;
    }

    tokens
}

fn lex_yaml(code: &str) -> Vec<SyntaxToken> {
    let mut tokens = Vec::new();
    let mut offset = 0usize;

    for raw_line in code.split_inclusive('\n') {
        let line = raw_line.trim_end_matches(['\r', '\n']);
        let bytes = line.as_bytes();
        let trimmed = line.trim();

        if trimmed == "---" || trimmed == "..." {
            let lead = line.len() - line.trim_start().len();
            tokens.push(SyntaxToken {
                range: offset + lead..offset + lead + trimmed.len(),
                kind: SyntaxTokenKind::Keyword,
            });
            offset += raw_line.len();
            continue;
        }

        let mut i = 0usize;
        while i < bytes.len() && matches!(bytes[i], b' ' | b'\t') {
            i += 1;
        }
        if bytes.get(i) == Some(&b'-') && bytes.get(i + 1).is_none_or(|&c| c == b' ' || c == b'\t') {
            i += 1;
            while i < bytes.len() && matches!(bytes[i], b' ' | b'\t') {
                i += 1;
            }
        }

        // Full-line comment
        if bytes.get(i) == Some(&b'#') {
            tokens.push(SyntaxToken {
                range: offset + i..offset + line.len(),
                kind: SyntaxTokenKind::Comment,
            });
            offset += raw_line.len();
            continue;
        }

        // Check for `key:` mapping on this line (outside quotes).
        if let Some(colon_pos) = find_yaml_colon(bytes, i) {
            let key_end = line[i..colon_pos].trim_end().len() + i;
            if key_end > i {
                tokens.push(SyntaxToken {
                    range: offset + i..offset + key_end,
                    kind: SyntaxTokenKind::Property,
                });
            }
            i = colon_pos + 1;
        }

        // Highlight value side of the YAML line.
        lex_yaml_value(line, i, offset, &mut tokens);
        offset += raw_line.len();
    }

    tokens
}

fn find_yaml_colon(bytes: &[u8], start: usize) -> Option<usize> {
    let mut i = start;
    while i < bytes.len() {
        match bytes[i] {
            b'"' | b'\'' => {
                i = scan_quoted(bytes, i, bytes[i], false);
                continue;
            }
            b'#' if i == start || bytes[i - 1].is_ascii_whitespace() => return None,
            b':' if bytes.get(i + 1).is_none_or(|&c| c == b' ' || c == b'\t') => return Some(i),
            _ => i += 1,
        }
    }
    None
}

fn lex_yaml_value(line: &str, mut i: usize, base: usize, tokens: &mut Vec<SyntaxToken>) {
    let bytes = line.as_bytes();
    while i < bytes.len() {
        let b = bytes[i];
        if b == b' ' || b == b'\t' {
            i += 1;
            continue;
        }
        if b == b'#' && (i == 0 || bytes[i - 1].is_ascii_whitespace()) {
            tokens.push(SyntaxToken {
                range: base + i..base + line.len(),
                kind: SyntaxTokenKind::Comment,
            });
            return;
        }
        if b == b'"' || b == b'\'' {
            let end = scan_quoted(bytes, i, b, false);
            tokens.push(SyntaxToken {
                range: base + i..base + end,
                kind: SyntaxTokenKind::String,
            });
            i = end;
            continue;
        }
        if (b == b'&' || b == b'*') && bytes.get(i + 1).is_some_and(|&c| is_ident_continue(c)) {
            let mut j = i + 1;
            while j < bytes.len() && (is_ident_continue(bytes[j]) || bytes[j] == b'-') {
                j += 1;
            }
            tokens.push(SyntaxToken {
                range: base + i..base + j,
                kind: SyntaxTokenKind::Macro,
            });
            i = j;
            continue;
        }
        // Scan bare word/scalar
        let start = i;
        while i < bytes.len() && !matches!(bytes[i], b' ' | b'\t' | b',' | b']' | b'}') {
            let ch_len = line[i..].chars().next().map_or(1, char::len_utf8);
            i += ch_len;
        }
        if i > start {
            let word = &line[start..i];
            if matches!(word, "true" | "false" | "null" | "~" | "True" | "False" | "Null") {
                tokens.push(SyntaxToken {
                    range: base + start..base + i,
                    kind: SyntaxTokenKind::Constant,
                });
            } else if looks_like_scalar_number(word) {
                tokens.push(SyntaxToken {
                    range: base + start..base + i,
                    kind: SyntaxTokenKind::Number,
                });
            }
        } else {
            i += 1;
        }
    }
}

fn looks_like_scalar_number(word: &str) -> bool {
    let s = word.strip_prefix('-').unwrap_or(word);
    !s.is_empty()
        && s.as_bytes()[0].is_ascii_digit()
        && s.bytes()
            .all(|b| b.is_ascii_digit() || matches!(b, b'.' | b'_' | b'e' | b'E' | b'+' | b'-' | b'x' | b'a'..=b'f' | b'A'..=b'F'))
}

fn lex_toml(code: &str) -> Vec<SyntaxToken> {
    let bytes = code.as_bytes();
    let mut tokens = Vec::new();
    let mut i = 0usize;
    let mut at_line_start = true;

    while i < bytes.len() {
        let b = bytes[i];
        if b == b'\n' || b == b'\r' {
            at_line_start = true;
            i += 1;
            continue;
        }
        if b == b' ' || b == b'\t' {
            i += 1;
            continue;
        }
        if b == b'#' {
            let end = skip_line(bytes, i);
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::Comment,
            });
            i = end;
            at_line_start = false;
            continue;
        }
        // Section header `[table]` or `[[array]]`
        if at_line_start && b == b'[' {
            let mut j = i + 1;
            while j < bytes.len() && bytes[j] != b'\n' && bytes[j] != b'\r' {
                if bytes[j] == b']' {
                    j += 1;
                    if bytes.get(j) == Some(&b']') {
                        j += 1;
                    }
                    break;
                }
                j += 1;
            }
            tokens.push(SyntaxToken {
                range: i..j,
                kind: SyntaxTokenKind::Tag,
            });
            i = j;
            at_line_start = false;
            continue;
        }
        if b == b'"' || b == b'\'' {
            let end = if bytes.get(i + 1) == Some(&b) && bytes.get(i + 2) == Some(&b) {
                scan_triple_quoted(bytes, i, b)
            } else {
                scan_quoted(bytes, i, b, false)
            };
            tokens.push(SyntaxToken {
                range: i..end,
                kind: SyntaxTokenKind::String,
            });
            i = end;
            at_line_start = false;
            continue;
        }
        if b.is_ascii_digit() || (b == b'-' && bytes.get(i + 1).is_some_and(|c| c.is_ascii_digit())) {
            let mut j = i + 1;
            while j < bytes.len()
                && (bytes[j].is_ascii_alphanumeric()
                    || matches!(bytes[j], b'.' | b'_' | b'-' | b':' | b'+'))
            {
                j += 1;
            }
            tokens.push(SyntaxToken {
                range: i..j,
                kind: SyntaxTokenKind::Number,
            });
            i = j;
            at_line_start = false;
            continue;
        }
        if is_ident_start(b) {
            let mut j = i + 1;
            while j < bytes.len() && (is_ident_continue(bytes[j]) || matches!(bytes[j], b'-' | b'.')) {
                j += 1;
            }
            let ident = &code[i..j];
            if at_line_start || next_non_ws_byte(bytes, j) == Some(b'=') {
                tokens.push(SyntaxToken {
                    range: i..j,
                    kind: SyntaxTokenKind::Property,
                });
            } else if matches!(ident, "true" | "false") {
                tokens.push(SyntaxToken {
                    range: i..j,
                    kind: SyntaxTokenKind::Constant,
                });
            }
            i = j;
            at_line_start = false;
            continue;
        }
        at_line_start = false;
        let ch_len = code[i..].chars().next().map_or(1, char::len_utf8);
        i += ch_len;
    }

    tokens
}

fn lex_markdown(code: &str) -> Vec<SyntaxToken> {
    let mut tokens = Vec::new();
    let mut offset = 0usize;

    for raw_line in code.split_inclusive('\n') {
        let line = raw_line.trim_end_matches(['\r', '\n']);
        let trimmed = line.trim_start();
        let lead = line.len() - trimmed.len();
        if trimmed.starts_with('#') {
            tokens.push(SyntaxToken {
                range: offset + lead..offset + line.len(),
                kind: SyntaxTokenKind::Keyword,
            });
        } else if trimmed.starts_with('>') {
            tokens.push(SyntaxToken {
                range: offset + lead..offset + line.len(),
                kind: SyntaxTokenKind::Comment,
            });
        } else {
            let bytes = line.as_bytes();
            let mut i = lead;
            if matches!(bytes.get(i), Some(b'-' | b'*' | b'+'))
                && bytes.get(i + 1) == Some(&b' ')
            {
                tokens.push(SyntaxToken {
                    range: offset + i..offset + i + 1,
                    kind: SyntaxTokenKind::Keyword,
                });
                i += 2;
            }
            while i < bytes.len() {
                if bytes[i] == b'`' {
                    let end = scan_quoted(bytes, i, b'`', false);
                    tokens.push(SyntaxToken {
                        range: offset + i..offset + end,
                        kind: SyntaxTokenKind::String,
                    });
                    i = end;
                    continue;
                }
                if bytes[i] == b'[' {
                    if let Some(close_bracket) = line[i + 1..].find("](") {
                        let dest_start = i + 1 + close_bracket + 2;
                        if let Some(close_paren) = line[dest_start..].find(')') {
                            let end = dest_start + close_paren + 1;
                            tokens.push(SyntaxToken {
                                range: offset + i..offset + end,
                                kind: SyntaxTokenKind::Function,
                            });
                            i = end;
                            continue;
                        }
                    }
                }
                let ch_len = line[i..].chars().next().map_or(1, char::len_utf8);
                i += ch_len;
            }
        }
        offset += raw_line.len();
    }

    tokens
}

fn lex_diff(code: &str) -> Vec<SyntaxToken> {
    let mut tokens = Vec::new();
    let mut offset = 0usize;

    for raw_line in code.split_inclusive('\n') {
        let line = raw_line.trim_end_matches(['\r', '\n']);
        if !line.is_empty() {
            let kind = if line.starts_with("@@") {
                Some(SyntaxTokenKind::Macro)
            } else if line.starts_with("diff ")
                || line.starts_with("index ")
                || line.starts_with("--- ")
                || line.starts_with("+++ ")
            {
                Some(SyntaxTokenKind::Keyword)
            } else if line.starts_with('+') {
                Some(SyntaxTokenKind::DiffAdded)
            } else if line.starts_with('-') {
                Some(SyntaxTokenKind::DiffRemoved)
            } else {
                None
            };
            if let Some(kind) = kind {
                tokens.push(SyntaxToken {
                    range: offset..offset + line.len(),
                    kind,
                });
            }
        }
        offset += raw_line.len();
    }

    tokens
}

#[cfg(test)]
mod tests {
    use super::*;

    fn token_texts<'a>(code: &'a str, lang: &str) -> Vec<(&'a str, SyntaxTokenKind)> {
        highlight_code(code, lang)
            .into_iter()
            .map(|t| (&code[t.range], t.kind))
            .collect()
    }

    #[test]
    fn highlights_math_controls_numbers_and_comment_boundaries() {
        use SyntaxTokenKind::{Comment, Delimiter, Function, Number};
        let body = "λ_2=5\\cdot584.5+\\% % \\alpha\r\n\\frac{.5}{b}";
        let tokens: Vec<_> = highlight_math(body)
            .into_iter()
            .map(|token| (&body[token.range], token.kind))
            .collect();
        assert_eq!(
            tokens,
            [
                ("_", Delimiter),
                ("2", Number),
                ("5", Number),
                ("\\cdot", Function),
                ("584.5", Number),
                ("\\%", Function),
                ("% \\alpha", Comment),
                ("\\frac", Function),
                ("{", Delimiter),
                (".5", Number),
                ("}", Delimiter),
                ("{", Delimiter),
                ("}", Delimiter),
            ]
        );
    }

    #[test]
    fn resolves_language_aliases_and_display_names() {
        assert_eq!(language_display_name(""), "Plain Text");
        assert_eq!(language_display_name("plaintext"), "Plain Text");
        assert_eq!(language_display_name("rs"), "Rust");
        assert_eq!(language_display_name("RUST"), "Rust");
        assert_eq!(language_display_name("ts"), "TypeScript");
        assert_eq!(language_display_name("py"), "Python");
        assert_eq!(language_display_name("c++"), "C++");
        assert_eq!(language_display_name("yml"), "YAML");
        assert_eq!(language_display_name("customlang"), "customlang");
        assert_eq!(canonical_language_id("rs"), "rust");
        assert_eq!(canonical_language_id("plain"), "");
        assert_eq!(canonical_language_id("CustomLang"), "customlang");
    }

    #[test]
    fn highlights_rust_code_including_lifetimes_macros_and_nested_comments() {
        let code = r##"#[derive(Debug)]
fn greet<'a>(name: &'a str) -> String {
    /* outer /* nested */ comment */
    let count = 42u32;
    println!("Hello, {}! 🚀", name);
    let ch = 'x';
    String::from(r#"raw"#)
}"##;
        let toks = token_texts(code, "rs");
        assert!(toks.contains(&("#[derive(Debug)]", SyntaxTokenKind::Macro)));
        assert!(toks.contains(&("fn", SyntaxTokenKind::Keyword)));
        assert!(toks.contains(&("greet", SyntaxTokenKind::Function)));
        assert!(toks.contains(&("'a", SyntaxTokenKind::Type)));
        assert!(toks.contains(&("str", SyntaxTokenKind::Type)));
        assert!(toks.contains(&("String", SyntaxTokenKind::Type)));
        assert!(toks.contains(&("/* outer /* nested */ comment */", SyntaxTokenKind::Comment)));
        assert!(toks.contains(&("42u32", SyntaxTokenKind::Number)));
        assert!(toks.contains(&("println!", SyntaxTokenKind::Macro)));
        assert!(toks.contains(&("\"Hello, {}! 🚀\"", SyntaxTokenKind::String)));
        assert!(toks.contains(&("'x'", SyntaxTokenKind::String)));
        assert!(toks.contains(&("r#\"raw\"#", SyntaxTokenKind::String)));
    }

    #[test]
    fn highlights_python_decorators_triple_strings_and_comments() {
        let code = "@dataclass\ndef run(x: int) -> bool:\n    \"\"\"doc\"\"\"\n    # comment\n    return True";
        let toks = token_texts(code, "py");
        assert!(toks.contains(&("@dataclass", SyntaxTokenKind::Macro)));
        assert!(toks.contains(&("def", SyntaxTokenKind::Keyword)));
        assert!(toks.contains(&("run", SyntaxTokenKind::Function)));
        assert!(toks.contains(&("int", SyntaxTokenKind::Type)));
        assert!(toks.contains(&("\"\"\"doc\"\"\"", SyntaxTokenKind::String)));
        assert!(toks.contains(&("# comment", SyntaxTokenKind::Comment)));
        assert!(toks.contains(&("True", SyntaxTokenKind::Constant)));
    }

    #[test]
    fn highlights_json_keys_distinct_from_string_values() {
        let code = r#"{ "name": "notes", "count": 3, "active": true }"#;
        let toks = token_texts(code, "json");
        assert_eq!(
            toks,
            vec![
                ("\"name\"", SyntaxTokenKind::Property),
                ("\"notes\"", SyntaxTokenKind::String),
                ("\"count\"", SyntaxTokenKind::Property),
                ("3", SyntaxTokenKind::Number),
                ("\"active\"", SyntaxTokenKind::Property),
                ("true", SyntaxTokenKind::Constant),
            ]
        );
    }

    #[test]
    fn highlights_sql_case_insensitively_and_html_tags_and_diff() {
        let sql = "select count(*) from users where active = true; -- ok";
        let sql_toks = token_texts(sql, "sql");
        assert!(sql_toks.contains(&("select", SyntaxTokenKind::Keyword)));
        assert!(sql_toks.contains(&("count", SyntaxTokenKind::Function)));
        assert!(sql_toks.contains(&("from", SyntaxTokenKind::Keyword)));
        assert!(sql_toks.contains(&("true", SyntaxTokenKind::Constant)));
        assert!(sql_toks.contains(&("-- ok", SyntaxTokenKind::Comment)));

        let html = r#"<!-- hi --><div class="box">&amp;</div>"#;
        let html_toks = token_texts(html, "html");
        assert!(html_toks.contains(&("<!-- hi -->", SyntaxTokenKind::Comment)));
        assert!(html_toks.contains(&("div", SyntaxTokenKind::Tag)));
        assert!(html_toks.contains(&("class", SyntaxTokenKind::Property)));
        assert!(html_toks.contains(&("\"box\"", SyntaxTokenKind::String)));
        assert!(html_toks.contains(&("&amp;", SyntaxTokenKind::Constant)));

        let diff = "@@ -1,2 +1,2 @@\n-old\n+new\n";
        let diff_toks = token_texts(diff, "diff");
        assert_eq!(
            diff_toks,
            vec![
                ("@@ -1,2 +1,2 @@", SyntaxTokenKind::Macro),
                ("-old", SyntaxTokenKind::DiffRemoved),
                ("+new", SyntaxTokenKind::DiffAdded),
            ]
        );
    }

    #[test]
    fn plain_text_and_unknown_languages_emit_no_tokens_and_unterminated_constructs_never_panic() {
        assert!(highlight_code("hello world", "").is_empty());
        assert!(highlight_code("hello world", "plaintext").is_empty());
        assert!(highlight_code("hello world", "unknown-lang").is_empty());

        for lang in ["rust", "python", "javascript", "html", "css", "json", "yaml", "toml", "sql"] {
            let broken = "/* unterminated \"string 🚀 'char <!--";
            let tokens = highlight_code(broken, lang);
            for tok in tokens {
                assert!(broken.is_char_boundary(tok.range.start));
                assert!(broken.is_char_boundary(tok.range.end));
                assert!(tok.range.start < tok.range.end);
            }
        }
    }
}
