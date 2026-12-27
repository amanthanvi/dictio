//! Behaviour of the engine on a small hand-made dictionary.

use dictio_core::{Pack, pack::ALIAS, pack::write, text::key};
use serde_json::Value;

fn entry(gloss: &str) -> String {
    format!(r#"{{"words":[{{"parts":[{{"pos":"noun","senses":[{{"gloss":"{gloss}"}}]}}]}}]}}"#)
}

fn redirect(to: &str, how: &str) -> String {
    format!(r#"{{"see":[["{to}","{how}"]]}}"#)
}

fn pack(block: usize) -> Pack {
    let words: &[(&str, u8, String)] = &[
        ("café", 50, entry("A coffee shop.")),
        ("can't", 90, entry("Cannot.")),
        ("cat", 80, entry("A small animal.")),
        ("catalogue", 60, entry("A list.")),
        ("cats", 75 | ALIAS, redirect("cat", "plural of cat")),
        ("color", 90, entry("Hue.")),
        ("colour", 80 | ALIAS, redirect("color", "British spelling of color")),
        ("colours", 70 | ALIAS, redirect("colour", "plural of colour")),
        ("definitely", 85, entry("Without doubt.")),
        ("dog", 90, entry("A pet.")),
        ("dog's", 12, entry("Short for dog's dinner.")),
        ("dog's dinner", 30, entry("A mess.")),
        ("english", 30, entry("Spin on a ball.")),
        ("English", 90, entry("A language.")),
        ("one", 105, entry("1.")),
        ("one's", 67, entry("Belonging to one.")),
        ("go", 110, entry("To move.")),
        ("polish", 70, entry("To shine.")),
        ("Polish", 58, entry("Of Poland.")),
        ("set", 100, entry("A collection.")),
        ("Set", 60, entry("An Egyptian god.")),
        ("take", 105, entry("To grab.")),
        ("take off", 80, entry("To leave the ground.")),
        ("well-known", 70, entry("Famous.")),
        ("went", 100 | ALIAS, r#"{"see":[["go","simple past of go"]],"words":[{"parts":[]}]}"#.into()),
        ("&", 20, entry("And.")),
    ];
    let items = words
        .iter()
        .map(|(w, rank, json)| write::Item {
            key: key(w),
            rank: *rank,
            display: w.to_string(),
            preview: format!("noun\tabout {w}"),
            json: json.clone(),
        })
        .collect();
    write(items, block)
}

fn write(mut items: Vec<write::Item>, block: usize) -> Pack {
    items.sort_by(|a, b| a.key.cmp(&b.key));
    let blocks: Vec<_> = write::blocks(&items, block)
        .into_iter()
        .map(|(first, b)| {
            let frame = zstd::bulk::compress(&b, 1).unwrap();
            (first, b.len(), frame)
        })
        .collect();
    // An offset, because Android maps the dictionary from the middle of the APK.
    let mut bytes = vec![7; 4099];
    let body = write::assemble(&items, &blocks, r#"{"edition":"test"}"#);
    bytes.extend(&body);
    let mut file = tempfile::tempfile().unwrap();
    std::io::Write::write_all(&mut file, &bytes).unwrap();
    Pack::open(&file, 4099, body.len()).unwrap()
}

fn words(p: &Pack, query: &str) -> Vec<String> {
    p.suggest(query, 10).hits.into_iter().map(|h| h.word).collect()
}

fn page(p: &Pack, word: &str, stay: bool) -> Value {
    serde_json::from_str(&p.page(word, stay).unwrap()).unwrap()
}

#[test]
fn every_record_reads_back_whatever_the_block_size() {
    for block in [1, 200, 1 << 20] {
        let p = pack(block);
        assert_eq!(p.meta(), r#"{"edition":"test"}"#);
        for id in 0..p.len() {
            let r = p.record(id).unwrap();
            assert_eq!(r.preview(), format!("noun\tabout {}", r.display()));
            assert!(r.json().starts_with('{') && r.json().ends_with('}'));
        }
        assert!(p.record(p.len()).is_none());
    }
}

#[test]
fn suggestions_put_the_exact_word_first_then_common_ones() {
    let p = pack(200);
    assert_eq!(words(&p, "cat"), ["cat", "catalogue"], "cats is left out, being a form of cat");
    assert_eq!(words(&p, "ca")[..3], ["can't", "cat", "catalogue"]);
    assert_eq!(words(&p, "cats"), ["cats"], "but it is found when asked for");
    assert_eq!(words(&p, "col"), ["color"], "colours leads to colour, which leads to color");
}

#[test]
fn prefix_ranking_preserves_ties_beyond_the_initial_bucket_capacity() {
    let words: Vec<_> = (0..320).map(|n| format!("prefix{n:03}")).collect();
    let items = words.iter().map(|word| write::Item {
        key: key(word),
        rank: 70,
        display: word.clone(),
        preview: format!("noun\tabout {word}"),
        json: entry("A word."),
    });
    let p = write(items.collect(), 500);
    for limit in [1, 40, 128, 150, 500] {
        let result = p.suggest("prefix", limit);
        let found: Vec<_> = result.hits.iter().map(|hit| &hit.word).collect();
        assert_eq!(found, words.iter().take(limit).collect::<Vec<_>>());
    }
}

#[test]
fn spelling_details_do_not_hide_a_word() {
    let p = pack(200);
    assert_eq!(words(&p, "cafe"), ["café"]);
    assert_eq!(words(&p, "cant"), ["can't"]);
    assert_eq!(words(&p, "well known"), ["well-known"]);
    assert_eq!(words(&p, " take  off "), ["take off"]);
    assert_eq!(words(&p, "&"), ["&"]);
}

#[test]
fn capitals_choose_between_spellings() {
    let p = pack(200);
    assert_eq!(words(&p, "polish"), ["polish", "Polish"]);
    assert_eq!(words(&p, "Polish"), ["Polish", "polish"]);
    assert_eq!(words(&p, "english"), ["English", "english"], "lowercase typing means the commoner word");
    assert_eq!(p.resolve("english", false).as_deref(), Some("english"), "but text keeps its capitals");
    assert_eq!(page(&p, "english", false)["word"], "english");
}

#[test]
fn missing_spellings_are_guessed_but_common_prefixes_are_literal() {
    let p = pack(200);
    let s = p.suggest("definately", 10);
    assert!(s.guess);
    assert_eq!(s.hits[0].word, "definitely");
    assert!(!p.suggest("definit", 10).guess);
    assert!(p.suggest("zzzzzzzz", 10).hits.is_empty());
}

#[test]
fn a_strong_correction_can_share_a_list_with_rare_completions() {
    let p = write([("definitely", 91), ("definitlyness", 2), ("definitive", 85), ("definite", 82)]
        .into_iter().map(|(word, rank)| write::Item {
            key: key(word), display: word.into(), rank,
            preview: format!("adjective\tabout {word}"), json: entry("A sense."),
        }).collect(), 256);
    let found = p.suggest("definitly", 2);
    assert!(found.guess);
    assert_eq!(words(&p, "definitly"), ["definitely", "definitlyness"]);
    assert!(!p.suggest("definit", 2).guess);
    assert!(!p.suggest("definitlyness", 2).guess);
    assert_eq!(p.suggest("definitly", 1).hits.len(), 1);
    assert!(p.resolve("definitly", false).is_none());
}

#[test]
#[ignore = "needs a built dictionary"]
fn search_answers_and_spelling_recovery_in_the_real_edition() {
    let p = real();
    for (query, word) in [("sycology", "psychology"), ("fonetic", "phonetic"), ("nemonik", "mnemonic"),
        ("alot of", "a lot"), ("alott", "a lot"), ("acommodatoin", "accommodation")] {
        let result = p.suggest(query, 8);
        assert!(result.guess, "{query}");
        assert_eq!(result.hits[0].word, word, "{query}");
        assert_eq!(result.hits.iter().filter(|h| h.word == word).count(), 1);
    }
    for (query, word) in [("Segway", "Segway"), ("segway", "segway"), ("saw", "saw"),
        ("break the i", "break the ice"), ("red herr", "red herring"), ("sycam", "sycamore")] {
        let result = p.suggest(query, 8);
        assert!(!result.guess, "{query}");
        assert_eq!(result.hits[0].word, word, "{query}");
    }
    for (word, relation, meaning) in [("children", "child", "adulthood"), ("dogs", "dog", "animal"),
        ("went", "go", "travel"), ("running", "run", "foot"), ("geese", "goose", "bird"),
        ("definately", "definitely", "doubt")] {
        let hit = p.suggest(word, 1).hits.pop().unwrap();
        assert_eq!(hit.word, word);
        assert!(hit.pos.contains(relation) && hit.gloss.contains(meaning), "{hit:?}");
    }
    assert!(p.suggest("leaves", 1).hits[0].gloss.contains(" or "));
    assert_eq!(p.suggest("decade", 1).hits[0].gloss, "A period of ten years.");
    assert!(p.suggest("exclamation point", 1).hits[0].gloss.contains("symbol !"));
    for (word, pair) in [("affect", "effect"), ("principle", "principal"), ("imply", "infer")] {
        assert!(p.lookalikes(p.spelled(word).unwrap()).contains(&pair.to_string()));
    }
}

#[test]
fn typo_ranking_keeps_shared_keys_and_prefers_the_same_first_letter() {
    // All are one edit from "cot". A different first letter costs 25 points.
    // "coat" and "Coat" share a key. Equal scores keep dictionary order.
    let words_and_ranks = [
        ("coat", 90), ("Coat", 83), ("cost", 90), ("cut", 69), ("cat", 85),
        ("dot", 105), ("hot", 105), ("lot", 70), ("scot", 105),
    ];
    let items = words_and_ranks.into_iter().map(|(word, rank)| write::Item {
        key: key(word),
        rank,
        display: word.to_owned(),
        preview: format!("noun\tabout {word}"),
        json: entry("A word."),
    });
    let p = write(items.collect(), 200);
    let expected = ["coat", "cost", "cat", "Coat", "dot", "hot", "scot", "cut"];
    for limit in [1, 4, 8, 40] {
        let result = p.suggest("cot", limit);
        assert!(result.guess);
        let found: Vec<_> = result.hits.iter().map(|hit| hit.word.as_str()).collect();
        assert_eq!(found, expected[..limit.min(8)]);
    }
}

#[test]
fn patterns_find_words_by_shape() {
    let p = pack(200);
    assert_eq!(words(&p, "c?t"), ["cat"]);
    assert_eq!(words(&p, "take *"), ["take off"]);
    assert_eq!(words(&p, "*ly"), ["definitely"]);
    assert_eq!(words(&p, "cat?"), ["cat"], "a question, with nothing of that shape but its plural");
    assert_eq!(words(&p, "went?")[0], "went");
}

#[test]
fn rare_words_fill_the_places_that_forms_leave() {
    let found = pack(200).suggest("*o*", 11).hits.into_iter().map(|h| h.word).collect::<Vec<_>>();
    // Twelve common words match, but colour and colours lead to color.
    let common = ["go", "one", "color", "dog", "take off", "polish", "well-known", "one's", "catalogue", "Polish"];
    assert_eq!(found[..10], common);
    assert_eq!(found[10..], ["dog's dinner"]);
}

/// A few thousand made-up words of every rarity: many share an ending, a key
/// or a beginning, and some are forms of others.
fn crowded() -> Pack {
    let mut seed = 11u32;
    let mut random = |n: usize| {
        seed ^= seed << 13;
        seed ^= seed >> 17;
        seed ^= seed << 5;
        seed as usize % n
    };
    let parts = ["a", "b", "ba", "an", "olo", "gy", "ð", "字", "s", "o", " ", "ing"];
    let mut words: Vec<String> = (0..4_000)
        .map(|_| (0..=random(5)).map(|_| parts[random(parts.len())]).collect::<String>().trim().to_owned())
        .filter(|w| !w.is_empty())
        .collect();
    words.extend(words.iter().step_by(9).map(|w| w.to_uppercase()).collect::<Vec<_>>());
    words.sort();
    words.dedup();
    let items = words.iter().enumerate().map(|(i, w)| {
        // Forms lead to a near neighbour, which most patterns find as well.
        let base = &words[i.saturating_sub(1 + random(3))];
        let form = random(2) == 0 && base != w;
        write::Item {
            key: key(w),
            rank: random(90) as u8 | if form { ALIAS } else { 0 },
            display: w.clone(),
            preview: format!("noun\tabout {w}"),
            json: if form { redirect(base, "form") } else { entry("A word.") },
        }
    });
    write(items.collect(), 500)
}

/// What a pattern should find, by looking at every word in the dictionary.
fn matches_by_hand(p: &Pack, pattern: &str, limit: usize) -> Vec<String> {
    fn fits(pattern: &[char], text: &[char]) -> bool {
        match pattern.split_first() {
            None => text.is_empty(),
            Some(('*', rest)) => (0..=text.len()).any(|n| fits(rest, &text[n..])),
            Some((p, rest)) => text.split_first().is_some_and(|(t, text)| (*p == '?' || p == t) && fits(rest, text)),
        }
    }
    let pattern: Vec<char> = pattern.chars().collect();
    let score = |id: u32| i32::from(p.ranks()[id as usize] & !ALIAS) - if p.is_alias(id) { 30 } else { 0 };
    let first = |id: u32| {
        let json: Value = serde_json::from_str(p.record(id).unwrap().json()).unwrap();
        json["see"][0][0].as_str().map(str::to_owned)
    };
    let mut ids: Vec<u32> = (0..p.len())
        .filter(|&id| fits(&pattern, &key(p.record(id).unwrap().display()).chars().collect::<Vec<_>>()))
        .collect();
    ids.sort_by_key(|&id| (-score(id), id));
    let mut found: Vec<String> = Vec::new();
    for id in ids.into_iter().take(limit * 2) {
        let (mut bases, mut next) = (Vec::new(), first(id).filter(|_| p.is_alias(id)));
        while let Some(base) = next.filter(|b| bases.len() < 3 && !bases.contains(b)) {
            next = p.spelled(&base).filter(|&id| p.is_alias(id)).and_then(first);
            bases.push(base);
        }
        if found.len() < limit && !bases.iter().any(|b| found.contains(b)) {
            found.push(p.record(id).unwrap().display().to_owned());
        }
    }
    found
}

#[test]
fn patterns_find_exactly_what_a_full_reading_would() {
    let p = crowded();
    for pattern in [
        "*ology", "*olo*", "*ing", "*s", "a*", "b*gy", "*a*b*", "?a*", "?b", "??a", "*ð", "?ð*", "*字?", "o*o", "*ologying", "*ba *",
        "an?s", "*sss*", "gy*olo", "*?ing",
    ] {
        for limit in [1, 4, 15, 40, 150, 5_000] {
            let found: Vec<String> = p.suggest(pattern, limit).hits.into_iter().map(|h| h.word).collect();
            let expected = matches_by_hand(&p, pattern, limit);
            assert!(!expected.is_empty(), "{pattern} tests nothing");
            assert_eq!(found, expected, "{pattern} up to {limit}");
        }
    }
}

#[test]
fn lookups_at_the_same_time_do_not_disturb_each_other() {
    let p = crowded();
    let queries = ["a", "b", "an", "olo", "*ing", "*gy", "s?*", "ologyx", "basn", "oo"];
    let answers = |p: &Pack| queries.map(|q| p.suggest(q, 40));
    let alone = answers(&p);
    std::thread::scope(|scope| {
        for _ in 0..8 {
            scope.spawn(|| (0..5).for_each(|_| assert_eq!(answers(&p), alone)));
        }
    });
}

#[test]
fn odd_queries_are_harmless() {
    let p = pack(200);
    for q in ["", " ", "*", "?", "\0", "é", "🙂", &"𐌰".repeat(80), &"字".repeat(80), &"a".repeat(5000), &"*a".repeat(200)] {
        p.suggest(q, 10);
        p.resolve(q, true);
        p.page(q, false);
    }
    assert!(p.suggest("cat", 0).hits.is_empty());
}

/// Release builds abort on a panic, so no text from the outside may cause one.
fn hammer(p: &Pack, rounds: u32) {
    let pieces = [
        "a", "e", "ca", "run", "Z", "é", "e\u{301}", "ß", "İ", "字", "𐌰", "🙂", "*", "?", "'", "’", "-", ".", " ", "\n", "\0", "\u{200d}",
        "\u{ad}", "9", "'s", "http://", "“",
    ];
    let mut seed = 7u32;
    let mut random = |n: usize| {
        seed ^= seed << 13;
        seed ^= seed >> 17;
        seed ^= seed << 5;
        seed as usize % n
    };
    for _ in 0..rounds {
        let length = [3, 12, 90][random(3)];
        let text: String = (0..random(length)).map(|_| pieces[random(pieces.len())]).collect();
        for hit in p.suggest(&text, 5).hits {
            assert!(p.page(&hit.word, false).is_some(), "{} does not open", hit.word);
        }
        p.resolve(&text, true);
        p.resolve(&text, false);
        p.page(&text, true);
        p.rows(text.lines());
    }
}

#[test]
fn random_text_never_panics() {
    hammer(&pack(200), 6_000);
}

/// `DICTIO_PACK=build/en.dictio cargo test --release -- --ignored`
#[test]
#[ignore = "needs a built dictionary"]
fn random_text_never_panics_on_the_real_dictionary() {
    hammer(&real(), 1_500);
}

fn real() -> Pack {
    let path = std::env::var("DICTIO_PACK").expect("DICTIO_PACK");
    let file = std::fs::File::open(path).unwrap();
    Pack::open(&file, 0, file.metadata().unwrap().len() as usize).unwrap()
}

/// Reads the whole dictionary: every page opens and has something to show, and
/// every form leads to a real word.
#[test]
#[ignore = "needs a built dictionary"]
fn every_entry_of_the_real_dictionary_opens() {
    use rayon::prelude::*;
    let p = real();
    let faults: Vec<String> = (0..p.len())
        .into_par_iter()
        .filter_map(|id| {
            let record = p.record(id).unwrap();
            let word = record.display();
            let entry: Value = serde_json::from_str(record.json()).unwrap();
            let blank = |v: &Value| v.as_array().is_none_or(|a| a.is_empty());
            let links = entry["see"].as_array().into_iter().chain(entry["also"].as_array()).flatten();
            let dangling = links.map(|l| l[0].as_str().unwrap()).find(|to| p.spelled(to).is_none());
            let shown = entry["words"].as_array().is_some_and(|w| {
                w.iter().all(|h| {
                    h["parts"].as_array().unwrap().iter().all(|part| {
                        part["senses"].as_array().unwrap().iter().any(|s| s["more"].is_null())
                    })
                })
            });
            match () {
                _ if p.spelled(word).is_none() => Some(format!("{word}: not found by its own spelling")),
                _ if dangling.is_some() => Some(format!("{word}: leads to {dangling:?}, which is missing")),
                _ if record.preview().trim().is_empty() => Some(format!("{word}: blank in lists")),
                _ if blank(&entry["see"]) && !shown => Some(format!("{word}: a part of speech with nothing shown")),
                _ if p.is_alias(id) == blank(&entry["see"]) => Some(format!("{word}: wrongly marked as a form")),
                _ => None,
            }
        })
        .collect();
    assert!(faults.is_empty(), "{} faults, such as {:#?}", faults.len(), &faults[..faults.len().min(30)]);
}

#[test]
fn a_form_opens_its_base_word_and_says_so() {
    let p = pack(200);
    let went = page(&p, "went", false);
    assert_eq!(went["word"], "go");
    assert_eq!(went["via"]["word"], "went");
    assert_eq!(went["via"]["see"][0][1], "simple past of go");
    assert_eq!(went["via"]["own"], true);

    let colours = page(&p, "colours", false);
    assert_eq!(colours["word"], "color", "through colour");
    assert_eq!(colours["via"]["word"], "colours");
    assert_eq!(colours["via"]["own"], false);

    assert_eq!(page(&p, "went", true)["word"], "went");
    assert!(page(&p, "cat", false).get("via").is_none());
    assert!(p.page("CAT", false).is_none(), "pages are asked for by exact spelling");
}

#[test]
fn selected_text_finds_its_word() {
    let p = pack(200);
    let find = |t: &str, start: bool| p.resolve(t, start);
    assert_eq!(find("“cat,”", false).as_deref(), Some("cat"));
    assert_eq!(find("cat's", false).as_deref(), Some("cat"));
    assert_eq!(find("dog's", false).as_deref(), Some("dog"));
    assert_eq!(find("one's", false).as_deref(), Some("one's"));
    assert_eq!(find("can't", false).as_deref(), Some("can't"));
    assert_eq!(find("take\n off", false).as_deref(), Some("take off"));
    assert_eq!(find("CAN’T", false).as_deref(), Some("can't"));
    assert_eq!(find("Set", false).as_deref(), Some("Set"));
    assert_eq!(find("Set", true).as_deref(), Some("set"));
    assert_eq!(find("English", true).as_deref(), Some("English"), "nobody means the billiards term");
    assert_eq!(find("Take Off", true).as_deref(), Some("take off"));
    assert_eq!(find("Polish", true).as_deref(), Some("polish"));
    assert_eq!(find("cat-like", false).as_deref(), Some("cat"));
    assert_eq!(find("https://example.com/cat", false), None);
    assert_eq!(find(&"word ".repeat(100), false), None);
}

#[test]
fn saved_words_are_matched_by_exact_spelling() {
    let p = pack(200);
    let rows: Vec<String> = p.rows("Polish\ngone from this edition\ncat\nCAT".lines()).into_iter().map(|h| h.word).collect();
    assert_eq!(rows, ["Polish", "cat"]);
}

#[test]
fn a_page_names_words_that_look_the_same() {
    let p = pack(200);
    assert_eq!(page(&p, "polish", false)["lookalikes"], serde_json::json!(["Polish"]));
    assert_eq!(page(&p, "Set", false)["lookalikes"], serde_json::json!(["set"]));
    assert!(page(&p, "cat", false).get("lookalikes").is_none());
}

#[test]
fn neighbours_are_the_alphabetical_ones() {
    let p = pack(200);
    let cat = page(&p, "cat", false);
    assert_eq!(cat["before"], serde_json::json!(["café", "can't"]));
    assert_eq!(cat["after"], serde_json::json!(["catalogue", "color", "definitely"]));
}

#[test]
fn damaged_files_are_refused() {
    use std::io::Write;
    for bytes in [vec![0u8; 500], b"DICTIO01".to_vec(), [b"DICTIO01".to_vec(), vec![0xFF; 200]].concat()] {
        let mut f = tempfile::tempfile().unwrap();
        f.write_all(&bytes).unwrap();
        assert!(Pack::open(&f, 0, bytes.len()).is_err());
    }
}

#[test]
fn record_cache_eviction_keeps_records_exact() {
    let p = crowded();
    let saved: Vec<(u32, String, String, String)> = (0..p.len())
        .map(|id| {
            let r = p.record(id).unwrap();
            (id, r.display().into(), r.preview().into(), r.json().into())
        })
        .collect();
    assert!(saved.len() > 2_048, "enough records to turn the cache over");
    for (id, display, preview, json) in &saved {
        let r = p.record(*id).unwrap();
        assert_eq!((r.display(), r.preview(), r.json()), (display.as_str(), preview.as_str(), json.as_str()));
    }
}
