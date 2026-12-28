//! Matchers that walk the key index: typo tolerance and `?`/`*` patterns.

use fst::Automaton;

/// Most edits a [`Typo`] can allow.
const MAX_EDITS: usize = 2;
/// Lengths of the word that are within reach of a text: up to two letters
/// shorter, and up to two longer.
const BAND: usize = 2 * MAX_EDITS + 1;

/// Matches keys within `max` edits of a word, where an edit is an insertion,
/// deletion, substitution or swap of two neighbouring letters.
pub struct Typo<'a> {
    word: &'a [u8],
    max: u8,
}

/// Edit distances between the text read so far and the start of the word. Item
/// `n` is for its first `read + n - MAX_EDITS` letters. Any other length is out
/// of reach, as is a distance above the limit, which is kept as `max + 1`.
#[derive(Clone, Copy)]
pub struct TypoState {
    row: [u8; BAND],
    /// The same for one letter less.
    previous: [u8; BAND],
    last: u8,
    /// Keep the whole state within 16 bytes. A live match can read at most
    /// two bytes beyond the bounded query.
    read: u32,
}

impl<'a> Typo<'a> {
    pub fn new(word: &'a str, max: u8) -> Self {
        assert!(usize::from(max) <= MAX_EDITS);
        Typo {
            word: word.as_bytes(),
            max,
        }
    }

    /// Distance between the word and the text read, or `None` beyond the limit.
    pub fn distance(&self, s: &TypoState) -> Option<u8> {
        let whole = (self.word.len() + MAX_EDITS).checked_sub(s.read as usize)?;
        s.row.get(whole).copied().filter(|&d| d <= self.max)
    }
    /// Once every live alignment has spent its edits, the remaining
    /// suffix must match literally. The one exception is a swap that
    /// started with the last byte of the current prefix. It consumes
    /// exactly one more byte, followed by the same literal tail.
    pub fn literal_tails(&self, state: &TypoState, mut visit: impl FnMut(u8, &[u8])) -> bool {
        if state.row.iter().any(|&cost| cost < self.max) {
            return false;
        }
        for (i, &cost) in state.row.iter().enumerate() {
            let Some(at) = (state.read as usize + i).checked_sub(MAX_EDITS) else {
                continue;
            };
            let Some((&next, rest)) = self.word.get(at..).and_then(<[u8]>::split_first) else {
                continue;
            };
            if cost == self.max {
                visit(next, rest);
            }
            if at > 0 && next == state.last && state.previous[i] < self.max {
                let swapped = self.word[at - 1];
                if cost > self.max || swapped != next {
                    visit(swapped, rest);
                }
            }
        }
        true
    }
}

impl Automaton for Typo<'_> {
    type State = TypoState;

    fn start(&self) -> TypoState {
        let far = self.max + 1;
        let row = std::array::from_fn(|n| match n.checked_sub(MAX_EDITS) {
            Some(length) if length <= self.word.len() => far.min(length as u8),
            _ => far,
        });
        TypoState {
            row,
            previous: [far; BAND],
            read: 0,
            last: 0,
        }
    }

    fn is_match(&self, s: &TypoState) -> bool {
        self.distance(s).is_some()
    }

    fn can_match(&self, s: &TypoState) -> bool {
        s.row.iter().any(|&d| d <= self.max)
    }

    fn accept(&self, s: &TypoState, byte: u8) -> TypoState {
        let far = self.max + 1;
        let read = s.read.saturating_add(1);
        let mut row = [far; BAND];
        for n in 0..BAND {
            let Some(length) = (read as usize)
                .checked_add(n)
                .and_then(|l| l.checked_sub(MAX_EDITS))
                .filter(|&l| l <= self.word.len())
            else {
                continue;
            };
            // One letter more in the text, then one letter more in the word.
            let mut d = s.row.get(n + 1).map_or(far, |d| d + 1);
            if n > 0 {
                d = d.min(row[n - 1] + 1);
            }
            if length > 0 {
                d = d.min(s.row[n] + u8::from(self.word[length - 1] != byte));
            }
            if length > 1 && self.word[length - 2] == byte && self.word[length - 1] == s.last {
                d = d.min(s.previous[n] + 1);
            }
            row[n] = d.min(far);
        }
        TypoState {
            row,
            previous: s.row,
            read,
            last: byte,
        }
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
    pub prefix: String,
    pub suffix: String,
    pub literals: Vec<u8>,
}

impl Glob {
    /// `None` when the pattern is too long, or has no letters to look for.
    pub fn new(pattern: &str) -> Option<Self> {
        let mut glob = Glob {
            bytes: [0; 256],
            one: 0,
            any: 0,
            end: 1,
            prefix: String::new(),
            suffix: String::new(),
            literals: Vec::new(),
        };
        let mut literal = false;
        for part in pattern.split_inclusive(['*', '?']) {
            let text = part.trim_end_matches(['*', '?']);
            let mut letters = crate::text::key(text);
            if text.ends_with(' ') && text.len() < part.len() && !letters.is_empty() {
                letters.push(' ');
            }
            literal |= !letters.is_empty();
            if !letters.is_empty() {
                glob.literals.extend(letters.bytes());
                glob.literals.push(0); // do not join letters across a wildcard
            }
            // One bit must stay free for the end of the pattern.
            if glob.end.trailing_zeros() as usize + letters.len() > 61 {
                return None;
            }
            for b in letters.bytes() {
                glob.bytes[b as usize] |= glob.end;
                glob.end <<= 1;
            }
            if text.len() == part.len() {
                glob.suffix = letters;
            } else if glob.any == 0 && glob.one == 0 {
                glob.prefix = letters;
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

    /// A small, fixed number of missing letters only branches at those
    /// positions. Walking the tree once costs less than opening an index.
    pub fn few_blanks(&self) -> bool {
        self.any == 0 && self.one.count_ones() <= 2
    }

    pub fn matches(&self, key: &[u8]) -> bool {
        let mut state = self.start();
        for &byte in key {
            state = self.accept(&state, byte);
            if state == 0 {
                return false;
            }
        }
        self.is_match(&state)
    }

    /// Can a short fixed ending rule out whole buckets? With just one
    /// initial star, the other positions all count back from the end.
    pub fn fixed_tail(&self) -> bool {
        self.any == 1
    }

    /// Decide a match from just a bucket's shared ending when possible.
    /// After an unknown prefix every state is possible, but only a leading
    /// star is guaranteed. Each step preserves these upper and lower bounds,
    /// even if the cut runs through a multibyte character.
    pub fn matches_ending(&self, reversed: &[u8]) -> Option<bool> {
        let mut possible = u64::MAX;
        let mut certain = if self.any & 1 != 0 { self.start() } else { 0 };
        for &byte in reversed.iter().rev() {
            possible = self.accept(&possible, byte);
            certain = self.accept(&certain, byte);
        }
        if self.is_match(&certain) {
            Some(true)
        } else if !self.is_match(&possible) {
            Some(false)
        } else {
            None
        }
    }

    /// A single trailing star needs only a prefix range.
    pub fn prefix_only(&self) -> bool {
        self.one == 0 && self.end == self.any << 1
    }

    /// A bare `*` accepts the whole suffix range. A leading `?*` or `*?`
    /// excludes just the spelling with no characters before the suffix.
    pub fn suffix_only(&self) -> Option<bool> {
        match (self.any, self.one) {
            (1, 0) => Some(true),
            (1, 2) | (2, 1) => Some(false),
            _ => None,
        }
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
        let distance = |text: &str| {
            let t = Typo::new("receive", 2);
            t.distance(&text.bytes().fold(t.start(), |s, b| t.accept(&s, b)))
        };
        assert_eq!(distance("receive"), Some(0));
        assert_eq!(distance("recieve"), Some(1), "swap");
        assert_eq!(distance("receve"), Some(1), "deletion");
        assert_eq!(distance("receivve"), Some(1), "insertion");
        assert_eq!(distance("deceive"), Some(1), "substitution");
        assert_eq!(distance("relive"), Some(2));
        assert_eq!(distance("banana"), None);
    }

    /// The whole table of distances, as in a textbook.
    fn plain_distance(a: &[u8], b: &[u8]) -> usize {
        let mut d = vec![vec![0; b.len() + 1]; a.len() + 1];
        for i in 0..=a.len() {
            for j in 0..=b.len() {
                d[i][j] = match (i, j) {
                    (0, _) | (_, 0) => i + j,
                    _ => {
                        let substituted = d[i - 1][j - 1] + usize::from(a[i - 1] != b[j - 1]);
                        let mut least = substituted.min(d[i - 1][j] + 1).min(d[i][j - 1] + 1);
                        if i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1] {
                            least = least.min(d[i - 2][j - 2] + 1);
                        }
                        least
                    }
                };
            }
        }
        d[a.len()][b.len()]
    }

    #[test]
    fn typo_agrees_with_the_whole_table() {
        // Every text of up to seven letters from an alphabet of three.
        let mut texts = vec![String::new()];
        let mut i = 0;
        while texts[i].len() < 7 {
            for letter in ["a", "b", "c"] {
                texts.push(format!("{}{letter}", texts[i]));
            }
            i += 1;
        }
        for word in ["", "a", "ab", "aba", "abca", "aabbc", "abcabc"] {
            for max in 0..=2 {
                let t = Typo::new(word, max);
                for text in &texts {
                    // `None` once the search would have given up.
                    let end = text
                        .bytes()
                        .try_fold(t.start(), |s, b| t.can_match(&s).then(|| t.accept(&s, b)));
                    let found = end.and_then(|s| t.distance(&s)).map(usize::from);
                    let mut state = t.start();
                    let mut shortcut = None;
                    for (index, byte) in text.bytes().enumerate() {
                        let mut matches = 0;
                        if t.literal_tails(&state, |next, tail| {
                            if byte == next && &text.as_bytes()[index + 1..] == tail {
                                matches += 1;
                            }
                        }) {
                            assert!(matches <= 1, "duplicate tail for {text}");
                            shortcut = Some((matches == 1).then_some(usize::from(max)));
                            break;
                        }
                        state = t.accept(&state, byte);
                    }
                    if let Some(shortcut) = shortcut {
                        assert_eq!(shortcut, found, "{word:?} {text:?} within {max}");
                    }
                    let want = plain_distance(word.as_bytes(), text.as_bytes());
                    assert_eq!(
                        found,
                        Some(want).filter(|&d| d <= max.into()),
                        "{word:?} {text:?} within {max}"
                    );
                }
            }
        }
    }

    #[test]
    fn typo_state_stays_small_and_dead_past_the_end() {
        assert!(std::mem::size_of::<TypoState>() <= 16);
        let t = Typo::new("abc", 2);
        let far = t.max + 1;
        let dead = TypoState {
            row: [far; BAND],
            previous: [far; BAND],
            last: b'x',
            read: u32::MAX,
        };
        let next = t.accept(&dead, b'a');
        assert_eq!(next.read, u32::MAX, "the count does not wrap");
        assert!(!t.can_match(&next));
        assert_eq!(t.distance(&next), None);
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
    fn a_shared_ending_can_only_decide_matches_that_ignore_the_missing_prefix() {
        let mut words = vec![String::new()];
        for _ in 0..3 {
            let mut next = Vec::new();
            for prefix in &words {
                for letter in ['a', 'b', 'ð', '字', '𐌰'] {
                    next.push(format!("{prefix}{letter}"));
                }
            }
            words.extend(next);
        }
        for pattern in [
            "*a?a", "a?b", "*?a", "?*a", "*a*b", "*?字", "*ð?b", "*?𐌰", "**a**b", "*??a", "a*?b",
            "?b?*", "a?*?", "*a", "??a",
        ] {
            let glob = Glob::new(pattern).unwrap();
            for word in &words {
                let expected = glob.matches(word.as_bytes());
                let reversed: Vec<_> = word.bytes().rev().collect();
                // The index stores bytes. Some bucket boundaries split a scalar.
                for cut in 0..=reversed.len() {
                    if let Some(answer) = glob.matches_ending(&reversed[..cut]) {
                        assert_eq!(answer, expected, "{pattern}, {word}, {cut}");
                    }
                }
            }
        }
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
