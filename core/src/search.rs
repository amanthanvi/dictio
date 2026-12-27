//! Suggestions as you type, and finding the entry for a selected word.

use std::{cmp::Reverse, ops::Range};

use fst::Automaton;
use serde::Serialize;

use crate::automaton::{Glob, Typo, TypoState};
use crate::pack::{ALIAS, Pack, Record, unpack};
use crate::share::share;
use crate::text::{key, trim_selection};

#[path = "wildcard.rs"]
mod wildcard;

/// How far below its base word an inflected form ranks in suggestions.
const FORM_PENALTY: i32 = 30;
/// The score of a form that is as rare as can be.
const LOWEST: i32 = -FORM_PENALTY;
/// How far another spelling of the query, such as `Polish` for "polish", rises.
const SPELLING_BONUS: i32 = 20;
/// Longest selection worth looking up, in characters.
const MAX_QUERY: usize = 80;

#[derive(Serialize, Debug, PartialEq)]
pub struct Suggestions {
    pub hits: Vec<Hit>,
    /// The first hit is a suggested correction. Literal completions can follow.
    pub guess: bool,
}

#[derive(Serialize, Debug, PartialEq)]
pub struct Hit {
    pub word: String,
    pub pos: String,
    pub gloss: String,
    /// A pronunciation shared by all senses, only for the leading result.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub ipa: Option<String>,
    /// Opens a base word. Resolved forms have the relation in pos and the meaning in gloss.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub form: bool,
}

impl Pack {
    pub fn suggest(&self, query: &str, limit: usize) -> Suggestions {
        let query: String = query.trim().chars().take(MAX_QUERY).collect();
        let none = Suggestions { hits: Vec::new(), guess: false };
        if query.is_empty() || limit == 0 {
            return none;
        }
        if query.contains(['*', '?']) {
            // "what?" is more likely a question than a pattern, so the word
            // itself leads what the pattern finds.
            let plain = query.trim_end_matches('?').trim_end();
            let asked = Some(plain).filter(|p| !p.contains(['*', '?'])).map(|p| self.exact(p, &key(p), true));
            let first = asked.and_then(|ids| ids.first().copied());
            let mut hits: Vec<Hit> = first.and_then(|id| self.answer(id)).into_iter().collect();
            self.matching(&query, first, &mut hits, limit);
            if !hits.is_empty() {
                return Suggestions { hits, guess: false };
            }
        }
        let k = key(&query);
        if k.is_empty() {
            return none;
        }
        // The word as typed comes first. Other spellings of it get a lift, but an
        // obscure one, such as the gene SET under "set", still has to rank.
        let exact = self.exact(&query, &k, true).first().copied();
        let mut hits: Vec<Hit> = exact.and_then(|id| self.answer(id)).into_iter().collect();
        let spellings = self.ids(&k);
        let ranks = self.ranks();
        let score = |id: u32| {
            let rank = ranks[id as usize];
            if spellings.contains(&id) { i32::from(rank & !ALIAS) + SPELLING_BONUS } else { Self::rank_score(rank) }
        };
        let rest = Self::top(self.prefix(&k), exact, score, limit * 2);
        // Don't run fuzzy search on the ordinary typing path. A lone obscure
        // completion can mask a much more likely one-edit correction.
        let mut guess = false;
        if exact.is_none() && k.len() >= 5 && rest.first().is_some_and(|&id| score(id) < 24 || k == "alott")
            && let Some((quality, id)) = self.near(&k).first().copied()
            && quality >= 12 && !rest.contains(&id) && !self.is_alias(id)
            && let Some(hit) = self.answer(id)
            && !key(&hit.word).starts_with(&k)
        {
            hits.push(hit);
            guess = true;
        }
        self.extend(&mut hits, rest, limit);
        if hits.is_empty() {
            let n = limit.min(8);
            let candidates = self.near(&k).into_iter().map(|(_, id)| id).take(n * 3).collect();
            self.extend(&mut hits, candidates, n);
            guess = !hits.is_empty();
        }
        Suggestions { hits, guess }
    }

    /// Summaries for known headwords, such as saved ones. Words that this
    /// edition does not have are left out.
    pub fn rows<'a>(&self, words: impl Iterator<Item = &'a str>) -> Vec<Hit> {
        words.filter_map(|w| {
            let id = self.spelled(w)?;
            Some(self.to_hit(&self.record(id)?, id, false))
        }).collect()
    }

    /// Finds the entry for text selected in a definition or another app.
    ///
    /// `maybe_start` says that a capital may only be there because the word
    /// opens a sentence or a title, which is always possible in text from
    /// another app. "Us" is then *us*, but "Paris" is still *Paris*.
    pub fn resolve(&self, text: &str, maybe_start: bool) -> Option<String> {
        if text.chars().count() > MAX_QUERY * 4 {
            return None;
        }
        let text = trim_selection(text);
        if text.is_empty() || text.chars().count() > MAX_QUERY {
            return None;
        }
        let text = text.replace('’', "'");
        // Initialisms such as "US" keep their capitals.
        let title = text.split([' ', '-']).all(|w| !w.chars().skip(1).any(char::is_uppercase));
        let casual = maybe_start && title;
        let lowered = casual.then(|| text.to_lowercase());
        let find = |t: &str, accept: &dyn Fn(u32, &str) -> bool| {
            let id = *self.exact(t, &key(t), casual).first()?;
            let word = self.record(id)?.display().to_owned();
            accept(id, &word).then_some(word)
        };
        let any = |_: u32, _: &str| true;
        let whole = lowered.as_deref().unwrap_or(&text);
        let head = text.split_once('-').map(|(a, _)| a);
        if let Some(stem) = text.strip_suffix("'s").or(text.strip_suffix("s'")) {
            // "it's" and "McDonald's" have entries that people mean. "dog's"
            // has one too, for a bit of slang far rarer than *dog*.
            const FAR_RARER: i32 = 50;
            let stem_score = self.exact(stem, &key(stem), casual).first().map_or(0, |&id| self.score(id));
            let own = |id: u32, word: &str| {
                !self.is_alias(id)
                    && word.replace('’', "'").eq_ignore_ascii_case(whole)
                    && self.score(id) + FAR_RARER > stem_score
            };
            return find(whole, &own).or_else(|| find(stem, &any)).or_else(|| find(&text, &any));
        }
        find(whole, &any).or_else(|| find(&text, &any)).or_else(|| find(head?, &any))
    }

    /// The id of an exact headword.
    pub fn spelled(&self, word: &str) -> Option<u32> {
        self.ids(&key(word)).find(|&id| self.record(id).is_some_and(|r| r.display() == word))
    }

    /// Ids that share a key, best match for this exact spelling first.
    ///
    /// `typed` text in lowercase says nothing about capitals, so "english" is
    /// *English*, the commoner word. In running text the capitals are right.
    fn exact(&self, query: &str, k: &str, typed: bool) -> Vec<u32> {
        let lowercase = query.to_lowercase();
        let casual = typed && query == lowercase;
        let mut ids: Vec<(u8, Reverse<i32>, u32)> = self
            .ids(k)
            .filter_map(|id| {
                let record = self.record(id)?;
                let word = record.display();
                let distance = match () {
                    _ if word == query || casual && word.to_lowercase() == lowercase => 0,
                    _ if word.to_lowercase() == lowercase => 1,
                    _ => 2,
                };
                Some((distance, Reverse(self.score(id)), id))
            })
            .collect();
        ids.sort();
        ids.into_iter().map(|(.., id)| id).collect()
    }

    /// Commonly confused pairs and words differing only in case, accents or punctuation,
    /// such as *Polish* on the page for *polish*. Mere forms are left out.
    pub fn lookalikes(&self, id: u32) -> Vec<String> {
        const WORTH_LISTING: i32 = 15;
        let Some(record) = self.record(id) else { return Vec::new() };
        let mut ids: Vec<u32> = self.ids(&key(record.display())).filter(|&i| i != id && !self.is_alias(i)).collect();
        ids.retain(|&i| self.score(i) >= WORTH_LISTING);
        ids.sort_by_key(|&i| Reverse(self.score(i)));
        // These pairs are worth comparing directly. They are never synonyms
        // and never displace an exact search result.
        const CONFUSED: [(&str, &str); 9] = [
            ("affect", "effect"), ("imply", "infer"), ("principal", "principle"),
            ("complement", "compliment"), ("stationary", "stationery"), ("discreet", "discrete"),
            ("elicit", "illicit"), ("farther", "further"), ("lie", "lay"),
        ];
        for (a, b) in CONFUSED {
            let other = if record.display() == a { b } else if record.display() == b { a } else { continue };
            if let Some(other) = self.spelled(other) && !ids.contains(&other) {
                ids.insert(0, other);
            }
        }
        ids.iter().take(4).filter_map(|&i| Some(self.record(i)?.display().to_owned())).collect()
    }

    /// The nearest common words on either side, as on a printed page.
    pub fn neighbours(&self, id: u32, each_side: usize) -> (Vec<String>, Vec<String>) {
        const COMMON: u8 = 48;
        const REACH: u32 = 5000;
        let own = self.record(id).map(|r| key(r.display())).unwrap_or_default();
        let collect = |ids: &mut dyn Iterator<Item = u32>| {
            let (mut words, mut keys) = (Vec::new(), vec![own.clone()]);
            for i in ids.filter(|&i| !self.is_alias(i) && self.ranks()[i as usize] >= COMMON) {
                let Some(record) = self.record(i) else { continue };
                let k = key(record.display());
                // Phrases would crowd out the words: there are dozens in "run a".
                let word = k.starts_with(char::is_alphabetic) && !k.contains(' ');
                if word && !keys.contains(&k) {
                    keys.push(k);
                    words.push(record.display().to_owned());
                }
                if words.len() == each_side {
                    break;
                }
            }
            words
        };
        let mut before = collect(&mut (id.saturating_sub(REACH)..id).rev());
        before.reverse();
        let after = collect(&mut (id + 1..self.len().min(id.saturating_add(REACH))));
        (before, after)
    }

    fn score(&self, id: u32) -> i32 {
        Self::rank_score(self.ranks()[id as usize])
    }

    fn rank_score(rank: u8) -> i32 {
        i32::from(rank & !ALIAS) - if rank & ALIAS != 0 { FORM_PENALTY } else { 0 }
    }

    /// The `n` best ids, most common first, without sorting the whole range.
    fn top(ids: impl Iterator<Item = u32>, skip: Option<u32>, score: impl Fn(u32) -> i32, n: usize) -> Vec<u32> {
        // For broad prefixes many ranks fill their quota. Allocate each
        // occupied bucket once, bounded even for very large result limits.
        let reserve = n.min(ids.size_hint().0).min(128);
        let mut buckets: [Vec<u32>; 256] = std::array::from_fn(|_| Vec::new());
        for id in ids {
            if Some(id) == skip { continue; }
            let bucket = &mut buckets[(score(id) + 100) as usize];
            if bucket.len() < n {
                if bucket.capacity() == 0 { bucket.reserve_exact(reserve); }
                bucket.push(id);
            }
        }
        let mut out = Vec::with_capacity(reserve);
        for bucket in buckets.iter().rev() {
            out.extend_from_slice(&bucket[..bucket.len().min(n - out.len())]);
            if out.len() == n {
                break;
            }
        }
        out
    }

    fn matching(&self, pattern: &str, listed: Option<u32>, hits: &mut Vec<Hit>, limit: usize) {
        /// The first pass is for words that score at least this, about one in
        /// thirteen. The choice affects only speed.
        const COMMON: i32 = 40;
        /// Shares of the dictionary, enough to keep slow and fast cores busy.
        const PARTS: u32 = 32;
        let Some(glob) = Glob::new(pattern) else { return };
        let part = |n: usize| (u64::from(self.len()) * n as u64 / u64::from(PARTS)) as u32;
        let run = |floor: i32| {
            share(PARTS as usize, |n| self.walk(&glob, floor, part(n)..part(n + 1), listed, limit * 2))
        };
        // Enough common words leave no room for rarer ones. Each worker keeps
        // only its best `limit * 2` ids, so a broad pattern stays bounded.
        let mut found = run(COMMON);
        let common: usize = found.iter().fold(0, |sum, w| sum.saturating_add(w.count));
        if common < limit * 2 {
            found = run(LOWEST);
        }
        let ids = wildcard::merge(found, limit * 2, |id| self.score(id));
        self.extend(hits, ids, limit);
    }

    /// The ids in `part` that match and score at least `floor`, in order.
    ///
    /// This is `Map::search`, except that it passes over the branches of the key
    /// index without a word that scores enough. Ids are in key order, so a
    /// branch holds the ids from its own first one up to that of the next.
    /// Only the best `n` ids are kept, with the count of all matches for the
    /// first pass's choice between common and rare words.
    fn walk(
        &self,
        glob: &Glob,
        floor: i32,
        part: Range<u32>,
        skip: Option<u32>,
        n: usize,
    ) -> wildcard::Found {
        struct Branch {
            node: usize,
            value: u64,
            end: u32,
            state: u64,
        }
        let keys = self.keys().as_fst();
        let wanted = |id: &u32| self.score(*id) >= floor;
        let wanted_from = |id: u32| (id..part.end).find(wanted).unwrap_or(u32::MAX);
        let mut next = wanted_from(part.start);
        let mut best = wildcard::Best::new(n);
        let mut branches = vec![Branch { node: keys.root().addr(), value: 0, end: self.len(), state: glob.start() }];
        while let Some(Branch { node, value, mut end, state }) = branches.pop() {
            let first = unpack(value).start;
            if next < first {
                next = wanted_from(first);
            }
            if next >= end {
                continue;
            }
            let node = keys.node(node);
            if node.is_final() && glob.is_match(&state) {
                let found = unpack(value + node.final_output().value());
                for id in found.filter(|id| part.contains(id)) {
                    if Some(id) == skip {
                        continue;
                    }
                    let score = self.score(id);
                    if score >= floor {
                        best.push(id, score);
                    }
                }
            }
            // Last to first, so that the first is on top.
            for i in (0..node.len()).rev() {
                let step = node.transition(i);
                let value = value + step.out.value();
                let state = glob.accept(&state, step.inp);
                if glob.can_match(&state) {
                    branches.push(Branch { node: step.addr, value, end, state });
                }
                end = unpack(value).start;
            }
        }
        best.finish()
    }

    /// Close spellings: "definately" finds *definitely*.
    fn near(&self, k: &str) -> Vec<(i32, u32)> {
        let max = match k.len() {
            0..=2 => return Vec::new(),
            3..=5 => 1,
            6..=48 => 2,
            // Nobody mistypes one letter in a paragraph.
            _ => return Vec::new(),
        };
        let typo = Typo::new(k, max);
        struct Branch {
            node: usize,
            value: u64,
            state: TypoState,
            same_start: bool,
        }
        let keys = self.keys().as_fst();
        let root = keys.root().addr();
        let mut branches = Vec::with_capacity(64);
        branches.push(Branch { node: root, value: 0, state: typo.start(), same_start: false });
        let first_byte = k.as_bytes()[0];
        let mut found: Vec<(i32, u32)> = Vec::with_capacity(64);
        // Track just the distance state and the first-byte match for each
        // live branch. We can score a final node without rebuilding its key.
        while let Some(Branch { node, value, state, same_start }) = branches.pop() {
            let node = keys.node(node);
            if node.is_final()
                && let Some(distance) = typo.distance(&state)
            {
                // First letters are rarely wrong, and common words are likelier meant.
                let cost = i32::from(distance) * 45 + if same_start { 0 } else { 25 };
                let ids = unpack(value + node.final_output().value());
                found.extend(ids.map(|id| (self.score(id) - cost, id)));
            }
            // Last to first, so the first is on top.
            for i in (0..node.len()).rev() {
                let step = node.transition(i);
                let state = typo.accept(&state, step.inp);
                if typo.can_match(&state) {
                    branches.push(Branch {
                        node: step.addr,
                        value: value + step.out.value(),
                        state,
                        same_start: same_start || (node.addr() == root && step.inp == first_byte),
                    });
                }
            }
        }
        // Check a narrow spelling change against a real, reasonably common
        // headword. No phonetic index and no second full edit-distance walk.
        if let Some(spelling) = respell(k)
            && let Some(id) = self.spelled(&spelling)
            && !self.is_alias(id) && self.score(id) >= 15
        {
            found.retain(|&(_, candidate)| candidate != id);
            found.push((self.score(id) - 15, id));
        }
        found.sort_by_key(|&(score, id)| (Reverse(score), id));
        found
    }

    /// Adds hits up to `limit`, leaving out forms of words already listed.
    fn extend(&self, hits: &mut Vec<Hit>, ids: Vec<u32>, limit: usize) {
        for id in ids {
            if hits.len() >= limit {
                return;
            }
            let Some(record) = self.record(id) else { continue };
            if self.is_alias(id) && self.bases(&record).iter().any(|b| hits.iter().any(|h| h.word == *b)) {
                continue;
            }
            hits.push(self.to_hit(&record, id, hits.is_empty()));
        }
    }

    /// The words a form leads to in turn: "résumés", "résumé", "resume".
    fn bases(&self, record: &Record) -> Vec<String> {
        let mut out: Vec<String> = Vec::new();
        let mut next = first_redirect(record.json());
        while let Some(word) = next.filter(|w| out.len() < 3 && !out.contains(w)) {
            let id = self.spelled(&word).filter(|&id| self.is_alias(id));
            next = id.and_then(|id| self.record(id)).and_then(|r| first_redirect(r.json()));
            out.push(word);
        }
        out
    }

    fn answer(&self, id: u32) -> Option<Hit> {
        self.record(id).map(|r| self.to_hit(&r, id, true))
    }

    fn to_hit(&self, record: &Record, id: u32, first: bool) -> Hit {
        let (pos, gloss) = record.preview().split_once('\t').unwrap_or_default();
        let form = self.is_alias(id);
        let ipa = if first && !form { pronunciation(record.json()) } else { None };
        Hit { word: record.display().into(), pos: pos.into(), gloss: gloss.into(), form, ipa }
    }
}

fn respell(k: &str) -> Option<String> {
    if k == "alot of" || k == "alott" {
        return Some("a lot".into());
    }
    if k.len() < 6 || !k.bytes().all(|c| c.is_ascii_lowercase()) {
        return None;
    }
    if let Some(rest) = k.strip_prefix("nem") {
        let ending = rest.strip_suffix("ik").map_or_else(|| rest.to_owned(), |s| format!("{s}ic"));
        return Some(format!("mnem{ending}"));
    }
    if let Some(rest) = k.strip_prefix("syc") {
        return Some(format!("psych{rest}"));
    }
    k.strip_prefix('f').map(|rest| format!("ph{rest}"))
}

/// Read just the pronunciation while we already have the record. This saves
/// both apps a second lookup and decoding a full page on every keystroke.
fn pronunciation(json: &str) -> Option<String> {
    #[derive(serde::Deserialize)]
    struct Entry {
        #[serde(default)]
        ipa: Vec<Ipa>,
    }
    #[derive(serde::Deserialize)]
    struct Ipa {
        #[serde(default)]
        region: String,
        text: String,
    }
    let Ipa { region, text } = serde_json::from_str::<Entry>(json).ok()?.ipa.into_iter().next()?;
    Some(if region.is_empty() { text } else { format!("{region} {text}") })
}

/// The base word an entry redirects to.
fn first_redirect(json: &str) -> Option<String> {
    #[derive(serde::Deserialize)]
    struct See {
        #[serde(default)]
        see: Vec<(String, String)>,
    }
    serde_json::from_str::<See>(json).ok()?.see.into_iter().next().map(|(word, _)| word)
}
