//! Search answers are prepared at build time. Opening a result still shows the
//! complete article, including other parts of speech and other possible bases.

use crate::entry::{Entry, Part, Sense};
use rayon::prelude::*;
use std::collections::HashMap;

pub fn summaries(entries: &[(String, Entry)]) -> Vec<String> {
    let index: HashMap<_, _> = entries.iter().map(|(w, e)| (w.as_str(), e)).collect();
    entries
        .par_iter()
        .map(|(word, entry)| summary(word, entry, &index))
        .collect()
}

fn summary(word: &str, entry: &Entry, index: &HashMap<&str, &Entry>) -> String {
    if let Some((base, relation)) = entry.see.first() {
        // The past of go is much more common today than the past of wend.
        // Without an editorial choice, an ambiguous form keeps its links.
        if let Some(gloss) = base_meaning(word, entry, index) {
            return format!("{relation}\t{gloss}");
        }
        if word == "leaves"
            && base == "leaf"
            && entry.see.iter().any(|(w, _)| w == "leave")
            && entry
                .words
                .iter()
                .flat_map(|h| &h.parts)
                .any(|p| p.pos == "verb" && p.senses.iter().any(|s| s.to == "leave"))
        {
            return "\tplural of leaf or present tense of leave".into();
        }
        if entry.see.len() > 1 {
            let mut alternatives = vec![relation.as_str()];
            for (other, how) in &entry.see[1..] {
                if other != base && how.len() <= 70 {
                    alternatives.push(how);
                    break;
                }
            }
            return format!("\t{}", alternatives.join(" or "));
        }
        return format!("\t{relation}");
    }
    let Some(part) = entry.words.first().and_then(|h| h.parts.first()) else {
        return "\t".into();
    };
    let Some(sense) = opening(part) else {
        return format!("{}\t", part.pos);
    };
    // A spelling can have its own page. Follow the attested noun spelling
    // without replacing that page or changing how capitalized forms resolve.
    if let Some((base, relation)) = match (word, sense.gloss.as_str()) {
        ("centre", g) if g.ends_with("standard spelling of center.") => {
            Some(("center", "British spelling of center"))
        }
        ("colours", "plural of colour") => Some(("color", "plural of colour")),
        _ => None,
    } && let Some(noun) = index.get(base).and_then(|e| {
        e.words
            .iter()
            .flat_map(|h| &h.parts)
            .find(|p| p.pos == "noun")
    }) && let Some(definition) = opening(noun)
    {
        return format!("{relation}\t{}", answer(base, noun, definition));
    }
    // Some forms have an independent article ("felt" the fabric). Follow
    // only the first grammatical sense and only within its part of speech.
    if !sense.to.is_empty()
        && [
            "plural of ",
            "simple past ",
            "past participle ",
            "present participle ",
            "third-person ",
        ]
        .iter()
        .any(|kind| sense.gloss.starts_with(kind))
        && let Some(target) = index.get(sense.to.as_str())
        && (!target.crude || entry.crude)
        && let Some(base) = target
            .words
            .iter()
            .flat_map(|h| &h.parts)
            .find(|p| p.pos == part.pos)
        && let Some(definition) = opening(base)
        && definition.to.is_empty()
        && !definition.gloss.ends_with(':')
    {
        return format!("{}\t{}", sense.gloss, answer(&sense.to, base, definition));
    }
    format!("{}\t{}", part.pos, answer(word, part, sense))
}

fn opening(part: &Part) -> Option<&Sense> {
    let mut sense = part.senses.first()?;
    while sense.gloss.ends_with(':')
        || ["Senses ", "Mental senses ", "Social senses ", "To do with "]
            .iter()
            .any(|s| sense.gloss.starts_with(s))
    {
        let Some(child) = sense.sub.first() else {
            break;
        };
        sense = child;
    }
    Some(sense)
}

/// Short readings of the cited senses. Keep the complete qualifications and
/// examples in the article and fall back to the source if a sense changes.
fn answer(word: &str, part: &Part, sense: &Sense) -> String {
    let g = sense.gloss.as_str();
    let concise = match (word, part.pos.as_str()) {
        ("decade", "noun")
            if g == "A group, set, or series of ten"
                && sense
                    .sub
                    .iter()
                    .any(|s| s.gloss.starts_with("A period of ten years")) =>
        {
            "A period of ten years."
        }
        ("run out", "verb") if g.starts_with("To use up or consume all") => {
            "To use up the supply of something."
        }
        ("take off", "verb") if g == "To remove." => "To remove something, especially clothing.",
        ("center", "noun") if g.starts_with("The point in the interior of a circle") => {
            "The point in the middle of a circle, equally far from every point on its edge."
        }
        ("fungus", "noun") if g.starts_with("A eukaryotic organism") => {
            "An organism such as a mushroom, mould, or yeast that absorbs nutrients from its surroundings."
        }
        ("mean", "verb") if g.starts_with("To convey (a meaning)") => {
            "To signify or express something."
        }
        ("digest", "verb") if g.starts_with("To separate (the food)") => {
            "To break down food into substances the body can absorb."
        }
        ("black hole", "noun") if g.starts_with("A region of spacetime") => {
            "A region of space where gravity is so strong that even light cannot escape."
        }
        ("biggest", "adjective") if g.starts_with("superlative form of big") => {
            "The largest in size, amount, or importance."
        }
        ("frame", "noun") if g.starts_with("Anything composed of parts fitted") => {
            "A structure of connected parts that supports or surrounds something."
        }
        ("protocol", "noun") if g.starts_with("A set of formal rules") => {
            "A set of rules for exchanging data between computers or devices."
        }
        ("whilst", "conjunction") if g == "Synonym of while." => {
            "While or during the time that something happens."
        }
        ("pharaoh", "noun") if g.starts_with("The supreme ruler") => "A ruler of ancient Egypt.",
        ("API", "noun") if g.starts_with("Initialism of application programming interface") => {
            "An application programming interface, a set of rules that lets software components communicate."
        }
        ("dog", "noun") if g.starts_with("The species Canis familiaris") => {
            "A domesticated animal related to wolves, often kept as a pet or trained to work."
        }
        ("child", "noun") if g.starts_with("A person who has not yet") => {
            "A person who has not yet reached adulthood."
        }
        ("foot", "noun") if g.starts_with("A biological structure") => {
            "The part at the end of a leg that supports the body while standing or walking."
        }
        ("mouse", "noun") if g.starts_with("Any mammal of the many rodent") => {
            "A small rodent with a pointed nose and a long, thin tail."
        }
        ("eat", "verb") if g == "To ingest." => "To take food into the mouth and swallow it.",
        ("break", "verb") if g.starts_with("To separate into two or more pieces") => {
            "To cause something to crack or come apart in pieces."
        }
        ("give", "verb") if g.starts_with("To move, shift, provide") => {
            "To hand or provide something to someone."
        }
        ("happy", "adjective") if g.starts_with("Having a feeling arising") => {
            "Feeling pleasure or contentment."
        }
        ("worst", "adjective") if g.starts_with("superlative form of bad") => {
            "Of the poorest quality or least suitable of all."
        }
        ("train", "noun") if g == "Connected sequence of people or things." => {
            "A series of connected vehicles that carry people or goods along a railway."
        }
        ("result", "noun") if g.starts_with("That which results") => {
            "Something that happens because of an action or event."
        }
        ("interest", "noun") if g.starts_with("A great attention") => {
            "A desire to know or learn more about something."
        }
        ("fair", "adjective") if g == "Just." => "Treating people equally and without bias.",
        ("go", "verb") if g.starts_with("To move through space") => {
            "To move or travel from one place to another."
        }
        ("run", "verb") if g == "To move swiftly." => "To move quickly, especially on foot.",
        ("goose", "noun") if g.starts_with("Any of various grazing waterfowl") => {
            "A large waterbird with a long neck and webbed feet, related to ducks and swans."
        }
        ("better", "adjective") if g.starts_with("comparative degree of good") => {
            "Of higher quality or more suitable than something else."
        }
        ("red herring", "noun") if g.starts_with("A clue, information") => {
            "A clue or argument that draws attention away from the real issue."
        }
        _ => g,
    };
    let warning = sense.label.split_whitespace().any(|l| {
        matches!(
            l.trim_matches([',', ';', '(', ')']),
            "offensive"
                | "derogatory"
                | "vulgar"
                | "obsolete"
                | "archaic"
                | "dated"
                | "slang"
                | "nonstandard"
                | "slur"
                | "pejorative"
                | "taboo"
                | "racist"
                | "sexist"
                | "homophobic"
                | "informal"
                | "colloquial"
                | "ableist"
        )
    });
    if warning {
        format!("({}) {concise}", sense.label)
    } else {
        concise.to_owned()
    }
}

fn base_meaning(word: &str, entry: &Entry, index: &HashMap<&str, &Entry>) -> Option<String> {
    let mut word = word;
    let mut item = entry;
    let mut wanted = None;
    for _ in 0..3 {
        let (base, relation) = item.see.first()?;
        if item.see.len() != 1
            && !matches!(
                (word, base.as_str()),
                ("went", "go")
                    | ("occurred", "occur")
                    | ("alot", "a lot")
                    | ("definately", "definitely")
                    | ("children", "child")
                    | ("knives", "knife")
                    | ("imagines", "imagine")
            )
        {
            return None;
        }
        let kind = relation.split_once(" of ")?.0;
        if kind.contains("plural") {
            wanted = Some("noun");
        }
        if kind.contains("past") || kind.contains("participle") || kind.contains("indicative") {
            wanted = Some("verb");
        }
        word = base;
        item = index.get(word)?;
        if item.crude && !entry.crude {
            return None;
        }
        if item.see.is_empty() {
            let part = item
                .words
                .iter()
                .flat_map(|h| &h.parts)
                .find(|p| wanted.is_none_or(|pos| pos == p.pos))?;
            let sense = opening(part)?;
            if !sense.to.is_empty() || sense.gloss.ends_with(':') || sense.gloss.is_empty() {
                return None;
            }
            return Some(answer(word, part, sense));
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::entry::Homograph;

    fn form(bases: &[&str]) -> Entry {
        Entry {
            see: bases
                .iter()
                .map(|w| (w.to_string(), format!("plural of {w}")))
                .collect(),
            ..Entry::default()
        }
    }

    #[test]
    fn an_inflection_uses_the_correct_part_and_a_complete_sense() {
        let verb = Part {
            pos: "verb".into(),
            senses: vec![Sense {
                gloss: "To honk.".into(),
                ..Sense::default()
            }],
            ..Part::default()
        };
        let child = Sense {
            gloss: "A bird.".into(),
            ..Sense::default()
        };
        let noun = Part {
            pos: "noun".into(),
            senses: vec![Sense {
                gloss: "Animals:".into(),
                sub: vec![child],
                ..Sense::default()
            }],
            ..Part::default()
        };
        let e = Entry {
            words: vec![Homograph {
                parts: vec![verb, noun],
                ..Homograph::default()
            }],
            ..Entry::default()
        };
        let items = [("goose".into(), e), ("geese".into(), form(&["goose"]))];
        assert_eq!(
            summaries(&items),
            ["verb\tTo honk.", "plural of goose\tA bird."]
        );
    }

    #[test]
    fn unresolved_cyclic_and_ambiguous_forms_keep_their_relationships() {
        let items = [
            ("x".into(), form(&["y"])),
            ("y".into(), form(&["x"])),
            ("leaves".into(), form(&["leaf", "leave"])),
            ("a".into(), form(&["missing"])),
        ];
        assert_eq!(
            summaries(&items),
            [
                "\tplural of y",
                "\tplural of x",
                "\tplural of leaf or plural of leave",
                "\tplural of missing"
            ]
        );
    }
}
