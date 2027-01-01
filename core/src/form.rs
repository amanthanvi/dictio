//! Some editions pair a precise cross-reference with an unrelated first
//! meaning. Resolve those against the source article, including its labels.
use crate::{Pack, pack::Record};
use serde::Deserialize;
use serde_json::{Value, value::RawValue};

struct Match {
    path: [usize; 3],
    sense: Sense,
}

pub(super) struct FocusedForm<'a> {
    pub relation: &'a str,
    /// Only rebuild an article when the requested meaning has to move.
    pub entry: Option<Box<RawValue>>,
}

impl Pack {
    pub(super) fn preview_fields(&self, id: u32, preview: &str, form: bool) -> (String, String) {
        let (pos, gloss) = preview.split_once('\t').unwrap_or_default();
        if form && let Some((relation, found)) = self.form_sense(id, pos, gloss) {
            let sense = found.sense;
            let meaning = if sense.label.is_empty() {
                sense.gloss
            } else {
                format!("({}) {}", sense.label, sense.gloss)
            };
            return (relation.into(), meaning);
        }
        (pos.into(), gloss.into())
    }

    /// Opening a qualified form should lead to the meaning the reader saw.
    /// Move its origin, part and sense together in this copy of the page.
    /// Direct visits to the base spelling keep the edition's order.
    pub(super) fn form_article<'a>(
        &self,
        id: u32,
        source: &'a Record,
        target: &Record,
    ) -> Option<FocusedForm<'a>> {
        let (pos, gloss) = source.preview().split_once('\t')?;
        let (relation, found) = self.form_sense(id, pos, gloss)?;
        if found.path == [0; 3] && !found.sense.more {
            return Some(FocusedForm {
                relation,
                entry: None,
            });
        }
        let mut entry: Value = serde_json::from_str(target.json()).ok()?;
        let mut parent = &mut entry;
        for (field, index) in ["words", "parts", "senses"].into_iter().zip(found.path) {
            let rows = parent.get_mut(field)?.as_array_mut()?;
            rows.get_mut(..=index)?.rotate_right(1);
            // Reveal a specifically requested sense even if it is normally
            // folded. Keep the same number of initially visible meanings.
            if field == "senses" && rows[0]["more"] == true {
                rows[0].as_object_mut()?.remove("more");
                if let Some(last) = rows[1..].iter_mut().rfind(|s| s["more"] != true) {
                    last["more"] = true.into();
                }
            }
            parent = &mut rows[0];
        }
        Some(FocusedForm {
            relation,
            entry: Some(serde_json::value::to_raw_value(&entry).ok()?),
        })
    }

    /// *Résumé* opens on another meaning than *resume*, so it is worth its own
    /// row beside it. Don't volunteer slang or an insult for someone's name.
    pub(super) fn leads_elsewhere(&self, id: u32, preview: &str) -> bool {
        // The builder keeps the same labels from leading an entry.
        const ASIDE: [&str; 8] = [
            "slang",
            "vulgar",
            "slur",
            "offensive",
            "derogatory",
            "pejorative",
            "taboo",
            "ethnic",
        ];
        let (pos, gloss) = preview.split_once('\t').unwrap_or_default();
        self.form_sense(id, pos, gloss).is_some_and(|(_, found)| {
            found.path != [0; 3] && !ASIDE.iter().any(|t| found.sense.label.contains(t))
        })
    }

    // Most results never need a second record. Only check a quoted form
    // when its first sense actually points at the named base.
    fn form_sense<'a>(&self, id: u32, pos: &'a str, gloss: &str) -> Option<(&'a str, Match)> {
        if !pos.ends_with(')') || gloss.starts_with('(') {
            return None;
        }
        let (relation, quote) = quoted_sense(pos)?;
        let (_, base) = relation.split_once(" of ")?;
        let source: Entry = serde_json::from_str(self.record(id)?.json()).ok()?;
        let [(word, link)] = source.see.as_slice() else {
            return None;
        };
        let part = source.words.first()?.parts.first()?;
        let first = part.senses.first()?;
        if word != base
            || link != pos
            || first.to != base
            || !first.label.is_empty()
            || !first.gloss.trim_end_matches('.').eq_ignore_ascii_case(pos)
        {
            return None;
        }
        let target = self.spelled(base)?;
        if self.is_alias(target) {
            return None;
        }
        let entry: Entry = serde_json::from_str(self.record(target)?.json()).ok()?;
        let mut found = None;
        for (w, word) in entry.words.into_iter().enumerate() {
            for (p, candidate) in word.parts.into_iter().enumerate() {
                if candidate.pos != part.pos {
                    continue;
                }
                for (s, sense) in candidate.senses.into_iter().enumerate() {
                    if sense.to.is_empty() && matches_quote(base, quote, &sense.gloss) {
                        if found.is_some() {
                            return None;
                        }
                        found = Some(Match {
                            path: [w, p, s],
                            sense,
                        });
                    }
                }
            }
        }
        Some((relation, found?))
    }
}

// Only a complete, single quotation immediately following the base.
// Parentheses elsewhere can name exceptions or explain another word.
fn quoted_sense(pos: &str) -> Option<(&str, &str)> {
    let (relation, meaning) = if let Some(text) = pos.strip_suffix("”)") {
        text.split_once(" (“")?
    } else {
        pos.strip_suffix("\")")?.split_once(" (\"")?
    };
    if meaning.trim().is_empty() || meaning.contains(['“', '”', '"', '\r', '\n', '\t']) {
        return None;
    }
    Some((relation, meaning))
}

fn matches_quote(base: &str, quote: &str, gloss: &str) -> bool {
    if gloss.ends_with(':') || gloss.contains(['\r', '\n', '\t']) {
        return false;
    }
    // Short readings of specific, reviewed senses in the English edition.
    let opening = match (base, quote) {
        ("resume", "a summary, especially of employment history") => {
            "A summary or account of education and employment experiences and qualifications"
        }
        ("thirteener", "mountain with an elevation of at least 13,000 feet") => {
            "A mountain rising to more than 13,000 feet"
        }
        ("mare", "lunar plain") => "A large, dark plain, which may have the appearance of a sea",
        ("os", "anatomical opening") => "An opening or entrance to a passage",
        _ => {
            // Editors may punctuate the same list with commas or semicolons.
            fn text(s: &str) -> impl Iterator<Item = u8> + '_ {
                s.trim_end_matches('.').bytes().map(|b| match b {
                    b';' => b',',
                    _ => b.to_ascii_lowercase(),
                })
            }
            return text(quote).eq(text(gloss));
        }
    };
    gloss.starts_with(opening)
}

#[derive(Deserialize)]
struct Entry {
    #[serde(default)]
    see: Vec<(String, String)>,
    words: Vec<Word>,
}
#[derive(Deserialize)]
struct Word {
    parts: Vec<Part>,
}
#[derive(Deserialize)]
struct Part {
    pos: String,
    senses: Vec<Sense>,
}
#[derive(Deserialize)]
struct Sense {
    #[serde(default)]
    more: bool,
    #[serde(default)]
    label: String,
    #[serde(default)]
    to: String,
    gloss: String,
}
