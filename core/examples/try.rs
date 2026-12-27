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
    println!("{} bytes, opened in {:?}: {}", len, start.elapsed(), pack.meta());

    let words: Vec<String> = args.collect();
    for w in &words {
        if let Some(word) = w.strip_prefix('=') {
            println!("{}", pack.page(word, false).unwrap_or_default());
            continue;
        }
        let start = Instant::now();
        let s = pack.suggest(w, 12);
        println!("\n{w:?} in {:?}{}", start.elapsed(), if s.guess { " (guesses)" } else { "" });
        for h in s.hits {
            println!("  {:<22} {:<18} {}", h.word, h.pos, h.gloss.chars().take(80).collect::<String>());
        }
    }
    if words.is_empty() {
        time(&pack);
    }
}

fn time(pack: &Pack) {
    let sample = ["ephemeral", "take off", "run", "accommodation", "serendipity", "quick", "the", "beautiful"];
    let report = |name: &str, mut f: Box<dyn FnMut() + '_>, n: usize| {
        let mut t: Vec<f64> = (0..n)
            .map(|_| {
                let s = Instant::now();
                f();
                s.elapsed().as_secs_f64() * 1000.0
            })
            .collect();
        t.sort_by(f64::total_cmp);
        println!("{name:<28} median {:6.2} ms   p95 {:6.2} ms   worst {:6.2} ms", t[n / 2], t[n * 95 / 100], t[n - 1]);
    };
    let typed: Vec<&str> = sample.iter().flat_map(|w| (1..=w.len()).map(move |i| &w[..i])).collect();
    let mut i = 0;
    report("a keystroke", Box::new(|| { i += 1; pack.suggest(typed[i % typed.len()], 20); }), typed.len() * 5);
    let mut i = 0;
    report("open an entry", Box::new(|| { i += 1; pack.page(sample[i % sample.len()], false); }), 200);
    let typos = ["definately", "acommodate", "seperate", "neccessary", "wierdnesss", "occurence", "embarass"];
    let mut i = 0;
    report("a misspelt word", Box::new(|| { i += 1; pack.suggest(typos[i % typos.len()], 20); }), 70);
    let globs = ["c?t", "?????z", "b*k*r", "un*able"];
    let mut i = 0;
    report("a pattern", Box::new(|| { i += 1; pack.suggest(globs[i % globs.len()], 40); }), 40);
    // The slowest searches: any word may match, and in the second set few common ones do.
    for (name, globs) in [("an ending", ["*ology", "*ness", "*ough"]), ("a rare ending", ["*zzle", "*phobia", "*mancy"])] {
        let mut i = 0;
        report(name, Box::new(|| { i += 1; pack.suggest(globs[i % globs.len()], 40); }), 30);
    }
}
