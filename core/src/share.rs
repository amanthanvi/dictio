//! Splitting a slow search between processor cores.

use std::sync::Mutex;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::thread::{self, Builder};
use std::time::{Duration, Instant};

/// Threads that may join a search. Phones have two to four fast cores.
const HELPERS: usize = 3;
/// How long a search runs before it gets help. Most end well before this.
const SLOW: Duration = Duration::from_millis(1);
/// Held by the one search that has helpers. Any other goes on alone.
static HELPED: Mutex<()> = Mutex::new(());

/// Does jobs `0..jobs` and returns their results in order.
///
/// The caller starts alone and always takes a share. The helpers end with the
/// call, so nothing runs between searches.
pub fn share<T: Send>(jobs: usize, work: impl Fn(usize) -> T + Sync) -> Vec<T> {
    let next = AtomicUsize::new(0);
    let done = Mutex::new(Vec::with_capacity(jobs));
    let step = || {
        let job = next.fetch_add(1, Ordering::Relaxed);
        if job < jobs {
            let result = work(job);
            done.lock()
                .unwrap_or_else(|e| e.into_inner())
                .push((job, result));
        }
        job < jobs
    };
    let start = Instant::now();
    #[cfg(target_vendor = "apple")]
    let priority = priority::current();
    // Outside the scope, so that it is held until the helpers have ended.
    let mut helped = None;
    thread::scope(|scope| {
        while step() {
            if helped.is_none() && start.elapsed() > SLOW {
                let Ok(guard) = HELPED.try_lock() else {
                    continue;
                };
                helped = Some(guard);
                let left = jobs.saturating_sub(next.load(Ordering::Relaxed));
                for _ in 0..HELPERS.min(left) {
                    // Without a helper, the caller does the work.
                    let _ = Builder::new().spawn_scoped(scope, || {
                        #[cfg(target_vendor = "apple")]
                        priority::adopt(priority);
                        while step() {}
                    });
                }
            }
        }
    });
    let mut done = done.into_inner().unwrap_or_else(|e| e.into_inner());
    done.sort_unstable_by_key(|&(job, _)| job);
    done.into_iter().map(|(_, result)| result).collect()
}

/// Apple systems start a thread with the default priority, not its creator's.
/// The caller, which the reader is waiting for, would then wait for less urgent
/// threads. Android passes the priority on.
#[cfg(target_vendor = "apple")]
mod priority {
    // From <pthread/qos.h>.
    unsafe extern "C" {
        safe fn qos_class_self() -> u32;
        safe fn pthread_set_qos_class_self_np(class: u32, relative: i32) -> i32;
    }

    pub fn current() -> u32 {
        qos_class_self()
    }

    pub fn adopt(class: u32) {
        // Refused for a caller without a class, whose helpers then have none.
        pthread_set_qos_class_self_np(class, 0);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashSet;
    use std::thread::ThreadId;

    fn threads(jobs: usize) -> HashSet<ThreadId> {
        let seen = share(jobs, |job| {
            thread::sleep(SLOW);
            (job, thread::current().id())
        });
        assert!(
            seen.iter().map(|s| s.0).eq(0..jobs),
            "results keep their order"
        );
        seen.into_iter().map(|s| s.1).collect()
    }

    #[test]
    fn slow_work_gets_a_few_helpers_however_many_ask() {
        assert_eq!(threads(0).len(), 0);
        assert_eq!(
            threads(1),
            HashSet::from([thread::current().id()]),
            "nothing to hand over"
        );
        assert!(threads(60).len() > 1);
        let running = AtomicUsize::new(0);
        thread::scope(|scope| {
            for _ in 0..8 {
                scope.spawn(|| {
                    share(12, |_| {
                        assert!(running.fetch_add(1, Ordering::SeqCst) < 8 + HELPERS);
                        thread::sleep(SLOW);
                        running.fetch_sub(1, Ordering::SeqCst);
                    })
                });
            }
        });
    }

    #[cfg(target_vendor = "apple")]
    #[test]
    fn helpers_are_as_urgent_as_the_caller() {
        const USER_INITIATED: u32 = 0x19;
        thread::spawn(|| {
            priority::adopt(USER_INITIATED);
            let classes = share(40, |_| {
                thread::sleep(SLOW);
                priority::current()
            });
            assert_eq!(classes, [USER_INITIATED; 40]);
        })
        .join()
        .unwrap();
    }
}
