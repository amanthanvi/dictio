//! The `.dictio` file: one read-only, memory-mapped dictionary.
//!
//! ```text
//! magic      "DICTIO01"
//! header     nine little-endian u64 values, see `Header`
//! meta       JSON: edition, counts, sources and licences
//! keys       FST from search key to `first id << 8 | number of ids`
//! ranks      one byte per id: how common the word is, plus an alias bit
//! blocks     index: a u64 file offset, then a u32 first id, per block (+1)
//! data       zstd frames of consecutive records
//! optional   app-only summaries and wildcard index (see pack/mobile.rs)
//! ```
//!
//! Ids are assigned in key order. A prefix is therefore a contiguous id range,
//! and alphabetical neighbours are neighbouring ids.

use std::{
    collections::{HashMap, VecDeque},
    fs::File,
    io,
    ops::Range,
    sync::{Arc, Mutex, OnceLock, atomic::AtomicU8},
};

use fst::Map;
use memmap2::{Mmap, MmapOptions};

mod mobile;
mod patterns;
pub(crate) use patterns::CandidateGroups;

pub const MAGIC: &[u8; 8] = b"DICTIO01";
pub const HEADER_LEN: usize = 8 + 9 * 8;
/// Set in a rank byte when the id only points at another headword.
pub const ALIAS: u8 = 0x80;

const CACHED_BLOCKS: usize = 24;
/// Decoded records kept for repeats: forms and neighbours as the reader types.
/// Bounded by both count and bytes so long entries cannot grow the cache.
const CACHED_RECORDS: usize = 2048;
const CACHED_RECORD_BYTES: usize = 2 * 1024 * 1024;
const CACHED_SUMMARY_BYTES: usize = 1024 * 1024;

struct Header {
    meta: (usize, usize),
    keys: (usize, usize),
    ranks: usize,
    ids: usize,
    index: usize,
    blocks: usize,
    data: usize,
}

struct Region {
    map: Arc<Mmap>,
    start: usize,
    end: usize,
}

impl AsRef<[u8]> for Region {
    fn as_ref(&self) -> &[u8] {
        &self.map[self.start..self.end]
    }
}

pub struct Pack {
    map: Arc<Mmap>,
    keys: Map<Region>,
    header: Header,
    cache: Mutex<Vec<(usize, Arc<Vec<u8>>)>>,
    records: Mutex<RecordCache<Record>>,
    summaries: Mutex<RecordCache<Arc<Summary>>>,
    checked_summaries: OnceLock<bool>,
    checked_patterns: OnceLock<bool>,
    pub(crate) rank_maxima: OnceLock<Box<[AtomicU8]>>,
}

/// One headword: its exact spelling, a one-line summary, and its JSON.
#[derive(Clone)]
pub struct Record {
    bytes: Arc<[u8]>,
    display_end: usize,
    preview_end: usize,
}

/// Most results need only the first two fields. A few common words have
/// hundreds of definitions. They should not evict hundreds of other hits.
pub(crate) struct Summary {
    text: Box<str>,
    split: usize,
    detail: OnceLock<Option<String>>,
}

impl Summary {
    pub(crate) fn display(&self) -> &str {
        &self.text[..self.split]
    }
    pub(crate) fn preview(&self) -> &str {
        &self.text[self.split + 1..]
    }

    /// The first pronunciation, or the base word for a redirect. Avoid
    /// parsing JSON for ordinary secondary results or retaining long text.
    pub(crate) fn detail(&self, load: impl FnOnce() -> Option<String>) -> Option<String> {
        if let Some(value) = self.detail.get() {
            return value.clone();
        }
        let value = load();
        if value.as_ref().is_none_or(|text| text.len() <= 128) {
            let _ = self.detail.set(value.clone());
        }
        value
    }
}

impl Record {
    pub fn display(&self) -> &str {
        std::str::from_utf8(&self.bytes[..self.display_end]).unwrap_or_default()
    }
    /// Leading part of speech or form relation and the first meaning, separated by a tab.
    pub fn preview(&self) -> &str {
        std::str::from_utf8(&self.bytes[self.display_end + 1..self.preview_end]).unwrap_or_default()
    }
    pub fn json(&self) -> &str {
        std::str::from_utf8(&self.bytes[self.preview_end + 1..]).unwrap_or_default()
    }
}

/// A page of suggestions can touch more blocks than the block cache holds.
/// Copy only the requested records. FIFO keeps hits read-only and misses
/// constant-time even after many unrelated searches.
struct RecordCache<T> {
    by_id: HashMap<u32, T>,
    order: VecDeque<(u32, usize)>,
    bytes: usize,
    limit: usize,
}

impl<T: Clone> RecordCache<T> {
    fn new(limit: usize) -> Self {
        Self {
            by_id: HashMap::new(),
            order: VecDeque::new(),
            bytes: 0,
            limit,
        }
    }

    fn insert(&mut self, id: u32, item: &T, size: usize) {
        // Another lookup can finish decompressing the same record first.
        if size > self.limit || self.by_id.contains_key(&id) {
            return;
        }
        while self.order.len() >= CACHED_RECORDS || self.bytes + size > self.limit {
            let (oldest, bytes) = self.order.pop_front().unwrap();
            self.by_id.remove(&oldest);
            self.bytes -= bytes;
        }
        self.by_id.insert(id, item.clone());
        self.order.push_back((id, size));
        self.bytes += size;
    }
}

fn corrupt(what: &str) -> io::Error {
    io::Error::new(
        io::ErrorKind::InvalidData,
        format!("dictionary file: {what}"),
    )
}

impl Pack {
    /// Maps `len` bytes at `offset`. Android stores the dictionary uncompressed
    /// inside the APK, so it is read from there without being copied out.
    pub fn open(file: &File, offset: u64, len: usize) -> io::Result<Pack> {
        // SAFETY: the file is part of the signed app bundle and is never
        // written to while the app runs.
        let map = Arc::new(unsafe { MmapOptions::new().offset(offset).len(len).map(file)? });
        if map.len() < HEADER_LEN || &map[..8] != MAGIC {
            return Err(corrupt("unrecognised format"));
        }
        let field = |i: usize| u64_at(&map, 8 + i * 8) as usize;
        let header = Header {
            meta: (field(0), field(1)),
            keys: (field(2), field(3)),
            ranks: field(4),
            ids: field(5),
            index: field(6),
            blocks: field(7),
            data: field(8),
        };
        let end = |start: usize, len: usize| start.checked_add(len);
        let index_len = header.blocks.checked_add(1).and_then(|n| n.checked_mul(12));
        let ends = [
            end(header.meta.0, header.meta.1),
            end(header.keys.0, header.keys.1),
            end(header.ranks, header.ids),
            index_len.and_then(|len| end(header.index, len)),
            Some(header.data),
        ];
        if header.ids == 0 || ends.iter().any(|e| e.is_none_or(|e| e > map.len())) {
            return Err(corrupt("truncated"));
        }
        let region = Region {
            map: map.clone(),
            start: header.keys.0,
            end: header.keys.0 + header.keys.1,
        };
        let keys = Map::new(region).map_err(|_| corrupt("bad key index"))?;
        Ok(Pack {
            map,
            keys,
            header,
            cache: Mutex::new(Vec::new()),
            records: Mutex::new(RecordCache::new(CACHED_RECORD_BYTES)),
            summaries: Mutex::new(RecordCache::new(CACHED_SUMMARY_BYTES)),
            checked_summaries: OnceLock::new(),
            checked_patterns: OnceLock::new(),
            rank_maxima: OnceLock::new(),
        })
    }

    pub fn meta(&self) -> &str {
        let (start, len) = self.header.meta;
        std::str::from_utf8(&self.map[start..start + len]).unwrap_or_default()
    }

    pub fn len(&self) -> u32 {
        self.header.ids as u32
    }

    pub fn is_empty(&self) -> bool {
        self.header.ids == 0
    }

    pub fn keys(&self) -> &Map<impl AsRef<[u8]>> {
        &self.keys
    }

    pub fn ranks(&self) -> &[u8] {
        &self.map[self.header.ranks..self.header.ranks + self.header.ids]
    }

    pub fn is_alias(&self, id: u32) -> bool {
        self.ranks()[id as usize] & ALIAS != 0
    }

    /// Ids of every headword that shares `key`.
    pub fn ids(&self, key: &str) -> std::ops::Range<u32> {
        self.keys.get(key).map_or(0..0, unpack)
    }

    /// Ids of every headword whose key starts with `prefix`.
    pub fn prefix(&self, prefix: &str) -> Range<u32> {
        self.prefix_and_ids(prefix).0
    }

    /// Keys and their ids are sorted together. A transition's output
    /// starts its subtree. The next sibling, or the parent's upper bound
    /// for a last child, starts the next one. This finds exact spellings
    /// and both prefix bounds in one descent, without building a stream.
    pub(crate) fn prefix_and_ids(&self, prefix: &str) -> (Range<u32>, Range<u32>) {
        let fst = self.keys.as_fst();
        let mut node = fst.root();
        let mut value = 0;
        let mut end = self.len();
        for byte in prefix.bytes() {
            let Some(i) = node.find_input(byte) else {
                // Preserve the insertion point for a missing prefix.
                if let Some(step) = node.transitions().find(|step| step.inp > byte) {
                    end = unpack(value + step.out.value()).start;
                }
                return (end..end, 0..0);
            };
            if i + 1 < node.len() {
                end = unpack(value + node.transition(i + 1).out.value()).start;
            }
            let step = node.transition(i);
            value += step.out.value();
            node = fst.node(step.addr);
        }
        let exact = if node.is_final() {
            unpack(value + node.final_output().value())
        } else {
            0..0
        };
        (unpack(value).start..end, exact)
    }

    pub fn record(&self, id: u32) -> Option<Record> {
        if let Some(record) = self
            .records
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .by_id
            .get(&id)
            .cloned()
        {
            return Some(record);
        }
        let record = self.read_record(id, |bytes, display_end, preview_end| {
            Some(Record {
                bytes: bytes.into(),
                display_end,
                preview_end,
            })
        })?;
        self.records
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .insert(id, &record, record.bytes.len());
        Some(record)
    }

    pub(crate) fn summary(&self, id: u32) -> Option<Arc<Summary>> {
        self.result_summary(id, false)
    }

    pub(crate) fn result_summary(&self, id: u32, bulk: bool) -> Option<Arc<Summary>> {
        if let Some(hit) = self
            .summaries
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .by_id
            .get(&id)
            .cloned()
        {
            return Some(hit);
        }
        let hit = self.read_summary(id, bulk, |text, split| {
            Some(Arc::new(Summary {
                text: text.into(),
                split,
                detail: OnceLock::new(),
            }))
        })?;
        // Account for the largest optional detail we allow above.
        self.summaries
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .insert(id, &hit, hit.text.len() + 128);
        Some(hit)
    }

    /// Borrow the spelling and preview from the index or a decompressed
    /// block. Large imports and exports never need an owned cache entry.
    pub(crate) fn read_summary<T>(
        &self,
        id: u32,
        use_index: bool,
        read: impl FnOnce(&str, usize) -> Option<T>,
    ) -> Option<T> {
        if use_index && let Some((text, split)) = self.indexed_summary(id) {
            return read(text, split);
        }
        self.read_record(id, |bytes, split, end| {
            read(std::str::from_utf8(&bytes[..end]).ok()?, split)
        })
    }

    fn read_record<T>(
        &self,
        id: u32,
        read: impl FnOnce(&[u8], usize, usize) -> Option<T>,
    ) -> Option<T> {
        if id >= self.len() {
            return None;
        }
        let firsts = self.header.index + (self.header.blocks + 1) * 8;
        let first = |b: usize| u32_at(&self.map, firsts + b * 4);
        // The last block whose first id is not past `id`.
        let (mut lo, mut hi) = (0, self.header.blocks);
        while hi - lo > 1 {
            let mid = (lo + hi) / 2;
            if first(mid) <= id { lo = mid } else { hi = mid }
        }
        let count = (first(lo + 1) - first(lo)) as usize;
        let nth = (id - first(lo)) as usize;
        let block = self.block(lo)?;

        let base = (count + 1) * 4;
        let start = base + u32_at(&block, nth * 4) as usize;
        let end = base + u32_at(&block, nth * 4 + 4) as usize;
        let bytes = block.get(start..end)?;
        let display_end = bytes.iter().position(|&b| b == 0)?;
        let preview_end =
            display_end + 1 + bytes[display_end + 1..].iter().position(|&b| b == 0)?;
        read(bytes, display_end, preview_end)
    }

    fn cached(&self, n: usize) -> Option<Arc<Vec<u8>>> {
        let mut cache = self.cache.lock().unwrap_or_else(|e| e.into_inner());
        let i = cache.iter().position(|(k, _)| *k == n)?;
        let hit = cache.remove(i);
        cache.push(hit.clone());
        Some(hit.1)
    }

    fn block(&self, n: usize) -> Option<Arc<Vec<u8>>> {
        if let Some(block) = self.cached(n) {
            return Some(block);
        }
        // Unpacked without the lock, so that lookups do not wait for each other.
        let at =
            |b: usize| self.header.data + u64_at(&self.map, self.header.index + b * 8) as usize;
        let frame = self.map.get(at(n)..at(n + 1))?;
        let mut size = [0; 4];
        size.copy_from_slice(frame.get(..4)?);
        let size = u32::from_le_bytes(size) as usize;
        let out = zstd::bulk::decompress(&frame[4..], size).ok()?;
        if out.len() != size {
            return None;
        }
        let block = Arc::new(out);
        let mut cache = self.cache.lock().unwrap_or_else(|e| e.into_inner());
        if cache.iter().all(|(k, _)| *k != n) {
            if cache.len() == CACHED_BLOCKS {
                cache.remove(0);
            }
            cache.push((n, block.clone()));
        }
        Some(block)
    }
}

pub fn unpack(value: u64) -> std::ops::Range<u32> {
    let first = (value >> 8) as u32;
    first..first + (value & 0xFF) as u32
}

#[test]
fn record_cache_bounds_payload_and_handles_concurrent_inserts() {
    let mut cache = RecordCache::new(CACHED_RECORD_BYTES);
    for id in 0..=CACHED_RECORDS as u32 {
        cache.insert(id, &id, 8);
        cache.insert(id, &id, 8);
    }
    assert_eq!(cache.bytes, CACHED_RECORDS * 8);
    assert_eq!(cache.order.len(), CACHED_RECORDS);
    assert!(!cache.by_id.contains_key(&0));
    cache.insert(0, &0, CACHED_RECORD_BYTES);
    assert_eq!(cache.by_id.len(), 1);
    cache.insert(1, &1, CACHED_RECORD_BYTES + 1);
    assert_eq!(cache.bytes, CACHED_RECORD_BYTES);
    assert!(cache.by_id.contains_key(&0));
}

fn u32_at(bytes: &[u8], at: usize) -> u32 {
    u32::from_le_bytes(bytes[at..at + 4].try_into().unwrap())
}

fn u64_at(bytes: &[u8], at: usize) -> u64 {
    u64::from_le_bytes(bytes[at..at + 8].try_into().unwrap())
}

/// Lays out the file. It lives beside the reader so the two cannot drift apart.
pub mod write {
    use super::{HEADER_LEN, MAGIC};

    pub struct Item {
        pub key: String,
        pub rank: u8,
        pub display: String,
        pub preview: String,
        pub json: String,
    }

    /// Splits sorted items into runs of about `target` bytes, returning
    /// each run's first index and its uncompressed bytes.
    pub fn blocks(items: &[Item], target: usize) -> Vec<(usize, Vec<u8>)> {
        plan_blocks(items, target)
            .into_iter()
            .map(|block| (block.first, block.encode()))
            .collect()
    }

    /// A contiguous range of sorted items, ready to encode on a worker.
    pub struct Block<'a> {
        pub first: usize,
        items: &'a [Item],
        size: usize,
    }

    /// Plan the runs without copying their contents. A worker encodes just
    /// the block it is about to compress.
    pub fn plan_blocks(items: &[Item], target: usize) -> Vec<Block<'_>> {
        let mut out = Vec::new();
        let mut start = 0;
        while start < items.len() {
            let (mut end, mut size) = (start, 0);
            while end < items.len() && (end == start || size < target) {
                let i = &items[end];
                size += i.display.len() + i.preview.len() + i.json.len() + 2;
                end += 1;
            }
            out.push(Block {
                first: start,
                items: &items[start..end],
                size,
            });
            start = end;
        }
        out
    }

    impl Block<'_> {
        /// Encode little-endian offsets relative to the start of the record
        /// body, followed by the display, preview and JSON bytes for each item.
        pub fn encode(&self) -> Vec<u8> {
            // Reserve space for the initial zero and one end offset per item.
            let header = (self.items.len() + 1) * 4;
            let mut block = Vec::with_capacity(header + self.size);
            block.resize(header, 0);
            for (n, i) in self.items.iter().enumerate() {
                for part in [&i.display, &i.preview] {
                    block.extend_from_slice(part.as_bytes());
                    block.push(0);
                }
                block.extend_from_slice(i.json.as_bytes());
                let end = (block.len() - header) as u32;
                let at = (n + 1) * 4;
                block[at..at + 4].copy_from_slice(&end.to_le_bytes());
            }
            block
        }
    }

    /// `items` must be sorted by key. `compressed` holds a zstd frame for each
    /// run from [`blocks`] or [`plan_blocks`], with its first index and original length.
    pub fn assemble(items: &[Item], compressed: &[(usize, usize, Vec<u8>)], meta: &str) -> Vec<u8> {
        let mut keys = fst::MapBuilder::memory();
        let mut i = 0;
        while i < items.len() {
            let count = items[i..]
                .iter()
                .take_while(|x| x.key == items[i].key)
                .count();
            assert!(
                count < 256,
                "too many headwords share the key {:?}",
                items[i].key
            );
            keys.insert(&items[i].key, (i as u64) << 8 | count as u64)
                .expect("sorted keys");
            i += count;
        }
        let keys = keys.into_inner().expect("in-memory write");

        let meta_at = HEADER_LEN;
        let keys_at = meta_at + meta.len();
        let ranks_at = keys_at + keys.len();
        let index_at = ranks_at + items.len();
        let data_at = index_at + (compressed.len() + 1) * 12;

        let mut out = MAGIC.to_vec();
        for v in [
            meta_at,
            meta.len(),
            keys_at,
            keys.len(),
            ranks_at,
            items.len(),
            index_at,
            compressed.len(),
            data_at,
        ] {
            out.extend((v as u64).to_le_bytes());
        }
        out.extend(meta.bytes());
        out.extend(keys);
        out.extend(items.iter().map(|i| i.rank));
        let mut offset = 0u64;
        for (_, _, frame) in compressed {
            out.extend(offset.to_le_bytes());
            offset += frame.len() as u64 + 4;
        }
        out.extend(offset.to_le_bytes());
        for first in compressed.iter().map(|c| c.0).chain([items.len()]) {
            out.extend((first as u32).to_le_bytes());
        }
        for (_, size, frame) in compressed {
            out.extend((*size as u32).to_le_bytes());
            out.extend(frame);
        }
        out
    }
}
