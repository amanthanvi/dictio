//! Editorial rules: which Wiktionary material appears, and in what order.

use std::collections::{HashMap, HashSet};
use std::sync::LazyLock;

use crate::entry::*;
use crate::raw::*;

/// Meanings shown per part of speech before "more meanings".
const SHOWN: usize = 4;
const SHOWN_SUB: usize = 2;
const MAX_EXAMPLES: usize = 1;
const MAX_EXAMPLE_CANDIDATES: usize = 3;
const MAX_RELATED: usize = 24;
const MAX_ORIGIN: usize = 700;

/// Out of use, or wrong. A word with only these is treated as a form of its
/// base word when it has one: *went* is "go", not "a course; a path".
const MINOR: &[&str] = &[
    "obsolete",
    "archaic",
    "rare",
    "dated",
    "uncommon",
    "historical",
    "dialectal",
    "nonstandard",
    "nonce-word",
    "no-longer-productive",
    "misspelling",
    "eye-dialect",
    "pronunciation-spelling",
];

/// Labelled when shown, but never the first thing an unrelated lookup meets.
const ASIDE: &[&str] = &[
    "slang",
    "vulgar",
    "slur",
    "offensive",
    "derogatory",
    "pejorative",
    "taboo",
    "ethnic",
    "regional",
];

/// Wiktextract writes places with a capital. A meaning known only in some other
/// place, such as Bermuda, is an aside.
const WIDESPREAD: &[&str] = &[
    "US",
    "UK",
    "British",
    "American",
    "Commonwealth",
    "Canada",
    "Australia",
    "New-Zealand",
    "North-America",
    "Britain",
    "Latin",
    "Greek",
];

fn standing(tags: &[String]) -> Standing {
    let any = |list: &[&str]| tags.iter().any(|t| list.contains(&t.as_str()));
    let place = |t: &String| t.starts_with(|c: char| c.is_ascii_uppercase());
    match () {
        _ if any(MINOR) => Standing::Minor,
        _ if any(ASIDE) || (tags.iter().any(place) && !any(WIDESPREAD)) => Standing::Aside,
        _ => Standing::Everyday,
    }
}

pub fn pos_name(pos: &str) -> &str {
    match pos {
        "adj" => "adjective",
        "adv" => "adverb",
        "name" => "proper noun",
        "intj" => "interjection",
        "prep" => "preposition",
        "pron" => "pronoun",
        "conj" => "conjunction",
        "det" => "determiner",
        "num" => "numeral",
        "prep_phrase" => "prepositional phrase",
        "adv_phrase" => "adverbial phrase",
        "abbrev" => "abbreviation",
        "character" => "letter",
        "punct" => "punctuation mark",
        "postp" => "postposition",
        "combining_form" => "combining form",
        "interfix" | "infix" | "circumfix" | "affix" => "affix",
        other => other,
    }
}

/// Wiktionary's examples are sometimes bleak or crude where the word is not.
/// Nobody looking up "run" needs that.
fn grim(text: &str) -> bool {
    const WORDS: &[&str] = &[
        "abortion",
        "corpse",
        "cunt",
        "fuck",
        "fucked",
        "fucking",
        "genocide",
        "hitler",
        "holocaust",
        "incest",
        "kkk",
        "miscarriage",
        "molested",
        "murder",
        "murdered",
        "nazi",
        "nazis",
        "overdose",
        "paedophile",
        "pedophile",
        "penis",
        "porn",
        "raped",
        "rape",
        "rapist",
        "shit",
        "shitty",
        "slut",
        "stillborn",
        "strangled",
        "suicide",
        "tortured",
        "whore",
    ];
    text.to_lowercase()
        .split(|c: char| !c.is_alphanumeric())
        .any(|w| WORDS.contains(&w))
}

const CRUDE: &[&str] = &["vulgar", "slur", "offensive", "derogatory", "ethnic"];

/// Whether most meanings are crude, or slang for sex, which is how Wiktionary
/// files most phrases that would be a surprise under "polish".
pub fn crude(raws: &[Raw]) -> bool {
    let crude = |s: &RawSense| {
        if s.tags.iter().any(|t| CRUDE.contains(&t.as_str())) {
            return true;
        }
        if !s
            .tags
            .iter()
            .any(|t| ["slang", "euphemistic", "idiomatic", "humorous"].contains(&t.as_str()))
        {
            return false;
        }
        let gloss = s
            .glosses
            .last()
            .map(|g| g.to_lowercase())
            .unwrap_or_default();
        ["masturbat", "sexual", "penis", "vagina", "ejaculat"]
            .iter()
            .any(|w| gloss.contains(w))
    };
    // The first sense breaks a tie. One slang use of "AIDS" does not make it a crude word.
    let mut senses = raws.iter().flat_map(|r| &r.senses).map(crude);
    let Some(first) = senses.next() else {
        return false;
    };
    let mut balance: isize = if first { 1 } else { -1 };
    for flagged in senses {
        balance += if flagged { 1 } else { -1 };
    }
    balance > 0 || balance == 0 && first
}

/// Dictionary lookups for the current page and related words.
pub struct Context<'a> {
    /// Whether a spelling has a page of its own.
    pub known: &'a (dyn Fn(&str) -> bool + Sync),
    /// How common a word is: 3 is once per million words, 6 once per thousand.
    pub zipf: &'a (dyn Fn(&str) -> f32 + Sync),
    /// Whether a word is mostly crude or offensive. For the current
    /// headword this must be the result of calling [`crude`] on its whole page.
    pub crude: &'a (dyn Fn(&str) -> bool + Sync),
}

/// Builds an entry from all records that share a spelling.
pub fn entry(word: &str, raws: &[Raw], context: &Context) -> Entry {
    let mut out = Entry {
        crude: (context.crude)(word),
        ..Entry::default()
    };
    let mut current: Option<String> = None;

    for raw in raws {
        let mut senses = Vec::new();
        for s in &raw.senses {
            add_sense(&mut senses, word, s, context);
        }
        if senses.is_empty() {
            continue;
        }
        fold(&mut senses);
        let part = Part {
            pos: pos_name(&raw.pos).to_owned(),
            forms: inflections(word, &raw.forms)
                .into_iter()
                .map(|(f, _)| f)
                .filter(|f| !periphrastic(f))
                .collect(),
            ipa: pronunciations(&raw.sounds),
            groups: groups(word, raw, &senses, context),
            senses,
        };
        let number = raw
            .etymology_number
            .as_ref()
            .map(|n| n.to_string())
            .unwrap_or_default();
        if current.as_ref() != Some(&number) || out.words.is_empty() {
            out.words.push(Homograph {
                origin: origin(word, &raw.etymology_text),
                parts: Vec::new(),
            });
            current = Some(number);
        }
        let home = out.words.last_mut().unwrap();
        // Wiktionary sometimes repeats a part of speech under one etymology.
        match home.parts.iter_mut().find(|p| p.pos == part.pos) {
            Some(p) => {
                p.senses.extend(part.senses);
                for g in part.groups {
                    merge_group(&mut p.groups, g);
                }
                fold(&mut p.senses);
            }
            None => home.parts.push(part),
        }
    }

    // Everyday homographs first, and *a* the article before A the letter. The
    // sort is stable, so ties keep their order.
    out.words.sort_by_key(|h| {
        let best = h
            .parts
            .iter()
            .flat_map(|p| &p.senses)
            .map(|s| s.standing)
            .min();
        (best, h.parts[0].pos == "letter")
    });
    lead_with_chosen(word, &mut out.words);
    select_unique_examples(&mut out.words);
    out.see = redirects(word, &out, context);
    if out.see.is_empty() {
        out.also = also(word, &out, context);
    }
    lift_shared_ipa(&mut out);
    out
}

/// Applies `first.txt`, the list of entries whose first meaning is chosen by hand.
fn lead_with_chosen(word: &str, words: &mut [Homograph]) {
    static CHOSEN: LazyLock<HashMap<&str, (&str, &str)>> = LazyLock::new(|| {
        let lines = include_str!("../first.txt")
            .lines()
            .filter(|l| !l.starts_with('#'));
        lines
            .map(|l| {
                let mut fields = l.split('|').map(str::trim);
                let mut next = || {
                    fields
                        .next()
                        .unwrap_or_else(|| panic!("first.txt: incomplete line {l:?}"))
                };
                (next(), (next(), next()))
            })
            .collect()
    });
    let Some(&(pos, start)) = CHOSEN.get(word) else {
        return;
    };
    for h in 0..words.len() {
        for p in 0..words[h].parts.len() {
            let part = &mut words[h].parts[p];
            let Some(s) = part
                .senses
                .iter()
                .position(|s| s.gloss.starts_with(start))
                .filter(|_| part.pos == pos)
            else {
                continue;
            };
            part.senses[s].standing = Standing::Everyday;
            // The railway sense sits under a broad group alongside retinues
            // and processions. Keep its place in that group, but show it first.
            if word == "train" {
                let sub = &mut part.senses[s].sub;
                let railway = sub
                    .iter()
                    .position(|v| {
                        v.gloss
                            .starts_with("A mechanical (originally steam-powered")
                    })
                    .expect("check the railway sense of train");
                sub[railway].standing = Standing::Everyday;
                sub[..=railway].rotate_right(1);
                fold_to(sub, SHOWN_SUB);
            }
            part.senses[..=s].rotate_right(1);
            fold(&mut part.senses);
            words[h].parts[..=p].rotate_right(1);
            words[..=h].rotate_right(1);
            return;
        }
    }
    panic!("first.txt: {word} has no {pos} meaning that starts {start:?}");
}

/// How a word relates to its base word.
#[derive(Clone, Copy, PartialEq, Debug)]
enum Relation {
    /// "plural of", "simple past of"
    Inflection,
    /// "alternative spelling of", "archaic form of"
    Variant,
    Misspelling,
}

/// Splits "archaic form of have" into its relation and base word.
///
/// Every word before "of" has to be a term of grammar. Definitions are full of
/// "in the form of" and "one who", and *mitochondrion* is not a form of ATP.
/// Relations that make a new word, such as "agent noun of run", do not count.
fn relation(gloss: &str) -> Option<(Relation, &str)> {
    const INFLECTION: &[&str] = &[
        "plural",
        "singular",
        "participle",
        "gerund",
        "past",
        "present",
        "indicative",
        "subjunctive",
        "imperative",
        "comparative",
        "superlative",
        "genitive",
    ];
    const VARIANT: &[&str] = &["form", "spelling", "typography", "variant"];
    const MISSPELLING: &[&str] = &["misspelling", "misconstruction"];
    const FILLER: &[&str] = &[
        "simple",
        "and",
        "or",
        "first-person",
        "second-person",
        "third-person",
        "degree",
        "alternative",
        "letter-case",
        "obsolete",
        "archaic",
        "dated",
        "rare",
        "uncommon",
        "nonstandard",
        "standard",
        "informal",
        "deliberate",
        "pronunciation",
        "eye",
        "dialect",
        "dialectal",
        "honorific",
        "early",
        "modern",
        "non-oxford",
        "british",
        "english",
        "american",
        "us",
        "uk",
        "commonwealth",
        "ireland",
        "irish",
        "canada",
        "canadian",
        "australia",
        "australian",
        "scottish",
        "new",
        "zealand",
    ];
    let (before, base) = gloss.split_once(" of ")?;
    let words: Vec<String> = before
        .to_lowercase()
        .split([' ', ','])
        .filter(|w| !w.is_empty())
        .map(str::to_owned)
        .collect();
    let has = |list: &[&str]| words.iter().any(|w| list.contains(&w.as_str()));
    let known = |w: &String| {
        [INFLECTION, VARIANT, MISSPELLING, FILLER]
            .iter()
            .any(|l| l.contains(&w.as_str()))
    };
    // "Form of growth" is a definition. "Dated form of" is not.
    if !words.iter().all(known) || before.eq_ignore_ascii_case("form") {
        return None;
    }
    let kind = match () {
        _ if has(MISSPELLING) => Relation::Misspelling,
        _ if has(INFLECTION) => Relation::Inflection,
        _ if has(VARIANT) => Relation::Variant,
        _ => return None,
    };
    Some((kind, base))
}

/// Words to show instead of this one, when it has no everyday meaning of its
/// own: `leaves` is only ever a form of *leaf* or *leave*.
fn redirects(word: &str, entry: &Entry, context: &Context) -> Vec<(String, String)> {
    let zipf = context.zipf;
    let senses = || {
        entry
            .words
            .iter()
            .flat_map(|h| &h.parts)
            .flat_map(|p| &p.senses)
            .flat_map(|s| std::iter::once(s).chain(&s.sub))
    };
    // A page that opens with "plural of mouse" is about that, even if someone
    // somewhere also uses "mice" as a verb. The same goes for a misspelling of
    // a much commoner word.
    let first = entry.words.first().and_then(|h| h.parts.first());
    let opens_as_form = first.is_some_and(|p| p.senses.iter().all(|s| !s.to.is_empty()));
    let misspelt =
        senses().any(|s| kind(s) == Some(Relation::Misspelling) && zipf(&s.to) >= zipf(word) + 1.0);
    // Places are not always tagged, but they are capitalised in the label.
    let local = |s: &Sense| {
        s.standing >= Standing::Aside || s.label.starts_with(|c: char| c.is_uppercase())
    };
    let ignorable =
        |s: &Sense| s.standing == Standing::Minor || (opens_as_form || misspelt) && local(s);

    let mut see: Vec<&Sense> = Vec::new();
    let mut defines = false;
    for s in senses() {
        let placed =
            s.standing == Standing::Aside || s.label.starts_with(|c: char| c.is_uppercase());
        defines |= s.to.is_empty() && s.sub.is_empty() && relation(&s.gloss).is_none() && !placed;
        if !s.to.is_empty() {
            if !see.iter().any(|x| x.to == s.to) {
                see.push(s);
            }
        } else if !ignorable(s) && s.sub.is_empty() {
            return Vec::new();
        }
    }
    // *sooth* means "truth" and *forth* means "forward". That one was once a
    // spelling of *soothe*, and the other is a slip for *fourth*, is no reason
    // to show those instead.
    if defines
        && see
            .iter()
            .all(|s| kind(s) != Some(Relation::Inflection) && s.standing == Standing::Minor)
    {
        return Vec::new();
    }
    // *hath* is a form of *have* before it is a variant of *hauth*, and
    // *imagines* belongs to *imagine* before *imago*.
    let commonest = see.iter().map(|s| zipf(&s.to)).fold(0.0, f32::max);
    see.sort_by_key(|s| {
        (
            kind(s) == Some(Relation::Variant),
            zipf(&s.to) < commonest - 1.5,
            s.standing,
        )
    });
    see.truncate(4);
    see.into_iter().map(link).collect()
}

/// Base words worth pointing out at the top, because the meanings that name
/// them come further down the page.
fn also(word: &str, entry: &Entry, context: &Context) -> Vec<(String, String)> {
    let likelier = |s: &Sense| {
        kind(s) == Some(Relation::Misspelling) && (context.zipf)(&s.to) > (context.zipf)(word) + 0.3
    };
    let mut out: Vec<(String, String)> = Vec::new();
    for (n, part) in entry.words.iter().flat_map(|h| &h.parts).enumerate() {
        for s in part.senses.iter().filter(|s| !s.to.is_empty()) {
            let worthwhile = likelier(s) || n > 0 && s.standing == Standing::Everyday;
            if worthwhile && !out.iter().any(|(to, _)| *to == s.to) {
                out.push(link(s));
            }
        }
    }
    out.truncate(2);
    out
}

fn kind(s: &Sense) -> Option<Relation> {
    relation(&s.gloss)
        .filter(|_| !s.to.is_empty())
        .map(|(kind, _)| kind)
}

/// The base word and the relation in words, to be read mid-sentence.
fn link(s: &Sense) -> (String, String) {
    let text = s.gloss.trim_end_matches(['.', ':', ' ']);
    let first = text.split([' ', ',']).next().unwrap_or_default();
    let place = [
        "US",
        "UK",
        "British",
        "Commonwealth",
        "Non-Oxford",
        "Early",
        "American",
        "Irish",
        "Canadian",
        "Australian",
    ];
    if place.contains(&first) {
        (s.to.clone(), text.to_owned())
    } else {
        (s.to.clone(), uncapitalised(text))
    }
}

/// A page that only says how else a word is spelled.
pub struct Variant {
    pub base: String,
    /// The variant is out of use, or of one meaning only, as in "alternative
    /// spelling of mat (“an alloy in coppersmithing”)". Few people mean it.
    pub narrow: bool,
}

pub fn variant(entry: &Entry) -> Option<Variant> {
    let (base, text) = entry.see.first()?;
    let (kind, rest) = relation(text)?;
    let dated = ["obsolete", "archaic", "dated", "rare", "uncommon"]
        .iter()
        .any(|w| text.starts_with(w));
    (kind != Relation::Inflection).then(|| Variant {
        base: base.clone(),
        narrow: dated || rest.contains('('),
    })
}

pub fn is_inflection(gloss: &str) -> bool {
    relation(gloss).is_some_and(|(kind, _)| kind == Relation::Inflection)
}

fn uncapitalised(text: &str) -> String {
    let mut chars = text.chars();
    chars
        .next()
        .map(|c| c.to_lowercase().chain(chars).collect())
        .unwrap_or_default()
}

fn gloss(raw: &RawSense) -> Option<&String> {
    raw.glosses.last().filter(|g| !g.trim().is_empty())
}

/// Some pages exist only to hold translations and define nothing.
pub fn defines_something(page: &[Raw]) -> bool {
    page.iter()
        .flat_map(|r| &r.senses)
        .any(|s| gloss(s).is_some())
}

fn add_sense(list: &mut Vec<Sense>, word: &str, raw: &RawSense, context: &Context) {
    let Some(last) = gloss(raw) else { return };
    let mut sense = Sense {
        label: label(raw),
        gloss: tidy(last),
        standing: standing(&raw.tags),
        ..Sense::default()
    };

    // Abbreviations keep their own page: the expansion is their meaning.
    let expands = [
        "abbreviation",
        "initialism",
        "acronym",
        "ellipsis",
        "clipping",
        "contraction",
    ];
    if !raw.tags.iter().any(|t| expands.contains(&t.as_str()))
        && let Some((kind, base)) = relation(&sense.gloss)
    {
        // Some spellings are only linked in prose: "Commonwealth and
        // Ireland standard spelling of color."
        let links = raw
            .form_of
            .iter()
            .chain(&raw.alt_of)
            .map(|l| l.word.as_str());
        let prose = Some(base.trim_end_matches('.')).filter(|w| w.split(' ').count() <= 3);
        let to = links
            .chain(prose)
            .find_map(|l| target(word, l, context.known))
            .unwrap_or_default();
        let (own, base) = ((context.zipf)(word), (context.zipf)(&to));
        if kind == Relation::Variant && base + 1.0 < own && !to.eq_ignore_ascii_case(word) {
            // *sooth* may be a variant of *saunth*, but nobody means that.
            sense.standing = Standing::Minor;
        } else {
            sense.to = to;
        }
    }

    // Quotations from published works are left out: their licence is not
    // Wiktionary's to give. Editors' own examples carry no source.
    sense.examples = pick_examples(word, &sense, raw);
    sense.similar = related(word, raw.synonyms.iter(), context);
    sense.opposite = related(word, raw.antonyms.iter(), context);

    // `glosses` is the path from the parent meaning down to this one.
    let mut list = list;
    for parent in &raw.glosses[..raw.glosses.len() - 1] {
        let parent = tidy(parent);
        // Wiktextract sometimes shortens "A group of ten, particularly:"
        // to "A group of ten" on the path to each child. Reunite the
        // heading with its children instead of leaving a dangling clause.
        if let Some(previous) = list.last_mut()
            && previous.gloss.strip_suffix(", particularly") == Some(parent.as_str())
        {
            previous.gloss.truncate(parent.len());
        }
        if list.last().is_none_or(|s| s.gloss != parent) {
            list.push(Sense {
                gloss: parent,
                standing: sense.standing,
                ..Sense::default()
            });
        }
        let node = list.last_mut().unwrap();
        // A parent stands as high as the best meaning under it.
        node.standing = node.standing.min(sense.standing);
        list = &mut node.sub;
    }
    list.push(sense);
}

/// The headword a "form of" link names, when the dictionary has it.
fn target(word: &str, link: &str, known: &dyn Fn(&str) -> bool) -> Option<String> {
    [
        link,
        link.split([',', ';', '(']).next()?,
        link.split(" and ").next()?,
        link.split(" or ").next()?,
    ]
    .into_iter()
    .map(str::trim)
    .find(|t| !t.is_empty() && *t != word && known(t))
    .map(str::to_owned)
}

/// Puts everyday meanings first and marks which ones start hidden.
fn fold(senses: &mut [Sense]) {
    fold_to(senses, SHOWN);
}

fn fold_to(senses: &mut [Sense], shown: usize) {
    senses.sort_by_key(|s| s.standing);
    let best = senses.first().map(|s| s.standing);
    let lesser = |s: &Sense| Some(s.standing) != best;
    for (i, s) in senses.iter_mut().enumerate() {
        s.more = i >= shown || lesser(s);
        fold_to(&mut s.sub, SHOWN_SUB);
    }
    // Hiding a single meaning costs a tap and saves nothing.
    if senses.iter().filter(|s| s.more).count() == 1 {
        for s in senses.iter_mut().filter(|s| s.more) {
            s.more = lesser(s);
        }
    }
}

/// Sensitive, temporal/standing, and register tags preserved in `label()` when
/// Wiktextract omits them from `raw_glosses` (including after `distill()`).
const USAGE_TAGS: &[&str] = &[
    "vulgar",
    "slur",
    "offensive",
    "derogatory",
    "pejorative",
    "ethnic",
    "taboo",
    "profane",
    "coarse",
    "impolite",
    "rude",
    "racist",
    "sexist",
    "homophobic",
    "ableist",
    "obsolete",
    "archaic",
    "dated",
    "historical",
    "rare",
    "uncommon",
    "nonstandard",
    "dialectal",
    "regional",
    "slang",
    "informal",
    "colloquial",
    "formal",
    "literary",
    "poetic",
    "humorous",
    "sarcastic",
    "ironic",
    "euphemistic",
    "figuratively",
    "Internet",
];

/// Regional tags synthesized when a top-level sense carries them without a
/// `raw_glosses` label (sub-senses may inherit broader regions from parents).
const REGION_TAGS: &[&str] = &[
    "US",
    "UK",
    "British",
    "American",
    "Commonwealth",
    "Canada",
    "Canadian",
    "Australia",
    "Australian",
    "New-Zealand",
    "North-America",
    "Ireland",
    "Irish",
    "Scotland",
    "Scottish",
    "Wales",
    "Welsh",
    "Northern-England",
    "Cockney",
    "India",
    "South-Africa",
    "Caribbean",
    "Jamaica",
    "Singapore",
    "Philippines",
    "Hong-Kong",
    "AAVE",
    "Britain",
    "England",
];

/// Pure grammar notes that say nothing to most readers.
const LABEL_NOISE: &[&str] = &[
    "countable",
    "countable and uncountable",
    "countable or uncountable",
    "comparable",
    "not comparable",
    "ambitransitive",
    "transitive or intransitive",
    "transitive, intransitive",
    "usually countable",
    "usually uncountable",
];

/// Extracts parenthetical label text from one `raw_glosses` entry aligned to its
/// matching `gloss`, tolerating trailing `:` or `[usage frame]` suffixes.
fn raw_gloss_label_parts(full: &str, gloss_text: &str) -> Vec<String> {
    let head = if let Some(h) = full.strip_suffix(gloss_text) {
        h
    } else if let Some(pos) = full.rfind(gloss_text) {
        let tail = full[pos + gloss_text.len()..].trim();
        let frame = tail.is_empty() || (tail.starts_with('[') && tail.ends_with(']'));
        if !frame {
            return Vec::new();
        }
        &full[..pos]
    } else {
        return Vec::new();
    };
    let head = head.trim().trim_end_matches(':').trim();
    if !head.starts_with('(') || !head.ends_with(')') {
        return Vec::new();
    }
    let mut depth = 0usize;
    let mut groups = Vec::new();
    let mut start = 0usize;
    for (i, ch) in head.char_indices() {
        match ch {
            '(' => {
                if depth == 0 {
                    start = i + 1;
                }
                depth += 1;
            }
            ')' => {
                depth = depth.saturating_sub(1);
                if depth == 0 {
                    groups.push(&head[start..i]);
                }
            }
            c if depth == 0 && !c.is_whitespace() => return Vec::new(),
            _ => {}
        }
    }
    if depth != 0 || groups.is_empty() {
        return Vec::new();
    }
    groups
        .into_iter()
        .flat_map(|g| g.split(", "))
        .map(str::trim)
        .filter(|p| !p.is_empty() && !LABEL_NOISE.contains(p))
        .map(str::to_owned)
        .collect()
}

fn contains_term(haystack: &str, term: &str) -> bool {
    let needle = term.replace('-', " ").to_lowercase();
    let hay = haystack.replace('-', " ").to_lowercase();
    let mut from = 0;
    while let Some(rel) = hay[from..].find(&needle) {
        let start = from + rel;
        let end = start + needle.len();
        let left_ok = hay[..start]
            .chars()
            .next_back()
            .is_none_or(|c| !c.is_alphanumeric());
        let right_ok = hay[end..]
            .chars()
            .next()
            .is_none_or(|c| !c.is_alphanumeric());
        if left_ok && right_ok {
            return true;
        }
        from = start + needle.len().max(1);
    }
    false
}

fn tag_covered_in(text: &str, tag: &str) -> bool {
    let matches = |alt: &str| contains_term(text, alt);
    match tag {
        "US" => ["US", "U.S.", "American", "United States"]
            .into_iter()
            .any(matches),
        "UK" => ["UK", "U.K.", "British", "Britain"]
            .into_iter()
            .any(matches),
        "British" => ["British", "Britain", "UK", "U.K."]
            .into_iter()
            .any(matches),
        "American" => ["American", "US", "U.S.", "United States"]
            .into_iter()
            .any(matches),
        "Australia" => matches("Australia") || matches("Australian"),
        "Canada" => matches("Canada") || matches("Canadian"),
        "Ireland" => matches("Ireland") || matches("Irish"),
        "Scotland" => matches("Scotland") || matches("Scottish"),
        "Wales" => matches("Wales") || matches("Welsh"),
        "dialectal" => matches("dialectal") || matches("dialect"),
        "figuratively" => matches("figuratively") || matches("figurative"),
        "humorous" => matches("humorous") || matches("jocular"),
        _ => matches(tag),
    }
}

fn display_tag(tag: &str) -> String {
    match tag {
        "figuratively" => "figurative".to_owned(),
        other => other.replace('-', " "),
    }
}

/// The label the source prints before a meaning, as in "(nautical, slang)",
/// without pure grammar notes, plus critical usage/region/sensitive tags that
/// Wiktextract omitted from `raw_glosses`.
fn label(raw: &RawSense) -> String {
    let Some(gloss_text) = raw.glosses.last() else {
        return String::new();
    };
    let mut parts = raw
        .raw_glosses
        .last()
        .map(|full| raw_gloss_label_parts(full, gloss_text))
        .unwrap_or_default();

    let is_redirect = raw
        .tags
        .iter()
        .any(|t| matches!(t.as_str(), "form-of" | "alt-of"))
        || relation(gloss_text).is_some();
    if is_redirect {
        return dedup_label_parts(parts).join(", ");
    }

    let top_level = raw.glosses.len() == 1;
    let parent_parts: Vec<String> = if !top_level && raw.raw_glosses.len() == raw.glosses.len() {
        raw.raw_glosses[..raw.raw_glosses.len() - 1]
            .iter()
            .zip(&raw.glosses[..raw.glosses.len() - 1])
            .flat_map(|(rg, g)| raw_gloss_label_parts(rg, g))
            .collect()
    } else {
        Vec::new()
    };

    for tag in &raw.tags {
        let wanted = USAGE_TAGS.contains(&tag.as_str())
            || (top_level && REGION_TAGS.contains(&tag.as_str()));
        if !wanted {
            continue;
        }
        if parts.iter().any(|p| tag_covered_in(p, tag)) {
            continue;
        }
        // Preserve parent qualifiers (e.g. "possibly offensive", "now dialectal or humorous")
        // instead of inserting a bare tag when a sub-sense shares that tag.
        if let Some(qualified) = parent_parts.iter().find(|p| tag_covered_in(p, tag)) {
            parts.push(qualified.clone());
        } else {
            parts.push(display_tag(tag));
        }
    }

    dedup_label_parts(parts).join(", ")
}

fn dedup_label_parts(parts: Vec<String>) -> Vec<String> {
    let mut seen = HashSet::new();
    let mut out = Vec::new();
    for p in parts {
        let key = p.to_lowercase();
        if !key.is_empty() && seen.insert(key) {
            out.push(p);
        }
    }
    out
}

fn tidy(text: &str) -> String {
    text.split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .replace(" .", ".")
        .replace(" ,", ",")
        .replace(" ;", ";")
        .replace("( ", "(")
        .replace(" )", ")")
}

fn norm_term(text: &str) -> String {
    text.trim()
        .replace('_', " ")
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .to_lowercase()
}

fn norm_gloss(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut pending_space = false;
    for ch in text.chars() {
        if ch.is_whitespace()
            || matches!(
                ch,
                '.' | ';'
                    | ','
                    | ':'
                    | '!'
                    | '?'
                    | '('
                    | ')'
                    | '['
                    | ']'
                    | '"'
                    | '\''
                    | '“'
                    | '”'
                    | '‘'
                    | '’'
            )
        {
            pending_space = !out.is_empty();
        } else {
            if pending_space {
                out.push(' ');
                pending_space = false;
            }
            for lower in ch.to_lowercase() {
                out.push(lower);
            }
        }
    }
    out
}

fn mentions_word(text: &str, word: &str) -> bool {
    let w = word.trim().to_lowercase();
    if w.is_empty() {
        return false;
    }
    if contains_term(text, &w) {
        return true;
    }
    let stem = w.strip_suffix('e').unwrap_or(&w);
    if stem.chars().count() < 3 {
        return false;
    }
    let lower = text.to_lowercase();
    lower
        .split(|c: char| !c.is_alphanumeric() && c != '\'' && c != '’' && c != '-')
        .any(|tok| {
            let Some(rest) = tok.strip_prefix(stem) else {
                return false;
            };
            matches!(
                rest,
                "s" | "es" | "ed" | "d" | "ing" | "er" | "ers" | "est" | "ly" | "e" | "ies" | "ied"
            )
        })
}

fn is_archaic_text(text: &str) -> bool {
    const ARCHAIC: &[&str] = &[
        "thou", "thee", "thy", "thine", "hath", "doth", "shalt", "wilt", "ere", "whence", "thence",
        "whilst", "betwixt", "amongst", "unto", "ye", "hast", "dost", "mayst", "canst", "wert",
    ];
    text.to_lowercase()
        .split(|c: char| !c.is_alphanumeric())
        .any(|w| ARCHAIC.contains(&w))
}

fn has_shouty_word(text: &str, word: &str) -> bool {
    const OK: &[&str] = &[
        "USA", "NATO", "NASA", "HTTP", "HTML", "JSON", "MIDI", "HDMI", "SCUBA", "ASAP",
    ];
    let head_upper = word.to_uppercase();
    text.split(|c: char| !c.is_alphabetic()).any(|tok| {
        tok.len() >= 4
            && tok.chars().all(|c| c.is_ascii_uppercase())
            && tok != head_upper
            && !OK.contains(&tok)
    })
}

fn is_meta_example(text: &str) -> bool {
    let lower = text.trim_start().to_lowercase();
    lower.contains("http://")
        || lower.contains("https://")
        || text.contains(['†', '¶', '§'])
        || [
            "synonym:",
            "synonyms:",
            "antonym:",
            "antonyms:",
            "compare:",
            "cf.",
            "see also",
        ]
        .iter()
        .any(|p| lower.starts_with(p))
}

fn pick_examples(word: &str, sense: &Sense, raw: &RawSense) -> Vec<String> {
    let allow_grim = grim(word) || grim(&sense.gloss);
    let allow_archaic = sense.standing == Standing::Minor
        || ["archaic", "obsolete", "historical", "poetic", "literary"]
            .iter()
            .any(|t| contains_term(&sense.label, t));

    let mut seen = HashSet::new();
    let mut scored: Vec<(u16, usize, String)> = Vec::new();
    for (idx, e) in raw.examples.iter().enumerate() {
        if e.kind != "example" || !e.source.is_empty() || e.text.contains('\n') {
            continue;
        }
        let text = tidy(&e.text);
        let len = text.chars().count();
        if !(8..=200).contains(&len) || is_meta_example(&text) {
            continue;
        }
        if !allow_grim && grim(&text) {
            continue;
        }
        if !seen.insert(norm_gloss(&text)) {
            continue;
        }
        let mut penalty: u16 = 0;
        if !allow_archaic && is_archaic_text(&text) {
            penalty += 20;
        }
        if text.contains(['[', ']']) {
            penalty += 12;
        }
        if text.contains(" / ") || text.starts_with(['"', '“']) {
            penalty += 8;
        }
        if has_shouty_word(&text, word) || text.contains("...") || text.contains('…') {
            penalty += 4;
        }
        let complete =
            text.starts_with(|c: char| c.is_uppercase()) && text.ends_with(['.', '!', '?']);
        if !complete {
            penalty += 6;
        }
        if !(20..=90).contains(&len) {
            penalty += if (12..=120).contains(&len) {
                2
            } else if len <= 160 {
                5
            } else {
                9
            };
        }
        if !mentions_word(&text, word) {
            penalty += 3;
        }
        scored.push((penalty, idx, text));
    }
    scored.sort_by_key(|(penalty, idx, _)| (*penalty, *idx));
    scored
        .into_iter()
        .take(MAX_EXAMPLE_CANDIDATES)
        .map(|(_, _, text)| text)
        .collect()
}

/// Keeps at most `MAX_EXAMPLES` per sense and avoids repeating the same editor
/// example across senses within one entry (highest-priority senses win).
fn select_unique_examples(words: &mut [Homograph]) {
    fn visit(senses: &mut [Sense], used: &mut HashSet<String>) {
        for s in senses {
            let mut chosen = Vec::new();
            for ex in std::mem::take(&mut s.examples) {
                let key = norm_gloss(&ex);
                if key.is_empty() || used.contains(&key) {
                    continue;
                }
                used.insert(key);
                chosen.push(ex);
                if chosen.len() == MAX_EXAMPLES {
                    break;
                }
            }
            s.examples = chosen;
            visit(&mut s.sub, used);
        }
    }
    let mut used = HashSet::new();
    for h in words {
        for p in &mut h.parts {
            visit(&mut p.senses, &mut used);
        }
    }
}

fn valid_related(word: &str, head_norm: &str) -> bool {
    !word.is_empty()
        && norm_term(word) != head_norm
        && word.chars().count() <= 40
        && !word.contains(['\n', ':', '/', '[', '⇒'])
}

/// Related words are shown without their labels, so an offensive one would pass
/// for a neutral synonym. It is left out, unless the word itself is offensive.
fn related<'a>(
    word: &str,
    links: impl Iterator<Item = &'a Link>,
    context: &Context,
) -> Vec<String> {
    let mut seen = HashSet::new();
    let head_norm = norm_term(word);
    let crude = (context.crude)(word);
    links
        .filter(|l| crude || !l.tags.iter().any(|t| CRUDE.contains(&t.as_str())))
        .map(|l| l.word.trim())
        .filter(|w| valid_related(w, &head_norm))
        .filter(|w| crude || !(context.crude)(w))
        .filter(|w| seen.insert(norm_term(w)))
        .take(MAX_RELATED)
        .map(str::to_owned)
        .collect()
}

fn collect_sense_terms(senses: &[Sense], out: &mut HashSet<String>) {
    for s in senses {
        for w in s.similar.iter().chain(&s.opposite) {
            out.insert(norm_term(w));
        }
        collect_sense_terms(&s.sub, out);
    }
}

/// Related words that the source lists for the whole part of speech rather
/// than under one meaning, kept under the source's own description.
fn groups(word: &str, raw: &Raw, senses: &[Sense], context: &Context) -> Vec<Group> {
    let mut placed = HashSet::new();
    collect_sense_terms(senses, &mut placed);
    let mut out: Vec<Group> = Vec::new();
    for (links, opposite) in [(&raw.synonyms, false), (&raw.antonyms, true)] {
        let mut names: Vec<&str> = Vec::new();
        for l in links.iter() {
            if !names.contains(&l.sense.as_str()) {
                names.push(&l.sense);
            }
        }
        for name in names {
            let words: Vec<String> =
                related(word, links.iter().filter(|l| l.sense == name), context)
                    .into_iter()
                    .filter(|w| !placed.contains(&norm_term(w)))
                    .collect();
            if words.is_empty() {
                continue;
            }
            let gloss = group_name(name);
            let key = norm_gloss(&gloss);
            let at = out
                .iter()
                .position(|g| norm_gloss(&g.gloss) == key)
                .unwrap_or_else(|| {
                    out.push(Group {
                        gloss,
                        ..Group::default()
                    });
                    out.len() - 1
                });
            let list = if opposite {
                &mut out[at].opposite
            } else {
                &mut out[at].similar
            };
            push_unique_terms(list, words, &norm_term(word));
        }
    }
    out
}

fn push_unique_terms(target: &mut Vec<String>, items: Vec<String>, head_norm: &str) {
    let mut seen: HashSet<String> = target.iter().map(|w| norm_term(w)).collect();
    for w in items {
        let trimmed = w.trim();
        if !valid_related(trimmed, head_norm) {
            continue;
        }
        if target.len() >= MAX_RELATED {
            break;
        }
        if seen.insert(norm_term(trimmed)) {
            target.push(trimmed.to_owned());
        }
    }
}

fn merge_group(groups: &mut Vec<Group>, new: Group) {
    let key = norm_gloss(&new.gloss);
    let Some(old) = groups.iter_mut().find(|g| norm_gloss(&g.gloss) == key) else {
        return groups.push(new);
    };
    for (list, words) in [
        (&mut old.similar, new.similar),
        (&mut old.opposite, new.opposite),
    ] {
        push_unique_terms(list, words, "");
    }
}

/// `antonym(s) of “have a pleasant taste”` is a note to editors about the
/// meaning in quotes, which is the useful part.
fn group_name(sense: &str) -> String {
    let trimmed = sense.trim();
    let lower = trimmed.to_lowercase();
    let inner = [
        "antonym(s) of",
        "antonyms of",
        "antonym of",
        "synonym(s) of",
        "synonyms of",
        "synonym of",
    ]
    .iter()
    .find_map(|p| {
        let rest = lower.strip_prefix(p)?;
        let after = trimmed.get(p.len()..)?;
        (rest.is_empty() || after.starts_with(|c: char| c.is_whitespace() || c == ':'))
            .then_some(after)
    });
    tidy(
        inner
            .unwrap_or(trimmed)
            .trim()
            .trim_start_matches(':')
            .trim()
            .trim_matches(['“', '”', '"']),
    )
}

fn clean_term_list(list: &mut Vec<String>, head_norm: &str, exclude: Option<&HashSet<String>>) {
    let mut seen = HashSet::new();
    let mut out = Vec::with_capacity(list.len().min(MAX_RELATED));
    for w in list.drain(..) {
        let trimmed = w.trim();
        let key = norm_term(trimmed);
        if !valid_related(trimmed, head_norm) {
            continue;
        }
        if exclude.is_some_and(|ex| ex.contains(&key)) {
            continue;
        }
        if seen.insert(key) {
            out.push(trimmed.to_owned());
            if out.len() == MAX_RELATED {
                break;
            }
        }
    }
    *list = out;
}

fn clean_sense_relations(senses: &mut [Sense], head_norm: &str) {
    for s in senses {
        clean_term_list(&mut s.similar, head_norm, None);
        clean_term_list(&mut s.opposite, head_norm, None);
        clean_sense_relations(&mut s.sub, head_norm);
    }
}

fn clean_part_groups(groups: &mut Vec<Group>, senses: &[Sense], head_norm: &str) {
    let mut placed = HashSet::new();
    collect_sense_terms(senses, &mut placed);
    let mut out: Vec<Group> = Vec::new();
    let mut index: HashMap<String, usize> = HashMap::new();
    for mut g in groups.drain(..) {
        g.gloss = group_name(&g.gloss);
        clean_term_list(&mut g.similar, head_norm, Some(&placed));
        clean_term_list(&mut g.opposite, head_norm, Some(&placed));
        if g.similar.is_empty() && g.opposite.is_empty() {
            continue;
        }
        let key = norm_gloss(&g.gloss);
        if let Some(&at) = index.get(&key) {
            push_unique_terms(&mut out[at].similar, g.similar, head_norm);
            push_unique_terms(&mut out[at].opposite, g.opposite, head_norm);
        } else {
            index.insert(key, out.len());
            out.push(g);
        }
    }
    *groups = out;
}

fn usage_compatible(sense_label: &str, group_gloss: &str) -> bool {
    if sense_label.is_empty() {
        return true;
    }
    USAGE_TAGS
        .iter()
        .chain(REGION_TAGS.iter())
        .filter(|tag| tag_covered_in(sense_label, tag))
        .all(|tag| tag_covered_in(group_gloss, tag))
}

fn find_unique_sense_match(
    words: &[Homograph],
    pos: &str,
    target_norm: &str,
) -> Option<(usize, usize, Vec<usize>)> {
    if pos.is_empty() || target_norm.len() < 8 || target_norm.split(' ').count() < 2 {
        return None;
    }
    let mut found = None;
    let mut count = 0usize;
    for (h_idx, h) in words.iter().enumerate() {
        for (p_idx, p) in h.parts.iter().enumerate() {
            if p.pos != pos {
                continue;
            }
            let mut path = Vec::new();
            scan_senses(
                &p.senses,
                target_norm,
                h_idx,
                p_idx,
                &mut path,
                &mut count,
                &mut found,
            );
            if count > 1 {
                return None;
            }
        }
    }
    (count == 1).then_some(found).flatten()
}

fn scan_senses(
    senses: &[Sense],
    target_norm: &str,
    h_idx: usize,
    p_idx: usize,
    path: &mut Vec<usize>,
    count: &mut usize,
    found: &mut Option<(usize, usize, Vec<usize>)>,
) {
    for (idx, s) in senses.iter().enumerate() {
        path.push(idx);
        if norm_gloss(&s.gloss) == target_norm {
            *count += 1;
            if *count == 1 {
                *found = Some((h_idx, p_idx, path.clone()));
            }
        }
        scan_senses(&s.sub, target_norm, h_idx, p_idx, path, count, found);
        path.pop();
    }
}

fn sense_at_mut<'a>(
    words: &'a mut [Homograph],
    h_idx: usize,
    p_idx: usize,
    path: &[usize],
) -> &'a mut Sense {
    let mut cur = &mut words[h_idx].parts[p_idx].senses[path[0]];
    for &idx in &path[1..] {
        cur = &mut cur.sub[idx];
    }
    cur
}

fn sense_covers_group(words: &[Homograph], group: &Group) -> bool {
    let sim: Vec<String> = group.similar.iter().map(|w| norm_term(w)).collect();
    let opp: Vec<String> = group.opposite.iter().map(|w| norm_term(w)).collect();
    fn any_sense(senses: &[Sense], group_gloss: &str, sim: &[String], opp: &[String]) -> bool {
        senses.iter().any(|s| {
            let compatible =
                s.standing == Standing::Everyday && usage_compatible(&s.label, group_gloss);
            let s_sim: HashSet<String> = s.similar.iter().map(|w| norm_term(w)).collect();
            let s_opp: HashSet<String> = s.opposite.iter().map(|w| norm_term(w)).collect();
            (compatible
                && sim.iter().all(|w| s_sim.contains(w))
                && opp.iter().all(|w| s_opp.contains(w)))
                || any_sense(&s.sub, group_gloss, sim, opp)
        })
    }
    words
        .iter()
        .flat_map(|h| &h.parts)
        .filter(|p| group.pos.is_empty() || p.pos == group.pos)
        .any(|p| any_sense(&p.senses, &group.gloss, &sim, &opp))
}

/// Cleans and deduplicates related words across senses, part-level groups, and
/// WordNet thesaurus entries after crude filtering, and conservatively aligns a
/// WordNet group onto a sense only on exact normalized gloss, compatible POS
/// and usage, and a unique sense match.
pub fn refine_groups(word: &str, entry: &mut Entry) {
    let head_norm = norm_term(word);
    for h in &mut entry.words {
        for p in &mut h.parts {
            clean_sense_relations(&mut p.senses, &head_norm);
            clean_part_groups(&mut p.groups, &p.senses, &head_norm);
        }
    }

    let mut merged_thesaurus: Vec<Group> = Vec::new();
    let mut index: HashMap<(String, String), usize> = HashMap::new();
    for mut g in entry.thesaurus.drain(..) {
        g.gloss = tidy(&g.gloss);
        clean_term_list(&mut g.similar, &head_norm, None);
        clean_term_list(&mut g.opposite, &head_norm, None);
        if g.similar.is_empty() && g.opposite.is_empty() {
            continue;
        }
        let key = (g.pos.clone(), norm_gloss(&g.gloss));
        if let Some(&at) = index.get(&key) {
            push_unique_terms(&mut merged_thesaurus[at].similar, g.similar, &head_norm);
            push_unique_terms(&mut merged_thesaurus[at].opposite, g.opposite, &head_norm);
        } else {
            index.insert(key, merged_thesaurus.len());
            merged_thesaurus.push(g);
        }
    }

    let mut remaining = Vec::with_capacity(merged_thesaurus.len());
    let mut touched_parts: HashSet<(usize, usize)> = HashSet::new();
    for g in merged_thesaurus {
        let g_norm = norm_gloss(&g.gloss);
        if let Some((h_idx, p_idx, path)) = find_unique_sense_match(&entry.words, &g.pos, &g_norm) {
            let sense = sense_at_mut(&mut entry.words, h_idx, p_idx, &path);
            if sense.to.is_empty()
                && sense.standing == Standing::Everyday
                && usage_compatible(&sense.label, &g.gloss)
            {
                push_unique_terms(&mut sense.similar, g.similar, &head_norm);
                push_unique_terms(&mut sense.opposite, g.opposite, &head_norm);
                touched_parts.insert((h_idx, p_idx));
                continue;
            }
        }
        if !sense_covers_group(&entry.words, &g) {
            remaining.push(g);
        }
    }

    for (h_idx, p_idx) in touched_parts {
        let p = &mut entry.words[h_idx].parts[p_idx];
        clean_part_groups(&mut p.groups, &p.senses, &head_norm);
    }
    entry.thesaurus = remaining;
}

/// Inflected forms with their relation to the base word.
pub fn inflections(word: &str, forms: &[Form]) -> Vec<(String, &'static str)> {
    let mut out: Vec<(String, &'static str)> = Vec::new();
    for f in forms {
        let has = |t: &str| f.tags.iter().any(|x| x == t);
        let plain = f.tags.iter().all(|t| {
            matches!(
                t.as_str(),
                "plural"
                    | "present"
                    | "singular"
                    | "third-person"
                    | "participle"
                    | "past"
                    | "comparative"
                    | "superlative"
                    | "gerund"
                    | "indicative"
            )
        });
        let relation = match () {
            _ if !plain || f.form.is_empty() || f.form == word || f.form.len() > 60 => continue,
            _ if has("third-person") => "third-person singular of",
            _ if has("participle") && has("present") => "present participle of",
            _ if has("participle") && has("past") => "past participle of",
            _ if has("past") => "past tense of",
            _ if has("plural") => "plural of",
            _ if has("comparative") => "comparative of",
            _ if has("superlative") => "superlative of",
            _ => continue,
        };
        if out.len() == 6 {
            break;
        }
        if !out.iter().any(|(form, _)| *form == f.form) {
            out.push((f.form.clone(), relation));
        }
    }
    out
}

/// "more ephemeral" follows from the word itself.
pub fn periphrastic(form: &str) -> bool {
    form.starts_with("more ") || form.starts_with("most ")
}

/// At most one American and one British pronunciation, or else the first given.
fn pronunciations(sounds: &[Sound]) -> Vec<Ipa> {
    let usable: Vec<&Sound> = sounds
        .iter()
        .filter(|s| s.ipa.len() > 2 && !s.ipa.starts_with("/-"))
        .collect();
    let find = |tags: &[&str]| {
        let ok = |s: &&&Sound| s.tags.iter().any(|t| tags.contains(&t.as_str()));
        // Slashes mark the broad form that readers expect; brackets are for phoneticians.
        usable
            .iter()
            .filter(ok)
            .find(|s| s.ipa.starts_with('/'))
            .or(usable.iter().find(ok))
            .map(|s| s.ipa.clone())
    };
    let us = find(&["General-American", "US"]);
    let uk = find(&["Received-Pronunciation", "UK"]);
    let ipa = |region: &str, text: String| Ipa {
        region: region.to_owned(),
        text,
    };
    match (us, uk) {
        (Some(us), Some(uk)) if us == uk => vec![ipa("", us)],
        (Some(us), Some(uk)) => vec![ipa("US", us), ipa("UK", uk)],
        (None, None) => {
            let any = usable
                .iter()
                .find(|s| s.tags.is_empty() && s.ipa.starts_with('/'))
                .or(usable.first());
            any.map(|s| vec![ipa("", s.ipa.clone())])
                .unwrap_or_default()
        }
        (us, uk) => {
            // One region alone is only labelled if a general form is missing.
            match usable
                .iter()
                .find(|s| s.tags.is_empty() && s.ipa.starts_with('/'))
            {
                Some(general) => vec![ipa("", general.ipa.clone())],
                None => us
                    .map(|t| ipa("US", t))
                    .or(uk.map(|t| ipa("UK", t)))
                    .into_iter()
                    .collect(),
            }
        }
    }
}

fn lift_shared_ipa(entry: &mut Entry) {
    let shared = {
        let mut all = entry
            .words
            .iter()
            .flat_map(|h| &h.parts)
            .map(|p| &p.ipa)
            .filter(|i| !i.is_empty());
        let first = all.next().cloned().unwrap_or_default();
        all.all(|i| *i == first).then_some(first)
    };
    if let Some(shared) = shared {
        entry.ipa = shared;
        entry
            .words
            .iter_mut()
            .flat_map(|h| &mut h.parts)
            .for_each(|p| p.ipa.clear());
    }
}

/// The etymology as prose, without the generated family tree and the lists of
/// cognates in other languages.
fn origin(word: &str, text: &str) -> String {
    let mut lines: Vec<&str> = text
        .lines()
        .map(str::trim)
        .filter(|l| !l.is_empty())
        .collect();
    if lines.first() == Some(&"Etymology tree") {
        // The tree ends at the word itself: "English color".
        let own = format!("English {word}");
        let end = lines
            .iter()
            .rposition(|l| l.trim_end_matches("der.").trim_end_matches(['.', '?']) == own);
        lines.drain(..end.map_or(lines.len(), |i| i + 1));
    }
    if let Some(i) = lines
        .iter()
        .position(|l| l.trim_end_matches(':') == "Cognates")
    {
        lines.drain(i..(i + 2).min(lines.len()));
    }
    // Notes for linguists, which readers of a pocket dictionary can do without.
    let aside = |l: &&str| {
        ["Cognate", "Compare", "More at", "See "]
            .iter()
            .any(|p| l.starts_with(p))
            || l.contains("compare typologically")
    };
    let mut out = String::new();
    for l in lines.into_iter().filter(|l| !aside(l)) {
        if !out.is_empty() && out.len() + l.len() > MAX_ORIGIN {
            break;
        }
        if !out.is_empty() {
            out.push('\n');
        }
        out.push_str(l);
    }
    if out.len() > MAX_ORIGIN * 2 {
        let cut = out[..out.floor_char_boundary(MAX_ORIGIN * 2)]
            .rfind(". ")
            .map_or(0, |i| i + 1);
        out.truncate(cut);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn punctuation_used_as_a_symbol_keeps_its_space() {
        assert_eq!(
            tidy("The symbol !; an exclamation mark."),
            "The symbol !; an exclamation mark."
        );
        assert_eq!(
            tidy("A function , denoted ?(x)"),
            "A function, denoted ?(x)"
        );
    }

    /// Edits a page given as (part of speech, tags, gloss), with word
    /// frequencies for everything the dictionary is said to have.
    fn edit(word: &str, senses: &[(&str, &[&str], &str)], frequencies: &[(&str, f32)]) -> Entry {
        let raws: Vec<Raw> = senses
            .iter()
            .map(|(pos, tags, gloss)| {
                let json =
                    serde_json::json!({ "word": word, "pos": pos, "senses": [{ "tags": tags, "glosses": [gloss] }] });
                serde_json::from_value(json).unwrap()
            })
            .collect();
        let find = |w: &str| {
            frequencies
                .iter()
                .find(|(x, _)| x.eq_ignore_ascii_case(w))
                .map(|(_, z)| *z)
        };
        let context = Context {
            known: &|w| find(w).is_some(),
            zipf: &|w| find(w).unwrap_or(0.0),
            crude: &|w| {
                if w == word {
                    crude(&raws)
                } else {
                    w.starts_with("rude")
                }
            },
        };
        entry(word, &raws, &context)
    }

    fn bases(e: &Entry) -> Vec<&str> {
        e.see.iter().map(|(to, _)| to.as_str()).collect()
    }

    #[test]
    fn relations_are_made_of_grammar_words_only() {
        use Relation::*;
        for (gloss, want) in [
            ("plural of pie", Some((Inflection, "pie"))),
            (
                "third-person singular simple present indicative of go",
                Some((Inflection, "go")),
            ),
            ("Alternative spelling of A.M.", Some((Variant, "A.M."))),
            (
                "Commonwealth and Ireland standard spelling of color.",
                Some((Variant, "color.")),
            ),
            (
                "Non-Oxford British English standard spelling of fraternize.",
                Some((Variant, "fraternize.")),
            ),
            ("Misspelling of receive.", Some((Misspelling, "receive."))),
            ("Form of growth or general appearance of a plant.", None),
            (
                "To put into a clear and definite form of statement or expression.",
                None,
            ),
            ("Agent noun of recruit; one who recruits.", None),
            ("Female equivalent of murderer.", None),
            ("Combining form of life.", None),
            ("Capital of France.", None),
            ("Of or relating to bees.", None),
        ] {
            assert_eq!(relation(gloss), want, "{gloss}");
        }
    }

    #[test]
    fn a_definition_that_mentions_a_form_is_still_a_definition() {
        let gloss = "An organelle responsible for the conversion of food to usable energy in the form of ATP.";
        let e = edit(
            "mitochondrion",
            &[("noun", &[], gloss)],
            &[("mitochondrion", 2.6), ("ATP", 3.7)],
        );
        assert!(e.see.is_empty());
        assert_eq!(e.words[0].parts[0].senses[0].gloss, gloss);
    }

    #[test]
    fn the_commonest_base_word_wins() {
        let present = "third-person singular simple present indicative of";
        let hath = edit(
            "hath",
            &[
                ("noun", &[], "Alternative form of hauth."),
                ("verb", &["archaic"], &format!("{present} have")),
            ],
            &[("hath", 3.6), ("hauth", 0.0), ("have", 7.2)],
        );
        assert_eq!(bases(&hath)[0], "have");
        let imagines = edit(
            "imagines",
            &[
                ("noun", &[], "plural of imago"),
                ("verb", &[], &format!("{present} imagine")),
            ],
            &[("imagines", 3.0), ("imago", 2.2), ("imagine", 5.0)],
        );
        assert_eq!(bases(&imagines), ["imagine", "imago"]);
        // Close calls keep Wiktionary's order.
        let leaves = edit(
            "leaves",
            &[
                ("noun", &[], "plural of leaf"),
                ("verb", &[], &format!("{present} leave")),
            ],
            &[("leaves", 5.0), ("leaf", 4.4), ("leave", 5.4)],
        );
        assert_eq!(bases(&leaves), ["leaf", "leave"]);
    }

    #[test]
    fn a_word_is_not_replaced_by_a_rare_or_obsolete_variant() {
        let senses: &[(&str, &[&str], &str)] = &[
            ("noun", &[], "Alternative form of saunth."),
            ("noun", &["archaic"], "Truth."),
            ("verb", &["obsolete"], "Obsolete form of soothe."),
        ];
        let e = edit(
            "sooth",
            senses,
            &[("sooth", 2.6), ("saunth", 0.0), ("soothe", 3.4)],
        );
        assert!(e.see.is_empty());
    }

    #[test]
    fn an_old_word_is_not_a_misspelling() {
        let e = edit(
            "forth",
            &[
                ("adv", &["archaic"], "Forward in time, place or degree."),
                ("adj", &["misspelling"], "Misspelling of fourth."),
            ],
            &[("forth", 4.2), ("fourth", 5.3)],
        );
        assert!(e.see.is_empty());
        assert_eq!(
            e.also,
            [("fourth".to_owned(), "misspelling of fourth".to_owned())]
        );
    }

    #[test]
    fn links_read_as_part_of_a_sentence() {
        let text = |gloss: &str| {
            edit("x", &[("noun", &[], gloss)], &[("honor", 4.0)]).see[0]
                .1
                .clone()
        };
        assert_eq!(
            text("Alternative form of honor."),
            "alternative form of honor"
        );
        assert_eq!(
            text("British, Canadian, Commonwealth, and Ireland standard spelling of honor."),
            "British, Canadian, Commonwealth, and Ireland standard spelling of honor"
        );
    }

    #[test]
    fn misspellings_lead_to_the_right_spelling() {
        let common = &[
            ("accomodate", 3.2),
            ("accommodate", 4.4),
            ("calender", 2.9),
            ("calendar", 4.7),
        ];
        let obscure = edit(
            "accomodate",
            &[
                ("adj", &["Scotland"], "Accommated."),
                ("verb", &["misspelling"], "Misspelling of accommodate."),
            ],
            common,
        );
        assert_eq!(
            obscure.see,
            [(
                "accommodate".to_owned(),
                "misspelling of accommodate".to_owned()
            )]
        );
        // A real word keeps its page and points out the likelier one.
        let real = edit(
            "calender",
            &[
                ("noun", &[], "A machine for pressing cloth."),
                ("noun", &["misspelling"], "Misspelling of calendar."),
            ],
            common,
        );
        assert!(real.see.is_empty());
        assert_eq!(real.also[0].0, "calendar");
    }

    #[test]
    fn everyday_meanings_come_first_and_the_rest_fold() {
        let senses: Vec<(&str, &[&str], &str)> = vec![
            ("noun", &["obsolete"], "Old."),
            ("noun", &["slang"], "Slang."),
            ("noun", &[], "One."),
            ("noun", &[], "Two."),
        ];
        let e = edit("word", &senses, &[]);
        let shown: Vec<(&str, bool)> = e.words[0].parts[0]
            .senses
            .iter()
            .map(|s| (s.gloss.as_str(), s.more))
            .collect();
        assert_eq!(
            shown,
            [
                ("One.", false),
                ("Two.", false),
                ("Slang.", true),
                ("Old.", true)
            ]
        );
    }

    #[test]
    fn offensive_words_are_not_passed_off_as_synonyms() {
        let context = Context {
            known: &|_| true,
            zipf: &|_| 3.0,
            crude: &|w| w.starts_with("rude"),
        };
        let link = |word: &str, tags: &[&str]| -> Link {
            serde_json::from_value(serde_json::json!({ "word": word, "tags": tags })).unwrap()
        };
        let links = [
            link("disease", &[]),
            link("rude name", &[]),
            link("gash", &["slang", "vulgar"]),
        ];
        assert_eq!(related("illness", links.iter(), &context), ["disease"]);
        assert_eq!(
            related("rude word", links.iter(), &context),
            ["disease", "rude name", "gash"]
        );
    }

    #[test]
    fn classification_uses_the_final_gloss_for_each_conditional_tag() {
        for tag in ["slang", "euphemistic", "idiomatic", "humorous"] {
            let flagged = |first: &str, last: &str| {
                let raw: Raw = serde_json::from_value(serde_json::json!({
                    "word": "x", "senses": [{"tags": [tag], "glosses": [first, last]}]
                }))
                .unwrap();
                crude(&[raw])
            };
            assert!(flagged("Ordinary.", "SeXuaL."), "{tag}");
            assert!(!flagged("Sexual.", "Ordinary."), "{tag}");
        }
    }

    #[test]
    fn mostly_crude_words_are_marked() {
        assert!(!crude(&[]));
        assert!(!edit("x", &[("noun", &[], "Sexual.")], &[]).crude);
        assert!(edit("x", &[("noun", &["slang"], "Sexual.")], &[]).crude);
        assert!(!edit("x", &[("noun", &["slang"], "An expression.")], &[]).crude);
        assert!(
            !edit(
                "AIDS",
                &[("noun", &[], "A."), ("adj", &["offensive"], "B.")],
                &[]
            )
            .crude
        );
        assert!(
            edit(
                "x",
                &[("verb", &["vulgar"], "A."), ("noun", &[], "B.")],
                &[]
            )
            .crude
        );
        assert!(
            !edit(
                "x",
                &[
                    ("verb", &["vulgar"], "A."),
                    ("noun", &[], "B."),
                    ("noun", &[], "C.")
                ],
                &[]
            )
            .crude
        );
    }

    #[test]
    fn usage_labels_preserve_qualifiers_and_missing_tags() {
        let make = |val: serde_json::Value| -> RawSense { serde_json::from_value(val).unwrap() };
        // Distilled entry without raw_glosses still shows region/temporal/sensitive tags.
        let color = make(serde_json::json!({
            "tags": ["US", "not-comparable"],
            "glosses": ["Conveying color, as opposed to shades of gray."]
        }));
        assert_eq!(label(&color), "US");

        // Trailing colon after paren label and trailing [usage frame] still parse.
        let colon = make(serde_json::json!({
            "tags": ["figuratively", "transitive"],
            "raw_glosses": ["(figuratively): To direct; to counsel."],
            "glosses": ["To direct; to counsel."]
        }));
        assert_eq!(label(&colon), "figuratively");

        let frame = make(serde_json::json!({
            "tags": ["transitive", "US"],
            "raw_glosses": ["(transitive, chiefly US) To rid of confinement. [with from]"],
            "glosses": ["To rid of confinement."]
        }));
        assert_eq!(label(&frame), "transitive, chiefly US");

        // Top-level sense synthesizes missing region + register while keeping raw label.
        let top = make(serde_json::json!({
            "tags": ["Commonwealth", "UK", "slang", "vulgar"],
            "raw_glosses": ["(vulgar) Example meaning."],
            "glosses": ["Example meaning."]
        }));
        assert_eq!(label(&top), "vulgar, Commonwealth, UK, slang");

        // Sub-sense preserves parent qualifiers (e.g. "possibly offensive") and does not leak parent regions.
        let sub_qual = make(serde_json::json!({
            "tags": ["archaic", "dialectal", "humorous", "offensive", "possibly", "specifically"],
            "raw_glosses": [
                "(archaic, now dialectal or humorous, possibly offensive) Parent meaning.",
                "(specifically) Child meaning."
            ],
            "glosses": ["Parent meaning.", "Child meaning."]
        }));
        assert_eq!(
            label(&sub_qual),
            "specifically, archaic, now dialectal or humorous, possibly offensive"
        );

        let sub_region = make(serde_json::json!({
            "tags": ["Australia", "New-Zealand", "UK"],
            "raw_glosses": ["(UK, Australia) Parent room.", "(New Zealand) Child room."],
            "glosses": ["Parent room.", "Child room."]
        }));
        assert_eq!(label(&sub_region), "New Zealand");

        // Non-paren prose between two parentheticals is never stripped as a label.
        let prose_paren = make(serde_json::json!({
            "tags": [],
            "raw_glosses": ["(rare) Something (odd) done."],
            "glosses": ["done."]
        }));
        assert_eq!(label(&prose_paren), "");

        // Redirects do not get redundant synthesized tags.
        let redir = make(serde_json::json!({
            "tags": ["alt-of", "obsolete"],
            "glosses": ["Obsolete form of obeisance."]
        }));
        assert_eq!(label(&redir), "");

        // Sensitive pejorative/taboo senses fold below everyday senses.
        let e = edit(
            "sample",
            &[("noun", &["taboo"], "Taboo."), ("noun", &[], "Plain.")],
            &[],
        );
        assert_eq!(e.words[0].parts[0].senses[0].gloss, "Plain.");
        assert_eq!(e.words[0].parts[0].senses[1].label, "taboo");
        assert!(e.words[0].parts[0].senses[1].more);
    }

    #[test]
    fn examples_pick_one_best_contemporary_concise_non_duplicate() {
        let context = Context {
            known: &|_| true,
            zipf: &|_| 3.0,
            crude: &|_| false,
        };
        let raws: Vec<Raw> = vec![
            serde_json::from_value(serde_json::json!({
                "word": "take",
                "pos": "verb",
                "senses": [
                    {
                        "glosses": ["To grasp."],
                        "examples": [
                            { "type": "example", "text": "Thou shalt take it unto thee." },
                            { "type": "example", "text": "[He] took it." },
                            { "type": "example", "text": "I'll take that plate off the table." },
                            { "type": "quote", "text": "A quote without ref field." },
                            { "type": "example", "ref": "Book 1900", "text": "Sourced quote." }
                        ]
                    },
                    {
                        "glosses": ["To grab."],
                        "examples": [
                            { "type": "example", "text": "I'll take that plate off the table." },
                            { "type": "example", "text": "Please take a chair." }
                        ]
                    },
                    {
                        "glosses": ["To seize."],
                        "examples": [
                            { "type": "example", "text": "Please take a chair." }
                        ]
                    }
                ]
            }))
            .unwrap(),
        ];
        let e = entry("take", &raws, &context);
        let senses = &e.words[0].parts[0].senses;
        assert_eq!(
            senses[0].examples,
            vec!["I'll take that plate off the table."]
        );
        assert_eq!(senses[1].examples, vec!["Please take a chair."]);
        assert!(senses[2].examples.is_empty());
    }

    #[test]
    fn refine_groups_dedups_and_aligns_conservatively() {
        let mut e = Entry {
            words: vec![Homograph {
                origin: String::new(),
                parts: vec![Part {
                    pos: "noun".into(),
                    senses: vec![
                        Sense {
                            gloss: "Wood that is easy to saw (from conifers such as pine or fir)."
                                .into(),
                            similar: vec!["Timber".into(), "deal".into(), "timber".into()],
                            ..Sense::default()
                        },
                        Sense {
                            gloss: "An agreement between two parties.".into(),
                            ..Sense::default()
                        },
                        Sense {
                            gloss: "An agreement between two parties.".into(),
                            ..Sense::default()
                        },
                        Sense {
                            label: "slang".into(),
                            gloss: "A quick private arrangement.".into(),
                            standing: Standing::Aside,
                            ..Sense::default()
                        },
                        Sense {
                            gloss: "Parent sense.".into(),
                            sub: vec![Sense {
                                gloss: "Child sense.".into(),
                                similar: vec!["bargain".into()],
                                ..Sense::default()
                            }],
                            ..Sense::default()
                        },
                    ],
                    groups: vec![
                        Group {
                            gloss: "antonym(s) of".into(),
                            similar: vec![
                                "Deal".into(),
                                "timber".into(),
                                "bargain".into(),
                                "contract".into(),
                            ],
                            ..Group::default()
                        },
                        Group {
                            gloss: "synonym(s) of".into(),
                            similar: vec!["Contract".into(), "pact".into()],
                            ..Group::default()
                        },
                    ],
                    ..Part::default()
                }],
            }],
            thesaurus: vec![
                // Exact unique Everyday match -> aligned into sense[0] and removed from thesaurus.
                Group {
                    pos: "noun".into(),
                    gloss: "wood that is easy to saw (from conifers such as pine or fir)".into(),
                    similar: vec!["softwood".into(), "DEAL".into(), "timber".into()],
                    opposite: vec!["hardwood".into()],
                },
                // Duplicate sense gloss -> ambiguous, stays in thesaurus.
                Group {
                    pos: "noun".into(),
                    gloss: "an agreement between two parties".into(),
                    similar: vec!["accord".into()],
                    ..Group::default()
                },
                // Same gloss in thesaurus twice -> merged.
                Group {
                    pos: "noun".into(),
                    gloss: "An agreement between two parties.".into(),
                    similar: vec!["ACCORD".into(), "arrangement".into()],
                    ..Group::default()
                },
                // Slang sense without slang label in WordNet gloss -> stays in thesaurus.
                Group {
                    pos: "noun".into(),
                    gloss: "a quick private arrangement".into(),
                    similar: vec!["side deal".into()],
                    ..Group::default()
                },
                // Wrong POS -> stays in thesaurus.
                Group {
                    pos: "verb".into(),
                    gloss: "wood that is easy to saw (from conifers such as pine or fir)".into(),
                    similar: vec!["lumber".into()],
                    ..Group::default()
                },
                // Headword-only -> dropped.
                Group {
                    pos: "noun".into(),
                    gloss: "self".into(),
                    similar: vec!["Deal".into()],
                    ..Group::default()
                },
            ],
            ..Entry::default()
        };

        refine_groups("deal", &mut e);
        let noun = &e.words[0].parts[0];
        assert_eq!(noun.senses[0].similar, vec!["Timber", "softwood"]);
        assert_eq!(noun.senses[0].opposite, vec!["hardwood"]);
        assert_eq!(noun.groups.len(), 1);
        assert_eq!(noun.groups[0].gloss, "");
        assert_eq!(noun.groups[0].similar, vec!["contract", "pact"]);

        assert_eq!(e.thesaurus.len(), 3);
        assert_eq!(e.thesaurus[0].similar, vec!["accord", "arrangement"]);
        assert_eq!(e.thesaurus[1].similar, vec!["side deal"]);
        assert_eq!(e.thesaurus[2].pos, "verb");
    }

    #[test]
    fn group_name_strips_editorial_prefixes_cleanly() {
        assert_eq!(group_name("antonym(s) of"), "");
        assert_eq!(group_name("Synonym(s) of: “calm”"), "calm");
        assert_eq!(
            group_name("antonyms of “have a pleasant taste”"),
            "have a pleasant taste"
        );
        assert_eq!(
            group_name("horizontal part of a step"),
            "horizontal part of a step"
        );
    }
}
