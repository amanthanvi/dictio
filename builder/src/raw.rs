//! The parts of a Wiktextract record that the dictionary uses.
//!
//! `distill` writes them back out as a much smaller file. Kaikki replaces its
//! dumps in place, so that file is also what makes an edition reproducible.

use serde::{Deserialize, Serialize};

#[derive(Deserialize, Serialize)]
pub struct Raw {
    pub word: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub pos: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub etymology_number: Option<serde_json::Value>,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub etymology_text: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub forms: Vec<Form>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub sounds: Vec<Sound>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub senses: Vec<RawSense>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub synonyms: Vec<Link>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub antonyms: Vec<Link>,
}

#[derive(Deserialize, Serialize)]
pub struct Form {
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub form: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub tags: Vec<String>,
}

#[derive(Deserialize, Serialize)]
pub struct Sound {
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub ipa: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub tags: Vec<String>,
}

#[derive(Deserialize, Serialize)]
pub struct RawSense {
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub glosses: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub raw_glosses: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub tags: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub form_of: Vec<Link>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub alt_of: Vec<Link>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub examples: Vec<Example>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub synonyms: Vec<Link>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub antonyms: Vec<Link>,
}

#[derive(Deserialize, Serialize)]
pub struct Link {
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub word: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub sense: String,
    /// Labels on a related word, such as "vulgar".
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub tags: Vec<String>,
}

#[derive(Deserialize, Serialize)]
pub struct Example {
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub text: String,
    #[serde(default, rename = "type", skip_serializing_if = "String::is_empty")]
    pub kind: String,
    #[serde(default, rename = "ref", skip_serializing_if = "String::is_empty")]
    pub source: String,
}

impl Raw {
    /// Drops what the editor would ignore: quotations and sounds without IPA.
    pub fn distill(mut self) -> Raw {
        for s in &mut self.senses {
            s.examples
                .retain(|e| e.kind == "example" && e.source.is_empty());
            if s.raw_glosses == s.glosses {
                s.raw_glosses.clear();
            }
        }
        self.sounds.retain(|s| !s.ipa.is_empty());
        self
    }
}
