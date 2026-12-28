//! The optional wildcard index follows the compact summaries. The FST
//! remains sufficient for every query when the index isn't available.

use super::{Pack, corrupt, u64_at, unpack};
use fst::Streamer;
use std::{cmp::Ordering, io};

const MAGIC: &[u8; 8] = b"DICTIOW3";

// One bit per 128 headwords per letter or adjacent pair. In a pattern
// like "*mancy*", every matching key must contain ma, an, nc and cy.
// A set bit is only a hint. The FST still checks the full pattern.
const GROUP_SHIFT: u32 = 7;
const GROUP: u32 = 1 << GROUP_SHIFT;
const COLUMNS: usize = 26 + 26 * 26;

fn columns(text: &[u8]) -> impl Iterator<Item = usize> + '_ {
    text.iter().enumerate().flat_map(|(i, &c)| {
        let first = c.is_ascii_lowercase().then(|| usize::from(c - b'a'));
        let pair = first.and_then(|a| {
            let &b = text.get(i + 1)?;
            b.is_ascii_lowercase()
                .then(|| 26 + 26 * a + usize::from(b - b'a'))
        });
        first.into_iter().chain(pair)
    })
}

/// One bit per group of 128 ids for a letter mask. A temporary filter
/// made from suffix postings uses one bit per id instead.
pub(crate) struct CandidateGroups {
    bits: Vec<u8>,
    shift: u32,
}

impl CandidateGroups {
    fn contains(&self, id: u32) -> bool {
        let group = id >> self.shift;
        self.bits[(group / 8) as usize] & (1 << (group % 8)) != 0
    }

    pub(crate) fn next(&self, mut id: u32, end: u32) -> u32 {
        while id < end {
            let group = id >> self.shift;
            let bits = self.bits[(group / 8) as usize] >> (group % 8);
            if bits & 1 != 0 {
                break;
            }
            let skip = if bits == 0 {
                8 - group % 8
            } else {
                bits.trailing_zeros()
            };
            id = (group + skip).saturating_mul(1 << self.shift);
        }
        id
    }
}

// Use the shortest ending that identifies at most this many keys. The
// common endings are split more finely. Within one bucket the first ids
// increase, so the gaps usually take just one or two bytes per key.
const BUCKET_SIZE: usize = 512;
// Reconstructing several thousand individual keys costs more than a
// parallel forward scan. Most gaps are two or three bytes in this pack.
const MAX_UNDECIDED_BYTES: usize = 16 * 1024;

struct Index<'a> {
    column_ends: &'a [[u8; 4]],
    columns: &'a [u8],
    common: &'a [u8],
    offsets: &'a [[u8; 4]],
    buckets: &'a [u8],
}

fn size(n: usize) -> io::Result<[u8; 4]> {
    u32::try_from(n)
        .map(u32::to_le_bytes)
        .map_err(|_| corrupt("index too large"))
}

// Split only the oversized branches of the reversed spelling tree.
// A terminal (a spelling that ends here) sorts before all longer keys.
fn write_buckets(
    entries: &mut [(Vec<u8>, u32)],
    depth: usize,
    offsets: &mut Vec<u8>,
    buckets: &mut Vec<u8>,
) -> io::Result<()> {
    for group in entries.chunk_by_mut(|a, b| a.0.get(depth) == b.0.get(depth)) {
        // The wildcard automaton has fewer than 64 literal positions.
        if group.len() > BUCKET_SIZE && depth + 1 < 64 {
            write_buckets(group, depth + 1, offsets, buckets)?;
            continue;
        }
        offsets.extend(size(buckets.len())?);
        let key = &group[0].0;
        let len = (depth + 1).min(key.len());
        buckets.push(len as u8 | if len == depth { 0x80 } else { 0 });
        buckets.extend(&key[..len]);
        group.sort_unstable_by_key(|(_, value)| *value);
        let mut end = 0;
        for (_, value) in group {
            let first = *value >> 8;
            let count = *value & 255;
            // Gaps start at one, so zero can introduce the count byte
            // for a key with more than one spelling.
            if count > 1 {
                buckets.extend([0, count as u8]);
            }
            let mut gap = first - end + 1;
            while gap >= 128 {
                buckets.push(gap as u8 | 128);
                gap >>= 7;
            }
            buckets.push(gap as u8);
            end = first + count;
        }
    }
    Ok(())
}

fn write_endings(mut entries: Vec<(Vec<u8>, u32)>, table: &mut Vec<u8>) -> io::Result<()> {
    entries.sort_unstable();
    let mut buckets = Vec::new();
    let offset = table.len();
    table.extend([0; 4]);
    write_buckets(&mut entries, 0, table, &mut buckets)?;
    table.extend(size(buckets.len())?);
    let bytes = size(table.len() - offset - 4)?;
    table[offset..offset + 4].copy_from_slice(&bytes);
    table.extend(buckets);
    Ok(())
}

pub(crate) struct Bucket<'a> {
    pub(crate) prefix: &'a [u8],
    terminal: bool,
    end: u32,
    gaps: &'a [u8],
}

impl<'a> Index<'a> {
    fn offset(&self, i: usize) -> Option<usize> {
        Some(u32::from_le_bytes(*self.offsets.get(i)?) as usize)
    }

    fn bucket(&self, i: usize) -> Option<Bucket<'a>> {
        let group = self.buckets.get(self.offset(i)?..self.offset(i + 1)?)?;
        let (&len, data) = group.split_first()?;
        let (prefix, gaps) = data.split_at_checked((len & 127) as usize)?;
        Some(Bucket {
            prefix,
            terminal: len & 128 != 0,
            end: 0,
            gaps,
        })
    }

    fn bound(&self, suffix: &[u8], mut lo: usize, upper: bool) -> Option<usize> {
        let mut hi = self.offsets.len().checked_sub(1)?;
        while lo < hi {
            let mid = lo + (hi - lo) / 2;
            let bucket = self.bucket(mid)?;
            // Compare only the shared length. A shorter bucket prefix
            // leaves the final comparison to the spelling index.
            let n = if bucket.terminal {
                suffix.len()
            } else {
                bucket.prefix.len().min(suffix.len())
            };
            let order = bucket
                .prefix
                .iter()
                .take(n)
                .cmp(suffix.iter().rev().take(n));
            if order == Ordering::Less || (upper && order == Ordering::Equal) {
                lo = mid + 1;
            } else {
                hi = mid;
            }
        }
        Some(lo)
    }
}

pub(crate) struct Endings<'a> {
    index: Index<'a>,
    range: std::ops::Range<usize>,
    pub(crate) broad: bool,
}

impl Endings<'_> {
    /// Inspect just the headers. Shared endings settle most buckets for
    /// *a?a but almost none for *z??????????s.
    pub(crate) fn can_narrow(&self, decided: impl Fn(&[u8]) -> bool) -> bool {
        let mut remaining = MAX_UNDECIDED_BYTES;
        for i in self.range.clone() {
            let Some(bucket) = self.index.bucket(i) else {
                return false;
            };
            if !decided(bucket.prefix) {
                let Some(left) = remaining.checked_sub(bucket.gaps.len()) else {
                    return false;
                };
                remaining = left;
            }
        }
        true
    }
}

impl<'a> Iterator for Endings<'a> {
    type Item = Option<Bucket<'a>>;

    fn next(&mut self) -> Option<Self::Item> {
        Some(self.index.bucket(self.range.next()?))
    }
}

impl Bucket<'_> {
    fn value(&mut self) -> Option<u32> {
        let count = if let Some(rest) = self.gaps.strip_prefix(&[0]) {
            let (&count, rest) = rest.split_first()?;
            self.gaps = rest;
            u32::from(count)
        } else {
            1
        };
        let mut gap = 0;
        for shift in [0, 7, 14, 21] {
            let (&b, rest) = self.gaps.split_first()?;
            self.gaps = rest;
            gap |= u32::from(b & 127) << shift;
            if b < 128 {
                let first = self.end + gap.checked_sub(1)?;
                if first >= 1 << 24 || count == 0 {
                    return None;
                }
                self.end = first + count;
                return Some((first << 8) | count);
            }
        }
        None
    }
}

impl Iterator for Bucket<'_> {
    type Item = Option<u32>;

    fn next(&mut self) -> Option<Self::Item> {
        (!self.gaps.is_empty()).then(|| self.value())
    }
}

impl Pack {
    fn pattern_crc(&self, table: &[u8]) -> u32 {
        let mut crc = crc32fast::Hasher::new();
        crc.update(self.spelling_identity());
        crc.update(self.ranks());
        crc.update(table);
        crc.finalize()
    }

    pub(super) fn pattern_index(&self) -> io::Result<Vec<u8>> {
        // Both FST outputs and common-key records use 24 bits for the id.
        if self.len() > 1 << 24 {
            return Err(corrupt("too many headwords"));
        }
        if u64_at(self.keys.as_fst().as_bytes(), 0) == 3 {
            self.keys
                .as_fst()
                .verify()
                .map_err(|_| corrupt("bad spelling checksum"))?;
        }
        let mut keys = self.keys.stream();
        let stride = self.len().div_ceil(GROUP * 8) as usize;
        let mut masks = vec![0u8; COLUMNS * stride];
        let mut entries = Vec::with_capacity(self.keys.len());
        let mut frequent = Vec::new();
        let mut next = 0;
        while let Some((key, value)) = keys.next() {
            if key.is_empty() {
                return Err(corrupt("empty key"));
            }
            let value = u32::try_from(value).map_err(|_| corrupt("too many headwords"))?;
            let ids = unpack(value.into());
            if ids.start != next || ids.is_empty() || ids.end > self.len() {
                return Err(corrupt("non-contiguous headwords"));
            }
            next = ids.end;
            for id in ids.clone() {
                let score = self.score(id);
                if score >= 60 {
                    frequent.push((std::cmp::Reverse(score), id, key.to_owned()));
                }
            }
            for column in columns(key) {
                for g in ids.start / GROUP..=(ids.end - 1) / GROUP {
                    masks[column * stride + (g / 8) as usize] |= 1 << (g % 8);
                }
            }
            entries.push((key.iter().rev().copied().collect::<Vec<_>>(), value));
        }
        if next != self.len() {
            return Err(corrupt("incorrect headword count"));
        }
        let mut table =
            Vec::with_capacity(entries.len() * 3 + masks.len() + frequent.len() * 16 + 1024);
        table.extend(MAGIC);
        // Separate frames let each pattern decompress only the masks it needs.
        let ends = table.len();
        table.resize(ends + COLUMNS * 4, 0);
        let mut compressor = zstd::bulk::Compressor::new(9)?;
        for (i, column) in masks.chunks_exact(stride).enumerate() {
            table.extend(compressor.compress(column)?);
            let pos = ends + i * 4;
            let end = size(table.len() - ends - COLUMNS * 4)?;
            table[pos..pos + 4].copy_from_slice(&end);
        }
        frequent.sort_unstable();
        let offset = table.len();
        table.extend([0; 4]);
        // Stop before an oversized key. Skipping one and continuing would
        // leave a hole in the ranking and allow an incorrect early answer.
        for (_, id, key) in frequent {
            let Ok(len) = u8::try_from(key.len()) else {
                break;
            };
            table.extend(((id << 8) | u32::from(len)).to_le_bytes());
            table.extend(key);
        }
        let size =
            u32::try_from(table.len() - offset - 4).map_err(|_| corrupt("index too large"))?;
        table[offset..offset + 4].copy_from_slice(&size.to_le_bytes());
        write_endings(entries, &mut table)?;
        table.extend(self.pattern_crc(&table).to_le_bytes());
        Ok(table)
    }

    pub(super) fn has_pattern_index(&self) -> bool {
        self.pattern_data().is_some()
    }

    fn pattern_data(&self) -> Option<Index<'_>> {
        let (_, bytes) = self.mobile_sections()?;
        let (table, checksum) = bytes.split_last_chunk::<4>()?;
        let extra = table.strip_prefix(MAGIC)?;
        let (ends, extra) = extra.split_at_checked(COLUMNS * 4)?;
        let (column_ends, _) = ends.as_chunks::<4>();
        let (columns, extra) =
            extra.split_at_checked(u32::from_le_bytes(*column_ends.last()?) as usize)?;
        let (size, extra) = extra.split_first_chunk::<4>()?;
        let (common, extra) = extra.split_at_checked(u32::from_le_bytes(*size) as usize)?;
        let (size, extra) = extra.split_first_chunk::<4>()?;
        let (offsets, buckets) = extra.split_at_checked(u32::from_le_bytes(*size) as usize)?;
        let (offsets, rest) = offsets.as_chunks::<4>();
        if !rest.is_empty()
            || offsets.len() < 2
            || u32::from_le_bytes(*offsets.last()?) as usize != buckets.len()
            || !*self
                .checked_patterns
                .get_or_init(|| self.pattern_crc(table) == u32::from_le_bytes(*checksum))
        {
            return None;
        }
        Some(Index {
            column_ends,
            columns,
            common,
            offsets,
            buckets,
        })
    }

    /// The most frequent normalized keys, already in result order. A
    /// partial answer cannot replace a full lookup.
    pub(crate) fn frequent_matches(
        &self,
        n: usize,
        skip: Option<u32>,
        matches: impl Fn(&[u8]) -> bool,
    ) -> Option<Vec<u32>> {
        let mut data = self.pattern_data()?.common;
        let mut ids = Vec::with_capacity(n.min(80));
        while ids.len() < n {
            let (header, rest) = data.split_first_chunk::<4>()?;
            let id = u32::from_le_bytes(*header) >> 8;
            let (key, rest) = rest.split_at_checked(header[0] as usize)?;
            if id >= self.len() {
                return None;
            }
            if Some(id) != skip && matches(key) {
                ids.push(id);
            }
            data = rest;
        }
        Some(ids)
    }

    pub(crate) fn candidate_groups(&self, literals: &[u8]) -> Option<CandidateGroups> {
        // A repeated letter or pair needs the same mask only once.
        let mut seen = [false; COLUMNS];
        let mut required = columns(literals).filter(|&i| !std::mem::replace(&mut seen[i], true));
        let first = required.next()?;
        let index = self.pattern_data()?;
        let stride = self.len().div_ceil(GROUP * 8) as usize;
        let mut decoder = zstd::bulk::Decompressor::new().ok()?;
        let mut read = |i: usize, output: &mut [u8]| {
            let end = |j: usize| u32::from_le_bytes(index.column_ends[j]) as usize;
            let start = if i == 0 { 0 } else { end(i - 1) };
            let compressed = index.columns.get(start..end(i))?;
            (decoder.decompress_to_buffer(compressed, output).ok()? == stride).then_some(())
        };
        let mut bits = vec![0; stride];
        read(first, &mut bits)?;
        let mut next = vec![0; stride];
        for i in required {
            read(i, &mut next)?;
            for (a, b) in bits.iter_mut().zip(&next) {
                *a &= b;
            }
        }
        let count = bits.iter().map(|b| b.count_ones()).sum::<u32>();
        (count < self.len().div_ceil(GROUP * 2)).then_some(CandidateGroups {
            bits,
            shift: GROUP_SHIFT,
        })
    }

    /// With a pattern like *sh??ing, a forward walk is cheaper than
    /// reconstructing every key ending in "ing". Mark just the ids worth
    /// visiting, including every spelling that shares the same key.
    pub(crate) fn suffix_candidates(
        &self,
        suffix: &[u8],
        keep: impl Fn(&[u8]) -> bool,
        groups: Option<&CandidateGroups>,
    ) -> Option<CandidateGroups> {
        let buckets = self.ending_in(suffix)?;
        let mut bits = vec![0; self.len().div_ceil(8) as usize];
        for bucket in buckets {
            let bucket = bucket?;
            if !keep(bucket.prefix) {
                continue;
            }
            for value in bucket {
                let ids = unpack(value?.into());
                if ids.end > self.len() || ids.is_empty() {
                    return None;
                }
                for id in ids {
                    if groups.is_none_or(|mask| mask.contains(id)) {
                        bits[(id / 8) as usize] |= 1 << (id % 8);
                    }
                }
            }
        }
        Some(CandidateGroups { bits, shift: 0 })
    }

    /// Missing or damaged trailers fall back to the standard FST walk.
    pub(crate) fn ending_in(&self, suffix: &[u8]) -> Option<Endings<'_>> {
        let index = self.pattern_data()?;
        let start = index.bound(suffix, 0, false)?;
        let end = index.bound(suffix, start, true)?;
        let broad = index.offset(end)?.checked_sub(index.offset(start)?)? > MAX_UNDECIDED_BYTES;
        Some(Endings {
            index,
            range: start..end,
            broad,
        })
    }
}
