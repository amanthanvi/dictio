//! Suggestions as you type, and finding the entry for a selected word.

use std::{cmp::Reverse, ops::Range};

use fst::{Automaton, IntoStreamer, Streamer};
use serde::Serialize;

use crate::automaton::{Glob, Typo};
use crate::pack::{ALIAS, Pack, Record, unpack};
use crate::share::share;
use crate::text::{key, trim_selection};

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
    /// The hits are near spellings, because nothing starts with the query.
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
    /// The hit is only a form of another word, and `gloss` says which.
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
        let score = |id: u32| {
            let rank = i32::from(self.ranks()[id as usize] & !ALIAS);
            if spellings.contains(&id) { rank + SPELLING_BONUS } else { self.score(id) }
        };
        let rest = self.top(self.prefix(&k).filter(|&id| Some(id) != exact), score, limit * 2);
        self.extend(&mut hits, rest, limit);
        if hits.is_empty() {
            let hits = self.near(&k, limit.min(8));
            return Suggestions { guess: !hits.is_empty(), hits };
        }
        Suggestions { hits, guess: false }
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

    /// Other headwords that differ only in capitals, accents or punctuation,
    /// such as *Polish* on the page for *polish*. Mere forms are left out.
    pub fn lookalikes(&self, id: u32) -> Vec<String> {
        const WORTH_LISTING: i32 = 15;
        let Some(record) = self.record(id) else { return Vec::new() };
        let mut ids: Vec<u32> = self.ids(&key(record.display())).filter(|&i| i != id && !self.is_alias(i)).collect();
        ids.retain(|&i| self.score(i) >= WORTH_LISTING);
        ids.sort_by_key(|&i| Reverse(self.score(i)));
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
        let rank = self.ranks()[id as usize];
        i32::from(rank & !ALIAS) - if rank & ALIAS != 0 { FORM_PENALTY } else { 0 }
    }

    /// The `n` best ids, most common first, without sorting the whole range.
    fn top(&self, ids: impl Iterator<Item = u32>, score: impl Fn(u32) -> i32, n: usize) -> Vec<u32> {
        let mut buckets: Vec<Vec<u32>> = vec![Vec::new(); 256];
        for id in ids {
            let bucket = &mut buckets[(score(id) + 100) as usize];
            if bucket.len() < n {
                bucket.push(id);
            }
        }
        buckets.into_iter().rev().flatten().take(n).collect()
    }

    fn matching(&self, pattern: &str, listed: Option<u32>, hits: &mut Vec<Hit>, limit: usize) {
        /// The first pass is for words that score at least this, about one in
        /// thirteen. The choice affects only speed.
        const COMMON: i32 = 40;
        /// Shares of the dictionary, enough to keep slow and fast cores busy.
        const PARTS: u32 = 32;
        let Some(glob) = Glob::new(pattern) else { return };
        let part = |n: usize| (u64::from(self.len()) * n as u64 / u64::from(PARTS)) as u32;
        let search = |floor: i32| {
            let found = share(PARTS as usize, |n| self.walk(&glob, floor, part(n)..part(n + 1)));
            found.into_iter().flatten().filter(|&id| Some(id) != listed).collect::<Vec<u32>>()
        };
        // Enough common words leave no room for rarer ones.
        let mut ids = search(COMMON);
        if ids.len() < limit * 2 {
            ids = search(LOWEST);
        }
        self.extend(hits, self.top(ids.into_iter(), |id| self.score(id), limit * 2), limit);
    }

    /// The ids in `part` that match and score at least `floor`, in order.
    ///
    /// This is `Map::search`, except that it passes over the branches of the key
    /// index without a word that scores enough. Ids are in key order, so a
    /// branch holds the ids from its own first one up to that of the next.
    fn walk(&self, glob: &Glob, floor: i32, part: Range<u32>) -> Vec<u32> {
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
        let mut ids = Vec::new();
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
                ids.extend(found.filter(|id| part.contains(id)).filter(wanted));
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
        ids
    }

    /// Close spellings: "definately" finds *definitely*.
    fn near(&self, k: &str, limit: usize) -> Vec<Hit> {
        let max = match k.len() {
            0..=2 => return Vec::new(),
            3..=5 => 1,
            6..=48 => 2,
            // Nobody mistypes one letter in a paragraph.
            _ => return Vec::new(),
        };
        let typo = Typo::new(k, max);
        let mut found: Vec<(i32, u32)> = Vec::new();
        let mut stream = self.keys().search_with_state(&typo).into_stream();
        while let Some((candidate, value, state)) = stream.next() {
            let Some(distance) = typo.distance(&state) else { continue };
            // First letters are rarely wrong, and common words are likelier meant.
            let same_start = candidate.first() == k.as_bytes().first();
            let cost = i32::from(distance) * 45 + if same_start { 0 } else { 25 };
            found.extend(unpack(value).map(|id| (self.score(id) - cost, id)));
        }
        found.sort_by_key(|&(score, id)| (Reverse(score), id));
        let mut hits = Vec::new();
        self.extend(&mut hits, found.into_iter().map(|(_, id)| id).take(limit * 3).collect(), limit);
        hits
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
