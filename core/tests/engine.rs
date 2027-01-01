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
        (
            "colour",
            80 | ALIAS,
            redirect("color", "British spelling of color"),
        ),
        (
            "colours",
            70 | ALIAS,
            redirect("colour", "plural of colour"),
        ),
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
        (
            "went",
            100 | ALIAS,
            r#"{"see":[["go","simple past of go"]],"words":[{"parts":[]}]}"#.into(),
        ),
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

fn write(items: Vec<write::Item>, block: usize) -> Pack {
    open_bytes(&write_bytes(items, block))
}

fn write_bytes(mut items: Vec<write::Item>, block: usize) -> Vec<u8> {
    items.sort_by(|a, b| a.key.cmp(&b.key));
    let blocks: Vec<_> = write::blocks(&items, block)
        .into_iter()
        .map(|(first, b)| {
            let frame = zstd::bulk::compress(&b, 1).unwrap();
            (first, b.len(), frame)
        })
        .collect();
    write::assemble(&items, &blocks, r#"{"edition":"test"}"#)
}

fn open_bytes(body: &[u8]) -> Pack {
    // An offset, because Android maps the dictionary from the middle of the APK.
    let mut bytes = vec![7; 4099];
    bytes.extend(body);
    let mut file = tempfile::tempfile().unwrap();
    std::io::Write::write_all(&mut file, &bytes).unwrap();
    Pack::open(&file, 4099, body.len()).unwrap()
}

fn words(p: &Pack, query: &str) -> Vec<String> {
    p.suggest(query, 10)
        .hits
        .into_iter()
        .map(|h| h.word)
        .collect()
}

fn page(p: &Pack, word: &str, stay: bool) -> Value {
    serde_json::from_str(&p.page(word, stay).unwrap()).unwrap()
}

#[test]
fn block_boundaries_count_bytes_and_offsets_start_after_the_table() {
    let item = |word: &str| write::Item {
        display: word.to_owned(),
        key: key(word),
        preview: String::new(),
        json: "{}".into(),
        rank: 0,
    };
    let items = [item("a"), item("é"), item("longer")];
    let blocks = write::plan_blocks(&items, 11);
    assert_eq!(blocks.len(), 2);
    assert_eq!(blocks[0].first, 0);
    assert_eq!(
        blocks[0].encode(),
        b"\0\0\0\0\x05\0\0\0\x0b\0\0\0a\0\0{}\xc3\xa9\0\0{}"
    );
    assert_eq!(blocks[1].first, 2);
    assert_eq!(blocks[1].encode(), b"\0\0\0\0\x0a\0\0\0longer\0\0{}");
    assert_eq!(write::plan_blocks(&items, 1).len(), 3);
    assert!(write::plan_blocks(&[], 11).is_empty());

    let mut with_preview = item("a");
    with_preview.preview = "é".into();
    let pair = [with_preview, item("b")];
    let encoded = write::plan_blocks(&pair, 8)[0].encode();
    assert_eq!(
        encoded,
        b"\0\0\0\0\x07\0\0\0\x0c\0\0\0a\0\xc3\xa9\0{}b\0\0{}"
    );
    assert_eq!(write::blocks(&pair, 8), vec![(0, encoded)]);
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
    assert_eq!(
        words(&p, "cat"),
        ["cat", "catalogue"],
        "cats is left out, being a form of cat"
    );
    assert_eq!(words(&p, "ca")[..3], ["can't", "cat", "catalogue"]);
    assert_eq!(
        words(&p, "cats"),
        ["cats"],
        "but it is found when asked for"
    );
    assert_eq!(
        words(&p, "col"),
        ["color"],
        "colours leads to colour, which leads to color"
    );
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
    assert_eq!(
        words(&p, "english"),
        ["English", "english"],
        "lowercase typing means the commoner word"
    );
    assert_eq!(
        p.resolve("english", false).as_deref(),
        Some("english"),
        "but text keeps its capitals"
    );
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
    let p = write(
        [
            ("definitely", 91),
            ("definitlyness", 2),
            ("definitive", 85),
            ("definite", 82),
        ]
        .into_iter()
        .map(|(word, rank)| write::Item {
            key: key(word),
            display: word.into(),
            rank,
            preview: format!("adjective\tabout {word}"),
            json: entry("A sense."),
        })
        .collect(),
        256,
    );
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
    for (query, word) in [
        ("sycology", "psychology"),
        ("fonetic", "phonetic"),
        ("nemonik", "mnemonic"),
        ("alot of", "a lot"),
        ("alott", "a lot"),
        ("acommodatoin", "accommodation"),
    ] {
        let result = p.suggest(query, 8);
        assert!(result.guess, "{query}");
        assert_eq!(result.hits[0].word, word, "{query}");
        assert_eq!(result.hits.iter().filter(|h| h.word == word).count(), 1);
    }
    for (query, word) in [
        ("Segway", "Segway"),
        ("segway", "segway"),
        ("saw", "saw"),
        ("break the i", "break the ice"),
        ("red herr", "red herring"),
        ("sycam", "sycamore"),
    ] {
        let result = p.suggest(query, 8);
        assert!(!result.guess, "{query}");
        assert_eq!(result.hits[0].word, word, "{query}");
    }
    for (word, relation, meaning) in [
        ("children", "child", "adulthood"),
        ("dogs", "dog", "animal"),
        ("went", "go", "travel"),
        ("running", "run", "foot"),
        ("geese", "goose", "bird"),
        ("definately", "definitely", "doubt"),
        ("résumé", "resume", "employment"),
        ("13er", "thirteener", "mountain"),
        ("bemeant", "bemean", "obsolete"),
        ("maria", "mare", "planetology"),
        ("ora", "os", "opening"),
    ] {
        let hit = p.suggest(word, 1).hits.pop().unwrap();
        assert_eq!(hit.word, word);
        assert!(
            hit.pos.contains(relation) && hit.gloss.contains(meaning),
            "{hit:?}"
        );
        if matches!(word, "résumé" | "13er" | "bemeant" | "maria" | "ora") {
            let opened = page(&p, word, false);
            assert_eq!(opened["via"]["focused"], true, "{word}");
            assert_eq!(opened["via"]["see"][0][1], hit.pos, "{word}");
            let first = &opened["entry"]["words"][0]["parts"][0]["senses"][0];
            assert!(first["more"] != true, "hidden opening sense for {word}");
            assert!(
                hit.gloss.ends_with(first["gloss"].as_str().unwrap()),
                "{word}"
            );
            if let Some(label) = first["label"].as_str() {
                assert!(hit.gloss.starts_with(&format!("({label}) ")), "{word}");
            }
        }
    }
    assert!(p.suggest("leaves", 1).hits[0].gloss.contains(" or "));
    assert_eq!(
        p.suggest("decade", 1).hits[0].gloss,
        "A period of ten years."
    );
    assert!(
        p.suggest("exclamation point", 1).hits[0]
            .gloss
            .contains("symbol !")
    );
    for (word, pair) in [
        ("affect", "effect"),
        ("principle", "principal"),
        ("imply", "infer"),
    ] {
        assert!(
            p.lookalikes(p.spelled(word).unwrap())
                .contains(&pair.to_string())
        );
    }
}

#[test]
fn prefix_bounds_and_rank_pruning_match_a_complete_sort() {
    let mut items = Vec::new();
    for i in 0..3000u32 {
        let display = format!("{}{:04}", if i % 2 == 0 { "car" } else { "carry" }, i);
        let score = ((i * 73) % 128) as u8 | if i % 5 == 0 { ALIAS } else { 0 };
        items.push(write::Item {
            key: key(&display),
            rank: score,
            display,
            preview: "noun\tAn item.".into(),
            json: entry("An item."),
        });
    }
    for word in ["car", "Car", "CAR", "cár", "Z", "λ", "蛋"] {
        items.push(write::Item {
            key: key(word),
            rank: 51,
            display: word.to_owned(),
            preview: "noun\tA spelling.".into(),
            json: entry("A spelling."),
        });
    }
    let p = write(items, 4096);
    let keys: Vec<_> = (0..p.len())
        .map(|i| key(p.record(i).unwrap().display()))
        .collect();
    for prefix in [
        "", "a", "c", "ca", "car", "car1", "carr", "carry", "d", "z", "zz", "λ", "蛋", "龍",
    ] {
        let start = keys.partition_point(|k| k.as_str() < prefix);
        let count = keys[start..]
            .iter()
            .take_while(|k| k.starts_with(prefix))
            .count();
        assert_eq!(
            p.prefix(prefix),
            start as u32..(start + count) as u32,
            "{prefix}"
        );
    }
    for prefix in ["c", "car", "car1", "carry", "car"] {
        let skip = (prefix == "car").then(|| p.spelled("car").unwrap());
        let mut all = p
            .prefix(prefix)
            .filter(|&id| Some(id) != skip)
            .collect::<Vec<_>>();
        all.sort_by_key(|&id| {
            let rank = i32::from(p.ranks()[id as usize] & !ALIAS);
            let score = if keys[id as usize] == prefix {
                rank + 20
            } else if p.is_alias(id) {
                rank - 30
            } else {
                rank
            };
            (-score, id)
        });
        let expected = skip
            .into_iter()
            .chain(all)
            .map(|id| p.record(id).unwrap().display().to_owned())
            .collect::<Vec<_>>();
        for limit in [1, 8, 40, 150, 1000, 5000] {
            let actual: Vec<_> = p
                .suggest(prefix, limit)
                .hits
                .into_iter()
                .map(|h| h.word)
                .collect();
            assert_eq!(
                actual,
                expected[..limit.min(expected.len())],
                "{prefix} {limit}"
            );
        }
    }
}

#[test]
fn a_qualified_form_shows_the_same_sense_in_search_and_both_shelf_paths() {
    let cases = [
        (
            "résumé",
            "alternative spelling of resume (“a summary”)",
            "To start again.",
        ),
        (
            "bemeant",
            "simple past of bemean (\"to mean, signify\")",
            "To demean.",
        ),
        ("already", "form of base (“one”)", "Other meaning."),
        ("folded", "form of hidden (“first”)", "Other meaning."),
        ("excluded", "form of base (except “one”)", "Other meaning."),
        (
            "nested",
            "plural of base: see also word (“one”)",
            "Other meaning.",
        ),
        (
            "multiple",
            "form of base (“one” or “two”)",
            "Other meaning.",
        ),
        ("warning", "form of base (“one”)", "(offensive) A warning."),
        ("labelled", "form of base (“one”)", "A warning."),
        ("earlier", "form of base (“one”)", "Earlier sense."),
        ("links", "form of base (“one”)", "Multiple targets."),
        ("duplicate", "form of base (“two”)", "Two alternatives."),
        (
            "different",
            "form of base (“three”)",
            "Wrong part of speech.",
        ),
        ("unverified", "form of base (“four”)", "No matching sense."),
        ("empty", "form of base (“”)", "Other meaning."),
        ("ambiguous", "", "form of base (“one”) or spelling of other"),
        ("plain", "noun", "A gloss with quotes (“inside”)."),
    ];
    let mut items: Vec<_> = cases
        .iter()
        .map(|&(word, relation, gloss)| {
            let (base, pos) = match word {
                "résumé" => ("resume", "noun"),
                "bemeant" => ("bemean", "verb"),
                "folded" => ("hidden", "noun"),
                _ => ("base", "noun"),
            };
            let label = if word == "labelled" { "dated" } else { "" };
            let mut see = vec![(base, relation)];
            if word == "links" {
                see.push(("resume", "form of resume"));
            }
            let first = if word == "earlier" { gloss } else { relation };
            let sense = serde_json::json!({"to":base,"gloss":first,"label":label});
            write::Item {
                key: key(word),
                display: word.into(),
                // Alias ranks 94, 95 and 96 straddle the summary index cutoff.
                rank: match word {
                    "plain" => 70,
                    "excluded" => 94 | ALIAS,
                    "résumé" => 95 | ALIAS,
                    "bemeant" => 96 | ALIAS,
                    _ => 70 | ALIAS,
                },
                preview: format!("{relation}\t{gloss}"),
                json: serde_json::json!({
                    "see":see, "words":[{"parts":[{"pos":pos,"senses":[sense]}]}]
                })
                .to_string(),
            }
        })
        .collect();
    for (word, parts) in [
        (
            "resume",
            serde_json::json!([
            {"pos":"verb","senses":[{"gloss":"To start again."}]},
            {"pos":"noun","senses":[{"gloss":"A summary."}]}]),
        ),
        (
            "bemean",
            serde_json::json!([{"pos":"verb","senses":[
                {"gloss":"To demean."},
                {"label":"obsolete","gloss":"To mean; signify.","more":true,"examples":["A use."]}
            ]}]),
        ),
        (
            "hidden",
            serde_json::json!([{"pos":"noun","senses":[
                {"gloss":"First.","more":true},
                {"gloss":"Second."}
            ]}]),
        ),
        (
            "base",
            serde_json::json!([
            {"pos":"noun","senses":[{"gloss":"One."},{"gloss":"Two."},{"gloss":"Two.","label":"rare"}]},
            {"pos":"verb","senses":[{"gloss":"Three."}]}]),
        ),
    ] {
        items.push(write::Item {
            key: key(word),
            display: word.into(),
            rank: 60,
            preview: "noun\tOriginal.".into(),
            json: serde_json::json!({"words":[{"parts":parts}]}).to_string(),
        });
    }
    let mut bytes = write_bytes(items, 128);
    let p = open_bytes(&bytes);
    bytes.extend(p.mobile_index().unwrap());
    // Try both spellings of the same key, exact misses and repeated forms.
    // Start with fresh caches for each batch, then reuse them.
    let mixed = [
        "résumé", "resume", "bemeant", "resumé", "excluded", "Résumé", "résumé",
    ];
    for count in [7, 8, 24, 40, 64, 65, 512, 513, 540] {
        let app = open_bytes(&bytes);
        let keys = mixed.into_iter().cycle().take(count);
        let expected = p.rows(keys.clone());
        assert_eq!(app.rows(keys.clone()), expected);
        assert_eq!(app.rows(keys), expected);
        for word in ["résumé", "resume", "bemeant"] {
            for stay in [false, true] {
                assert_eq!(app.page(word, stay), p.page(word, stay));
            }
        }
    }
    let small = p.rows(cases.iter().map(|r| r.0));
    let bulk = p.rows(cases.iter().map(|r| r.0).cycle().take(540));
    assert_eq!(bulk.len(), 540);
    assert!(small.iter().cycle().take(540).eq(&bulk));
    for (n, &(word, relation, gloss)) in cases.iter().enumerate() {
        let hit = &small[n];
        assert_eq!(hit, &p.suggest(word, 1).hits[0]);
        let expected = match word {
            "résumé" => ("alternative spelling of resume", "A summary."),
            "bemeant" => ("simple past of bemean", "(obsolete) To mean; signify."),
            "already" => ("form of base", "One."),
            "folded" => ("form of hidden", "First."),
            _ => (relation, gloss),
        };
        assert_eq!((hit.pos.as_str(), hit.gloss.as_str()), expected);
        assert_eq!(hit.form, word != "plain");
        let opened = page(&p, word, false);
        if matches!(word, "résumé" | "bemeant" | "already" | "folded") {
            assert_eq!(opened["via"]["focused"], true);
            assert_eq!(opened["via"]["word"], word);
            assert_eq!(opened["via"]["see"][0][1], hit.pos);
            let first = &opened["entry"]["words"][0]["parts"][0]["senses"][0];
            assert_ne!(first["more"], true, "{word}");
        } else {
            assert!(opened["via"].get("focused").is_none(), "{word}");
        }
    }
    let opened = page(&p, "résumé", false);
    assert_eq!(opened["word"], "resume");
    assert_eq!(opened["via"]["word"], "résumé");
    let parts = &opened["entry"]["words"][0]["parts"];
    assert_eq!(parts[0]["pos"], "noun");
    assert_eq!(parts[1]["pos"], "verb");
    let direct = page(&p, "resume", false);
    assert!(direct.get("via").is_none());
    assert_eq!(direct["entry"]["words"][0]["parts"][0]["pos"], "verb");
    let meaning = page(&p, "bemeant", false);
    let senses = &meaning["entry"]["words"][0]["parts"][0]["senses"];
    assert_eq!(senses[0]["label"], "obsolete");
    assert_eq!(senses[0]["examples"][0], "A use.");
    assert!(senses[0].get("more").is_none());
    assert_eq!(senses[1]["gloss"], "To demean.");
    assert_eq!(senses[1]["more"], true);
    for (word, _, _) in cases.iter().skip(2) {
        if *word == "folded" {
            let opened = page(&p, word, false);
            let senses = &opened["entry"]["words"][0]["parts"][0]["senses"];
            assert_eq!(senses[0]["gloss"], "First.");
            assert_eq!(senses[1]["more"], true);
        } else if *word != "plain" {
            assert_eq!(
                page(&p, word, false)["entry"],
                page(&p, "base", false)["entry"]
            );
        }
    }
    let own = page(&p, "résumé", true);
    assert_eq!(own["word"], "résumé");
    assert!(own.get("via").is_none());
    assert_eq!(
        own["entry"]["see"][0][1],
        "alternative spelling of resume (“a summary”)"
    );
}

#[test]
fn a_spelling_with_its_own_meaning_is_listed_beside_its_base() {
    let form = |word: &str, base: &str, quote: &str, rank: u8| {
        let relation = format!("form of {base} (“{quote}”)");
        write::Item {
            key: key(word),
            display: word.into(),
            rank: rank | ALIAS,
            preview: format!("{relation}\tOriginal."),
            json: serde_json::json!({"see":[[base, relation]],"words":[{"parts":[
                {"pos":"noun","senses":[{"to":base,"gloss":relation}]}]}]})
            .to_string(),
        }
    };
    let base = |word: &str, senses: Value| write::Item {
        key: key(word),
        display: word.into(),
        rank: 60,
        preview: "noun\tOriginal.".into(),
        json: serde_json::json!({"words":[{"parts":[{"pos":"noun","senses":senses}]}]}).to_string(),
    };
    let mut items = vec![
        base(
            "resume",
            serde_json::json!([{"gloss":"A start."},{"gloss":"A summary."}]),
        ),
        form("résumé", "resume", "a summary", 30),
        form("resumé", "resume", "a start", 90),
        base(
            "White Russian",
            serde_json::json!([{"gloss":"A person."},{"gloss":"A cocktail."}]),
        ),
        form("white russian", "White Russian", "a cocktail", 1),
        base(
            "Term",
            serde_json::json!([{"gloss":"A name."},{"gloss":"An insult.","label":"archaic, offensive"}]),
        ),
        form("term", "Term", "an insult", 50),
        base(
            "Name",
            serde_json::json!([{"gloss":"A surname."},{"gloss":"A joke.","label":"UK, slang"}]),
        ),
        form("name", "Name", "a joke", 50),
    ];
    for n in 0..30 {
        for stem in ["resumed", "white russians"] {
            items.push(write::Item {
                key: key(&format!("{stem} {n}")),
                display: format!("{stem} {n}"),
                rank: 55,
                preview: "noun\tAnother.".into(),
                json: entry("Another."),
            });
        }
    }
    let p = write(items, 128);
    // The accents were not typed, so it ranks like any other spelling. A
    // spelling that opens on the same meaning still says nothing new.
    let found = p.suggest("resume", 40);
    assert_eq!(found.hits[0].word, "resume");
    let form = found.hits.iter().find(|h| h.word == "résumé").unwrap();
    assert_eq!(
        (form.pos.as_str(), form.gloss.as_str()),
        ("form of resume", "A summary.")
    );
    assert!(found.hits.iter().all(|h| h.word != "resumé"));
    assert_eq!(p.suggest("résumé", 1).hits[0].word, "résumé");
    // Typed exactly, it comes straight after the commoner capitals.
    assert_eq!(
        words(&p, "white russian")[..2],
        ["White Russian", "white russian"]
    );
    assert_eq!(words(&p, "White Russian")[0], "White Russian");
    // A longer or shorter query is about the base, not its spellings.
    assert!(!words(&p, "resum").contains(&"résumé".into()));
    assert_eq!(words(&p, "term"), ["Term"]);
    assert_eq!(words(&p, "name"), ["Name"]);
}

#[test]
fn large_shelf_batches_keep_order_spelling_and_repeats() {
    let p = pack(160);
    let shelf = [
        "Polish", "missing", "cat", "went", "polish", "café", "Café", "cat",
    ];
    let expected = p.rows(shelf.into_iter());
    let requests: Vec<_> = shelf.into_iter().cycle().take(8 * 137).collect();
    let actual = p.rows(requests.into_iter());
    assert_eq!(actual.len(), expected.len() * 137);
    for group in actual.chunks(expected.len()) {
        assert_eq!(group, &expected);
    }
}

#[test]
fn typo_ranking_keeps_shared_keys_and_prefers_the_same_first_letter() {
    // All are one edit from "cot". A different first letter costs 25 points.
    // "coat" and "Coat" share a key. Equal scores keep dictionary order.
    let words_and_ranks = [
        ("coat", 90),
        ("Coat", 83),
        ("cost", 90),
        ("cut", 69),
        ("cat", 85),
        ("dot", 105),
        ("hot", 105),
        ("lot", 70),
        ("scot", 105),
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
    assert_eq!(
        words(&p, "cat?"),
        ["cat"],
        "a question, with nothing of that shape but its plural"
    );
    assert_eq!(words(&p, "went?")[0], "went");
}

#[test]
fn rare_words_fill_the_places_that_forms_leave() {
    let found = pack(200)
        .suggest("*o*", 11)
        .hits
        .into_iter()
        .map(|h| h.word)
        .collect::<Vec<_>>();
    // Twelve common words match, but colour and colours lead to color.
    let common = [
        "go",
        "one",
        "color",
        "dog",
        "take off",
        "polish",
        "well-known",
        "one's",
        "catalogue",
        "Polish",
    ];
    assert_eq!(found[..10], common);
    assert_eq!(found[10..], ["dog's dinner"]);
}

/// A few thousand made-up words of every rarity: many share an ending, a key
/// or a beginning, and some are forms of others.
fn crowded() -> Pack {
    write(crowded_items(), 500)
}

fn crowded_items() -> Vec<write::Item> {
    let mut seed = 11u32;
    let mut random = |n: usize| {
        seed ^= seed << 13;
        seed ^= seed >> 17;
        seed ^= seed << 5;
        seed as usize % n
    };
    let parts = [
        "a", "b", "ba", "an", "olo", "gy", "ð", "字", "s", "o", " ", "ing",
    ];
    let mut words: Vec<String> = (0..4_000)
        .map(|_| {
            (0..=random(5))
                .map(|_| parts[random(parts.len())])
                .collect::<String>()
                .trim()
                .to_owned()
        })
        .filter(|w| !w.is_empty())
        .collect();
    words.extend(
        words
            .iter()
            .step_by(9)
            .map(|w| w.to_uppercase())
            .collect::<Vec<_>>(),
    );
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
            json: if form {
                redirect(base, "form")
            } else {
                entry("A word.")
            },
        }
    });
    items.collect()
}

#[test]
fn app_copy_preserves_rank_ties_spelling_groups_forms_and_unicode() {
    let mut items = crowded_items();
    // Exercise a multi-byte posting. All spellings share one normalized key.
    for mask in 0..16 {
        let word: String = "reading"
            .chars()
            .enumerate()
            .map(|(i, ch)| {
                if mask & (1 << i) == 0 {
                    ch
                } else {
                    ch.to_ascii_uppercase()
                }
            })
            .collect();
        items.push(write::Item {
            key: key(&word),
            rank: 75,
            display: word,
            preview: "noun\tA book.".into(),
            json: entry("A book."),
        });
    }
    let mut bytes = write_bytes(items, 500);
    let base = open_bytes(&bytes);
    let index = base.mobile_index().unwrap();
    assert!(!base.has_mobile_index());
    assert_eq!(index, base.mobile_index().unwrap());
    bytes.extend(index);
    let app = open_bytes(&bytes);
    assert!(app.has_mobile_index());
    assert!(app.mobile_index().is_err());
    let mut damaged = bytes.clone();
    // Last suffix posting, just before the checksum.
    let offset = damaged.len() - 5;
    damaged[offset] ^= 1;
    assert!(!open_bytes(&damaged).has_mobile_index());
    for pattern in [
        "a*",
        "a**",
        "*ing",
        "*?ing",
        "?*ing",
        "*?o?ing",
        "*d*ing",
        "*gy",
        "?gy",
        "*a",
        "*ba",
        "*ð",
        "*字",
        "??*字",
        "字*ing",
        "*?字",
        "*a*o*",
        "*doesnotexist",
        "*reading",
    ] {
        for limit in [0, 1, 4, 10, 40, 500, usize::MAX] {
            assert_eq!(
                app.suggest(pattern, limit),
                base.suggest(pattern, limit),
                "{pattern} {limit}"
            );
        }
    }
}

#[test]
fn damaged_or_truncated_app_index_keeps_the_dictionary_usable() {
    let original = write_bytes(crowded_items(), 500);
    let base = open_bytes(&original);
    let tail = base.mobile_index().unwrap();
    let summary_len = u32::from_le_bytes(tail[8..12].try_into().unwrap()) as usize;
    for cut in [
        0,
        1,
        8,
        11,
        summary_len,
        summary_len + 4,
        tail.len() / 2,
        tail.len() - 1,
        tail.len(),
    ] {
        let mut bytes = original.clone();
        bytes.extend(&tail[..cut]);
        if cut == tail.len() {
            // Damage a compressed mask without touching the published data.
            let masks = original.len() + summary_len + 4 + 8 + (26 + 26 * 26) * 4;
            bytes[masks] ^= 0x80;
        }
        let pack = open_bytes(&bytes);
        assert!(!pack.has_mobile_index());
        for pattern in ["a", "ba", "*ing", "*o", "??*gy", "*字", "ab*"] {
            assert_eq!(
                pack.suggest(pattern, 40),
                base.suggest(pattern, 40),
                "{cut} {pattern}"
            );
        }
    }
    let mut checksum = tail.clone();
    *checksum.last_mut().unwrap() ^= 1;
    let mut extra = tail.clone();
    extra.extend_from_slice(&[0; 4]);
    // Same number of keys and headwords, different spellings.
    let mut different = crowded_items();
    for item in &mut different {
        item.key.insert(0, 'x');
    }
    let foreign = write(different, 500).mobile_index().unwrap();
    let mut ranked = crowded_items();
    ranked[0].rank ^= 1;
    let reranked = write(ranked, 500).mobile_index().unwrap();
    for trailer in [checksum, extra, foreign, reranked] {
        let mut bytes = original.clone();
        bytes.extend(trailer);
        let pack = open_bytes(&bytes);
        assert!(!pack.has_mobile_index());
        assert_eq!(pack.suggest("*ing", 40), base.suggest("*ing", 40));
    }
}

#[test]
fn indexed_summaries_match_plain_records_and_fall_back_on_damage() {
    let original = write_bytes(crowded_items(), 500);
    let base = open_bytes(&original);
    let tail = base.mobile_index().unwrap();
    let size = u32::from_le_bytes(tail[8..12].try_into().unwrap()) as usize;
    assert!(size > 100);
    for damage in [
        None,
        Some(0),
        Some(10),
        Some(13),
        Some(19),
        Some(size - 1),
        Some(size + 2),
    ] {
        let mut bytes = original.clone();
        bytes.extend_from_slice(&tail);
        if let Some(index) = damage {
            bytes[original.len() + index] ^= 0x80;
        }
        let app = open_bytes(&bytes);
        for count in [24, 500] {
            let words = ["missing", "A", "a", "ba", "字", "ð", "a"]
                .into_iter()
                .cycle()
                .take(count);
            assert_eq!(app.rows(words.clone()), base.rows(words), "{damage:?}");
        }
        assert_eq!(app.has_mobile_index(), damage.is_none());
        for query in ["a", "A", "b", "ba", "olo", "ð", "字", "ing", "i*", "*a*"] {
            for limit in [40, 1, 4, 8, 80] {
                assert_eq!(
                    app.suggest(query, limit),
                    base.suggest(query, limit),
                    "{damage:?} {query} {limit}"
                );
            }
        }
    }
}

#[test]
fn indexed_patterns_match_plain_walks_across_groups_and_rank_cutoffs() {
    let mut items = Vec::new();
    // Keep more than 16 KiB of unresolved postings for the "test" ending
    // so mixed patterns also exercise the filtered forward walk.
    for i in 0..28_000 {
        let ending = match i {
            127 | 1023 | 16_999 => "éqz",
            _ if i % 89 == 0 => "equa",
            _ if i % 61 == 0 => "a字b",
            _ if i % 3 == 0 => "reading",
            _ => "test",
        };
        let initial = match i {
            128 | 27_998 => 'z',
            256 => '字',
            _ => 'w',
        };
        let word = format!("{initial}{i:05}{ending}");
        for display in [word.clone(), word.to_uppercase()]
            .into_iter()
            .take(if i == 127 || i == 128 { 2 } else { 1 })
        {
            items.push(write::Item {
                key: key(&display),
                rank: 58 + (i % 5) as u8,
                display,
                preview: "noun\tword".into(),
                json: entry("Word."),
            });
        }
    }
    let mut bytes = write_bytes(items, 4096);
    let base = open_bytes(&bytes);
    bytes.extend(base.mobile_index().unwrap());
    let indexed = open_bytes(&bytes);
    assert!(indexed.has_mobile_index());
    for pattern in [
        "*st*",
        "*e*",
        "*e*z*",
        "*qz*",
        "*q?*",
        "*qua*",
        "*a?b*",
        "*字*",
        "*éqz*",
        "w*ing",
        "w001*st",
        "w**t",
        "*test",
        "*?test",
        "?*test",
        "*st",
        "*0????test",
        "*1????test",
        "*w?????test",
        "*z?????test",
        "*字?????test",
        "*z*test",
        "*t*t*",
    ] {
        for limit in [1, 40, 128] {
            let expected = base.suggest(pattern, limit);
            assert!(!expected.hits.is_empty(), "{pattern}");
            assert_eq!(
                indexed.suggest(pattern, limit),
                expected,
                "{pattern} {limit}"
            );
        }
    }
}

#[test]
fn suffix_buckets_keep_terminals_and_filter_longer_endings() {
    let mut words = vec![
        "a".to_owned(),
        "ba".into(),
        "BA".into(),
        "aba".into(),
        "字".into(),
        "a字".into(),
    ];
    let long = "z".repeat(65);
    for i in 0..1100 {
        words.push(format!("record{i:04}ba"));
        // More than one bucket can share an ending longer than a full glob.
        words.push(format!("word{i:04}{long}"));
        if i < 280 {
            words.push(format!("record{i:04}za"));
        }
    }
    let items = words
        .into_iter()
        .enumerate()
        .map(|(i, display)| write::Item {
            key: key(&display),
            rank: (i % 60) as u8,
            display,
            preview: "noun\tword".into(),
            json: entry("Word."),
        })
        .collect();
    let mut bytes = write_bytes(items, 2048);
    let plain = open_bytes(&bytes);
    bytes.extend(plain.mobile_index().unwrap());
    let app = open_bytes(&bytes);
    assert!(app.has_mobile_index());
    let longest = format!("*{}", &long[..60]);
    for pattern in [
        "*a",
        "*ba",
        "*?ba",
        "?*ba",
        "*aba",
        "*za",
        "*1za",
        "*876ba",
        "?*字",
        "*xyz字",
        "r*7?ba",
        "*unlistedba",
        "*a?a",
        "*b?a",
        "*??a",
        "*?z?",
        "*?a字",
        "*字?a",
        "*?字",
        "*?b?a",
        "*9?ba",
        "*1??ba",
        "*z??zz",
        "record?*a",
        "r*?b?",
        &longest,
    ] {
        for limit in [1, 40, 2000] {
            assert_eq!(
                app.suggest(pattern, limit),
                plain.suggest(pattern, limit),
                "{pattern} {limit}"
            );
        }
    }
}

#[test]
fn mobile_index_rejects_empty_keys() {
    let item = write::Item {
        key: String::new(),
        display: "?".into(),
        preview: "noun\ttest".into(),
        rank: 1,
        json: entry("test"),
    };
    assert!(write(vec![item], 500).mobile_index().is_err());
}

#[test]
fn simultaneous_first_lookups_share_index_validation() {
    let mut bytes = write_bytes(crowded_items(), 500);
    let base = open_bytes(&bytes);
    bytes.extend(base.mobile_index().unwrap());
    let app = open_bytes(&bytes);
    std::thread::scope(|scope| {
        for pattern in ["a", "ba", "*ing", "*o", "??*gy", "*字"] {
            let (base, app) = (&base, &app);
            scope.spawn(move || {
                assert_eq!(app.suggest(pattern, 40), base.suggest(pattern, 40));
            });
        }
    });
}

/// What a pattern should find, by looking at every word in the dictionary.
fn matches_by_hand(p: &Pack, pattern: &str, limit: usize) -> Vec<String> {
    fn fits(pattern: &[char], text: &[char]) -> bool {
        match pattern.split_first() {
            None => text.is_empty(),
            Some(('*', rest)) => (0..=text.len()).any(|n| fits(rest, &text[n..])),
            Some((p, rest)) => text
                .split_first()
                .is_some_and(|(t, text)| (*p == '?' || p == t) && fits(rest, text)),
        }
    }
    let pattern: Vec<char> = pattern.chars().collect();
    let score =
        |id: u32| i32::from(p.ranks()[id as usize] & !ALIAS) - if p.is_alias(id) { 30 } else { 0 };
    let first = |id: u32| {
        let json: Value = serde_json::from_str(p.record(id).unwrap().json()).unwrap();
        json["see"][0][0].as_str().map(str::to_owned)
    };
    let mut ids: Vec<u32> = (0..p.len())
        .filter(|&id| {
            fits(
                &pattern,
                &key(p.record(id).unwrap().display())
                    .chars()
                    .collect::<Vec<_>>(),
            )
        })
        .collect();
    ids.sort_by_key(|&id| (-score(id), id));
    let mut found: Vec<String> = Vec::new();
    for id in ids.into_iter().take(limit * 2) {
        let (mut bases, mut next) = (Vec::new(), first(id).filter(|_| p.is_alias(id)));
        while let Some(base) = next.filter(|b| bases.len() < 3 && !bases.contains(b)) {
            next = p
                .spelled(&base)
                .filter(|&id| p.is_alias(id))
                .and_then(first);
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
        "*ology",
        "*olo*",
        "*ing",
        "*s",
        "a*",
        "b*gy",
        "*a*b*",
        "?a*",
        "?b",
        "??a",
        "*ð",
        "?ð*",
        "*字?",
        "o*o",
        "*ologying",
        "*ba *",
        "an?s",
        "??ing",
        "a?o?",
        "*sss*",
        "gy*olo",
        "*?ing",
    ] {
        for limit in [1, 4, 15, 40, 150, 5_000] {
            let found: Vec<String> = p
                .suggest(pattern, limit)
                .hits
                .into_iter()
                .map(|h| h.word)
                .collect();
            let expected = matches_by_hand(&p, pattern, limit);
            assert!(!expected.is_empty(), "{pattern} tests nothing");
            assert_eq!(found, expected, "{pattern} up to {limit}");
        }
    }
}

#[test]
fn lookups_at_the_same_time_do_not_disturb_each_other() {
    let p = crowded();
    let queries = [
        "a", "b", "an", "olo", "*ing", "*gy", "s?*", "ologyx", "basn", "oo",
    ];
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
    for q in [
        "",
        " ",
        "*",
        "?",
        "\0",
        "é",
        "🙂",
        &"𐌰".repeat(80),
        &"字".repeat(80),
        &"a".repeat(5000),
        &"*a".repeat(200),
    ] {
        p.suggest(q, 10);
        p.resolve(q, true);
        p.page(q, false);
    }
    assert!(p.suggest("cat", 0).hits.is_empty());
}

/// Release builds abort on a panic, so no text from the outside may cause one.
fn hammer(p: &Pack, rounds: u32) {
    let pieces = [
        "a", "e", "ca", "run", "Z", "é", "e\u{301}", "ß", "İ", "字", "𐌰", "🙂", "*", "?", "'", "’",
        "-", ".", " ", "\n", "\0", "\u{200d}", "\u{ad}", "9", "'s", "http://", "“",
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
        let text: String = (0..random(length))
            .map(|_| pieces[random(pieces.len())])
            .collect();
        for hit in p.suggest(&text, 5).hits {
            assert!(
                p.page(&hit.word, false).is_some(),
                "{} does not open",
                hit.word
            );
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
    let pack = Pack::open(&file, 0, file.metadata().unwrap().len() as usize).unwrap();
    if std::env::var_os("DICTIO_EXPECT_INDEX").is_some() {
        assert!(
            pack.has_mobile_index(),
            "the mobile dictionary must contain working summary and wildcard tables"
        );
    }
    pack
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
            let links = entry["see"]
                .as_array()
                .into_iter()
                .chain(entry["also"].as_array())
                .flatten();
            let dangling = links
                .map(|l| l[0].as_str().unwrap())
                .find(|to| p.spelled(to).is_none());
            let shown = entry["words"].as_array().is_some_and(|w| {
                w.iter().all(|h| {
                    h["parts"].as_array().unwrap().iter().all(|part| {
                        part["senses"]
                            .as_array()
                            .unwrap()
                            .iter()
                            .any(|s| s["more"].is_null())
                    })
                })
            });
            match () {
                _ if p.spelled(word).is_none() => {
                    Some(format!("{word}: not found by its own spelling"))
                }
                _ if dangling.is_some() => {
                    Some(format!("{word}: leads to {dangling:?}, which is missing"))
                }
                _ if record.preview().trim().is_empty() => Some(format!("{word}: blank in lists")),
                _ if blank(&entry["see"]) && !shown => {
                    Some(format!("{word}: a part of speech with nothing shown"))
                }
                _ if p.is_alias(id) == blank(&entry["see"]) => {
                    Some(format!("{word}: wrongly marked as a form"))
                }
                _ => None,
            }
        })
        .collect();
    assert!(
        faults.is_empty(),
        "{} faults, such as {:#?}",
        faults.len(),
        &faults[..faults.len().min(30)]
    );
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
    assert!(
        p.page("CAT", false).is_none(),
        "pages are asked for by exact spelling"
    );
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
    assert_eq!(
        find("English", true).as_deref(),
        Some("English"),
        "nobody means the billiards term"
    );
    assert_eq!(find("Take Off", true).as_deref(), Some("take off"));
    assert_eq!(find("Polish", true).as_deref(), Some("polish"));
    assert_eq!(find("cat-like", false).as_deref(), Some("cat"));
    assert_eq!(find("https://example.com/cat", false), None);
    assert_eq!(find(&"word ".repeat(100), false), None);
}

#[test]
fn saved_words_are_matched_by_exact_spelling() {
    let p = pack(200);
    let rows: Vec<String> = p
        .rows("Polish\ngone from this edition\ncat\nCAT".lines())
        .into_iter()
        .map(|h| h.word)
        .collect();
    assert_eq!(rows, ["Polish", "cat"]);
}

#[test]
fn a_page_names_words_that_look_the_same() {
    let p = pack(200);
    assert_eq!(
        page(&p, "polish", false)["lookalikes"],
        serde_json::json!(["Polish"])
    );
    assert_eq!(
        page(&p, "Set", false)["lookalikes"],
        serde_json::json!(["set"])
    );
    assert!(page(&p, "cat", false).get("lookalikes").is_none());
}

#[test]
fn neighbours_are_the_alphabetical_ones() {
    let p = pack(200);
    let cat = page(&p, "cat", false);
    assert_eq!(cat["before"], serde_json::json!(["café", "can't"]));
    assert_eq!(
        cat["after"],
        serde_json::json!(["catalogue", "color", "definitely"])
    );
}

#[test]
fn neighbours_skip_whole_phrase_groups_in_both_directions() {
    let items = [
        "rug",
        "run",
        "Run",
        "run a bath",
        "run for it",
        "run-in",
        "runner",
        "runner up",
        "runner's high",
        "running",
        "rush",
    ]
    .into_iter()
    .map(|word| write::Item {
        key: key(word),
        display: word.into(),
        rank: 80,
        preview: "noun\tmeaning".into(),
        json: entry("A sense."),
    })
    .collect();
    let p = write(items, 80);
    let (before, after) = p.neighbours(p.ids("run for it").start, 2);
    assert_eq!(before, ["rug", "Run"]);
    assert_eq!(after, ["runner", "running"]);
    assert_eq!(p.neighbours(p.ids("running").start, 2).0, ["Run", "runner"]);
    assert_eq!(
        p.neighbours(p.ids("run").start, 3).1,
        ["runner", "running", "rush"]
    );
}

#[test]
fn damaged_files_are_refused() {
    use std::io::Write;
    for bytes in [
        vec![0u8; 500],
        b"DICTIO01".to_vec(),
        [b"DICTIO01".to_vec(), vec![0xFF; 200]].concat(),
    ] {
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
        assert_eq!(
            (r.display(), r.preview(), r.json()),
            (display.as_str(), preview.as_str(), json.as_str())
        );
    }
}
