//! The entry JSON that both apps decode. Empty fields are left out.

use serde::Serialize;

#[derive(Serialize, Default)]
pub struct Entry {
    /// Base words this one points at, with the relation in words:
    /// `went` has `("go", "simple past of go")`.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub see: Vec<(String, String)>,
    /// The same, for a word that also has meanings of its own: *saw* is a tool,
    /// and "simple past of see".
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub also: Vec<(String, String)>,
    /// Set when every part of speech is pronounced alike.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub ipa: Vec<Ipa>,
    /// One per etymology, so that *bank* (money) and *bank* (river) stay apart.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub words: Vec<Homograph>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub thesaurus: Vec<Group>,
    /// Crude in most meanings: found when asked for, not suggested early.
    #[serde(skip)]
    pub crude: bool,
}

#[derive(Serialize, Clone, PartialEq)]
pub struct Ipa {
    #[serde(skip_serializing_if = "String::is_empty")]
    pub region: String,
    pub text: String,
}

#[derive(Serialize, Default)]
pub struct Homograph {
    #[serde(skip_serializing_if = "String::is_empty")]
    pub origin: String,
    pub parts: Vec<Part>,
}

#[derive(Serialize, Default)]
pub struct Part {
    pub pos: String,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub forms: Vec<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub ipa: Vec<Ipa>,
    pub senses: Vec<Sense>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub groups: Vec<Group>,
}

#[derive(Serialize, Default)]
pub struct Sense {
    #[serde(skip_serializing_if = "String::is_empty")]
    pub label: String,
    pub gloss: String,
    /// The word this sense points at, as in "plural of leaf".
    #[serde(skip_serializing_if = "String::is_empty")]
    pub to: String,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub examples: Vec<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub similar: Vec<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub opposite: Vec<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub sub: Vec<Sense>,
    /// Starts folded away under "more meanings".
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub more: bool,
    #[serde(skip)]
    pub standing: Standing,
}

/// How likely a reader is to want a meaning. Only used while building.
#[derive(Default, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Standing {
    #[default]
    Everyday,
    /// Current but informal, crude or local.
    Aside,
    /// Out of use, or wrong.
    Minor,
}

/// Related words for a meaning that the source describes in its own words.
#[derive(Serialize, Default)]
pub struct Group {
    #[serde(skip_serializing_if = "String::is_empty")]
    pub pos: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub gloss: String,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub similar: Vec<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub opposite: Vec<String>,
}
