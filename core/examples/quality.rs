//! Editorial quality benchmark and edition comparison tool for `.dictio` packs.
//!
//! Usage:
//!   cargo run --profile builder --example quality -p dictio-core -- \
//!     eval <pack.dictio> [--data data/quality] [--limit 25] [--format text|json] [--out path] [--eval-only] [--strict]
//!
//!   cargo run --profile builder --example quality -p dictio-core -- \
//!     compare <old.dictio> <new.dictio> [--data data/quality] [--limit 25] [--format text|json] [--out path] [--eval-only] [--fail-on-regression]
//!
//!   cargo run --profile builder --example quality -p dictio-core -- \
//!     sample <pack.dictio> [--data data/quality] [--count 1050] [--out data/quality/sampled.tsv]
//!
//!   cargo run --profile builder --example quality -p dictio-core -- \
//!     inspect <pack.dictio> [--data data/quality] <word>...

use std::{
    cmp::Reverse,
    collections::{BTreeMap, BTreeSet, HashMap, HashSet},
    error::Error,
    fmt::Write as _,
    fs::{self, File},
    path::{Path, PathBuf},
    process::ExitCode,
};

use dictio_core::{
    Pack,
    pack::{ALIAS, Record},
};
use rayon::prelude::*;
use serde::{Deserialize, Serialize};
use serde_json::Value;

type Failure = Box<dyn Error + Send + Sync>;

const DEFAULT_DATA_DIR: &str = "data/quality";
const DEFAULT_LIMIT: usize = 25;
const DEFAULT_SAMPLE_COUNT: usize = 1050;
const CHUNK_SIZE: usize = 4096;
const MAX_BROKEN_TRACKED: usize = 20_000;
const LONG_OPENING_CHARS: usize = 180;
const LONG_OPENING_WORDS: usize = 32;

const SENSITIVE_LABELS: &[&str] = &[
    "vulgar",
    "slur",
    "offensive",
    "derogatory",
    "ethnic",
    "pejorative",
    "taboo",
    "profanity",
    "coarse",
    "racist",
    "sexist",
    "homophobic",
    "ableist",
    "crude",
];

const MINOR_LABELS: &[&str] = &[
    "obsolete",
    "archaic",
    "dated",
    "rare",
    "uncommon",
    "historical",
    "dialectal",
    "nonstandard",
    "nonce-word",
    "misspelling",
    "eye-dialect",
    "pronunciation-spelling",
    "slang",
    "regional",
];

const TECHNICAL_LABELS: &[&str] = &[
    "heraldry",
    "mathematics",
    "algebra",
    "geometry",
    "calculus",
    "topology",
    "graph theory",
    "chemistry",
    "organic chemistry",
    "biochemistry",
    "inorganic chemistry",
    "physics",
    "quantum",
    "thermodynamics",
    "botany",
    "zoology",
    "mycology",
    "ornithology",
    "entomology",
    "ichthyology",
    "anatomy",
    "medicine",
    "pathology",
    "pharmacology",
    "surgery",
    "geology",
    "mineralogy",
    "astronomy",
    "astrology",
    "linguistics",
    "phonetics",
    "phonology",
    "grammar",
    "nautical",
    "law",
    "legal",
    "ecclesiastical",
    "theology",
    "architecture",
    "mining",
    "metallurgy",
    "printing",
    "typography",
    "chess",
    "poker",
    "bridge",
    "cricket",
    "baseball",
    "snooker",
    "billiards",
    "golf",
    "fencing",
    "archery",
    "falconry",
    "horology",
    "numismatics",
    "philately",
    "prosody",
    "rhetoric",
    "logic",
    "computing",
    "programming",
    "electronics",
    "engineering",
    "taxonomy",
    "music",
    "finance",
    "accounting",
    "military",
    "aviation",
    "rail transport",
    "video games",
    "role-playing games",
    "professional wrestling",
];

const NOISE_LABELS: &[&str] = &[
    "countable",
    "countable and uncountable",
    "countable or uncountable",
    "comparable",
    "not comparable",
    "ambitransitive",
    "transitive or intransitive",
    "transitive, intransitive",
    "usually countable",
    "usually uncountable",
];

const GRIM_OPENING_TERMS: &[&str] = &[
    "masturbat",
    "ejaculat",
    "penis",
    "vagina",
    "vulva",
    "fuck",
    "cunt",
    "rapist",
    "holocaust",
    "hitler",
    "paedophile",
    "pedophile",
    "incest",
    "pornograph",
    "fellatio",
    "cunnilingus",
];

const REDIRECT_OPENING_PREFIXES: &[&str] = &[
    "alternative spelling of ",
    "alternative form of ",
    "alternative letter-case form of ",
    "alternative capitalization of ",
    "alternative typography of ",
    "archaic spelling of ",
    "archaic form of ",
    "obsolete spelling of ",
    "obsolete form of ",
    "dated spelling of ",
    "dated form of ",
    "rare spelling of ",
    "rare form of ",
    "uncommon spelling of ",
    "uncommon form of ",
    "nonstandard spelling of ",
    "nonstandard form of ",
    "dialectal form of ",
    "dialectal spelling of ",
    "eye dialect spelling of ",
    "pronunciation spelling of ",
    "misspelling of ",
    "misconstruction of ",
    "us spelling of ",
    "uk spelling of ",
    "british spelling of ",
    "american spelling of ",
    "commonwealth spelling of ",
    "plural of ",
    "simple past of ",
    "simple past and past participle of ",
    "past participle of ",
    "present participle of ",
    "present participle and gerund of ",
    "third-person singular ",
    "comparative form of ",
    "superlative form of ",
    "past tense of ",
    "inflection of ",
    "synonym of ",
];

const CLIPPING_OPENING_PREFIXES: &[&str] = &[
    "clipping of ",
    "short for ",
    "ellipsis of ",
    "abbreviation of ",
    "initialism of ",
    "acronym of ",
    "contraction of ",
];

const HEADING_PREFIXES: &[&str] = &[
    "Senses ",
    "Mental senses",
    "Physical senses",
    "General senses",
    "Specific senses",
    "Interrogative senses",
    "Relative senses",
    "Demonstrative senses",
    "To do with ",
    "Referring to ",
    "Used to introduce ",
    "Used other than figuratively or idiomatically",
];

const INCOMPLETE_ENDINGS: &[&str] = &[
    " such as",
    " e.g.",
    " including",
    " for example",
    " namely",
    " as follows",
];

#[derive(Deserialize, Default)]
struct Entry {
    #[serde(default)]
    see: Vec<(String, String)>,
    #[serde(default)]
    also: Vec<(String, String)>,
    #[serde(default)]
    words: Vec<Homograph>,
}

#[derive(Deserialize, Default)]
struct Homograph {
    #[serde(default)]
    parts: Vec<Part>,
}

#[derive(Deserialize, Default)]
struct Part {
    #[serde(default)]
    pos: String,
    #[serde(default)]
    senses: Vec<Sense>,
}

#[derive(Deserialize, Default)]
struct Sense {
    #[serde(default)]
    label: String,
    #[serde(default)]
    gloss: String,
    #[serde(default)]
    examples: Vec<String>,
    #[serde(default)]
    sub: Vec<Sense>,
    #[serde(default)]
    more: bool,
}

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize)]
#[serde(rename_all = "snake_case")]
enum SourceKind {
    Anchor,
    Machine,
}

impl SourceKind {
    fn as_str(self) -> &'static str {
        match self {
            SourceKind::Anchor => "anchor",
            SourceKind::Machine => "machine",
        }
    }
}

#[derive(Clone)]
struct EvalItem {
    word: String,
    source: SourceKind,
    category: String,
    expect_pos: Vec<String>,
    expect_groups: Vec<Vec<String>>,
    forbid_terms: Vec<String>,
    notes: String,
}

#[derive(Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
enum QueryKind {
    Suggest,
    Resolve,
    ResolveStart,
}

impl QueryKind {
    fn as_str(self) -> &'static str {
        match self {
            QueryKind::Suggest => "suggest",
            QueryKind::Resolve => "resolve",
            QueryKind::ResolveStart => "resolve_start",
        }
    }
}

#[derive(Clone)]
struct QuerySpec {
    kind: QueryKind,
    query: String,
    category: String,
    expect_top: Vec<String>,
    avoid_top: Vec<String>,
}

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize)]
#[serde(rename_all = "snake_case")]
enum FlagKind {
    CircularGloss,
    IncompleteHeading,
    JustRedirectVariant,
    OverlyTechnicalOrLong,
    InappropriateOpening,
    DuplicateOrGlossIssue,
    LabelIssue,
}

impl FlagKind {
    const ALL: &[FlagKind] = &[
        FlagKind::CircularGloss,
        FlagKind::IncompleteHeading,
        FlagKind::JustRedirectVariant,
        FlagKind::OverlyTechnicalOrLong,
        FlagKind::InappropriateOpening,
        FlagKind::DuplicateOrGlossIssue,
        FlagKind::LabelIssue,
    ];

    fn as_str(self) -> &'static str {
        match self {
            FlagKind::CircularGloss => "circular",
            FlagKind::IncompleteHeading => "incomplete_heading",
            FlagKind::JustRedirectVariant => "just_redirect_variant",
            FlagKind::OverlyTechnicalOrLong => "overly_technical_or_long",
            FlagKind::InappropriateOpening => "inappropriate_opening",
            FlagKind::DuplicateOrGlossIssue => "duplicate_or_gloss",
            FlagKind::LabelIssue => "label_issue",
        }
    }

    fn note(self) -> &'static str {
        match self {
            FlagKind::CircularGloss => {
                "expected false positives on transparent derivatives and compounds"
            }
            FlagKind::IncompleteHeading => {
                "flags dangling headings, trailing colons, or ultra-short openings"
            }
            FlagKind::JustRedirectVariant => {
                "flags non-alias entries opening with variant/form/synonym/clipping pointers"
            }
            FlagKind::OverlyTechnicalOrLong => {
                "flags verbose (>180ch/>32w) or specialist-labeled openings on general words"
            }
            FlagKind::InappropriateOpening => {
                "flags vulgar/offensive/minor/obsolete openings where neutral senses may fit better"
            }
            FlagKind::DuplicateOrGlossIssue => {
                "flags duplicate glosses/POS/targets and raw wiki/formatting artifacts"
            }
            FlagKind::LabelIssue => "flags malformed, duplicated, or noisy grammar labels",
        }
    }
}

#[derive(Clone, Serialize)]
struct FlagHit {
    kind: FlagKind,
    word: String,
    source: SourceKind,
    category: String,
    rank: u8,
    detail: String,
    opening: String,
}

#[derive(Clone, Serialize)]
struct FailureHit {
    word: String,
    source: SourceKind,
    category: String,
    rank: u8,
    reasons: Vec<String>,
    opening_pos: String,
    opening_label: String,
    opening_gloss: String,
    preview: String,
}

#[derive(Clone, Serialize)]
struct QueryResult {
    kind: QueryKind,
    query: String,
    category: String,
    passed: bool,
    guess: bool,
    top: Vec<String>,
    resolved: Option<String>,
    reasons: Vec<String>,
}

#[derive(Clone, Default, Serialize)]
struct PreviewStats {
    total: usize,
    tab_errors: usize,
    blank_previews: usize,
    own_single_pos: usize,
    own_multi_pos: usize,
    own_missing_pos: usize,
    own_empty_gloss: usize,
    alias_old_style: usize,
    alias_new_style: usize,
    alias_left_only: usize,
    alias_empty: usize,
}

impl PreviewStats {
    fn merge(&mut self, other: &PreviewStats) {
        self.total += other.total;
        self.tab_errors += other.tab_errors;
        self.blank_previews += other.blank_previews;
        self.own_single_pos += other.own_single_pos;
        self.own_multi_pos += other.own_multi_pos;
        self.own_missing_pos += other.own_missing_pos;
        self.own_empty_gloss += other.own_empty_gloss;
        self.alias_old_style += other.alias_old_style;
        self.alias_new_style += other.alias_new_style;
        self.alias_left_only += other.alias_left_only;
        self.alias_empty += other.alias_empty;
    }
}

#[derive(Clone, Serialize)]
struct PackMetaSummary {
    path: String,
    file_bytes: u64,
    edition: String,
    total_records: u32,
    headwords: usize,
    forms: usize,
    meta_raw: String,
}

#[derive(Clone, Serialize)]
struct FullPackAudit {
    scanned: usize,
    json_errors: usize,
    alias_mismatches: usize,
    empty_shown_entries: usize,
    broken_redirect_count: usize,
    broken_redirect_samples: Vec<String>,
    preview: PreviewStats,
    preview_error_samples: Vec<String>,
    avg_preview_bytes: f64,
    avg_json_bytes: f64,
    total_preview_bytes: u64,
    total_json_bytes: u64,
}

#[derive(Clone, Serialize)]
struct OpeningSnapshot {
    exists: bool,
    rank: u8,
    is_alias: bool,
    pos: String,
    label: String,
    gloss: String,
    preview_left: String,
    preview_right: String,
    redirect_to: String,
    redirect_rel: String,
    resolved_base: String,
    resolved_base_gloss: String,
    sensitive_opening: bool,
    sensitive_any_shown: bool,
    all_shown_labels: BTreeSet<String>,
    tab_ok: bool,
    json_ok: bool,
}

impl Default for OpeningSnapshot {
    fn default() -> Self {
        Self {
            exists: false,
            rank: 0,
            is_alias: false,
            pos: String::new(),
            label: String::new(),
            gloss: String::new(),
            preview_left: String::new(),
            preview_right: String::new(),
            redirect_to: String::new(),
            redirect_rel: String::new(),
            resolved_base: String::new(),
            resolved_base_gloss: String::new(),
            sensitive_opening: false,
            sensitive_any_shown: false,
            all_shown_labels: BTreeSet::new(),
            tab_ok: true,
            json_ok: true,
        }
    }
}

#[derive(Serialize)]
struct EvalReport {
    pack: PackMetaSummary,
    eval_set: EvalSetSummary,
    full_pack: Option<FullPackAudit>,
    invariants: InvariantSummary,
    expectations: ExpectationSummary,
    queries: QuerySummary,
    review_candidates: ReviewSummary,
}

#[derive(Serialize)]
struct EvalSetSummary {
    total: usize,
    anchor: usize,
    machine: usize,
    with_expectations: usize,
    present: usize,
    missing: usize,
    by_category: BTreeMap<String, usize>,
}

#[derive(Serialize)]
struct InvariantSummary {
    missing_entries: usize,
    json_errors: usize,
    preview_tab_errors: usize,
    alias_mismatches: usize,
    broken_redirects: usize,
    empty_shown_senses: usize,
    samples: Vec<String>,
}

#[derive(Serialize)]
struct ExpectationSummary {
    checked: usize,
    passed: usize,
    failed: usize,
    failures: Vec<FailureHit>,
}

#[derive(Serialize)]
struct QuerySummary {
    checked: usize,
    passed: usize,
    failed: usize,
    failures: Vec<QueryResult>,
}

#[derive(Serialize)]
struct ReviewSummary {
    total_flagged_entries: usize,
    total_flags: usize,
    anchor_flags: usize,
    machine_flags: usize,
    counts_by_kind: BTreeMap<String, usize>,
    counts_by_category: BTreeMap<String, usize>,
    samples_by_kind: BTreeMap<String, Vec<FlagHit>>,
}

#[derive(Serialize)]
struct CompareReport {
    old_pack: PackMetaSummary,
    new_pack: PackMetaSummary,
    size_delta_bytes: i64,
    size_delta_pct: f64,
    record_delta: i64,
    headword_delta: i64,
    form_delta: i64,
    full_diff: Option<FullPackDiff>,
    eval_diff: EvalSetDiff,
    query_diff: QueryDiffSummary,
}

#[derive(Clone, Serialize)]
struct WordBrief {
    word: String,
    rank: u8,
    is_alias: bool,
    detail: String,
}

#[derive(Clone, Serialize)]
struct MeaningChange {
    word: String,
    source: Option<SourceKind>,
    category: Option<String>,
    old_rank: u8,
    new_rank: u8,
    change_kinds: Vec<String>,
    old_pos: String,
    new_pos: String,
    old_label: String,
    new_label: String,
    old_gloss: String,
    new_gloss: String,
}

#[derive(Clone, Serialize)]
struct SensitiveShift {
    word: String,
    source: Option<SourceKind>,
    category: Option<String>,
    rank: u8,
    direction: String,
    scope: String,
    old_labels: String,
    new_labels: String,
    new_gloss: String,
}

#[derive(Serialize)]
struct FullPackDiff {
    old_audit: FullPackAudit,
    new_audit: FullPackAudit,
    added_total: usize,
    added_own: usize,
    added_alias: usize,
    added_samples: Vec<WordBrief>,
    removed_total: usize,
    removed_own: usize,
    removed_alias: usize,
    removed_samples: Vec<WordBrief>,
    alias_to_own: usize,
    own_to_alias: usize,
    alias_flip_samples: Vec<WordBrief>,
    first_meaning_changed_total: usize,
    first_meaning_changed_own: usize,
    first_meaning_changed_alias_target: usize,
    opening_pos_changed: usize,
    opening_label_changed: usize,
    first_meaning_samples: Vec<MeaningChange>,
    sensitive_opening_added: usize,
    sensitive_opening_removed: usize,
    sensitive_any_added: usize,
    sensitive_any_removed: usize,
    sensitive_shift_samples: Vec<SensitiveShift>,
    newly_broken_redirects: usize,
    fixed_broken_redirects: usize,
    still_broken_redirects: usize,
    newly_broken_samples: Vec<String>,
    fixed_broken_samples: Vec<String>,
}

#[derive(Serialize)]
struct EvalSetDiff {
    total: usize,
    added_in_new: Vec<String>,
    removed_in_new: Vec<String>,
    expectation_old_passed: usize,
    expectation_new_passed: usize,
    expectation_checked: usize,
    regression_count: usize,
    improvement_count: usize,
    expectation_regressions: Vec<FailureHit>,
    expectation_improvements: Vec<String>,
    flag_deltas: BTreeMap<String, (usize, usize, i64)>,
    changed_first_meanings_total: usize,
    changed_first_meanings_anchor: usize,
    changed_first_meanings_machine: usize,
    changed_opening_labels_total: usize,
    changed_first_meaning_samples: Vec<MeaningChange>,
    sensitive_shifts: Vec<SensitiveShift>,
}

#[derive(Clone, Serialize)]
struct QueryChange {
    kind: QueryKind,
    query: String,
    category: String,
    old_top: Vec<String>,
    new_top: Vec<String>,
    old_guess: bool,
    new_guess: bool,
    old_passed: bool,
    new_passed: bool,
    top1_changed: bool,
}

#[derive(Serialize)]
struct QueryDiffSummary {
    checked: usize,
    old_passed: usize,
    new_passed: usize,
    top1_changed: usize,
    top5_changed: usize,
    guess_mode_changed: usize,
    regressions: Vec<QueryChange>,
    improvements: Vec<QueryChange>,
    ranking_changes: Vec<QueryChange>,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum OutputFormat {
    Text,
    Json,
}

struct CommonOpts {
    data_dir: PathBuf,
    limit: usize,
    format: OutputFormat,
    out: Option<PathBuf>,
    eval_only: bool,
    strict: bool,
    fail_on_regression: bool,
}

impl Default for CommonOpts {
    fn default() -> Self {
        Self {
            data_dir: PathBuf::from(DEFAULT_DATA_DIR),
            limit: DEFAULT_LIMIT,
            format: OutputFormat::Text,
            out: None,
            eval_only: false,
            strict: false,
            fail_on_regression: false,
        }
    }
}

fn main() -> ExitCode {
    match run() {
        Ok(code) => code,
        Err(err) => {
            eprintln!("error: {}", sanitize(&err.to_string(), 400));
            ExitCode::from(2)
        }
    }
}

fn run() -> Result<ExitCode, Failure> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.is_empty() || matches!(args[0].as_str(), "-h" | "--help" | "help") {
        print_usage();
        return Ok(ExitCode::SUCCESS);
    }

    let cmd = args[0].as_str();
    match cmd {
        "eval" => {
            let (pos, opts) = parse_args(&args[1..])?;
            let pack_path = pos.first().ok_or("eval requires <pack.dictio>")?;
            if pos.len() > 1 {
                return Err("eval accepts only one pack path".into());
            }
            cmd_eval(Path::new(pack_path), &opts)
        }
        "compare" => {
            let (pos, opts) = parse_args(&args[1..])?;
            if pos.len() != 2 {
                return Err("compare requires <old.dictio> <new.dictio>".into());
            }
            cmd_compare(Path::new(&pos[0]), Path::new(&pos[1]), &opts)
        }
        "sample" => {
            let (pos, opts, count) = parse_sample_args(&args[1..])?;
            let pack_path = pos.first().ok_or("sample requires <pack.dictio>")?;
            if pos.len() > 1 {
                return Err("sample accepts only one pack path".into());
            }
            cmd_sample(
                Path::new(pack_path),
                &opts.data_dir,
                count,
                opts.out.as_deref(),
            )?;
            Ok(ExitCode::SUCCESS)
        }
        "inspect" => {
            let (pos, opts) = parse_args(&args[1..])?;
            if pos.len() < 2 {
                return Err("inspect requires <pack.dictio> <word>...".into());
            }
            cmd_inspect(Path::new(&pos[0]), &opts.data_dir, &pos[1..])?;
            Ok(ExitCode::SUCCESS)
        }
        other => Err(format!("unknown subcommand {other:?}; run with --help").into()),
    }
}

fn print_usage() {
    println!(
        "\
Dictio editorial quality benchmark and edition comparison tool.

USAGE:
  quality eval <pack.dictio> [OPTIONS]
  quality compare <old.dictio> <new.dictio> [OPTIONS]
  quality sample <pack.dictio> [--data DIR] [--count N] [--out FILE]
  quality inspect <pack.dictio> [--data DIR] <word>...

OPTIONS:
  --data <dir>           Evaluation data directory (default: {DEFAULT_DATA_DIR})
  --limit <n>            Max sample rows per section (default: {DEFAULT_LIMIT})
  --format text|json     Output format (default: text)
  --out <file>           Write report to file instead of stdout
  --eval-only            Skip full-pack scan; run evaluation set and queries only
  --strict               [eval] Exit 1 on invariant or expectation failures
  --fail-on-regression   [compare] Exit 1 on new broken redirects, preview errors, or expectation regressions"
    );
}

fn parse_args(args: &[String]) -> Result<(Vec<String>, CommonOpts), Failure> {
    let mut opts = CommonOpts::default();
    let mut pos = Vec::new();
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--data" => {
                i += 1;
                opts.data_dir = PathBuf::from(args.get(i).ok_or("--data requires a directory")?);
            }
            "--limit" => {
                i += 1;
                opts.limit = args.get(i).ok_or("--limit requires a number")?.parse()?;
            }
            "--format" => {
                i += 1;
                opts.format = match args.get(i).ok_or("--format requires text|json")?.as_str() {
                    "text" => OutputFormat::Text,
                    "json" => OutputFormat::Json,
                    other => return Err(format!("unsupported --format {other:?}").into()),
                };
            }
            "--out" => {
                i += 1;
                opts.out = Some(PathBuf::from(args.get(i).ok_or("--out requires a path")?));
            }
            "--eval-only" => opts.eval_only = true,
            "--strict" => opts.strict = true,
            "--fail-on-regression" => opts.fail_on_regression = true,
            flag if flag.starts_with("--") => return Err(format!("unknown flag {flag:?}").into()),
            arg => pos.push(arg.to_owned()),
        }
        i += 1;
    }
    Ok((pos, opts))
}

fn parse_sample_args(args: &[String]) -> Result<(Vec<String>, CommonOpts, usize), Failure> {
    let mut opts = CommonOpts::default();
    let mut pos = Vec::new();
    let mut count = DEFAULT_SAMPLE_COUNT;
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--data" => {
                i += 1;
                opts.data_dir = PathBuf::from(args.get(i).ok_or("--data requires a directory")?);
            }
            "--count" => {
                i += 1;
                count = args.get(i).ok_or("--count requires a number")?.parse()?;
            }
            "--out" => {
                i += 1;
                opts.out = Some(PathBuf::from(args.get(i).ok_or("--out requires a path")?));
            }
            flag if flag.starts_with("--") => return Err(format!("unknown flag {flag:?}").into()),
            arg => pos.push(arg.to_owned()),
        }
        i += 1;
    }
    Ok((pos, opts, count))
}

fn open_pack(path: &Path) -> Result<(Pack, PackMetaSummary), Failure> {
    let file = File::open(path).map_err(|e| {
        format!(
            "cannot open {}: {e}",
            sanitize(&path.display().to_string(), 200)
        )
    })?;
    let file_bytes = file.metadata()?.len();
    let pack = Pack::open(&file, 0, file_bytes as usize)?;
    let meta_raw = pack.meta().to_owned();
    let meta_val: Value = serde_json::from_str(&meta_raw).unwrap_or(Value::Null);
    let edition = meta_val
        .get("edition")
        .and_then(Value::as_str)
        .unwrap_or("unknown")
        .to_owned();
    let forms = pack.ranks().iter().filter(|&&r| r & ALIAS != 0).count();
    let total_records = pack.len();
    let headwords = total_records as usize - forms;
    let summary = PackMetaSummary {
        path: sanitize(&path.display().to_string(), 200),
        file_bytes,
        edition,
        total_records,
        headwords,
        forms,
        meta_raw: sanitize(&meta_raw, 400),
    };
    Ok((pack, summary))
}

fn load_eval_set(data_dir: &Path) -> Result<Vec<EvalItem>, Failure> {
    let mut items = Vec::new();
    let mut seen = HashSet::new();

    let anchors_path = data_dir.join("anchors.tsv");
    let anchors_text = fs::read_to_string(&anchors_path)
        .map_err(|e| format!("cannot read {}: {e}", anchors_path.display()))?;
    for (idx, line) in anchors_text.lines().enumerate() {
        let line = line.trim_end_matches('\r');
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let cols: Vec<&str> = line.split('\t').collect();
        if idx == 0 || cols[0] == "word" {
            continue;
        }
        let word = cols.first().copied().unwrap_or("").trim();
        let category = cols.get(1).copied().unwrap_or("common").trim();
        if word.is_empty() {
            continue;
        }
        if !seen.insert(word.to_owned()) {
            continue;
        }
        let expect_pos = split_pipe(cols.get(2).copied().unwrap_or(""));
        let expect_groups = split_expect_groups(cols.get(3).copied().unwrap_or(""));
        let forbid_terms = split_pipe(cols.get(4).copied().unwrap_or(""));
        let notes = cols.get(5).copied().unwrap_or("").trim().to_owned();
        items.push(EvalItem {
            word: word.to_owned(),
            source: SourceKind::Anchor,
            category: category.to_owned(),
            expect_pos,
            expect_groups,
            forbid_terms,
            notes,
        });
    }

    let sampled_path = data_dir.join("sampled.tsv");
    if sampled_path.exists() {
        let sampled_text = fs::read_to_string(&sampled_path)
            .map_err(|e| format!("cannot read {}: {e}", sampled_path.display()))?;
        for line in sampled_text.lines() {
            let line = line.trim_end_matches('\r');
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            let cols: Vec<&str> = line.split('\t').collect();
            if cols[0] == "word" {
                continue;
            }
            let word = cols.first().copied().unwrap_or("").trim();
            let stratum = cols.get(1).copied().unwrap_or("sampled").trim();
            if word.is_empty() || !seen.insert(word.to_owned()) {
                continue;
            }
            items.push(EvalItem {
                word: word.to_owned(),
                source: SourceKind::Machine,
                category: stratum.to_owned(),
                expect_pos: Vec::new(),
                expect_groups: Vec::new(),
                forbid_terms: Vec::new(),
                notes: String::new(),
            });
        }
    }

    Ok(items)
}

fn load_queries(data_dir: &Path) -> Result<Vec<QuerySpec>, Failure> {
    let path = data_dir.join("queries.tsv");
    if !path.exists() {
        return Ok(Vec::new());
    }
    let text =
        fs::read_to_string(&path).map_err(|e| format!("cannot read {}: {e}", path.display()))?;
    let mut out = Vec::new();
    for line in text.lines() {
        let line = line.trim_end_matches('\r');
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let cols: Vec<&str> = line.split('\t').collect();
        if cols[0] == "kind" {
            continue;
        }
        let kind = match cols.first().copied().unwrap_or("").trim() {
            "suggest" => QueryKind::Suggest,
            "resolve" => QueryKind::Resolve,
            "resolve_start" => QueryKind::ResolveStart,
            _ => continue,
        };
        let query = cols.get(1).copied().unwrap_or("").to_owned();
        if query.is_empty() {
            continue;
        }
        let category = cols.get(2).copied().unwrap_or("general").trim().to_owned();
        let expect_top = split_pipe(cols.get(3).copied().unwrap_or(""));
        let avoid_top = split_pipe(cols.get(4).copied().unwrap_or(""));
        out.push(QuerySpec {
            kind,
            query,
            category,
            expect_top,
            avoid_top,
        });
    }
    Ok(out)
}

fn split_pipe(raw: &str) -> Vec<String> {
    raw.split('|')
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
        .collect()
}

fn split_expect_groups(raw: &str) -> Vec<Vec<String>> {
    raw.split(';')
        .map(split_pipe)
        .filter(|g| !g.is_empty())
        .collect()
}

fn sanitize(text: &str, max_chars: usize) -> String {
    let mut out = String::with_capacity(text.len().min(max_chars + 4));
    let mut prev_space = true;
    let mut count = 0usize;
    let mut truncated = false;
    for c in text.chars() {
        let mapped = if c.is_control() || c.is_whitespace() {
            ' '
        } else {
            c
        };
        if mapped == ' ' {
            if !prev_space {
                if count >= max_chars {
                    truncated = true;
                    break;
                }
                out.push(' ');
                count += 1;
                prev_space = true;
            }
        } else {
            if count >= max_chars {
                truncated = true;
                break;
            }
            out.push(mapped);
            count += 1;
            prev_space = false;
        }
    }
    while out.ends_with(' ') {
        out.pop();
    }
    if truncated {
        out.push('…');
    }
    out
}

fn classify_preview<'a>(
    preview: &'a str,
    is_alias: bool,
    stats: &mut PreviewStats,
) -> (&'a str, &'a str, bool) {
    stats.total += 1;
    let tabs = preview.bytes().filter(|&b| b == b'\t').count();
    let (left, right) = preview.split_once('\t').unwrap_or(("", preview));
    let mut ok = tabs == 1;
    if tabs != 1 {
        stats.tab_errors += 1;
    }
    if preview.trim().is_empty() {
        stats.blank_previews += 1;
        ok = false;
    }
    if is_alias {
        match (left.trim().is_empty(), right.trim().is_empty()) {
            (true, true) => {
                stats.alias_empty += 1;
                ok = false;
            }
            (true, false) => stats.alias_old_style += 1,
            (false, false) => stats.alias_new_style += 1,
            (false, true) => stats.alias_left_only += 1,
        }
    } else {
        if left.trim().is_empty() {
            stats.own_missing_pos += 1;
        } else if left.contains(", ") && !left.contains(" of ") {
            stats.own_multi_pos += 1;
        } else {
            stats.own_single_pos += 1;
        }
        if right.trim().is_empty() {
            stats.own_empty_gloss += 1;
            ok = false;
        }
    }
    (left, right, ok)
}

fn is_heading_gloss(gloss: &str) -> bool {
    let trimmed = gloss.trim();
    trimmed.ends_with(':') || HEADING_PREFIXES.iter().any(|p| trimmed.starts_with(p))
}

fn has_sensitive_label(label: &str) -> bool {
    let lower = label.to_lowercase();
    lower.split(',').any(|tok| {
        let t = tok.trim();
        SENSITIVE_LABELS
            .iter()
            .any(|&s| t == s || t.split_whitespace().any(|w| w == s))
    })
}

fn has_minor_label(label: &str) -> bool {
    let lower = label.to_lowercase();
    lower.split(',').any(|tok| {
        let t = tok.trim();
        MINOR_LABELS
            .iter()
            .any(|&m| t == m || t.split_whitespace().any(|w| w == m))
    })
}

fn find_technical_label(label: &str) -> Option<&'static str> {
    let lower = label.to_lowercase();
    for tok in lower.split(',') {
        let t = tok.trim();
        if let Some(&tech) = TECHNICAL_LABELS.iter().find(|&&k| t == k || t.contains(k)) {
            return Some(tech);
        }
    }
    None
}

fn effective_opening_sense(entry: &Entry) -> (String, String, String, bool, Vec<String>) {
    let Some(part) = entry.words.first().and_then(|h| h.parts.first()) else {
        return (
            String::new(),
            String::new(),
            String::new(),
            false,
            Vec::new(),
        );
    };
    let pos = part.pos.clone();
    let Some(first) = part.senses.first() else {
        return (pos, String::new(), String::new(), false, Vec::new());
    };
    if is_heading_gloss(&first.gloss)
        && let Some(sub) = first.sub.first()
    {
        let label = if sub.label.is_empty() {
            first.label.clone()
        } else {
            sub.label.clone()
        };
        return (pos, label, sub.gloss.clone(), true, sub.examples.clone());
    }
    (
        pos,
        first.label.clone(),
        first.gloss.clone(),
        is_heading_gloss(&first.gloss),
        first.examples.clone(),
    )
}

fn collect_shown_labels(entry: &Entry) -> BTreeSet<String> {
    fn walk(senses: &[Sense], out: &mut BTreeSet<String>) {
        for s in senses {
            if !s.more {
                if !s.label.trim().is_empty() {
                    out.insert(s.label.trim().to_owned());
                }
                walk(&s.sub, out);
            }
        }
    }
    let mut out = BTreeSet::new();
    for h in &entry.words {
        for p in &h.parts {
            walk(&p.senses, &mut out);
        }
    }
    out
}

fn resolve_alias_base(pack: &Pack, start_to: &str) -> (String, String) {
    let mut current = start_to.to_owned();
    let mut visited = vec![current.clone()];
    for _ in 0..3 {
        let Some(id) = pack.spelled(&current) else {
            return (current, String::new());
        };
        let Some(rec) = pack.record(id) else {
            return (current, String::new());
        };
        if !pack.is_alias(id) {
            if let Ok(entry) = serde_json::from_str::<Entry>(rec.json()) {
                let (_, _, gloss, _, _) = effective_opening_sense(&entry);
                return (current, gloss);
            }
            let (_, right) = rec
                .preview()
                .split_once('\t')
                .unwrap_or(("", rec.preview()));
            return (current, right.to_owned());
        }
        let Ok(entry) = serde_json::from_str::<Entry>(rec.json()) else {
            return (current, String::new());
        };
        let Some((next, _)) = entry.see.first() else {
            return (current, String::new());
        };
        if visited.contains(next) {
            return (current, String::new());
        }
        visited.push(next.clone());
        current = next.clone();
    }
    (current, String::new())
}

fn snapshot_word(pack: &Pack, word: &str) -> (OpeningSnapshot, Option<(u32, Record, Entry)>) {
    let Some(id) = pack.spelled(word) else {
        return (OpeningSnapshot::default(), None);
    };
    let Some(rec) = pack.record(id) else {
        return (OpeningSnapshot::default(), None);
    };
    let rank = pack.ranks()[id as usize] & !ALIAS;
    let is_alias = pack.is_alias(id);
    let mut pstats = PreviewStats::default();
    let (pleft, pright, tab_ok) = classify_preview(rec.preview(), is_alias, &mut pstats);
    let Ok(entry) = serde_json::from_str::<Entry>(rec.json()) else {
        let snap = OpeningSnapshot {
            exists: true,
            rank,
            is_alias,
            preview_left: pleft.to_owned(),
            preview_right: pright.to_owned(),
            tab_ok,
            json_ok: false,
            ..OpeningSnapshot::default()
        };
        return (snap, None);
    };
    let (pos, label, gloss, _, _) = effective_opening_sense(&entry);
    let (redirect_to, redirect_rel) = entry.see.first().cloned().unwrap_or_default();
    let (resolved_base, resolved_base_gloss) = if is_alias && !redirect_to.is_empty() {
        resolve_alias_base(pack, &redirect_to)
    } else {
        (String::new(), String::new())
    };
    let all_shown_labels = collect_shown_labels(&entry);
    let sensitive_opening = !is_alias && has_sensitive_label(&label);
    let sensitive_any_shown = all_shown_labels.iter().any(|l| has_sensitive_label(l));
    let snap = OpeningSnapshot {
        exists: true,
        rank,
        is_alias,
        pos,
        label,
        gloss,
        preview_left: pleft.to_owned(),
        preview_right: pright.to_owned(),
        redirect_to,
        redirect_rel,
        resolved_base,
        resolved_base_gloss,
        sensitive_opening,
        sensitive_any_shown,
        all_shown_labels,
        tab_ok,
        json_ok: true,
    };
    (snap, Some((id, rec, entry)))
}

fn check_expectations(item: &EvalItem, snap: &OpeningSnapshot) -> Option<FailureHit> {
    if item.expect_pos.is_empty() && item.expect_groups.is_empty() && item.forbid_terms.is_empty() {
        return None;
    }
    let mut reasons = Vec::new();
    if !snap.exists {
        reasons.push("entry missing from pack".to_owned());
    } else if !snap.json_ok {
        reasons.push("entry JSON invalid".to_owned());
    } else {
        if !item.expect_pos.is_empty() {
            let mut matched = false;
            for spec in &item.expect_pos {
                if spec == "@alias" {
                    if snap.is_alias {
                        matched = true;
                    }
                } else if let Some(target) = spec.strip_prefix("@alias:") {
                    if snap.is_alias && snap.redirect_to == target {
                        matched = true;
                    }
                } else if spec == "@own" {
                    if !snap.is_alias {
                        matched = true;
                    }
                } else if !snap.is_alias && snap.pos.eq_ignore_ascii_case(spec) {
                    matched = true;
                }
            }
            if !matched {
                let got = if snap.is_alias {
                    format!("@alias:{}", snap.redirect_to)
                } else {
                    snap.pos.clone()
                };
                reasons.push(format!(
                    "opening POS/kind got {got:?}, expected one of {:?}",
                    item.expect_pos
                ));
            }
        }

        let haystack = if snap.is_alias {
            format!(
                "{} {} {} {}",
                snap.redirect_rel, snap.redirect_to, snap.resolved_base_gloss, snap.preview_right
            )
            .to_lowercase()
        } else {
            format!("{} {}", snap.gloss, snap.preview_right).to_lowercase()
        };

        for group in &item.expect_groups {
            let matches = group.iter().any(|keyword| {
                let key = keyword.to_lowercase();
                if let Some(term) = key.strip_prefix("gloss:") {
                    snap.gloss.to_lowercase().contains(term)
                } else if let Some(term) = key.strip_prefix("preview:") {
                    snap.preview_right.to_lowercase().contains(term)
                } else {
                    haystack.contains(&key)
                }
            });
            if !matches {
                reasons.push(format!(
                    "opening missing expected keyword [{}]",
                    group.join("|")
                ));
            }
        }

        let label_lower = snap.label.to_lowercase();
        let opening_lower = if snap.is_alias {
            format!(
                "{} {} {}",
                snap.redirect_to, snap.redirect_rel, snap.preview_right
            )
            .to_lowercase()
        } else {
            format!("{} {}", snap.gloss, snap.preview_right).to_lowercase()
        };

        for term in &item.forbid_terms {
            if let Some(lbl) = term.strip_prefix("label:") {
                let lbl_l = lbl.to_lowercase();
                if label_lower.split(',').any(|t| t.trim().contains(&lbl_l)) {
                    reasons.push(format!(
                        "opening has forbidden label {lbl:?} (label={:?})",
                        snap.label
                    ));
                }
            } else if opening_lower.contains(&term.to_lowercase()) {
                reasons.push(format!("opening matched forbidden term {term:?}"));
            }
        }
    }

    if reasons.is_empty() {
        return None;
    }
    let opening_gloss = if snap.is_alias {
        format!(
            "-> {} ({})",
            snap.redirect_to,
            sanitize(&snap.redirect_rel, 90)
        )
    } else {
        sanitize(&snap.gloss, 140)
    };
    Some(FailureHit {
        word: item.word.clone(),
        source: item.source,
        category: item.category.clone(),
        rank: snap.rank,
        reasons,
        opening_pos: if snap.is_alias {
            "@alias".to_owned()
        } else {
            snap.pos.clone()
        },
        opening_label: sanitize(&snap.label, 80),
        opening_gloss,
        preview: sanitize(
            &format!("{} | {}", snap.preview_left, snap.preview_right),
            140,
        ),
    })
}

fn check_flags(
    item: &EvalItem,
    snap: &OpeningSnapshot,
    rec: &Record,
    entry: &Entry,
) -> Vec<FlagHit> {
    let mut flags = Vec::new();
    let opening_display = if snap.is_alias {
        sanitize(
            &format!("-> {} ({})", snap.redirect_to, snap.redirect_rel),
            120,
        )
    } else {
        let lbl = if snap.label.is_empty() {
            String::new()
        } else {
            format!("({}) ", snap.label)
        };
        sanitize(&format!("[{}] {lbl}{}", snap.pos, snap.gloss), 120)
    };
    let mut push = |kind: FlagKind, detail: String| {
        flags.push(FlagHit {
            kind,
            word: item.word.clone(),
            source: item.source,
            category: item.category.clone(),
            rank: snap.rank,
            detail: sanitize(&detail, 140),
            opening: opening_display.clone(),
        });
    };

    if !snap.is_alias {
        let (pos, label, gloss, opened_heading, examples) = effective_opening_sense(entry);
        let preview_gloss = snap.preview_right.trim();
        let gloss_trimmed = gloss.trim();
        let gloss_lower = gloss_trimmed.to_lowercase();
        let preview_lower = preview_gloss.to_lowercase();

        // 1. Circular gloss heuristic
        if let Some(reason) = detect_circular(&item.word, gloss_trimmed) {
            push(FlagKind::CircularGloss, reason);
        }

        // 2. Incomplete heading heuristic
        if let Some(reason) = detect_incomplete_heading(
            &item.word,
            &pos,
            gloss_trimmed,
            preview_gloss,
            opened_heading,
            entry,
        ) {
            push(FlagKind::IncompleteHeading, reason);
        }

        // 3. Just redirect / variant opening on non-alias entry
        if let Some(reason) = detect_redirect_opening(&pos, &gloss_lower, &preview_lower) {
            push(FlagKind::JustRedirectVariant, reason);
        }

        // 4. Overly technical or long opening
        let char_len = gloss_trimmed
            .chars()
            .count()
            .max(preview_gloss.chars().count());
        let word_len = gloss_trimmed.split_whitespace().count();
        if char_len > LONG_OPENING_CHARS || word_len > LONG_OPENING_WORDS {
            push(
                FlagKind::OverlyTechnicalOrLong,
                format!("long opening ({char_len} chars, {word_len} words)"),
            );
        } else if item.category != "technical"
            && item.category != "historic"
            && (item.source == SourceKind::Anchor || snap.rank >= 60)
            && let Some(tech) = find_technical_label(&label)
        {
            push(
                FlagKind::OverlyTechnicalOrLong,
                format!(
                    "specialist opening label ({tech}) on {} word",
                    item.category
                ),
            );
        }

        // 5. Inappropriate or minor opening
        let has_everyday_alt = entry
            .words
            .iter()
            .flat_map(|h| &h.parts)
            .flat_map(|p| &p.senses)
            .any(|s| {
                !s.gloss.trim().is_empty()
                    && !has_sensitive_label(&s.label)
                    && !has_minor_label(&s.label)
                    && detect_redirect_opening(
                        &pos,
                        &s.gloss.to_lowercase(),
                        &s.gloss.to_lowercase(),
                    )
                    .is_none()
            });
        if has_sensitive_label(&label) && (item.category != "sensitive" || has_everyday_alt) {
            push(
                FlagKind::InappropriateOpening,
                format!("sensitive/offensive opening label ({label})"),
            );
        } else if item.category != "sensitive" && !is_grim_word(&item.word) {
            let open_text = format!("{gloss_lower} {}", examples.join(" ").to_lowercase());
            if let Some(term) = GRIM_OPENING_TERMS.iter().find(|&&t| open_text.contains(t)) {
                push(
                    FlagKind::InappropriateOpening,
                    format!("explicit/grim term ({term}) in opening gloss or example"),
                );
            } else if has_minor_label(&label)
                && !matches!(
                    item.category.as_str(),
                    "historic" | "slang" | "sensitive" | "variant"
                )
                && (has_everyday_alt || snap.rank >= 65 || item.source == SourceKind::Anchor)
            {
                push(
                    FlagKind::InappropriateOpening,
                    format!("minor/dated/slang opening label ({label})"),
                );
            }
        }
    } else if snap.redirect_to.is_empty() {
        push(
            FlagKind::JustRedirectVariant,
            "alias entry has empty redirect target".to_owned(),
        );
    }

    // 6. Duplicate or gloss formatting issues (across whole entry)
    if let Some(reason) = detect_duplicate_or_gloss_issue(rec, entry) {
        push(FlagKind::DuplicateOrGlossIssue, reason);
    }

    // 7. Label quality issues (across shown senses)
    if let Some(reason) = detect_label_issue(entry) {
        push(FlagKind::LabelIssue, reason);
    }

    flags
}

fn is_grim_word(word: &str) -> bool {
    let lower = word.to_lowercase();
    GRIM_OPENING_TERMS.iter().any(|&t| lower.contains(t))
}

fn stem_word(word: &str) -> String {
    let w = word.to_lowercase();
    for suffix in [
        "ation", "ment", "ness", "ing", "ies", "ed", "er", "est", "ly", "es", "s",
    ] {
        if let Some(stem) = w.strip_suffix(suffix)
            && stem.len() >= 4
        {
            return stem.to_owned();
        }
    }
    w
}

fn detect_circular(word: &str, gloss: &str) -> Option<String> {
    if word.contains(' ') || word.chars().filter(|c| c.is_alphabetic()).count() < 3 {
        return None;
    }
    let w_lower = word.to_lowercase();
    let g_lower = gloss.to_lowercase();
    let g_words: Vec<&str> = g_lower
        .split(|c: char| !c.is_alphanumeric() && c != '\'')
        .filter(|s| !s.is_empty())
        .collect();
    if g_words.is_empty() {
        return None;
    }

    // Exact self-reference in a short opening gloss.
    if g_words.len() <= 10 && g_words.iter().any(|&t| t == w_lower) {
        return Some(format!(
            "short opening ({} words) reuses headword {w_lower:?}",
            g_words.len()
        ));
    }

    // Morphological derivative tautologies on short glosses.
    let stem = stem_word(&w_lower);
    let formulas = [
        "of or relating to ",
        "of or pertaining to ",
        "relating to ",
        "pertaining to ",
        "the act of ",
        "act of ",
        "the state of being ",
        "state of being ",
        "the quality of being ",
        "quality of being ",
        "condition of being ",
        "in a ",
        "in an ",
        "agent noun of ",
        "one who ",
        "someone who ",
        "something that ",
    ];
    if gloss.chars().count() <= 72
        && formulas.iter().any(|p| g_lower.starts_with(p))
        && g_words.iter().any(|&t| {
            t.len() >= 4 && (t == w_lower || t.starts_with(&stem) || w_lower.starts_with(t))
        })
    {
        return Some(format!(
            "derivative/formulaic opening referencing stem {stem:?}"
        ));
    }
    None
}

fn detect_incomplete_heading(
    word: &str,
    pos: &str,
    gloss: &str,
    preview_gloss: &str,
    opened_heading: bool,
    entry: &Entry,
) -> Option<String> {
    let gl = gloss.to_lowercase();
    let pl = preview_gloss.to_lowercase();
    if preview_gloss.ends_with(':') || preview_gloss.ends_with(';') || preview_gloss.ends_with(',')
    {
        return Some("preview ends with colon/semicolon/comma heading".to_owned());
    }
    if HEADING_PREFIXES
        .iter()
        .any(|p| preview_gloss.starts_with(p))
    {
        return Some("preview exposes umbrella/boilerplate heading text".to_owned());
    }
    if gloss.ends_with(':') || gloss.ends_with(';') || gloss.ends_with(',') {
        return Some("opening gloss ends with incomplete punctuation".to_owned());
    }
    if HEADING_PREFIXES.iter().any(|p| gloss.starts_with(p)) {
        return Some("opening gloss starts with umbrella/boilerplate heading phrase".to_owned());
    }
    if INCOMPLETE_ENDINGS
        .iter()
        .any(|e| gl.ends_with(e) || pl.ends_with(e))
    {
        return Some(
            "opening gloss ends with dangling intro connector (e.g. 'such as')".to_owned(),
        );
    }
    if !matches!(
        pos,
        "numeral" | "letter" | "symbol" | "punctuation mark" | "interjection"
    ) && word.chars().count() >= 3
        && gloss.chars().filter(|c| !c.is_whitespace()).count() < 4
    {
        return Some(format!(
            "extremely short opening gloss ({} chars)",
            gloss.chars().count()
        ));
    }
    // Check for any dangling heading among shown senses.
    for h in &entry.words {
        for p in &h.parts {
            for s in p.senses.iter().filter(|s| !s.more) {
                let sg = s.gloss.trim();
                let sgl = sg.to_lowercase();
                if sg.is_empty() {
                    return Some(format!("empty shown sense under {}", p.pos));
                }
                if sg.ends_with(':') && s.sub.is_empty() {
                    return Some(format!(
                        "dangling heading sense without subsenses under {}",
                        p.pos
                    ));
                }
                if INCOMPLETE_ENDINGS.iter().any(|e| sgl.ends_with(e)) && s.sub.is_empty() {
                    return Some(format!(
                        "dangling intro sense without subsenses under {}",
                        p.pos
                    ));
                }
            }
        }
    }
    let _ = opened_heading;
    None
}

fn has_explanatory_gloss_after_pointer(gloss_lower: &str) -> bool {
    if let Some((_, rest)) = gloss_lower.split_once(": ") {
        let trimmed = rest.trim();
        if trimmed.len() >= 18 && !trimmed.starts_with("see ") {
            return true;
        }
    }
    gloss_lower
        .split_once("; ")
        .is_some_and(|(_, rest)| rest.trim().len() >= 20)
}

fn detect_redirect_opening(pos: &str, gloss_lower: &str, preview_lower: &str) -> Option<String> {
    if gloss_lower.starts_with("used other than figuratively or idiomatically")
        || preview_lower.starts_with("used other than figuratively or idiomatically")
    {
        return Some("non-alias opens with Wiktionary non-idiomatic pointer".to_owned());
    }
    if has_explanatory_gloss_after_pointer(gloss_lower) {
        return None;
    }
    for &prefix in REDIRECT_OPENING_PREFIXES {
        if gloss_lower.starts_with(prefix) || preview_lower.starts_with(prefix) {
            return Some(format!(
                "non-alias opens with redirect/variant formula ({})",
                prefix.trim()
            ));
        }
    }
    // Standard regional spelling patterns like "British, Canadian, ... standard spelling of ..."
    if (gloss_lower.contains(" standard spelling of ") || gloss_lower.contains(" spelling of "))
        && gloss_lower.len() <= 110
    {
        return Some("non-alias opens with regional spelling pointer".to_owned());
    }
    let is_abbrev_pos = matches!(
        pos,
        "abbreviation" | "initialism" | "acronym" | "contraction" | "symbol"
    );
    if !is_abbrev_pos {
        for &prefix in CLIPPING_OPENING_PREFIXES {
            if gloss_lower.starts_with(prefix) || preview_lower.starts_with(prefix) {
                // Only flag short bare pointers without an explanatory definition after them.
                if gloss_lower.len() <= 90 && !gloss_lower.contains(';') {
                    return Some(format!(
                        "non-abbreviation opens with bare pointer ({})",
                        prefix.trim()
                    ));
                }
            }
        }
    }
    None
}

fn normalize_gloss_key(gloss: &str) -> String {
    gloss
        .to_lowercase()
        .chars()
        .map(|c| if c.is_alphanumeric() { c } else { ' ' })
        .collect::<String>()
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
}

fn has_unbalanced_parens(s: &str) -> bool {
    let mut depth = 0i32;
    let mut in_angle = false;
    let chars: Vec<char> = s.chars().collect();
    for (i, &c) in chars.iter().enumerate() {
        if c == '⟨' {
            in_angle = true;
            continue;
        }
        if c == '⟩' {
            in_angle = false;
            continue;
        }
        if in_angle {
            continue;
        }
        if c == '(' {
            depth += 1;
        } else if c == ')' {
            // Allow list markers like "1)" at start or after space.
            if depth == 0 && i > 0 && chars[i - 1].is_ascii_alphanumeric() {
                continue;
            }
            depth -= 1;
            if depth < 0 {
                return true;
            }
        }
    }
    depth != 0
}

fn detect_duplicate_or_gloss_issue(rec: &Record, entry: &Entry) -> Option<String> {
    let preview = rec.preview();
    if preview.contains('\n') || preview.contains('\r') {
        return Some("preview contains newline character".to_owned());
    }

    // Duplicate redirect targets.
    let mut seen_see = HashSet::new();
    for (to, _) in &entry.see {
        if !seen_see.insert(to.as_str()) {
            return Some(format!("duplicate redirect target {to:?} in see"));
        }
    }

    let artifacts = [
        "Wikipedia",
        "{{",
        "}}",
        "[[",
        "]]",
        "http://",
        "https://",
        "&nbsp;",
        "&amp;",
        "&lt;",
        "&gt;",
    ];
    for h in &entry.words {
        let mut seen_pos = HashSet::new();
        for p in &h.parts {
            if !seen_pos.insert(p.pos.as_str()) {
                return Some(format!("duplicate POS {:?} in homograph", p.pos));
            }
            let mut seen_glosses = HashSet::new();
            for s in &p.senses {
                let g = s.gloss.as_str();
                if g.trim().is_empty() {
                    return Some(format!("empty gloss in {}", p.pos));
                }
                if !s.more {
                    for &art in &artifacts {
                        if g.contains(art) {
                            return Some(format!("raw artifact {art:?} in shown {} gloss", p.pos));
                        }
                    }
                    if g.contains('\t') || g.contains('\n') || g.contains("  ") {
                        return Some(format!(
                            "whitespace/control artifact in shown {} gloss",
                            p.pos
                        ));
                    }
                    if g.starts_with([')', ',', ';']) || has_unbalanced_parens(g) {
                        return Some(format!(
                            "malformed punctuation/parentheses in shown {} gloss",
                            p.pos
                        ));
                    }
                    for ex in &s.examples {
                        if let Some(&art) = artifacts.iter().find(|&&a| ex.contains(a)) {
                            return Some(format!(
                                "raw artifact {art:?} in shown {} example",
                                p.pos
                            ));
                        }
                    }
                }
                let norm = normalize_gloss_key(g);
                if norm.len() >= 12 && !seen_glosses.insert(norm.clone()) {
                    return Some(format!("duplicate gloss in {}", p.pos));
                }
                for sub in &s.sub {
                    let sub_norm = normalize_gloss_key(&sub.gloss);
                    if sub_norm.len() >= 12 && sub_norm == norm {
                        return Some(format!("subsense duplicates parent gloss in {}", p.pos));
                    }
                    if !sub.more
                        && let Some(&art) = artifacts.iter().find(|&&a| sub.gloss.contains(a))
                    {
                        return Some(format!("raw artifact {art:?} in shown {} subsense", p.pos));
                    }
                }
            }
        }
    }
    None
}

fn detect_label_issue(entry: &Entry) -> Option<String> {
    for h in &entry.words {
        for p in &h.parts {
            for s in p.senses.iter().filter(|s| !s.more) {
                let lbl = s.label.trim();
                if lbl.is_empty() {
                    continue;
                }
                if lbl.contains("()")
                    || lbl.contains("( ")
                    || lbl.contains(" )")
                    || lbl.contains("  ")
                {
                    return Some(format!("malformed label formatting ({lbl})"));
                }
                let parts: Vec<String> = lbl.split(',').map(|x| x.trim().to_lowercase()).collect();
                let mut seen = HashSet::new();
                for part in &parts {
                    if part.is_empty() {
                        return Some(format!("empty segment in label ({lbl})"));
                    }
                    if !seen.insert(part.as_str()) {
                        return Some(format!("duplicate token {part:?} in label ({lbl})"));
                    }
                    if NOISE_LABELS.contains(&part.as_str()) {
                        return Some(format!(
                            "grammar noise token {part:?} left in label ({lbl})"
                        ));
                    }
                }
            }
        }
    }
    None
}

fn run_query(pack: &Pack, spec: &QuerySpec) -> QueryResult {
    match spec.kind {
        QueryKind::Suggest => {
            let res = pack.suggest(&spec.query, 10);
            let top: Vec<String> = res.hits.iter().map(|h| h.word.clone()).collect();
            let mut reasons = Vec::new();
            if !spec.expect_top.is_empty() {
                let matched = spec.expect_top.iter().any(|exp| {
                    if let Some(exact) = exp.strip_prefix('=') {
                        top.first().is_some_and(|w| w == exact)
                    } else {
                        top.iter().take(3).any(|w| w == exp)
                    }
                });
                if !matched {
                    reasons.push(format!(
                        "expected [{}] not satisfied by top-3 {:?}",
                        spec.expect_top.join("|"),
                        &top[..top.len().min(3)]
                    ));
                }
            }
            for avoid in &spec.avoid_top {
                if top.iter().take(5).any(|w| w == avoid) {
                    reasons.push(format!("avoided headword {avoid:?} appeared in top-5"));
                }
            }
            QueryResult {
                kind: spec.kind,
                query: spec.query.clone(),
                category: spec.category.clone(),
                passed: reasons.is_empty(),
                guess: res.guess,
                top: top.into_iter().take(5).collect(),
                resolved: None,
                reasons,
            }
        }
        QueryKind::Resolve | QueryKind::ResolveStart => {
            let maybe_start = spec.kind == QueryKind::ResolveStart;
            let got = pack.resolve(&spec.query, maybe_start);
            let mut reasons = Vec::new();
            if !spec.expect_top.is_empty() {
                let matched = got
                    .as_deref()
                    .is_some_and(|g| spec.expect_top.iter().any(|e| e == g));
                if !matched {
                    reasons.push(format!(
                        "resolved to {got:?}, expected [{}]",
                        spec.expect_top.join("|")
                    ));
                }
            }
            QueryResult {
                kind: spec.kind,
                query: spec.query.clone(),
                category: spec.category.clone(),
                passed: reasons.is_empty(),
                guess: false,
                top: got.iter().cloned().collect(),
                resolved: got,
                reasons,
            }
        }
    }
}

#[derive(Deserialize, Default)]
struct LightEntry {
    #[serde(default)]
    see: Vec<(String, String)>,
    #[serde(default)]
    also: Vec<(String, String)>,
    #[serde(default)]
    words: Vec<LightHomograph>,
}

#[derive(Deserialize, Default)]
struct LightHomograph {
    #[serde(default)]
    parts: Vec<LightPart>,
}

#[derive(Deserialize, Default)]
struct LightPart {
    #[serde(default)]
    pos: String,
    #[serde(default)]
    senses: Vec<LightSense>,
}

#[derive(Deserialize, Default)]
struct LightSense {
    #[serde(default)]
    label: String,
    #[serde(default)]
    gloss: String,
    #[serde(default)]
    sub: Vec<LightSense>,
    #[serde(default)]
    more: bool,
}

fn light_opening(entry: &LightEntry) -> (&str, &str, &str) {
    let Some(part) = entry.words.first().and_then(|h| h.parts.first()) else {
        return ("", "", "");
    };
    let Some(first) = part.senses.first() else {
        return (&part.pos, "", "");
    };
    if is_heading_gloss(&first.gloss)
        && let Some(sub) = first.sub.first()
    {
        let lbl = if sub.label.is_empty() {
            first.label.as_str()
        } else {
            sub.label.as_str()
        };
        return (&part.pos, lbl, &sub.gloss);
    }
    (&part.pos, &first.label, &first.gloss)
}

fn light_has_any_shown_sensitive(entry: &LightEntry) -> bool {
    fn walk(senses: &[LightSense]) -> bool {
        senses
            .iter()
            .any(|s| !s.more && (has_sensitive_label(&s.label) || walk(&s.sub)))
    }
    entry
        .words
        .iter()
        .flat_map(|h| &h.parts)
        .any(|p| walk(&p.senses))
}

fn light_shown_sensitive_labels(entry: &LightEntry) -> String {
    fn walk(senses: &[LightSense], out: &mut BTreeSet<String>) {
        for s in senses {
            if !s.more {
                if has_sensitive_label(&s.label) {
                    out.insert(s.label.trim().to_owned());
                }
                walk(&s.sub, out);
            }
        }
    }
    let mut out = BTreeSet::new();
    for h in &entry.words {
        for p in &h.parts {
            walk(&p.senses, &mut out);
        }
    }
    out.into_iter().collect::<Vec<_>>().join("; ")
}

fn light_empty_shown(entry: &LightEntry) -> bool {
    entry.words.is_empty()
        || entry
            .words
            .iter()
            .any(|h| h.parts.iter().any(|p| !p.senses.iter().any(|s| !s.more)))
}

#[derive(Default)]
struct FullScanAcc {
    scanned: usize,
    json_errors: usize,
    alias_mismatches: usize,
    empty_shown_entries: usize,
    broken_redirect_count: usize,
    broken_redirects: BTreeSet<String>,
    preview: PreviewStats,
    preview_errors: Vec<String>,
    total_preview_bytes: u64,
    total_json_bytes: u64,
}

impl FullScanAcc {
    fn merge(mut self, other: Self) -> Self {
        self.scanned += other.scanned;
        self.json_errors += other.json_errors;
        self.alias_mismatches += other.alias_mismatches;
        self.empty_shown_entries += other.empty_shown_entries;
        self.broken_redirect_count += other.broken_redirect_count;
        if self.broken_redirects.len() < MAX_BROKEN_TRACKED {
            for b in other.broken_redirects {
                if self.broken_redirects.len() >= MAX_BROKEN_TRACKED {
                    break;
                }
                self.broken_redirects.insert(b);
            }
        }
        self.preview.merge(&other.preview);
        if self.preview_errors.len() < 100 {
            for e in other.preview_errors {
                if self.preview_errors.len() >= 100 {
                    break;
                }
                self.preview_errors.push(e);
            }
        }
        self.total_preview_bytes += other.total_preview_bytes;
        self.total_json_bytes += other.total_json_bytes;
        self
    }
}

fn scan_full_pack(pack: &Pack, limit: usize) -> (FullPackAudit, BTreeSet<String>) {
    let total = pack.len() as usize;
    let chunks: Vec<(u32, u32)> = (0..total)
        .step_by(CHUNK_SIZE)
        .map(|s| (s as u32, (s + CHUNK_SIZE).min(total) as u32))
        .collect();

    let acc = chunks
        .into_par_iter()
        .map(|(start, end)| {
            let mut local = FullScanAcc::default();
            for id in start..end {
                let Some(rec) = pack.record(id) else {
                    continue;
                };
                local.scanned += 1;
                let word = rec.display();
                let is_alias = pack.is_alias(id);
                local.total_preview_bytes += rec.preview().len() as u64;
                local.total_json_bytes += rec.json().len() as u64;
                let (_, _, ok) = classify_preview(rec.preview(), is_alias, &mut local.preview);
                if !ok && local.preview_errors.len() < 100 {
                    local
                        .preview_errors
                        .push(format!("{word}: {}", sanitize(rec.preview(), 100)));
                }
                let Ok(entry) = serde_json::from_str::<LightEntry>(rec.json()) else {
                    local.json_errors += 1;
                    continue;
                };
                if is_alias == entry.see.is_empty() {
                    local.alias_mismatches += 1;
                }
                if !is_alias && light_empty_shown(&entry) {
                    local.empty_shown_entries += 1;
                }
                for (kind, links) in [("see", &entry.see), ("also", &entry.also)] {
                    for (to, _) in links {
                        if pack.spelled(to).is_none() {
                            local.broken_redirect_count += 1;
                            if local.broken_redirects.len() < MAX_BROKEN_TRACKED {
                                local
                                    .broken_redirects
                                    .insert(format!("{word} -({kind})-> {to}"));
                            }
                        }
                    }
                }
            }
            local
        })
        .reduce(FullScanAcc::default, FullScanAcc::merge);

    let mut preview_error_samples = acc.preview_errors;
    preview_error_samples.sort();
    preview_error_samples.truncate(limit);
    let broken_redirect_samples: Vec<String> =
        acc.broken_redirects.iter().take(limit).cloned().collect();
    let denom = acc.scanned.max(1) as f64;
    let audit = FullPackAudit {
        scanned: acc.scanned,
        json_errors: acc.json_errors,
        alias_mismatches: acc.alias_mismatches,
        empty_shown_entries: acc.empty_shown_entries,
        broken_redirect_count: acc.broken_redirect_count,
        broken_redirect_samples,
        preview: acc.preview,
        preview_error_samples,
        avg_preview_bytes: acc.total_preview_bytes as f64 / denom,
        avg_json_bytes: acc.total_json_bytes as f64 / denom,
        total_preview_bytes: acc.total_preview_bytes,
        total_json_bytes: acc.total_json_bytes,
    };
    (audit, acc.broken_redirects)
}

fn evaluate_pack(
    pack: &Pack,
    meta: PackMetaSummary,
    items: &[EvalItem],
    queries: &[QuerySpec],
    opts: &CommonOpts,
) -> EvalReport {
    let mut anchor = 0usize;
    let mut machine = 0usize;
    let mut with_expectations = 0usize;
    let mut present = 0usize;
    let mut missing = 0usize;
    let mut by_category: BTreeMap<String, usize> = BTreeMap::new();

    let mut inv_missing = 0usize;
    let mut inv_json = 0usize;
    let mut inv_tab = 0usize;
    let mut inv_alias = 0usize;
    let mut inv_broken = 0usize;
    let mut inv_empty_shown = 0usize;
    let mut inv_samples: Vec<String> = Vec::new();

    let mut exp_checked = 0usize;
    let mut exp_passed = 0usize;
    let mut exp_failures: Vec<FailureHit> = Vec::new();

    let mut flagged_words = 0usize;
    let mut all_flags: Vec<FlagHit> = Vec::new();

    for item in items {
        match item.source {
            SourceKind::Anchor => anchor += 1,
            SourceKind::Machine => machine += 1,
        }
        *by_category.entry(item.category.clone()).or_default() += 1;
        let has_exp = !item.expect_pos.is_empty()
            || !item.expect_groups.is_empty()
            || !item.forbid_terms.is_empty();
        if has_exp {
            with_expectations += 1;
        }

        let (snap, loaded) = snapshot_word(pack, &item.word);
        if !snap.exists {
            missing += 1;
            inv_missing += 1;
            inv_samples.push(format!(
                "missing: {} ({}/{})",
                item.word,
                item.source.as_str(),
                item.category
            ));
        } else {
            present += 1;
            if !snap.tab_ok {
                inv_tab += 1;
                inv_samples.push(format!("preview_tab: {}", item.word));
            }
            if !snap.json_ok {
                inv_json += 1;
                inv_samples.push(format!("json_invalid: {}", item.word));
            }
        }

        if let Some((_, rec, entry)) = loaded {
            if snap.is_alias == entry.see.is_empty() {
                inv_alias += 1;
                inv_samples.push(format!("alias_mismatch: {}", item.word));
            }
            if !snap.is_alias {
                let empty_shown = entry.words.is_empty()
                    || entry
                        .words
                        .iter()
                        .any(|h| h.parts.iter().any(|p| !p.senses.iter().any(|s| !s.more)));
                if empty_shown {
                    inv_empty_shown += 1;
                    inv_samples.push(format!("empty_shown: {}", item.word));
                }
            }
            for (kind, links) in [("see", &entry.see), ("also", &entry.also)] {
                for (to, _) in links {
                    if pack.spelled(to).is_none() {
                        inv_broken += 1;
                        inv_samples
                            .push(format!("broken_redirect: {} -({kind})-> {to}", item.word));
                    }
                }
            }

            let flags = check_flags(item, &snap, &rec, &entry);
            if !flags.is_empty() {
                flagged_words += 1;
                all_flags.extend(flags);
            }
        }

        if has_exp {
            exp_checked += 1;
            if let Some(fail) = check_expectations(item, &snap) {
                exp_failures.push(fail);
            } else {
                exp_passed += 1;
            }
        }
    }

    inv_samples.sort();
    inv_samples.truncate(opts.limit);

    exp_failures.sort_by(|a, b| {
        Reverse(a.rank)
            .cmp(&Reverse(b.rank))
            .then_with(|| a.word.cmp(&b.word))
    });
    let exp_failed = exp_failures.len();
    exp_failures.truncate(opts.limit);

    let mut counts_by_kind: BTreeMap<String, usize> = BTreeMap::new();
    let mut counts_by_category: BTreeMap<String, usize> = BTreeMap::new();
    let mut samples_by_kind: BTreeMap<String, Vec<FlagHit>> = BTreeMap::new();
    for kind in FlagKind::ALL {
        counts_by_kind.insert(kind.as_str().to_owned(), 0);
        samples_by_kind.insert(kind.as_str().to_owned(), Vec::new());
    }
    let mut anchor_flags = 0usize;
    let mut machine_flags = 0usize;
    for f in all_flags {
        match f.source {
            SourceKind::Anchor => anchor_flags += 1,
            SourceKind::Machine => machine_flags += 1,
        }
        *counts_by_kind
            .entry(f.kind.as_str().to_owned())
            .or_default() += 1;
        *counts_by_category.entry(f.category.clone()).or_default() += 1;
        samples_by_kind
            .entry(f.kind.as_str().to_owned())
            .or_default()
            .push(f);
    }
    for list in samples_by_kind.values_mut() {
        list.sort_by(|a, b| {
            a.source
                .cmp(&b.source)
                .then_with(|| Reverse(a.rank).cmp(&Reverse(b.rank)))
                .then_with(|| a.word.cmp(&b.word))
        });
        list.truncate(opts.limit);
    }

    let query_results: Vec<QueryResult> = queries.iter().map(|q| run_query(pack, q)).collect();
    let q_passed = query_results.iter().filter(|r| r.passed).count();
    let mut q_failures: Vec<QueryResult> =
        query_results.into_iter().filter(|r| !r.passed).collect();
    let q_failed = q_failures.len();
    q_failures.truncate(opts.limit);

    let full_pack = if opts.eval_only {
        None
    } else {
        Some(scan_full_pack(pack, opts.limit).0)
    };

    EvalReport {
        pack: meta,
        eval_set: EvalSetSummary {
            total: items.len(),
            anchor,
            machine,
            with_expectations,
            present,
            missing,
            by_category,
        },
        full_pack,
        invariants: InvariantSummary {
            missing_entries: inv_missing,
            json_errors: inv_json,
            preview_tab_errors: inv_tab,
            alias_mismatches: inv_alias,
            broken_redirects: inv_broken,
            empty_shown_senses: inv_empty_shown,
            samples: inv_samples,
        },
        expectations: ExpectationSummary {
            checked: exp_checked,
            passed: exp_passed,
            failed: exp_failed,
            failures: exp_failures,
        },
        queries: QuerySummary {
            checked: queries.len(),
            passed: q_passed,
            failed: q_failed,
            failures: q_failures,
        },
        review_candidates: ReviewSummary {
            total_flagged_entries: flagged_words,
            total_flags: anchor_flags + machine_flags,
            anchor_flags,
            machine_flags,
            counts_by_kind,
            counts_by_category,
            samples_by_kind,
        },
    }
}

fn cmd_eval(pack_path: &Path, opts: &CommonOpts) -> Result<ExitCode, Failure> {
    let (pack, meta) = open_pack(pack_path)?;
    let items = load_eval_set(&opts.data_dir)?;
    let queries = load_queries(&opts.data_dir)?;
    let report = evaluate_pack(&pack, meta, &items, &queries, opts);

    let rendered = match opts.format {
        OutputFormat::Text => render_eval_text(&report),
        OutputFormat::Json => serde_json::to_string_pretty(&report)?,
    };
    write_output(&rendered, opts.out.as_deref())?;

    if opts.strict {
        let hard_bad = report.invariants.json_errors > 0
            || report.invariants.preview_tab_errors > 0
            || report.invariants.alias_mismatches > 0
            || report.invariants.broken_redirects > 0
            || report.invariants.empty_shown_senses > 0
            || report.expectations.failed > 0
            || report.queries.failed > 0
            || report.full_pack.as_ref().is_some_and(|f| {
                f.json_errors > 0
                    || f.alias_mismatches > 0
                    || f.broken_redirect_count > 0
                    || f.preview.tab_errors > 0
            });
        if hard_bad {
            return Ok(ExitCode::from(1));
        }
    }
    Ok(ExitCode::SUCCESS)
}

#[derive(Default)]
struct FullDiffAcc {
    removed_total: usize,
    removed_own: usize,
    removed_alias: usize,
    removed_samples: Vec<WordBrief>,
    alias_to_own: usize,
    own_to_alias: usize,
    alias_flip_samples: Vec<WordBrief>,
    first_meaning_changed_total: usize,
    first_meaning_changed_own: usize,
    first_meaning_changed_alias_target: usize,
    opening_pos_changed: usize,
    opening_label_changed: usize,
    first_meaning_samples: Vec<MeaningChange>,
    sensitive_opening_added: usize,
    sensitive_opening_removed: usize,
    sensitive_any_added: usize,
    sensitive_any_removed: usize,
    sensitive_shift_samples: Vec<SensitiveShift>,
}

fn push_top_brief(list: &mut Vec<WordBrief>, item: WordBrief, cap: usize) {
    if cap == 0 {
        return;
    }
    list.push(item);
    if list.len() > cap * 4 {
        list.sort_by(|a, b| {
            Reverse(a.rank)
                .cmp(&Reverse(b.rank))
                .then_with(|| a.word.cmp(&b.word))
        });
        list.truncate(cap);
    }
}

fn push_top_meaning(list: &mut Vec<MeaningChange>, item: MeaningChange, cap: usize) {
    if cap == 0 {
        return;
    }
    list.push(item);
    if list.len() > cap * 4 {
        list.sort_by(|a, b| {
            Reverse(a.old_rank.max(a.new_rank))
                .cmp(&Reverse(b.old_rank.max(b.new_rank)))
                .then_with(|| a.word.cmp(&b.word))
        });
        list.truncate(cap);
    }
}

fn push_top_sensitive(list: &mut Vec<SensitiveShift>, item: SensitiveShift, cap: usize) {
    if cap == 0 {
        return;
    }
    list.push(item);
    if list.len() > cap * 4 {
        list.sort_by(|a, b| {
            (a.scope != "opening")
                .cmp(&(b.scope != "opening"))
                .then_with(|| Reverse(a.rank).cmp(&Reverse(b.rank)))
                .then_with(|| a.word.cmp(&b.word))
        });
        list.truncate(cap);
    }
}

impl FullDiffAcc {
    fn merge(mut self, other: Self, cap: usize) -> Self {
        self.removed_total += other.removed_total;
        self.removed_own += other.removed_own;
        self.removed_alias += other.removed_alias;
        self.removed_samples.extend(other.removed_samples);
        self.removed_samples.sort_by(|a, b| {
            Reverse(a.rank)
                .cmp(&Reverse(b.rank))
                .then_with(|| a.word.cmp(&b.word))
        });
        self.removed_samples.truncate(cap);

        self.alias_to_own += other.alias_to_own;
        self.own_to_alias += other.own_to_alias;
        self.alias_flip_samples.extend(other.alias_flip_samples);
        self.alias_flip_samples.sort_by(|a, b| {
            Reverse(a.rank)
                .cmp(&Reverse(b.rank))
                .then_with(|| a.word.cmp(&b.word))
        });
        self.alias_flip_samples.truncate(cap);

        self.first_meaning_changed_total += other.first_meaning_changed_total;
        self.first_meaning_changed_own += other.first_meaning_changed_own;
        self.first_meaning_changed_alias_target += other.first_meaning_changed_alias_target;
        self.opening_pos_changed += other.opening_pos_changed;
        self.opening_label_changed += other.opening_label_changed;
        self.first_meaning_samples
            .extend(other.first_meaning_samples);
        self.first_meaning_samples.sort_by(|a, b| {
            Reverse(a.old_rank.max(a.new_rank))
                .cmp(&Reverse(b.old_rank.max(b.new_rank)))
                .then_with(|| a.word.cmp(&b.word))
        });
        self.first_meaning_samples.truncate(cap);

        self.sensitive_opening_added += other.sensitive_opening_added;
        self.sensitive_opening_removed += other.sensitive_opening_removed;
        self.sensitive_any_added += other.sensitive_any_added;
        self.sensitive_any_removed += other.sensitive_any_removed;
        self.sensitive_shift_samples
            .extend(other.sensitive_shift_samples);
        self.sensitive_shift_samples.sort_by(|a, b| {
            (a.scope != "opening")
                .cmp(&(b.scope != "opening"))
                .then_with(|| Reverse(a.rank).cmp(&Reverse(b.rank)))
                .then_with(|| a.word.cmp(&b.word))
        });
        self.sensitive_shift_samples.truncate(cap);

        self
    }
}

fn diff_full_packs(old_pack: &Pack, new_pack: &Pack, limit: usize) -> FullPackDiff {
    let ((old_audit, old_broken), (new_audit, new_broken)) = rayon::join(
        || scan_full_pack(old_pack, limit),
        || scan_full_pack(new_pack, limit),
    );

    let cap = limit.max(1);

    // Pass 1: iterate old_pack to find removed entries, alias flips, first-meaning diffs, and sensitive label shifts.
    let old_total = old_pack.len() as usize;
    let old_chunks: Vec<(u32, u32)> = (0..old_total)
        .step_by(CHUNK_SIZE)
        .map(|s| (s as u32, (s + CHUNK_SIZE).min(old_total) as u32))
        .collect();

    let mut diff_acc = old_chunks
        .into_par_iter()
        .map(|(start, end)| {
            let mut local = FullDiffAcc::default();
            for old_id in start..end {
                let Some(old_rec) = old_pack.record(old_id) else {
                    continue;
                };
                let word = old_rec.display();
                let old_rank = old_pack.ranks()[old_id as usize] & !ALIAS;
                let old_alias = old_pack.is_alias(old_id);

                let Some(new_id) = new_pack.spelled(word) else {
                    local.removed_total += 1;
                    if old_alias {
                        local.removed_alias += 1;
                    } else {
                        local.removed_own += 1;
                    }
                    push_top_brief(
                        &mut local.removed_samples,
                        WordBrief {
                            word: word.to_owned(),
                            rank: old_rank,
                            is_alias: old_alias,
                            detail: sanitize(old_rec.preview(), 110),
                        },
                        cap,
                    );
                    continue;
                };

                let Some(new_rec) = new_pack.record(new_id) else {
                    continue;
                };
                let new_rank = new_pack.ranks()[new_id as usize] & !ALIAS;
                let new_alias = new_pack.is_alias(new_id);

                if old_alias == new_alias && old_rec.json() == new_rec.json() {
                    continue;
                }

                let Ok(old_e) = serde_json::from_str::<LightEntry>(old_rec.json()) else {
                    continue;
                };
                let Ok(new_e) = serde_json::from_str::<LightEntry>(new_rec.json()) else {
                    continue;
                };

                let mut kinds = Vec::new();
                if old_alias != new_alias {
                    if old_alias {
                        local.alias_to_own += 1;
                        kinds.push("alias_to_own".to_owned());
                    } else {
                        local.own_to_alias += 1;
                        kinds.push("own_to_alias".to_owned());
                    }
                    push_top_brief(
                        &mut local.alias_flip_samples,
                        WordBrief {
                            word: word.to_owned(),
                            rank: old_rank.max(new_rank),
                            is_alias: new_alias,
                            detail: format!(
                                "{} -> {}",
                                if old_alias { "alias" } else { "own" },
                                if new_alias { "alias" } else { "own" }
                            ),
                        },
                        cap,
                    );
                }

                let (old_pos, old_lbl, old_gloss) = if old_alias {
                    let (to, rel) = old_e
                        .see
                        .first()
                        .map(|(t, r)| (t.as_str(), r.as_str()))
                        .unwrap_or(("", ""));
                    ("@alias", to, rel)
                } else {
                    light_opening(&old_e)
                };
                let (new_pos, new_lbl, new_gloss) = if new_alias {
                    let (to, rel) = new_e
                        .see
                        .first()
                        .map(|(t, r)| (t.as_str(), r.as_str()))
                        .unwrap_or(("", ""));
                    ("@alias", to, rel)
                } else {
                    light_opening(&new_e)
                };

                if old_alias && new_alias {
                    if old_lbl != new_lbl {
                        local.first_meaning_changed_total += 1;
                        local.first_meaning_changed_alias_target += 1;
                        kinds.push("redirect_target".to_owned());
                    }
                } else if old_alias != new_alias {
                    local.first_meaning_changed_total += 1;
                    local.first_meaning_changed_own += 1;
                } else {
                    if old_pos != new_pos {
                        local.opening_pos_changed += 1;
                        kinds.push("pos".to_owned());
                    }
                    if old_lbl != new_lbl {
                        local.opening_label_changed += 1;
                        kinds.push("label".to_owned());
                    }
                    if old_gloss != new_gloss {
                        local.first_meaning_changed_total += 1;
                        local.first_meaning_changed_own += 1;
                        kinds.push("gloss".to_owned());
                    }
                }

                if !kinds.is_empty() {
                    push_top_meaning(
                        &mut local.first_meaning_samples,
                        MeaningChange {
                            word: word.to_owned(),
                            source: None,
                            category: None,
                            old_rank,
                            new_rank,
                            change_kinds: kinds,
                            old_pos: old_pos.to_owned(),
                            new_pos: new_pos.to_owned(),
                            old_label: sanitize(old_lbl, 60),
                            new_label: sanitize(new_lbl, 60),
                            old_gloss: sanitize(old_gloss, 110),
                            new_gloss: sanitize(new_gloss, 110),
                        },
                        cap,
                    );
                }

                // Sensitive label shifts
                let old_sens_open = !old_alias && has_sensitive_label(old_lbl);
                let new_sens_open = !new_alias && has_sensitive_label(new_lbl);
                let old_sens_any = !old_alias && light_has_any_shown_sensitive(&old_e);
                let new_sens_any = !new_alias && light_has_any_shown_sensitive(&new_e);

                if old_sens_open != new_sens_open {
                    if new_sens_open {
                        local.sensitive_opening_added += 1;
                    } else {
                        local.sensitive_opening_removed += 1;
                    }
                    push_top_sensitive(
                        &mut local.sensitive_shift_samples,
                        SensitiveShift {
                            word: word.to_owned(),
                            source: None,
                            category: None,
                            rank: old_rank.max(new_rank),
                            direction: if new_sens_open {
                                "added".to_owned()
                            } else {
                                "removed".to_owned()
                            },
                            scope: "opening".to_owned(),
                            old_labels: sanitize(old_lbl, 60),
                            new_labels: sanitize(new_lbl, 60),
                            new_gloss: sanitize(new_gloss, 100),
                        },
                        cap,
                    );
                } else if old_sens_any != new_sens_any {
                    if new_sens_any {
                        local.sensitive_any_added += 1;
                    } else {
                        local.sensitive_any_removed += 1;
                    }
                    push_top_sensitive(
                        &mut local.sensitive_shift_samples,
                        SensitiveShift {
                            word: word.to_owned(),
                            source: None,
                            category: None,
                            rank: old_rank.max(new_rank),
                            direction: if new_sens_any {
                                "added".to_owned()
                            } else {
                                "removed".to_owned()
                            },
                            scope: "shown_sense".to_owned(),
                            old_labels: sanitize(&light_shown_sensitive_labels(&old_e), 60),
                            new_labels: sanitize(&light_shown_sensitive_labels(&new_e), 60),
                            new_gloss: sanitize(new_gloss, 100),
                        },
                        cap,
                    );
                }
            }
            local
        })
        .reduce(FullDiffAcc::default, |a, b| a.merge(b, cap));

    diff_acc.removed_samples.sort_by(|a, b| {
        Reverse(a.rank)
            .cmp(&Reverse(b.rank))
            .then_with(|| a.word.cmp(&b.word))
    });
    diff_acc.removed_samples.truncate(limit);
    diff_acc.alias_flip_samples.sort_by(|a, b| {
        Reverse(a.rank)
            .cmp(&Reverse(b.rank))
            .then_with(|| a.word.cmp(&b.word))
    });
    diff_acc.alias_flip_samples.truncate(limit);
    diff_acc.first_meaning_samples.sort_by(|a, b| {
        Reverse(a.old_rank.max(a.new_rank))
            .cmp(&Reverse(b.old_rank.max(b.new_rank)))
            .then_with(|| a.word.cmp(&b.word))
    });
    diff_acc.first_meaning_samples.truncate(limit);
    diff_acc.sensitive_shift_samples.sort_by(|a, b| {
        (a.scope != "opening")
            .cmp(&(b.scope != "opening"))
            .then_with(|| Reverse(a.rank).cmp(&Reverse(b.rank)))
            .then_with(|| a.word.cmp(&b.word))
    });
    diff_acc.sensitive_shift_samples.truncate(limit);

    // Pass 2: iterate new_pack to find added entries.
    let new_total = new_pack.len() as usize;
    let new_chunks: Vec<(u32, u32)> = (0..new_total)
        .step_by(CHUNK_SIZE)
        .map(|s| (s as u32, (s + CHUNK_SIZE).min(new_total) as u32))
        .collect();

    #[derive(Default)]
    struct AddedAcc {
        total: usize,
        own: usize,
        alias: usize,
        samples: Vec<WordBrief>,
    }

    let mut added_acc = new_chunks
        .into_par_iter()
        .map(|(start, end)| {
            let mut local = AddedAcc::default();
            for new_id in start..end {
                let Some(new_rec) = new_pack.record(new_id) else {
                    continue;
                };
                let word = new_rec.display();
                if old_pack.spelled(word).is_none() {
                    let rank = new_pack.ranks()[new_id as usize] & !ALIAS;
                    let is_alias = new_pack.is_alias(new_id);
                    local.total += 1;
                    if is_alias {
                        local.alias += 1;
                    } else {
                        local.own += 1;
                    }
                    push_top_brief(
                        &mut local.samples,
                        WordBrief {
                            word: word.to_owned(),
                            rank,
                            is_alias,
                            detail: sanitize(new_rec.preview(), 110),
                        },
                        cap,
                    );
                }
            }
            local
        })
        .reduce(AddedAcc::default, |mut a, b| {
            a.total += b.total;
            a.own += b.own;
            a.alias += b.alias;
            a.samples.extend(b.samples);
            a.samples.sort_by(|x, y| {
                Reverse(x.rank)
                    .cmp(&Reverse(y.rank))
                    .then_with(|| x.word.cmp(&y.word))
            });
            a.samples.truncate(cap);
            a
        });
    added_acc.samples.sort_by(|a, b| {
        Reverse(a.rank)
            .cmp(&Reverse(b.rank))
            .then_with(|| a.word.cmp(&b.word))
    });
    added_acc.samples.truncate(limit);

    let newly_broken: Vec<String> = new_broken.difference(&old_broken).cloned().collect();
    let fixed_broken: Vec<String> = old_broken.difference(&new_broken).cloned().collect();
    let still_broken = old_broken.intersection(&new_broken).count();

    FullPackDiff {
        old_audit,
        new_audit,
        added_total: added_acc.total,
        added_own: added_acc.own,
        added_alias: added_acc.alias,
        added_samples: added_acc.samples,
        removed_total: diff_acc.removed_total,
        removed_own: diff_acc.removed_own,
        removed_alias: diff_acc.removed_alias,
        removed_samples: diff_acc.removed_samples,
        alias_to_own: diff_acc.alias_to_own,
        own_to_alias: diff_acc.own_to_alias,
        alias_flip_samples: diff_acc.alias_flip_samples,
        first_meaning_changed_total: diff_acc.first_meaning_changed_total,
        first_meaning_changed_own: diff_acc.first_meaning_changed_own,
        first_meaning_changed_alias_target: diff_acc.first_meaning_changed_alias_target,
        opening_pos_changed: diff_acc.opening_pos_changed,
        opening_label_changed: diff_acc.opening_label_changed,
        first_meaning_samples: diff_acc.first_meaning_samples,
        sensitive_opening_added: diff_acc.sensitive_opening_added,
        sensitive_opening_removed: diff_acc.sensitive_opening_removed,
        sensitive_any_added: diff_acc.sensitive_any_added,
        sensitive_any_removed: diff_acc.sensitive_any_removed,
        sensitive_shift_samples: diff_acc.sensitive_shift_samples,
        newly_broken_redirects: newly_broken.len(),
        fixed_broken_redirects: fixed_broken.len(),
        still_broken_redirects: still_broken,
        newly_broken_samples: newly_broken.into_iter().take(limit).collect(),
        fixed_broken_samples: fixed_broken.into_iter().take(limit).collect(),
    }
}

fn cmd_compare(old_path: &Path, new_path: &Path, opts: &CommonOpts) -> Result<ExitCode, Failure> {
    let (old_pack, old_meta) = open_pack(old_path)?;
    let (new_pack, new_meta) = open_pack(new_path)?;
    let items = load_eval_set(&opts.data_dir)?;
    let queries = load_queries(&opts.data_dir)?;

    let size_delta_bytes = new_meta.file_bytes as i64 - old_meta.file_bytes as i64;
    let size_delta_pct = if old_meta.file_bytes > 0 {
        size_delta_bytes as f64 * 100.0 / old_meta.file_bytes as f64
    } else {
        0.0
    };
    let record_delta = new_meta.total_records as i64 - old_meta.total_records as i64;
    let headword_delta = new_meta.headwords as i64 - old_meta.headwords as i64;
    let form_delta = new_meta.forms as i64 - old_meta.forms as i64;

    // Evaluation set comparison
    let mut added_in_new = Vec::new();
    let mut removed_in_new = Vec::new();
    let mut exp_checked = 0usize;
    let mut exp_old_passed = 0usize;
    let mut exp_new_passed = 0usize;
    let mut exp_regressions: Vec<FailureHit> = Vec::new();
    let mut exp_improvements: Vec<String> = Vec::new();

    let mut old_flag_counts: BTreeMap<String, usize> = BTreeMap::new();
    let mut new_flag_counts: BTreeMap<String, usize> = BTreeMap::new();
    for kind in FlagKind::ALL {
        old_flag_counts.insert(kind.as_str().to_owned(), 0);
        new_flag_counts.insert(kind.as_str().to_owned(), 0);
    }

    let mut changed_total = 0usize;
    let mut changed_anchor = 0usize;
    let mut changed_machine = 0usize;
    let mut changed_labels = 0usize;
    let mut changed_samples: Vec<MeaningChange> = Vec::new();
    let mut sensitive_shifts: Vec<SensitiveShift> = Vec::new();

    for item in &items {
        let (old_snap, old_loaded) = snapshot_word(&old_pack, &item.word);
        let (new_snap, new_loaded) = snapshot_word(&new_pack, &item.word);

        if !old_snap.exists && new_snap.exists {
            added_in_new.push(item.word.clone());
        } else if old_snap.exists && !new_snap.exists {
            removed_in_new.push(item.word.clone());
        }

        if let Some((_, rec, entry)) = old_loaded {
            for f in check_flags(item, &old_snap, &rec, &entry) {
                *old_flag_counts
                    .entry(f.kind.as_str().to_owned())
                    .or_default() += 1;
            }
        }
        if let Some((_, rec, entry)) = new_loaded {
            for f in check_flags(item, &new_snap, &rec, &entry) {
                *new_flag_counts
                    .entry(f.kind.as_str().to_owned())
                    .or_default() += 1;
            }
        }

        let has_exp = !item.expect_pos.is_empty()
            || !item.expect_groups.is_empty()
            || !item.forbid_terms.is_empty();
        if has_exp {
            exp_checked += 1;
            let old_fail = check_expectations(item, &old_snap);
            let new_fail = check_expectations(item, &new_snap);
            if old_fail.is_none() {
                exp_old_passed += 1;
            }
            if new_fail.is_none() {
                exp_new_passed += 1;
            }
            if old_fail.is_none()
                && let Some(nf) = new_fail
            {
                exp_regressions.push(nf);
            } else if old_fail.is_some() && new_fail.is_none() {
                exp_improvements.push(format!("{} ({})", item.word, item.category));
            }
        }

        if old_snap.exists && new_snap.exists {
            let mut change_kinds = Vec::new();
            if old_snap.is_alias != new_snap.is_alias {
                change_kinds.push(
                    if new_snap.is_alias {
                        "own_to_alias"
                    } else {
                        "alias_to_own"
                    }
                    .to_owned(),
                );
            } else if old_snap.is_alias {
                if old_snap.redirect_to != new_snap.redirect_to {
                    change_kinds.push("redirect_target".to_owned());
                }
            } else {
                if old_snap.pos != new_snap.pos {
                    change_kinds.push("pos".to_owned());
                }
                if old_snap.label != new_snap.label {
                    changed_labels += 1;
                    change_kinds.push("label".to_owned());
                }
                if old_snap.gloss != new_snap.gloss {
                    change_kinds.push("gloss".to_owned());
                }
            }
            if !change_kinds.is_empty() {
                changed_total += 1;
                match item.source {
                    SourceKind::Anchor => changed_anchor += 1,
                    SourceKind::Machine => changed_machine += 1,
                }
                let old_gloss = if old_snap.is_alias {
                    format!("-> {} ({})", old_snap.redirect_to, old_snap.redirect_rel)
                } else {
                    old_snap.gloss.clone()
                };
                let new_gloss = if new_snap.is_alias {
                    format!("-> {} ({})", new_snap.redirect_to, new_snap.redirect_rel)
                } else {
                    new_snap.gloss.clone()
                };
                changed_samples.push(MeaningChange {
                    word: item.word.clone(),
                    source: Some(item.source),
                    category: Some(item.category.clone()),
                    old_rank: old_snap.rank,
                    new_rank: new_snap.rank,
                    change_kinds,
                    old_pos: if old_snap.is_alias {
                        "@alias".to_owned()
                    } else {
                        old_snap.pos.clone()
                    },
                    new_pos: if new_snap.is_alias {
                        "@alias".to_owned()
                    } else {
                        new_snap.pos.clone()
                    },
                    old_label: sanitize(&old_snap.label, 60),
                    new_label: sanitize(&new_snap.label, 60),
                    old_gloss: sanitize(&old_gloss, 110),
                    new_gloss: sanitize(&new_gloss, 110),
                });
            }

            if old_snap.sensitive_opening != new_snap.sensitive_opening {
                sensitive_shifts.push(SensitiveShift {
                    word: item.word.clone(),
                    source: Some(item.source),
                    category: Some(item.category.clone()),
                    rank: old_snap.rank.max(new_snap.rank),
                    direction: if new_snap.sensitive_opening {
                        "added"
                    } else {
                        "removed"
                    }
                    .to_owned(),
                    scope: "opening".to_owned(),
                    old_labels: sanitize(&old_snap.label, 60),
                    new_labels: sanitize(&new_snap.label, 60),
                    new_gloss: sanitize(&new_snap.gloss, 100),
                });
            } else if old_snap.sensitive_any_shown != new_snap.sensitive_any_shown {
                let old_l: Vec<String> = old_snap
                    .all_shown_labels
                    .iter()
                    .filter(|l| has_sensitive_label(l))
                    .cloned()
                    .collect();
                let new_l: Vec<String> = new_snap
                    .all_shown_labels
                    .iter()
                    .filter(|l| has_sensitive_label(l))
                    .cloned()
                    .collect();
                sensitive_shifts.push(SensitiveShift {
                    word: item.word.clone(),
                    source: Some(item.source),
                    category: Some(item.category.clone()),
                    rank: old_snap.rank.max(new_snap.rank),
                    direction: if new_snap.sensitive_any_shown {
                        "added"
                    } else {
                        "removed"
                    }
                    .to_owned(),
                    scope: "shown_sense".to_owned(),
                    old_labels: sanitize(&old_l.join("; "), 60),
                    new_labels: sanitize(&new_l.join("; "), 60),
                    new_gloss: sanitize(&new_snap.gloss, 100),
                });
            }
        }
    }

    let mut flag_deltas = BTreeMap::new();
    for kind in FlagKind::ALL {
        let k = kind.as_str().to_owned();
        let o = *old_flag_counts.get(&k).unwrap_or(&0);
        let n = *new_flag_counts.get(&k).unwrap_or(&0);
        flag_deltas.insert(k, (o, n, n as i64 - o as i64));
    }

    added_in_new.sort();
    added_in_new.truncate(opts.limit);
    removed_in_new.sort();
    removed_in_new.truncate(opts.limit);
    exp_regressions.sort_by(|a, b| {
        Reverse(a.rank)
            .cmp(&Reverse(b.rank))
            .then_with(|| a.word.cmp(&b.word))
    });
    // The display limit only caps examples. A zero or small limit must
    // never mask a regression or change the pass/fail exit status.
    let regression_count = exp_regressions.len();
    let improvement_count = exp_improvements.len();
    exp_regressions.truncate(opts.limit);
    exp_improvements.sort();
    exp_improvements.truncate(opts.limit);
    changed_samples.sort_by(|a, b| {
        a.source
            .cmp(&b.source)
            .then_with(|| {
                Reverse(a.old_rank.max(a.new_rank)).cmp(&Reverse(b.old_rank.max(b.new_rank)))
            })
            .then_with(|| a.word.cmp(&b.word))
    });
    changed_samples.truncate(opts.limit);
    sensitive_shifts.sort_by(|a, b| {
        (a.scope != "opening")
            .cmp(&(b.scope != "opening"))
            .then_with(|| Reverse(a.rank).cmp(&Reverse(b.rank)))
            .then_with(|| a.word.cmp(&b.word))
    });
    sensitive_shifts.truncate(opts.limit);

    // Query comparison
    let mut q_old_passed = 0usize;
    let mut q_new_passed = 0usize;
    let mut q_top1_changed = 0usize;
    let mut q_top5_changed = 0usize;
    let mut q_guess_changed = 0usize;
    let mut q_regressions = Vec::new();
    let mut q_improvements = Vec::new();
    let mut q_changes = Vec::new();

    for spec in &queries {
        let o = run_query(&old_pack, spec);
        let n = run_query(&new_pack, spec);
        if o.passed {
            q_old_passed += 1;
        }
        if n.passed {
            q_new_passed += 1;
        }
        let top1_changed = o.top.first() != n.top.first();
        let top5_changed = o.top != n.top;
        let guess_changed = o.guess != n.guess;
        if top1_changed {
            q_top1_changed += 1;
        }
        if top5_changed {
            q_top5_changed += 1;
        }
        if guess_changed {
            q_guess_changed += 1;
        }
        if top5_changed || guess_changed || o.passed != n.passed {
            let ch = QueryChange {
                kind: spec.kind,
                query: spec.query.clone(),
                category: spec.category.clone(),
                old_top: o.top,
                new_top: n.top,
                old_guess: o.guess,
                new_guess: n.guess,
                old_passed: o.passed,
                new_passed: n.passed,
                top1_changed,
            };
            if o.passed && !n.passed {
                q_regressions.push(ch.clone());
            } else if !o.passed && n.passed {
                q_improvements.push(ch.clone());
            }
            if top5_changed || guess_changed {
                q_changes.push(ch);
            }
        }
    }
    q_changes.sort_by(|a, b| {
        b.top1_changed
            .cmp(&a.top1_changed)
            .then_with(|| a.query.cmp(&b.query))
    });
    q_changes.truncate(opts.limit);

    let full_diff = if opts.eval_only {
        None
    } else {
        Some(diff_full_packs(&old_pack, &new_pack, opts.limit))
    };

    let report = CompareReport {
        old_pack: old_meta,
        new_pack: new_meta,
        size_delta_bytes,
        size_delta_pct,
        record_delta,
        headword_delta,
        form_delta,
        full_diff,
        eval_diff: EvalSetDiff {
            total: items.len(),
            added_in_new,
            removed_in_new,
            expectation_old_passed: exp_old_passed,
            expectation_new_passed: exp_new_passed,
            expectation_checked: exp_checked,
            regression_count,
            improvement_count,
            expectation_regressions: exp_regressions,
            expectation_improvements: exp_improvements,
            flag_deltas,
            changed_first_meanings_total: changed_total,
            changed_first_meanings_anchor: changed_anchor,
            changed_first_meanings_machine: changed_machine,
            changed_opening_labels_total: changed_labels,
            changed_first_meaning_samples: changed_samples,
            sensitive_shifts,
        },
        query_diff: QueryDiffSummary {
            checked: queries.len(),
            old_passed: q_old_passed,
            new_passed: q_new_passed,
            top1_changed: q_top1_changed,
            top5_changed: q_top5_changed,
            guess_mode_changed: q_guess_changed,
            regressions: q_regressions,
            improvements: q_improvements,
            ranking_changes: q_changes,
        },
    };

    let rendered = match opts.format {
        OutputFormat::Text => render_compare_text(&report),
        OutputFormat::Json => serde_json::to_string_pretty(&report)?,
    };
    write_output(&rendered, opts.out.as_deref())?;

    if opts.fail_on_regression {
        let regressed = report.eval_diff.regression_count > 0
            || !report.query_diff.regressions.is_empty()
            || report.full_diff.as_ref().is_some_and(|f| {
                f.newly_broken_redirects > 0
                    || f.new_audit.preview.tab_errors > f.old_audit.preview.tab_errors
                    || f.new_audit.json_errors > f.old_audit.json_errors
                    || f.new_audit.alias_mismatches > f.old_audit.alias_mismatches
            });
        if regressed {
            return Ok(ExitCode::from(1));
        }
    }
    Ok(ExitCode::SUCCESS)
}

fn fnv1a64(s: &str) -> u64 {
    let mut h: u64 = 0xcbf29ce484222325;
    for &b in s.as_bytes() {
        h ^= u64::from(b);
        h = h.wrapping_mul(0x100000001b3);
    }
    h
}

fn sample_word_eligible(word: &str) -> bool {
    let len = word.chars().count();
    if !(2..=45).contains(&len) {
        return false;
    }
    if word.chars().any(|c| c.is_control() || c == '\t') {
        return false;
    }
    let alpha = word.chars().filter(|c| c.is_alphabetic()).count();
    if alpha < 2 {
        return false;
    }
    let first = word.chars().next().unwrap_or(' ');
    let last = word.chars().last().unwrap_or(' ');
    first.is_alphabetic() && (last.is_alphabetic() || last == '.' || last == '\'')
}

fn cmd_sample(
    pack_path: &Path,
    data_dir: &Path,
    count: usize,
    out: Option<&Path>,
) -> Result<(), Failure> {
    let (pack, meta) = open_pack(pack_path)?;
    let mut exclude = HashSet::new();
    let anchors_path = data_dir.join("anchors.tsv");
    if anchors_path.exists() {
        for line in fs::read_to_string(&anchors_path)?.lines() {
            let line = line.trim_end_matches('\r');
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            if let Some(w) = line.split('\t').next()
                && w != "word"
            {
                exclude.insert(w.trim().to_owned());
            }
        }
    }

    const STRATA: &[(&str, usize)] = &[
        ("rank_top", 220),
        ("rank_high", 220),
        ("rank_mid", 180),
        ("rank_low", 100),
        ("rank_tail", 60),
        ("phrase_sample", 100),
        ("labeled_sample", 80),
        ("alias_sample", 90),
    ];
    let base_sum: usize = STRATA.iter().map(|(_, q)| *q).sum();
    let mut quotas: Vec<usize> = STRATA
        .iter()
        .map(|(_, q)| (*q * count) / base_sum)
        .collect();
    let assigned: usize = quotas.iter().sum();
    if count > assigned {
        quotas[0] += count - assigned;
    }

    let total = pack.len() as usize;
    let chunks: Vec<(u32, u32)> = (0..total)
        .step_by(CHUNK_SIZE)
        .map(|s| (s as u32, (s + CHUNK_SIZE).min(total) as u32))
        .collect();

    // Candidate: (stratum_idx, word, rank, is_alias)
    let per_chunk: Vec<Vec<(usize, String, u8, bool)>> = chunks
        .into_par_iter()
        .map(|(start, end)| {
            let mut local = Vec::new();
            for id in start..end {
                let raw_rank = pack.ranks()[id as usize];
                let rank = raw_rank & !ALIAS;
                let is_alias = raw_rank & ALIAS != 0;
                if rank == 0 {
                    continue;
                }
                let Some(rec) = pack.record(id) else {
                    continue;
                };
                let word = rec.display();
                if exclude.contains(word) || !sample_word_eligible(word) {
                    continue;
                }
                let stratum = if is_alias {
                    if rank >= 45 { Some(7) } else { None }
                } else if (word.contains(' ') || word.contains('-')) && rank >= 40 {
                    Some(5)
                } else {
                    // Check if opening sense has a label (for labeled_sample) when rank >= 35
                    let has_label = rank >= 35
                        && serde_json::from_str::<LightEntry>(rec.json())
                            .ok()
                            .is_some_and(|e| !light_opening(&e).1.is_empty());
                    if has_label && fnv1a64(word).is_multiple_of(4) {
                        Some(6)
                    } else if rank >= 90 {
                        Some(0)
                    } else if rank >= 70 {
                        Some(1)
                    } else if rank >= 50 {
                        Some(2)
                    } else if rank >= 30 {
                        Some(3)
                    } else {
                        Some(4)
                    }
                };
                if let Some(st) = stratum {
                    local.push((st, word.to_owned(), rank, is_alias));
                }
            }
            local
        })
        .collect();

    let mut buckets: Vec<Vec<(String, u8, bool)>> = vec![Vec::new(); STRATA.len()];
    for chunk in per_chunk {
        for (st, w, r, a) in chunk {
            buckets[st].push((w, r, a));
        }
    }

    let mut out_text = String::new();
    writeln!(
        out_text,
        "# Machine-selected stratified evaluation sample for Dictio."
    )?;
    writeln!(
        out_text,
        "# Provenance: source=machine, generated deterministically from edition={} ({} records).",
        meta.edition, meta.total_records
    )?;
    writeln!(
        out_text,
        "# Reproducible via: cargo run --profile builder --example quality -p dictio-core -- sample <pack> --count {count}"
    )?;
    writeln!(out_text, "word\tstratum\torigin_rank\torigin_alias")?;

    // Redistribute any shortfall from smaller strata (such as rank_top) to larger strata so total hits `count`.
    let mut carry = 0usize;
    for (idx, quota) in quotas.iter_mut().enumerate() {
        *quota += carry;
        if *quota > buckets[idx].len() {
            carry = *quota - buckets[idx].len();
            *quota = buckets[idx].len();
        } else {
            carry = 0;
        }
    }

    for (idx, ((name, _), quota)) in STRATA.iter().zip(quotas.iter()).enumerate() {
        let bucket = &mut buckets[idx];
        bucket.sort_by(|a, b| {
            (a.1 / 4)
                .cmp(&(b.1 / 4))
                .then_with(|| fnv1a64(&a.0).cmp(&fnv1a64(&b.0)))
                .then_with(|| a.0.cmp(&b.0))
        });
        let take = (*quota).min(bucket.len());
        let mut chosen = Vec::with_capacity(take);
        if take > 0 {
            for i in 0..take {
                let pos = (i * bucket.len()) / take;
                chosen.push(bucket[pos].clone());
            }
        }
        chosen.sort_by(|a, b| Reverse(a.1).cmp(&Reverse(b.1)).then_with(|| a.0.cmp(&b.0)));
        for (word, rank, is_alias) in chosen {
            writeln!(
                out_text,
                "{word}\t{name}\t{rank}\t{}",
                if is_alias { "1" } else { "0" }
            )?;
        }
    }

    write_output(&out_text, out)?;
    Ok(())
}

fn cmd_inspect(pack_path: &Path, data_dir: &Path, words: &[String]) -> Result<(), Failure> {
    let (pack, meta) = open_pack(pack_path)?;
    let items: HashMap<String, EvalItem> = load_eval_set(data_dir)
        .unwrap_or_default()
        .into_iter()
        .map(|i| (i.word.clone(), i))
        .collect();
    println!(
        "Pack: {} (edition={}, records={})",
        meta.path, meta.edition, meta.total_records
    );
    for w in words {
        let item = items.get(w).cloned().unwrap_or(EvalItem {
            word: w.clone(),
            source: SourceKind::Anchor,
            category: "ad_hoc".to_owned(),
            expect_pos: Vec::new(),
            expect_groups: Vec::new(),
            forbid_terms: Vec::new(),
            notes: String::new(),
        });
        let (snap, loaded) = snapshot_word(&pack, w);
        println!(
            "\n=== {} ({}/{}) ===",
            sanitize(w, 80),
            item.source.as_str(),
            item.category
        );
        if !snap.exists {
            println!("  MISSING from pack");
            continue;
        }
        println!(
            "  rank={} alias={} tab_ok={} json_ok={}",
            snap.rank, snap.is_alias, snap.tab_ok, snap.json_ok
        );
        println!(
            "  preview: {:?} <TAB> {:?}",
            sanitize(&snap.preview_left, 80),
            sanitize(&snap.preview_right, 140)
        );
        if snap.is_alias {
            println!(
                "  redirect: {} ({}) -> resolved={} ({})",
                snap.redirect_to,
                sanitize(&snap.redirect_rel, 90),
                snap.resolved_base,
                sanitize(&snap.resolved_base_gloss, 100)
            );
        } else {
            println!(
                "  opening: [{}] {} {}",
                snap.pos,
                if snap.label.is_empty() {
                    String::new()
                } else {
                    format!("({})", snap.label)
                },
                sanitize(&snap.gloss, 160)
            );
        }
        if !item.notes.is_empty() {
            println!("  notes: {}", sanitize(&item.notes, 140));
        }
        if let Some(fail) = check_expectations(&item, &snap) {
            println!("  EXPECTATION FAIL: {}", fail.reasons.join("; "));
        } else if !item.expect_pos.is_empty()
            || !item.expect_groups.is_empty()
            || !item.forbid_terms.is_empty()
        {
            println!("  EXPECTATION: PASS");
        }
        if let Some((_, rec, entry)) = loaded {
            let flags = check_flags(&item, &snap, &rec, &entry);
            if flags.is_empty() {
                println!("  flags: none");
            } else {
                for f in flags {
                    println!("  FLAG [{}]: {}", f.kind.as_str(), f.detail);
                }
            }
        }
    }
    Ok(())
}

fn write_output(text: &str, out: Option<&Path>) -> Result<(), Failure> {
    if let Some(path) = out {
        if let Some(parent) = path.parent()
            && !parent.as_os_str().is_empty()
        {
            fs::create_dir_all(parent)?;
        }
        fs::write(path, text)?;
    } else {
        print!("{text}");
        if !text.ends_with('\n') {
            println!();
        }
    }
    Ok(())
}

fn fmt_mb(bytes: u64) -> String {
    format!("{:.2} MB", bytes as f64 / 1_000_000.0)
}

fn fmt_signed(n: i64) -> String {
    if n > 0 {
        format!("+{n}")
    } else {
        format!("{n}")
    }
}

fn render_eval_text(r: &EvalReport) -> String {
    let mut out = String::new();
    let _ = writeln!(out, "# Dictio Editorial Quality Report");
    let _ = writeln!(
        out,
        "Pack: {} | edition={} | size={} ({} bytes) | records={} (headwords={}, forms={})",
        r.pack.path,
        r.pack.edition,
        fmt_mb(r.pack.file_bytes),
        r.pack.file_bytes,
        r.pack.total_records,
        r.pack.headwords,
        r.pack.forms
    );
    let _ = writeln!(
        out,
        "Eval set: {} unique words (anchor={}, machine={}, with_expectations={}; present={}, missing={})",
        r.eval_set.total,
        r.eval_set.anchor,
        r.eval_set.machine,
        r.eval_set.with_expectations,
        r.eval_set.present,
        r.eval_set.missing
    );
    let cats: Vec<String> = r
        .eval_set
        .by_category
        .iter()
        .map(|(k, v)| format!("{k}={v}"))
        .collect();
    let _ = writeln!(out, "Categories: {}", cats.join(", "));

    if let Some(fp) = &r.full_pack {
        let _ = writeln!(
            out,
            "\n## Full-Pack Structural Audit ({} records)",
            fp.scanned
        );
        let _ = writeln!(
            out,
            "- Integrity: json_errors={}, alias_mismatches={}, empty_shown_entries={}, broken_redirects={}",
            fp.json_errors, fp.alias_mismatches, fp.empty_shown_entries, fp.broken_redirect_count
        );
        let _ = writeln!(
            out,
            "- Preview format: tab_errors={}, blank={}, own(single_pos={}, multi_pos={}, missing_pos={}, empty_gloss={}), alias(old_tab_rel={}, new_rel_tab_gloss={}, left_only={}, empty={})",
            fp.preview.tab_errors,
            fp.preview.blank_previews,
            fp.preview.own_single_pos,
            fp.preview.own_multi_pos,
            fp.preview.own_missing_pos,
            fp.preview.own_empty_gloss,
            fp.preview.alias_old_style,
            fp.preview.alias_new_style,
            fp.preview.alias_left_only,
            fp.preview.alias_empty
        );
        let _ = writeln!(
            out,
            "- Payload sizes: avg_preview={:.1} B (total {}), avg_json={:.1} B (total {})",
            fp.avg_preview_bytes,
            fmt_mb(fp.total_preview_bytes),
            fp.avg_json_bytes,
            fmt_mb(fp.total_json_bytes)
        );
        if !fp.broken_redirect_samples.is_empty() {
            let _ = writeln!(out, "- Broken redirect samples (capped):");
            for s in &fp.broken_redirect_samples {
                let _ = writeln!(out, "  - {}", sanitize(s, 140));
            }
        }
        if !fp.preview_error_samples.is_empty() {
            let _ = writeln!(out, "- Preview error samples (capped):");
            for s in &fp.preview_error_samples {
                let _ = writeln!(out, "  - {}", sanitize(s, 140));
            }
        }
    }

    let _ = writeln!(out, "\n## Eval-Set Structural Invariants");
    let _ = writeln!(
        out,
        "- missing={}, json_errors={}, preview_tab_errors={}, alias_mismatches={}, broken_redirects={}, empty_shown={}",
        r.invariants.missing_entries,
        r.invariants.json_errors,
        r.invariants.preview_tab_errors,
        r.invariants.alias_mismatches,
        r.invariants.broken_redirects,
        r.invariants.empty_shown_senses
    );
    for s in &r.invariants.samples {
        let _ = writeln!(out, "  - {}", sanitize(s, 140));
    }

    let _ = writeln!(
        out,
        "\n## Curated Anchor Expectations ({}/{} passed, {} failed)",
        r.expectations.passed, r.expectations.checked, r.expectations.failed
    );
    for f in &r.expectations.failures {
        let lbl = if f.opening_label.is_empty() {
            String::new()
        } else {
            format!("({}) ", f.opening_label)
        };
        let _ = writeln!(
            out,
            "  - [FAIL] {} ({}/{} r={}) [{}] {lbl}{} -- {}",
            f.word,
            f.source.as_str(),
            f.category,
            f.rank,
            f.opening_pos,
            f.opening_gloss,
            f.reasons.join("; ")
        );
    }

    let _ = writeln!(
        out,
        "\n## Representative Queries & Resolution ({}/{} passed, {} failed)",
        r.queries.passed, r.queries.checked, r.queries.failed
    );
    for q in &r.queries.failures {
        let _ = writeln!(
            out,
            "  - [FAIL] {}: {:?} ({}) got={:?} -- {}",
            q.kind.as_str(),
            q.query,
            q.category,
            q.top,
            q.reasons.join("; ")
        );
    }

    let _ = writeln!(
        out,
        "\n## Editorial Review Candidates ({} flags across {} entries; anchor={}, machine={})",
        r.review_candidates.total_flags,
        r.review_candidates.total_flagged_entries,
        r.review_candidates.anchor_flags,
        r.review_candidates.machine_flags
    );
    let _ = writeln!(
        out,
        "Note: Review candidates are heuristic triage signals; false positives are expected and noted per detector."
    );
    for kind in FlagKind::ALL {
        let key = kind.as_str();
        let count = r
            .review_candidates
            .counts_by_kind
            .get(key)
            .copied()
            .unwrap_or(0);
        let _ = writeln!(out, "\n### {key} ({count}) -- {}", kind.note());
        if let Some(samples) = r.review_candidates.samples_by_kind.get(key) {
            for s in samples {
                let _ = writeln!(
                    out,
                    "  - {} ({}/{} r={}): {} | {}",
                    s.word,
                    s.source.as_str(),
                    s.category,
                    s.rank,
                    s.detail,
                    s.opening
                );
            }
        }
    }
    out
}

fn render_compare_text(r: &CompareReport) -> String {
    let mut out = String::new();
    let _ = writeln!(out, "# Dictio Edition Comparison Report");
    let _ = writeln!(
        out,
        "Old: {} (edition={}, size={}, records={}, headwords={}, forms={})",
        r.old_pack.path,
        r.old_pack.edition,
        fmt_mb(r.old_pack.file_bytes),
        r.old_pack.total_records,
        r.old_pack.headwords,
        r.old_pack.forms
    );
    let _ = writeln!(
        out,
        "New: {} (edition={}, size={}, records={}, headwords={}, forms={})",
        r.new_pack.path,
        r.new_pack.edition,
        fmt_mb(r.new_pack.file_bytes),
        r.new_pack.total_records,
        r.new_pack.headwords,
        r.new_pack.forms
    );
    let _ = writeln!(
        out,
        "Delta: size={} bytes ({:+.2}%), records={}, headwords={}, forms={}",
        fmt_signed(r.size_delta_bytes),
        r.size_delta_pct,
        fmt_signed(r.record_delta),
        fmt_signed(r.headword_delta),
        fmt_signed(r.form_delta)
    );

    if let Some(fd) = &r.full_diff {
        let _ = writeln!(out, "\n## Full-Pack Vocabulary, Integrity & Size Diff");
        let _ = writeln!(
            out,
            "- Added: {} (own={}, alias={}) | Removed: {} (own={}, alias={}) | Alias flips: alias->own={}, own->alias={}",
            fd.added_total,
            fd.added_own,
            fd.added_alias,
            fd.removed_total,
            fd.removed_own,
            fd.removed_alias,
            fd.alias_to_own,
            fd.own_to_alias
        );
        let _ = writeln!(
            out,
            "- First meanings changed: {} (own={}, alias_target={}) | opening_pos_changed={} | opening_label_changed={}",
            fd.first_meaning_changed_total,
            fd.first_meaning_changed_own,
            fd.first_meaning_changed_alias_target,
            fd.opening_pos_changed,
            fd.opening_label_changed
        );
        let _ = writeln!(
            out,
            "- Sensitive label shifts: opening(added={}, removed={}), shown_sense(added={}, removed={})",
            fd.sensitive_opening_added,
            fd.sensitive_opening_removed,
            fd.sensitive_any_added,
            fd.sensitive_any_removed
        );
        let _ = writeln!(
            out,
            "- Broken redirects: old={}, new={} (newly_broken={}, fixed={}, still_broken={})",
            fd.old_audit.broken_redirect_count,
            fd.new_audit.broken_redirect_count,
            fd.newly_broken_redirects,
            fd.fixed_broken_redirects,
            fd.still_broken_redirects
        );
        let _ = writeln!(
            out,
            "- Preview format: old(tab_err={}, own_single={}, own_multi={}, alias_old={}, alias_new={}) -> new(tab_err={}, own_single={}, own_multi={}, alias_old={}, alias_new={})",
            fd.old_audit.preview.tab_errors,
            fd.old_audit.preview.own_single_pos,
            fd.old_audit.preview.own_multi_pos,
            fd.old_audit.preview.alias_old_style,
            fd.old_audit.preview.alias_new_style,
            fd.new_audit.preview.tab_errors,
            fd.new_audit.preview.own_single_pos,
            fd.new_audit.preview.own_multi_pos,
            fd.new_audit.preview.alias_old_style,
            fd.new_audit.preview.alias_new_style
        );
        let _ = writeln!(
            out,
            "- Uncompressed payload: preview {} -> {} (avg {:.1} -> {:.1} B), json {} -> {} (avg {:.1} -> {:.1} B)",
            fmt_mb(fd.old_audit.total_preview_bytes),
            fmt_mb(fd.new_audit.total_preview_bytes),
            fd.old_audit.avg_preview_bytes,
            fd.new_audit.avg_preview_bytes,
            fmt_mb(fd.old_audit.total_json_bytes),
            fmt_mb(fd.new_audit.total_json_bytes),
            fd.old_audit.avg_json_bytes,
            fd.new_audit.avg_json_bytes
        );

        if !fd.added_samples.is_empty() {
            let _ = writeln!(out, "\n### Top-Ranked Added Headwords (capped)");
            for s in &fd.added_samples {
                let _ = writeln!(
                    out,
                    "  + {} (r={} alias={}): {}",
                    s.word, s.rank, s.is_alias, s.detail
                );
            }
        }
        if !fd.removed_samples.is_empty() {
            let _ = writeln!(out, "\n### Top-Ranked Removed Headwords (capped)");
            for s in &fd.removed_samples {
                let _ = writeln!(
                    out,
                    "  - {} (r={} alias={}): {}",
                    s.word, s.rank, s.is_alias, s.detail
                );
            }
        }
        if !fd.alias_flip_samples.is_empty() {
            let _ = writeln!(out, "\n### Top-Ranked Alias Status Flips (capped)");
            for s in &fd.alias_flip_samples {
                let _ = writeln!(out, "  ~ {} (r={}): {}", s.word, s.rank, s.detail);
            }
        }
        if !fd.first_meaning_samples.is_empty() {
            let _ = writeln!(
                out,
                "\n### Top-Ranked Changed First Meanings (full pack, capped)"
            );
            for c in &fd.first_meaning_samples {
                let _ = writeln!(
                    out,
                    "  * {} (r={}->{} [{}]): [{} {}] {}  ==>  [{} {}] {}",
                    c.word,
                    c.old_rank,
                    c.new_rank,
                    c.change_kinds.join(","),
                    c.old_pos,
                    c.old_label,
                    c.old_gloss,
                    c.new_pos,
                    c.new_label,
                    c.new_gloss
                );
            }
        }
        if !fd.sensitive_shift_samples.is_empty() {
            let _ = writeln!(out, "\n### Sensitive Label Shifts (full pack, capped)");
            for s in &fd.sensitive_shift_samples {
                let _ = writeln!(
                    out,
                    "  ! {} (r={} {} {}): {:?} -> {:?} | {}",
                    s.word, s.rank, s.scope, s.direction, s.old_labels, s.new_labels, s.new_gloss
                );
            }
        }
        if !fd.newly_broken_samples.is_empty() {
            let _ = writeln!(out, "\n### Newly Broken Redirects (capped)");
            for s in &fd.newly_broken_samples {
                let _ = writeln!(out, "  ! {}", sanitize(s, 140));
            }
        }
        if !fd.fixed_broken_samples.is_empty() {
            let _ = writeln!(out, "\n### Fixed Broken Redirects (capped)");
            for s in &fd.fixed_broken_samples {
                let _ = writeln!(out, "  + {}", sanitize(s, 140));
            }
        }
    }

    let ed = &r.eval_diff;
    let _ = writeln!(out, "\n## Evaluation Set Diff ({} words)", ed.total);
    let _ = writeln!(
        out,
        "- Curated expectations: {}/{} -> {}/{} (regressions={}, improvements={})",
        ed.expectation_old_passed,
        ed.expectation_checked,
        ed.expectation_new_passed,
        ed.expectation_checked,
        ed.regression_count,
        ed.improvement_count
    );
    let _ = writeln!(
        out,
        "- Changed opening meanings: {} (anchor={}, machine={}); opening_label_changed={}; eval_added={}, eval_removed={}",
        ed.changed_first_meanings_total,
        ed.changed_first_meanings_anchor,
        ed.changed_first_meanings_machine,
        ed.changed_opening_labels_total,
        ed.added_in_new.len(),
        ed.removed_in_new.len()
    );
    let _ = writeln!(out, "- Review candidate flag deltas:");
    for (k, (o, n, d)) in &ed.flag_deltas {
        let _ = writeln!(out, "  - {k:<25} {o:4} -> {n:4} ({})", fmt_signed(*d));
    }
    if !ed.expectation_regressions.is_empty() {
        let _ = writeln!(out, "\n### Expectation Regressions (PASS -> FAIL)");
        for f in &ed.expectation_regressions {
            let _ = writeln!(
                out,
                "  - {} ({}/{} r={}): [{}] {} -- {}",
                f.word,
                f.source.as_str(),
                f.category,
                f.rank,
                f.opening_pos,
                f.opening_gloss,
                f.reasons.join("; ")
            );
        }
    }
    if !ed.expectation_improvements.is_empty() {
        let _ = writeln!(out, "\n### Expectation Improvements (FAIL -> PASS)");
        for s in &ed.expectation_improvements {
            let _ = writeln!(out, "  + {s}");
        }
    }
    if !ed.changed_first_meaning_samples.is_empty() {
        let _ = writeln!(out, "\n### Eval-Set Changed First Meanings (capped)");
        for c in &ed.changed_first_meaning_samples {
            let src = c.source.map_or("?", SourceKind::as_str);
            let cat = c.category.as_deref().unwrap_or("?");
            let _ = writeln!(
                out,
                "  * {} ({src}/{cat} r={}->{} [{}]): [{} {}] {}  ==>  [{} {}] {}",
                c.word,
                c.old_rank,
                c.new_rank,
                c.change_kinds.join(","),
                c.old_pos,
                c.old_label,
                c.old_gloss,
                c.new_pos,
                c.new_label,
                c.new_gloss
            );
        }
    }
    if !ed.sensitive_shifts.is_empty() {
        let _ = writeln!(out, "\n### Eval-Set Sensitive Label Shifts");
        for s in &ed.sensitive_shifts {
            let src = s.source.map_or("?", SourceKind::as_str);
            let cat = s.category.as_deref().unwrap_or("?");
            let _ = writeln!(
                out,
                "  ! {} ({src}/{cat} r={} {} {}): {:?} -> {:?} | {}",
                s.word, s.rank, s.scope, s.direction, s.old_labels, s.new_labels, s.new_gloss
            );
        }
    }

    let qd = &r.query_diff;
    let _ = writeln!(
        out,
        "\n## Representative Suggestion & Resolution Diff ({} queries)",
        qd.checked
    );
    let _ = writeln!(
        out,
        "- Passed: {}/{} -> {}/{} | top1_changed={} | top5_changed={} | guess_mode_changed={} | regressions={} | improvements={}",
        qd.old_passed,
        qd.checked,
        qd.new_passed,
        qd.checked,
        qd.top1_changed,
        qd.top5_changed,
        qd.guess_mode_changed,
        qd.regressions.len(),
        qd.improvements.len()
    );
    if !qd.regressions.is_empty() {
        let _ = writeln!(out, "\n### Query Regressions");
        for c in &qd.regressions {
            let _ = writeln!(
                out,
                "  - {}: {:?} ({}): {:?} -> {:?}",
                c.kind.as_str(),
                c.query,
                c.category,
                c.old_top,
                c.new_top
            );
        }
    }
    if !qd.improvements.is_empty() {
        let _ = writeln!(out, "\n### Query Improvements");
        for c in &qd.improvements {
            let _ = writeln!(
                out,
                "  + {}: {:?} ({}): {:?} -> {:?}",
                c.kind.as_str(),
                c.query,
                c.category,
                c.old_top,
                c.new_top
            );
        }
    }
    if !qd.ranking_changes.is_empty() {
        let _ = writeln!(out, "\n### Suggestion Ranking Changes (capped)");
        for c in &qd.ranking_changes {
            let _ = writeln!(
                out,
                "  * {}: {:?} ({}{}): {:?} -> {:?}",
                c.kind.as_str(),
                c.query,
                c.category,
                if c.top1_changed { ", TOP-1" } else { "" },
                c.old_top,
                c.new_top
            );
        }
    }

    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use dictio_core::{pack::write, text::key};
    use std::io::Write as _;

    fn build_pack(mut items: Vec<write::Item>, edition: &str) -> (tempfile::NamedTempFile, Pack) {
        items.sort_by(|a, b| a.key.cmp(&b.key).then_with(|| a.display.cmp(&b.display)));
        let blocks: Vec<_> = write::blocks(&items, 4096)
            .into_iter()
            .map(|(first, b)| (first, b.len(), zstd::bulk::compress(&b, 1).unwrap()))
            .collect();
        let meta = format!(r#"{{"edition":"{edition}"}}"#);
        let bytes = write::assemble(&items, &blocks, &meta);
        let mut f = tempfile::NamedTempFile::new().unwrap();
        f.write_all(&bytes).unwrap();
        f.flush().unwrap();
        let pack = Pack::open(f.as_file(), 0, bytes.len()).unwrap();
        (f, pack)
    }

    fn make_item(word: &str, rank: u8, preview: &str, json: &str) -> write::Item {
        write::Item {
            key: key(word),
            rank,
            display: word.to_owned(),
            preview: preview.to_owned(),
            json: json.to_owned(),
        }
    }

    #[test]
    fn sanitize_strips_control_chars_and_caps_length() {
        let raw = "hello\t\x1b[31mworld\r\n   test";
        assert_eq!(sanitize(raw, 50), "hello [31mworld test");
        assert_eq!(sanitize("abcdefghij", 5), "abcde…");
    }

    #[test]
    fn compare_handles_old_and_new_preview_formats_and_detects_all_diff_classes() {
        let old_items = vec![
            make_item(
                "go",
                110,
                "verb, noun\tTo move from one place to another.",
                r#"{"words":[{"parts":[{"pos":"verb","senses":[{"gloss":"To move from one place to another."}]}]}]}"#,
            ),
            make_item(
                "went",
                100 | ALIAS,
                "\tsimple past of go",
                r#"{"see":[["go","simple past of go"]]}"#,
            ),
            make_item(
                "tell",
                90,
                "verb\tTo count items.",
                r#"{"words":[{"parts":[{"pos":"verb","senses":[{"label":"archaic","gloss":"To count items."}]}]}]}"#,
            ),
            make_item(
                "pussy",
                70,
                "noun\tA cat or kitten.",
                r#"{"words":[{"parts":[{"pos":"noun","senses":[{"gloss":"A cat or kitten."}]}]}]}"#,
            ),
            make_item(
                "obsoleteword",
                40,
                "noun\tAn old word.",
                r#"{"words":[{"parts":[{"pos":"noun","senses":[{"gloss":"An old word."}]}]}]}"#,
            ),
            make_item(
                "danglingold",
                30 | ALIAS,
                "\tvariant of missingold",
                r#"{"see":[["missingold","variant of missingold"]]}"#,
            ),
        ];

        // New pack uses the new single-pos and `relation\tmeaning` preview format,
        // fixes `tell`, introduces a sensitive opening on `pussy`, removes `obsoleteword`,
        // adds `newword`, fixes `danglingold`, and introduces a new broken redirect `danglingnew`.
        let new_items = vec![
            make_item(
                "go",
                110,
                "verb\tTo move from one place to another.",
                r#"{"words":[{"parts":[{"pos":"verb","senses":[{"gloss":"To move from one place to another."}]}]}]}"#,
            ),
            make_item(
                "went",
                100 | ALIAS,
                "simple past of go\tTo move from one place to another.",
                r#"{"see":[["go","simple past of go"]]}"#,
            ),
            make_item(
                "tell",
                90,
                "verb\tTo inform or narrate.",
                r#"{"words":[{"parts":[{"pos":"verb","senses":[{"gloss":"To inform or narrate."}]}]}]}"#,
            ),
            make_item(
                "pussy",
                70,
                "noun\tVulgar anatomical sense.",
                r#"{"words":[{"parts":[{"pos":"noun","senses":[{"label":"vulgar, slang","gloss":"Vulgar anatomical sense."}]}]}]}"#,
            ),
            make_item(
                "newword",
                55,
                "noun\tA newly added word.",
                r#"{"words":[{"parts":[{"pos":"noun","senses":[{"gloss":"A newly added word."}]}]}]}"#,
            ),
            make_item(
                "danglingold",
                30 | ALIAS,
                "variant of go\tTo move from one place to another.",
                r#"{"see":[["go","variant of go"]]}"#,
            ),
            make_item(
                "danglingnew",
                25 | ALIAS,
                "variant of nowhere\t",
                r#"{"see":[["nowhere","variant of nowhere"]]}"#,
            ),
        ];

        let (_f1, old_pack) = build_pack(old_items, "2026-01-01");
        let (_f2, new_pack) = build_pack(new_items, "2026-02-01");

        let diff = diff_full_packs(&old_pack, &new_pack, 10);

        // Preview format detection across old vs new packs
        assert_eq!(diff.old_audit.preview.tab_errors, 0);
        assert_eq!(diff.new_audit.preview.tab_errors, 0);
        assert_eq!(diff.old_audit.preview.alias_old_style, 2);
        assert_eq!(diff.old_audit.preview.alias_new_style, 0);
        assert_eq!(diff.new_audit.preview.alias_old_style, 0);
        assert_eq!(diff.new_audit.preview.alias_new_style, 2);
        assert_eq!(diff.new_audit.preview.alias_left_only, 1);
        assert_eq!(diff.old_audit.preview.own_multi_pos, 1);
        assert_eq!(diff.new_audit.preview.own_multi_pos, 0);

        // Added/removed
        assert_eq!(diff.added_total, 2); // newword, danglingnew
        assert_eq!(diff.removed_total, 1); // obsoleteword

        // Changed first meanings: `tell`, `pussy`, and `danglingold` (redirect target changed).
        // Crucially, `go` and `went` are NOT counted as changed first meanings despite preview format migration!
        assert_eq!(diff.first_meaning_changed_total, 3);
        assert_eq!(diff.first_meaning_changed_own, 2);
        assert_eq!(diff.first_meaning_changed_alias_target, 1);
        assert_eq!(diff.opening_label_changed, 2); // tell (archaic->none), pussy (none->vulgar, slang)

        // Sensitive label shifts
        assert_eq!(diff.sensitive_opening_added, 1);
        assert_eq!(diff.sensitive_opening_removed, 0);

        // Broken redirects
        assert_eq!(diff.old_audit.broken_redirect_count, 1);
        assert_eq!(diff.new_audit.broken_redirect_count, 1);
        assert_eq!(diff.newly_broken_redirects, 1);
        assert_eq!(diff.fixed_broken_redirects, 1);
        assert_eq!(diff.still_broken_redirects, 0);
    }

    #[test]
    fn independent_forms_need_both_the_relation_and_a_useful_preview() {
        let item = EvalItem {
            word: "ran".to_owned(),
            source: SourceKind::Anchor,
            category: "inflection".to_owned(),
            expect_pos: vec!["verb".to_owned()],
            expect_groups: split_expect_groups("gloss:past of run;preview:move quickly"),
            forbid_terms: Vec::new(),
            notes: String::new(),
        };
        let mut snap = OpeningSnapshot {
            exists: true,
            pos: "verb".to_owned(),
            gloss: "Simple past of run".to_owned(),
            preview_right: "To move quickly.".to_owned(),
            ..OpeningSnapshot::default()
        };
        assert!(check_expectations(&item, &snap).is_none());
        snap.preview_right = snap.gloss.clone();
        assert!(check_expectations(&item, &snap).is_some());
        snap.gloss = "To move quickly.".to_owned();
        assert!(check_expectations(&item, &snap).is_some());
        snap.preview_right = snap.gloss.clone();
        assert!(check_expectations(&item, &snap).is_some());
    }

    #[test]
    fn detectors_flag_expected_editorial_issues() {
        let items = vec![
            make_item(
                "badcirc",
                80,
                "noun\tThe act of badcirc.",
                r#"{"words":[{"parts":[{"pos":"noun","senses":[{"gloss":"The act of badcirc."}]}]}]}"#,
            ),
            make_item(
                "badhead",
                80,
                "noun\tGovernment such as",
                r#"{"words":[{"parts":[{"pos":"noun","senses":[{"gloss":"Government such as"}]}]}]}"#,
            ),
            make_item(
                "badredir",
                80,
                "noun\tAlternative form of good.",
                r#"{"words":[{"parts":[{"pos":"noun","senses":[{"gloss":"Alternative form of good."}]}]}]}"#,
            ),
            make_item(
                "baddup",
                80,
                "noun\tA clear meaning (see Wikipedia).",
                r#"{"words":[{"parts":[{"pos":"noun","senses":[{"label":"slang, slang","gloss":"A clear meaning (see Wikipedia)."},{"gloss":"A clear meaning (see Wikipedia)."}]}]}]}"#,
            ),
        ];
        let (_f, pack) = build_pack(items, "test");
        for (word, expected_flag) in [
            ("badcirc", FlagKind::CircularGloss),
            ("badhead", FlagKind::IncompleteHeading),
            ("badredir", FlagKind::JustRedirectVariant),
            ("baddup", FlagKind::DuplicateOrGlossIssue),
            ("baddup", FlagKind::LabelIssue),
        ] {
            let eval_item = EvalItem {
                word: word.to_owned(),
                source: SourceKind::Anchor,
                category: "common".to_owned(),
                expect_pos: Vec::new(),
                expect_groups: Vec::new(),
                forbid_terms: Vec::new(),
                notes: String::new(),
            };
            let (snap, loaded) = snapshot_word(&pack, word);
            let (_, rec, entry) = loaded.unwrap();
            let flags = check_flags(&eval_item, &snap, &rec, &entry);
            assert!(
                flags.iter().any(|f| f.kind == expected_flag),
                "{word} did not trigger {}",
                expected_flag.as_str()
            );
        }
    }
}
