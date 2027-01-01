//! The Dictio dictionary engine. Both apps link this crate and draw what it returns.

mod automaton;
mod ffi;
mod form;
#[cfg(target_os = "android")]
mod jni;
pub mod pack;
pub mod search;
mod share;
pub mod text;

pub use pack::Pack;

use serde::Serialize;
use serde_json::value::RawValue;

/// Everything an entry page shows.
#[derive(Serialize)]
struct Page<'a> {
    word: &'a str,
    /// Set when the reader asked for a form such as `went`, and got `go`.
    #[serde(skip_serializing_if = "Option::is_none")]
    via: Option<Via>,
    entry: &'a RawValue,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    lookalikes: Vec<String>,
    before: Vec<String>,
    after: Vec<String>,
}

#[derive(Serialize)]
struct Via {
    word: String,
    /// Each base word, with its relation: `("go", "simple past of go")`.
    see: Vec<(String, String)>,
    /// The form also has meanings of its own, though not everyday ones.
    own: bool,
    /// Reopen this spelling to return to the meaning the reader chose.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    focused: bool,
}

#[derive(serde::Deserialize)]
struct Redirects {
    #[serde(default)]
    see: Vec<(String, String)>,
    #[serde(default)]
    words: Vec<serde::de::IgnoredAny>,
}

impl Pack {
    /// The page for an exact headword as JSON. A plain inflected form opens its
    /// base word, unless `stay` asks for the form's own page.
    pub fn page(&self, word: &str, stay: bool) -> Option<String> {
        let find = |w: &str| {
            let id = self.spelled(w)?;
            Some((id, self.record(id)?))
        };
        let (mut id, mut record) = find(word)?;
        let mut via = None;
        let mut reordered = None;
        // "colours" leads to "colour", which leads to "color".
        for _ in 0..3 {
            if stay || !self.is_alias(id) {
                break;
            }
            let mut redirects: Redirects = serde_json::from_str(record.json()).ok()?;
            let Some(next) = redirects.see.first().and_then(|(to, _)| find(to)) else {
                break;
            };
            if via.is_none() {
                let form = self.form_article(id, &record, &next.1);
                let focused = form.is_some();
                if let Some(form) = form {
                    // The exact meaning follows in the article. Keep the same
                    // short relationship the reader saw in search.
                    redirects.see.first_mut()?.1.truncate(form.relation.len());
                    reordered = form.entry;
                }
                via = Some(Via {
                    word: word.to_owned(),
                    see: redirects.see,
                    own: !redirects.words.is_empty(),
                    focused,
                });
            }
            (id, record) = next;
        }
        let (before, after) = self.neighbours(id, 3);
        let entry = match reordered.as_deref() {
            Some(entry) => entry,
            None => serde_json::from_str(record.json()).ok()?,
        };
        let lookalikes = self.lookalikes(id);
        serde_json::to_string(&Page {
            word: record.display(),
            via,
            entry,
            lookalikes,
            before,
            after,
        })
        .ok()
    }
}
