//! Builds `en.dictio` from a Wiktextract dump, Open English WordNet and wordfreq.
//!
//! ```text
//! dictio-builder distill <dump.jsonl> <words.jsonl>
//! dictio-builder build <sources-dir> <edition> <output> [--draft]
//! dictio-builder show <sources-dir> <word>...
//! ```
//!
//! `distill` keeps the fields the dictionary uses. `--draft` compresses less.
//! `show` prints finished entries, for checking the editorial rules.

mod edit;
mod entry;
mod preview;
mod raw;
mod wordnet;

use std::{
    collections::{HashMap, HashSet},
    error::Error,
    fs::File,
    io::{self, BufRead, BufReader, BufWriter, Seek, Write},
    path::Path,
    process::Command,
    time::Instant,
};

use dictio_core::pack::{ALIAS, write};
use dictio_core::text::key;
use memmap2::Mmap;
use rayon::prelude::*;

use entry::Entry;
use raw::Raw;

/// Editing makes tens of millions of small strings across threads.
#[global_allocator]
static ALLOCATOR: mimalloc::MiMalloc = mimalloc::MiMalloc;

const BLOCK: usize = 64 * 1024;

type Failure = Box<dyn Error + Send + Sync>;

fn main() -> Result<(), Failure> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match args
        .iter()
        .map(String::as_str)
        .collect::<Vec<_>>()
        .as_slice()
    {
        ["distill", dump, out] => distill(Path::new(dump), Path::new(out)),
        ["build", sources, edition, out] => build(Path::new(sources), edition, out, 19),
        ["build", sources, edition, out, "--draft"] => build(Path::new(sources), edition, out, 3),
        ["show", sources, words @ ..] => show(Path::new(sources), words),
        _ => Err("usage: dictio-builder distill|build|show (see builder/src/main.rs)".into()),
    }
}

fn read_raws(path: &Path) -> Result<Vec<Raw>, Failure> {
    // SAFETY: a local source file that nothing writes to during a build.
    let dump = unsafe { Mmap::map(&File::open(path)?)? };
    let lines = dump
        .par_split(|&b| b == b'\n')
        .filter(|line| !line.is_empty());
    Ok(lines
        .map(serde_json::from_slice)
        .collect::<Result<_, _>>()?)
}

fn distill(dump: &Path, out: &Path) -> Result<(), Failure> {
    let mut input = BufReader::new(File::open(dump)?);
    // A bad record near the end must not replace a good edition with a prefix.
    // A caller may have a writable output directory but no usable system
    // temp directory. Both locations support anonymous staging.
    let staged = tempfile::tempfile().or_else(|_| {
        let dir = out
            .parent()
            .filter(|p| !p.as_os_str().is_empty())
            .unwrap_or(Path::new("."));
        tempfile::tempfile_in(dir)
    })?;
    let mut file = BufWriter::with_capacity(1 << 20, staged);
    let mut batch = Vec::new();
    while !input.fill_buf()?.is_empty() {
        // Finish the last record even when it crosses the batch boundary.
        batch.clear();
        while batch.len() < 4 << 20 && input.read_until(b'\n', &mut batch)? != 0 {}
        let lines: Vec<Vec<u8>> = batch
            .par_split(|&b| b == b'\n')
            .filter(|line| !line.is_empty())
            .map(|line| serde_json::to_vec(&serde_json::from_slice::<Raw>(line)?.distill()))
            .collect::<Result<_, _>>()?;
        for line in lines {
            file.write_all(&line)?;
            file.write_all(b"\n")?;
        }
    }
    drop(input);
    drop(batch);
    let mut staged = file.into_inner()?;
    staged.rewind()?;
    // Open the destination only after parsing and staging succeed. As before,
    // write through links and keep an existing file's permissions and identity.
    // An error during this final copy can still leave a partial destination.
    io::copy(&mut staged, &mut File::create(out)?)?;
    Ok(())
}

#[test]
fn distill_preserves_order_and_rejects_an_incomplete_replacement() {
    let dir = tempfile::tempdir().unwrap();
    let input = dir.path().join("dump");
    let output = dir.path().join("words");
    // The first batch ends after the oversized record. Both batches contain
    // distinct records so reversing either batch or the full output is visible.
    let first = "{\"word\":\"café\"}\r\n";
    let large = format!(
        "{{\"word\":\"tea\",\"ignored\":\"{}\"}}\n",
        "x".repeat(4 << 20)
    );
    let last = "\n{\"word\":\"cocoa\"}\r\n{\"word\":\"water\"}";
    std::fs::write(&input, format!("{first}{large}{last}")).unwrap();
    distill(&input, &output).unwrap();
    let expected =
        "{\"word\":\"café\"}\n{\"word\":\"tea\"}\n{\"word\":\"cocoa\"}\n{\"word\":\"water\"}\n";
    assert_eq!(std::fs::read_to_string(&output).unwrap(), expected);

    std::fs::write(&input, format!("{first}{large}invalid")).unwrap();
    assert!(distill(&input, &output).is_err());
    assert_eq!(std::fs::read_to_string(&output).unwrap(), expected);
}

#[cfg(all(test, unix))]
#[test]
fn distill_updates_the_link_target_without_replacing_it() {
    use std::os::unix::fs::{PermissionsExt, symlink};

    let dir = tempfile::tempdir().unwrap();
    let input = dir.path().join("dump");
    let target = dir.path().join("words");
    let alias = dir.path().join("alias");
    let link = dir.path().join("link");
    std::fs::write(&input, r#"{"word":"rain"}"#).unwrap();
    std::fs::write(&target, "previous").unwrap();
    std::fs::set_permissions(&target, std::fs::Permissions::from_mode(0o640)).unwrap();
    std::fs::hard_link(&target, &alias).unwrap();
    symlink("words", &link).unwrap();

    distill(&input, &link).unwrap();
    assert!(link.is_symlink());
    assert_eq!(
        std::fs::read_to_string(&alias).unwrap(),
        "{\"word\":\"rain\"}\n"
    );
    assert_eq!(
        target.metadata().unwrap().permissions().mode() & 0o777,
        0o640
    );
}

/// Every headword with its finished entry. `only` limits the work to a few.
fn edit_all(
    sources: &Path,
    frequency: &Frequency,
    only: Option<&[&str]>,
) -> Result<Vec<(String, Entry)>, Failure> {
    let (raws, wordnet) = rayon::join(
        || read_raws(&sources.join("words.jsonl")),
        || wordnet::load(&gunzip(&sources.join("oewn/oewn-2025.xml.gz"))?[..]),
    );
    let (mut raws, mut wordnet) = (raws?, wordnet?);
    // Stable, so records for one word keep the order of its page.
    raws.par_sort_by(|a, b| a.word.cmp(&b.word));
    let pages: Vec<&[Raw]> = raws
        .chunk_by(|a, b| a.word == b.word)
        .filter(|p| edit::defines_something(p))
        .collect();
    let known = |w: &str| {
        pages
            .binary_search_by(|p| p[0].word.as_str().cmp(w))
            .is_ok()
    };
    let wanted = |w: &str| only.is_none_or(|o| o.contains(&w));
    let crude: HashSet<&str> = pages
        .par_iter()
        .filter(|p| edit::crude(p))
        .map(|p| p[0].word.as_str())
        .collect();
    let context = edit::Context {
        known: &known,
        zipf: &|w| frequency.zipf(w).unwrap_or(0.0),
        crude: &|w| crude.contains(w),
    };

    let mut entries: Vec<(String, Entry)> = pages
        .par_iter()
        .filter(|p| wanted(&p[0].word))
        .map(|p| (p[0].word.clone(), edit::entry(&p[0].word, p, &context)))
        .collect();

    // Inflections without a page of their own, such as `took off`.
    let mut extra: Vec<(String, &str, &str)> = pages
        .par_iter()
        .flat_map_iter(|p| p.iter())
        .flat_map_iter(|r| {
            edit::inflections(&r.word, &r.forms)
                .into_iter()
                .map(|(f, how)| (f, r.word.as_str(), how))
        })
        .filter(|(f, ..)| wanted(f) && !known(f) && !edit::periphrastic(f))
        .collect();
    extra.par_sort();
    extra.dedup_by(|a, b| a.0 == b.0 && a.1 == b.1);
    entries.extend(extra.chunk_by(|a, b| a.0 == b.0).map(|same| {
        let see = same
            .iter()
            .map(|(_, word, how)| (word.to_string(), format!("{how} {word}")))
            .collect();
        (
            same[0].0.clone(),
            Entry {
                see,
                ..Entry::default()
            },
        )
    }));

    // The small "show" command needs the same base articles as a full build.
    if only.is_some() {
        for _ in 0..3 {
            let bases: HashSet<_> = entries
                .iter()
                .filter_map(|(_, e)| e.see.first().map(|(word, _)| word.as_str()))
                .filter(|word| !entries.iter().any(|(w, _)| w == word))
                .collect();
            if bases.is_empty() {
                break;
            }
            let additional: Vec<_> = bases
                .into_iter()
                .filter_map(|word| {
                    let page = pages[pages
                        .binary_search_by(|p| p[0].word.as_str().cmp(word))
                        .ok()?];
                    Some((word.to_owned(), edit::entry(word, page, &context)))
                })
                .collect();
            entries.extend(additional);
        }
    }
    entries.retain(|(_, e)| !e.see.is_empty() || !e.words.is_empty());
    for (word, e) in &mut entries {
        if word == "alot" {
            // The frequent spacing error and the spelling of "allot" both exist.
            e.see.sort_by_key(|(base, _)| base != "a lot");
        }
        e.thesaurus = wordnet.remove(word).unwrap_or_default();
        if !crude.contains(word.as_str()) {
            for group in &mut e.thesaurus {
                group.opposite.retain(|w| !crude.contains(w.as_str()));
                group.similar.retain(|w| !crude.contains(w.as_str()));
            }
            e.thesaurus
                .retain(|g| !g.similar.is_empty() || !g.opposite.is_empty());
        }
        edit::refine_groups(word, e);
    }
    // Returning this memory piece by piece takes longer than the work above.
    drop(crude);
    std::mem::forget((raws, wordnet));
    Ok(entries)
}

fn show(sources: &Path, words: &[&str]) -> Result<(), Failure> {
    let frequency = Frequency::load(sources)?;
    let entries = edit_all(sources, &frequency, Some(words))?;
    let previews = preview::summaries(&entries);
    for ((word, entry), preview) in entries.into_iter().zip(previews) {
        if words.contains(&word.as_str()) {
            println!(
                "{}",
                serde_json::json!({ "word": word, "preview": preview, "entry": entry })
            );
        }
    }
    Ok(())
}

fn build(sources: &Path, edition: &str, output: &str, level: i32) -> Result<(), Failure> {
    let clock = Instant::now();
    let step = |what: &str| eprintln!("{:6.1}s  {what}", clock.elapsed().as_secs_f32());
    let frequency = Frequency::load(sources)?;
    let entries = edit_all(sources, &frequency, None)?;
    step(&format!("edited {} headwords", entries.len()));

    let variants: HashMap<String, edit::Variant> = entries
        .par_iter()
        .filter_map(|(w, e)| Some((w.clone(), edit::variant(e)?)))
        .collect();
    let previews = preview::summaries(&entries);
    let mut items: Vec<write::Item> = entries
        .into_par_iter()
        .zip(previews)
        .map(|((word, e), preview)| write::Item {
            key: key(&word),
            rank: rank(&word, &e, &frequency),
            preview,
            json: serde_json::to_string(&e).expect("serialisable"),
            display: word,
        })
        .filter(|i| !i.key.is_empty())
        .collect();
    let capital = |i: &write::Item| i.display.chars().any(char::is_uppercase);
    items.par_sort_by(|a, b| {
        a.key
            .cmp(&b.key)
            .then_with(|| capital(a).cmp(&capital(b)))
            .then_with(|| b.json.len().cmp(&a.json.len()))
            .then_with(|| a.display.cmp(&b.display))
    });
    lower_lesser_spellings(&mut items, &variants);

    let aliases = items.iter().filter(|i| i.rank & ALIAS != 0).count();
    let meta = serde_json::json!({
        "edition": edition,
        "headwords": items.len() - aliases,
        "forms": aliases,
    });

    let compressed: Vec<(usize, usize, Vec<u8>)> = write::plan_blocks(&items, BLOCK)
        .into_par_iter()
        .map(|block| {
            let bytes = block.encode();
            (
                block.first,
                bytes.len(),
                zstd::bulk::compress(&bytes, level).expect("compress"),
            )
        })
        .collect();
    let raw_size: usize = compressed.iter().map(|c| c.1).sum();
    let pack = write::assemble(&items, &compressed, &meta.to_string());
    std::fs::write(output, &pack)?;
    step(&format!(
        "{} MB from {} MB in {} blocks. {meta}",
        pack.len() / 1_000_000,
        raw_size / 1_000_000,
        compressed.len()
    ));
    Ok(())
}

fn gunzip(path: &Path) -> Result<Vec<u8>, Failure> {
    let out = Command::new("gzip").arg("-dc").arg(path).output()?;
    if !out.status.success() {
        return Err(format!("could not read {}", path.display()).into());
    }
    Ok(out.stdout)
}

/// How common words are on the Zipf scale: 3 is once per million words, 6 once
/// per thousand.
struct Frequency(HashMap<String, f32>);

impl Frequency {
    /// wordfreq stores a header, then one list of words per centibel below certainty.
    fn load(sources: &Path) -> Result<Self, Failure> {
        #[derive(serde::Deserialize)]
        #[serde(untagged)]
        enum Row {
            Words(Vec<String>),
            Header(serde::de::IgnoredAny),
        }
        let rows: Vec<Row> =
            rmp_serde::from_slice(&gunzip(&sources.join("wordfreq/large_en.msgpack.gz"))?)?;
        let mut out = HashMap::new();
        for (centibels, row) in rows.into_iter().skip(1).enumerate() {
            if let Row::Words(words) = row {
                out.extend(
                    words
                        .into_iter()
                        .map(|w| (w, 9.0 - centibels as f32 / 100.0)),
                );
            }
        }
        Ok(Frequency(out))
    }

    fn zipf(&self, word: &str) -> Option<f32> {
        let lower = word.to_lowercase().replace('’', "'");
        self.0.get(&lower).copied().or_else(|| {
            // A phrase is rarer than its rarest word.
            let parts: Vec<f32> = lower
                .split([' ', '-'])
                .map(|p| self.0.get(p).copied().unwrap_or(0.0))
                .collect();
            (parts.len() > 1).then(|| (parts.iter().copied().fold(9.0, f32::min) - 1.5).max(0.0))
        })
    }
}

/// How prominent a word is in suggestions, from 0 to 127, plus the alias bit.
fn rank(word: &str, e: &Entry, frequency: &Frequency) -> u8 {
    let senses: usize = e
        .words
        .iter()
        .flat_map(|h| &h.parts)
        .map(|p| p.senses.len())
        .sum();
    let common = frequency.zipf(word).unwrap_or(0.0) * 15.0;
    let mut rank = (common + senses.min(8) as f32).min(127.0) as u8;
    // Component frequencies underestimate fixed expressions relative to a
    // literal combination of common words (e.g. "break the Internet").
    if matches!(
        word,
        "break the ice" | "red herring" | "piece of cake" | "take into account" | "in spite of"
    ) {
        rank = rank.max(72);
    }
    if e.crude {
        rank = rank.saturating_sub(45);
    }
    if e.see.is_empty() { rank } else { rank | ALIAS }
}

/// Word counts ignore case, so `Polish` and `polish` arrive with one figure.
/// One spelling keeps it and the others rank below. Spellings with a figure of
/// their own, such as `cant` and `can't`, are left alone.
fn lower_lesser_spellings(items: &mut [write::Item], variants: &HashMap<String, edit::Variant>) {
    for same in items.chunk_by_mut(|a, b| a.key == b.key) {
        if same.len() == 1 {
            continue;
        }
        let mut groups: HashMap<String, Vec<usize>> = HashMap::new();
        for (n, i) in same.iter().enumerate() {
            groups.entry(i.display.to_lowercase()).or_default().push(n);
        }
        for group in groups.values().filter(|g| g.len() > 1) {
            let leader = leading_spelling(same, group, variants);
            for &n in group.iter().filter(|&&n| n != leader) {
                // A leader that is a form of another word, as "banks" and
                // "favorite" are, already ranks below its base by 30.
                let cut = match () {
                    _ if same[leader].rank & ALIAS != 0 => 35,
                    _ if same[n].json.len() * 4 > same[leader].json.len() => 12,
                    _ => 40,
                };
                same[n].rank = (same[n].rank & ALIAS) | (same[n].rank & !ALIAS).saturating_sub(cut);
            }
        }
    }
}

#[test]
fn spelling_penalties_apply_only_to_case_variants() {
    let item = |word: &str| write::Item {
        key: key(word),
        display: word.to_string(),
        preview: String::new(),
        json: "{}".to_string(),
        rank: 60,
    };
    let mut items = [
        item("can't"),
        item("cant"),
        item("polish"),
        item("Polish"),
        item("tea"),
    ];
    lower_lesser_spellings(&mut items, &HashMap::new());
    assert_eq!(items.map(|i| i.rank), [60, 60, 60, 48, 60]);
}

/// The first meaning, as lists show it.
fn gloss(item: &write::Item) -> &str {
    item.preview.split_once('\t').map_or("", |(_, gloss)| gloss)
}

/// Whether an entry mostly lists people or places of that name, which can make
/// it long without making it important.
fn listing(item: &write::Item) -> bool {
    let names = ["surname", "given name", "number of", "placename", "Any of"];
    let places = [
        "A town",
        "A village",
        "A city",
        "A hamlet",
        "A suburb",
        "A census",
        "An unincorporated",
        "A small",
        "A local",
    ];
    names.iter().any(|w| gloss(item).contains(w))
        || places.iter().any(|w| gloss(item).starts_with(w))
}

/// Which of several spellings, sorted lowercase first and then by length, is
/// the one people mostly mean.
fn leading_spelling(
    items: &[write::Item],
    group: &[usize],
    variants: &HashMap<String, edit::Variant>,
) -> usize {
    let first = &items[group[0]];
    let own = |n: usize| items[n].rank & ALIAS == 0;
    let initialism = |n: usize| items[n].display.chars().skip(1).any(char::is_uppercase);
    let name = || {
        group
            .iter()
            .copied()
            .find(|&n| own(n) && !initialism(n) && !gloss(&items[n]).contains(" form of "))
    };
    if let Some(v) = variants.get(&first.display) {
        // `tv` names *TV* as its base. `matt` is only an odd spelling of one
        // meaning of *mat*, so *Matt* is likelier.
        let base = group
            .iter()
            .copied()
            .find(|&n| items[n].display == v.base && own(n));
        let other = || group.iter().copied().find(|&n| own(n));
        return base
            .or_else(|| name().or_else(other).filter(|_| v.narrow))
            .unwrap_or(group[0]);
    }
    if initialism(group[0]) {
        // Without a lowercase entry, "tim" is *Tim* before TIM.
        return name().unwrap_or(group[0]);
    }
    if !own(group[0]) || edit::is_inflection(gloss(first)) {
        return group[0];
    }
    // Names are rarer than words, unless there is much more to say about the
    // name: nearly every "english" is *English*.
    let fuller = |n: usize| items[n].json.len() * 4 > first.json.len() * 7;
    group[1..]
        .iter()
        .copied()
        .find(|&n| own(n) && !initialism(n) && !listing(&items[n]) && fuller(n))
        .unwrap_or(group[0])
}
