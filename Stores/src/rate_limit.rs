//! The download speed limit every download shares. It paces the bytes read from Steam's servers as they are read: a
//! piece is let through in small slices, each when the limit has paid for it, so the bytes read run flat at the limit
//! instead of arriving a chunk at a time. Waiting on it is the limit's time, not the server's: readers keep it out of
//! their timeouts, their stall checks and their measure of a server's speed. The limit is read at each slice, so a new
//! one reaches the downloads already running.
//!
//! Only reading is paced. When a request starts, the socket's receive buffer still fills at line speed, so the wire is
//! as smooth as that buffer allows; what is read, and so the average, keeps to the limit.

use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};

/// The limit MetalDeck's setting sets; downloads read at it unless their options name another.
pub static DOWNLOAD_LIMIT: RateLimiter = RateLimiter::new();

/// The lowest limit kept, 0.1 MB/s, as the app offers.
pub const FLOOR: u64 = 100_000;
/// What may be read at once after a quiet spell: a tenth of a second at the limit.
const BUCKET: Duration = Duration::from_millis(100);
/// A slice is a fiftieth of a second at the limit, from 1 KiB to 256 KiB.
const SLICE_SECONDS: f64 = 0.02;
const SLICE_MIN: u64 = 1 << 10;
const SLICE_MAX: u64 = 256 << 10;
/// The pace each request keeps under a limit: as many run at once as the limit gives that pace, at least one.
pub const REQUEST_PACE: u64 = 256 << 10;

#[derive(Debug)]
pub struct RateLimiter {
    bytes_per_second: AtomicU64,
    /// When what was let through so far is paid for; none while there is no limit.
    paid: Mutex<Option<Instant>>,
}

impl Default for RateLimiter {
    fn default() -> Self {
        Self::new()
    }
}

impl RateLimiter {
    pub const fn new() -> Self {
        Self {
            bytes_per_second: AtomicU64::new(0),
            paid: Mutex::new(None),
        }
    }

    /// Bytes a second, raised to the floor; 0 lifts the limit.
    pub fn set(&self, bytes_per_second: u64) {
        let rate = if bytes_per_second == 0 { 0 } else { bytes_per_second.max(FLOOR) };
        self.bytes_per_second.store(rate, Ordering::Relaxed);
    }

    pub fn get(&self) -> u64 {
        self.bytes_per_second.load(Ordering::Relaxed)
    }

    /// The most let through at once under the limit; none without one.
    pub fn slice(&self) -> Option<u64> {
        let rate = self.get();
        (rate > 0).then(|| ((rate as f64 * SLICE_SECONDS) as u64).clamp(SLICE_MIN, SLICE_MAX))
    }

    /// How many requests may run at once under the limit; none without one.
    pub fn requests(&self) -> Option<usize> {
        let rate = self.get();
        (rate > 0).then(|| ((rate / REQUEST_PACE) as usize).max(1))
    }

    /// Lets `bytes` through at `now`: the instant they are paid for, which the reader waits for before it counts
    /// them; none without a limit. Time left idle saves up no more than the bucket.
    pub fn reserve(&self, bytes: u64, now: Instant) -> Option<Instant> {
        let rate = self.get();
        let mut paid = self.paid.lock().expect("rate limiter poisoned");
        if rate == 0 {
            *paid = None;
            return None;
        }
        let earliest = now.checked_sub(BUCKET).unwrap_or(now);
        let from = paid.map_or(earliest, |at| at.max(earliest));
        let until = from + Duration::from_secs_f64(bytes as f64 / rate as f64);
        *paid = Some(until);
        Some(until)
    }
}

/// Lets a piece of `len` bytes through, slice by slice, each counted by `read` once the limit has paid for it. Gives
/// the time spent waiting on the limit, or none when the download stopped meanwhile.
pub async fn pace(
    limit: &RateLimiter,
    len: u64,
    cancel: Option<&AtomicBool>,
    mut read: impl FnMut(u64),
) -> Option<Duration> {
    let mut left = len;
    let mut waited = Duration::ZERO;
    while left > 0 {
        let slice = limit.slice().map_or(left, |slice| slice.min(left));
        if let Some(until) = limit.reserve(slice, Instant::now()) {
            if until > Instant::now() {
                if cancel.is_some_and(|cancel| cancel.load(Ordering::Relaxed)) {
                    return None;
                }
                let from = Instant::now();
                tokio::time::sleep_until(until.into()).await;
                waited += from.elapsed();
            }
        }
        read(slice);
        left -= slice;
    }
    Some(waited)
}

#[cfg(test)]
mod tests {
    use super::*;

    const MB: u64 = 1_000_000;

    #[test]
    fn without_a_limit_nothing_waits_nor_runs_fewer() {
        let limiter = RateLimiter::new();
        assert_eq!(limiter.reserve(50 * MB, Instant::now()), None);
        assert_eq!((limiter.slice(), limiter.requests()), (None, None));
    }

    #[test]
    fn slices_come_one_after_the_other_at_the_limit() {
        let limiter = RateLimiter::new();
        limiter.set(MB);
        let start = Instant::now();
        // A quiet spell saved up a tenth of a second: the first 100 kB of slices go now, the next wait their turn.
        let paid: Vec<Duration> = (0..5)
            .map(|_| limiter.reserve(50_000, start).unwrap().saturating_duration_since(start))
            .collect();
        assert_eq!(paid[0], Duration::ZERO, "{paid:?}");
        assert_eq!(paid[1], Duration::ZERO, "{paid:?}");
        assert_eq!(paid[2], Duration::from_millis(50), "{paid:?}");
        assert_eq!(paid[4], Duration::from_millis(150), "{paid:?}");
    }

    #[test]
    fn a_new_limit_paces_the_next_slices() {
        let limiter = RateLimiter::new();
        limiter.set(MB);
        let start = Instant::now();
        let first = limiter.reserve(200_000, start).unwrap();
        assert_eq!(first - start, Duration::from_millis(100));
        limiter.set(10 * MB);
        let next = limiter.reserve(100_000, start).unwrap();
        assert_eq!(next - first, Duration::from_millis(10));
        limiter.set(0);
        assert_eq!(limiter.reserve(100_000, start), None);
        limiter.set(MB);
        assert_eq!(limiter.reserve(100_000, start), Some(start), "lifting the limit forgets what was owed");
    }

    #[test]
    fn the_floor_slices_and_requests_follow_the_limit() {
        let limiter = RateLimiter::new();
        limiter.set(1);
        assert_eq!(limiter.get(), FLOOR);
        assert_eq!((limiter.slice(), limiter.requests()), (Some(2_000), Some(1)));
        limiter.set(10 * MB);
        assert_eq!((limiter.slice(), limiter.requests()), (Some(200_000), Some(38)));
        limiter.set(999_900_000);
        assert_eq!(limiter.slice(), Some(SLICE_MAX));
    }

    #[test]
    fn a_piece_is_read_in_slices_at_the_limit() {
        let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap();
        let limiter = RateLimiter::new();
        limiter.set(FLOOR);
        let mut slices = Vec::new();
        let started = Instant::now();
        let waited = runtime.block_on(pace(&limiter, 30_000, None, |n| slices.push(n))).unwrap();
        // 2 kB slices; the bucket lets the first 10 kB through at once, the other 20 kB take 0.2 s.
        assert_eq!(slices.len(), 15);
        assert!(slices.iter().all(|&n| n == 2_000));
        assert!(started.elapsed() >= Duration::from_millis(190), "{:?}", started.elapsed());
        assert!(waited >= Duration::from_millis(180), "{waited:?}");
        let stopped = AtomicBool::new(true);
        assert_eq!(runtime.block_on(pace(&limiter, 30_000, Some(&stopped), |_| {})), None);
    }
}
