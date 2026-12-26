//! Editorial rules: which Wiktionary material appears, and in what order.

use std::collections::{HashMap, HashSet};
use std::sync::LazyLock;

use crate::entry::*;
use crate::raw::*;

/// Meanings shown per part of speech before "more meanings".
const SHOWN: usize = 4;
const SHOWN_SUB: usize = 2;
const MAX_EXAMPLES: usize = 2;
const MAX_RELATED: usize = 24;
const MAX_ORIGIN: usize = 700;

/// Out of use, or wrong. A word with only these is treated as a form of its
/// base word when it has one: *went* is "go", not "a course; a path".
const MINOR: &[&str] = &[
    "obsolete", "archaic", "rare", "dated", "uncommon", "historical", "dialectal", "nonstandard", "nonce-word",
    "no-longer-productive", "misspelling", "eye-dialect", "pronunciation-spelling",
];

/// Labelled when shown, but never the first thing an unrelated lookup meets.
const ASIDE: &[&str] = &["slang", "vulgar", "slur", "offensive", "derogatory", "ethnic", "regional"];

/// Wiktextract writes places with a capital. A meaning known only in some other
/// place, such as Bermuda, is an aside.
const WIDESPREAD: &[&str] = &[
    "US", "UK", "British", "American", "Commonwealth", "Canada", "Australia", "New-Zealand", "North-America",
    "Britain", "Latin", "Greek",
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
        "abortion", "corpse", "cunt", "fuck", "fucked", "fucking", "genocide", "hitler", "holocaust", "incest", "kkk",
        "miscarriage", "molested", "murder", "murdered", "nazi", "nazis", "overdose", "paedophile", "pedophile", "penis",
        "porn", "raped", "rape", "rapist", "shit", "shitty", "slut", "stillborn", "strangled", "suicide", "tortured", "whore",
    ];
    text.to_lowercase().split(|c: char| !c.is_alphanumeric()).any(|w| WORDS.contains(&w))
}

const CRUDE: &[&str] = &["vulgar", "slur", "offensive", "derogatory", "ethnic"];

/// Whether most meanings are crude, or slang for sex, which is how Wiktionary
/// files most phrases that would be a surprise under "polish".
pub fn crude(raws: &[Raw]) -> bool {
    let crude = |s: &RawSense| {
        if s.tags.iter().any(|t| CRUDE.contains(&t.as_str())) {
            return true;
        }
        if !s.tags.iter().any(|t| ["slang", "euphemistic", "idiomatic", "humorous"].contains(&t.as_str())) {
            return false;
        }
        let gloss = s.glosses.last().map(|g| g.to_lowercase()).unwrap_or_default();
        ["masturbat", "sexual", "penis", "vagina", "ejaculat"].iter().any(|w| gloss.contains(w))
    };
    // The first sense breaks a tie. One slang use of "AIDS" does not make it a crude word.
    let mut senses = raws.iter().flat_map(|r| &r.senses).map(crude);
    let Some(first) = senses.next() else { return false };
    let mut balance = if first { 1 } else { -1 };
    for flagged in senses {
        balance += if flagged { 1 } else { -1 };
    }
    balance > 0 || balance == 0 && first
}

/// What the rules need to know about the rest of the dictionary.
pub struct Context<'a> {
    /// Whether a spelling has a page of its own.
    pub known: &'a (dyn Fn(&str) -> bool + Sync),
    /// How common a word is: 3 is once per million words, 6 once per thousand.
    pub zipf: &'a (dyn Fn(&str) -> f32 + Sync),
    /// Whether a word is mostly crude or offensive.
    pub crude: &'a (dyn Fn(&str) -> bool + Sync),
}

/// Builds an entry from all records that share a spelling.
pub fn entry(word: &str, raws: &[Raw], context: &Context) -> Entry {
    let mut out = Entry { crude: (context.crude)(word), ..Entry::default() };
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
            forms: inflections(word, &raw.forms).into_iter().map(|(f, _)| f).filter(|f| !periphrastic(f)).collect(),
            ipa: pronunciations(&raw.sounds),
            groups: groups(word, raw, &senses, context),
            senses,
        };
        let number = raw.etymology_number.as_ref().map(|n| n.to_string()).unwrap_or_default();
        if current.as_ref() != Some(&number) || out.words.is_empty() {
            out.words.push(Homograph { origin: origin(word, &raw.etymology_text), parts: Vec::new() });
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
        let best = h.parts.iter().flat_map(|p| &p.senses).map(|s| s.standing).min();
        (best, h.parts[0].pos == "letter")
    });
    lead_with_chosen(word, &mut out.words);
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
        let lines = include_str!("../first.txt").lines().filter(|l| !l.starts_with('#'));
        lines
            .map(|l| {
                let mut fields = l.split('|').map(str::trim);
                let mut next = || fields.next().unwrap_or_else(|| panic!("first.txt: incomplete line {l:?}"));
                (next(), (next(), next()))
            })
            .collect()
    });
    let Some(&(pos, start)) = CHOSEN.get(word) else { return };
    for h in 0..words.len() {
        for p in 0..words[h].parts.len() {
            let part = &mut words[h].parts[p];
            let Some(s) = part.senses.iter().position(|s| s.gloss.starts_with(start)).filter(|_| part.pos == pos) else {
                continue;
            };
            part.senses[s].standing = Standing::Everyday;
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
        "plural", "singular", "participle", "gerund", "past", "present", "indicative", "subjunctive", "imperative",
        "comparative", "superlative", "genitive",
    ];
    const VARIANT: &[&str] = &["form", "spelling", "typography", "variant"];
    const MISSPELLING: &[&str] = &["misspelling", "misconstruction"];
    const FILLER: &[&str] = &[
        "simple", "and", "or", "first-person", "second-person", "third-person", "degree", "alternative", "letter-case",
        "obsolete", "archaic", "dated", "rare", "uncommon", "nonstandard", "standard", "informal", "deliberate",
        "pronunciation", "eye", "dialect", "dialectal", "honorific", "early", "modern", "non-oxford", "british",
        "english", "american", "us", "uk", "commonwealth", "ireland", "irish", "canada", "canadian", "australia",
        "australian", "scottish", "new", "zealand",
    ];
    let (before, base) = gloss.split_once(" of ")?;
    let words: Vec<String> = before.to_lowercase().split([' ', ',']).filter(|w| !w.is_empty()).map(str::to_owned).collect();
    let has = |list: &[&str]| words.iter().any(|w| list.contains(&w.as_str()));
    let known = |w: &String| [INFLECTION, VARIANT, MISSPELLING, FILLER].iter().any(|l| l.contains(&w.as_str()));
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
    let senses = || entry.words.iter().flat_map(|h| &h.parts).flat_map(|p| &p.senses).flat_map(|s| std::iter::once(s).chain(&s.sub));
    // A page that opens with "plural of mouse" is about that, even if someone
    // somewhere also uses "mice" as a verb. The same goes for a misspelling of
    // a much commoner word.
    let first = entry.words.first().and_then(|h| h.parts.first());
    let opens_as_form = first.is_some_and(|p| p.senses.iter().all(|s| !s.to.is_empty()));
    let misspelt = senses().any(|s| kind(s) == Some(Relation::Misspelling) && zipf(&s.to) >= zipf(word) + 1.0);
    // Places are not always tagged, but they are capitalised in the label.
    let local = |s: &Sense| s.standing >= Standing::Aside || s.label.starts_with(|c: char| c.is_uppercase());
    let ignorable = |s: &Sense| s.standing == Standing::Minor || (opens_as_form || misspelt) && local(s);

    let mut see: Vec<&Sense> = Vec::new();
    let mut defines = false;
    for s in senses() {
        let placed = s.standing == Standing::Aside || s.label.starts_with(|c: char| c.is_uppercase());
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
    if defines && see.iter().all(|s| kind(s) != Some(Relation::Inflection) && s.standing == Standing::Minor) {
        return Vec::new();
    }
    // *hath* is a form of *have* before it is a variant of *hauth*, and
    // *imagines* belongs to *imagine* before *imago*.
    let commonest = see.iter().map(|s| zipf(&s.to)).fold(0.0, f32::max);
    see.sort_by_key(|s| (kind(s) == Some(Relation::Variant), zipf(&s.to) < commonest - 1.5, s.standing));
    see.truncate(4);
    see.into_iter().map(link).collect()
}

/// Base words worth pointing out at the top, because the meanings that name
/// them come further down the page.
fn also(word: &str, entry: &Entry, context: &Context) -> Vec<(String, String)> {
    let likelier = |s: &Sense| kind(s) == Some(Relation::Misspelling) && (context.zipf)(&s.to) > (context.zipf)(word) + 0.3;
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
    relation(&s.gloss).filter(|_| !s.to.is_empty()).map(|(kind, _)| kind)
}

/// The base word and the relation in words, to be read mid-sentence.
fn link(s: &Sense) -> (String, String) {
    let text = s.gloss.trim_end_matches(['.', ':', ' ']);
    let first = text.split([' ', ',']).next().unwrap_or_default();
    let place = ["US", "UK", "British", "Commonwealth", "Non-Oxford", "Early", "American", "Irish", "Canadian", "Australian"];
    if place.contains(&first) { (s.to.clone(), text.to_owned()) } else { (s.to.clone(), uncapitalised(text)) }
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
    let dated = ["obsolete", "archaic", "dated", "rare", "uncommon"].iter().any(|w| text.starts_with(w));
    (kind != Relation::Inflection).then(|| Variant { base: base.clone(), narrow: dated || rest.contains('(') })
}

pub fn is_inflection(gloss: &str) -> bool {
    relation(gloss).is_some_and(|(kind, _)| kind == Relation::Inflection)
}

fn uncapitalised(text: &str) -> String {
    let mut chars = text.chars();
    chars.next().map(|c| c.to_lowercase().chain(chars).collect()).unwrap_or_default()
}

fn gloss(raw: &RawSense) -> Option<&String> {
    raw.glosses.last().filter(|g| !g.trim().is_empty())
}

/// Some pages exist only to hold translations and define nothing.
pub fn defines_something(page: &[Raw]) -> bool {
    page.iter().flat_map(|r| &r.senses).any(|s| gloss(s).is_some())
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
    let expands = ["abbreviation", "initialism", "acronym", "ellipsis", "clipping", "contraction"];
    if !raw.tags.iter().any(|t| expands.contains(&t.as_str()))
        && let Some((kind, base)) = relation(&sense.gloss)
    {
        // Some spellings are only linked in prose: "Commonwealth and
        // Ireland standard spelling of color."
        let links = raw.form_of.iter().chain(&raw.alt_of).map(|l| l.word.as_str());
        let prose = Some(base.trim_end_matches('.')).filter(|w| w.split(' ').count() <= 3);
        let to = links.chain(prose).find_map(|l| target(word, l, context.known)).unwrap_or_default();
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
    let own = raw.examples.iter().filter(|e| e.kind == "example" && e.source.is_empty() && !e.text.contains('\n'));
    let mut examples: Vec<String> = own.map(|e| tidy(&e.text)).filter(|t| t.chars().count() <= 200).collect();
    if !grim(word) && !grim(&sense.gloss) {
        examples.retain(|e| !grim(e));
    }
    // Short ones first, as they are read at a glance.
    examples.sort_by_key(|e| e.chars().count() > 80);
    examples.truncate(MAX_EXAMPLES);
    sense.examples = examples;
    sense.similar = related(word, raw.synonyms.iter(), context);
    sense.opposite = related(word, raw.antonyms.iter(), context);

    // `glosses` is the path from the parent meaning down to this one.
    let mut list = list;
    for parent in &raw.glosses[..raw.glosses.len() - 1] {
        let parent = tidy(parent);
        if list.last().is_none_or(|s| s.gloss != parent) {
            list.push(Sense { gloss: parent, standing: sense.standing, ..Sense::default() });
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
    [link, link.split([',', ';', '(']).next()?, link.split(" and ").next()?, link.split(" or ").next()?]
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

/// The label the source prints before a meaning, as in "(nautical, slang)",
/// without the grammar notes that say nothing to most readers.
fn label(raw: &RawSense) -> String {
    let (Some(full), Some(gloss)) = (raw.raw_glosses.last(), raw.glosses.last()) else { return String::new() };
    let Some(head) = full.strip_suffix(gloss.as_str()) else { return String::new() };
    let head = head.trim();
    let Some(inner) = head.strip_prefix('(').and_then(|h| h.strip_suffix(')')) else { return String::new() };
    const NOISE: &[&str] = &[
        "countable", "countable and uncountable", "countable or uncountable", "comparable", "not comparable",
        "ambitransitive", "transitive or intransitive", "transitive, intransitive", "usually countable",
        "usually uncountable",
    ];
    inner
        .replace(") (", ", ")
        .split(", ")
        .map(str::trim)
        .filter(|p| !p.is_empty() && !NOISE.contains(p))
        .collect::<Vec<_>>()
        .join(", ")
}

fn tidy(text: &str) -> String {
    text.split_whitespace().collect::<Vec<_>>().join(" ").replace(" .", ".").replace("( ", "(")
}

/// Related words are shown without their labels, so an offensive one would pass
/// for a neutral synonym. It is left out, unless the word itself is offensive.
fn related<'a>(word: &str, links: impl Iterator<Item = &'a Link>, context: &Context) -> Vec<String> {
    let mut seen = HashSet::new();
    let crude = (context.crude)(word);
    links
        .filter(|l| crude || !l.tags.iter().any(|t| CRUDE.contains(&t.as_str())))
        .map(|l| l.word.trim())
        .filter(|w| !w.is_empty() && *w != word && w.chars().count() <= 40 && !w.contains(['\n', ':', '/', '[', '⇒']))
        .filter(|w| crude || !(context.crude)(w))
        .filter(|w| seen.insert(w.to_lowercase()))
        .take(MAX_RELATED)
        .map(str::to_owned)
        .collect()
}

/// Related words that the source lists for the whole part of speech rather
/// than under one meaning, kept under the source's own description.
fn groups(word: &str, raw: &Raw, senses: &[Sense], context: &Context) -> Vec<Group> {
    let mut out: Vec<Group> = Vec::new();
    for (links, opposite) in [(&raw.synonyms, false), (&raw.antonyms, true)] {
        let mut names: Vec<&str> = Vec::new();
        for l in links.iter() {
            if !names.contains(&l.sense.as_str()) {
                names.push(&l.sense);
            }
        }
        for name in names {
            let words = related(word, links.iter().filter(|l| l.sense == name), context);
            let placed = |w: &String| senses.iter().any(|s| s.similar.contains(w) || s.opposite.contains(w));
            let words: Vec<String> = words.into_iter().filter(|w| !placed(w)).collect();
            if words.is_empty() {
                continue;
            }
            let gloss = group_name(name);
            let at = out.iter().position(|g| g.gloss == gloss).unwrap_or_else(|| {
                out.push(Group { gloss, ..Group::default() });
                out.len() - 1
            });
            let list = if opposite { &mut out[at].opposite } else { &mut out[at].similar };
            for w in words {
                if !list.contains(&w) {
                    list.push(w);
                }
            }
        }
    }
    out
}

fn merge_group(groups: &mut Vec<Group>, new: Group) {
    let Some(old) = groups.iter_mut().find(|g| g.gloss == new.gloss) else { return groups.push(new) };
    for (list, words) in [(&mut old.similar, new.similar), (&mut old.opposite, new.opposite)] {
        for w in words {
            if !list.contains(&w) {
                list.push(w);
            }
        }
    }
}

/// `antonym(s) of “have a pleasant taste”` is a note to editors about the
/// meaning in quotes, which is the useful part.
fn group_name(sense: &str) -> String {
    let inner = ["antonym(s) of", "synonym(s) of"].iter().find_map(|p| sense.trim().strip_prefix(p));
    tidy(inner.unwrap_or(sense).trim().trim_matches(['“', '”', '"']))
}

/// Inflected forms with their relation to the base word.
pub fn inflections(word: &str, forms: &[Form]) -> Vec<(String, &'static str)> {
    let mut out: Vec<(String, &'static str)> = Vec::new();
    for f in forms {
        let has = |t: &str| f.tags.iter().any(|x| x == t);
        let plain = f.tags.iter().all(|t| {
            matches!(
                t.as_str(),
                "plural" | "present" | "singular" | "third-person" | "participle" | "past" | "comparative"
                    | "superlative" | "gerund" | "indicative"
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
    let usable: Vec<&Sound> = sounds.iter().filter(|s| s.ipa.len() > 2 && !s.ipa.starts_with("/-")).collect();
    let find = |tags: &[&str]| {
        let ok = |s: &&&Sound| s.tags.iter().any(|t| tags.contains(&t.as_str()));
        // Slashes mark the broad form that readers expect; brackets are for phoneticians.
        usable.iter().filter(ok).find(|s| s.ipa.starts_with('/')).or(usable.iter().find(ok)).map(|s| s.ipa.clone())
    };
    let us = find(&["General-American", "US"]);
    let uk = find(&["Received-Pronunciation", "UK"]);
    let ipa = |region: &str, text: String| Ipa { region: region.to_owned(), text };
    match (us, uk) {
        (Some(us), Some(uk)) if us == uk => vec![ipa("", us)],
        (Some(us), Some(uk)) => vec![ipa("US", us), ipa("UK", uk)],
        (None, None) => {
            let any = usable.iter().find(|s| s.tags.is_empty() && s.ipa.starts_with('/')).or(usable.first());
            any.map(|s| vec![ipa("", s.ipa.clone())]).unwrap_or_default()
        }
        (us, uk) => {
            // One region alone is only labelled if a general form is missing.
            match usable.iter().find(|s| s.tags.is_empty() && s.ipa.starts_with('/')) {
                Some(general) => vec![ipa("", general.ipa.clone())],
                None => us.map(|t| ipa("US", t)).or(uk.map(|t| ipa("UK", t))).into_iter().collect(),
            }
        }
    }
}

fn lift_shared_ipa(entry: &mut Entry) {
    let shared = {
        let mut all = entry.words.iter().flat_map(|h| &h.parts).map(|p| &p.ipa).filter(|i| !i.is_empty());
        let first = all.next().cloned().unwrap_or_default();
        all.all(|i| *i == first).then_some(first)
    };
    if let Some(shared) = shared {
        entry.ipa = shared;
        entry.words.iter_mut().flat_map(|h| &mut h.parts).for_each(|p| p.ipa.clear());
    }
}

/// The etymology as prose, without the generated family tree and the lists of
/// cognates in other languages.
fn origin(word: &str, text: &str) -> String {
    let mut lines: Vec<&str> = text.lines().map(str::trim).filter(|l| !l.is_empty()).collect();
    if lines.first() == Some(&"Etymology tree") {
        // The tree ends at the word itself: "English color".
        let own = format!("English {word}");
        let end = lines.iter().rposition(|l| l.trim_end_matches("der.").trim_end_matches(['.', '?']) == own);
        lines.drain(..end.map_or(lines.len(), |i| i + 1));
    }
    if let Some(i) = lines.iter().position(|l| l.trim_end_matches(':') == "Cognates") {
        lines.drain(i..(i + 2).min(lines.len()));
    }
    // Notes for linguists, which readers of a pocket dictionary can do without.
    let aside = |l: &&str| ["Cognate", "Compare", "More at", "See "].iter().any(|p| l.starts_with(p)) || l.contains("compare typologically");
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
        let cut = out[..out.floor_char_boundary(MAX_ORIGIN * 2)].rfind(". ").map_or(0, |i| i + 1);
        out.truncate(cut);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Edits a page given as (part of speech, tags, gloss), with word
    /// frequencies for everything the dictionary is said to have.
    fn edit(word: &str, senses: &[(&str, &[&str], &str)], frequencies: &[(&str, f32)]) -> Entry {
        let raws: Vec<Raw> = senses
            .iter()
            .map(|(pos, tags, gloss)| {
                let json = serde_json::json!({ "word": word, "pos": pos, "senses": [{ "tags": tags, "glosses": [gloss] }] });
                serde_json::from_value(json).unwrap()
            })
            .collect();
        let find = |w: &str| frequencies.iter().find(|(x, _)| x.eq_ignore_ascii_case(w)).map(|(_, z)| *z);
        let context = Context {
            known: &|w| find(w).is_some(),
            zipf: &|w| find(w).unwrap_or(0.0),
            crude: &|w| if w == word { crude(&raws) } else { w.starts_with("rude") },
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
            ("third-person singular simple present indicative of go", Some((Inflection, "go"))),
            ("Alternative spelling of A.M.", Some((Variant, "A.M."))),
            ("Commonwealth and Ireland standard spelling of color.", Some((Variant, "color."))),
            ("Non-Oxford British English standard spelling of fraternize.", Some((Variant, "fraternize."))),
            ("Misspelling of receive.", Some((Misspelling, "receive."))),
            ("Form of growth or general appearance of a plant.", None),
            ("To put into a clear and definite form of statement or expression.", None),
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
        let e = edit("mitochondrion", &[("noun", &[], gloss)], &[("mitochondrion", 2.6), ("ATP", 3.7)]);
        assert!(e.see.is_empty());
        assert_eq!(e.words[0].parts[0].senses[0].gloss, gloss);
    }

    #[test]
    fn the_commonest_base_word_wins() {
        let present = "third-person singular simple present indicative of";
        let hath = edit(
            "hath",
            &[("noun", &[], "Alternative form of hauth."), ("verb", &["archaic"], &format!("{present} have"))],
            &[("hath", 3.6), ("hauth", 0.0), ("have", 7.2)],
        );
        assert_eq!(bases(&hath)[0], "have");
        let imagines = edit(
            "imagines",
            &[("noun", &[], "plural of imago"), ("verb", &[], &format!("{present} imagine"))],
            &[("imagines", 3.0), ("imago", 2.2), ("imagine", 5.0)],
        );
        assert_eq!(bases(&imagines), ["imagine", "imago"]);
        // Close calls keep Wiktionary's order.
        let leaves = edit(
            "leaves",
            &[("noun", &[], "plural of leaf"), ("verb", &[], &format!("{present} leave"))],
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
        let e = edit("sooth", senses, &[("sooth", 2.6), ("saunth", 0.0), ("soothe", 3.4)]);
        assert!(e.see.is_empty());
    }

    #[test]
    fn an_old_word_is_not_a_misspelling() {
        let e = edit(
            "forth",
            &[("adv", &["archaic"], "Forward in time, place or degree."), ("adj", &["misspelling"], "Misspelling of fourth.")],
            &[("forth", 4.2), ("fourth", 5.3)],
        );
        assert!(e.see.is_empty());
        assert_eq!(e.also, [("fourth".to_owned(), "misspelling of fourth".to_owned())]);
    }

    #[test]
    fn links_read_as_part_of_a_sentence() {
        let text = |gloss: &str| edit("x", &[("noun", &[], gloss)], &[("honor", 4.0)]).see[0].1.clone();
        assert_eq!(text("Alternative form of honor."), "alternative form of honor");
        assert_eq!(text("British, Canadian, Commonwealth, and Ireland standard spelling of honor."), "British, Canadian, Commonwealth, and Ireland standard spelling of honor");
    }

    #[test]
    fn misspellings_lead_to_the_right_spelling() {
        let common = &[("accomodate", 3.2), ("accommodate", 4.4), ("calender", 2.9), ("calendar", 4.7)];
        let obscure = edit(
            "accomodate",
            &[("adj", &["Scotland"], "Accommated."), ("verb", &["misspelling"], "Misspelling of accommodate.")],
            common,
        );
        assert_eq!(obscure.see, [("accommodate".to_owned(), "misspelling of accommodate".to_owned())]);
        // A real word keeps its page and points out the likelier one.
        let real = edit(
            "calender",
            &[("noun", &[], "A machine for pressing cloth."), ("noun", &["misspelling"], "Misspelling of calendar.")],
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
        let shown: Vec<(&str, bool)> = e.words[0].parts[0].senses.iter().map(|s| (s.gloss.as_str(), s.more)).collect();
        assert_eq!(shown, [("One.", false), ("Two.", false), ("Slang.", true), ("Old.", true)]);
    }

    #[test]
    fn offensive_words_are_not_passed_off_as_synonyms() {
        let context = Context { known: &|_| true, zipf: &|_| 3.0, crude: &|w| w.starts_with("rude") };
        let link = |word: &str, tags: &[&str]| -> Link {
            serde_json::from_value(serde_json::json!({ "word": word, "tags": tags })).unwrap()
        };
        let links = [link("disease", &[]), link("rude name", &[]), link("gash", &["slang", "vulgar"])];
        assert_eq!(related("illness", links.iter(), &context), ["disease"]);
        assert_eq!(related("rude word", links.iter(), &context), ["disease", "rude name", "gash"]);
    }

    #[test]
    fn mostly_crude_words_are_marked() {
        assert!(!crude(&[]));
        assert!(!edit("x", &[("noun", &[], "Sexual.")], &[]).crude);
        assert!(edit("x", &[("noun", &["slang"], "Sexual.")], &[]).crude);
        assert!(!edit("x", &[("noun", &["slang"], "An expression.")], &[]).crude);
        assert!(!edit("AIDS", &[("noun", &[], "A."), ("adj", &["offensive"], "B.")], &[]).crude);
        assert!(edit("x", &[("verb", &["vulgar"], "A."), ("noun", &[], "B.")], &[]).crude);
        assert!(!edit("x", &[("verb", &["vulgar"], "A."), ("noun", &[], "B."), ("noun", &[], "C.")], &[]).crude);
    }
}
