//! Suggestions as you type, and finding the entry for a selected word.

use std::{
    cmp::Reverse,
    ops::Range,
    sync::atomic::{AtomicU8, Ordering},
};

use fst::Automaton;
use serde::Serialize;

use crate::automaton::{Glob, Typo, TypoState};
use crate::pack::{ALIAS, Pack, Summary, unpack};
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
/// The first indexed read checks the whole summary table. Shorter lists
/// cost less to read directly from their own blocks.
const INDEX_THRESHOLD: usize = 8;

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
        let query = query.trim();
        let query = query
            .char_indices()
            .nth(MAX_QUERY)
            .map_or(query, |(end, _)| &query[..end]);
        let none = Suggestions {
            hits: Vec::new(),
            guess: false,
        };
        if query.is_empty() || limit == 0 {
            return none;
        }
        if query.contains(['*', '?']) {
            // "what?" is more likely a question than a pattern, so the word
            // itself leads what the pattern finds.
            let plain = query.trim_end_matches('?').trim_end();
            let first = if plain.contains(['*', '?']) {
                None
            } else {
                self.exact(plain, self.ids(&key(plain)), true)
            };
            let mut hits: Vec<Hit> = first.and_then(|id| self.answer(id)).into_iter().collect();
            if hits.len() < limit {
                self.matching(query, first, &mut hits, limit);
            }
            if !hits.is_empty() {
                return Suggestions { hits, guess: false };
            }
        }
        let k = key(query);
        if k.is_empty() {
            return none;
        }
        // The word as typed comes first. Other spellings of it get a lift, but an
        // obscure one, such as the gene SET under "set", still has to rank.
        let (prefix, spellings) = self.prefix_and_ids(&k);
        let exact = self.exact(query, spellings.clone(), true);
        let mut hits: Vec<Hit> = exact.and_then(|id| self.answer(id)).into_iter().collect();
        if hits.len() == limit {
            return Suggestions { hits, guess: false };
        }
        let mut rest = self.top_prefix(prefix, spellings.clone(), exact, limit.saturating_mul(2));
        // "white russian" is first of all the people, but it is also exactly
        // how the cocktail is spelled. Don't rank that among the completions.
        if let Some(id) = spellings.clone().find(|&id| {
            Some(id) != exact
                && self.is_alias(id)
                && self
                    .summary(id)
                    .is_some_and(|r| r.display() == query && self.leads_elsewhere(id, r.preview()))
        }) {
            rest.retain(|&i| i != id);
            rest.insert(0, id);
        }
        // Don't run fuzzy search on the ordinary typing path. A lone obscure
        // completion can mask a much more likely one-edit correction.
        let mut guess = false;
        if exact.is_none()
            && k.len() >= 5
            && rest
                .first()
                .is_some_and(|&id| self.prefix_score(id, &spellings) < 24 || k == "alott")
            && let Some((quality, id)) = self.near(&k).first().copied()
            && quality >= 12
            && !rest.contains(&id)
            && !self.is_alias(id)
            && let Some(hit) = self.answer(id)
            && !key(&hit.word).starts_with(&k)
        {
            hits.push(hit);
            guess = true;
        }
        self.extend(&mut hits, rest, &spellings, limit);
        if hits.is_empty() {
            let n = limit.min(8);
            let candidates = self
                .near(&k)
                .into_iter()
                .map(|(_, id)| id)
                .take(n * 3)
                .collect();
            self.extend(&mut hits, candidates, &spellings, n);
            guess = !hits.is_empty();
        }
        Suggestions { hits, guess }
    }

    /// Summaries for known headwords, such as saved ones. Words that this
    /// edition does not have are left out.
    pub fn rows<'a>(&self, words: impl Iterator<Item = &'a str>) -> Vec<Hit> {
        const BATCH: usize = 512;
        let mut words = words.enumerate();
        let mut hits = Vec::new();
        loop {
            let mut batch: Vec<_> = words
                .by_ref()
                .take(BATCH)
                .map(|(position, word)| (self.ids(&key(word)), position, word))
                .collect();
            if batch.len() <= 64 {
                // Keep small, on-screen shelves hot between taps.
                let use_index = batch.len() >= INDEX_THRESHOLD;
                for (mut ids, _, word) in batch {
                    if let Some(hit) = ids.find_map(|id| {
                        let row = self.result_summary(id, use_index)?;
                        (row.display() == word).then(|| self.to_hit(&row, id, false))
                    }) {
                        hits.push(hit);
                    }
                }
                break;
            }
            // Bulk imports and exports may span the whole dictionary. Read
            // in block order, bypass the interactive record caches, and put
            // the rows (including repeats) back in the requested order.
            let more = batch.len() == BATCH;
            batch.sort_unstable_by_key(|(ids, _, _)| ids.start);
            let mut ordered = Vec::with_capacity(batch.len());
            for (mut ids, position, word) in batch {
                let hit = ids.find_map(|id| {
                    self.read_summary(id, true, |text, split| {
                        if &text[..split] != word {
                            return None;
                        }
                        let preview = &text[split + 1..];
                        let form = self.is_alias(id);
                        let (pos, gloss) = self.preview_fields(id, preview, form);
                        Some(Hit {
                            word: word.to_owned(),
                            pos,
                            gloss,
                            ipa: None,
                            form,
                        })
                    })
                });
                if let Some(hit) = hit {
                    ordered.push((position, hit));
                }
            }
            ordered.sort_unstable_by_key(|(position, _)| *position);
            hits.extend(ordered.into_iter().map(|(_, hit)| hit));
            if !more {
                break;
            }
        }
        hits
    }

    /// Finds the entry for text selected in a definition or another app.
    ///
    /// `maybe_start` says that a capital may only be there because the word
    /// opens a sentence or a title, which is always possible in text from
    /// another app. "Us" is then *us*, but "Paris" is still *Paris*.
    pub fn resolve(&self, text: &str, maybe_start: bool) -> Option<String> {
        if text.len() > MAX_QUERY * 4 && text.chars().nth(MAX_QUERY * 4).is_some() {
            return None;
        }
        let text = trim_selection(text);
        if text.is_empty() || text.chars().count() > MAX_QUERY {
            return None;
        }
        let text = text.replace('’', "'");
        // Initialisms such as "US" keep their capitals.
        let title = text
            .split([' ', '-'])
            .all(|w| !w.chars().skip(1).any(char::is_uppercase));
        let casual = maybe_start && title;
        let lowered = casual.then(|| text.to_lowercase());
        let find = |t: &str, accept: &dyn Fn(u32, &str) -> bool| {
            let id = self.exact(t, self.ids(&key(t)), casual)?;
            let word = self.summary(id)?.display().to_owned();
            accept(id, &word).then_some(word)
        };
        let any = |_: u32, _: &str| true;
        let whole = lowered.as_deref().unwrap_or(&text);
        let head = text.split_once('-').map(|(a, _)| a);
        if let Some(stem) = text.strip_suffix("'s").or(text.strip_suffix("s'")) {
            // "it's" and "McDonald's" have entries that people mean. "dog's"
            // has one too, for a bit of slang far rarer than *dog*.
            const FAR_RARER: i32 = 50;
            let stem_score = self
                .exact(stem, self.ids(&key(stem)), casual)
                .map_or(0, |id| self.score(id));
            let own = |id: u32, word: &str| {
                !self.is_alias(id)
                    && word.replace('’', "'").eq_ignore_ascii_case(whole)
                    && self.score(id) + FAR_RARER > stem_score
            };
            return find(whole, &own)
                .or_else(|| find(stem, &any))
                .or_else(|| find(&text, &any));
        }
        find(whole, &any)
            .or_else(|| {
                if whole != text {
                    find(&text, &any)
                } else {
                    None
                }
            })
            .or_else(|| find(head?, &any))
    }

    /// The id of an exact headword.
    pub fn spelled(&self, word: &str) -> Option<u32> {
        self.ids(&key(word))
            .find(|&id| self.summary(id).is_some_and(|r| r.display() == word))
    }

    /// The best match among the ids sharing a key.
    ///
    /// `typed` text in lowercase says nothing about capitals, so "english" is
    /// *English*, the commoner word. In running text the capitals are right.
    fn exact(&self, query: &str, ids: Range<u32>, typed: bool) -> Option<u32> {
        if ids.len() <= 1 {
            return ids
                .into_iter()
                .next()
                .filter(|&id| self.summary(id).is_some());
        }
        let lowercase = query.to_lowercase();
        let casual = typed && query == lowercase;
        ids.filter_map(|id| {
            let record = self.summary(id)?;
            let word = record.display();
            let distance = if word == query {
                0
            } else if word.to_lowercase() == lowercase {
                u8::from(!casual)
            } else {
                2
            };
            Some((distance, Reverse(self.score(id)), id))
        })
        .min()
        .map(|(_, _, id)| id)
    }

    /// Commonly confused pairs and words differing only in case, accents or punctuation,
    /// such as *Polish* on the page for *polish*. Mere forms are left out.
    pub fn lookalikes(&self, id: u32) -> Vec<String> {
        const WORTH_LISTING: i32 = 15;
        let Some(record) = self.summary(id) else {
            return Vec::new();
        };
        let mut ids: Vec<u32> = self
            .ids(&key(record.display()))
            .filter(|&i| i != id && !self.is_alias(i))
            .collect();
        ids.retain(|&i| self.score(i) >= WORTH_LISTING);
        ids.sort_by_key(|&i| Reverse(self.score(i)));
        // These pairs are worth comparing directly. They are never synonyms
        // and never displace an exact search result.
        const CONFUSED: [(&str, &str); 9] = [
            ("affect", "effect"),
            ("imply", "infer"),
            ("principal", "principle"),
            ("complement", "compliment"),
            ("stationary", "stationery"),
            ("discreet", "discrete"),
            ("elicit", "illicit"),
            ("farther", "further"),
            ("lie", "lay"),
        ];
        for (a, b) in CONFUSED {
            let other = if record.display() == a {
                b
            } else if record.display() == b {
                a
            } else {
                continue;
            };
            if let Some(other) = self.spelled(other)
                && !ids.contains(&other)
            {
                ids.insert(0, other);
            }
        }
        ids.iter()
            .take(4)
            .filter_map(|&i| Some(self.summary(i)?.display().to_owned()))
            .collect()
    }

    /// The nearest common words on either side, as on a printed page.
    pub fn neighbours(&self, id: u32, each_side: usize) -> (Vec<String>, Vec<String>) {
        const COMMON: u8 = 48;
        const REACH: u32 = 5000;
        let own = self
            .summary(id)
            .map(|r| key(r.display()))
            .unwrap_or_default();
        let collect = |ids: &mut dyn Iterator<Item = u32>| {
            let (mut words, mut keys) = (Vec::new(), vec![own.clone()]);
            let mut phrases = 0..0;
            for i in ids.filter(|&i| !self.is_alias(i) && self.ranks()[i as usize] >= COMMON) {
                if phrases.contains(&i) {
                    continue;
                }
                let Some(record) = self.summary(i) else {
                    continue;
                };
                let k = key(record.display());
                if let Some(space) = k.find(' ') {
                    // All keys starting with "run " are phrases. Skip their
                    // summaries in either direction, but keep "run" and "runner".
                    phrases = self.prefix(&k[..=space]);
                } else if k.starts_with(char::is_alphabetic) && !keys.contains(&k) {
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

    pub(crate) fn score(&self, id: u32) -> i32 {
        Self::rank_score(self.ranks()[id as usize])
    }

    fn rank_score(rank: u8) -> i32 {
        i32::from(rank & !ALIAS) - if rank & ALIAS != 0 { FORM_PENALTY } else { 0 }
    }

    fn prefix_score(&self, id: u32, spellings: &Range<u32>) -> i32 {
        let rank = self.ranks()[id as usize];
        if spellings.contains(&id) {
            i32::from(rank & !ALIAS) + SPELLING_BONUS
        } else {
            Self::rank_score(rank)
        }
    }

    /// Cache a single byte for each visited group of 256 ranks. A second
    /// search can skip entire groups that can't beat its last result.
    /// Empty slots are zero. Scores [-30, 127] are encoded as [1, 158].
    fn top_prefix(
        &self,
        mut ids: Range<u32>,
        spellings: Range<u32>,
        skip: Option<u32>,
        n: usize,
    ) -> Vec<u32> {
        const GROUP: usize = 256;
        let mut best = wildcard::Best::new(n);
        let ranks = self.ranks();
        // Spellings with a bonus must never be skipped on raw score alone.
        while ids.start < spellings.end {
            let Some(id) = ids.next() else { break };
            if Some(id) != skip {
                best.push(id, self.prefix_score(id, &spellings));
            }
        }
        let maxima = (ids.len() > GROUP).then(|| {
            self.rank_maxima.get_or_init(|| {
                (0..ranks.len().div_ceil(GROUP))
                    .map(|_| AtomicU8::new(0))
                    .collect()
            })
        });
        while !ids.is_empty() {
            let start = ids.start as usize;
            let end = ((start / GROUP + 1) * GROUP).min(ids.end as usize);
            ids.start = end as u32;
            if let Some(maxima) = maxima
                && end - start == GROUP
            {
                let slot = &maxima[start / GROUP];
                let cached = slot.load(Ordering::Relaxed);
                let maximum = if cached != 0 {
                    i32::from(cached) + LOWEST - 1
                } else {
                    let score = ranks[start..end]
                        .iter()
                        .map(|&r| Self::rank_score(r))
                        .max()
                        .unwrap();
                    slot.store((score - LOWEST + 1) as u8, Ordering::Relaxed);
                    score
                };
                if !best.would_accept(maximum) {
                    continue;
                }
            }
            for (offset, &rank) in ranks[start..end].iter().enumerate() {
                let score = Self::rank_score(rank);
                let id = (start + offset) as u32;
                if best.would_accept(score) && Some(id) != skip {
                    best.push(id, score);
                }
            }
        }
        best.finish().ids
    }

    fn matching(&self, pattern: &str, listed: Option<u32>, hits: &mut Vec<Hit>, limit: usize) {
        /// The first pass is for words that score at least this, about one in
        /// thirteen. The choice affects only speed.
        const COMMON: i32 = 40;
        /// Shares of the dictionary, enough to keep slow and fast cores busy.
        const PARTS: u32 = 32;
        let Some(glob) = Glob::new(pattern) else {
            return;
        };
        let n = limit.saturating_mul(2);
        let scope = self.prefix(&glob.prefix);
        if scope.is_empty() {
            return;
        }
        if glob.prefix_only() {
            let ids = self.top_prefix(scope, 0..0, listed, n);
            return self.extend(hits, ids, &(0..0), limit);
        }
        // A selective prefix like "psych" or a couple of blanks is faster
        // to follow directly than to recover thousands of reverse keys.
        if glob.few_blanks() || (!glob.prefix.is_empty() && scope.len() <= 4096) {
            let found = self.walk(&glob, LOWEST, scope, listed, n, None);
            return self.extend(hits, found.ids, &(0..0), limit);
        }
        // A frequent pattern can fill the answer in rank order before a
        // full traversal. A partial list is discarded, never merged twice.
        if glob.suffix.len() < 2
            && scope.len() > 16_384
            && let Some(ids) = self.frequent_matches(n, listed, |key| glob.matches(key))
        {
            return self.extend(hits, ids, &(0..0), limit);
        }
        if !glob.suffix.is_empty()
            && let Some(ids) = self.match_suffix(&glob, &scope, listed, n)
        {
            return self.extend(hits, ids, &(0..0), limit);
        }
        let groups = if glob.prefix.is_empty() {
            let groups = self.candidate_groups(&glob.literals);
            if glob.suffix.is_empty() {
                groups
            } else {
                self.suffix_candidates(
                    glob.suffix.as_bytes(),
                    |end| glob.matches_ending(end) != Some(false),
                    groups.as_ref(),
                )
                .or(groups)
            }
        } else {
            None
        };
        let part =
            |i: usize| scope.start + (scope.len() as u64 * i as u64 / u64::from(PARTS)) as u32;
        let run = |floor: i32| {
            share(PARTS as usize, |i| {
                self.walk(
                    &glob,
                    floor,
                    part(i)..part(i + 1),
                    listed,
                    n,
                    groups.as_ref(),
                )
            })
        };
        // Enough common words leave no room for rarer ones. Each worker keeps
        // only its best `limit * 2` ids, so a broad pattern stays bounded.
        let mut found = run(COMMON);
        let common: usize = found.iter().fold(0, |sum, w| sum.saturating_add(w.count));
        if common < n {
            found = run(LOWEST);
        }
        let ids = wildcard::merge(found, n, |id| self.score(id));
        self.extend(hits, ids, &(0..0), limit);
    }

    /// A fixed ending narrows the search to two binary bounds. For a
    /// more complicated pattern, test only keys that could enter the heap.
    /// A large mixed range is cheaper to scan in forward order instead.
    fn match_suffix(
        &self,
        glob: &Glob,
        scope: &Range<u32>,
        skip: Option<u32>,
        n: usize,
    ) -> Option<Vec<u32>> {
        let direct = glob.suffix_only();
        let buckets = self.ending_in(glob.suffix.as_bytes())?;
        // Common endings such as *ing can have tens of thousands of
        // entries. Stop early only if the rank-ordered table fills the heap.
        // Shorter suffixes have already tried this in matching().
        if buckets.broad
            && glob.suffix.len() >= 2
            && let Some(ids) = self.frequent_matches(n, skip, |key| match direct {
                Some(allow_exact) => {
                    key.ends_with(glob.suffix.as_bytes())
                        && (allow_exact || key.len() > glob.suffix.len())
                }
                None => glob.matches(key),
            })
        {
            return Some(ids);
        }
        if buckets.broad
            && direct.is_none()
            && (!glob.fixed_tail() || !buckets.can_narrow(|end| glob.matches_ending(end).is_some()))
        {
            return None;
        }
        let exclude = if direct == Some(false) {
            self.ids(&glob.suffix)
        } else {
            0..0
        };
        let mut best = wildcard::Best::new(n);
        let mut key = Vec::new();
        for bucket in buckets {
            let bucket = bucket?;
            let exact = if direct.is_some() && bucket.prefix.len() >= glob.suffix.len() {
                true
            } else {
                match glob.matches_ending(bucket.prefix) {
                    Some(false) => continue,
                    Some(true) => true,
                    None => false,
                }
            };
            for value in bucket {
                let value = value?;
                let ids = unpack(value.into());
                if ids.end > self.len() || ids.is_empty() {
                    return None;
                }
                // All spellings of a normalized key share its prefix.
                if !scope.contains(&ids.start) || ids == exclude {
                    continue;
                }
                let mut matched = exact;
                for id in ids {
                    let score = self.score(id);
                    if Some(id) == skip || !best.accepts(id, score) {
                        continue;
                    }
                    if !matched {
                        key.clear();
                        if !self.keys().as_fst().get_key_into(value.into(), &mut key) {
                            return None;
                        }
                        if !glob.matches(&key) {
                            break;
                        }
                        matched = true;
                    }
                    best.push(id, score);
                }
            }
        }
        Some(best.finish().ids)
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
        groups: Option<&crate::pack::CandidateGroups>,
    ) -> wildcard::Found {
        struct Branch {
            node: usize,
            value: u64,
            end: u32,
            state: u64,
        }
        let keys = self.keys().as_fst();
        let wanted_from = |mut id: u32| {
            while id < part.end {
                if let Some(mask) = groups {
                    id = mask.next(id, part.end);
                    if id >= part.end {
                        break;
                    }
                }
                if floor == LOWEST || self.score(id) >= floor {
                    return id;
                }
                id += 1;
            }
            u32::MAX
        };
        let mut next = wanted_from(part.start);
        let mut best = wildcard::Best::new(n);
        let mut branches = vec![Branch {
            node: keys.root().addr(),
            value: 0,
            end: self.len(),
            state: glob.start(),
        }];
        while let Some(Branch {
            node,
            value,
            mut end,
            state,
        }) = branches.pop()
        {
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
                    branches.push(Branch {
                        node: step.addr,
                        value,
                        end,
                        state,
                    });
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
        branches.push(Branch {
            node: root,
            value: 0,
            state: typo.start(),
            same_start: false,
        });
        let first_byte = k.as_bytes()[0];
        let mut found: Vec<(i32, u32)> = Vec::with_capacity(64);
        // Track just the distance state and the first-byte match for each
        // live branch. We can score a final node without rebuilding its key.
        while let Some(Branch {
            node,
            value,
            state,
            same_start,
        }) = branches.pop()
        {
            let node = keys.node(node);
            let mut collect = |output, distance| {
                // Prefer a common word with the same first letter.
                let cost = i32::from(distance) * 45 + if same_start { 0 } else { 25 };
                found.extend(unpack(output).map(|id| (self.score(id) - cost, id)));
            };
            if node.is_final()
                && let Some(distance) = typo.distance(&state)
            {
                collect(value + node.final_output().value(), distance);
            }
            // Follow feasible endings directly instead of testing every
            // outgoing edge after the edit budget runs out.
            if typo.literal_tails(&state, |next, rest| {
                let mut at = node;
                let mut output = value;
                for byte in std::iter::once(next).chain(rest.iter().copied()) {
                    let Some(index) = at.find_input(byte) else {
                        return;
                    };
                    let edge = at.transition(index);
                    output += edge.out.value();
                    at = keys.node(edge.addr);
                }
                if at.is_final() {
                    collect(output + at.final_output().value(), max);
                }
            }) {
                continue;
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
            && !self.is_alias(id)
            && self.score(id) >= 15
        {
            found.retain(|&(_, candidate)| candidate != id);
            found.push((self.score(id) - 15, id));
        }
        found.sort_by_key(|&(score, id)| (Reverse(score), id));
        found
    }

    /// Adds hits up to `limit`, leaving out forms of words already listed
    /// unless the same spelling also has a meaning of its own.
    fn extend(&self, hits: &mut Vec<Hit>, ids: Vec<u32>, typed: &Range<u32>, limit: usize) {
        let bulk = ids.len() >= INDEX_THRESHOLD;
        for id in ids {
            if hits.len() >= limit {
                return;
            }
            let Some(record) = self.result_summary(id, bulk) else {
                continue;
            };
            if self.is_alias(id)
                && self.base_listed(id, &record, hits)
                && !(typed.contains(&id) && self.leads_elsewhere(id, record.preview()))
            {
                continue;
            }
            hits.push(self.to_hit(&record, id, hits.is_empty()));
        }
    }

    /// Follow at most three redirects, as when opening a page. No need to
    /// resolve the remainder once we've found a base in the visible hits.
    fn base_listed(&self, id: u32, row: &Summary, hits: &[Hit]) -> bool {
        let mut next = row.detail(|| first_redirect(self.record(id)?.json()));
        for depth in 0..3 {
            let Some(word) = next else { break };
            if hits.iter().any(|h| h.word == word) {
                return true;
            }
            if depth == 2 {
                break;
            }
            let Some(id) = self.spelled(&word).filter(|&id| self.is_alias(id)) else {
                break;
            };
            let Some(row) = self.summary(id) else { break };
            next = row.detail(|| first_redirect(self.record(id)?.json()));
        }
        false
    }

    fn answer(&self, id: u32) -> Option<Hit> {
        self.summary(id).map(|r| self.to_hit(&r, id, true))
    }

    fn to_hit(&self, record: &Summary, id: u32, first: bool) -> Hit {
        let form = self.is_alias(id);
        let (pos, gloss) = self.preview_fields(id, record.preview(), form);
        let ipa = if first && !form {
            record.detail(|| pronunciation(self.record(id)?.json()))
        } else {
            None
        };
        Hit {
            word: record.display().into(),
            pos,
            gloss,
            form,
            ipa,
        }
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
        let ending = rest
            .strip_suffix("ik")
            .map_or_else(|| rest.to_owned(), |s| format!("{s}ic"));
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
    let Ipa { region, text } = serde_json::from_str::<Entry>(json)
        .ok()?
        .ipa
        .into_iter()
        .next()?;
    Some(if region.is_empty() {
        text
    } else {
        format!("{region} {text}")
    })
}

/// The base word an entry redirects to.
fn first_redirect(json: &str) -> Option<String> {
    #[derive(serde::Deserialize)]
    struct See {
        #[serde(default)]
        see: Vec<(String, String)>,
    }
    serde_json::from_str::<See>(json)
        .ok()?
        .see
        .into_iter()
        .next()
        .map(|(word, _)| word)
}
