//! Matchers that walk the key index: typo tolerance and `?`/`*` patterns.

use fst::Automaton;

/// Matches keys within `max` edits of a word, where an edit is an insertion,
/// deletion, substitution or swap of two neighbouring letters.
pub struct Typo<'a> {
    word: &'a [u8],
    max: u8,
}

#[derive(Clone)]
pub struct TypoState {
    /// Edit distances for the text read so far, and for one letter less.
    row: Vec<u8>,
    previous: Vec<u8>,
    last: u8,
}

impl<'a> Typo<'a> {
    pub fn new(word: &'a str, max: u8) -> Self {
        Typo { word: word.as_bytes(), max }
    }

    /// Distance between the word and `other`, or `None` beyond the limit.
    pub fn distance(&self, other: &str) -> Option<u8> {
        let end = other.bytes().fold(self.start(), |s, b| self.accept(&s, b));
        let d = end.row[self.word.len()];
        (d <= self.max).then_some(d)
    }
}

impl Automaton for Typo<'_> {
    type State = TypoState;

    fn start(&self) -> TypoState {
        TypoState { row: (0..=self.word.len() as u8).collect(), previous: Vec::new(), last: 0 }
    }

    fn is_match(&self, s: &TypoState) -> bool {
        s.row[self.word.len()] <= self.max
    }

    fn can_match(&self, s: &TypoState) -> bool {
        s.row.iter().any(|&d| d <= self.max)
    }

    fn accept(&self, s: &TypoState, byte: u8) -> TypoState {
        let mut row = Vec::with_capacity(s.row.len());
        row.push(s.row[0].saturating_add(1));
        for i in 1..s.row.len() {
            let same = self.word[i - 1] == byte;
            let mut d = (s.row[i - 1] + u8::from(!same)).min(s.row[i] + 1).min(row[i - 1] + 1);
            if i > 1 && !s.previous.is_empty() && self.word[i - 2] == byte && self.word[i - 1] == s.last {
                d = d.min(s.previous[i - 2] + 1);
            }
            row.push(d.min(self.max + 1));
        }
        TypoState { row, previous: s.row.clone(), last: byte }
    }
}

/// Matches keys against a pattern where `?` is one character and `*` is any run
/// of characters.
///
/// A state is the set of pattern positions reached, one bit each, so reading a
/// byte is a few bit operations however many positions are live.
pub struct Glob {
    /// For each byte, the positions that expect it.
    bytes: [u64; 256],
    /// The positions holding `?` and `*`.
    one: u64,
    any: u64,
    end: u64,
}

impl Glob {
    /// `None` when the pattern is too long, or has no letters to look for.
    pub fn new(pattern: &str) -> Option<Self> {
        let mut glob = Glob { bytes: [0; 256], one: 0, any: 0, end: 1 };
        let mut literal = false;
        for part in pattern.split_inclusive(['*', '?']) {
            let text = part.trim_end_matches(['*', '?']);
            let mut letters = crate::text::key(text);
            if text.ends_with(' ') && text.len() < part.len() && !letters.is_empty() {
                letters.push(' ');
            }
            literal |= !letters.is_empty();
            // One bit must stay free for the end of the pattern.
            if glob.end.trailing_zeros() as usize + letters.len() > 61 {
                return None;
            }
            for b in letters.bytes() {
                glob.bytes[b as usize] |= glob.end;
                glob.end <<= 1;
            }
            if part.ends_with('?') {
                glob.one |= glob.end;
                glob.end <<= 1;
            } else if part.ends_with('*') && glob.any & (glob.end >> 1) == 0 {
                glob.any |= glob.end;
                glob.end <<= 1;
            }
        }
        literal.then_some(glob)
    }

    /// `*` also matches nothing, so reaching it reaches the position after it.
    /// Neighbouring stars are merged above, which makes one step enough.
    fn close(&self, set: u64) -> u64 {
        set | (set & self.any) << 1
    }
}

impl Automaton for Glob {
    type State = u64;

    fn start(&self) -> u64 {
        self.close(1)
    }

    fn is_match(&self, set: &u64) -> bool {
        set & self.end != 0
    }

    fn can_match(&self, set: &u64) -> bool {
        *set != 0
    }

    fn accept(&self, set: &u64, byte: u8) -> u64 {
        let mut next = (set & self.bytes[byte as usize]) << 1 | set & self.any;
        if byte & 0b1100_0000 == 0b1000_0000 {
            // The tail of a multi-byte character belongs to the character that
            // `?` has already matched.
            next |= set & self.one << 1;
        } else {
            next |= (set & self.one) << 1;
        }
        self.close(next)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn glob(pattern: &str, text: &str) -> bool {
        let g = Glob::new(pattern).unwrap();
        let end = text.bytes().fold(g.start(), |s, b| g.accept(&s, b));
        g.is_match(&end)
    }

    #[test]
    fn typo_counts_each_kind_of_edit_once() {
        let t = Typo::new("receive", 2);
        assert_eq!(t.distance("receive"), Some(0));
        assert_eq!(t.distance("recieve"), Some(1), "swap");
        assert_eq!(t.distance("receve"), Some(1), "deletion");
        assert_eq!(t.distance("receivve"), Some(1), "insertion");
        assert_eq!(t.distance("deceive"), Some(1), "substitution");
        assert_eq!(t.distance("relive"), Some(2));
        assert_eq!(t.distance("banana"), None);
    }

    #[test]
    fn glob_matches_single_letters_and_runs() {
        assert!(glob("c?t", "cat"));
        assert!(!glob("c?t", "cart"));
        assert!(glob("c*t", "cart"));
        assert!(glob("c*t", "ct"));
        assert!(glob("*ology", "biology"));
        assert!(!glob("*ology", "biologist"));
        assert!(glob("take *", "take off"));
        assert!(!glob("take *", "taken"));
        assert!(glob("r?n*", "runner"));
        assert!(glob("**a**b", "xaxb"));
        assert!(!glob("a?", "a"));
    }

    #[test]
    fn a_question_mark_is_one_character_not_one_byte() {
        assert!(glob("c?t", "cðt"));
        assert!(!glob("c??t", "cðt"));
    }

    #[test]
    fn patterns_without_letters_are_rejected() {
        assert!(Glob::new("*").is_none());
        assert!(Glob::new("???").is_none());
        assert!(Glob::new(&"a".repeat(61)).is_some());
        assert!(Glob::new(&"a".repeat(62)).is_none());
        assert!(Glob::new(&"?a".repeat(40)).is_none());
    }
}
