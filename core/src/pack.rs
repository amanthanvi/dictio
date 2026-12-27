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
//! ```
//!
//! Ids are assigned in key order. A prefix is therefore a contiguous id range,
//! and alphabetical neighbours are neighbouring ids.

use std::{collections::{HashMap, VecDeque}, fs::File, io, sync::{Arc, Mutex}};

use fst::{IntoStreamer, Map, Streamer};
use memmap2::{Mmap, MmapOptions};

pub const MAGIC: &[u8; 8] = b"DICTIO01";
pub const HEADER_LEN: usize = 8 + 9 * 8;
/// Set in a rank byte when the id only points at another headword.
pub const ALIAS: u8 = 0x80;

const CACHED_BLOCKS: usize = 24;
/// Decoded records kept for repeats: forms and neighbours as the reader types.
/// Bounded by both count and bytes so long entries cannot grow the cache.
const CACHED_RECORDS: usize = 2048;
const CACHED_RECORD_BYTES: usize = 3 * 1024 * 1024;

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
    records: Mutex<RecordCache>,
}

/// One headword: its exact spelling, a one-line summary, and its JSON.
#[derive(Clone)]
pub struct Record {
    bytes: Arc<[u8]>,
    display_end: usize,
    preview_end: usize,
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
#[derive(Default)]
struct RecordCache {
    by_id: HashMap<u32, Record>,
    order: VecDeque<u32>,
    bytes: usize,
}

impl RecordCache {
    fn insert(&mut self, id: u32, record: &Record) {
        let size = record.bytes.len();
        // Another lookup can finish decompressing the same record first.
        if size > CACHED_RECORD_BYTES || self.by_id.contains_key(&id) {
            return;
        }
        while self.order.len() >= CACHED_RECORDS || self.bytes + size > CACHED_RECORD_BYTES {
            let oldest = self.order.pop_front().unwrap();
            self.bytes -= self.by_id.remove(&oldest).unwrap().bytes.len();
        }
        self.by_id.insert(id, record.clone());
        self.order.push_back(id);
        self.bytes += size;
    }
}

fn corrupt(what: &str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, format!("dictionary file: {what}"))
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
        let region = Region { map: map.clone(), start: header.keys.0, end: header.keys.0 + header.keys.1 };
        let keys = Map::new(region).map_err(|_| corrupt("bad key index"))?;
        Ok(Pack { map, keys, header, cache: Mutex::new(Vec::new()), records: Mutex::default() })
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
    pub fn prefix(&self, prefix: &str) -> std::ops::Range<u32> {
        let first = |bound: &[u8]| {
            let mut stream = self.keys.range().ge(bound).into_stream();
            stream.next().map_or(self.len(), |(_, v)| unpack(v).start)
        };
        let start = first(prefix.as_bytes());
        // Keys are UTF-8, which never contains 0xFF.
        let mut past = prefix.as_bytes().to_vec();
        past.push(0xFF);
        start..first(&past)
    }

    pub fn record(&self, id: u32) -> Option<Record> {
        if id >= self.len() {
            return None;
        }
        if let Some(record) = self.records.lock().unwrap_or_else(|e| e.into_inner()).by_id.get(&id).cloned() {
            return Some(record);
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
        let preview_end = display_end + 1 + bytes[display_end + 1..].iter().position(|&b| b == 0)?;
        let record = Record { bytes: bytes.into(), display_end, preview_end };
        self.records.lock().unwrap_or_else(|e| e.into_inner()).insert(id, &record);
        Some(record)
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
        let at = |b: usize| self.header.data + u64_at(&self.map, self.header.index + b * 8) as usize;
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
    let mut cache = RecordCache::default();
    let record = |size| Record { bytes: vec![0; size].into(), display_end: 0, preview_end: 1 };
    let small = record(8);
    for id in 0..=CACHED_RECORDS as u32 {
        cache.insert(id, &small);
        cache.insert(id, &small);
    }
    assert_eq!(cache.bytes, CACHED_RECORDS * 8);
    assert_eq!(cache.order.len(), CACHED_RECORDS);
    assert!(!cache.by_id.contains_key(&0));
    cache.insert(0, &record(CACHED_RECORD_BYTES));
    assert_eq!(cache.by_id.len(), 1);
    cache.insert(1, &record(CACHED_RECORD_BYTES + 1));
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
        let mut out = Vec::new();
        let mut start = 0;
        while start < items.len() {
            let (mut end, mut size) = (start, 0);
            while end < items.len() && (end == start || size < target) {
                let i = &items[end];
                size += i.display.len() + i.preview.len() + i.json.len() + 2;
                end += 1;
            }
            let mut offsets = vec![0u32];
            let mut body = Vec::with_capacity(size);
            for i in &items[start..end] {
                for part in [&i.display, &i.preview] {
                    body.extend(part.bytes());
                    body.push(0);
                }
                body.extend(i.json.bytes());
                offsets.push(body.len() as u32);
            }
            let mut block: Vec<u8> = offsets.iter().flat_map(|o| o.to_le_bytes()).collect();
            block.extend(body);
            out.push((start, block));
            start = end;
        }
        out
    }

    /// `items` must be sorted by key. `compressed` holds a zstd frame for each
    /// run from [`blocks`], with that run's first index and original length.
    pub fn assemble(items: &[Item], compressed: &[(usize, usize, Vec<u8>)], meta: &str) -> Vec<u8> {
        let mut keys = fst::MapBuilder::memory();
        let mut i = 0;
        while i < items.len() {
            let count = items[i..].iter().take_while(|x| x.key == items[i].key).count();
            assert!(count < 256, "too many headwords share the key {:?}", items[i].key);
            keys.insert(&items[i].key, (i as u64) << 8 | count as u64).expect("sorted keys");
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
            meta_at, meta.len(), keys_at, keys.len(), ranks_at, items.len(), index_at,
            compressed.len(), data_at,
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
