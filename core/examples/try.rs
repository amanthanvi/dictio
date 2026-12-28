//! Try the engine against a real dictionary file.
//!
//! `cargo run --release --example try -- build/en.dictio run "take o" definately`
//! With no words it times lookups instead. `=run` prints the whole page as JSON.

use std::{fs::File, time::Instant};

use dictio_core::Pack;

fn main() {
    let mut args = std::env::args().skip(1);
    let path = args.next().expect("path to a .dictio file");
    let file = File::open(&path).expect("readable file");
    let len = file.metadata().unwrap().len() as usize;
    let start = Instant::now();
    let pack = Pack::open(&file, 0, len).expect("valid dictionary");
    println!(
        "{} bytes, opened in {:?}: {}",
        len,
        start.elapsed(),
        pack.meta()
    );

    let words: Vec<String> = args.collect();
    for w in &words {
        if let Some(word) = w.strip_prefix('=') {
            println!("{}", pack.page(word, false).unwrap_or_default());
            continue;
        }
        let start = Instant::now();
        let s = pack.suggest(w, 12);
        println!(
            "\n{w:?} in {:?}{}",
            start.elapsed(),
            if s.guess { " (guesses)" } else { "" }
        );
        for h in s.hits {
            println!(
                "  {:<22} {:<18} {}",
                h.word,
                h.pos,
                h.gloss.chars().take(80).collect::<String>()
            );
        }
    }
    if words.is_empty() {
        time(&pack, &file, len);
    }
}

fn time(pack: &Pack, file: &File, len: usize) {
    let sample = [
        "ephemeral",
        "take off",
        "run",
        "accommodation",
        "serendipity",
        "quick",
        "the",
        "beautiful",
    ];
    let report = |name: &str, mut f: Box<dyn FnMut() + '_>, n: usize| {
        let mut t: Vec<f64> = (0..n)
            .map(|_| {
                let s = Instant::now();
                f();
                s.elapsed().as_secs_f64() * 1000.0
            })
            .collect();
        t.sort_by(f64::total_cmp);
        println!(
            "{name:<28} n={n:3}  median {:7.3} ms   p95 {:7.3} ms   worst {:7.3} ms",
            t[(n - 1) / 2],
            t[(n * 95 - 1) / 100],
            t[n - 1]
        );
    };
    // Empty engine caches on every iteration. The operating system's file
    // cache can be warm. These are engine times, not app launch measurements.
    let mut letters = ('a'..='z').cycle();
    report(
        "new pack + first letter",
        Box::new(|| {
            let cold = Pack::open(file, 0, len).unwrap();
            let letter = letters.next().unwrap().to_string();
            assert!(!cold.suggest(&letter, 40).hits.is_empty());
        }),
        26 * 4,
    );
    report(
        "new pack + first prefix",
        Box::new(|| {
            let cold = Pack::open(file, 0, len).unwrap();
            assert!(!cold.suggest("seren", 40).hits.is_empty());
        }),
        60,
    );
    report(
        "new pack + first ending",
        Box::new(|| {
            let cold = Pack::open(file, 0, len).unwrap();
            assert!(!cold.suggest("*ology", 40).hits.is_empty());
        }),
        30,
    );
    pack.suggest("seren", 40);
    report(
        "repeat same prefix",
        Box::new(|| {
            pack.suggest("seren", 40);
        }),
        200,
    );
    let typed: Vec<&str> = sample
        .iter()
        .flat_map(|w| (1..=w.len()).map(move |i| &w[..i]))
        .collect();
    let mut i = 0;
    report(
        "typing prefixes",
        Box::new(|| {
            i += 1;
            pack.suggest(typed[i % typed.len()], 40);
        }),
        typed.len() * 10,
    );
    let mut i = 0;
    report(
        "open an entry",
        Box::new(|| {
            i += 1;
            pack.page(sample[i % sample.len()], false);
        }),
        200,
    );
    let typos = [
        "definately",
        "acommodate",
        "seperate",
        "neccessary",
        "wierdnesss",
        "occurence",
        "embarass",
    ];
    let mut i = 0;
    report(
        "a misspelt word",
        Box::new(|| {
            i += 1;
            pack.suggest(typos[i % typos.len()], 20);
        }),
        70,
    );
    let guesses = [
        "nemonik",
        "fonetic",
        "sycology",
        "acommodatoin",
        "alot of",
        "restaraunt",
    ];
    report(
        "spelling recovery",
        Box::new(|| {
            i += 1;
            pack.suggest(guesses[i % guesses.len()], 40);
        }),
        120,
    );
    let broad = ["*", "**", "*a*", "*e*", "?????", "*ing", "*tion", "?*?"];
    report(
        "broad wildcards",
        Box::new(|| {
            i += 1;
            pack.suggest(broad[i % broad.len()], 40);
        }),
        80,
    );
    let globs = ["c?t", "?????z", "b*k*r", "un*able"];
    let mut i = 0;
    report(
        "a pattern",
        Box::new(|| {
            i += 1;
            pack.suggest(globs[i % globs.len()], 40);
        }),
        40,
    );
    let mixed = ["q*less", "psych*ology", "cat???", "c???t", "un*s", "????e"];
    let mut i = 0;
    report(
        "mixed patterns",
        Box::new(|| {
            i += 1;
            pack.suggest(mixed[i % mixed.len()], 40);
        }),
        60,
    );
    let tails = ["*a?a", "*z?ing", "*z??????????s", "*q??ed"];
    let mut i = 0;
    report(
        "mixed endings",
        Box::new(|| {
            i += 1;
            pack.suggest(tails[i % tails.len()], 40);
        }),
        40,
    );
    // The second set has few common matches.
    for (name, globs) in [
        ("an ending", ["*ology", "*ness", "*ough"]),
        ("a rare ending", ["*zzle", "*phobia", "*mancy"]),
    ] {
        let mut i = 0;
        report(
            name,
            Box::new(|| {
                i += 1;
                pack.suggest(globs[i % globs.len()], 40);
            }),
            30,
        );
    }
}
