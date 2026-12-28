//! Both apps append two independently checked tables to an unchanged pack.
//! A common prefix can otherwise decompress forty unrelated blocks to draw
//! forty short definitions. Keep the most frequent summaries next to each
//! other on disk. Selection, ranking and pronunciation use the normal path.

use super::{Pack, Summary, corrupt, u32_at, u64_at};
use std::{
    io,
    sync::{Arc, OnceLock},
};

const MAGIC: &[u8; 8] = b"DICTIOS1";
// About 8,200 summaries (750 KiB) in the English edition.
const MIN_SCORE: i32 = 65;

struct Summaries<'a> {
    // Sorted pairs of (record id, end offset in text).
    offsets: &'a [[u8; 8]],
    text: &'a [u8],
}

impl Pack {
    fn data_end(&self) -> Option<usize> {
        let offset = u64_at(&self.map, self.header.index + self.header.blocks * 8);
        self.header.data.checked_add(usize::try_from(offset).ok()?)
    }

    /// Generate the trailer once on the build machine, never at app launch.
    pub fn mobile_index(&self) -> io::Result<Vec<u8>> {
        if self.data_end() != Some(self.map.len()) {
            return Err(corrupt("expected a plain dictionary"));
        }
        let patterns = self.pattern_index()?;
        let mut table = MAGIC.to_vec();
        table.extend([0; 8]); // byte lengths of the summary section and its offsets
        let mut text = Vec::new();
        for id in (0..self.len()).filter(|&id| self.score(id) >= MIN_SCORE) {
            let row = self.summary(id).ok_or_else(|| corrupt("missing summary"))?;
            text.extend_from_slice(row.text.as_bytes());
            table.extend(id.to_le_bytes());
            table.extend(byte_count(text.len())?);
        }
        let offsets = byte_count(table.len() - 16)?;
        table[12..16].copy_from_slice(&offsets);
        table.extend(text);
        let size = byte_count(table.len())?;
        table[8..12].copy_from_slice(&size);
        table.extend(self.summary_checksum(&table).to_le_bytes());
        table.extend(patterns);
        Ok(table)
    }

    /// Fail the packaging check if either table would fall back to the plain pack.
    pub fn has_mobile_index(&self) -> bool {
        self.summary_table().is_some() && self.has_pattern_index()
    }

    pub(super) fn mobile_sections(&self) -> Option<(&[u8], &[u8])> {
        let bytes = self.map.get(self.data_end()?..)?;
        let length = u32::from_le_bytes(*bytes.strip_prefix(MAGIC)?.first_chunk()?) as usize;
        bytes.split_at_checked(length.checked_add(4)?)
    }

    // FST v3 ends with the key count, root offset and a checksum verified
    // when the index was built. Older versions need the entire table.
    pub(super) fn spelling_identity(&self) -> &[u8] {
        let keys = self.keys.as_fst().as_bytes();
        if u64_at(keys, 0) == 3
            && let Some((_, footer)) = keys.split_last_chunk::<20>()
        {
            footer
        } else {
            keys
        }
    }

    fn summary_checksum(&self, table: &[u8]) -> u32 {
        // Bind to this edition, spelling table footer and block layout.
        // Ranking still uses the pack's own ranks on every query.
        let mut crc = crc32fast::Hasher::new();
        crc.update(self.meta().as_bytes());
        crc.update(self.spelling_identity());
        let size = (self.header.blocks + 1) * 12;
        crc.update(&self.map[self.header.index..self.header.index + size]);
        crc.update(table);
        crc.finalize()
    }

    fn summary_table(&self) -> Option<Summaries<'_>> {
        let (section, _) = self.mobile_sections()?;
        let (table, crc) = section.split_last_chunk::<4>()?;
        let (header, body) = table.split_first_chunk::<16>()?;
        if !*self
            .checked_summaries
            .get_or_init(|| self.summary_checksum(table) == u32::from_le_bytes(*crc))
        {
            return None;
        }
        let (offsets, text) = body.split_at_checked(u32_at(header, 12) as usize)?;
        let (offsets, rest) = offsets.as_chunks::<8>();
        rest.is_empty().then_some(Summaries { offsets, text })
    }

    pub(super) fn indexed_summary(&self, id: u32) -> Option<Arc<Summary>> {
        if id >= self.len() || self.score(id) < MIN_SCORE {
            return None;
        }
        let Summaries { offsets, text } = self.summary_table()?;
        let i = offsets
            .binary_search_by_key(&id, |offset| u32_at(offset, 0))
            .ok()?;
        let start = if i == 0 {
            0
        } else {
            u32_at(&offsets[i - 1], 4) as usize
        };
        let end = u32_at(&offsets[i], 4) as usize;
        let text = std::str::from_utf8(text.get(start..end)?).ok()?;
        Some(Arc::new(Summary {
            text: text.into(),
            split: text.find('\0')?,
            detail: OnceLock::new(),
        }))
    }
}

fn byte_count(size: usize) -> io::Result<[u8; 4]> {
    u32::try_from(size)
        .map(u32::to_le_bytes)
        .map_err(|_| corrupt("summary table too large"))
}
