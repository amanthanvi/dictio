//! Bounded collection of the best wildcard matches in one slice.
//!
//! A broad pattern can match most of the dictionary, and each of the 32
//! workers would otherwise keep every matching id. Only the best `n` ids from
//! each slice can matter to the final top `n`, so this keeps just those.

use std::cmp::{Ordering, Reverse};
use std::collections::BinaryHeap;

pub(super) struct Found {
    pub(super) ids: Vec<u32>,
    pub(super) count: usize,
}

/// A kept match. Higher scores are better; on a tie, the lower id is better.
/// The heap puts the worst kept match on top: lowest score, then highest id.
#[derive(Clone, Copy)]
struct Kept {
    score: i32,
    id: u32,
}

impl PartialEq for Kept {
    fn eq(&self, other: &Self) -> bool {
        self.cmp(other) == Ordering::Equal
    }
}

impl Eq for Kept {}

impl Ord for Kept {
    fn cmp(&self, other: &Self) -> Ordering {
        other.score.cmp(&self.score).then(self.id.cmp(&other.id))
    }
}

impl PartialOrd for Kept {
    fn partial_cmp(&self, other: &Self) -> Option<Ordering> {
        Some(self.cmp(other))
    }
}

/// The best `n` ids in any order, best score first. Ties use the
/// dictionary's forward id even when searching in reverse-key order.
pub(super) struct Best {
    heap: BinaryHeap<Kept>,
    n: usize,
    count: usize,
}

impl Best {
    pub(super) fn new(n: usize) -> Self {
        Self {
            heap: BinaryHeap::new(),
            n,
            count: 0,
        }
    }

    /// For a forward scan, equal scores cannot displace earlier ids.
    pub(super) fn would_accept(&self, score: i32) -> bool {
        self.heap.len() < self.n || self.heap.peek().is_some_and(|worst| score > worst.score)
    }

    /// For an arbitrary id, consider both score and tie-breaker.
    pub(super) fn accepts(&self, id: u32, score: i32) -> bool {
        self.heap.len() < self.n
            || self
                .heap
                .peek()
                .is_some_and(|worst| (Kept { score, id }) < *worst)
    }

    pub(super) fn push(&mut self, id: u32, score: i32) {
        self.count += 1;
        if self.heap.len() < self.n {
            self.heap.push(Kept { score, id });
        } else if let Some(mut worst) = self.heap.peek_mut()
            && (Kept { score, id }) < *worst
        {
            *worst = Kept { score, id };
        }
    }

    pub(super) fn finish(self) -> Found {
        let mut kept = self.heap.into_vec();
        kept.sort_unstable_by(|a, b| b.score.cmp(&a.score).then(a.id.cmp(&b.id)));
        let ids = kept.into_iter().map(|k| k.id).collect();
        Found {
            ids,
            count: self.count,
        }
    }
}

/// Merges the workers' already best-first lists into the global best `n` ids.
pub(super) fn merge(found: Vec<Found>, n: usize, score: impl Fn(u32) -> i32) -> Vec<u32> {
    let mut lists: Vec<_> = found.into_iter().map(|f| f.ids.into_iter()).collect();
    let mut heap = BinaryHeap::new();
    for (list, ids) in lists.iter_mut().enumerate() {
        if let Some(id) = ids.next() {
            heap.push(Reverse((
                Kept {
                    score: score(id),
                    id,
                },
                list,
            )));
        }
    }
    let mut out = Vec::with_capacity(n.min(256));
    while out.len() < n {
        let Some(Reverse((kept, list))) = heap.pop() else {
            break;
        };
        out.push(kept.id);
        if let Some(id) = lists[list].next() {
            heap.push(Reverse((
                Kept {
                    score: score(id),
                    id,
                },
                list,
            )));
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The whole stream sorted as `Pack::top` sorts candidates.
    fn reference(stream: &[(u32, i32)], n: usize) -> Vec<u32> {
        let mut all = stream.to_vec();
        all.sort_by_key(|&(id, score)| (std::cmp::Reverse(score), id));
        all.into_iter().take(n).map(|(id, _)| id).collect()
    }

    #[test]
    fn keeps_the_same_top_ids_as_sorting_the_whole_stream() {
        for n in [0, 1, 2, 5, 40, 80, 300] {
            for shift in 0..7 {
                let mut stream = Vec::new();
                for id in 0..400 {
                    // Many ties, with scores around the middle and edges.
                    let score = ((id * 37 + shift * 11) % 17) as i32 - 5
                        + if id % 53 == 0 { 127 } else { 0 };
                    stream.push((id, score));
                }
                let mut best = Best::new(n);
                for &(id, score) in &stream {
                    best.push(id, score);
                    assert!(best.heap.len() <= n);
                }
                let found = best.finish();
                assert_eq!(found.count, stream.len());
                assert_eq!(found.ids, reference(&stream, n), "n={n} shift={shift}");
            }
        }
    }
}
