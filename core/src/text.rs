//! Search-key normalisation, shared by the pack builder and the reader.

use unicode_normalization::{UnicodeNormalization, char::is_combining_mark};

/// Folds case, accents and punctuation so that `Café`, `cafe` and `CAFÉ` share
/// one key, as do `well-known` and `well known`, and `can't` and `cant`.
///
/// Terms with no letters or digits (`&`, `…`) fall back to their raw text so
/// that they stay searchable.
pub fn key(text: &str) -> String {
    if text.is_ascii() {
        let mut out = String::with_capacity(text.len());
        let mut gap = false;
        for byte in text.bytes() {
            if byte.is_ascii_alphanumeric() {
                if gap && !out.is_empty() {
                    out.push(' ');
                }
                out.push(byte.to_ascii_lowercase() as char);
                gap = false;
            } else if !matches!(byte, b'\'' | b'.') {
                gap = true;
            }
        }
        return if out.is_empty() {
            text.trim().to_ascii_lowercase()
        } else {
            out
        };
    }
    unicode_key(text)
}

fn unicode_key(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut gap = false;
    for c in text.nfd() {
        if is_combining_mark(c) || matches!(c, '\'' | '’' | '‘' | 'ʼ' | '.' | '\u{ad}') {
            continue;
        }
        if !c.is_alphanumeric() {
            gap = true;
            continue;
        }
        if gap && !out.is_empty() {
            out.push(' ');
        }
        gap = false;
        match c {
            'æ' | 'Æ' => out.push_str("ae"),
            'œ' | 'Œ' => out.push_str("oe"),
            'ø' | 'Ø' => out.push('o'),
            'ł' | 'Ł' => out.push('l'),
            'đ' | 'Đ' => out.push('d'),
            'ß' | 'ẞ' => out.push_str("ss"),
            _ => out.extend(c.to_lowercase()),
        }
    }
    if out.is_empty() {
        return text.trim().to_lowercase();
    }
    out
}

/// Collapses whitespace and strips punctuation that surrounds a selection,
/// such as the quotes and full stop in `“ephemeral.”`.
pub fn trim_selection(text: &str) -> String {
    let joined = text.split_whitespace().collect::<Vec<_>>().join(" ");
    let edge = |c: char| !c.is_alphanumeric();
    let core = joined.trim_matches(edge);
    if core.is_empty() {
        joined
    } else {
        core.to_owned()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ascii_path_matches_unicode_normalization() {
        for c in 0u8..=127 {
            let c = c as char;
            for text in [format!("a{c}B"), format!("{c}"), format!(" {c}'.- a {c}")] {
                assert_eq!(key(&text), unicode_key(&text), "{text:?}");
            }
        }
    }

    #[test]
    fn folds_case_accents_and_punctuation() {
        for (input, want) in [
            ("Café", "cafe"),
            ("CAFÉ", "cafe"),
            ("can't", "cant"),
            ("can’t", "cant"),
            ("well-known", "well known"),
            ("  take   off ", "take off"),
            ("U.S.", "us"),
            ("œuvre", "oeuvre"),
            ("Łódź", "lodz"),
            ("naïve", "naive"),
            ("-ish", "ish"),
            ("3-D", "3 d"),
        ] {
            assert_eq!(key(input), want, "{input}");
        }
    }

    #[test]
    fn symbols_keep_their_raw_text() {
        assert_eq!(key("&"), "&");
        assert_eq!(key("…"), "…");
        assert_eq!(key("   "), "");
    }

    #[test]
    fn selections_lose_surrounding_punctuation() {
        assert_eq!(trim_selection(" “ephemeral.” "), "ephemeral");
        assert_eq!(trim_selection("(take\n off),"), "take off");
        assert_eq!(trim_selection("don't"), "don't");
        assert_eq!(trim_selection("&"), "&");
    }
}
