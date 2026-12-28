//! Synonym sets from Open English WordNet.

use std::{
    collections::{HashMap, HashSet},
    error::Error,
    io::Read,
};

use quick_xml::{Reader, events::Event};

use crate::entry::Group;

#[derive(Default)]
struct Synset {
    pos: String,
    gloss: String,
    words: Vec<String>,
    similar: Vec<String>,
}

fn norm_term(text: &str) -> String {
    text.trim()
        .replace('_', " ")
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .to_lowercase()
}

fn tidy_gloss(text: &str) -> String {
    text.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// Synonym groups for each word, most frequent sense first as WordNet orders them.
pub fn load(xml: impl Read) -> Result<HashMap<String, Vec<Group>>, Box<dyn Error + Send + Sync>> {
    let mut reader = Reader::from_reader(std::io::BufReader::new(xml));
    let mut buf = Vec::new();

    let mut word = String::new();
    let mut sense = String::new();
    let mut synset = String::new();
    let mut in_definition = false;

    let mut synsets: HashMap<String, Synset> = HashMap::new();
    let mut senses: HashMap<String, String> = HashMap::new(); // sense id -> word
    let mut by_word: Vec<(String, String, String)> = Vec::new(); // word, sense id, synset id
    let mut antonyms: HashMap<String, Vec<String>> = HashMap::new(); // sense id -> sense ids

    loop {
        let event = reader.read_event_into(&mut buf)?;
        match &event {
            Event::Start(e) | Event::Empty(e) => {
                let attr = |name: &str| -> String {
                    e.attributes()
                        .flatten()
                        .find(|a| a.key.as_ref() == name)
                        .and_then(|a| {
                            quick_xml::escape::unescape(&a.value)
                                .ok()
                                .map(|t| t.into_owned())
                        })
                        .unwrap_or_default()
                };
                match e.name().as_ref() {
                    "Lemma" => word = attr("writtenForm"),
                    "Sense" => {
                        sense = attr("id");
                        let set = attr("synset");
                        synsets
                            .entry(set.clone())
                            .or_default()
                            .words
                            .push(word.clone());
                        senses.insert(sense.clone(), word.clone());
                        by_word.push((word.clone(), sense.clone(), set));
                    }
                    "SenseRelation" if attr("relType") == "antonym" => {
                        antonyms
                            .entry(sense.clone())
                            .or_default()
                            .push(attr("target"));
                    }
                    "Synset" => {
                        synset = attr("id");
                        synsets.entry(synset.clone()).or_default().pos =
                            match attr("partOfSpeech").as_str() {
                                "n" => "noun",
                                "v" => "verb",
                                "r" => "adverb",
                                _ => "adjective",
                            }
                            .to_owned();
                    }
                    "SynsetRelation" if attr("relType") == "similar" => {
                        let target = attr("target");
                        synsets
                            .entry(synset.clone())
                            .or_default()
                            .similar
                            .push(target);
                    }
                    "Definition" => in_definition = true,
                    _ => {}
                }
            }
            Event::Text(t) if in_definition => {
                synsets
                    .entry(synset.clone())
                    .or_default()
                    .gloss
                    .push_str(t.as_ref());
            }
            Event::GeneralRef(r) if in_definition => {
                let name = format!("&{};", AsRef::<str>::as_ref(r));
                let text = quick_xml::escape::unescape(&name)?.into_owned();
                synsets
                    .entry(synset.clone())
                    .or_default()
                    .gloss
                    .push_str(&text);
            }
            Event::End(e) if e.name().as_ref() == "Definition" => in_definition = false,
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }

    let mut out: HashMap<String, Vec<Group>> = HashMap::new();
    for (word, sense, set) in &by_word {
        let head = norm_term(word);
        let set = &synsets[set];
        let mut seen_sim = HashSet::new();
        seen_sim.insert(head.clone());
        let mut similar = Vec::new();
        for w in &set.words {
            let trimmed = w.trim();
            if !trimmed.is_empty() && seen_sim.insert(norm_term(trimmed)) {
                similar.push(trimmed.to_owned());
            }
        }
        // Adjectives have few exact synonyms, and WordNet links near ones.
        for near in &set.similar {
            for w in synsets.get(near).into_iter().flat_map(|s| &s.words) {
                let trimmed = w.trim();
                if similar.len() < 12 && !trimmed.is_empty() && seen_sim.insert(norm_term(trimmed))
                {
                    similar.push(trimmed.to_owned());
                }
            }
        }
        let mut seen_opp = HashSet::new();
        seen_opp.insert(head);
        let mut opposite = Vec::new();
        for w in antonyms
            .get(sense)
            .into_iter()
            .flatten()
            .filter_map(|s| senses.get(s))
        {
            let trimmed = w.trim();
            if !trimmed.is_empty() && seen_opp.insert(norm_term(trimmed)) {
                opposite.push(trimmed.to_owned());
            }
        }
        if similar.is_empty() && opposite.is_empty() {
            continue;
        }
        out.entry(word.clone()).or_default().push(Group {
            pos: set.pos.clone(),
            gloss: tidy_gloss(&set.gloss),
            similar,
            opposite,
        });
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn load_dedups_case_insensitively_and_excludes_headword() {
        let xml = r#"
        <LexicalResource>
          <Lexicon>
            <LexicalEntry id="e1">
              <Lemma writtenForm="Calm" partOfSpeech="a"/>
              <Sense id="s1" synset="syn1">
                <SenseRelation relType="antonym" target="s1"/>
                <SenseRelation relType="antonym" target="s4"/>
                <SenseRelation relType="antonym" target="s5"/>
              </Sense>
            </LexicalEntry>
            <LexicalEntry id="e2">
              <Lemma writtenForm="calm" partOfSpeech="a"/>
              <Sense id="s2" synset="syn1"/>
            </LexicalEntry>
            <LexicalEntry id="e3">
              <Lemma writtenForm="Placid" partOfSpeech="a"/>
              <Sense id="s3" synset="syn1"/>
            </LexicalEntry>
            <LexicalEntry id="e4">
              <Lemma writtenForm="placid" partOfSpeech="a"/>
              <Sense id="s3b" synset="syn2"/>
            </LexicalEntry>
            <LexicalEntry id="e5">
              <Lemma writtenForm="still" partOfSpeech="a"/>
              <Sense id="s3c" synset="syn2"/>
            </LexicalEntry>
            <LexicalEntry id="e6">
              <Lemma writtenForm="Loud" partOfSpeech="a"/>
              <Sense id="s4" synset="syn3"/>
            </LexicalEntry>
            <LexicalEntry id="e7">
              <Lemma writtenForm="loud" partOfSpeech="a"/>
              <Sense id="s5" synset="syn3"/>
            </LexicalEntry>
            <Synset id="syn1" partOfSpeech="a">
              <Definition>  calm   and   peaceful  </Definition>
              <SynsetRelation relType="similar" target="syn2"/>
            </Synset>
            <Synset id="syn2" partOfSpeech="a">
              <Definition>quiet</Definition>
            </Synset>
            <Synset id="syn3" partOfSpeech="a">
              <Definition>noisy</Definition>
            </Synset>
          </Lexicon>
        </LexicalResource>
        "#;
        let groups = load(xml.as_bytes()).unwrap();
        let calm = &groups["Calm"];
        assert_eq!(calm.len(), 1);
        assert_eq!(calm[0].pos, "adjective");
        assert_eq!(calm[0].gloss, "calm and peaceful");
        assert_eq!(calm[0].similar, vec!["Placid", "still"]);
        assert_eq!(calm[0].opposite, vec!["Loud"]);
        assert!(
            !groups.contains_key("still")
                || groups["still"].iter().all(|g| g.similar == vec!["placid"])
        );
    }

    #[test]
    fn load_unescapes_entities_and_omits_empty_groups() {
        let xml = r#"
        <LexicalResource>
          <Lexicon>
            <LexicalEntry id="e1">
              <Lemma writtenForm="solo" partOfSpeech="n"/>
              <Sense id="s1" synset="syn1"/>
            </LexicalEntry>
            <LexicalEntry id="e2">
              <Lemma writtenForm="rock &amp; roll" partOfSpeech="n"/>
              <Sense id="s2" synset="syn2"/>
            </LexicalEntry>
            <LexicalEntry id="e3">
              <Lemma writtenForm="rhythm &amp; blues" partOfSpeech="n"/>
              <Sense id="s3" synset="syn2"/>
            </LexicalEntry>
            <Synset id="syn1" partOfSpeech="n">
              <Definition>alone</Definition>
            </Synset>
            <Synset id="syn2" partOfSpeech="n">
              <Definition>music &amp; style</Definition>
            </Synset>
          </Lexicon>
        </LexicalResource>
        "#;
        let groups = load(xml.as_bytes()).unwrap();
        assert!(!groups.contains_key("solo"));
        let rr = &groups["rock & roll"];
        assert_eq!(rr[0].gloss, "music & style");
        assert_eq!(rr[0].similar, vec!["rhythm & blues"]);
    }
}
