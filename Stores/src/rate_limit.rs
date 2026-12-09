//! The download speed limit every fetch shares. A request starts once the bytes of the requests before it are paid
//! for at the limit; the transfer itself then runs at full speed, so its timeouts and the stall checks see nothing of
//! the limit. The limit is read at each request, so a new one reaches the downloads already running. A request is paid
//! for in what it brought once decompressed, which for a compressed chunk is more than came over the network: the speed
//! shown settles at the limit, and the network stays under it. A chunk written to several places is paid for once, so a
//! request never owes more than a chunk, 1 MiB.

use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};

/// The limit MetalDeck's setting sets; downloads wait on it unless their options name another.
pub static DOWNLOAD_LIMIT: RateLimiter = RateLimiter::new();

/// What may start at once after a quiet spell, in seconds at the limit.
const BURST_SECONDS: f64 = 0.5;

#[derive(Debug)]
pub struct RateLimiter {
    bytes_per_second: AtomicU64,
    bucket: Mutex<Bucket>,
}

#[derive(Debug)]
struct Bucket {
    /// Bytes that may start now; below zero, what the requests already started still owe.
    tokens: f64,
    filled: Option<Instant>,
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
            bucket: Mutex::new(Bucket {
                tokens: 0.0,
                filled: None,
            }),
        }
    }

    /// Bytes a second; 0 lifts the limit, and what started requests owed is forgotten.
    pub fn set(&self, bytes_per_second: u64) {
        self.bytes_per_second.store(bytes_per_second, Ordering::Relaxed);
    }

    pub fn get(&self) -> u64 {
        self.bytes_per_second.load(Ordering::Relaxed)
    }

    /// How long until a request may start; zero when it may now.
    pub fn wait(&self, now: Instant) -> Duration {
        self.with_bucket(now, |tokens, rate| {
            if *tokens >= 0.0 {
                Duration::ZERO
            } else {
                Duration::from_secs_f64(-*tokens / rate)
            }
        })
    }

    /// A request of `bytes` starts: the next ones wait until it is paid for.
    pub fn take(&self, bytes: u64, now: Instant) {
        self.settle(0, bytes, now);
    }

    /// A request that took `taken` when it started counted `counted` once done: the difference is owed, or given back.
    pub fn settle(&self, taken: u64, counted: u64, now: Instant) {
        self.with_bucket(now, |tokens, _| {
            *tokens += taken as f64 - counted as f64;
            Duration::ZERO
        });
    }

    /// Refills the bucket at the limit up to `now`, then hands it over with the limit.
    fn with_bucket(&self, now: Instant, then: impl FnOnce(&mut f64, f64) -> Duration) -> Duration {
        let rate = self.get();
        let mut bucket = self.bucket.lock().expect("rate limiter poisoned");
        if rate == 0 {
            *bucket = Bucket {
                tokens: 0.0,
                filled: None,
            };
            return Duration::ZERO;
        }
        let rate = rate as f64;
        let burst = rate * BURST_SECONDS;
        match bucket.filled {
            Some(at) if now > at => {
                bucket.tokens = (bucket.tokens + (now - at).as_secs_f64() * rate).min(burst);
                bucket.filled = Some(now);
            }
            Some(_) => bucket.tokens = bucket.tokens.min(burst),
            None => {
                bucket.tokens = burst;
                bucket.filled = Some(now);
            }
        }
        then(&mut bucket.tokens, rate)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const MB: u64 = 1_000_000;

    #[test]
    fn without_a_limit_nothing_waits() {
        let limiter = RateLimiter::new();
        let now = Instant::now();
        limiter.take(50 * MB, now);
        assert_eq!(limiter.wait(now), Duration::ZERO);
    }

    #[test]
    fn the_average_rate_holds_at_the_limit() {
        let limiter = RateLimiter::new();
        limiter.set(2 * MB);
        let start = Instant::now();
        let end = start + Duration::from_secs(10);
        let (mut now, mut taken) = (start, 0u64);
        let request = 700_000;
        while now < end {
            let wait = limiter.wait(now);
            if wait.is_zero() {
                limiter.take(request, now);
                taken += request;
            } else {
                now += wait;
            }
        }
        // Ten seconds at 2 MB/s, with half a second of burst and the one request that went into debt.
        assert!(taken >= 20 * MB, "{taken}");
        assert!(taken <= 20 * MB + MB + request, "{taken}");
    }

    #[test]
    fn requests_already_waiting_follow_a_new_limit() {
        let limiter = RateLimiter::new();
        limiter.set(MB);
        let now = Instant::now();
        limiter.take(3 * MB, now);
        // 3 MB less the half second of burst, owed at 1 MB/s.
        assert_eq!(limiter.wait(now), Duration::from_millis(2_500));
        limiter.set(10 * MB);
        assert_eq!(limiter.wait(now), Duration::from_millis(250));
        limiter.set(0);
        assert_eq!(limiter.wait(now), Duration::ZERO);
        limiter.set(MB);
        assert_eq!(limiter.wait(now), Duration::ZERO, "lifting the limit forgets the debt");
    }

    #[test]
    fn a_request_is_paid_for_in_the_bytes_it_counted() {
        let limiter = RateLimiter::new();
        limiter.set(MB);
        let now = Instant::now();
        limiter.take(MB, now);
        assert_eq!(limiter.wait(now), Duration::from_millis(500));
        // Decompressed, the chunk wrote three times what came over the network.
        limiter.settle(MB, 3 * MB, now);
        assert_eq!(limiter.wait(now), Duration::from_millis(2_500));
        limiter.settle(3 * MB, MB, now);
        assert_eq!(limiter.wait(now), Duration::from_millis(500));
    }

    #[test]
    fn a_quiet_spell_saves_up_half_a_second_and_no_more() {
        let limiter = RateLimiter::new();
        limiter.set(4 * MB);
        let start = Instant::now();
        limiter.take(2 * MB, start);
        assert_eq!(limiter.wait(start), Duration::ZERO);
        let later = start + Duration::from_secs(60);
        limiter.take(2 * MB, later);
        limiter.take(2 * MB, later);
        assert_eq!(limiter.wait(later), Duration::from_millis(500));
    }
}
