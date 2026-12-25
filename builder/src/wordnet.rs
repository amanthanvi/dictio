//! Synonym sets from Open English WordNet.

use std::{collections::HashMap, error::Error, io::Read};

use quick_xml::{Reader, events::Event};

use crate::entry::Group;

#[derive(Default)]
struct Synset {
    pos: String,
    gloss: String,
    words: Vec<String>,
    similar: Vec<String>,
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
                            quick_xml::escape::unescape(&a.value).ok().map(|t| t.into_owned())
                        })
                        .unwrap_or_default()
                };
                match e.name().as_ref() {
                    "Lemma" => word = attr("writtenForm"),
                    "Sense" => {
                        sense = attr("id");
                        let set = attr("synset");
                        synsets.entry(set.clone()).or_default().words.push(word.clone());
                        senses.insert(sense.clone(), word.clone());
                        by_word.push((word.clone(), sense.clone(), set));
                    }
                    "SenseRelation" if attr("relType") == "antonym" => {
                        antonyms.entry(sense.clone()).or_default().push(attr("target"));
                    }
                    "Synset" => {
                        synset = attr("id");
                        synsets.entry(synset.clone()).or_default().pos = match attr("partOfSpeech").as_str() {
                            "n" => "noun",
                            "v" => "verb",
                            "r" => "adverb",
                            _ => "adjective",
                        }
                        .to_owned();
                    }
                    "SynsetRelation" if attr("relType") == "similar" => {
                        let target = attr("target");
                        synsets.entry(synset.clone()).or_default().similar.push(target);
                    }
                    "Definition" => in_definition = true,
                    _ => {}
                }
            }
            Event::Text(t) if in_definition => {
                synsets.entry(synset.clone()).or_default().gloss.push_str(t.as_ref());
            }
            Event::GeneralRef(r) if in_definition => {
                let name = format!("&{};", AsRef::<str>::as_ref(r));
                let text = quick_xml::escape::unescape(&name)?.into_owned();
                synsets.entry(synset.clone()).or_default().gloss.push_str(&text);
            }
            Event::End(e) if e.name().as_ref() == "Definition" => in_definition = false,
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }

    let mut out: HashMap<String, Vec<Group>> = HashMap::new();
    for (word, sense, set) in &by_word {
        let set = &synsets[set];
        let mut similar: Vec<String> = set.words.iter().filter(|w| *w != word).cloned().collect();
        // Adjectives have few exact synonyms, and WordNet links near ones.
        for near in &set.similar {
            for w in synsets.get(near).into_iter().flat_map(|s| &s.words) {
                if similar.len() < 12 && w != word && !similar.contains(w) {
                    similar.push(w.clone());
                }
            }
        }
        let opposite: Vec<String> =
            antonyms.get(sense).into_iter().flatten().filter_map(|s| senses.get(s)).cloned().collect();
        if similar.is_empty() && opposite.is_empty() {
            continue;
        }
        out.entry(word.clone()).or_default().push(Group {
            pos: set.pos.clone(),
            gloss: set.gloss.clone(),
            similar,
            opposite,
        });
    }
    Ok(out)
}
